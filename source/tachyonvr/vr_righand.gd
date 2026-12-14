# One rigged VR hand (the bundled hand model, see hands/CREDITS.txt). Each finger blends between the
# model's own open pose and its own closed-fist pose (the rig's two animations), so every gesture is a
# mix of poses the artist made; the hand is fixed to the controller's grip pose once and never re-turned.
extends Node3D

var D = null
var side := "right"
var ws := 10.0
var model: Node3D = null
var sk: Skeleton3D = null
var fingers := {}          # finger -> [{"i", "rest": Quaternion, "closed": Quaternion, "p0": Vector3, "p1": Vector3}]
var curl := {}             # finger -> current 0..1
var tip_bone := -1         # index fingertip
var tip_parent := -1
var ok := false
var fwd_v := Vector3(0, 0, -1)   # in this node's frame: the open fingers' direction,
var palm_v := Vector3(-1, 0, 0)  # the way the palm faces,
var palm_c := Vector3.ZERO       # and the palm's centre

static var _bytes := PackedByteArray()
static var _anim_closed: Animation = null
static var _mat: StandardMaterial3D = null

static var _D: Variant = null

# Tachyon's Laboratory mounts its content as res://tlab/ when its PCK loads: then the player's hands are
# Manhattan Cafe's (tachyon_rig / tachyon_fingers), otherwise the bundled Dealer hand (rig / fingers).
static var _tachyon_cache := -1
static func _tachyon_active() -> bool:
	if _tachyon_cache < 0:
		_tachyon_cache = 1 if ResourceLoader.exists("res://tlab/core/mod.gd") else 0
	return _tachyon_cache == 1
static func _rig() -> Dictionary:
	return _D.TACHYON_RIG if _tachyon_active() else _D.RIG
static func _fingers() -> Dictionary:
	return _D.TACHYON_FINGERS if _tachyon_active() else _D.FINGERS

static func _load_once(base: String) -> bool:
	if not _bytes.is_empty():
		return true
	var path := base + "/" + str(_rig()["model"]["value"])
	var bytes := FileAccess.get_file_as_bytes(path)
	if bytes.is_empty():
		return false
	_bytes = bytes
	if bool(_rig()["textures"]["value"]["own"]):
		return true      # the model keeps its own material
	_mat = StandardMaterial3D.new()
	_mat.albedo_texture = _tex(base + "/hands/hand_color.png")
	var n := _tex(base + "/hands/hand_normal.png")
	if n:
		_mat.normal_enabled = true
		_mat.normal_texture = n
	var r := _tex(base + "/hands/hand_rough.png")
	if r:
		_mat.roughness_texture = r
	return true

static func _tex(p: String) -> Texture2D:
	var im := Image.new()
	var b := FileAccess.get_file_as_bytes(p)
	if b.is_empty() or im.load_png_from_buffer(b) != OK:
		return null
	im.generate_mipmaps()
	return ImageTexture.create_from_image(im)

