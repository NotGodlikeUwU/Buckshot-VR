# One VR hand: tracked controller, its inputs, motion history, the rigged hand (vr_righand.gd) and a laser.
extends Node3D

var rig = null
var side := "right"
var grip_node: Node3D = null     # palm pose (XRController3D "grip" in VR, plain Node3D in test mode)
var aim_node: Node3D = null      # pointing pose
var visual: Node3D = null       # the rigged hand (vr_righand.gd), fixed to the grip pose
var laser: MeshInstance3D = null
var pose_id := ""                # which finger_poses row the hand shows now
var holding = null               # what this hand holds (set by the game bridge): {"kind": ...}
var test_inputs := {}            # test mode: input name -> value

var _prev := {}                  # input name -> bool (last frame)
var _now := {}
var _hist: Array = []            # [{t, p (m, origin space), b (Basis)}]
var vel := Vector3.ZERO          # m/s, world axes
var ang_vel := 0.0               # deg/s
var hidden_by_game := false
var placed_at = null           # Transform3D: where a virtual "controller" is (e.g. on the pump); null = the real controller

func setup(r, s: String, vr: bool) -> void:
	rig = r
	side = s
	name = "hand_" + s
	if vr and not r.boot.test_mode:
		var g := XRController3D.new()
		g.tracker = &"left_hand" if s == "left" else &"right_hand"
		g.pose = &"grip"
		grip_node = g
		var a := XRController3D.new()
		a.tracker = g.tracker
		a.pose = &"aim"
		aim_node = a
	else:
		grip_node = Node3D.new()
		aim_node = Node3D.new()
	grip_node.name = "grip_" + s
	aim_node.name = "aim_" + s
	rig.origin.add_child(grip_node)
	rig.origin.add_child(aim_node)
	visual = load(rig.boot.base + "/vr_righand.gd").new()
	grip_node.add_child(visual)
	if not visual.build(rig.boot.base, rig.boot.D, side, rig.world_scale):
		rig.boot.log_line("the hand model could not be loaded")
	laser = MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(1, 1, 1)
	laser.mesh = bm
	var lm := StandardMaterial3D.new()
	lm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	lm.albedo_color = Color(1.0, 0.95, 0.8, 0.55)
	lm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	lm.no_depth_test = false
	laser.material_override = lm
	laser.visible = false
	laser.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	aim_node.add_child(laser)

func s() -> float:
	return rig.world_scale

# ---------- inputs ----------
func _raw_float(n: String) -> float:
	if test_inputs.has(n):
		return float(test_inputs[n])
	if grip_node is XRController3D:
		return (grip_node as XRController3D).get_float(n)
	return 0.0

func _raw_bool(n: String) -> bool:
	if test_inputs.has(n):
		return bool(test_inputs[n])
	if grip_node is XRController3D:
		return (grip_node as XRController3D).is_button_pressed(n)
	return false

func stick() -> Vector2:
	if test_inputs.has("primary"):
		return test_inputs["primary"]
	if grip_node is XRController3D:
		return (grip_node as XRController3D).get_vector2("primary")
	return Vector2.ZERO

func value(control_row) -> float:
	var n: String = control_row["openxr_input"]
	if control_row["kind"] == "bool":
		return 1.0 if _raw_bool(n) else 0.0
	var v := _raw_float(n)
	if v == 0.0 and n == "trigger":
		v = 1.0 if _raw_bool("trigger_click") else 0.0
	if v == 0.0 and n == "grip":
		v = 1.0 if _raw_bool("grip_click") else 0.0
	return v

var _consume_ax := false
var fist_active := false

func poll(controls: Dictionary) -> void:
	_prev = _now.duplicate()
	for id in controls:
		var row = controls[id]
		if row["hand"] != side or row["kind"] == "vec2":
			continue
		_now[id] = value(row) >= float(row["threshold"])
	var ax := _raw_bool("ax_button")
	_now["_ax"] = ax
	_now["_by"] = _raw_bool("by_button")
	fist_active = holding == null and _raw_bool("ax_touch") and down(trigger_id()) and down(grab_id())
	# Keep A consumed until release even if the player relaxes grip first.
	_consume_ax = ax and (_consume_ax or fist_active)
	if side == "right" and _consume_ax:
		_now["accept"] = false

func continue_pressed() -> bool:
	return (pressed("_ax") or pressed("_by") or pressed(trigger_id()) or pressed(grab_id())
		or pressed("kick") or pressed("recenter") or pressed("pause"))

func down(id: String) -> bool:
	return _now.get(id, false)

func pressed(id: String) -> bool:
	return _now.get(id, false) and not _prev.get(id, false)

func released(id: String) -> bool:
	return _prev.get(id, false) and not _now.get(id, false)

func grab_id() -> String:
	return "grab_" + side

func trigger_id() -> String:
	return "trigger_" + side

# ---------- motion ----------
func palm() -> Transform3D:
	return grip_node.global_transform

func tip() -> Vector3:
	# the index fingertip of the hand model
	if visual != null and visual.ok and visual.visible:
		return visual.tip()
	return grip_node.global_transform * Vector3(0, -0.01 * s(), -0.085 * s())

func ray() -> Array:
	var xf := aim_node.global_transform
	return [xf.origin, -xf.basis.z.normalized()]

func track(now_s: float) -> void:
	var xf := grip_node.global_transform
	_hist.append({"t": now_s, "p": xf.origin / s(), "b": xf.basis.orthonormalized()})
	while _hist.size() > 2 and now_s - _hist[0]["t"] > 0.12:
		_hist.pop_front()
	if _hist.size() >= 2:
		var a = _hist[0]
		var b = _hist[_hist.size() - 1]
		var dt: float = max(b["t"] - a["t"], 0.001)
		vel = (b["p"] - a["p"]) / dt
		var q: Quaternion = Quaternion(a["b"]).inverse() * Quaternion(b["b"])
		ang_vel = rad_to_deg(q.get_angle()) / dt

func haptic(amp: float, dur := 0.08) -> void:
	if amp <= 0.0:
		return
	if grip_node is XRController3D:
		(grip_node as XRController3D).trigger_haptic_pulse(&"haptic", 0.0, clamp(amp, 0.0, 1.0), dur, 0.0)

# ---------- visuals ----------
# Fingers: each follows its controller input (index = trigger, middle/ring/little = grip, thumb = touching
# the stick or buttons); the finger_poses sheet overrides that while holding something, typing your name,
# or for the middle finger (grip held, touching B/Y).
func _thumb_touch() -> bool:
	for n in ["primary_touch", "ax_touch", "by_touch", "thumbrest_touch", "primary_click", "ax_button", "by_button"]:
		if _raw_bool(n):
			return true
	return false

func _input_curl(f: String) -> float:
	var row = rig.boot.D.FINGERS[f]
	match row["input"]:
		"trigger":
			var v := _raw_float("trigger")
			if v < 0.05 and _raw_bool("trigger_touch"):
				v = float(row["touch_curl"])
			return v
		"grip":
			var g := _raw_float("grip")
			return max(g, 1.0 if _raw_bool("grip_click") else 0.0)
		"thumb_touch":
			return 1.0 if _thumb_touch() else float(row["touch_curl"])
	return 0.0

func _pose_row() -> Dictionary:
	var when := "free"
	if holding != null and holding.has("pose"):
		when = str(holding["pose"])      # the item sets the pose itself (held by its handle)
	elif holding != null:
		match str(holding.get("kind", "")):
			"gun":
				when = "gun"
			"fore", "rack":
				when = "pump"
			"bottle":
				when = "bottle"
			"cap":
				when = "cap"
			"cigarette":
				when = "cigarette"
			"phone_screen":
				when = "phone_screen"
			"cuffed":
				when = "cuffed"
			_:
				when = "holding"
	elif down(trigger_id()) and down(grab_id()):
		when = "fist" if fist_active else "thumbs_up"
	elif _raw_float("grip") >= 0.8 and _raw_bool("by_touch"):
		when = "middle_finger"
	elif rig.game != null and rig.game.wants_point():
		when = "typing"
	for k in rig.boot.D.FINGER_POSES:
		var r = rig.boot.D.FINGER_POSES[k]
		if r["when"] == when:
			return r
	return {}

func update_visual(dt := 0.016) -> void:
	if visual == null:
		return
	var row := _pose_row()
	pose_id = str(row.get("id", ""))
	var want := {}
	for f in rig.boot.D.FINGERS:
		var v = row.get(f, "input")
		want[f] = _input_curl(f) if str(v) == "input" else float(v)
	visual.pose(want, dt, pose_id)
	visual.visible = not hidden_by_game and visual.ok

# the hand sits where the game bridge puts it (on the pump), otherwise on the controller
func place_visual() -> void:
	if visual == null:
		return
	if placed_at != null:
		visual.global_transform = placed_at
	else:
		visual.transform = Transform3D.IDENTITY

func show_laser(on: bool, length_units: float) -> void:
	laser.visible = on
	if on:
		var w := 0.004 * s()
		laser.scale = Vector3(w, w, length_units)
		laser.position = Vector3(0, 0, -length_units * 0.5)