func build(base: String, data, hand_side: String, world_scale: float) -> bool:
	D = data
	_D = data
	side = hand_side
	ws = world_scale
	name = "rig hand " + side
	if not _load_once(base):
		return false
	# each hand gets its own copy of the model
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if doc.append_from_buffer(_bytes, base + "/hands/", st) != OK:
		return false
	model = doc.generate_scene(st) as Node3D
	if model == null:
		return false
	var found := model.find_children("*", "Skeleton3D", true, false)
	if found.is_empty():
		return false
	sk = found[0]
	for ap in model.find_children("*", "AnimationPlayer", true, false):
		for an in (ap as AnimationPlayer).get_animation_list():
			if an.ends_with(str(_rig()["closed_anim"]["value"])):
				_anim_closed = (ap as AnimationPlayer).get_animation(an)
		ap.queue_free()
	for mi in model.find_children("*", "MeshInstance3D", true, false):
		if _mat != null:
			(mi as MeshInstance3D).material_override = _mat
		elif bool(_rig()["textures"]["value"]["nearest"]):
			for i in (mi as MeshInstance3D).mesh.get_surface_count():
				var m = (mi as MeshInstance3D).get_active_material(i)
				if m is BaseMaterial3D:
					var m2 := (m as BaseMaterial3D).duplicate() as BaseMaterial3D
					m2.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST_WITH_MIPMAPS
					m2.vertex_color_use_as_albedo = false      # only the texture colours the hand
					(mi as MeshInstance3D).set_surface_override_material(i, m2)
		(mi as MeshInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(model)
	_map_fingers()
	_map_thumb()
	_fit()
	ok = true
	return true

# fingers sheet: which bones belong to which finger; their closed pose comes from the rig's fist animation
func _map_fingers() -> void:
	var closed := {}
	var closed_pos := {}
	if _anim_closed:
		for t in _anim_closed.get_track_count():
			var bone := str(_anim_closed.track_get_path(t)).get_slice(":", 1)
			if _anim_closed.track_get_type(t) == Animation.TYPE_ROTATION_3D:
				closed[bone] = _anim_closed.rotation_track_interpolate(t, 0.0)
			elif _anim_closed.track_get_type(t) == Animation.TYPE_POSITION_3D:
				closed_pos[bone] = _anim_closed.position_track_interpolate(t, 0.0)
	for f in _fingers():
		var row = _fingers()[f]
		fingers[f] = []
		curl[f] = 0.0
		for bn in row["bones"]:
			var i := sk.find_bone(bn)
			if i < 0:
				continue
			var rest: Transform3D = sk.get_bone_rest(i)
			var q0: Quaternion = rest.basis.get_rotation_quaternion()
			fingers[f].append({"i": i, "rest": q0, "closed": closed.get(bn, q0), "p0": rest.origin, "p1": closed_pos.get(bn, rest.origin)})
	tip_bone = sk.find_bone(str(_rig()["tip_bone"]["value"]))
	tip_parent = sk.get_bone_parent(tip_bone) if tip_bone >= 0 else -1

# Fix the model to the controller once, from the rig's own shape: fingers along the grip's forward (-Z),
# palm facing the other hand, palm centre where the sheet puts it; the left hand is the right one mirrored.
func set_world_scale(value: float) -> void:
	ws = value
	if ok:
		_fit()

var trim_mm := Vector3.ZERO
var trim_deg := Vector3.ZERO

func set_trim(mm: Vector3, degrees: Vector3) -> void:
	trim_mm = mm
	trim_deg = degrees
	if ok:
		_fit()

func palm_frame() -> Transform3D:
	return Transform3D(Basis(fwd_v, palm_v, fwd_v.cross(palm_v)).orthonormalized(), palm_c)

func _fit() -> void:
	var s: Dictionary = _rig()["fit"]["value"]
	model.transform = Transform3D.IDENTITY
	var to_model: Transform3D = _chain(sk)
	var W: Vector3 = to_model * sk.get_bone_global_rest(sk.find_bone(s["wrist"])).origin
	var T: Vector3 = to_model * sk.get_bone_global_rest(sk.find_bone(s["tip"])).origin
	var K: Vector3 = to_model * sk.get_bone_global_rest(sk.find_bone(s["knuckle"])).origin
	var Tc: Vector3 = to_model * _closed_global(sk.find_bone(s["tip"])).origin
	var F: Vector3 = (T - W).normalized()
	var N: Vector3 = (Tc - T)                      # fingertips close towards the palm side
	N = (N - F * N.dot(F)).normalized()
	var length: float = W.distance_to(T)
	var k: float = float(s["length_m"]) * ws / max(length, 0.000001)
	# right hand: fingers -Z, palm faces -X; then the sheet's extra turn
	var src := Basis(F, N, F.cross(N))
	var dst := Basis(Vector3(0, 0, -1), Vector3(-1, 0, 0), Vector3(0, 0, -1).cross(Vector3(-1, 0, 0)))
	var turn := Basis.from_euler(Vector3(deg_to_rad(float(s["pitch_deg"])), deg_to_rad(float(s["yaw_deg"])), deg_to_rad(float(s["roll_deg"]))))
	turn = Basis.from_euler(trim_deg * (PI / 180.0)) * turn
	var b: Basis = turn * dst * src.inverse() * Basis.from_scale(Vector3(k, k, k))
	var palm_mid: Vector3 = (W + K) * 0.5
	var off: Array = s["palm_at_m"]
	var xf := Transform3D(b, (Vector3(float(off[0]), float(off[1]), float(off[2])) + trim_mm * 0.001) * ws - b * palm_mid)
	if side == "left":
		xf = Transform3D(Basis.from_scale(Vector3(-1, 1, 1)), Vector3.ZERO) * xf
	model.transform = xf
	fwd_v = (xf.basis * F).normalized()
	palm_v = (xf.basis * N).normalized()
	palm_c = xf * palm_mid

# Where this node must be so the hand's palm centre is at p, its open fingers point along f and its palm
# faces n (all world): used to put the hand on the shotgun (grip, pump) instead of on the controller.
func placed(p: Vector3, f: Vector3, n: Vector3) -> Transform3D:
	var a := f.normalized()
	var c := (n - a * n.dot(a)).normalized()
	var W := Basis(a, c.cross(a), c)
	var la := fwd_v
	var lc := (palm_v - la * palm_v.dot(la)).normalized()
	var L := Basis(la, lc.cross(la), lc)
	var b: Basis = W * L.inverse()
	return Transform3D(b, p - b * palm_c)

func _chain(n: Node) -> Transform3D:
	var xf := Transform3D.IDENTITY
	while n != null and n != model:
		if n is Node3D:
			xf = (n as Node3D).transform * xf
		n = n.get_parent()
	return xf

func _closed_global(i: int) -> Transform3D:
	var lookup := {}
	for f in fingers:
		for e in fingers[f]:
			lookup[e["i"]] = e
	var chain := []
	var j := i
	while j >= 0:
		chain.push_front(j)
		j = sk.get_bone_parent(j)
	var g := Transform3D.IDENTITY
	for b in chain:
		var rest: Transform3D = sk.get_bone_rest(b)
		if lookup.has(b):
			rest = Transform3D(Basis(lookup[b]["closed"]).scaled(rest.basis.get_scale()), lookup[b]["p1"])
		g = g * rest
	return g

# want: finger -> 0 (open, the model's base pose) .. 1 (the model's fist)
var _raised := Quaternion.IDENTITY
var _lift := 0.0

# Rotate the thumb chain towards the index side of the fist in skeleton space.
func _map_thumb() -> void:
	if fingers.thumb.size() < 2 or fingers.index.is_empty() or fingers.pinky.is_empty():
		return
	var first: int = fingers.thumb[0].i
	var base := sk.get_bone_global_rest(first)
	var tip := sk.get_bone_global_rest(fingers.thumb[-1].i).origin
	var across := sk.get_bone_global_rest(fingers.index[0].i).origin - sk.get_bone_global_rest(fingers.pinky[0].i).origin
	var turn := Quaternion((tip - base.origin).normalized(), across.normalized())
	var parent := sk.get_bone_global_rest(sk.get_bone_parent(first)).basis.orthonormalized().get_rotation_quaternion()
	_raised = parent.inverse() * turn * parent

func pose(want: Dictionary, dt: float, pose_id := "") -> void:
	if not ok:
		return
	var speed: float = float(_rig()["blend_speed"]["value"])
	var lift := 1.0 if pose_id == "thumbs_up" else (0.93 if pose_id == "burner" else 0.0)
	_lift = move_toward(_lift, lift, dt * speed)
	for f in fingers:
		var c: float = move_toward(curl[f], clamp(float(want.get(f, 0.0)), 0.0, 1.0), speed * dt)
		curl[f] = c
		for e in fingers[f]:
			var q := (e["rest"] as Quaternion).slerp(e["closed"], c)
			if f == "thumb" and e.i == fingers.thumb[0].i and _lift > 0.0:
				q = Quaternion.IDENTITY.slerp(_raised, _lift) * q
			sk.set_bone_pose_rotation(e["i"], q)
			sk.set_bone_pose_position(e["i"], (e["p0"] as Vector3).lerp(e["p1"], c))

# the index fingertip, for pressing buttons
func tip() -> Vector3:
	if not ok or tip_bone < 0:
		return global_position
	return sk.global_transform * sk.get_bone_global_pose(tip_bone).origin
