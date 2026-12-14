# Bridge between the VR hands and Buckshot Roulette's own game logic (main scene and any scene with the
# game's interaction manager). Every action ends in the game's own functions, so rules, sounds,
# animations, achievements and saves are the game's.
extends Node

var rig = null
var D = null
var scene: Node = null
var im = null          # interaction manager
var ii = null          # item interaction
var itm = null         # item manager
var ss = null          # shotgun shooting
var cursor = null
var game_cam: Camera3D = null
var table_y := -INF
var alias_rows := {}   # interaction alias -> interactions row
var LASERABLE := ["poke_or_laser", "kick"]

# shotgun
var gun: Node3D = null
var gun_anim: AnimationPlayer = null
var fore: Node3D = null
var fore_alt: Node3D = null
var fore_rest := Vector3.ZERO
var fore_alt_rest := Vector3.ZERO
var pump_axis := Vector3(0, 0, 1)        # fore-end local back direction (unit) in its parent space
var pump_len := 1.0                       # game units of full fore-end travel
var muzzle_local := Vector3(0, 0, -1)
var up_local := Vector3.UP
var grip_local := Vector3.ZERO
var gun_hand = null
var support_hand = null
var support_start := Vector3.ZERO
var has_gun := false
var fired := false
var _pump_back := false
var pump_done := false
var waiting_pump := false
var _gated_anim := ""
var _gun_blend := 0.0
var _gun_last := Transform3D.IDENTITY
var _gun_smoothed := Transform3D.IDENTITY   # the gun eased toward the hand, filtering jitter
var _gun_snap := false                     # snap straight to the hand the frame it is taken
var _gun_hands: Array = []      # [MeshInstance3D, was_visible]
var _hid_gun_hands := false     # the mod hid them while the gun was yours
var dealer_head: VisualInstance3D = null
var gun_scale := Vector3.ONE
var _trigger_armed := true
var _fired_at := -10.0
var _foley: Array = []                 # [AudioStream] gun-handling sounds
var _foley_player: AudioStreamPlayer = null
var _foley_cool := 0.0

# items
var hold = null       # {"hand", "node", "offset", "orig", "row", "started", "anim_seen", "pauses_done", ...}
var carry = null      # {"hand", "node", "offset"}
var item_parent: Node3D = null
var item_parent_orig := Transform3D.IDENTITY
var anim_items: AnimationPlayer = null
var _paused_for := ""

# doors / kick
var leg: MeshInstance3D = null
var leg_track: Array = []   # [Transform3D relative to the body] sampled from the game's own kick
var kick_t := -1.0
var _kick_done := false
var _poke_cool := {}
var _door_branches: Array = []
var _type_branches: Array = []
var poke_count := 0
var _door_open_now = null
var _door_check_t := 0.0

func setup(r) -> void:
	rig = r
	D = r.D
	scene = r.scene
	game_cam = r.game_cam
	var m := scene.get_node_or_null("standalone managers")
	if m:
		im = m.get_node_or_null("interaction manager")
		ii = m.get_node_or_null("item interaction")
		itm = m.get_node_or_null("item manager")
		ss = m.get_node_or_null("shotgun shooting")
		cursor = m.get_node_or_null("cursor manager")
	for k in D.INTERACTIONS:
		var row = D.INTERACTIONS[k]
		if row["alias"] != "":
			alias_rows[row["alias"]] = row
	_setup_shotgun()
	if ii:
		anim_items = ii.get("animator_playerHands")
	if gun:
		_setup_rack_sounds()
		_setup_gun_foley()
	item_parent = scene.get_node_or_null("player item interaction parent")
	if item_parent:
		item_parent_orig = item_parent.global_transform
	var top := scene.get_node_or_null("tabletop parent/main tabletop")
	if top is VisualInstance3D:
		table_y = ((top as VisualInstance3D).global_transform * (top as VisualInstance3D).get_aabb()).end.y
	elif gun:
		table_y = gun.global_position.y
	_setup_leg()
	_setup_pills()
	_dump_scripts()
	_audio_reset()
	_index_sound_nodes()
	if rig.boot.clips != null and ResourceLoader.exists("res://audio/player use burner phone.ogg"):
		rig.boot.clips.request("phone", load("res://audio/player use burner phone.ogg"), 6.14, 0.56)
	rig.boot.log_line("game bridge: interaction=%s items=%s shotgun=%s leg=%s table_y=%.2f" % [im != null, ii != null, gun != null, leg != null, table_y])

func s() -> float:
	return rig.world_scale

# ---------- the game's interaction branches ----------
func branch_of(collider: Object) -> Variant:
	if collider == null or not (collider is Node):
		return null
	var parent: Node = (collider as Node).get_parent()
	if parent == null:
		return null
	for c in parent.get_children():
		if "interactionAlias" in c and "interactionAllowed" in c:
			return c
	return null

func row_of(branch) -> Variant:
	if branch == null:
		return null
	if branch.get("isGrid"):
		return D.INTERACTIONS["grid_slot"]
	return alias_rows.get(branch.interactionAlias, null)

func allowed(branch) -> bool:
	if branch == null:
		return false
	if cursor != null and not cursor.cursor_visible:
		return false
	if not (branch.interactionAllowed and not branch.interactionInvalid):
		return false
	# the game hides some things without switching their buttons off (the waiver machine's Enter key):
	# a thing you can't see, or whose collider is switched off, can't be used
	var parent: Node = branch.get_parent()
	if parent is Node3D and not (parent as Node3D).is_visible_in_tree() and not str(parent.name).begins_with("trig"):
		return false      # (the game's trig_ zones are invisible by design)
	var any_on := false
	var any_col := false
	for c in parent.get_children():
		if c is CollisionObject3D:
			any_col = true
			if (c as CollisionObject3D).collision_layer != 0:
				any_on = true
	return any_on or not any_col

func clear_ray() -> void:
	if game_cam:
		game_cam.set("result", {})
	if im:
		im.CheckPickupLerp()
		im.CheckInteractionBranch()

func click_collider(col: Object) -> bool:
	if im == null or game_cam == null:
		return false
	game_cam.set("result", {"collider": col, "position": (col as Node3D).global_position if col is Node3D else Vector3.ZERO})
	im.CheckPickupLerp()
	im.CheckInteractionBranch()
	var b = im.activeInteractionBranch
	var ok: bool = b != null and b.interactionAllowed and not b.interactionInvalid
	if ok:
		var key_name: String = str(b.get("signatureButton_letterAlias")) + str(b.get("signatureButton_specialAlias")) if b.interactionAlias == "signature machine button" else ""
		rig.boot.log_line("interact: %s %s" % [b.interactionAlias if b.interactionAlias != "" else ("grid %d" % b.gridIndex), key_name])
		if b.interactionAlias == "briefcase intake":
			_box_opened = true      # however it was opened (grip, laser): the item comes to a hand
			_box_opened_at = Time.get_ticks_msec() / 1000.0
		im.MainInteractionEvent()
	clear_ray()
	return ok

func _space() -> PhysicsDirectSpaceState3D:
	return rig.get_world_3d().direct_space_state

func laser_target(o: Vector3, d: Vector3) -> Variant:
	if im == null:
		return null
	var q := PhysicsRayQueryParameters3D.create(o, o + d * 8.0 * s())
	q.collision_mask = 0xFFFFFFFF & ~rig.WALK_LAYER
	q.collide_with_areas = true
	var r := _space().intersect_ray(q)
	if r.is_empty():
		return null
	var b = branch_of(r["collider"])
	var row = row_of(b)
	if row == null or not allowed(b) or not (row["vr_method"] in LASERABLE):
		return null
	return {"collider": r["collider"], "dist": o.distance_to(r["position"]), "branch": b}

func click(hit, hand) -> void:
	if click_collider(hit["collider"]):
		hand.haptic(0.3)

func _near_branches(p: Vector3, radius_m: float) -> Array:
	var q := PhysicsShapeQueryParameters3D.new()
	var sp := SphereShape3D.new()
	sp.radius = radius_m * s()
	q.shape = sp
	q.transform = Transform3D(Basis.IDENTITY, p)
	q.collision_mask = 0xFFFFFFFF & ~rig.WALK_LAYER
	q.collide_with_areas = true
	var out := []
	for r in _space().intersect_shape(q, 32):
		var b = branch_of(r["collider"])
		var row = row_of(b)
		if row != null and allowed(b):
			var c: Node3D = r["collider"]
			var dist := _dist_to_collider(c, p) / s()
			if dist <= float(row["reach_m"]) + 0.02:
				out.append({"collider": c, "branch": b, "row": row, "dist": dist})
	out.sort_custom(func(a, b2): return a["dist"] < b2["dist"])
	return out

func _dist_to_collider(c: Node3D, p: Vector3) -> float:
	var best := c.global_position.distance_to(p)
	for ch in c.get_children():
		if ch is CollisionShape3D and ch.shape != null:
			var cs: CollisionShape3D = ch
			var local := cs.global_transform.affine_inverse() * p
			var box := AABB()
			if cs.shape is BoxShape3D:
				box = AABB(-(cs.shape as BoxShape3D).size * 0.5, (cs.shape as BoxShape3D).size)
			elif cs.shape is SphereShape3D:
				var rr: float = (cs.shape as SphereShape3D).radius
				box = AABB(-Vector3(rr, rr, rr), Vector3(rr, rr, rr) * 2.0)
			elif cs.shape is ConcavePolygonShape3D or cs.shape is ConvexPolygonShape3D:
				box = _shape_box(cs.shape)
			var cl := Vector3(clamp(local.x, box.position.x, box.end.x), clamp(local.y, box.position.y, box.end.y), clamp(local.z, box.position.z, box.end.z))
			best = min(best, (cs.global_transform * cl).distance_to(p))
	return best

func _collider_mid(c: Node3D) -> Vector3:
	for ch in c.get_children():
		if ch is CollisionShape3D and ch.shape != null:
			var cs: CollisionShape3D = ch
			if cs.shape is ConcavePolygonShape3D or cs.shape is ConvexPolygonShape3D:
				return cs.global_transform * _shape_box(cs.shape).get_center()
			return cs.global_position
	return c.global_position

# the bounds of a mesh-shaped collider (the name keys, doors), measured once
var _box_cache := {}
func _shape_box(sh: Shape3D) -> AABB:
	if _box_cache.has(sh):
		return _box_cache[sh]
	var pts: PackedVector3Array = sh.get_faces() if sh is ConcavePolygonShape3D else (sh as ConvexPolygonShape3D).points
	var box := AABB(pts[0], Vector3.ZERO) if pts.size() > 0 else AABB()
	for v in pts:
		box = box.expand(v)
	_box_cache[sh] = box
	return box

# ---------- per frame ----------
var game_dt := 0.0      # game time that passed this frame (set by the rig: real time x the game's speed)
var _speed_mgr: Node = null

func tick(dt: float, now_s: float) -> void:
	_update_targets(now_s)
	var reach: Dictionary = D.ASSIST["reach"]["value"]
	for h in [rig.left, rig.right]:
		if h.pressed(h.grab_id()):
			_grip_at[h] = now_s
			_try_at[h] = now_s
			_grab(h)
		elif h.released(h.grab_id()):
			_release(h)
		elif h.down(h.grab_id()) and h.holding == null and _target.get(h) != null and _held_grab_ok(h, now_s, reach):
			_try_at[h] = now_s
			_grab(h)
	_poke(now_s)
	_tick_shotgun(dt, now_s)
	_tick_gun_foley(dt)
	_tick_items(now_s)
	_tick_falling(dt)
	_tick_pills(dt, now_s)
	_tick_carry()
	_tick_kick(dt)
	_item_sounds_tick()
	_tick_camera()
	_sound_watch(now_s)

# Holding grip with an empty hand still takes things: whatever the hand touches; anything it points at
# within grab_buffer_s of pressing grip (the press came a moment before the game allowed it); and the
# shotgun or the item box for as long as grip is held (retrying, as the game hands them over only when
# it is your turn). The middle-finger gesture (grip + touching B/Y) takes nothing.
var _grip_at := {}
var _try_at := {}
func _held_grab_ok(h, now_s: float, reach: Dictionary) -> bool:
	if h._raw_bool("by_touch"):
		return false
	if now_s - float(_try_at.get(h, -10.0)) < float(reach["retry_s"]):
		return false
	var t: Dictionary = _target[h]
	if t["dist"] <= float(reach["grab_while_held_m"]):
		return true
	if now_s - float(_grip_at.get(h, -10.0)) <= float(reach["grab_buffer_s"]):
		return true
	var row = t["row"]
	if row["vr_method"] == "grab_shotgun":
		return true
	return row["alias"] == "briefcase intake" and carry == null and not _box_opened

func _grab(h) -> void:
	if hold != null and (hold["row"]["id"] in ["burner_phone", "expired_medicine"] or hold.has("carrot")):
		return  # reserve the second grip for the held item
	# 0. the pill bottle's cap, with the hand that isn't holding the bottle
	if _pill_hand != null and h != _pill_hand and _pill_try_cap(h):
		return
	# 1. the shotgun the game has handed you (re-grab), or its fore-end with the other hand
	if has_gun and gun:
		if gun_hand == null and support_hand != h:
			var gp: Vector3 = gun.global_transform * grip_local
			var to_g: Vector3 = gp - h.palm().origin
			var reach: Dictionary = D.ASSIST["reach"]["value"]
			if to_g.length() / s() <= 0.3 or (to_g.length() / s() <= float(reach["max_m"]) and rad_to_deg((h.ray()[1] as Vector3).angle_to(to_g)) <= float(reach["cone_deg"])):
				_hold_gun(h)
				return
		if gun_hand != null and gun_hand != h and h.palm().origin.distance_to(fore_center()) / s() <= float(D.SHOTGUN["two_hand_reach"]["value"]) * 1.5:
			support_hand = h
			support_start = h.palm().origin
			_pump_back = false
			h.holding = {"kind": "fore"}
			h.haptic(0.4)
			rig.boot.log_line("other hand on the pump")
			return
	# 2. what your hand touches or points at (highlighted): it comes into your hand
	var t = _target.get(h)
	if t == null:
		return
	var row = t["row"]
	match row["vr_method"]:
		"grab_shotgun":
			if click_collider(t["collider"]):
				has_gun = true
				fired = false
				pump_done = false
				_hold_gun(h)
		"grab_item":
			_begin_hold(h, t["branch"], true)
		"grab_pills":
			_pill_take(h)
		"grab_click":
			if click_collider(t["collider"]):
				h.haptic(0.4)
				if row["alias"] == "briefcase intake":
					_carry_owner = h

# ---------- reach: the thing each empty hand would take, highlighted ----------
var _target := {}            # hand -> {"collider", "branch", "row", "dist" (m)} or null
var _hovered = null          # collider shown with the game's own hover
var _glowing: Array = []     # [MeshInstance3D]
var _glow_mat: StandardMaterial3D = null
const GRAB_METHODS := ["grab_shotgun", "grab_item", "grab_click", "grab_pills"]

func _update_targets(now_s: float) -> void:
	var reach: Dictionary = D.ASSIST["reach"]["value"]
	for h in [rig.left, rig.right]:
		_target[h] = null
		if h.holding != null:
			continue
		var r: Array = h.ray()
		var o: Vector3 = h.palm().origin
		var dir: Vector3 = r[1]
		var best = null
		var best_score := INF
		var seen := {}
		for c in _reach_hits(o, dir, reach):
			var col: Node3D = c
			if seen.has(col):
				continue
			seen[col] = true
			var b = branch_of(col)
			var row = row_of(b)
			if row == null or not (row["vr_method"] in GRAB_METHODS) or not allowed(b):
				continue
			if row["vr_method"] == "grab_shotgun" and (hold != null or carry != null):
				continue      # the game's own rule: an item in hand first, or the gun
			if row["vr_method"] == "grab_item" and has_gun:
				continue
			if row["vr_method"] == "grab_pills" and (_pill_hand != null or _pill_using):
				continue      # already in your hand
			var d: float = _dist_to_collider(col, o) / s()
			var to: Vector3 = _collider_mid(col) - o
			var ang: float = rad_to_deg(dir.angle_to(to)) if to.length() > 0.001 else 0.0
			var score := INF
			if d <= float(reach["near_m"]):
				score = d
			elif ang <= float(reach["cone_deg"]) and d <= float(reach["max_m"]):
				score = 1.0 + ang / float(reach["cone_deg"]) + d * 0.5
			if score < best_score:
				best_score = score
				best = {"collider": col, "branch": b, "row": row, "dist": d}
		_target[h] = best
	_show_highlight(now_s)

func _reach_hits(o: Vector3, dir: Vector3, reach: Dictionary) -> Array:
	var out := []
	var space := _space()
	var mask: int = 0xFFFFFFFF & ~rig.WALK_LAYER
	var q := PhysicsShapeQueryParameters3D.new()
	q.collision_mask = mask
	q.collide_with_areas = true
	var sp := SphereShape3D.new()
	sp.radius = float(reach["near_m"]) * s()
	q.shape = sp
	q.transform = Transform3D(Basis.IDENTITY, o)
	for r in space.intersect_shape(q, 32):
		out.append(r["collider"])
	var cap := CapsuleShape3D.new()
	var length: float = float(reach["max_m"]) * s()
	cap.radius = float(reach["ray_radius_m"]) * s()
	cap.height = length
	q.shape = cap
	var up := dir.normalized()
	var side := up.cross(Vector3.UP if abs(up.y) < 0.9 else Vector3.RIGHT).normalized()
	q.transform = Transform3D(Basis(side, up, side.cross(up)), o + up * length * 0.5)
	for r in space.intersect_shape(q, 32):
		out.append(r["collider"])
	return out

func _show_highlight(now_s: float) -> void:
	var cols := []
	for h in [rig.right, rig.left]:
		if _target.get(h) != null and not (_target[h]["collider"] in cols):
			cols.append(_target[h]["collider"])
	# the game's own hover (the thing lifts a little and its description shows) for the first one
	var first = cols[0] if cols.size() > 0 else null
	if first != _hovered:
		_hovered = first
		if game_cam:
			game_cam.set("result", {"collider": first, "position": first.global_position} if first != null else {})
		if im:
			im.CheckPickupLerp()
			im.CheckInteractionBranch()
	# and a soft glow on every highlighted thing
	var g: Dictionary = D.ASSIST["glow"]["value"]
	if _glow_mat == null:
		_glow_mat = StandardMaterial3D.new()
		_glow_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_glow_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_glow_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		_glow_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	var cc: Array = g["color"]
	var a: float = float(g["alpha"]) * (0.65 + 0.35 * sin(now_s * TAU * float(g["pulse_hz"])))
	_glow_mat.albedo_color = Color(cc[0], cc[1], cc[2], a)
	var want := []
	for c in cols:
		var root: Node = (c as Node).get_parent()
		for mi in root.find_children("*", "MeshInstance3D", true, false):
			if want.size() < 40:
				want.append(mi)
		if root is MeshInstance3D:
			want.append(root)
	for mi in _glowing:
		if is_instance_valid(mi) and not (mi in want):
			(mi as MeshInstance3D).material_overlay = null
	for mi in want:
		(mi as MeshInstance3D).material_overlay = _glow_mat
	_glowing = want

func _release(h) -> void:
	if h == gun_hand:
		gun_hand = null
		h.holding = null
		h.placed_at = null
		_gun_blend = 1.0
		_drop_support()
	elif h == support_hand:
		_drop_support()
	elif hold != null and hold["hand"] == h:
		if not hold["started"] and hold.has("dose") and hold.dose.pill != null:
			hold.dose.released = true
			hold["node"].visible = false
			h.holding = null
			return
		if not hold["started"]:
			if hold.has("carrot") and hold.carrot.stick != null:
				hold.carrot.released = true
				hold["node"].visible = false
				h.holding = null
			else:
				_cancel_hold()
	elif carry != null and carry["hand"] == h:
		_drop_carry()
	elif _rack != null and _rack["hand"] == h:
		_end_rack()
	elif h == _pill_hand:
		if not _pill_using:
			_pill_put_back()
	elif h == _pill_cap_hand and not _pill_open:
		_pill_cap_hand = null      # the twists so far count; grip the cap again to turn it further
		h.holding = null

# Buttons pressed with the fingertip (the index finger of the pointing hand while typing your name). A key
# fires once when the fingertip touches it and again only after the finger has left it, so double
# letters need two presses and resting on a key doesn't repeat it.
func _poke(now_s: float) -> void:
	var touch_m := 0.012
	var leave_m := 0.03
	for h in [rig.left, rig.right]:
		var tip: Vector3 = h.tip()
		var held = _poke_cool.get(h, null)     # [collider, time] of the key this finger is on
		if held != null:
			if not is_instance_valid(held[0]) or _dist_to_collider(held[0], tip) / s() > leave_m:
				_poke_cool.erase(h)
			else:
				continue
		if h.holding != null or h.down(h.grab_id()):
			continue
		# keys' touch areas overlap (Enter's covers part of its neighbours): of the keys the fingertip
		# touches, the one whose middle is nearest wins
		var pick = null
		var pick_d := INF
		for c in _near_branches(tip, leave_m):
			if c["row"]["vr_method"] != "poke_or_laser" or c["dist"] > touch_m:
				continue
			var mid_d: float = _collider_mid(c["collider"]).distance_to(tip)
			if mid_d < pick_d:
				pick_d = mid_d
				pick = c
		if pick != null:
			_poke_cool[h] = [pick["collider"], now_s]
			if click_collider(pick["collider"]):
				poke_count += 1
				h.haptic(0.5, 0.04)
			return

# the hand points its index finger while there are keys to type on (the waiver's name machine)
# whether the room's pointers may show now (Heaven: only once RETRY and EXIT can be pressed)
func lasers_allowed() -> bool:
	if scene != null and scene.name == "heaven":
		var hm := scene.get_node_or_null("standalone managers/heaven manager")
		if hm == null:
			return false
		var arr = hm.get("buttonArray")
		return arr is Array and (arr as Array).size() > 0 and arr[0] != null and bool(arr[0].get("isActive"))
	return true

func wants_point() -> bool:
	for b in _type_branches:
		if is_instance_valid(b) and allowed(b):
			return true
	return false

# ---------- shotgun ----------
func _setup_shotgun() -> void:
	gun = scene.get_node_or_null(D.SHOTGUN["gun_root"]["node"])
	if gun == null:
		return
	gun_anim = scene.get_node_or_null(D.SHOTGUN["animator"]["node"])
	fore = scene.get_node_or_null(D.SHOTGUN["fore_end"]["node"])
	fore_alt = scene.get_node_or_null(D.SHOTGUN["fore_end_alt"]["node"])
	if fore:
		fore_rest = fore.position
	if fore_alt:
		fore_alt_rest = fore_alt.position
	dealer_head = scene.get_node_or_null(D.SHOTGUN["dealer_target"]["node"]) as VisualInstance3D
	gun_scale = gun.global_transform.basis.get_scale()
	# Where the hand grips the gun: the Dealer's own right hand on the gun model.
	var gh := scene.get_node_or_null("tabletop parent/shotgun main parent/shotgun parent new/dealer hand_shotgun right") as MeshInstance3D
	var gl := scene.get_node_or_null("tabletop parent/shotgun main parent/shotgun parent new/shotgun-forearm_003/dealer hand shotgun_left") as MeshInstance3D
	for mh in [gh, gl]:
		if mh:
			_gun_hands.append([mh, mh.visible])
	if gh:
		grip_local = gun.global_transform.affine_inverse() * (gh.global_transform * gh.get_aabb().get_center())
	# Barrel direction: from the game's own "player shoot dealer" pose, which points at the Dealer.
	if gun_anim and gun_anim.has_animation("player shoot dealer") and dealer_head:
		var a: Animation = gun_anim.get_animation("player shoot dealer")
		var pos = _sample(a, ".:position", a.length)
		var rot = _sample(a, ".:rotation", a.length)
		if pos != null and rot != null:
			var parent_xf: Transform3D = (gun.get_parent() as Node3D).global_transform
			var g := parent_xf * Transform3D(Basis.from_euler(rot).scaled(gun.scale), pos)
			var to_dealer: Vector3 = (_aabb_center(dealer_head) - g.origin).normalized()
			muzzle_local = _best_axis(g.basis.orthonormalized().inverse() * to_dealer)
			var upl := _best_axis(g.basis.orthonormalized().inverse() * Vector3.UP, muzzle_local)
			up_local = upl
	# Pump travel: from the game's own eject animation (fore-end keys).
	if gun_anim and gun_anim.has_animation("player eject shell") and fore:
		var a2: Animation = gun_anim.get_animation("player eject shell")
		var ti := a2.find_track(NodePath("shotgun parent new/shotgun-forearm_003:position"), Animation.TYPE_VALUE)
		if ti >= 0:
			var far := fore_rest
			for k in a2.track_get_key_count(ti):
				var v: Vector3 = a2.track_get_key_value(ti, k)
				if v.distance_to(fore_rest) > far.distance_to(fore_rest):
					far = v
			if far.distance_to(fore_rest) > 0.0001:
				pump_axis = (far - fore_rest).normalized()
				pump_len = far.distance_to(fore_rest)
	_setup_shell_follow()
	if gun_anim:
		rig.boot.log_line("gun animations: %s" % ", ".join(gun_anim.get_animation_list()))
	rig.boot.log_line("shotgun: muzzle %s up %s grip %s pump %s x %.3f" % [muzzle_local, up_local, grip_local, pump_axis, pump_len])

# The game's own rack sounds, taken from its eject animation; the animations' own rack sound tracks are
# switched off so only your hand makes them.
var _rack_back: AudioStream = null
var _rack_fwd: AudioStream = null
var _rack_player: AudioStreamPlayer = null

func _setup_rack_sounds() -> void:
	var rs: Dictionary = D.SHOTGUN["rack_sounds"]["value"]
	var bus := "Master"
	var sp := scene.get_node_or_null("speaker parent/rack shotgun_animator")
	if sp and "bus" in sp:
		bus = sp.bus
	if gun_anim and gun_anim.has_animation(rs["anim"]):
		var a: Animation = gun_anim.get_animation(rs["anim"])
		var best_b := INF
		var best_f := INF
		for t in a.get_track_count():
			if a.track_get_type(t) != Animation.TYPE_AUDIO:
				continue
			for k in a.track_get_key_count(t):
				var kt := a.track_get_key_time(t, k)
				var st: AudioStream = a.audio_track_get_key_stream(t, k)
				if abs(kt - float(rs["back_at"])) < best_b:
					best_b = abs(kt - float(rs["back_at"]))
					_rack_back = st
				if abs(kt - float(rs["forward_at"])) < best_f:
					best_f = abs(kt - float(rs["forward_at"]))
					_rack_fwd = st
	var players := [gun_anim]
	if anim_items:
		players.append(anim_items)
	for ap in players:
		for an in D.SHOTGUN["mute_rack_tracks"]["value"]:
			if ap and ap.has_animation(an):
				var a2: Animation = ap.get_animation(an)
				for t in a2.get_track_count():
					if a2.track_get_type(t) == Animation.TYPE_AUDIO and str(a2.track_get_path(t)).ends_with("rack shotgun_animator"):
						a2.track_set_enabled(t, false)
	# the gun pose the game's shell path is made for (its own eject pose when the shell leaves)
	if gun_anim.has_animation("player eject shell"):
		var ea: Animation = gun_anim.get_animation("player eject shell")
		var ep = _sample(ea, ".:position", 1.6)
		var er = _sample(ea, ".:rotation", 1.6)
		if ep != null and er != null:
			_shell_ref = (gun.get_parent() as Node3D).global_transform * Transform3D(Basis.from_euler(er).scaled(gun.scale), ep)
			_shell_ref_ok = true
	# the game's own pick-up / shoot / eject animations never move the gun: only your hands do
	for an in D.SHOTGUN["no_game_motion"]["value"]:
		if gun_anim.has_animation(an):
			var a4: Animation = gun_anim.get_animation(an)
			for t in a4.get_track_count():
				var tp := str(a4.track_get_path(t))
				if tp == ".:position" or tp == ".:rotation":
					a4.track_set_enabled(t, false)
	# the game's own gun-handling animations play no sound or light of their own (your hands do the handling)
	var sh: Dictionary = D.SHOTGUN["silent_handling"]["value"]
	for an in sh["anims"]:
		if gun_anim and gun_anim.has_animation(an):
			var a3: Animation = gun_anim.get_animation(an)
			for t in a3.get_track_count():
				var is_audio: bool = a3.track_get_type(t) == Animation.TYPE_AUDIO and "audio" in sh["tracks"]
				var is_light: bool = "light_barrel" in sh["tracks"] and str(a3.track_get_path(t)).contains("light_barrel")
				if is_audio or is_light:
					a3.track_set_enabled(t, false)
	_rack_player = AudioStreamPlayer.new()
	_rack_player.bus = bus
	_rack_player.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_rack_player)

func _rack_sound(back: bool) -> void:
	var st: AudioStream = _rack_back if back else _rack_fwd
	if st == null or _rack_player == null:
		return
	_rack_player.stream = st
	_rack_player.pitch_scale = randf_range(0.95, 1.05)
	_rack_player.play()

# the gun's own handling sounds (foley), read from the game's animations; played when you move or shake it
func _setup_gun_foley() -> void:
	var seen := {}
	var bus := "Master"
	var sp := scene.get_node_or_null("speaker parent/rack shotgun_animator")
	if sp and "bus" in sp:
		bus = sp.bus
	for ap in [gun_anim, anim_items]:
		if ap == null:
			continue
		var apl := ap as AnimationPlayer
		for an in apl.get_animation_list():
			var a: Animation = apl.get_animation(an)
			for t in a.get_track_count():
				if a.track_get_type(t) != Animation.TYPE_AUDIO:
					continue
				for k in a.track_get_key_count(t):
					var st: AudioStream = a.audio_track_get_key_stream(t, k)
					if st != null and st.resource_path.contains("foley") and not seen.has(st.resource_path):
						seen[st.resource_path] = true
						_foley.append(st)
	if _foley.is_empty():
		rig.boot.log_line("gun foley: none found")
		return
	_foley_player = AudioStreamPlayer.new()
	_foley_player.bus = bus
	_foley_player.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_foley_player)
	rig.boot.log_line("gun foley: %d sounds on the %s bus" % [_foley.size(), bus])

func _tick_gun_foley(dt: float) -> void:
	if _foley_player == null or _foley.is_empty():
		return
	if not has_gun or gun_hand == null:
		return
	_foley_cool -= dt
	if _foley_cool > 0.0:
		return
	var cfg: Dictionary = D.SHOTGUN["gun_foley"]["value"]
	if gun_hand.vel.length() < float(cfg["min_speed"]) and gun_hand.ang_vel < float(cfg["min_ang"]):
		return
	_foley_player.stream = _foley[randi() % _foley.size()]
	_foley_player.pitch_scale = randf_range(0.95, 1.05)
	_foley_player.play()
	_foley_cool = float(cfg["cool_s"])

# The shell flies out of the gun where it is in your hands: for its first moments it follows the game's own
# eject path, moved from where the game holds the gun to where your hands hold it; then it flies on by
# itself and falls onto the table (or the floor), instead of following the game's path to the table's spot.
var _shell_node: Node3D = null
var _shell_anim: AnimationPlayer = null
var _shell_follow_t := 0.0
var _shell = null          # {"corr", "phase", "prev", "prev_t", "vel", "pos", "basis", "axis", "t_ms"}
var _table_box := AABB()
var _shell_ref := Transform3D.IDENTITY
var _shell_ref_ok := false
var _shell_was_playing := false
var _shell_pending := false
var _shell_rest_y := INF
var _shell_rest_pos := Vector3.ZERO
var _shell_rest := Basis.IDENTITY   # how the game lays the shell down at the end of its path

func _setup_shell_follow() -> void:
	var row = D.SHOTGUN["shell_follow"]
	_shell_node = scene.find_child(row["node"], true, false) as Node3D
	if _shell_node:
		_shell_anim = _shell_node.get_node_or_null("animator_ejecting shell player") as AnimationPlayer
		_shell_rest = _shell_node.global_transform.basis
		if _shell_anim and _shell_anim.has_animation("ejecting shell_player1"):
			var a: Animation = _shell_anim.get_animation("ejecting shell_player1")
			var rot = _sample(a, ".:rotation", a.length)
			if rot != null:
				_shell_rest = (_shell_node.get_parent() as Node3D).global_transform.basis * Basis.from_euler(rot).scaled(_shell_node.scale)
			var rp = _sample(a, ".:position", a.length)
			if rp != null and rot != null:
				_shell_rest_pos = (_shell_node.get_parent() as Node3D).global_transform * (rp as Vector3)      # where the game lays it on the cloth
				_shell_rest_y = _shell_rest_pos.y
				rig.boot.log_line("shell rest on the table: %s" % _shell_rest_pos)
	var top := scene.get_node_or_null("tabletop parent/main tabletop") as VisualInstance3D
	if top:
		_table_box = top.global_transform * top.get_aabb()

# the floor under the table: the game's walk floor (the mod's walk collision) when there is one, else
# a table's height below the table top
func _floor_y() -> float:
	var q := PhysicsRayQueryParameters3D.create(_table_box.get_center() + Vector3(_table_box.size.x * 0.5 + 0.3 * s(), 0, 0), _table_box.get_center() + Vector3(_table_box.size.x * 0.5 + 0.3 * s(), -3.0 * s(), 0))
	var r := _space().intersect_ray(q)
	if not r.is_empty() and (r["position"] as Vector3).y < _table_box.end.y - 0.3 * s():
		return (r["position"] as Vector3).y
	return _table_box.end.y - 0.74 * s()

# a shell the game already ejected by itself pops out of your gun's port: up and out to the right
func _shell_pop() -> void:
	_shell_pending = false
	if _shell_node == null or gun == null:
		return
	var t := gun.global_transform
	var md := _muzzle_dir()
	var gup := (t.basis.orthonormalized() * up_local).normalized()
	var rgt := md.cross(gup).normalized()
	var v := float(D.SHOTGUN["shell_follow"]["value"]["pop_speed_m"]) * s()
	_shell_node.visible = true
	_shell_follow_t = 15.0
	_shell = {"corr": Transform3D.IDENTITY, "phase": "fly", "t_ms": Time.get_ticks_msec(),
		"pos": t * grip_local + md * 0.12 * s() + gup * 0.03 * s(), "basis": _shell_node.global_transform.basis,
		"axis": Vector3(randf_range(-1, 1), randf_range(-1, 1), randf_range(-1, 1)).normalized(),
		"vel": (rgt * 0.8 + gup * 0.6 + Vector3.UP * 0.6) * v}
	rig.boot.log_line("shell pops out of the gun")

func _shell_start() -> void:
	_shell_follow_t = float(D.SHOTGUN["shell_follow"]["value"]["follow_s"])
	_shell = {"corr": null, "phase": "wait", "t_ms": Time.get_ticks_msec()}

# where the gun is drawn this frame vs where the game's animation put it (read before the mod moves it)
func _shell_tick(game_gun: Transform3D) -> void:
	if _shell == null or _shell_node == null:
		return
	var now_ms := Time.get_ticks_msec()
	var dt: float = clamp((now_ms - int(_shell["t_ms"])) / 1000.0, 0.0, 0.05)
	_shell["t_ms"] = now_ms
	if _shell["corr"] == null:
		var drawn := game_gun
		if has_gun and gun_hand != null:
			drawn = _gun_target()
		elif _rack_freeze != null and is_instance_valid(_rack_freeze["node"]):
			drawn = ((_rack_freeze["node"] as Node3D).get_parent() as Node3D).global_transform * (_rack_freeze["xf"] as Transform3D)
		var ref := game_gun
		if _shell_ref_ok and _rack_freeze == null:
			ref = _shell_ref      # the game's shell path belongs to its own eject pose, wherever the gun is now
		_shell["corr"] = drawn * ref.affine_inverse()
	var corr: Transform3D = _shell["corr"]
	var playing: bool = _shell_anim != null and _shell_anim.is_playing()
	match _shell["phase"]:
		"wait":
			_shell_follow_t -= dt
			if playing:
				_shell["phase"] = "follow"
				_shell_follow_t = 15.0
			elif _shell_follow_t <= 0.0:
				_shell = null
			return
		"follow":
			var g: Transform3D = _shell_node.global_transform        # the game's own path this frame
			var ta := _shell_anim.current_animation_position if playing else 1.0
			if _shell.has("prev") and ta > float(_shell["prev_t"]) + 0.0001:
				_shell["vel"] = corr.basis * (g.origin - (_shell["prev"] as Vector3)) / (ta - float(_shell["prev_t"]))
			_shell["prev"] = g.origin
			_shell["prev_t"] = ta
			var drawn: Transform3D = corr * g
			_shell_node.global_transform = drawn
			if ta >= 0.2 or not playing:
				_shell["phase"] = "fly"
				_shell["pos"] = drawn.origin
				_shell["basis"] = drawn.basis
				_shell["axis"] = Vector3(randf_range(-1, 1), randf_range(-1, 1), randf_range(-1, 1)).normalized()
				if not _shell.has("vel"):
					_shell["vel"] = Vector3.ZERO
				rig.boot.log_line("shell flies out of the gun")
			return
	# flying / landed: gravity, then lie where it fell (until the game fades it out)
	_shell_follow_t -= dt
	if _shell_follow_t <= 0.0 or not _shell_node.visible:
		_shell = null
		return
	if _shell.get("landed", false):
		# lies still where it fell; the game still moves parts inside it, so its lowest point is kept on the surface
		var lp: Vector3 = _shell["pos"]
		_shell_node.global_transform = Transform3D(_shell["basis"], lp)
		var lo := _shell_low_y()
		if not _shell.get("fixed", false) and lo < INF and abs(lp.y - lo) < 0.1 * s():
			lp.y += float(_shell["surface"]) - lo
			_shell["pos"] = lp
			_shell_node.global_transform = Transform3D(_shell["basis"], lp)
		return
	if _shell_rest_y < INF and bool(D.SHOTGUN["shell_follow"]["value"]["aim_rest"]):
		_shell_arc(dt)
		return
	var pos: Vector3 = _shell["pos"]
	var vel: Vector3 = _shell["vel"]
	var on_table: bool = _table_box.size != Vector3.ZERO and pos.x >= _table_box.position.x and pos.x <= _table_box.end.x and pos.z >= _table_box.position.z and pos.z <= _table_box.end.z
	var land_y: float = _table_box.end.y if on_table else _floor_y()
	land_y += 0.012 * s()
	if pos.y > land_y or vel.y > 0.0:
		vel.y -= 9.8 * s() * dt
		pos += vel * dt
		_shell["basis"] = (_shell["basis"] as Basis).rotated(_shell["axis"], 14.0 * dt)
		if pos.y <= land_y:
			pos.y = land_y
			vel = Vector3.ZERO
			_shell["landed"] = true
			_shell_follow_t = min(_shell_follow_t, float(D.SHOTGUN["shell_follow"]["value"]["rest_s"]))      # then it is the game's again
			var surface := land_y - 0.012 * s()
			_shell["surface"] = surface
			if on_table and _shell_rest_y < INF:
				_shell["basis"] = Basis(Vector3.UP, randf() * TAU) * _shell_rest      # as the game lays it on the cloth
				pos.y = _shell_rest_y
				_shell["fixed"] = true
			else:
				_shell["basis"] = _flat_basis()      # lies on its side, any way round
				_shell_node.global_transform = Transform3D(_shell["basis"], pos)
				var low := _shell_low_y()
				if low < INF and abs(pos.y - low) < 0.1 * s():
					pos.y = surface + (pos.y - low)      # its lowest point on the surface
				else:
					pos.y = surface + 0.012 * s()
			_shell_node.global_transform = Transform3D(_shell["basis"], pos)
			rig.boot.log_line("shell landed on the %s at %s, lowest point y %.3f, %d meshes (table %s)" % ["table" if on_table else "floor", pos, _shell_low_y(), _shell_meshes().size(), _table_box])
	_shell["pos"] = pos
	_shell["vel"] = vel
	_shell_node.global_transform = Transform3D(_shell["basis"], pos)

# an arc from where it left your gun to the game's own resting spot, landing in the game's own pose
func _shell_arc(dt: float) -> void:
	if not _shell.has("arc_t"):
		var p0: Vector3 = _shell["pos"]
		var T: float = clamp(0.45 + 0.08 * p0.distance_to(_shell_rest_pos) / s(), 0.45, 0.9)
		_shell["arc_t"] = 0.0
		_shell["arc_T"] = T
		_shell["p0"] = p0
	var T: float = _shell["arc_T"]
	var t: float = min(float(_shell["arc_t"]) + dt, T)
	_shell["arc_t"] = t
	var k := t / T
	var p0: Vector3 = _shell["p0"]
	var pos := p0.lerp(_shell_rest_pos, k)
	pos.y += 0.5 * 9.8 * s() * t * (T - t)      # thrown up, falls onto the spot
	if t >= T:
		if not _shell.get("landed", false):
			_shell["landed"] = true
			_shell["fixed"] = true      # the game's own pose: no height correction
			_shell_follow_t = min(_shell_follow_t, float(D.SHOTGUN["shell_follow"]["value"]["rest_s"]))
			rig.boot.log_line("shell landed where the game lays it: %s" % _shell_rest_pos)
		_shell["basis"] = _shell_rest
		pos = _shell_rest_pos
	else:
		_shell["basis"] = (_shell["basis"] as Basis).rotated(_shell["axis"], 14.0 * dt)
	_shell["pos"] = pos
	_shell_node.global_transform = Transform3D(_shell["basis"], pos)

# the shell's meshes in the shell node's own space
func _shell_meshes() -> Array:
	var out: Array = []
	if _shell_node is MeshInstance3D and (_shell_node as MeshInstance3D).is_visible_in_tree():
		out.append(_shell_node)
	for m in _shell_node.find_children("*", "MeshInstance3D", true, false):
		if (m as MeshInstance3D).is_visible_in_tree():
			out.append(m)
	return out

# a basis that lays the shell's long side flat, turned any way round, keeping its size
func _flat_basis() -> Basis:
	var sc: Vector3 = _shell_node.global_transform.basis.get_scale()
	var inv := _shell_node.global_transform.affine_inverse()
	var box := AABB()
	var first := true
	for m in _shell_meshes():
		var b: AABB = (inv * (m as MeshInstance3D).global_transform) * (m as MeshInstance3D).get_aabb()
		box = b if first else box.merge(b)
		first = false
	if first:
		return Basis(Vector3.UP, randf() * TAU) * _shell_rest
	var sz := box.size * sc
	var long := Vector3.RIGHT
	if sz.y >= sz.x and sz.y >= sz.z:
		long = Vector3.UP
	elif sz.z >= sz.x and sz.z >= sz.y:
		long = Vector3.BACK
	var r := Basis(Vector3.UP, randf() * TAU) * Basis(Quaternion(long, Vector3.RIGHT)) * Basis(Vector3.RIGHT, randf() * TAU)
	return r * Basis.from_scale(sc)

func _shell_low_y() -> float:
	var low := INF
	for m in _shell_meshes():
		var b: AABB = (m as MeshInstance3D).global_transform * (m as MeshInstance3D).get_aabb()
		low = min(low, b.position.y)
	return low

func _sample(a: Animation, path: String, t: float) -> Variant:
	var ti := a.find_track(NodePath(path), Animation.TYPE_VALUE)
	if ti < 0:
		return null
	return a.value_track_interpolate(ti, t)

func _aabb_center(v: VisualInstance3D) -> Vector3:
	return v.global_transform * v.get_aabb().get_center()

func _best_axis(v: Vector3, exclude := Vector3.ZERO) -> Vector3:
	var best := Vector3.ZERO
	var bd := -INF
	for ax in [Vector3.RIGHT, Vector3.LEFT, Vector3.UP, Vector3.DOWN, Vector3.FORWARD, Vector3.BACK]:
		if exclude != Vector3.ZERO and abs(ax.dot(exclude)) > 0.5:
			continue
		var d: float = ax.dot(v)
		if d > bd:
			bd = d
			best = ax
	return best

func _hold_gun(h) -> void:
	gun_hand = h
	h.holding = {"kind": "gun"}
	_gun_snap = true      # the gun jumps straight into the hand, then eases from there
	_trigger_armed = not bool(D.ASSIST["trigger_rearm"]["value"])
	h.haptic(0.6, 0.12)
	rig.hint("aim at the Dealer or at your own head and pull the trigger", 4.0)

# where the pump (fore-end) is: the centre of its model
func fore_center() -> Vector3:
	if fore == null:
		return gun.global_position
	var mi: MeshInstance3D = fore as MeshInstance3D
	if mi == null:
		for c in fore.get_children():
			if c is MeshInstance3D:
				mi = c
				break
	if mi != null:
		return mi.global_transform * mi.get_aabb().get_center()
	return fore.global_position

func _gun_target() -> Transform3D:
	var hx: Transform3D = gun_hand.palm()
	if bool(D.ASSIST["gun_in_palm"]["value"]):
		# the gun's grip sits in the hand model's palm, where the gun pose closes round it
		var pa: Array = _hand_rig()["fit"]["value"]["palm_at_m"]
		var off := Vector3(float(pa[0]) * (-1.0 if gun_hand.side == "left" else 1.0), float(pa[1]), float(pa[2])) * s()
		hx.origin += hx.basis.orthonormalized() * off
	var fwd: Vector3 = gun_hand.ray()[1]
	var upw: Vector3 = hx.basis.y.normalized()
	if support_hand != null:
		var two: Vector3 = support_hand.palm().origin - hx.origin
		if two.length() > 0.08 * s():
			fwd = two.normalized()      # two hands: the gun lies along the line from the grip hand to the pump hand
	var side := fwd.cross(upw).normalized()
	upw = side.cross(fwd).normalized()
	var W := Basis(fwd, upw, fwd.cross(upw))
	var L := Basis(muzzle_local, up_local, muzzle_local.cross(up_local))
	var b := W * L.transposed() * Basis.from_scale(gun_scale)
	return Transform3D(b, hx.origin - b * grip_local)

func _muzzle_dir() -> Vector3:
	return (gun.global_transform.basis.orthonormalized() * muzzle_local).normalized()

func _tick_shotgun(dt: float, now_s: float) -> void:
	if gun == null or gun_anim == null:
		return
	var cur: String = gun_anim.current_animation if gun_anim.is_playing() else ""
	var keep: Array = [D.SHOTGUN["grab_anim"]["value"]] + D.SHOTGUN["shoot_anims"]["value"] + D.SHOTGUN["eject_anims"]["value"]
	if cur != _last_gun_anim:
		_last_gun_anim = cur
		if cur != "":
			rig.boot.log_line("gun anim: %s%s" % [cur, " (yours)" if has_gun else ""])
	var is_eject := _is_eject(cur)
	# the game's own grab animation never plays: the gun is in your hand at once
	if cur == str(D.SHOTGUN["grab_anim"]["value"]) and gun_anim.current_animation_position < gun_anim.current_animation_length - 0.01:
		gun_anim.seek(gun_anim.current_animation_length, true)
		rig.boot.log_line("grab animation skipped")
	# the game takes the gun back whatever the mod was waiting for: it reset it (a live shot at yourself you
	# survive) or the Dealer handles it
	var forced := ""
	var assigned: String = gun_anim.assigned_animation
	if has_gun and assigned != _gun_assigned_last and _matches(assigned, D.SHOTGUN["release_when"]["value"]):
		forced = assigned
	elif has_gun and cur != "" and _matches(cur, D.SHOTGUN["release_when"]["value"]):
		forced = cur
	_gun_assigned_last = assigned
	if forced != "":
		_shell_pending = false
		rig.boot.log_line("the game takes the gun back (%s)" % forced)
	if has_gun and (forced != "" or (cur != "" and not (cur in keep) and not _matches(cur, D.SHOTGUN["keep_match"]["value"]) and not (pumpable() and now_s - _fired_at < float(D.SHOTGUN["keep_after_shot_s"]["value"])))):
		# the game is putting the gun back on the table
		rig.boot.log_line("gun back to the game (anim %s)" % cur)
		has_gun = false
		if gun_hand:
			gun_hand.holding = null
			gun_hand.placed_at = null
			gun_hand = null
		_drop_support()
		_gun_blend = 1.0
		if forced == "RESET" and gun_anim.has_animation("RESET"):
			_reapply_reset = true      # the game's table pose, applied again after the hold (which covered it)
		if bool(D.ASSIST["gun_back_instant"]["value"]):
			_gun_blend = 0.0      # no flight from your hand: the game's own pose at once
			if cur.begins_with("player place on table"):
				gun_anim.seek(gun_anim.current_animation_length, true)      # it is simply back on the table
	# fire
	if gun_hand != null and not gun_hand.down(gun_hand.trigger_id()):
		_trigger_armed = true
	if has_gun and gun_hand != null and not fired and not _beer_rack and _trigger_armed and gun_hand.pressed(gun_hand.trigger_id()):
		var mo: Vector3 = gun.global_position
		var md := _muzzle_dir()
		var head: Vector3 = rig.head_xf().origin
		var a_self := rad_to_deg(md.angle_to(head - mo))
		var a_dealer := 180.0
		if dealer_head:
			a_dealer = rad_to_deg(md.angle_to(_aabb_center(dealer_head) - mo))
		var choice := ""
		if a_self <= float(D.SHOTGUN["aim_self_cone"]["value"]):
			choice = "text you"
		elif a_dealer <= float(D.SHOTGUN["aim_dealer_cone"]["value"]):
			choice = "text dealer"
		if choice == "" or (im and im.fs_dec):
			rig.boot.log_line("trigger, no shot: %s (self %.0f deg, dealer %.0f deg)" % ["not aimed" if choice == "" else "the game is busy", a_self, a_dealer])
		if choice == "":
			gun_hand.haptic(0.15, 0.03)
			rig.hint("point the barrel at the Dealer or at your own head", 2.0)
		elif im and not im.fs_dec:
			fired = true
			pump_done = false
			_fired_at = now_s
			_pump_back = false
			rig.boot.log_line("fire: %s (self %.0f deg, dealer %.0f deg)" % [choice, a_self, a_dealer])
			im.InteractWith(choice)
			gun_hand.haptic(1.0, 0.25)
			_ff_start()
			_ff_frame(dt)
	elif _ff_on:
		_ff_tick(dt)
	# pump by hand: the other hand on the pump, pull back, push forward (any time after the shot)
	var lock: Dictionary = D.ASSIST["pump_lock"]["value"]
	if support_hand != null and not ((pumpable() or _pump_back) and now_s - _fired_at >= float(lock["min_s_after_shot"])):
		support_start = support_hand.palm().origin      # locked: the pump doesn't move, nothing counts
		_pump_back = false
	elif support_hand != null:
		var pp: Dictionary = D.GESTURES["pump"]["params"]
		# measured from the furthest-forward the hand has been: a hand that drifted forward while you aimed
		# still pumps with a normal pull back
		if not _pump_back and (support_hand.palm().origin - support_start).dot(-_muzzle_dir()) < 0.0:
			support_start = support_hand.palm().origin
		var travel := _pump_amount()
		if travel >= float(pp["travel"]) and not _pump_back:
			_pump_back = true
			support_hand.haptic(0.5, 0.06)
			_rack_sound(true)
			if (fired or _beer_rack) and not pump_done:
				pump_done = true      # the shell comes out as you pull back
				rig.boot.log_line("pumped by hand (pulled back)")
				if _shell_pending:
					_shell_pop()
		elif _pump_back and travel <= float(pp["return"]):
			_pump_back = false
			support_hand.haptic(float(D.GESTURES["pump"]["haptic"]), 0.15)
			_rack_sound(false)
	if fired and not pump_done and gun_hand != null and rig.right.pressed("accept"):
		pump_done = true
		rig.boot.log_line("pumped (A button)")
	# the game's eject waits for your pump
	if is_eject and _gated_anim != cur and has_gun:
		_gated_anim = cur
		var shell_at: float = float(D.SHOTGUN["eject_shell_at"]["value"].get(cur, _eject_at(cur) + 0.05))
		if not pump_done and gun_anim.current_animation_position >= _eject_at(cur) and gun_anim.current_animation_position < shell_at:
			gun_anim.seek(_eject_at(cur) - 0.05, true)      # caught late: step back to before the shell comes out
		if not pump_done and gun_anim.current_animation_position < _eject_at(cur):
			waiting_pump = true
			_hold_game(true)
			rig.hint(rig.gestures.hint("pump") + "  (or press A)", 6.0)
		elif pump_done:
			gun_anim.seek(_eject_at(cur), true)
			_shell_start()
	if cur == "" or not is_eject:
		_gated_anim = ""
	if waiting_pump and (pump_done or not has_gun):
		waiting_pump = false
		_hold_game(false)
		gun_anim.seek(_eject_at(_gated_anim), true)
		_shell_start()
		rig.boot.log_line("eject after pump")
	elif not has_gun:
		fired = false

var _last_gun_anim := ""
var _gun_assigned_last := ""
var _reapply_reset := false

# The game's Shoot waits .25 s, .5 s and 2 s one after another before the bang, and each wait starts only
# the frame after the one before it ran out. Each frame is run through exactly one of those waits (in the
# game's own time, as its timers count) until the game's own shot speaker starts: the bang is a few frames
# after the trigger, and nothing after it is sped up.
var _ff_on := false
var _ff_step := 0
var _ff_need := 0.0
var _ff_total := 0.0
var _ff_speakers: Array = []
func _ff_start() -> void:
	var ffv: Dictionary = D.SHOTGUN["fast_forward"]["value"]
	_ff_on = true
	_ff_step = 0
	_ff_total = 0.0
	_ff_need = float(ffv["steps_game_s"][0])
	_ff_speakers.clear()
	var sgs = im.get("shotgun") if im else null
	if sgs != null:
		for k in ffv["bang_speakers"]:
			var sp = sgs.get(str(k))
			if sp is Node and "playing" in sp:
				_ff_speakers.append(sp)
				if sp.playing:
					sp.stop()      # a shot sound still ringing would read as this shot's bang
	_quiet_speed_manager()

func _ff_frame(dt: float) -> void:
	Engine.time_scale = clamp(_ff_need / max(dt, 0.008), 1.0, float(D.SHOTGUN["fast_forward"]["value"]["max_scale"]))

func _ff_tick(dt: float) -> void:
	var ffv: Dictionary = D.SHOTGUN["fast_forward"]["value"]
	_ff_total += game_dt
	var banged := false
	for sp in _ff_speakers:
		if is_instance_valid(sp) and sp.playing:
			banged = true
	if banged or _ff_total >= float(ffv["cap_game_s"]) or (_ff_speakers.is_empty() and _ff_total >= 2.75):
		_ff_on = false
		# the game's slow-motion at the bang is its own: only when it didn't start one is the speed set back
		if _speed_mgr == null or _speed_mgr.get("moving") != true:
			Engine.time_scale = 1.0
		rig.boot.log_line("bang after %.2f s of the game's time%s" % [_ff_total, "" if banged else " (its shot sound wasn't seen)"])
		return
	_quiet_speed_manager()
	var steps: Array = ffv["steps_game_s"]
	if _ff_step < steps.size():
		_ff_need -= game_dt
		if _ff_need <= 0.0:
			_ff_step += 1
			if _ff_step < steps.size():
				_ff_need = float(steps[_ff_step])
	if _ff_step < steps.size():
		_ff_frame(dt)
	else:
		Engine.time_scale = float(ffv["then_scale"])      # the last moment before the bang: never a sped-up bang frame

# A new room starts with normal sound and speed. A death in endless mode reloads the room in the middle of
# the game's slow-motion: its pitch shift on the sound buses and its muffling filter stayed on (broken, then
# muted sound), and those live in the audio server, not in the room, so the new room kept them.
func _audio_reset() -> void:
	Engine.time_scale = 1.0
	var notes := PackedStringArray()
	for b in AudioServer.bus_count:
		if AudioServer.is_bus_bypassing_effects(b):
			AudioServer.set_bus_bypass_effects(b, false)      # a repair in the room before switched them off
			notes.append("%s effects back on" % AudioServer.get_bus_name(b))
		if AudioServer.is_bus_mute(b) and AudioServer.get_bus_name(b) in _muted_by_repair:
			AudioServer.set_bus_mute(b, false)
			notes.append("%s unmuted" % AudioServer.get_bus_name(b))
		for e in AudioServer.get_bus_effect_count(b):
			var fx := AudioServer.get_bus_effect(b, e)
			if fx is AudioEffectPitchShift and not is_equal_approx((fx as AudioEffectPitchShift).pitch_scale, 1.0):
				notes.append("%s pitch %.2f -> 1" % [AudioServer.get_bus_name(b), (fx as AudioEffectPitchShift).pitch_scale])
				(fx as AudioEffectPitchShift).pitch_scale = 1.0
	for n in scene.find_children("*", "Node", true, false):
		if n.get("lowPassDefaultValue") != null and n.get("effect_lowPass") != null:
			_fc_cache = n
			var lp = n.get("effect_lowPass")
			if "moving" in n:
				n.set("moving", false)
			if lp is AudioEffectFilter and not is_equal_approx((lp as AudioEffectFilter).cutoff_hz, float(n.get("lowPassDefaultValue"))):
				notes.append("muffling %.0f Hz -> %.0f Hz" % [(lp as AudioEffectFilter).cutoff_hz, float(n.get("lowPassDefaultValue"))])
				(lp as AudioEffectFilter).cutoff_hz = float(n.get("lowPassDefaultValue"))
			break
	rig.boot.log_line("sound at the room's start: %s" % (", ".join(notes) if notes.size() > 0 else "normal"))

# ---------- the room's sound: put right what the mod's holds could leave behind, and say what changed ----------
var _sw_next := 0.0
var _sw_start := -1.0
var _sw_logged := 0.0
var _sw_dead_since := -1.0
var _sw_rebuilt := -100.0

# the main output as it is mixed: broken (not-a-number samples), silent (all zero) or how loud
func _mix_probe() -> String:
	var tap: AudioEffectCapture = null
	for e in AudioServer.get_bus_effect_count(0):
		if AudioServer.get_bus_effect(0, e) is AudioEffectCapture:
			tap = AudioServer.get_bus_effect(0, e)
	if tap == null:
		return "unread"
	var n := tap.get_frames_available()
	if n == 0:
		return "no samples"
	var buf := tap.get_buffer(n)
	var bad := 0
	var mx := 0.0
	for f in buf:
		if is_nan(f.x) or is_nan(f.y) or is_inf(f.x) or is_inf(f.y):
			bad += 1
		else:
			mx = max(mx, max(abs(f.x), abs(f.y)))
	if bad > 0:
		return "broken (%d of %d samples not a number)" % [bad, n]
	return "silent" if mx < 0.0001 else "level %.3f" % mx

# the sound buses rebuilt from their own layout: same volumes, mutes and effects, the effects' state clean
var _repair_step := 0
var _hunt = null      # {"bus", "cands", "i", "cur", "pos", "t"}
var _muted_by_repair: Array = []
func _rebuild_buses(why: String) -> void:
	var t: float = Time.get_ticks_msec() / 1000.0
	if _hunt != null or t - _sw_rebuilt < 4.0:
		return
	if t - _sw_rebuilt > 30.0:
		_repair_step = 0      # a new breakage: start from the first step
	_sw_rebuilt = t
	if _repair_step >= 1:
		_start_hunt()
		_repair_step += 1
		return
	var broken_buses := _broken_buses()
	var fc := _filter_ctl()
	var fdesc := "none"
	if fc != null and fc.get("effect_lowPass") is AudioEffectFilter:
		var lp: AudioEffectFilter = fc.get("effect_lowPass")
		fdesc = "%.0f Hz, resonance %.2f" % [lp.cutoff_hz, lp.resonance]
	rig.boot.log_line("sound watch: %s; broken channels %s; music filter %s; mix rate %.0f" % [why, broken_buses, fdesc, AudioServer.get_mix_rate()])
	_log_bus_speakers(broken_buses)
	# fresh copies of every effect (the game's filter controller pointed at its new one)
	for b in AudioServer.bus_count:
		for e in AudioServer.get_bus_effect_count(b):
			var fx := AudioServer.get_bus_effect(b, e)
			if fx is AudioEffectCapture:
				continue
			var nf: AudioEffect = fx.duplicate()
			AudioServer.remove_bus_effect(b, e)
			AudioServer.add_bus_effect(b, nf, e)
			if fc != null and fc.get("effect_lowPass") == fx:
				fc.set("effect_lowPass", nf)
	AudioServer.set_bus_layout(AudioServer.generate_bus_layout())
	for b in AudioServer.bus_count:
		AudioServer.set_bus_bypass_effects(b, true)
	rig.boot.log_line("sound watch: step 1, channels rebuilt with fresh effects, effects bypassed until the next room")
	_repair_step += 1

# every speaker playing on a broken channel, as it is now
func _log_bus_speakers(broken: String) -> void:
	for p in _all_speakers():
		if not p.playing or not broken.contains(str(p.bus)):
			continue
		rig.boot.log_line("sound watch: on broken %s: %s (%s, volume %s, pitch %s%s)" % [p.bus, p.get_path(), p.stream.resource_path.get_file() if p.stream else "no sound", p.volume_db, p.pitch_scale, ", at %s" % p.global_position if (p is Node2D or p is Node3D) else ""])

# Avoid traversing the entire room on every pause or sound check. The scene
# tree signals also cover transient players and particles spawned mid-round.
var _speakers := {}
var _pause_nodes := {}

func _index_sound_nodes() -> void:
	for n in scene.find_children("*", "", true, false):
		_sound_added(n)
	get_tree().node_added.connect(_sound_added)
	get_tree().node_removed.connect(_sound_removed)

func _sound_added(n: Node) -> void:
	var speaker := n is AudioStreamPlayer or n is AudioStreamPlayer2D or n is AudioStreamPlayer3D
	if not (speaker or n is AnimationPlayer or n is GPUParticles3D or n is CPUParticles3D):
		return
	if not scene.is_ancestor_of(n):
		return
	if speaker:
		_speakers[n] = true
	_pause_nodes[n] = true

func _sound_removed(n: Node) -> void:
	_speakers.erase(n)
	_pause_nodes.erase(n)

func _all_speakers() -> Array:
	return _speakers.keys()

# a channel's tap: does it carry not-a-number (clear = start a fresh reading)
func _bus_nan(b: int, clear: bool) -> bool:
	var tap: AudioEffectCapture = null
	for e in AudioServer.get_bus_effect_count(b):
		if AudioServer.get_bus_effect(b, e) is AudioEffectCapture:
			tap = AudioServer.get_bus_effect(b, e)
	if tap == null:
		tap = AudioEffectCapture.new()
		tap.buffer_length = 0.2
		AudioServer.add_bus_effect(b, tap)
		return false
	if clear:
		tap.clear_buffer()
		return false
	var n := tap.get_frames_available()
	if n == 0:
		return false
	for f in tap.get_buffer(n):
		if is_nan(f.x) or is_nan(f.y) or is_inf(f.x) or is_inf(f.y):
			return true
	return false

# the speakers on the broken channel stopped one at a time until it clears
func _start_hunt() -> void:
	var bus := -1
	for b in AudioServer.bus_count:
		if b != 0 and _bus_nan(b, false):
			bus = b
			break
	if bus < 0:
		bus = 0
	var cands: Array = []
	for p in _all_speakers():
		if p.playing and AudioServer.get_bus_index(p.bus) == bus:
			cands.append(p)
	rig.boot.log_line("sound watch: looking for the speaker that breaks %s (%d playing on it)" % [AudioServer.get_bus_name(bus), cands.size()])
	_hunt = {"bus": bus, "cands": cands, "i": -1, "cur": null, "pos": 0.0, "t": 0.0}
	_hunt_next()

func _hunt_next() -> void:
	var h: Dictionary = _hunt
	if h["cur"] != null and is_instance_valid(h["cur"]):
		h["cur"].play(float(h["pos"]))      # not this one: back as it was
	h["i"] = int(h["i"]) + 1
	if int(h["i"]) >= (h["cands"] as Array).size():
		var name := AudioServer.get_bus_name(int(h["bus"]))
		if int(h["bus"]) != 0:
			AudioServer.set_bus_mute(int(h["bus"]), true)
			_muted_by_repair.append(name)
		rig.boot.log_line("sound watch: no single speaker breaks %s%s" % [name, ": muted until the next room" if int(h["bus"]) != 0 else ""])
		_hunt = null
		return
	var p = h["cands"][int(h["i"])]
	if not is_instance_valid(p):
		h["cur"] = null
		_hunt_next()
		return
	h["cur"] = p
	h["pos"] = p.get_playback_position()
	p.stop()
	_bus_nan(int(h["bus"]), true)
	h["t"] = Time.get_ticks_msec() / 1000.0

func _hunt_tick() -> void:
	if _hunt == null:
		return
	if Time.get_ticks_msec() / 1000.0 - float(_hunt["t"]) < float(D.ASSIST["sound_watch"]["value"]["hunt_s"]):
		return
	if not _bus_nan(int(_hunt["bus"]), false):
		var p = _hunt["cur"]
		if p != null and is_instance_valid(p):
			rig.boot.log_line("sound watch: FOUND the speaker that breaks the sound: %s (%s, volume %s, pitch %s): it stays stopped" % [p.get_path(), p.stream.resource_path.get_file() if p.stream else "no sound", p.volume_db, p.pitch_scale])
		_hunt = null
		return
	_hunt_next()

# which channels carry not-a-number now (a tap on each, read once)
var _bus_taps := {}
func _broken_buses() -> String:
	var out := PackedStringArray()
	for b in AudioServer.bus_count:
		var name := AudioServer.get_bus_name(b)
		var tap: AudioEffectCapture = null
		for e in AudioServer.get_bus_effect_count(b):
			if AudioServer.get_bus_effect(b, e) is AudioEffectCapture:
				tap = AudioServer.get_bus_effect(b, e)
		if tap == null:
			tap = AudioEffectCapture.new()
			tap.buffer_length = 0.2
			AudioServer.add_bus_effect(b, tap)
			continue
		var n := tap.get_frames_available()
		if n == 0:
			continue
		var buf := tap.get_buffer(n)
		for f in buf:
			if is_nan(f.x) or is_nan(f.y) or is_inf(f.x) or is_inf(f.y):
				out.append(name)
				break
	return "[%s]" % ", ".join(out) if out.size() > 0 else "[none found yet]"

func _filter_ctl() -> Node:
	for n in scene.find_children("*", "Node", true, false):
		if n.get("lowPassDefaultValue") != null and n.get("effect_lowPass") != null:
			return n
	return null

# the game's music filter never set at the very edge of what the mix can carry
func _filter_guard() -> void:
	var fc := _fc_cache
	if not is_instance_valid(fc) or not (fc.get("effect_lowPass") is AudioEffectFilter):
		return
	# The stock controller otherwise rewrites the final cutoff every frame.
	if fc.get("moving") == true and "panDuration" in fc and "elapsed" in fc and fc.elapsed > fc.panDuration + 0.1:
		fc.moving = false
	var lp: AudioEffectFilter = fc.get("effect_lowPass")
	var top: float = float(D.ASSIST["sound_watch"]["value"]["filter_top"]) * AudioServer.get_mix_rate()
	if is_nan(lp.cutoff_hz) or lp.cutoff_hz < 10.0:
		lp.cutoff_hz = float(fc.get("lowPassDefaultValue"))
	elif lp.cutoff_hz > top:
		lp.cutoff_hz = top
var _fc_cache: Node = null

func _out_device() -> String:
	return AudioServer.output_device

func _out_set(dev: String) -> void:
	AudioServer.output_device = dev

# the sound output restarted: switched to another output device and straight back
var _out_restarted := -100.0
func _restart_output(why: String) -> void:
	var t: float = Time.get_ticks_msec() / 1000.0
	if t - _out_restarted < 10.0:
		return
	_out_restarted = t
	var cur := _out_device()
	var list: PackedStringArray = AudioServer.get_output_device_list()
	var other := ""
	for d in list:
		if d != cur:
			other = d
			break
	rig.boot.log_line("sound watch: restarting the sound output (%s; output %s, devices %s, mixed %.2f s ago)" % [why, cur, ", ".join(list), AudioServer.get_time_since_last_mix()])
	if other != "":
		_out_set(other)
		await rig.get_tree().create_timer(0.3, true, false, true).timeout
	_out_set(cur)
func _sound_watch(now_s: float) -> void:
	if scene == null:
		return
	if _sw_start < 0.0:
		_sw_start = now_s
	var cfg: Dictionary = D.ASSIST["sound_watch"]["value"]
	var holding: bool = _paused_for != "" or waiting_pump or _rack != null
	_filter_guard()      # every frame, after the game's filter controller has set it
	_hunt_tick()
	# put right at once
	if rig.get_tree().paused and not holding:
		_hold_game(false)
		rig.boot.log_line("sound watch: the game was left paused with nothing waiting: resumed")
	if _item_rate == 0.0 and not _ff_on and not holding and (Engine.time_scale < 0.95 or Engine.time_scale > 1.05) and (_speed_mgr == null or _speed_mgr.get("moving") != true):
		rig.boot.log_line("sound watch: the game's speed was left at %.2f: back to normal" % Engine.time_scale)
		Engine.time_scale = 1.0
	if now_s < _sw_next:
		return
	_sw_next = now_s + (float(cfg["busy_every_s"]) if now_s - _sw_start < 30.0 else float(cfg["every_s"]))
	var playing := 0
	var stuck := 0
	var audible := 0
	var broken := PackedStringArray()
	for n in _speakers:
		if is_instance_valid(n):
			if n.playing:
				playing += 1
				if n.stream_paused and not holding:
					n.stream_paused = false      # a speaker the hold paused and never let go
					stuck += 1
				var bad: bool = is_nan(float(n.volume_db)) or not is_finite(float(n.pitch_scale)) or float(n.pitch_scale) <= 0.0
				if n is Node3D or n is Node2D:
					var gp = n.global_position
					for k in (3 if n is Node3D else 2):
						if not is_finite(float(gp[k])):
							bad = true
				if bad:
					broken.append("%s (place %s, pitch %s, volume %s)" % [scene.get_path_to(n), n.global_position if (n is Node3D or n is Node2D) else "-", n.pitch_scale, n.volume_db])
					n.stop()
				elif float(n.volume_db) > float(cfg["audible_db"]):
					audible += 1
	if stuck > 0:
		rig.boot.log_line("sound watch: %d speakers were left paused: playing again" % stuck)
	if broken.size() > 0:
		rig.boot.log_line("sound watch: broken speakers stopped: " + ", ".join(broken))
		_rebuild_buses("a broken speaker")
	# A quiet passage is normal. Resetting the buses here used to interrupt playback.
	var master_peak: float = max(AudioServer.get_bus_peak_volume_left_db(0, 0), AudioServer.get_bus_peak_volume_right_db(0, 0))
	if audible > 0 and (master_peak < float(cfg["silent_db"]) or is_nan(master_peak)):
		if _sw_dead_since < 0.0:
			_sw_dead_since = now_s
		elif now_s - _sw_dead_since >= float(cfg["dead_after_s"]):
			_sw_dead_since = -1.0
			if not is_finite(master_peak):
				_rebuild_buses("invalid master peak")
			elif now_s - _sw_logged >= 15.0:
				rig.boot.log_line("sound: quiet output with %d active speakers" % audible)
	else:
		_sw_dead_since = -1.0
	if AudioServer.playback_speed_scale < 0.5 or is_nan(AudioServer.playback_speed_scale):
		rig.boot.log_line("sound watch: the engine's audio speed was %s: back to normal" % AudioServer.playback_speed_scale)
		AudioServer.playback_speed_scale = 1.0
	var mix := _mix_probe()
	if mix.begins_with("broken"):
		_rebuild_buses("the mix carries " + mix)
	if now_s - _sw_logged < 15.0:
		return
	var buses := PackedStringArray()
	for b in AudioServer.bus_count:
		var peak: float = max(AudioServer.get_bus_peak_volume_left_db(b, 0), AudioServer.get_bus_peak_volume_right_db(b, 0))
		buses.append("%s %.0f dB%s %s" % [AudioServer.get_bus_name(b), AudioServer.get_bus_volume_db(b), " muted" if AudioServer.is_bus_mute(b) else "", "silent" if peak < float(cfg["silent_db"]) else "sounding"])
	var cam: Camera3D = rig.get_viewport().get_camera_3d()
	var line := "speed %.2f, paused %s, %d speakers playing, listener %s, output %s (mixed %s ago), window %s, mix %s | %s" % [Engine.time_scale, rig.get_tree().paused, playing, cam.name if cam else "none", _out_device(), "%.2f s" % AudioServer.get_time_since_last_mix() if AudioServer.get_time_since_last_mix() < 1.0 else "LONG", rig.get_tree().root.get_visible_rect().size, mix, ", ".join(buses)]
	_sw_logged = now_s
	rig.boot.log_line("sound: %s | tracked %d, nodes %d" % [line, _speakers.size(), get_tree().get_node_count()])

# ---------- Heaven: walk up to the gates and they open; walk through them and it ends in white ----------
var _hv = null
func _tick_heaven() -> void:
	if scene == null or scene.name != "heaven":
		return
	var cfg: Dictionary = D.ASSIST["heaven"]["value"]
	if _hv == null:
		var trig := scene.get_node_or_null("trig_door") as MeshInstance3D
		var ap := scene.get_node_or_null("animation parent/animator_camera") as AnimationPlayer
		if trig == null or ap == null:
			return
		var br: Node = trig.get_node_or_null("interaction branch")
		var col: Node3D = null
		for c in trig.get_children():
			if c is CollisionObject3D:
				col = c
		_hv = {"trig": trig, "ap": ap, "branch": br, "col": col, "state": "closed", "start": rig.head_xf().origin, "music": null}
		if ap.has_animation("move"):
			var a: Animation = ap.get_animation("move")
			for t in a.get_track_count():
				if str(a.track_get_path(t)) in cfg["mute_tracks"]:
					a.track_set_enabled(t, false)      # you walk yourself: the game's camera flight is off
		rig.boot.log_line("heaven: gates at %s" % trig.global_position)
	_heaven_music()
	var trig: MeshInstance3D = _hv["trig"]
	var ap: AnimationPlayer = _hv["ap"]
	var head: Vector3 = rig.head_xf().origin
	var box: AABB = trig.global_transform * trig.get_aabb()
	match str(_hv["state"]):
		"closed":
			if _hv["branch"] == null or _hv["col"] == null or not allowed(_hv["branch"]):
				return
			var near: bool = _flat_dist(_box_point(box, head), head) / s() <= float(cfg["open_reach_m"])
			for h in [rig.left, rig.right]:
				if _box_point(box, h.palm().origin).distance_to(h.palm().origin) / s() <= float(cfg["touch_m"]):
					near = true
			if near and click_collider(_hv["col"]):
				_hv["state"] = "opening"
				rig.right.haptic(0.6, 0.2)
				rig.left.haptic(0.6, 0.2)
				rig.boot.log_line("heaven: the gates open")
		"opening":
			if ap.current_animation == "move" and ap.current_animation_position >= float(cfg["doors_open_at"]):
				ap.pause()
				_hv["state"] = "open"
				rig.boot.log_line("heaven: gates open, waiting for you to walk through")
		"open":
			var dir: Vector3 = box.get_center() - (_hv["start"] as Vector3)
			dir.y = 0
			var past: float = (head - box.get_center()).dot(dir.normalized()) / s()
			if past >= float(cfg["through_m"]):
				ap.play()
				ap.seek(float(cfg["white_from"]), true)
				_hv["state"] = "through"
				rig.boot.log_line("heaven: walked through the gates")

func _box_point(b: AABB, p: Vector3) -> Vector3:
	return p.clamp(b.position, b.end)

# the game's Heaven music is a 2D speaker the headset doesn't hear: the mod plays the same music on the same
# bus while the game's own one plays (silenced), and stops with it
func _heaven_music() -> void:
	var sp := scene.get_node_or_null("speaker_music") as AudioStreamPlayer2D
	if sp == null:
		return
	var mine: AudioStreamPlayer = _hv["music"]
	if sp.playing and mine == null:
		mine = AudioStreamPlayer.new()
		mine.stream = sp.stream
		mine.bus = sp.bus
		mine.volume_db = sp.volume_db
		mine.process_mode = Node.PROCESS_MODE_ALWAYS
		add_child(mine)
		mine.play(sp.get_playback_position())
		sp.volume_db = -80.0
		_hv["music"] = mine
		rig.boot.log_line("heaven: music on the %s bus (%.1f dB, bus %.1f dB%s)" % [mine.bus, mine.volume_db, AudioServer.get_bus_volume_db(AudioServer.get_bus_index(mine.bus)), ", muted in the options" if AudioServer.is_bus_mute(AudioServer.get_bus_index(mine.bus)) else ""])
	elif mine != null and not sp.playing and mine.playing:
		mine.stop()

# the game's own speed controller keeps setting normal speed every frame once it has slowed time down once;
# it is told to stop before the mod speeds through the wait before the bang
func _quiet_speed_manager() -> void:
	if _speed_mgr == null:
		for n in scene.find_children("*", "Node", true, false):
			if n.get("timeScaleLerpDuration") != null and "moving" in n:
				_speed_mgr = n
				break
	if _speed_mgr != null and _speed_mgr.get("moving") == true:
		_speed_mgr.set("moving", false)

# While the game waits for your hands (pumping, racking after beer, an item's gesture) only its turn is held:
# the game's timers stop (so it can't move on), but the room keeps living. Music and sounds keep playing,
# and every animation that only moves things (the Dealer, lights) keeps going. The shotgun's and items'
# own animators stay held, and so does any animation that calls the game's code.
var _kept_alive: Array = []
func _hold_game(on: bool) -> void:
	if not on:
		for n in _kept_alive:
			if is_instance_valid(n):
				(n as Node).process_mode = Node.PROCESS_MODE_INHERIT
		_kept_alive.clear()
		rig.get_tree().paused = false
		return
	if rig.get_tree().paused:
		return
	if bool(D.ASSIST["hold_turn_only"]["value"]):
		for n in _pause_nodes:
			if n.process_mode != Node.PROCESS_MODE_INHERIT:
				continue
			var keep := false
			if n is AudioStreamPlayer or n is AudioStreamPlayer2D or n is AudioStreamPlayer3D:
				keep = n.playing
			elif n is AnimationPlayer and n != gun_anim and n != anim_items:
				keep = (n as AnimationPlayer).is_playing() and not _calls_code((n as AnimationPlayer).get_animation((n as AnimationPlayer).current_animation))
			elif n is GPUParticles3D or n is CPUParticles3D:
				keep = true
			if keep:
				n.process_mode = Node.PROCESS_MODE_ALWAYS
				_kept_alive.append(n)
	rig.get_tree().paused = true
	rig.boot.log_line("holding the game's turn (%d sounds/animations keep going)" % _kept_alive.size())

func _calls_code(a: Animation) -> bool:
	if a == null:
		return true
	for t in a.get_track_count():
		if a.track_get_type(t) == Animation.TYPE_METHOD:
			return true
	return false

func _matches(an: String, parts: Array) -> bool:
	for p in parts:
		if an.begins_with(str(p)):
			return true
	return false

func _is_eject(an: String) -> bool:
	return an != "" and (an in D.SHOTGUN["eject_anims"]["value"] or an.begins_with(str(D.SHOTGUN["eject_match"]["value"])))

# where the game's eject would let the shell fly: the sheet's time, or for another eject animation the
# moment its shell sound/key comes (a little before its middle)
func _eject_at(an: String) -> float:
	var eject_at: Dictionary = D.SHOTGUN["eject_resume_at"]["value"]
	if eject_at.has(an):
		return float(eject_at[an])
	if gun_anim and gun_anim.has_animation(an):
		return gun_anim.get_animation(an).length * 0.45
	return 0.0

# the pump moves only when a shell must come out: after you fired and before it's racked
func pumpable() -> bool:
	return (fired or _beer_rack) and not pump_done

func _drop_support() -> void:
	if support_hand:
		support_hand.holding = null
		support_hand.placed_at = null
		support_hand = null
	_pump_back = false

func _pump_amount() -> float:
	if support_hand == null or gun_hand == null:
		return 0.0
	var back := -_muzzle_dir()
	return max((support_hand.palm().origin - support_start).dot(back) / s(), 0.0)

func _pin_gun() -> void:
	if gun == null:
		return
	if _reapply_reset and not has_gun:
		_reapply_reset = false
		gun_anim.play("RESET")
		gun_anim.seek(0.0, true)
		_gun_last = gun.global_transform
		rig.boot.log_line("gun back on the table where the game puts it")
	if has_gun and gun_hand != null:
		var t := _gun_target()
		if _pin_first:
			# ease the gun toward the hand once a frame (subtle smoothing of hand jitter)
			if _gun_snap:
				_gun_snap = false
				_gun_smoothed = t
			else:
				_gun_smoothed = _gun_smoothed.interpolate_with(t, float(D.SHOTGUN["gun_smooth"]["value"]))
		gun.global_transform = _gun_smoothed
		_gun_last = _gun_smoothed
		_gun_blend = 1.0
		var k := 0.0
		if support_hand != null and (pumpable() or _pump_back):
			k = clamp(_pump_amount() * s() / max(pump_len * gun_scale.x, 0.0001), 0.0, 1.0)
		_set_fore(k)      # the game's own racking motion never shows while the gun is in your hand
		# both hands are drawn on the gun, not on the controllers: the grip hand wrapped round the wrist of the
		# stock, the other hand under the pump, palm up, fingers round it (they slide with it)
		var md := _muzzle_dir()
		var gup := (_gun_smoothed.basis.orthonormalized() * up_local).normalized()
		var rgt := md.cross(gup).normalized()      # the gun's right side
		var gh: Dictionary = D.RIG["gun_hold"]["value"]
		var gs := 1.0 if gun_hand == rig.right else -1.0      # which side of the gun the grip hand is on
		var gf: Vector3 = md * float(gh["fingers_fwd"]) - gup * float(gh["fingers_down"])
		var gp: Vector3 = _gun_smoothed * grip_local + rgt * gs * float(gh["palm_out_m"]) * s() + gup * float(gh["palm_up_m"]) * s() + md * float(gh["palm_fwd_m"]) * s()
		var roll := deg_to_rad(float(gh["palm_roll_deg"]))      # palm turned up: the fingers wrap under the stock
		if gun_hand.visual != null and gun_hand.visual.ok:
			gun_hand.placed_at = gun_hand.visual.placed(gp, gf, -rgt * gs * cos(roll) + gup * sin(roll))
		if support_hand != null and support_hand.visual != null and support_hand.visual.ok:
			var ph: Dictionary = D.RIG["pump_hold"]["value"]
			var ss := 1.0 if support_hand == rig.left else -1.0      # a left hand's fingers wrap round to the right
			var pf: Vector3 = rgt * ss * float(ph["fingers_across"]) + gup * float(ph["fingers_up"])
			var pp: Vector3 = fore_center() - gup * float(ph["below_m"]) * s() - rgt * ss * float(ph["side_m"]) * s()
			support_hand.placed_at = support_hand.visual.placed(pp, pf, gup)
	elif has_gun:
		gun.global_transform = _gun_last      # let go of, still yours: it stays where you left it
		_set_fore(0.0)
	elif _gun_blend > 0.0:
		if _pin_first:
			_gun_blend = max(_gun_blend - 1.0 / 60.0 / float(D.SHOTGUN["blend_s"]["value"]), 0.0)
		gun.global_transform = gun.global_transform.interpolate_with(_gun_last, _gun_blend)
	if _rack != null or _rack_freeze != null:
		_set_fore(_rack_k)

func _set_fore(k: float) -> void:
	if fore:
		fore.position = fore_rest + pump_axis * pump_len * k
	if fore_alt:
		fore_alt.position = fore_alt_rest + pump_axis * pump_len * k

# ---------- racking the gun on the table (beer): grab its pump, pull back, push forward ----------
var _rack = null          # {"hand", "start", "back"}
var _rack_k := 0.0
var _rack_freeze = null   # {"node", "xf", "until"}: the gun stays where it lies while the game's beer animation would rack it

func rack_check() -> bool:
	if gun == null:
		return false
	var p: Dictionary = D.GESTURES["rack"]["params"]
	if _rack == null:
		for hh in [rig.right, rig.left]:
			if hh.holding == null and hh.down(hh.grab_id()) and hh.palm().origin.distance_to(fore_center()) / s() <= float(p["reach"]):
				_rack = {"hand": hh, "start": hh.palm().origin, "back": false}
				hh.holding = {"kind": "rack"}
				hh.haptic(0.4)
				break
	if _rack == null:
		return false
	var hh = _rack["hand"]
	if not _rack["back"] and (hh.palm().origin - (_rack["start"] as Vector3)).dot(-_muzzle_dir()) < 0.0:
		_rack["start"] = hh.palm().origin      # from the furthest-forward the hand has been
	var travel: float = max((hh.palm().origin - (_rack["start"] as Vector3)).dot(-_muzzle_dir()) / s(), 0.0)
	_rack_k = clamp(travel * s() / max(pump_len * gun_scale.x, 0.0001), 0.0, 1.0)
	if travel >= float(p["travel"]) and not _rack["back"]:
		_rack["back"] = true
		hh.haptic(0.5, 0.06)
		_rack_sound(true)
	elif _rack["back"] and travel <= float(p["return"]):
		_rack_sound(false)
		_shell_start()
		rig.boot.log_line("racked by hand")
		_end_rack()
		return true
	return false

func _end_rack() -> void:
	if _rack != null:
		_rack["hand"].holding = null
	_rack = null
	_rack_k = 0.0

# ---------- the beer's rack: the shotgun comes into your hands, you pump it, it goes back to the table ----------
var _beer_rack := false

func _beer_rack_start() -> void:
	if gun == null or _beer_rack:
		return
	_beer_rack = true
	has_gun = true
	fired = false
	pump_done = false
	_pump_back = false
	_fired_at = -1.0              # the pump is unlocked at once (there was no shot)
	_trigger_armed = false
	gun_hand = rig.right
	support_hand = rig.left
	gun_hand.holding = {"kind": "gun"}
	support_hand.holding = {"kind": "fore"}
	support_start = support_hand.palm().origin
	_gun_blend = 1.0
	_gun_snap = true      # it jumps straight into your hands, then eases
	gun_hand.haptic(0.6, 0.12)
	rig.boot.log_line("beer: the shotgun is in your hands to rack")

func beer_rack_done() -> bool:
	return _beer_rack and pump_done and not _pump_back

func _beer_rack_end() -> void:
	if not _beer_rack:
		return
	_beer_rack = false
	has_gun = false
	if gun_hand != null:
		gun_hand.holding = null
		gun_hand.placed_at = null
		gun_hand = null
	_drop_support()
	_gun_blend = 0.0      # the game's own animation puts it back on the table from here
	_shell_start()
	rig.boot.log_line("beer: the shotgun goes back to the table")

# the beer's own can-opening sound, cut from its use recording (which the mod otherwise mutes with the rack tracks)
var _beer_sound_player: AudioStreamPlayer = null
var _beer_sound_stop_at := 0.0

func _beer_sound_setup(row) -> void:
	if anim_items == null or not anim_items.has_animation(str(row["use_anim"])):
		return
	var cfg: Dictionary = row["own"]["open_sound"]
	var a: Animation = anim_items.get_animation(str(row["use_anim"]))
	for t in a.get_track_count():
		if a.track_get_type(t) != Animation.TYPE_AUDIO or a.track_get_key_count(t) == 0:
			continue
		var st: AudioStream = a.audio_track_get_key_stream(t, 0)
		if st == null or not st.resource_path.contains(str(cfg["stream_has"])):
			continue
		a.track_set_enabled(t, false)      # the game's whole recording never plays by itself
		if _beer_sound_player == null:
			_beer_sound_player = AudioStreamPlayer.new()
			_beer_sound_player.process_mode = Node.PROCESS_MODE_ALWAYS
			add_child(_beer_sound_player)
		var root: Node = anim_items.get_node_or_null(anim_items.root_node)
		var sp: Node = root.get_node_or_null(a.track_get_path(t)) if root else null
		_beer_sound_player.bus = str(sp.get("bus")) if sp != null and "bus" in sp else "Master"
		_beer_sound_player.stream = st
		return
	rig.boot.log_line("%s: no game sound with '%s'" % [row["item_name"], cfg["stream_has"]])

func _beer_sound(from_s: float, len_s: float) -> void:
	if _beer_sound_player == null or _beer_sound_player.stream == null:
		return
	_beer_sound_player.pitch_scale = randf_range(0.95, 1.05)
	_beer_sound_player.play(from_s)
	_beer_sound_stop_at = Time.get_ticks_msec() / 1000.0 + len_s

func _item_sounds_tick() -> void:
	# Only the opening cue is a slice. Let the cut and its decay end naturally.
	if _saw_stop_at > 0.0 and _saw_player and _saw_player.playing:
		var remaining := _saw_stop_at - _saw_player.get_playback_position()
		if remaining <= 0.0:
			_saw_player.stop()
			_saw_stop_at = -1.0
		elif remaining < 0.05:
			_saw_player.volume_db = linear_to_db(maxf(0.001, remaining / 0.05))
	if _beer_sound_player != null and _beer_sound_player.playing and Time.get_ticks_msec() / 1000.0 >= _beer_sound_stop_at:
		_beer_sound_player.stop()

# ---------- the phone's breaking sound (one of the game's own "crack" sounds) ----------
var _crack_player: AudioStreamPlayer = null
var _crack_stream: AudioStream = null
var _crack_looked := false

func _crack_sound() -> AudioStream:
	if _crack_looked:
		return _crack_stream
	_crack_looked = true
	for i in range(1, 7):
		var path := "res://audio/crack%d.ogg" % i
		if ResourceLoader.exists(path):
			_crack_stream = load(path) as AudioStream
			return _crack_stream
	return null

var _phone_loop: AudioStreamPlayer

func _start_phone_loop() -> void:
	var clip: AudioStream = rig.boot.clips.clips.get("phone") if rig.boot.clips != null else null
	if clip == null:
		return
	if not _phone_loop:
		_phone_loop = AudioStreamPlayer.new()
		_phone_loop.process_mode = Node.PROCESS_MODE_ALWAYS
		add_child(_phone_loop)
	_phone_loop.stream = clip
	var speaker = ii.get("speaker_interaction")
	if speaker:
		_phone_loop.bus = speaker.bus
		_phone_loop.volume_db = speaker.volume_db
	_phone_loop.play()

func _stop_phone_loop() -> void:
	if _phone_loop:
		_phone_loop.stop()

func _play_crack() -> void:
	var st := _crack_sound()
	if st == null:
		rig.boot.log_line("snap: no crack sound found")
		return
	if _crack_player == null:
		_crack_player = AudioStreamPlayer.new()
		_crack_player.process_mode = Node.PROCESS_MODE_ALWAYS
		add_child(_crack_player)
	_crack_player.stream = st
	_crack_player.pitch_scale = randf_range(0.95, 1.05)
	_crack_player.play()

# ---------- camera follows: the game's own camera moves (steal, double-or-nothing) carry you with them ----------
var _cam_sock := ""
var _approaching_case := false
func _tick_camera() -> void:
	var cm := scene.get_node_or_null("standalone managers/camera manager")
	if cm == null or cm.get("activeSocket") == null:
		return
	var sock := str(cm.get("activeSocket"))
	if sock == _cam_sock:
		# Release positional following at the end of the camera move so the
		# player can lean over the latches. The lid starts its own camera pan.
		if _approaching_case and (not cm.moving or cm.elapsed >= cm.dur):
			_approaching_case = false
			if rig.policy == "follow" and cm.moving:
				rig.place_head(cm.cam.global_position, null)
				rig.policy = "free"
		return
	_cam_sock = sock
	_approaching_case = sock == "cash briefcase"
	if sock in ["enemy items", "yes no", "cash briefcase"]:
		rig.set_policy("follow")      # ride the camera to where the game is looking
		rig.boot.log_line("camera: following the %s" % sock)
	elif sock == "home" and rig.policy == "follow":
		rig.set_policy("seat")        # back at your place (only when coming back from a follow)
		rig.boot.log_line("camera: back at your seat")

func _item_row(name: String) -> Variant:
	for k in D.ITEMS:
		if D.ITEMS[k]["item_name"] == name:
			return D.ITEMS[k]
	return null

func _begin_hold(h, branch, snap := false) -> void:
	var node: Node3D = branch.get_parent()
	var row = _item_row(branch.itemName)
	if row == null or hold != null:
		return
	var offset: Transform3D = h.palm().affine_inverse() * node.global_transform
	if snap:
		offset = _snap_offset(h, node)
	# every visible part keeps its place on the item: the game's own table scripts (hover lift) would
	# otherwise pull the meshes back to the table while the item itself is in your hand
	var parts: Array = []
	var inv := node.global_transform.affine_inverse()
	for v in node.find_children("*", "VisualInstance3D", true, false):
		parts.append([v, inv * (v as Node3D).global_transform, (v as Node3D).transform])
	hold = {"hand": h, "node": node, "offset": offset, "orig": node.global_transform, "row": row, "started": false, "anim_seen": false, "pauses_done": [], "t0": 0.0, "use_offset": null, "parts": parts, "opened": (row["open"] as Dictionary).is_empty()}
	var ind = node.get_child(0) if node.get_child_count() > 0 else null
	if ind != null and "lerpEnabled" in ind:
		ind.lerpEnabled = false      # the game's hover lift would keep writing the item's height every frame
		hold["indicator"] = ind
	rig.boot.log_line("hold node %s (%d visible parts)" % [node.get_path(), parts.size()])
	h.holding = {"kind": "item"}
	var hd: Dictionary = (row["own"] as Dictionary).get("handle", {})
	if not hd.is_empty():
		var ho = _handle_offset(h, node, hd)
		if ho != null:
			hold["offset"] = ho
			if row["id"] == "burner_phone":
				hold["phone_frame"] = h.visual.palm_frame()
				hold["phone_axis"] = h.palm().basis.inverse() * _fist_frame(h)["thumb"]
		h.holding["pose"] = str(hd["pose"])      # kept until the item is gone from your hand
	if bool((row["own"] as Dictionary).get("gun_in_other", false)) and gun != null and not has_gun and gun_hand == null:
		var o = rig.other(h)
		if o.holding == null:
			_saw_gun = {"hand": o, "orig": gun.global_transform}
			o.holding = {"kind": "saw_gun", "pose": "gun"}
			o.haptic(0.4)
			rig.boot.log_line("%s: the shotgun is in your other hand" % row["item_name"])
	if (row["own"] as Dictionary).has("saw_sound"):
		_saw_sound_setup(row)
	if row["id"] == "cigarettes" and _tachyon_active():
		_prepare_carrot(node)
	if not hold.has("carrot") and _has_cig_sound(row):
		_cig_sound_setup(row)
	if (row["own"] as Dictionary).has("open_sound"):
		_beer_sound_setup(row)
	rig.gestures.reset()
	h.haptic(0.4)
	var op: Dictionary = row["open"]
	if op.is_empty():
		rig.hint(rig.gestures.hint(row["start_gesture"]), 4.0)
	else:
		rig.hint(rig.gestures.hint(str(op["gesture"])), 4.0)
	if ii != null and bool(ii.get("stealing")):
		rig.set_policy("seat")      # grabbed the Dealer's item: back at your place at once
		rig.boot.log_line("adrenaline: grabbed the Dealer's item, back at your place")
	rig.boot.log_line("holding %s" % row["item_name"])

func _cancel_hold() -> void:
	_restore_medicine()
	if hold == null:
		return
	_finish_carrot()
	if hold.has("indicator") and is_instance_valid(hold["indicator"]):
		hold["indicator"].lerpEnabled = true
	if hold.has("cig"):
		var cc: Dictionary = hold["cig"]
		for k in ["cig", "lighter"]:
			if cc.get(k) != null and is_instance_valid(cc[k]) and cc[k] != _cig_mouth:
				(cc[k] as Node3D).queue_free()
		if cc.get("hand2") != null:
			cc["hand2"].holding = null
		if _flame != null and is_instance_valid(_flame):
			_flame.queue_free()
		_flame = null
		if _cig_mouth != null and is_instance_valid(_cig_mouth) and _cig_until == 0.0:
			_cig_mouth.queue_free()
			_cig_mouth = null
		if is_instance_valid(hold["node"]):
			hold["node"].visible = true
		for pt in hold.get("parts", []):
			if is_instance_valid(pt[0]):
				(pt[0] as Node3D).visible = true
	if is_instance_valid(hold["node"]):
		hold["node"].global_transform = hold["orig"]
	_restore_parts()
	hold["hand"].holding = null
	hold = null

func _restore_parts() -> void:
	if hold == null:
		return
	for pt in hold.get("parts", []):
		if is_instance_valid(pt[0]):
			(pt[0] as Node3D).transform = pt[2]
	hold["parts"] = []

# ItemInteraction waits on SceneTree timers independently of AnimationPlayer.
# Advance both clocks together. Leave tracking, sound and manual pauses in real time.
var _item_rate := 0.0

func _release_item_clock() -> void:
	if _item_rate != 0.0 and is_equal_approx(Engine.time_scale, _item_rate):
		Engine.time_scale = 1.0
	_item_rate = 0.0

func _item_clock(row: Dictionary, pos: float) -> void:
	var own: Dictionary = row["own"]
	if not own.has("use_rate"):
		anim_items.speed_scale = float(row["fast_speed"]) if pos < float(row["fast_until"]) else 1.0
		return
	anim_items.speed_scale = float(hold.get("remaining_rate", 1.0))
	if _paused_for != "" or get_tree().paused or _ff_on or not is_equal_approx(Engine.time_scale, 1.0) and not is_equal_approx(Engine.time_scale, _item_rate):
		_release_item_clock()
		return
	_item_rate = float(own["use_rate"])
	Engine.time_scale = _item_rate

func _exit_tree() -> void:
	_release_item_clock()

func _tick_items(now_s: float) -> void:
	if hold == null:
		return
	var h = hold["hand"]
	var row = hold["row"]
	if not hold["started"]:
		if not is_instance_valid(hold["node"]):
			_restore_medicine()
			_finish_carrot()
			hold["hand"].holding = null
			hold = null
			return
		var node: Node3D = hold["node"]
		var op: Dictionary = row["open"]
		if not hold["opened"]:
			var by_hand: bool = str(op["gesture"]) in ["twist_part", "pull_part"]
			if (by_hand and _open_by_hand(h, node, row, op)) or (not by_hand and rig.gestures.check(str(op["gesture"]), h, rig.other(h), node, now_s)):
				hold["opened"] = true
				if row["id"] == "expired_medicine":
					_open_medicine(node, row)
					return
				if hold.has("carrot"):
					_open_carrots()
					h.haptic(0.3)
					return
				if str(op["gesture"]) != "pull_part":
					_open_part(node, op)
				for hname in op.get("hide", []):
					for pt in hold["parts"]:
						var hv: Node3D = pt[0]
						if is_instance_valid(hv) and str(hv.name).to_lower().contains(str(hname)):
							hv.visible = false
				if (row["own"] as Dictionary).has("saw_sound"):
					var so: Array = row["own"]["saw_sound"]["open"]
					_saw_play(float(so[0]), float(so[1]))
				if _has_cig_sound(row):
					var cs: Dictionary = row["own"]["sound"]
					_cig_sound(float(cs["pack"][0]), float(cs["pack"][1]))
				if (row["own"] as Dictionary).has("open_sound"):
					var bs: Dictionary = row["own"]["open_sound"]
					_beer_sound(float(bs["open"][0]), float(bs["open"][1]))
				if str(op["gesture"]) != "trigger_press":
					rig.other(h).haptic(float(D.GESTURES[str(op["gesture"])]["haptic"]), 0.08)
				h.haptic(0.3, 0.05)
				rig.boot.log_line("%s opened" % row["item_name"])
				if bool((row["own"] as Dictionary).get("use_on_open", false)):
					hold["auto_use"] = true
				else:
					rig.hint("now bring it to your mouth", 3.0)
			return
		if hold.has("carrot"):
			_tick_carrot(now_s)
			return
		if row["start_gesture"] == "light_cigarette":
			_tick_cig(h, node, now_s)
		if (row["own"] as Dictionary).has("saw_sound"):
			_saw_tick(h, row)
		if hold.has("dose") and not _tick_dose(node):
			return
		var by_trigger: bool = bool(D.ASSIST["trigger_uses_item"]["value"]) and op.is_empty() and row["pin"] != "own" and h.pressed(h.trigger_id())
		var by_alt: bool = row["alt_gesture"] != "" and rig.gestures.check(row["alt_gesture"], h, rig.other(h), node, now_s)
		if hold.has("dose") or bool(hold.get("auto_use", false)) or rig.gestures.check(row["start_gesture"], h, rig.other(h), node, now_s) or by_trigger or by_alt:
			if row["own"].has("saw_sound"):
				_saw_play(float(row["own"]["saw_sound"]["cut_from"]))
			if row["own"].has("start_at") and not hold.has("dose"):
				hold["use_offset"] = hold["offset"]
				hold["pending_copy"] = _copy_meshes(node)
			if row["pin"] == "own":
				if hold.has("cig"):
					_cig_start_use()      # the lighter stays in your hand, the cigarette at your mouth
				else:
					_make_ghost(node, row)      # your own copy stays in your hand; the game's animation copy stays hidden
				_mute_tracks(row)
			_restore_parts()
			hold["started"] = true
			hold["t0"] = now_s
			rig.boot.log_line("use %s%s" % [row["item_name"], " (trigger)" if by_trigger else ""])
			ii.PickupItemFromTable(node, row["item_name"])
			if row["pin"] == "face":
				h.holding = null      # the game brings it to your mouth: the hand is free again
		return
	if hold.has("carrot"):
		_eat_carrot(now_s - float(hold["t0"]))
	# using: follow the game's own animation
	if row["use_anim"] == "":
		if not is_instance_valid(hold["node"]) or now_s - hold["t0"] > 2.0:
			_end_hold()
		return
	var playing: bool = anim_items != null and anim_items.is_playing() and anim_items.current_animation == row["use_anim"]
	if playing:
		if not hold["anim_seen"] and row["own"].has("start_at"):
			_clear_pending_copy()
			var start := float(row["own"]["start_at"])
			anim_items.seek(start, true)
			_seek_item_sound(start)
		if not hold["anim_seen"] and row["own"].has("sound_from"):
			# Short replacement clips in Tachyon's Laboratory already start at the click.
			var speaker = ii.get("speaker_interaction")
			var offset := float(row["own"]["sound_from"])
			if speaker and speaker.stream and speaker.stream == ii.get("sound_use_adrenaline") and speaker.stream.get_length() > offset:
				speaker.play(offset)
		hold["anim_seen"] = true
		var pos := anim_items.current_animation_position
		_item_clock(row, pos)
		for p in row["pauses"]:
			if pos >= float(p["at"]) and not (p["at"] in hold["pauses_done"]):
				if _paused_for == "":
					_paused_for = p["gesture"]
					_release_item_clock()
					_hold_game(true)
					rig.gestures.reset()
					rig.hint(rig.gestures.hint(p["gesture"]), 6.0)
					if str(p["gesture"]) == "beer_rack":
						_beer_rack_start()
					elif str(p["gesture"]) == "snap":
						_start_phone_loop()
						var speaker = ii.get("speaker_interaction")
						if speaker != null and speaker.stream == ii.get("sound_use_burnerphone"):
							speaker.stop()
					elif p.has("freeze_node"):
						var fz: Node3D = scene.get_node_or_null(p["freeze_node"])
						if fz:
							_rack_freeze = {"node": fz, "xf": fz.transform, "until": float(p["freeze_until"])}
				elif rig.gestures.check(p["gesture"], h, rig.other(h), scene.get_node_or_null("player item interaction parent/" + row["hold_node"]), now_s) or (p["gesture"] != "snap" and _trigger_skip()):
					hold["pauses_done"].append(p["at"])
					_pause_t0 = 0.0
					_paused_for = ""
					_hold_game(false)
					_beer_rack_end()      # no-op unless the beer rack is running
					if str(p["gesture"]) == "snap":
						if not scene.has_node("TLabCafeFoley") and not _seek_item_sound(6.82):
							_play_crack()
						_stop_phone_loop()
						var oh = rig.other(h)
						if oh.holding.has("screen_offset"):
							hold["screen_offset"] = oh.holding["screen_offset"]
					if p.has("seek"):
						var to := float(p["seek"])
						if row["own"].has("use_rate"):
							# The hand replaced part of the animation while its timer was
							# frozen. Fit the remaining frames to the timer without skipping events.
							var length := anim_items.current_animation_length
							hold["remaining_rate"] = clampf((length - to) / maxf(0.01, length - pos), 0.1, 1.0)
							_item_clock(row, to)
						anim_items.seek(to, true)
	elif hold["anim_seen"] or now_s - hold["t0"] > 6.0:
		_end_hold()

# The game plays each recording as one clip from ItemInteraction.
func _seek_item_sound(at: float) -> bool:
	var speaker = ii.get("speaker_interaction")
	if speaker == null or speaker.stream == null or speaker.stream.get_length() <= at:
		return false
	var key := "sound_use_medicine" if hold["row"]["id"] == "expired_medicine" else "sound_use_burnerphone"
	if speaker.stream != ii.get(key):
		return false
	speaker.play(at)
	return true

# The table item has a hidden hinge and a closed shell. Show the open
# animation mesh, then slide the blister and the pill out together.
func _open_medicine(node: Node3D, row: Dictionary) -> void:
	var hinge := node.get_node_or_null("medicine lid pivot") as Node3D
	var blister := node.get_node_or_null("expired medicine blister pack") as Node3D
	var cap := node.get_node_or_null("expired medicine blister pack/expired medicine cap") as MeshInstance3D
	var body := item_parent.get_node_or_null(row["hold_node"]) as MeshInstance3D if item_parent else null
	var source := body.get_node_or_null("expired medicine blister pack/expired medicine pill in pack") as MeshInstance3D if body else null
	var mesh := source.mesh if source and source.mesh else (cap.mesh if cap else null)
	var dose := {"hinge": hinge, "cap": cap, "mesh": mesh, "hand": rig.other(hold["hand"]), "pill": null}
	hold["dose"] = dose
	if hinge:
		dose.hinge_visible = hinge.visible
		hinge.visible = true
	if cap:
		dose.cap_visible = cap.visible
		cap.visible = true
	if node is MeshInstance3D and body and body.mesh:
		dose.shell = node.mesh
		node.mesh = body.mesh
	_open_part(node, row["open"])
	var animation := anim_items.get_animation(row["use_anim"]) if anim_items and anim_items.has_animation(row["use_anim"]) else null
	var position_key = _sample(animation, row["hold_node"] + "/expired medicine blister pack:position", 1.28) if animation else null
	var shift := Vector3(-1.9, 0, 0)
	if blister and position_key is Vector3:
		shift = position_key - blister.position
	for pt in hold["parts"]:
		if pt[0] == blister or pt[0] == cap:
			pt[1] = (pt[1] as Transform3D).translated(shift)
	_play_lid()
	rig.hint("Grip the pill with your free hand", 4.0)

func _drop_dose() -> void:
	var d: Dictionary = hold["dose"]
	if is_instance_valid(d.pill):
		d.pill.queue_free()
	d.pill = null
	if d.hand.holding != null and d.hand.holding.get("kind") == "dose":
		d.hand.holding = null
	if is_instance_valid(d.cap):
		d.cap.visible = true

func _restore_medicine() -> void:
	if not hold or not hold.has("dose"):
		return
	var d: Dictionary = hold["dose"]
	_drop_dose()
	if is_instance_valid(d.hinge):
		d.hinge.visible = d.hinge_visible
	if is_instance_valid(d.cap):
		d.cap.visible = d.cap_visible
	if is_instance_valid(hold["node"]):
		if d.has("shell"):
			hold["node"].mesh = d.shell
		hold["node"].visible = true

func _tick_dose(node: Node3D) -> bool:
	var d: Dictionary = hold["dose"]
	var hand = d.hand
	var params: Dictionary = D.GESTURES["dose"]["params"]
	if d.pill == null:
		if hand.holding != null or not hand.pressed(hand.grab_id()):
			return false
		var target := _aabb_center(d.cap) if is_instance_valid(d.cap) else node.global_position
		var palm: Transform3D = hand.palm()
		var reach := minf(palm.origin.distance_to(target), palm.origin.distance_to(node.global_position))
		if reach > float(params["reach_m"]) * s():
			return false
		var pill := MeshInstance3D.new()
		pill.mesh = d.mesh
		if not pill.mesh:
			var ball := SphereMesh.new()
			ball.radius = 0.008 * s()
			ball.height = 2.0 * ball.radius
			pill.mesh = ball
		scene.add_child(pill)
		d.pill = pill
		var fist := _fist_frame(hand)
		var pinch := palm * Vector3(0, 0, -0.055 * s())
		if not fist.is_empty():
			pinch = fist.pc + (fist.f * 0.045 + fist.n * 0.04 + fist.thumb * 0.03) * s()
		d.point = palm.affine_inverse() * pinch
		d.center = pill.get_aabb().get_center()
		d.basis = (d.cap.global_transform.basis if is_instance_valid(d.cap) else Basis.IDENTITY)
		d.basis = palm.basis.inverse() * d.basis
		if is_instance_valid(d.cap):
			d.cap.visible = false
		hand.holding = {"kind": "dose", "pose": "cap"}
		hand.haptic(0.45)
		rig.hint("Bring the pill to your mouth", 4.0)
		_pin_dose()
		return false
	if not hand.down(hand.grab_id()):
		if d.get("released", false):
			_cancel_hold()
		else:
			_drop_dose()
		return false
	_pin_dose()
	if not rig.gestures.check("dose", hold["hand"], hand, d.pill, Time.get_ticks_msec() / 1000.0):
		return false
	_restore_medicine()
	hold["hand"].holding = null
	node.visible = false
	return true

func _pin_dose() -> void:
	var d: Dictionary = hold["dose"]
	if is_instance_valid(d.pill):
		d.pill.global_transform = d.hand.palm() * Transform3D(d.basis, d.point - d.basis * d.center)

func _play_lid() -> void:
	var sound := AudioStreamPlayer.new()
	sound.stream = ii.get("sound_use_medicine")
	if not sound.stream:
		sound.free()
		return
	var speaker = ii.get("speaker_interaction")
	if speaker:
		sound.bus = speaker.bus
		sound.volume_db = speaker.volume_db
	add_child(sound)
	sound.play(0.45)
	get_tree().create_timer(0.38).timeout.connect(sound.queue_free)

func _clear_pending_copy() -> void:
	if hold and is_instance_valid(hold.get("pending_copy")):
		hold["pending_copy"].queue_free()
		hold.erase("pending_copy")

# an item's moving part (the beer's tab) turned open about its own longest side, as the hand pries it
func _open_part(node: Node3D, op: Dictionary) -> void:
	for pt in hold.get("parts", []):
		var v: Node3D = pt[0]
		if is_instance_valid(v) and str(v.name).to_lower().contains(str(op["part_has"])) and op.has("anim_track") and anim_items != null:
			var a: Animation = anim_items.get_animation(str(hold["row"]["use_anim"]))
			var rot = _sample(a, str(op["anim_track"]), float(op["at"])) if a else null
			if rot != null and v.get_parent() is Node3D:
				# the part as the game's own animation opens it, in the item's own space
				if op.has("pivot"):
					var pivot := node.get_node_or_null(op["pivot"]) as Node3D
					if pivot and pivot == v.get_parent():
						pt[1] = Transform3D(Basis.from_euler(rot), pivot.position) * v.transform
						return
				var local := Transform3D(Basis.from_euler(rot).scaled(v.scale), v.position)
				pt[1] = node.global_transform.affine_inverse() * (v.get_parent() as Node3D).global_transform * local
				rig.boot.log_line("%s opened as the game's animation opens it" % v.name)
				return
		if is_instance_valid(v) and str(v.name).to_lower().contains(str(op["part_has"])) and op.has("deg"):
			var ab: AABB = (v as VisualInstance3D).get_aabb() if v is VisualInstance3D else AABB()
			var ax := Vector3.RIGHT
			if ab.size.z > ab.size.x:
				ax = Vector3.BACK
			pt[1] = (pt[1] as Transform3D) * Transform3D(Basis(ax, deg_to_rad(float(op["deg"]))), Vector3.ZERO)
			rig.boot.log_line("%s pried open" % v.name)
			return
	rig.boot.log_line("no part named '%s' on %s: opened without moving one" % [op["part_has"], node.name])

# the trigger also finishes a step the game is waiting for (after a moment, so a held trigger doesn't)
var _pause_t0 := 0.0
func _trigger_skip() -> bool:
	if not bool(D.ASSIST["trigger_uses_item"]["value"]):
		return false
	if _pause_t0 == 0.0:
		_pause_t0 = Time.get_ticks_msec() / 1000.0
	if Time.get_ticks_msec() / 1000.0 - _pause_t0 < 0.5:
		return false
	for hh in [rig.left, rig.right]:
		if hh.pressed(hh.trigger_id()) and hh != gun_hand:
			_pause_t0 = 0.0
			rig.boot.log_line("waiting step done with the trigger")
			if _rack != null:
				_end_rack()
			return true
	return false

func _end_hold() -> void:
	_release_item_clock()
	_restore_medicine()
	_stop_phone_loop()
	_finish_carrot()
	_clear_pending_copy()
	if hold:
		var other = rig.other(hold["hand"])
		if other.holding != null and other.holding.get("kind") == "phone_screen":
			other.holding = null
	_free_ghost()
	_rack_freeze = null
	_end_rack()
	_beer_rack_end()
	if anim_items:
		anim_items.speed_scale = 1.0
	if _paused_for != "":
		_paused_for = ""
		_hold_game(false)
	if item_parent:
		item_parent.global_transform = item_parent_orig
	if hold and hold.has("root_orig") and is_instance_valid(hold.get("root")):
		hold["root"].transform = hold["root_orig"]
	if hold:
		_restore_parts()
		hold["hand"].holding = null
	hold = null

# Move the wrist and the phone together, including the temporary copy and the open phone.
func _phone_grip(h) -> Transform3D:
	var grip: Transform3D = h.palm()
	var frame: Transform3D = h.visual.palm_frame()
	var trim: Transform3D = frame * hold["phone_frame"].affine_inverse()
	var axis: Vector3 = (trim.basis * hold["phone_axis"]).normalized()
	# The palm supports the back, the hinge points up. Work entirely in
	# grip space so head motion never counter-rotates a tracked wrist.
	var front := frame.basis.y.slide(axis).normalized()
	var tilt := Basis(Vector3.RIGHT, deg_to_rad(-20.0))
	var turn := tilt * Basis(axis.cross(front), axis, front).transposed()
	var wrist := Transform3D(turn, frame.origin - turn * frame.origin)
	h.visual.transform = wrist
	return grip * wrist * trim

func _pin_item() -> void:
	if hold == null:
		return
	var h = hold["hand"]
	var row = hold["row"]
	if hold.has("carrot") and (hold["started"] or hold.carrot.released):
		return
	if hold.has("dose"):
		_pin_dose()
		if hold["started"]:
			var base := item_parent.get_node_or_null(row["pin_root"]) as Node3D if item_parent else null
			if base:
				base.visible = false
			return
		if hold.dose.get("released", false):
			return
	var grip_xf: Transform3D = _phone_grip(h) if hold.has("phone_frame") else h.palm()
	if hold.has("pending_copy") and not hold["anim_seen"]:
		if is_instance_valid(hold["pending_copy"]):
			hold["pending_copy"].global_transform = grip_xf * hold["offset"]
		if is_instance_valid(hold["node"]):
			hold["node"].visible = false
		return
	if hold["started"] and row["pin"] == "own":
		_pin_ghost()
		return
	if not hold["started"] or (is_instance_valid(hold["node"]) and not hold["anim_seen"]):
		if is_instance_valid(hold["node"]):
			var nx: Transform3D = grip_xf * hold["offset"]
			hold["node"].global_transform = nx
			if not hold["started"]:
				for pt in hold["parts"]:
					if is_instance_valid(pt[0]):
						(pt[0] as Node3D).global_transform = nx * pt[1]
			hold["apart"] = held_apart()      # as drawn: measured right after placing it
			var tnow := Time.get_ticks_msec()
			if tnow - int(hold.get("diag", 0)) > 1000:
				hold["diag"] = tnow
				rig.boot.log_line("held %s: item %.2f m from the palm, %.2f m from the mouth" % [hold["node"].name, hold["apart"], held_mouth_dist()])
		if not hold["anim_seen"]:
			return
	if not hold["anim_seen"] or anim_items == null:
		return
	var pos := anim_items.current_animation_position
	if row["pin"] == "hand" and pos > float(row["pin_until"]):
		if item_parent:
			item_parent.global_transform = item_parent_orig
		return
	match row["pin"]:
		"face":
			if item_parent:
				var body: Transform3D = rig.body_xf()
				item_parent.global_transform = body * rig.seat_xf().affine_inverse() * item_parent_orig
		"hand":
			var root: Node3D = scene.get_node_or_null("player item interaction parent/" + row["pin_root"])
			var body_n: Node3D = scene.get_node_or_null("player item interaction parent/" + row["hold_node"])
			if root == null or body_n == null:
				return
			if not hold.has("root_orig"):
				hold["root"] = root
				hold["root_orig"] = root.transform
			if item_parent:
				item_parent.global_transform = item_parent_orig
			var rel := root.global_transform.affine_inverse() * body_n.global_transform
			if hold["use_offset"] == null:
				var as_seen: Transform3D = rig.body_xf() * rig.seat_xf().affine_inverse() * body_n.global_transform
				var hb: Basis = h.palm().basis.orthonormalized()
				hold["use_offset"] = Transform3D(hb.inverse() * as_seen.basis, Vector3(0, 0, -0.04 * s()))
			root.global_transform = grip_xf * hold["use_offset"] * rel.affine_inverse()
			if hold.has("screen_offset"):
				var broken := root.get_node_or_null("burner phone screen_main2") as Node3D
				if broken:
					broken.global_transform = rig.other(h).palm() * hold["screen_offset"]
			elif _paused_for == "snap":
				var pivot := body_n.get_node_or_null("burner phone pivot") as Node3D
				var other = rig.other(h)
				if pivot:
					if not hold.has("open_angle"):
						hold["open_angle"] = pivot.rotation.z
					pivot.rotation.z = hold["open_angle"]
					if other.holding != null and other.holding.has("screen_offset"):
						var target: Transform3D = other.palm() * other.holding["screen_offset"]
						var local := body_n.to_local(target.origin) - pivot.position
						var delta := wrapf(atan2(local.y, local.x) - pivot.rotation.z - 0.08, -PI, PI)
						pivot.rotation.z += clampf(delta, -0.55, 0.55)

# how far the middle of the held item is from your mouth (metres), as the to_mouth gesture measures it
func held_mouth_dist() -> float:
	if hold == null or not is_instance_valid(hold["node"]):
		return INF
	var head: Transform3D = rig.head_xf()
	var mouth := head.origin - head.basis.y.normalized() * float(D.GESTURES["to_mouth"]["params"]["below_eyes"]) * s()
	return _visible_mid(hold["node"]).distance_to(mouth) / s()

func _visible_mid(n: Node3D) -> Vector3:
	var vis := n.find_children("*", "VisualInstance3D", true, false)
	if n is VisualInstance3D:
		vis.append(n)
	if vis.is_empty():
		return n.global_position
	var ab: AABB = (vis[0] as VisualInstance3D).global_transform * (vis[0] as VisualInstance3D).get_aabb()
	for v in vis:
		ab = ab.merge((v as VisualInstance3D).global_transform * (v as VisualInstance3D).get_aabb())
	return ab.get_center()

# how far the middle of what you see of the held item is from your palm (metres)
func held_apart() -> float:
	if hold == null or not is_instance_valid(hold["node"]):
		return INF
	var vis := (hold["node"] as Node3D).find_children("*", "VisualInstance3D", true, false)
	if vis.is_empty():
		return (hold["node"] as Node3D).global_position.distance_to(hold["hand"].palm().origin) / s()
	var ab: AABB = (vis[0] as VisualInstance3D).global_transform * (vis[0] as VisualInstance3D).get_aabb()
	for v in vis:
		ab = ab.merge((v as VisualInstance3D).global_transform * (v as VisualInstance3D).get_aabb())
	return ab.get_center().distance_to(hold["hand"].palm().origin) / s()

# ---------- the item you take out of the briefcase ----------
func _carry_pending() -> bool:
	return itm != null and is_instance_valid(itm.get("activeItem")) and itm.get("moving") == true and not _item_on_grid(itm.activeItem)

func _item_on_grid(n: Node3D) -> bool:
	var inter = n.get_child(1) if n.get_child_count() > 1 else null
	return inter != null and inter.get("isPlayerSide") == true

# the item flies into the hand that opened the box: its middle sits in your palm, as it was turned
func _snap_offset(h, node: Node3D) -> Transform3D:
	var mid := node.global_position
	var vis := node.find_children("*", "VisualInstance3D", true, false)
	if vis.size() > 0:
		var ab: AABB = (vis[0] as VisualInstance3D).global_transform * (vis[0] as VisualInstance3D).get_aabb()
		for v in vis:
			ab = ab.merge((v as VisualInstance3D).global_transform * (v as VisualInstance3D).get_aabb())
		mid = ab.get_center()
	var palm: Transform3D = h.palm()
	var fwd: float = float(D.ASSIST["carry_to_hand"]["value"]["snap_forward_m"]) * s()
	var want: Vector3 = palm * Vector3(0, 0, -fwd)
	var placed := node.global_transform
	placed.origin += want - mid
	return palm.affine_inverse() * placed

# an item held by its handle: the handle is the narrow end of the item's longest side (read from its own
# mesh); it lies across your fist, the head (the lens) out of the thumb side, its face along your fingers
func _handle_offset(h, node: Node3D, hd: Dictionary) -> Variant:
	var fist := _fist_frame(h)
	if fist.is_empty():
		return null
	var inv := node.global_transform.affine_inverse()
	var pts := PackedVector3Array()
	var meshes: Array = node.find_children("*", "MeshInstance3D", true, false)
	if node is MeshInstance3D:
		meshes.append(node)      # the item's own mesh (the handle) is part of it too
	var names := PackedStringArray()
	for v in meshes:
		var mi := v as MeshInstance3D
		if mi.mesh == null or not mi.is_visible_in_tree():
			continue
		var to_node: Transform3D = inv * mi.global_transform
		var faces := mi.mesh.get_faces()
		for p in faces:
			pts.append(to_node * p)
		names.append("%s (%d)" % [mi.name, faces.size()])
	rig.boot.log_line("%s shape from: %s" % [node.name, ", ".join(names)])
	if pts.size() < 12:
		rig.boot.log_line("handle: no mesh to read on %s, held as before" % node.name)
		return null
	var box := AABB(pts[0], Vector3.ZERO)
	for p in pts:
		box = box.expand(p)
	var ax := box.get_longest_axis_index()
	var thin := box.get_shortest_axis_index()
	if thin == ax:
		rig.boot.log_line("handle: %s has no long side, held as before" % node.name)
		return null
	var len_l: float = box.size[ax]
	var lo: float = box.position[ax]
	var hi: float = lo + len_l
	var mid := box.get_center()
	# the narrow end is the handle: how wide the item is near each end
	var wide := [0.0, 0.0]
	for p in pts:
		var w := 0.0
		for k in 3:
			if k != ax:
				w = max(w, abs(p[k] - mid[k]))
		if p[ax] < lo + len_l * 0.25:
			wide[0] = max(wide[0], w)
		elif p[ax] > hi - len_l * 0.25:
			wide[1] = max(wide[1], w)
	var end_lo: bool = wide[0] < wide[1]
	if hd.has("head_child"):
		var hc := node.find_child(str(hd["head_child"]), true, false) as Node3D
		if hc != null:
			end_lo = (inv * hc.global_position)[ax] >= mid[ax]      # the head is the end the hinge is at
	var sgn: float = 1.0 if end_lo else -1.0          # from the handle's end toward the head
	var at: float = (lo if end_lo else hi) + sgn * len_l * float(hd["grip_at"])
	# the handle's middle line and thickness, from every point of the handle's half (a plain handle has
	# points only at its ends, none right where the fist holds it)
	var c := Vector3.ZERO
	var nc := 0
	var hend: float = lo if end_lo else hi
	for p in pts:
		if abs(p[ax] - hend) <= len_l * 0.4:
			c += p
			nc += 1
	if nc == 0:
		rig.boot.log_line("handle: no points at the handle end of %s, held as before" % node.name)
		return null
	c /= nc
	c[ax] = at
	var rad := 0.0
	for p in pts:
		if abs(p[ax] - hend) <= len_l * 0.4:
			var d := p - c
			d[ax] = 0.0
			rad = max(rad, d.length())
	var la := Vector3.ZERO
	la[ax] = sgn
	var ln := Vector3.ZERO
	ln[thin] = 1.0
	var xf := node.global_transform
	var b: Basis = xf.basis
	var a_w: Vector3 = (b * la).normalized()
	var n_w: Vector3 = (b * ln).normalized()
	var wa: Vector3 = fist["thumb"]
	var f: Vector3 = fist["n"] if str(hd.get("face", "fingers")) == "palm" else fist["f"]
	var wn: Vector3 = f - wa * f.dot(wa)
	if wn.length() < 0.001:
		return null
	wn = wn.normalized()
	var fc_node := node.find_child(str(hd["face_child"]), true, false) as Node3D if hd.has("face_child") else null
	if fc_node != null:
		var side: float = -1.0 if bool(hd.get("face_child_toward", false)) else 1.0
		if n_w.dot(fc_node.global_position - node.global_transform * c) * side < 0.0:
			n_w = -n_w      # the face that child sits on is the one turned that way (the inverter's dial; the pack's hinge toward you)
	elif n_w.dot(wn) < 0.0 and not bool(hd.get("face_fixed", false)):
		n_w = -n_w      # either face of the lens: the turn that keeps it nearest to how it lies
	var cur := Basis(a_w, n_w, a_w.cross(n_w))
	var want := Basis(wa, wn, wa.cross(wn))
	xf.basis = (want * cur.inverse()) * b
	if hd.has("roll_deg"):
		xf.basis = Basis(wa, deg_to_rad(float(hd["roll_deg"]))) * xf.basis      # turned round its long axis
	if hd.has("shift_m"):
		c += (la.cross(ln)) * float(hd["shift_m"]) * s()      # a lateral shift of the grip (the phone sits to the side)
	var r_w: float = rad * b.get_scale().x
	if hd.get("flat", false):
		# A flat item's palm clearance is its half-thickness, not its half-width.
		c[thin] = mid[thin]
		if hd.get("pose") == "burner":
			# Asymmetric lid geometry biases the vertex mean. Use the actual
			# edges and leave room for the four fingers on the opposite side.
			var width := 3 - ax - thin
			var toward_fingers := signf(xf.basis[width].dot(fist["f"]))
			c[width] = mid[width] - toward_fingers * box.size[width] * 0.27
		r_w = 0.5 * box.size[thin] * b.get_scale()[thin]
	var grip_pt: Vector3 = (fist["pc"] as Vector3) + (fist["n"] as Vector3) * (r_w + float(hd["palm_gap_m"]) * s())
	xf.origin = grip_pt - xf.basis * c
	rig.boot.log_line("%s held by its handle: %.2f m long, handle %.3f m thick, head at the %s end" % [node.name, len_l * b.get_scale().x / s(), r_w * 2.0 / s(), "high" if end_lo else "low"])
	return h.palm().affine_inverse() * xf

var _carry_owner = null
var _carry_waiting := false
var _box_opened := false
var _box_opened_at := 0.0

# every game animation track that moves this node or one of its parents (not the room itself): switched
# off while the node is in your hand, so the game's own animation can't pull it out of your hand
func tracks_on(node: Node) -> Array:
	var out: Array = []
	for ap in scene.find_children("*", "AnimationPlayer", true, false):
		var apl := ap as AnimationPlayer
		var root: Node = apl.get_node_or_null(apl.root_node)
		if root == null:
			continue
		for an in apl.get_animation_list():
			var a: Animation = apl.get_animation(an)
			for t in a.get_track_count():
				if not a.track_is_enabled(t):
					continue
				var tp := str(a.track_get_path(t))
				var n: Node = root.get_node_or_null(NodePath(tp.split(":")[0]))
				if n == null or n == scene or n.get_parent() == scene:
					continue
				if n == node or n.is_ancestor_of(node):
					var prop := tp.split(":")[1] if tp.contains(":") else ""
					if a.track_get_type(t) in [Animation.TYPE_POSITION_3D, Animation.TYPE_ROTATION_3D, Animation.TYPE_SCALE_3D] or prop in ["position", "rotation", "transform", "global_transform", "quaternion", "basis"]:
						out.append([a, t, "%s/%s %s" % [scene.get_path_to(apl), an, tp]])
	return out

func set_tracks(tracks: Array, on: bool) -> void:
	for e in tracks:
		(e[0] as Animation).track_set_enabled(int(e[1]), on)

func _begin_carry(h) -> void:
	var ai: Node3D = itm.activeItem
	carry = {"hand": h, "node": ai, "offset": _snap_offset(h, ai), "armed": h.down(h.grab_id()), "t0": Time.get_ticks_msec() / 1000.0, "slot": -1}
	carry["tracks"] = tracks_on(ai)
	set_tracks(carry["tracks"], false)
	# the game's ItemManager slides the item to its display spot and keeps writing that spot every frame
	# (LerpItem while 'moving'); stopped, so the item stays in your hand. PlaceDownItem slides it from
	# wherever your hand has it down onto the square.
	if "moving" in itm:
		itm.moving = false
	carry["checks"] = [carry["t0"] + 0.1, carry["t0"] + 1.0]
	var names: Array = []
	for e in carry["tracks"]:
		names.append(e[2])
	rig.boot.log_line("box item %s: %d game animation tracks on it switched off while held: %s" % [scene.get_path_to(ai), names.size(), ", ".join(names)])
	h.holding = {"kind": "carry"}
	h.haptic(0.4)
	rig.boot.log_line("item from the box in the %s hand" % h.side)
	rig.hint("let go of grip over a free spot on your side of the table", 3.0)

func _tick_carry() -> void:
	if _box_opened and carry == null and not _carry_pending() and Time.get_ticks_msec() / 1000.0 - _box_opened_at > float(D.ASSIST["carry_to_hand"]["value"]["retry_after_s"]):
		_box_opened = false      # the game didn't hand an item over (the box was still busy): grab again
		rig.boot.log_line("box grab gave no item: grab again")
	if carry == null and _box_opened and _carry_pending():
		# the hand that opened the box, else whichever hand is free; wait while both are full
		var h = _carry_owner if _carry_owner != null else rig.right
		if h.holding != null:
			h = rig.other(h)
		if h.holding == null:
			_carry_owner = null
			_box_opened = false
			_begin_carry(h)
		elif not _carry_waiting:
			_carry_waiting = true
			rig.boot.log_line("item from the box waits: both hands are full")
	else:
		_carry_waiting = false
	if carry != null and not is_instance_valid(carry["node"]):
		carry["hand"].holding = null
		set_tracks(carry["tracks"], true)
		carry = null
		_show_slot(-1)
	if carry != null:
		var h = carry["hand"]
		if not carry["armed"] and h.down(h.grab_id()):
			carry["armed"] = true      # grip was already let go when it arrived: the next let-go places it
		# over a free slot: the item glows and the controller ticks, so you know letting go places it there
		var slot := _carry_slot()
		var now := Time.get_ticks_msec() / 1000.0
		if slot != carry["slot"]:
			carry["slot"] = slot
			carry["slot_t"] = now
			if slot >= 0:
				h.haptic(0.25, 0.03)
		if "moving" in itm and itm.moving:
			itm.moving = false      # still yours: the game's slide to its display spot stays off
		_set_carry_glow(slot >= 0)
		_show_slot(slot)
		if not (carry["checks"] as Array).is_empty() and now >= float(carry["checks"][0]):
			carry["checks"].pop_front()
			var want: Vector3 = (h.palm() * (carry["offset"] as Transform3D)).origin
			rig.boot.log_line("box item check: %.3f m from where your hand holds it" % ((carry["node"] as Node3D).global_position.distance_to(want) / s()))
		# not gripping and held over a free square for a moment: it goes down there by itself (when switched on)
		var cv: Dictionary = D.ASSIST["carry_to_hand"]["value"]
		if bool(cv["auto_place"]) and slot >= 0 and not h.down(h.grab_id()) and now - float(carry.get("slot_t", now)) >= float(cv["dwell_place_s"]) and now - float(carry["t0"]) >= float(cv["min_carry_s"]):
			carry["armed"] = true
			rig.boot.log_line("box item rested over a free square")
			_drop_carry()

# the free slot the carried item is over (-1: none)
func _carry_slot() -> int:
	if carry == null or itm == null or not is_instance_valid(carry["node"]):
		return -1
	var cv: Dictionary = D.ASSIST["carry_to_hand"]["value"]
	var palm: Transform3D = carry["hand"].palm()
	var at: Vector3 = (palm * (carry["offset"] as Transform3D)).origin
	var reach: float = float(D.INTERACTIONS["grid_slot"]["reach_m"]) * float(cv["slot_reach_x"])
	var best := -1
	var bd := INF
	var aim_best := -1
	var aim_d := INF
	var grids: Array = itm.gridParentArray
	var aim_dir: Vector3 = -(palm.basis.orthonormalized().z)
	for i in grids.size():
		var g: Node3D = grids[i]
		var br = g.get_child(0)
		if br == null or not br.get("interactionAllowed") or itm.gridOccupiedArray[i]:
			continue
		var gp: Vector3 = g.global_position
		var above: float = (at.y - gp.y) / s()
		var d: float = _flat_dist(gp, at) / s()      # across the table: the item need not touch it
		if above >= -0.1 and above <= float(cv["slot_above_m"]) and d < bd:
			bd = d
			best = i
		# beyond your reach: where the line out of your hand meets the table
		if aim_dir.y < -0.05:
			var k: float = (gp.y - at.y) / aim_dir.y
			if k > 0.0 and k / s() <= float(cv["slot_aim_m"]):
				var hit: Vector3 = at + aim_dir * k
				var ad: float = _flat_dist(gp, hit) / s()
				if ad < aim_d:
					aim_d = ad
					aim_best = i
	if best >= 0 and bd <= reach:
		return best
	if aim_best >= 0 and aim_d <= float(D.INTERACTIONS["grid_slot"]["reach_m"]):
		return aim_best
	return -1

var _slot_light: MeshInstance3D = null
func _show_slot(slot: int) -> void:
	if slot < 0 or itm == null:
		if _slot_light != null and is_instance_valid(_slot_light):
			_slot_light.visible = false
		return
	var g: Node3D = itm.gridParentArray[slot]
	var size := Vector3(0.12, 0.004, 0.12) * s()
	var at: Transform3D = g.global_transform
	for c in g.find_children("*", "CollisionShape3D", true, false):
		var sh = (c as CollisionShape3D).shape
		if sh is BoxShape3D:
			var gs: Vector3 = (c as Node3D).global_transform.basis.get_scale()
			size = Vector3((sh as BoxShape3D).size.x * gs.x, 0.004 * s(), (sh as BoxShape3D).size.z * gs.z)
			at = (c as Node3D).global_transform
			break
	if _slot_light == null or not is_instance_valid(_slot_light):
		_slot_light = MeshInstance3D.new()
		_slot_light.name = "BuckshotVR square light"
		var m := StandardMaterial3D.new()
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		var c: Array = D.ASSIST["carry_to_hand"]["value"]["slot_color"]
		m.albedo_color = Color(float(c[0]), float(c[1]), float(c[2]), float(c[3]))
		m.no_depth_test = false
		_slot_light.material_override = m
		_slot_light.mesh = BoxMesh.new()
		scene.add_child(_slot_light)
	(_slot_light.mesh as BoxMesh).size = Vector3(abs(size.x), abs(size.y), abs(size.z))
	var flat := Basis(Vector3.UP, at.basis.get_euler().y)
	var y: float = table_y + 0.003 * s() if table_y > -INF else at.origin.y
	_slot_light.global_transform = Transform3D(flat, Vector3(at.origin.x, y, at.origin.z))
	_slot_light.visible = true

var _carry_glowing: Array = []
func _set_carry_glow(on: bool) -> void:
	var want: Array = []
	if on and carry != null and is_instance_valid(carry["node"]):
		want = (carry["node"] as Node).find_children("*", "MeshInstance3D", true, false)
		if carry["node"] is MeshInstance3D:
			want.append(carry["node"])
	for mi in _carry_glowing:
		if is_instance_valid(mi) and not (mi in want):
			(mi as MeshInstance3D).material_overlay = null
	if not want.is_empty() and _glow_mat != null:      # the reach glow material (made by _show_highlight every frame)
		for mi in want:
			(mi as MeshInstance3D).material_overlay = _glow_mat
	_carry_glowing = want

func _drop_carry() -> void:
	if not carry["armed"]:
		return
	var h = carry["hand"]
	var node: Node3D = carry["node"]
	if not is_instance_valid(node) or itm == null:
		h.holding = null
		set_tracks(carry["tracks"], true)
		carry = null
		_set_carry_glow(false)
		_show_slot(-1)
		return
	var best := _carry_slot()
	var quick: bool = Time.get_ticks_msec() / 1000.0 - float(carry["t0"]) < float(D.ASSIST["carry_to_hand"]["value"]["min_carry_s"])
	if best >= 0 and not quick:
		h.holding = null
		set_tracks(carry["tracks"], true)
		carry = null
		_set_carry_glow(false)
		_show_slot(-1)
		rig.boot.log_line("place item on grid %d" % best)
		im.InteractWithGrid(best)
		h.haptic(0.5)
	else:
		# not over a free slot (or the grip that opened the box let go as it arrived): it stays in your hand
		if quick:
			rig.boot.log_line("item from the box arrived as grip was let go: it stays in the hand")
		h.haptic(0.15, 0.03)
		rig.hint("hold it over a free spot on your side of the table and let go", 2.5)

func _pin_carry() -> void:
	if carry != null and is_instance_valid(carry["node"]):
		carry["node"].global_transform = carry["hand"].palm() * carry["offset"]

# ---------- kicking doors with the game's own leg ----------
func _setup_leg() -> void:
	for n in scene.find_children("interaction branch*", "Node", true, false):
		if "interactionAlias" in n and n.interactionAlias == "signature machine button":
			_type_branches.append(n)
	for n in scene.find_children("interaction branch*", "Node", true, false):
		if "interactionAlias" in n and alias_rows.has(n.interactionAlias) and alias_rows[n.interactionAlias]["vr_method"] == "kick":
			_door_branches.append(n)
	leg = scene.get_node_or_null("intro parent/player leg") as MeshInstance3D
	var ap := scene.get_node_or_null("intro parent/animator_intro") as AnimationPlayer
	if leg == null or ap == null or not ap.has_animation("camera exit bathroom"):
		return
	var a: Animation = ap.get_animation("camera exit bathroom")
	var vis_t := a.find_track(NodePath("player leg:visible"), Animation.TYPE_VALUE)
	var t0 := 0.0
	var t1 := 0.6
	if vis_t >= 0:
		for k in a.track_get_key_count(vis_t):
			if a.track_get_key_value(vis_t, k) == true:
				t0 = a.track_get_key_time(vis_t, k)
				t1 = t0 + 0.6
			elif a.track_get_key_time(vis_t, k) > t0 and t0 > 0.0:
				t1 = a.track_get_key_time(vis_t, k)
				break
	var leg_parent: Transform3D = (leg.get_parent() as Node3D).global_transform
	var cam_parent: Transform3D = (game_cam.get_parent() as Node3D).global_transform if game_cam and game_cam.get_parent() is Node3D else Transform3D.IDENTITY
	for i in 13:
		var t := lerpf(t0, t1, i / 12.0)
		var lp = _sample(a, "player leg:position", t)
		var lr = _sample(a, "player leg:rotation", t)
		var cp = _sample(a, "../Camera:position", t)
		var cr = _sample(a, "../Camera:rotation", t)
		if lp == null or lr == null or cp == null or cr == null:
			leg_track.clear()
			return
		var lx := leg_parent * Transform3D(Basis.from_euler(lr).scaled(leg.scale), lp)
		var cx := cam_parent * Transform3D(Basis.from_euler(cr), cp)
		var yaw_only := Transform3D(Basis(Vector3.UP, cx.basis.get_euler().y), cx.origin)
		leg_track.append(yaw_only.affine_inverse() * lx)

func _tick_kick(dt: float) -> void:
	_tick_heaven()
	# when the game opens a new door to kicking, say so (after the bathroom you walk down the hallway)
	_door_check_t -= dt
	if _door_check_t <= 0.0:
		_door_check_t = 0.5
		var d = kickable_door()
		if d != _door_open_now:
			_door_open_now = d
			if d != null:
				var away: float = _flat_dist(_closest_point(d, rig.head_xf().origin), rig.head_xf().origin) / s()
				rig.boot.log_line("door open to kicking, %.1f m away" % away)
				if away > float(D.GESTURES["kick"]["params"]["reach"]):
					rig.hint("walk to the next door and press the right stick to kick it", 6.0)
				else:
					rig.hint(D.GESTURES["kick"]["player_hint"], 4.0)
	if leg == null:
		if rig.right.pressed("kick"):
			_kick_hit()      # no leg to show here (Heaven): the kick still opens the door
		return
	if kick_t < 0.0 and rig.right.pressed("kick"):
		kick_t = 0.0
		_kick_done = false
		rig.right.haptic(0.3)
	if kick_t >= 0.0:
		kick_t += dt
		if kick_t >= 0.22 and not _kick_done:
			_kick_done = true
			_kick_hit()
		if kick_t > 0.6:
			kick_t = -1.0

func _kick_hit() -> void:
	# the doors the game lets you kick right now; the nearest one in front of you within reach (measured
	# flat, so your height doesn't matter) opens
	var p: Dictionary = D.GESTURES["kick"]["params"]
	var body: Transform3D = rig.body_xf()
	var fwd := -body.basis.z
	var why := "no door is open to kicking now"
	var best = null
	var best_d := INF
	for n in _door_branches:
		if not is_instance_valid(n) or not allowed(n):
			continue
		var col: Node3D = null
		for c in n.get_parent().get_children():
			if c is CollisionObject3D:
				col = c
		if col == null:
			continue
		var to: Vector3 = _closest_point(col, body.origin) - body.origin
		to.y = 0
		var d: float = to.length() / s()
		if d > float(p["reach"]):
			why = "%s is %.1f m away" % [n.interactionAlias, d]
			rig.hint("walk up to the door and kick it", 2.5)
			continue
		if d > 0.3 and rad_to_deg(fwd.angle_to(to.normalized())) > float(p["cone_deg"]):
			why = "%s is not in front of you" % n.interactionAlias
			rig.hint("face the door and kick", 2.5)
			continue
		if d < best_d:
			best_d = d
			best = col
	if best != null and click_collider(best):
		rig.right.haptic(1.0, 0.2)
		rig.left.haptic(0.6, 0.2)
		rig.boot.log_line("door kicked (%.2f m away)" % best_d)
		_skip_to_kick()
		return
	rig.boot.log_line("kick missed: " + why)

# the game's door cutscene first walks you up to the door; the kick lands at once instead: the cutscene
# jumps to just before its kick, and the game's own steps it skipped are run
func _skip_to_kick() -> void:
	var rows: Dictionary = D.ASSIST["kick_at_once"]["value"]
	for ap in scene.find_children("*", "AnimationPlayer", true, false):
		var p := ap as AnimationPlayer
		if not p.is_playing() or not rows.has(p.current_animation):
			continue
		var r: Dictionary = rows[p.current_animation]
		if p.current_animation_position < float(r["to"]):
			p.seek(float(r["to"]), true)
			var intro := scene.get_node_or_null("standalone managers/intro manager")
			for m in r["calls"]:
				if intro and intro.has_method(m):
					intro.call(m)
			rig.boot.log_line("door cutscene jumped to the kick (%s at %.2f s)" % [p.current_animation, float(r["to"])])
		return

func _flat_dist(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()

# the collider of the door the game lets you kick now (null when there is none)
func kickable_door() -> Node3D:
	for n in _door_branches:
		if is_instance_valid(n) and allowed(n):
			for c in n.get_parent().get_children():
				if c is CollisionObject3D:
					return c
	return null

# closest point of a door to p: the door's whole model (its collider's origin is only the hinge)
func _closest_point(c: Node3D, p: Vector3) -> Vector3:
	var vi := c.get_parent() as VisualInstance3D
	if vi == null:
		return c.global_position
	var ab: AABB = vi.global_transform * vi.get_aabb()
	return Vector3(clamp(p.x, ab.position.x, ab.end.x), clamp(p.y, ab.position.y, ab.end.y), clamp(p.z, ab.position.z, ab.end.z))

func _pin_leg() -> void:
	if leg == null:
		return
	if kick_t >= 0.0 and leg_track.size() > 0:
		var f: float = clamp(kick_t / 0.6, 0.0, 1.0) * (leg_track.size() - 1)
		var i := int(f)
		var j: int = min(i + 1, leg_track.size() - 1)
		var rel: Transform3D = leg_track[i].interpolate_with(leg_track[j], f - i)
		leg.global_transform = rig.body_xf() * rel
		leg.visible = true
	else:
		leg.visible = false

# called right before drawing, after the game's animations ran this frame
var _pin_frame := -1
var _pin_first := true      # the first placing this frame (time-based steps advance once a frame)
func pin() -> void:
	var fr := Engine.get_process_frames()
	_pin_first = fr != _pin_frame
	_pin_frame = fr
	# any shell the player's side ejects (also when you are shot, or after beer) comes out of your gun
	var shell_playing: bool = _shell_anim != null and _shell_anim.is_playing()
	if shell_playing and not _shell_was_playing and _shell == null:
		if has_gun and gun_hand != null and pumpable():
			_shell_pending = true      # the game ejected it by itself: it waits in your gun for your pump
			rig.boot.log_line("shell waits in the gun for the pump")
		else:
			_shell_start()
	_shell_was_playing = shell_playing
	if _shell_pending:
		if not has_gun or gun_hand == null:
			_shell_pending = false
		elif _shell_node:
			_shell_node.global_transform = Transform3D(_shell_node.global_transform.basis, gun.global_transform * grip_local)      # inside the gun
	if _shell != null and gun:
		_shell_tick(gun.global_transform)
	# while the gun is yours your hands are the rigged model only: the Dealer's hands built into the gun model
	# are hidden then (the game shows them itself when the Dealer picks the gun up)
	var dealer_grab: bool = gun_anim != null and gun_anim.is_playing() and _matches(gun_anim.current_animation, D.SHOTGUN["dealer_anims"]["value"])
	if has_gun and not dealer_grab:
		_hid_gun_hands = true
		for e in _gun_hands:
			if is_instance_valid(e[0]):
				(e[0] as MeshInstance3D).visible = false
	elif dealer_grab and _hid_gun_hands:
		_hid_gun_hands = false      # he took it from you: his hands as the game showed them, once; then the game's alone
		for e in _gun_hands:
			if is_instance_valid(e[0]):
				(e[0] as MeshInstance3D).visible = true
	elif not has_gun:
		_hid_gun_hands = false
	if _rack_freeze != null:
		var fz: Dictionary = _rack_freeze
		if not is_instance_valid(fz["node"]) or anim_items == null or not anim_items.is_playing() or anim_items.current_animation_position >= float(fz["until"]):
			_rack_freeze = null
		else:
			(fz["node"] as Node3D).transform = fz["xf"]
	_pin_gun()
	_pin_cuffs()
	rig.left.place_visual()
	rig.right.place_visual()
	_pin_item()
	_pin_saw_gun()
	_pin_cap()
	_pin_carry()
	_pin_cig()
	_pin_pills()
	_pin_leg()


# ---------- the bathroom pill bottle (pills sheet): hold it, unscrew the cap with the other hand, take them ----------
var _pill_node: Node3D = null
var _pill_home := Transform3D.IDENTITY      # where it stands on the sink
var _pill_up_local := Vector3.UP            # the bottle's own up, in its own space
var _pill_cap: Node3D = null
var _pill_cap_home := Transform3D.IDENTITY  # the cap's own transform, screwed on
var _pill_cap_rel := Transform3D.IDENTITY   # the cap, screwed on, in the bottle's space
var _pill_hand = null
var _pill_offset := Transform3D.IDENTITY    # bottle in the palm's space
var _pill_cap_hand = null
var _pill_cap_offset := Transform3D.IDENTITY
var _pill_prev_ang := 0.0
var _pill_turn := 0.0                       # turn of the current twist (radians)
var _pill_spin := 0.0                       # the cap's whole turn so far
var _pill_twists := 0
var _pill_open := false
var _pill_near_t := 0.0
var _pill_using := false
var _pill_calls: Array = []
var _pill_call_t := 0.0
var _pill_return := 0.0                     # seconds left of sliding back to the sink
var _pill_from := Transform3D.IDENTITY
var _pill_question: Array = []              # the game's yes/no question, kept hidden
var _pill_branches := {}                    # alias -> branch

func _setup_pills() -> void:
	var P: Dictionary = D.PILLS
	var want: Array = [str(P["bottle"]["value"]["alias"])] + P["no_question"]["value"]["aliases"]
	for n in scene.find_children("*", "", true, false):
		if "interactionAlias" in n and str(n.get("interactionAlias")) in want:
			_pill_branches[str(n.get("interactionAlias"))] = n
	var b = _pill_branches.get(str(P["bottle"]["value"]["alias"]))
	if b == null or not (b.get_parent() is Node3D):
		return
	# the game's interaction is an invisible trigger next to the bottle: the bottle you see is the nearest
	# small mesh to the trigger's middle (a bottle-sized thing, not the sink or the room)
	var trig := b.get_parent() as Node3D
	var tc: Vector3 = trig.global_position
	for c in trig.find_children("*", "CollisionShape3D", true, false):
		tc = (c as Node3D).global_position
		break
	var bv: Dictionary = P["bottle"]["value"]
	_pill_node = null
	var best_d := INF
	var near: Array = []
	for m in scene.find_children("*", "MeshInstance3D", true, false):
		var mi := m as MeshInstance3D
		if not mi.is_visible_in_tree() or mi.mesh == null:
			continue
		var ab: AABB = mi.global_transform * mi.get_aabb()
		if ab.get_longest_axis_size() / s() > float(bv["max_size_m"]):
			continue
		var d: float = ab.get_center().distance_to(tc) / s()
		if d > float(bv["max_from_trigger_m"]):
			continue
		near.append("%s %.3f m away, %.3f m big" % [scene.get_path_to(mi), d, ab.get_longest_axis_size() / s()])
		if d < best_d:
			best_d = d
			_pill_node = mi
	rig.boot.log_line("pill bottle: meshes near its touch zone: %s" % ", ".join(near))
	if _pill_node == null:
		_pill_node = trig
	# best of all: the node the game's own pills animation lifts (that is the bottle you see)
	var anim_node := _pill_anim_node()
	if anim_node != null:
		_pill_node = anim_node
	_pill_home = _pill_node.global_transform
	_pill_up_local = _best_axis(_pill_node.global_transform.basis.orthonormalized().inverse() * Vector3.UP)
	var names: Array = []
	for m in _pill_node.find_children("*", "", true, false):
		names.append("%s(%s)" % [m.name, m.get_class()])
		if _pill_cap == null and m is MeshInstance3D:
			for k in P["cap"]["value"]["name_has"]:
				if str(m.name).to_lower().contains(str(k)):
					_pill_cap = m as Node3D
					_pill_cap_home = _pill_cap.transform
					break
	if _pill_cap == null and _pill_node.get_parent() != null:
		for m in _pill_node.get_parent().get_children():
			if m == _pill_node or not (m is MeshInstance3D):
				continue
			for k in P["cap"]["value"]["name_has"]:
				if str(m.name).to_lower().contains(str(k)) and (m as Node3D).global_position.distance_to(_pill_node.global_position) / s() < 0.15:
					_pill_cap = m as Node3D
					_pill_cap_home = _pill_cap.transform
	if _pill_cap == null:
		_pill_split_cap()
	if _pill_cap != null:
		_pill_cap_rel = _pill_node.global_transform.affine_inverse() * _pill_cap.global_transform
	for a in P["no_question"]["value"]["aliases"]:
		var qb = _pill_branches.get(a)
		if qb != null and qb.get_parent() is Node3D:
			_pill_question.append(qb.get_parent())
			var gp: Node = qb.get_parent().get_parent()
			if gp is Node3D and str(gp.name).to_lower().contains("choice") and not (gp in _pill_question):
				_pill_question.append(gp)
	rig.boot.log_line("pill bottle (touched at %s): %s, cap %s, up %s; parts: %s" % [scene.get_path_to(trig), scene.get_path_to(_pill_node), _pill_cap.name if _pill_cap else "none (top of the bottle)", _pill_up_local, ", ".join(names)])
	for q in _pill_question:
		rig.boot.log_line("pills question hidden: %s" % scene.get_path_to(q))

# every animation whose name has "pill" moves some nodes; the one whose path says pill/bottle (not the
# camera, not a light) is the bottle the game shows lifting
func _pill_anim_node() -> Node3D:
	var found: Node3D = null
	var seen: Array = []
	for ap in scene.find_children("*", "AnimationPlayer", true, false):
		var apl := ap as AnimationPlayer
		var root: Node = apl.get_node_or_null(apl.root_node)
		if root == null:
			continue
		for an in apl.get_animation_list():
			if not str(an).to_lower().contains("pill"):
				continue
			var a: Animation = apl.get_animation(an)
			for t in a.get_track_count():
				var tp := a.track_get_path(t)
				var prop := str(tp.get_concatenated_subnames())
				if not (a.track_get_type(t) in [Animation.TYPE_POSITION_3D, Animation.TYPE_ROTATION_3D] or prop in ["position", "rotation", "transform", "global_transform"]):
					continue
				var n: Node = root.get_node_or_null(NodePath(str(tp).split(":")[0]))
				if n == null or not (n is Node3D) or n is Camera3D or n is Light3D:
					continue
				var key := "%s > %s:%s" % [an, scene.get_path_to(n), prop]
				if not (key in seen):
					seen.append(key)
				var nm := str(n.name).to_lower()
				if found == null and (nm.contains("pill") or nm.contains("bottle")) and not nm.contains("choice") and not nm.contains("camera"):
					found = n as Node3D
	rig.boot.log_line("pills animations move: %s" % ", ".join(seen))
	if found != null:
		rig.boot.log_line("pill bottle from the game's animation: %s (%s)" % [scene.get_path_to(found), found.get_class()])
	return found

# the game's own animations that keep the bottle on the sink (the bathroom's idle animation pins it there
# every frame): switched off while it is in your hand
var _pill_tracks: Array = []      # [Animation, track index]
func _pill_find_tracks() -> void:
	_pill_tracks.clear()
	for ap in scene.find_children("*", "AnimationPlayer", true, false):
		var apl := ap as AnimationPlayer
		var root: Node = apl.get_node_or_null(apl.root_node)
		if root == null:
			continue
		for an in apl.get_animation_list():
			var a: Animation = apl.get_animation(an)
			for t in a.get_track_count():
				var n: Node = root.get_node_or_null(NodePath(str(a.track_get_path(t)).split(":")[0]))
				if n != null and (n == _pill_node or n.is_ancestor_of(_pill_node)) and not (n == scene):
					if n != _pill_node and n.get_parent() == scene:
						continue      # a whole room's track is not the bottle's
					_pill_tracks.append([a, t])

func _pill_tracks_on(on: bool) -> void:
	for e in _pill_tracks:
		(e[0] as Animation).track_set_enabled(int(e[1]), on)

# The game's bottle is one model with its cap: the mod draws it twice from the player's own copy, the bottle
# below the cap line and the cap above it, so the cap can come off. Each part keeps the game's own texture.
const _CUT_SHADER := """
shader_type spatial;
uniform sampler2D tex : source_color, filter_linear_mipmap;
uniform vec4 col : source_color = vec4(1.0);
uniform float rough = 0.7;
uniform float cut = 0.0;
uniform bool keep_above = false;
varying float h;
void vertex() { h = VERTEX.y; }
void fragment() {
	if (keep_above ? h < cut : h >= cut) { discard; }
	vec4 t = texture(tex, UV);
	ALBEDO = t.rgb * col.rgb;
	ROUGHNESS = rough;
}
"""
var _pill_cap_mid_local := Vector3.INF

func _pill_split_cap() -> void:
	if not (_pill_node is MeshInstance3D) or (_pill_node as MeshInstance3D).mesh == null or _pill_up_local != Vector3.UP:
		return
	var mi := _pill_node as MeshInstance3D
	var ab: AABB = mi.get_aabb()
	var cut: float = ab.end.y - ab.size.y * float(D.PILLS["cap"]["value"]["top_frac"])
	var sh := Shader.new()
	sh.code = _CUT_SHADER
	var cap := MeshInstance3D.new()
	cap.name = "BuckshotVR pill cap"
	cap.mesh = mi.mesh
	for i in mi.mesh.get_surface_count():
		var src: Material = mi.get_active_material(i)
		for above in [false, true]:
			var m := ShaderMaterial.new()
			m.shader = sh
			m.set_shader_parameter("cut", cut)
			m.set_shader_parameter("keep_above", above)
			if src is BaseMaterial3D:
				m.set_shader_parameter("tex", (src as BaseMaterial3D).albedo_texture)
				m.set_shader_parameter("col", (src as BaseMaterial3D).albedo_color)
				m.set_shader_parameter("rough", (src as BaseMaterial3D).roughness)
			if above:
				cap.set_surface_override_material(i, m)
			else:
				mi.set_surface_override_material(i, m)
	mi.get_parent().add_child(cap)
	cap.global_transform = mi.global_transform
	_pill_cap = cap
	_pill_cap_home = cap.transform
	_pill_cap_mid_local = Vector3(ab.get_center().x, (cut + ab.end.y) * 0.5, ab.get_center().z)
	rig.boot.log_line("pill bottle: cap split off the bottle's own model at %.0f%% of its height" % (100.0 * (cut - ab.position.y) / max(ab.size.y, 0.0001)))

func _pill_up() -> Vector3:
	return (_pill_node.global_transform.basis.orthonormalized() * _pill_up_local).normalized()

func _pill_box() -> AABB:
	var vis := _pill_node.find_children("*", "MeshInstance3D", true, false)
	if _pill_node is MeshInstance3D:
		vis.append(_pill_node)
	if vis.is_empty():
		return AABB(_pill_node.global_position, Vector3.ZERO)
	var ab: AABB = (vis[0] as VisualInstance3D).global_transform * (vis[0] as VisualInstance3D).get_aabb()
	for v in vis:
		ab = ab.merge((v as VisualInstance3D).global_transform * (v as VisualInstance3D).get_aabb())
	return ab

# where the other hand grips: the cap's middle, or the top of the bottle
func _pill_cap_point() -> Vector3:
	if _pill_cap != null and _pill_cap_mid_local != Vector3.INF and not _pill_open:
		return _pill_cap.global_transform * _pill_cap_mid_local
	if _pill_cap != null and _pill_cap is VisualInstance3D and not _pill_open:
		return (_pill_cap as VisualInstance3D).global_transform * (_pill_cap as VisualInstance3D).get_aabb().get_center()
	var ab := _pill_box()
	var up := _pill_up()
	var half: float = abs(ab.size.dot(up)) * 0.5
	return ab.get_center() + up * half * (1.0 - float(D.PILLS["cap"]["value"]["top_frac"]))

func _pill_take(h) -> void:
	if _pill_node == null:
		return
	var palm: Transform3D = h.palm()
	var up_w := _pill_up()
	var box := _pill_box()
	var mid_l: Vector3 = _pill_node.global_transform.affine_inverse() * box.get_center()      # its middle, in its own space
	if box.get_longest_axis_size() / s() > 0.4:
		mid_l = Vector3.ZERO
	var xf := _pill_node.global_transform
	# in the fist: the bottle stands along your thumb, its side against your palm, the fingers round it
	var fist := _fist_frame(h)
	if not fist.is_empty():
		var n: Vector3 = fist["n"]
		var f: Vector3 = fist["f"]
		var thumb: Vector3 = fist["thumb"]      # the cap points out of the index-finger side of the fist
		var pc: Vector3 = fist["pc"]
		var r: float = min(box.size.x, box.size.z) * 0.5
		rig.boot.log_line("pill bottle grip: thumb %s, palm faces %s, fingers %s, radius %.3f m" % [thumb, n, f, min(box.size.x, box.size.z) * 0.5 / s()])
		var turn := Basis(Quaternion(up_w, thumb))
		xf.basis = turn * xf.basis
		var axis_pt: Vector3 = pc + n * (r + float(D.PILLS["in_hand"]["value"]["palm_gap_m"]) * s())
		xf.origin = axis_pt - xf.basis * mid_l
	else:
		var pb := palm.basis.orthonormalized()
		var hand_ax: Vector3 = (pb * _best_axis(pb.inverse() * up_w)).normalized()
		var turn2 := Basis(Quaternion(up_w, hand_ax))
		xf.basis = turn2 * xf.basis
		xf.origin = palm * Vector3(0, 0, -float(D.PILLS["in_hand"]["value"]["forward_m"]) * s()) - xf.basis * mid_l
	_pill_offset = palm.affine_inverse() * xf
	_pill_hand = h
	_pill_return = 0.0
	if _pill_tracks.is_empty():
		_pill_find_tracks()
	_pill_tracks_on(false)
	h.holding = {"kind": "bottle"}
	h.haptic(0.4)
	rig.boot.log_line("pill bottle: %d of the game's animation tracks on it switched off while held" % _pill_tracks.size())
	rig.boot.log_line("pill bottle in your hand: shape %s big, hand at %s, bottle at %s" % [box.size, palm.origin, (palm * _pill_offset).origin])
	_pill_check_at = [Time.get_ticks_msec() / 1000.0 + 0.1, Time.get_ticks_msec() / 1000.0 + 1.0]
	_pill_diag_n = 0
	_pill_diag()

# the hand model's fist: palm centre pc, the way the palm faces n, the way the open fingers point f, and the
# thumb side (from the little finger's knuckle to the index's), where a held thing sticks out of the fist
func _fist_frame(h) -> Dictionary:
	var v = h.visual
	if v == null or not v.ok:
		return {}
	var vb: Basis = v.global_transform.basis.orthonormalized()
	var n: Vector3 = (vb * v.palm_v).normalized()
	var f: Vector3 = (vb * v.fwd_v).normalized()
	var thumb: Vector3 = (f.cross(n) if h == rig.right else n.cross(f)).normalized()
	if v.sk != null and v.fingers.has("index") and v.fingers.has("pinky") and not v.fingers["index"].is_empty() and not v.fingers["pinky"].is_empty():
		var sk: Skeleton3D = v.sk
		var pi: Vector3 = sk.global_transform * sk.get_bone_global_pose(int(v.fingers["index"][0]["i"])).origin
		var pp: Vector3 = sk.global_transform * sk.get_bone_global_pose(int(v.fingers["pinky"][0]["i"])).origin
		var side: Vector3 = pi - pp
		side = side - n * side.dot(n)
		if side.length() > 0.0001:
			thumb = side.normalized()
	return {"pc": v.global_transform * v.palm_c, "n": n, "f": f, "thumb": thumb}

func _pill_try_cap(h) -> bool:
	if _pill_open or _pill_node == null or h.holding != null:
		return false
	var u: Dictionary = D.PILLS["unscrew"]["value"]
	if h.palm().origin.distance_to(_pill_cap_point()) / s() > float(u["reach_m"]):
		return false
	_pill_cap_hand = h
	_pill_prev_ang = _pill_cap_angle(h)
	_pill_turn = 0.0
	h.holding = {"kind": "cap"}
	h.haptic(0.3)
	rig.boot.log_line("hand on the pill bottle's cap")
	return true

# how far the cap hand is turned round the bottle, against the bottle itself
func _pill_cap_angle(h) -> float:
	var a := _pill_up()
	var ref: Vector3 = _pill_node.global_transform.basis.orthonormalized() * _best_axis(Vector3.RIGHT, _pill_up_local)
	ref = (ref - a * ref.dot(a)).normalized()
	var hb: Basis = h.palm().basis.orthonormalized()
	var v: Vector3 = hb * Vector3.RIGHT
	v = v - a * v.dot(a)
	if v.length() < 0.01:
		v = hb * Vector3.FORWARD
		v = v - a * v.dot(a)
	v = v.normalized()
	return atan2(a.dot(ref.cross(v)), ref.dot(v))

# test runs: the bottle really is where the hand put it (read in the game's own frame, after its scripts ran)
var _pill_set_at := Vector3.INF
var _pill_diag_n := 0
func held_bottle_ok() -> bool:
	return _pill_set_at != Vector3.INF and _pill_node.global_position.distance_to(_pill_set_at) / s() < 0.05

# what else holds the bottle: every animation of any player with a track on it, its script, its parents
func _pill_diag() -> void:
	var found: Array = []
	for ap in scene.find_children("*", "AnimationPlayer", true, false):
		var apl := ap as AnimationPlayer
		var root: Node = apl.get_node_or_null(apl.root_node)
		if root == null:
			continue
		for an in apl.get_animation_list():
			var a: Animation = apl.get_animation(an)
			for t in a.get_track_count():
				var n: Node = root.get_node_or_null(NodePath(str(a.track_get_path(t)).split(":")[0]))
				if n != null and (n == _pill_node or n.is_ancestor_of(_pill_node)):
					found.append("%s/%s track %s (%s, now playing %s)" % [scene.get_path_to(apl), an, a.track_get_path(t), "playing" if apl.is_playing() else "stopped", apl.current_animation])
					break
	for at in scene.find_children("*", "AnimationTree", true, false):
		found.append("animation tree %s active %s" % [scene.get_path_to(at), at.get("active")])
	var chain: Array = []
	var c: Node = _pill_node
	while c != null and c != scene:
		var sc = c.get_script()
		chain.append("%s(%s%s%s)" % [c.name, c.get_class(), ", script " + str(sc.resource_path) if sc else "", ", top_level" if c is Node3D and (c as Node3D).top_level else ""])
		c = c.get_parent()
	rig.boot.log_line("pill bottle diag: tracks on it: %s" % ("; ".join(found) if not found.is_empty() else "none"))
	rig.boot.log_line("pill bottle diag: chain %s" % " < ".join(chain))
	var refs: Array = []
	for n in scene.find_children("*", "Node", true, false):
		if n.get_script() == null:
			continue
		for pr in n.get_property_list():
			if pr["type"] == TYPE_OBJECT and n.get(pr["name"]) == _pill_node:
				refs.append("%s.%s" % [scene.get_path_to(n), pr["name"]])
	rig.boot.log_line("pill bottle diag: scripts that keep it: %s" % (", ".join(refs) if not refs.is_empty() else "none"))

func _pill_put_back() -> void:
	if _pill_hand != null:
		_pill_hand.holding = null
	_pill_hand = null
	if _pill_cap_hand != null:
		_pill_cap_hand.holding = null
	_pill_cap_hand = null
	_pill_open = false
	_pill_twists = 0
	_pill_turn = 0.0
	_pill_spin = 0.0
	_pill_near_t = 0.0
	if _pill_cap:
		_pill_cap.global_transform = _pill_node.global_transform * _pill_cap_rel      # screwed back on
	_pill_from = _pill_node.global_transform
	_pill_return = float(D.PILLS["put_back"]["value"]["return_s"])
	_pill_restore_tracks = true
	rig.boot.log_line("pill bottle put back on the sink")

var _pill_check_at: Array = []
var _pill_restore_tracks := false
func _tick_pills(dt: float, now_s: float) -> void:
	if _pill_node == null or not is_instance_valid(_pill_node):
		return
	if not _pill_check_at.is_empty() and Time.get_ticks_msec() / 1000.0 >= float(_pill_check_at[0]):
		_pill_check_at.pop_front()
		rig.boot.log_line("pill bottle check (last set %s): at %s, visible %s, hand at %s, held %s" % [_pill_set_at, _pill_node.global_position, _pill_node.is_visible_in_tree(), _pill_hand.palm().origin if _pill_hand != null else Vector3.ZERO, _pill_hand != null])
	var u: Dictionary = D.PILLS["unscrew"]["value"]
	# a cap hand that moves away from the cap lets go of it (the turns so far count)
	if _pill_cap_hand != null and not _pill_open and _pill_cap_hand.palm().origin.distance_to(_pill_cap_point()) / s() > float(u["let_go_m"]):
		_pill_cap_hand.holding = null
		_pill_cap_hand = null
		rig.boot.log_line("hand moved away from the pill cap: let go of it")
	# turning the cap
	if _pill_cap_hand != null and not _pill_open and _pill_hand != null:
		var ang := _pill_cap_angle(_pill_cap_hand)
		var d := wrapf(ang - _pill_prev_ang, -PI, PI)
		_pill_prev_ang = ang
		_pill_turn += d
		_pill_spin += d
		if abs(_pill_turn) >= deg_to_rad(float(u["twist_deg"])):
			_pill_turn = 0.0
			_pill_twists += 1
			_pill_cap_hand.haptic(0.6, 0.05)
			_pill_hand.haptic(0.3, 0.05)
			rig.boot.log_line("pill cap twist %d of %d" % [_pill_twists, int(u["twists"])])
			if _pill_twists >= int(u["twists"]):
				_pill_open = true
				var cg := _pill_node.global_transform if _pill_cap == null else _pill_cap.global_transform
				_pill_cap_offset = _pill_cap_hand.palm().affine_inverse() * cg
				_pill_cap_hand.haptic(0.9, 0.12)
				rig.boot.log_line("pill bottle open: the cap is in your other hand")
	# taking them: the open bottle at your mouth
	var ug: Dictionary = D.PILLS["use"]["value"]
	if _pill_open and _pill_hand != null and not _pill_using:
		var head: Transform3D = rig.head_xf()
		var mouth := head.origin - head.basis.y.normalized() * float(D.GESTURES["to_mouth"]["params"]["below_eyes"]) * s()
		if _pill_cap_point().distance_to(mouth) / s() <= float(ug["max_dist"]):
			_pill_near_t += dt
			if _pill_near_t >= float(ug["hold_s"]):
				_pill_using = true
				_pill_calls = (ug["calls"] as Array).duplicate()
				_pill_call_t = now_s
				_pill_hand.haptic(0.8, 0.2)
				rig.boot.log_line("pills taken")
		else:
			_pill_near_t = 0.0
	# the game's own calls, each as soon as the game allows it
	if _pill_using and not _pill_calls.is_empty() and im != null:
		var alias: String = _pill_calls[0]
		var b = _pill_branches.get(alias)
		var ready: bool = b == null or (b.interactionAllowed and not b.interactionInvalid)
		if ready or now_s - _pill_call_t > 6.0:
			_pill_calls.pop_front()
			_pill_call_t = now_s
			rig.boot.log_line("pills: the game's %s%s" % [alias, "" if ready else " (not allowed yet, called anyway)"])
			im.InteractWith(alias)
			if _pill_calls.is_empty():
				_pill_put_back()      # taken: the cap back on, the bottle back on the sink, both hands free
				rig.boot.log_line("pills done: both hands free")

func _pin_pills() -> void:
	for q in _pill_question:
		if is_instance_valid(q):
			(q as Node3D).visible = false
	if _pill_node == null or not is_instance_valid(_pill_node):
		return
	if _pill_hand != null:
		_pill_node.global_transform = _pill_hand.palm() * _pill_offset
		_pill_set_at = _pill_node.global_position
		if _pill_diag_n < 3:
			_pill_diag_n += 1
			rig.boot.log_line("pill bottle set to %s, reads back %s" % [_pill_set_at, _pill_node.global_position])
	elif _pill_return > 0.0:
		if _pin_first:
			_pill_return = max(_pill_return - 1.0 / 60.0, 0.0)
		var k: float = 1.0 - _pill_return / max(float(D.PILLS["put_back"]["value"]["return_s"]), 0.001)
		_pill_node.global_transform = _pill_from.interpolate_with(_pill_home, k)
		if _pill_return <= 0.0 and _pill_restore_tracks:
			_pill_restore_tracks = false
			_pill_tracks_on(true)      # back on the sink: the game's own animations have it again
	if _pill_cap == null:
		return
	_pill_cap.visible = _pill_node.is_visible_in_tree() or (_pill_open and _pill_cap_hand != null)      # the game hides the bottle once the pills are taken
	if _pill_open and _pill_cap_hand != null:
		_pill_cap.global_transform = _pill_cap_hand.palm() * _pill_cap_offset      # off, in your other hand
	else:
		var u: Dictionary = D.PILLS["unscrew"]["value"]
		var g := _pill_node.global_transform * _pill_cap_rel      # on the bottle, turned as far as you've turned it
		var a := _pill_up()
		g.basis = Basis(a, _pill_spin) * g.basis
		g.origin += a * float(u["lift_m"]) * s() * float(_pill_twists) / max(float(u["twists"]), 1.0)
		_pill_cap.global_transform = g


# the Dealer's own hand models in the player's copy: which mesh has the shape of the hand rig's rest pose
func _dump_hand_meshes() -> void:
	var seen := {}
	for m in scene.find_children("*", "MeshInstance3D", true, false):
		var mi := m as MeshInstance3D
		if mi.mesh == null or seen.has(mi.mesh):
			continue
		var nm := str(mi.name).to_lower()
		if not (nm.contains("hand") or nm.contains("dealer")):
			continue
		seen[mi.mesh] = true
		var ab: AABB = mi.mesh.get_aabb()
		var vc := 0
		for i in mi.mesh.get_surface_count():
			var arr := mi.mesh.surface_get_arrays(i)
			vc += (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
		var mat: Material = mi.get_active_material(0)
		rig.boot.log_line("hand mesh: %s | mesh %s | aabb %s .. %s | %d verts, %d surfaces | material %s %s | skinned %s" % [scene.get_path_to(mi), mi.mesh.resource_path, ab.position, ab.end, vc, mi.mesh.get_surface_count(), mat.get_class() if mat else "none", (mat as BaseMaterial3D).albedo_texture.resource_path if mat is BaseMaterial3D and (mat as BaseMaterial3D).albedo_texture else "", mi.skin != null])


# test runs: the game's own manager scripts as the player's copy runs them, saved next to the mod's log
# (read to learn how the game moves items; never part of the mod)
func _dump_scripts() -> void:
	if not rig.boot.test_mode:
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("user://buckshotvr_src"))
	var done := {}
	for n in [im, ii, itm, ss, cursor] + scene.find_children("*", "Node", true, false):
		if n == null:
			continue
		var sc = (n as Node).get_script()
		if sc == null or done.has(sc) or not (sc is GDScript):
			continue
		var path := str((sc as GDScript).resource_path)
		if path == "" or path.begins_with("res://buckshotvr") or not (path.contains("Manager") or path.contains("manager") or path.contains("Item") or path.contains("Interaction") or path.contains("Grid") or path.contains("Intro") or path.contains("Pickup")):
			continue
		done[sc] = true
		var src := (sc as GDScript).source_code
		var f := FileAccess.open("user://buckshotvr_src/" + path.get_file(), FileAccess.WRITE)
		if f:
			f.store_string(src)
			f.close()
		rig.boot.log_line("script %s (%s): %d characters" % [path, scene.get_path_to(n), src.length()])
	# the player's item animations: every track, its keys, method calls and shown/hidden switches
	if anim_items != null:
		var out := PackedStringArray()
		var root: Node = anim_items.get_node_or_null(anim_items.root_node)
		for an in anim_items.get_animation_list():
			var a: Animation = anim_items.get_animation(an)
			out.append("== %s (%.2f s)" % [an, a.length])
			for t in a.get_track_count():
				var line := "  %s [%d]" % [a.track_get_path(t), a.track_get_type(t)]
				var keys := PackedStringArray()
				for k in min(a.track_get_key_count(t), 12):
					var v = a.track_get_key_value(t, k)
					if a.track_get_type(t) == Animation.TYPE_METHOD:
						v = "%s%s" % [a.method_track_get_name(t, k), a.method_track_get_params(t, k)]
					elif a.track_get_type(t) == Animation.TYPE_AUDIO:
						v = str(a.audio_track_get_key_stream(t, k).resource_path) if a.audio_track_get_key_stream(t, k) else "-"
					elif typeof(v) in [TYPE_VECTOR3, TYPE_QUATERNION, TYPE_TRANSFORM3D]:
						v = "~"
					keys.append("%.2f:%s" % [a.track_get_key_time(t, k), str(v)])
				out.append(line + " " + ", ".join(keys))
		var f2 := FileAccess.open("user://buckshotvr_src/player_item_anims.txt", FileAccess.WRITE)
		if f2:
			f2.store_string("
".join(out))
			f2.close()
		rig.boot.log_line("player item animations saved (%d lines)" % out.size())


# the game offers double or nothing: its buttons must be pressable whatever the cuffs say
var _double_branches: Array = []
func _double_offered() -> bool:
	if _double_branches.is_empty():
		for n in scene.find_children("interaction branch*", "Node", true, false):
			if "interactionAlias" in n and str(n.interactionAlias) in ["double yes", "double no"]:
				_double_branches.append(n)
	for b in _double_branches:
		if is_instance_valid(b) and b.interactionAllowed:
			return true
	return false

# ---------- handcuffed by the Dealer: both hands locked in the cuffs on the table bar until the game frees you ----------
var _rm = null
var _cuffs: Node3D = null
var _cuffed := false
func _pin_cuffs() -> void:
	if _rm == null:
		_rm = scene.get_node_or_null("standalone managers/round manager")
		var hm = scene.get_node_or_null("standalone managers/handcuff manager")
		if hm != null:
			_cuffs = hm.get("handcuffs_player") as Node3D
	if _rm == null:
		return
	var now: bool = bool(_rm.get("playerCuffed")) and _cuffs != null and _cuffs.is_visible_in_tree() and not _double_offered()
	if now != _cuffed:
		_cuffed = now
		rig.boot.log_line("hands %s" % ("locked in the handcuffs" if now else "free of the handcuffs"))
		for h in [rig.left, rig.right]:
			if now and h.holding == null:
				h.holding = {"kind": "cuffed"}
				h.haptic(0.7, 0.15)
			elif not now:
				if h.holding != null and str(h.holding.get("kind", "")) == "cuffed":
					h.holding = null
				if h != gun_hand and h != support_hand:
					h.placed_at = null
	if not _cuffed:
		return
	for h in [rig.left, rig.right]:
		if h.holding == null:
			h.holding = {"kind": "cuffed"}      # it held the shotgun when the cuffs closed: locked as it lets go
	# the cuffs' middle and their long side (wrist to wrist), from what you see of them
	var vis := _cuffs.find_children("*", "VisualInstance3D", true, false)
	if _cuffs is VisualInstance3D:
		vis.append(_cuffs)
	if vis.is_empty():
		return
	var ab: AABB = (vis[0] as VisualInstance3D).global_transform * (vis[0] as VisualInstance3D).get_aabb()
	for v in vis:
		ab = ab.merge((v as VisualInstance3D).global_transform * (v as VisualInstance3D).get_aabb())
	var body: Transform3D = rig.body_xf()
	var across: Vector3 = body.basis.x
	across.y = 0
	across = across.normalized()
	var fwd: Vector3 = -body.basis.z
	fwd.y = 0
	fwd = fwd.normalized()
	var cv: Dictionary = D.RIG["cuffed_hold"]["value"]
	var c: Vector3 = ab.get_center() + fwd * float(cv["forward_m"]) * s() + Vector3.UP * float(cv["up_m"]) * s()
	for h in [rig.left, rig.right]:
		if h.visual == null or not h.visual.ok or h.holding == null or str(h.holding.get("kind", "")) != "cuffed":
			continue
		var sgn := 1.0 if h == rig.right else -1.0
		var p: Vector3 = c + across * sgn * float(cv["apart_m"]) * s()
		var n: Vector3 = (Vector3.DOWN - across * sgn * float(cv["inward"])).normalized()      # palms down, turned toward each other
		h.placed_at = h.visual.placed(p, fwd, n)


# ---------- opened by the other hand: a dial turned round, a cap pulled off ----------
func _hold_part(op: Dictionary) -> Array:
	for pt in hold["parts"]:
		if is_instance_valid(pt[0]) and str(pt[0].name).to_lower().contains(str(op["part_has"])):
			return pt
	return []

# true once the part is open
func _open_by_hand(h, node: Node3D, row, op: Dictionary) -> bool:
	var o = rig.other(h)
	var gp: Dictionary = D.GESTURES[str(op["gesture"])]["params"]
	var pt := _hold_part(op)
	if pt.is_empty():
		return true      # nothing to turn or pull: open as it is
	var part: Node3D = pt[0]
	var on: bool = hold.has("part_hand")
	if not on:
		if o.holding == null and o.down(o.grab_id()) and o.palm().origin.distance_to(part.global_position) / s() <= float(gp["reach_m"]):
			hold["part_hand"] = o
			o.holding = {"kind": "part", "pose": "cap"}
			o.haptic(0.4, 0.05)
			hold["part_start"] = o.palm().origin
			if str(op["gesture"]) == "twist_part" and not hold.has("twist_axis"):
				_twist_setup(node, row, op, pt)
			hold["twist_prev"] = _twist_angle(o, node)
		return false
	if not o.down(o.grab_id()):
		hold.erase("part_hand")      # let go: the turn so far counts
		if o.holding != null and str(o.holding.get("kind", "")) == "part":
			o.holding = null
		return false
	if str(op["gesture"]) == "pull_part":
		if o.palm().origin.distance_to(hold["part_start"]) / s() >= float(gp["pull_m"]):
			_cap_off(o, part)
			hold.erase("part_hand")
			return true
		return false
	# turning: the part turns with the hand, round the axis the game's own animation turns it about
	var ang := _twist_angle(o, node)
	var d := wrapf(ang - float(hold["twist_prev"]), -PI, PI)
	hold["twist_prev"] = ang
	hold["twist_done"] = clamp(float(hold.get("twist_done", 0.0)) + abs(d), 0.0, float(hold["twist_total"]))
	var k: float = float(hold["twist_done"]) / max(float(hold["twist_total"]), 0.001)
	pt[1] = Transform3D(Basis(hold["twist_axis"], float(hold["twist_total"]) * k * float(hold["twist_sign"])) * (hold["twist_base"] as Transform3D).basis, (hold["twist_base"] as Transform3D).origin)
	if int(k * 4.0) != int(hold.get("twist_tick", 0)):
		hold["twist_tick"] = int(k * 4.0)
		o.haptic(0.3, 0.03)
	if k >= float(gp["turn_frac"]):
		o.holding = null
		hold.erase("part_hand")
		return true
	return false

func _twist_setup(node: Node3D, row, op: Dictionary, pt: Array) -> void:
	var axis := Vector3.UP
	var total := deg_to_rad(90.0)
	var sgn := 1.0
	var a: Animation = anim_items.get_animation(str(row["use_anim"])) if anim_items != null and anim_items.has_animation(str(row["use_anim"])) else null
	if a != null and op.has("anim_track"):
		var r0 = _sample(a, str(op["anim_track"]), 0.0)
		var r1 = _sample(a, str(op["anim_track"]), float(op["at"]))
		if r0 != null and r1 != null:
			var q := (Basis.from_euler(r1) * Basis.from_euler(r0).inverse()).get_rotation_quaternion()
			if q.get_angle() > 0.01:
				axis = q.get_axis().normalized()
				total = q.get_angle()
	hold["twist_axis"] = axis      # in the item's own space (the dial's parent is the item)
	hold["twist_total"] = total
	hold["twist_sign"] = sgn
	hold["twist_base"] = pt[1]
	rig.boot.log_line("%s: turn the %s %.0f degrees" % [row["item_name"], op["part_has"], rad_to_deg(total)])

# the hand's turn round the twist axis, measured against the item
func _twist_angle(o, node: Node3D) -> float:
	if not hold.has("twist_axis"):
		return 0.0
	var nb: Basis = node.global_transform.basis.orthonormalized()
	var a: Vector3 = (nb * (hold["twist_axis"] as Vector3)).normalized()
	var ref: Vector3 = nb * Vector3.RIGHT
	if abs(ref.dot(a)) > 0.9:
		ref = nb * Vector3.FORWARD
	ref = (ref - a * ref.dot(a)).normalized()
	var hb: Basis = o.palm().basis.orthonormalized()
	var v: Vector3 = hb * Vector3.RIGHT
	v = v - a * v.dot(a)
	if v.length() < 0.01:
		v = hb * Vector3.FORWARD
		v = v - a * v.dot(a)
	v = v.normalized()
	return atan2(a.dot(ref.cross(v)), ref.dot(v))

# the cap pulled off: it stays in that hand until it lets go
var _cap_held: Node3D = null
var _cap_hand = null
var _cap_offset := Transform3D.IDENTITY
func _cap_off(o, part: Node3D) -> void:
	var mi := part as MeshInstance3D
	if mi != null and mi.mesh != null:
		var c := MeshInstance3D.new()
		c.mesh = mi.mesh
		for i in mi.mesh.get_surface_count():
			c.set_surface_override_material(i, mi.get_active_material(i))
		scene.add_child(c)
		c.global_transform = part.global_transform
		_cap_held = c
		_cap_hand = o
		_cap_offset = o.palm().affine_inverse() * part.global_transform
		o.holding = {"kind": "part", "pose": "cap"}
	part.visible = false
	o.haptic(0.7, 0.08)
	rig.boot.log_line("cap pulled off")

func _pin_cap() -> void:
	if _cap_held == null:
		return
	if not is_instance_valid(_cap_held) or _cap_hand == null or not _cap_hand.down(_cap_hand.grab_id()):
		if is_instance_valid(_cap_held):
			_cap_held.queue_free()
		if _cap_hand != null and _cap_hand.holding != null and str(_cap_hand.holding.get("kind", "")) == "part":
			_cap_hand.holding = null
		_cap_held = null
		_cap_hand = null
		return
	_cap_held.global_transform = _cap_hand.palm() * _cap_offset

# ---------- saw cues and hand placement ----------
var _saw_gun = null      # {"hand", "orig"}
var _saw_player: AudioStreamPlayer = null
var _saw_stop_at := -1.0

func _saw_sound_setup(row) -> void:
	if anim_items == null or not anim_items.has_animation(str(row["use_anim"])):
		return
	var cfg: Dictionary = row["own"]["saw_sound"]
	var a: Animation = anim_items.get_animation(str(row["use_anim"]))
	for t in a.get_track_count():
		if a.track_get_type(t) != Animation.TYPE_AUDIO or a.track_get_key_count(t) == 0:
			continue
		var st: AudioStream = a.audio_track_get_key_stream(t, 0)
		if st == null or not st.resource_path.contains(str(cfg["stream_has"])):
			continue
		a.track_set_enabled(t, false)      # the strokes are yours: the game's whole recording never plays by itself
		if _saw_player == null:
			_saw_player = AudioStreamPlayer.new()
			_saw_player.process_mode = Node.PROCESS_MODE_ALWAYS
			add_child(_saw_player)
		var root: Node = anim_items.get_node_or_null(anim_items.root_node)
		var sp: Node = root.get_node_or_null(a.track_get_path(t)) if root else null
		_saw_player.bus = str(sp.get("bus")) if sp != null and "bus" in sp else "Master"
		_saw_player.stream = st
		return
	rig.boot.log_line("%s: no game sound with '%s'" % [row["item_name"], cfg["stream_has"]])

func _saw_play(from_s: float, len_s := -1.0) -> void:
	if _saw_player == null or _saw_player.stream == null:
		return
	_saw_player.volume_db = 0.0
	_saw_player.pitch_scale = 1.0
	_saw_stop_at = from_s + len_s if len_s > 0.0 else -1.0
	_saw_player.play(from_s)

func _saw_tick(h, row) -> void:
	if not hold["opened"]:
		return
	var p: Dictionary = D.GESTURES["saw"]["params"]
	var seg := scene.get_node_or_null(str(p["near_node"])) as Node3D
	var near: bool = seg == null or seg.global_position.distance_to(h.palm().origin) / s() <= float(p["near_dist"]) * 1.6
	var v: Vector3 = h.vel
	if not near or v.length() < float(p["min_speed"]):
		return
	var d := v.normalized()
	if hold.has("saw_dir") and d.dot(hold["saw_dir"] as Vector3) < -0.3:
		h.haptic(0.45, 0.05)
		if _saw_gun != null:
			_saw_gun["hand"].haptic(0.3, 0.05)
	hold["saw_dir"] = d

# the gun held in the other hand while the saw is out; back on the table when it is done
func _pin_saw_gun() -> void:
	if _saw_gun == null:
		return
	var o = _saw_gun["hand"]
	var on: bool = gun != null and not has_gun and hold != null and bool((hold["row"]["own"] as Dictionary).get("gun_in_other", false))
	if not on:
		if gun != null:
			gun.global_transform = _saw_gun["orig"]
			_gun_last = _saw_gun["orig"]
			_gun_blend = 0.0
		if o.holding != null and str(o.holding.get("kind", "")) == "saw_gun":
			o.holding = null
		o.placed_at = null
		_saw_gun = null
		rig.boot.log_line("the shotgun is back on the table")
		return
	var hx: Transform3D = o.palm()
	if bool(D.ASSIST["gun_in_palm"]["value"]):
		var pa: Array = _hand_rig()["fit"]["value"]["palm_at_m"]
		hx.origin += hx.basis.orthonormalized() * (Vector3(float(pa[0]) * (-1.0 if o.side == "left" else 1.0), float(pa[1]), float(pa[2])) * s())
	var fwd: Vector3 = o.ray()[1]
	var upw: Vector3 = hx.basis.y.normalized()
	var side := fwd.cross(upw).normalized()
	upw = side.cross(fwd).normalized()
	var W := Basis(fwd, upw, fwd.cross(upw))
	var L := Basis(muzzle_local, up_local, muzzle_local.cross(up_local))
	var b := W * L.transposed() * Basis.from_scale(gun_scale)
	var t := Transform3D(b, hx.origin - b * grip_local)
	gun.global_transform = t
	for e in _gun_hands:
		if is_instance_valid(e[0]):
			(e[0] as MeshInstance3D).visible = false
	# the hand drawn round the stock's wrist, as when you hold the gun to shoot
	var md := _muzzle_dir()
	var gup := (t.basis.orthonormalized() * up_local).normalized()
	var rgt := md.cross(gup).normalized()
	var gh: Dictionary = D.RIG["gun_hold"]["value"]
	var gsd := 1.0 if o == rig.right else -1.0
	var gf: Vector3 = md * float(gh["fingers_fwd"]) - gup * float(gh["fingers_down"])
	var gp: Vector3 = t * grip_local + rgt * gsd * float(gh["palm_out_m"]) * s() + gup * float(gh["palm_up_m"]) * s() + md * float(gh["palm_fwd_m"]) * s()
	var roll := deg_to_rad(float(gh["palm_roll_deg"]))
	if o.visual != null and o.visual.ok:
		o.placed_at = o.visual.placed(gp, gf, -rgt * gsd * cos(roll) + gup * sin(roll))

# ---------- items you use with your own hands (pin "own"): the game's animation runs unseen for its effects ----------
var _ghost: Node3D = null
func _make_ghost(node: Node3D, row) -> void:
	_free_ghost()
	var h = hold["hand"]
	var own: Dictionary = row["own"]
	_ghost = Node3D.new()
	_ghost.name = "BuckshotVR held item"
	scene.add_child(_ghost)
	_ghost.global_transform = node.global_transform
	var swap_from := str(own.get("swap_from", ""))
	var swap_to := str(own.get("swap_to", ""))
	var broken: MeshInstance3D = null
	var normal: MeshInstance3D = null
	if swap_to != "":
		var base: Node = scene.get_node_or_null("player item interaction parent/" + str(row["hold_node"]))
		if base:
			broken = base.find_child(swap_to, true, false) as MeshInstance3D
			normal = base.find_child(swap_from, true, false) as MeshInstance3D
	if broken != null and normal != null:
		# the game's broken model, its corner on the corner of the item in your hand (the table's item and
		# the animation's copy are the same model with different origins)
		var inv := node.global_transform.affine_inverse()
		var shapes: Array = node.find_children("*", "MeshInstance3D", true, false)
		if node is MeshInstance3D:
			shapes.append(node)
		var held_box := AABB()
		var has_box := false
		for v in shapes:
			var m := v as MeshInstance3D
			if m.mesh == null or not m.is_visible_in_tree():
				continue
			var b: AABB = (inv * m.global_transform) * m.get_aabb()
			held_box = held_box.merge(b) if has_box else b
			has_box = true
		var mb := MeshInstance3D.new()
		mb.mesh = broken.mesh
		for i in broken.mesh.get_surface_count():
			mb.set_surface_override_material(i, broken.get_active_material(i))
		mb.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_ghost.add_child(mb)
		var nb: AABB = normal.transform * normal.get_aabb()
		var bx: Transform3D = normal.transform.affine_inverse() * broken.transform
		mb.transform = Transform3D(Basis.IDENTITY, held_box.position - nb.position if has_box else Vector3.ZERO) * normal.transform * bx
		rig.boot.log_line("%s broken: placed by its corner, offset %s" % [row["item_name"], mb.transform.origin])
	if (broken == null or normal == null) and node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		# the item's own mesh (the saw's handle) goes with its parts
		var own_mi := MeshInstance3D.new()
		own_mi.mesh = (node as MeshInstance3D).mesh
		for i in own_mi.mesh.get_surface_count():
			own_mi.set_surface_override_material(i, (node as MeshInstance3D).get_active_material(i))
		own_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_ghost.add_child(own_mi)
	for pt in hold["parts"]:
		if broken != null and normal != null:
			break
		var v: Node3D = pt[0]
		if not is_instance_valid(v) or not (v is MeshInstance3D) or not v.is_visible_in_tree():
			continue
		var src := v as MeshInstance3D
		var mi := MeshInstance3D.new()
		var xf: Transform3D = node.global_transform.affine_inverse() * src.global_transform
		if broken != null and normal != null:
			# the game's broken version, placed as its unbroken one sits relative to it
			mi.mesh = broken.mesh
			for i in broken.mesh.get_surface_count():
				mi.set_surface_override_material(i, broken.get_active_material(i))
			xf = xf * (normal.global_transform.affine_inverse() * broken.global_transform)
		else:
			mi.mesh = src.mesh
			for i in src.mesh.get_surface_count():
				mi.set_surface_override_material(i, src.get_active_material(i))
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_ghost.add_child(mi)
		mi.transform = xf
		if broken != null:
			break      # the broken one stands for the whole item
	# exactly where it sat in your hand: the hold's own offset (the item was drawn last frame, a fast smash
	# would leave it behind your hand)
	hold["ghost_offset"] = hold["offset"] if hold.has("offset") and hold["offset"] is Transform3D else h.palm().affine_inverse() * node.global_transform
	_ghost.global_transform = h.palm() * (hold["ghost_offset"] as Transform3D)
	node.visible = false
	if own.has("sound"):
		_own_sound(row)
	if int(own.get("shards", 0)) > 0:
		_shards(node.global_position, int(own["shards"]))
		h.haptic(1.0, 0.2)
	rig.boot.log_line("%s: your own copy in your hand%s" % [row["item_name"], ", shattered" if broken != null else ""])

# the game's sound for using the item, played the moment your hands do it: its track in the game's use
# animation is switched off (that animation starts later, so the sound came late) and the mod plays the
# same sound from where the break is
var _own_player: AudioStreamPlayer = null
func _own_sound(row) -> void:
	if anim_items == null or not anim_items.has_animation(str(row["use_anim"])):
		return
	var cfg: Dictionary = row["own"]["sound"]
	var a: Animation = anim_items.get_animation(str(row["use_anim"]))
	var stream: AudioStream = null
	var bus := "Master"
	for t in a.get_track_count():
		if a.track_get_type(t) != Animation.TYPE_AUDIO or a.track_get_key_count(t) == 0:
			continue
		var st: AudioStream = a.audio_track_get_key_stream(t, 0)
		if st == null or not st.resource_path.contains(str(cfg["stream_has"])):
			continue
		stream = st
		a.track_set_enabled(t, false)
		var root: Node = anim_items.get_node_or_null(anim_items.root_node)
		var sp: Node = root.get_node_or_null(a.track_get_path(t)) if root else null
		if sp != null and "bus" in sp:
			bus = str(sp.get("bus"))
		break
	if stream == null:
		rig.boot.log_line("%s: no game sound with '%s' found" % [row["item_name"], cfg["stream_has"]])
		return
	if _own_player == null:
		_own_player = AudioStreamPlayer.new()
		_own_player.process_mode = Node.PROCESS_MODE_ALWAYS
		add_child(_own_player)
	_own_player.bus = bus
	_own_player.stream = stream
	_own_player.play(float(cfg["from_s"]))
	rig.boot.log_line("%s: sound %s played at once, from %.2f s" % [row["item_name"], stream.resource_path.get_file(), float(cfg["from_s"])])

func _pin_ghost() -> void:
	var row = hold["row"]
	var base: Node3D = scene.get_node_or_null("player item interaction parent/" + str(row["hold_node"]))
	var playing: bool = anim_items != null and anim_items.is_playing() and anim_items.current_animation == row["use_anim"]
	var pos: float = anim_items.current_animation_position if playing else 0.0
	var until: float = float(row["own"]["until"])
	if base and (playing or not hold["anim_seen"]):
		base.visible = false      # the game's own copy flying to your face stays hidden
	for hp in row["own"].get("hide", []):
		var hn: Node = scene.get_node_or_null("player item interaction parent/" + str(hp))
		if hn is Node3D and (playing or not hold["anim_seen"]):
			(hn as Node3D).visible = false
		elif hn is GPUParticles3D or hn is CPUParticles3D:
			hn.set("emitting", false)
	if row["own"].has("drop_node") and not hold.has("dropped") and playing and pos >= float(row["own"]["drop_at"]):
		hold["dropped"] = true
		_drop_copy(str(row["own"]["drop_node"]))
	if _ghost != null and is_instance_valid(_ghost):
		if (hold["anim_seen"] and not playing) or pos >= until:
			rig.boot.log_line("%s used up: gone from your hand" % row["item_name"])
			_free_ghost()
			if hold["hand"].holding != null and str(hold["hand"].holding.get("kind", "")) == "item":
				hold["hand"].holding = null
		else:
			_ghost.global_transform = hold["hand"].palm() * hold["ghost_offset"]

func _free_ghost() -> void:
	if _ghost != null and is_instance_valid(_ghost):
		_ghost.queue_free()
	_ghost = null

# glass pieces falling from where the item broke
func _shards(at: Vector3, n: int) -> void:
	var p := CPUParticles3D.new()
	p.name = "BuckshotVR shards"
	scene.add_child(p)
	p.global_position = at
	p.one_shot = true
	p.amount = n
	p.lifetime = 0.9
	p.explosiveness = 1.0
	p.direction = Vector3.UP
	p.spread = 70.0
	p.initial_velocity_min = 0.6 * s()
	p.initial_velocity_max = 1.4 * s()
	p.gravity = Vector3(0, -9.8 * s(), 0)
	p.angular_velocity_min = -400.0
	p.angular_velocity_max = 400.0
	var q := QuadMesh.new()
	q.size = Vector2(0.012, 0.008) * s()
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_color = Color(0.85, 0.9, 0.95, 0.75)
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	q.material = m
	p.mesh = q
	p.emitting = true
	get_tree().create_timer(2.0).timeout.connect(p.queue_free)


# tracks of a use animation switched off for good (the knife's gun lift and the piece flying to your face)
var _muted := {}
func _mute_tracks(row) -> void:
	if anim_items == null or not anim_items.has_animation(str(row["use_anim"])):
		return
	var a: Animation = anim_items.get_animation(str(row["use_anim"]))
	var own: Dictionary = row["own"]
	for tp in own.get("mute_tracks", []):
		var key := str(row["use_anim"]) + "|" + str(tp)
		if _muted.has(key):
			continue
		for t in a.get_track_count():
			if str(a.track_get_path(t)) == str(tp):
				a.track_set_enabled(t, false)
				_muted[key] = true
	if own.has("drop_node"):
		hold["drop_copy"] = _copy_meshes(scene.get_node_or_null(str(own["drop_node"])))
		if hold["drop_copy"] != null:
			(hold["drop_copy"] as Node3D).visible = false

# a still copy of what you see of a game node (its meshes, materials and places), for the mod to move
func _copy_meshes(n: Node) -> Node3D:
	if n == null or not (n is Node3D):
		return null
	var root := Node3D.new()
	root.name = "BuckshotVR copy of " + str(n.name)
	scene.add_child(root)
	root.global_transform = (n as Node3D).global_transform
	var list := n.find_children("*", "MeshInstance3D", true, false)
	if n is MeshInstance3D:
		list.append(n)
	for m in list:
		var src := m as MeshInstance3D
		if src.mesh == null or not src.is_visible_in_tree():
			continue
		var mi := MeshInstance3D.new()
		mi.mesh = src.mesh
		for i in src.mesh.get_surface_count():
			mi.set_surface_override_material(i, src.get_active_material(i))
		root.add_child(mi)
		mi.global_transform = src.global_transform
	return root

# the barrel's cut-off piece falls off the gun and is gone
var _falling: Array = []      # [{"node", "vel", "spin", "t"}]
func _drop_copy(_path: String) -> void:
	var c = hold.get("drop_copy")
	if c == null or not is_instance_valid(c):
		return
	(c as Node3D).visible = true
	_falling.append({"node": c, "vel": Vector3(0, 0.4, 0) * s(), "spin": Vector3(randf_range(-3, 3), randf_range(-1, 1), randf_range(-3, 3)), "t": 0.0})
	if gun_hand != null:
		gun_hand.haptic(0.8, 0.15)
	rig.boot.log_line("the barrel's end falls off")

func _tick_falling(dt: float) -> void:
	for f in _falling.duplicate():
		var n: Node3D = f["node"]
		f["t"] = float(f["t"]) + dt
		if not is_instance_valid(n) or float(f["t"]) > 2.5:
			if is_instance_valid(n):
				n.queue_free()
			_falling.erase(f)
			continue
		var v: Vector3 = f["vel"]
		var floor_y: float = (table_y if table_y > -INF else n.global_position.y - 1.0) + 0.02 * s()
		if n.global_position.y > floor_y:
			v.y -= 9.8 * s() * dt
			n.global_position += v * dt
			n.rotate_x(float(f["spin"].x) * dt)
			n.rotate_z(float(f["spin"].z) * dt)
		f["vel"] = v

# TLab replaces the lid animation with a stamina-only track. Keep that track,
# but drive the player's snack with the controllers. The dealer has a separate clock.
func _prepare_carrot(node: Node3D) -> void:
	var snack = scene.get_node_or_null("TLabCarrotSnack")
	var stick := node.get_node_or_null("cigarette box_cigarette") as MeshInstance3D
	if snack == null or not stick or not stick.mesh or not snack.has_method("_sounds") or snack.sticks.size() < 4:
		return
	hold["carrot"] = {"snack": snack, "source": stick, "hand": rig.other(hold["hand"]),
		"stick": null, "released": false, "was_visible": stick.visible}

func _open_carrots() -> void:
	var c: Dictionary = hold["carrot"]
	for pt in hold["parts"]:
		if pt[0].name == &"cigarette box_lid":
			pt[1] = pt[1] * Transform3D(Basis(Vector3.RIGHT, -2.35), Vector3.ZERO)
		elif pt[0] == c.source:
			# Raise the leafy end above the edge of the box.
			pt[1] = (pt[1] as Transform3D).translated_local(Vector3.UP * 0.38)
	c.snack._play("carrot_box_open", -12.0, 1.0)
	rig.hint("Release grip, then grip the carrot with your free hand", 4.0)

func _put_carrot_back(c: Dictionary) -> void:
	if is_instance_valid(c.stick):
		c.stick.queue_free()
	c.stick = null
	if is_instance_valid(c.source):
		c.source.visible = c.was_visible
	if c.hand.holding != null and c.hand.holding.get("kind") == "carrot":
		c.hand.holding = null

func _finish_carrot() -> void:
	if not hold or not hold.has("carrot"):
		return
	var c: Dictionary = hold["carrot"]
	_put_carrot_back(c)
	if is_instance_valid(hold["node"]):
		hold["node"].visible = true
	if c.has("clock") and is_instance_valid(c.snack):
		c.snack.anim_items = c.clock

func _tick_carrot(now_s: float) -> void:
	var c: Dictionary = hold["carrot"]
	var other = c.hand
	var own: Dictionary = hold["row"]["own"]
	if c.stick == null:
		if other.holding != null or not other.pressed(other.grab_id()):
			return
		var top: Vector3 = c.source.global_transform * (Vector3.UP * c.snack.STICK_TOP)
		if other.palm().origin.distance_to(top) > float(own["take_reach_m"]) * s():
			return
		var stick := MeshInstance3D.new()
		stick.mesh = c.snack.sticks[0]
		stick.layers = c.source.layers
		scene.add_child(stick)
		stick.global_transform = c.source.global_transform
		c.source.visible = false
		c.stick = stick
		c.from = other.palm().affine_inverse() * stick.global_transform
		c.to = c.from
		var fist := _fist_frame(other)
		if not fist.is_empty():
			var grip: Vector3 = fist.pc + fist.n * (0.025 * s())
			var scale_y := stick.global_transform.basis.y.length()
			var target: Transform3D = c.snack._carrot_xf(grip - fist.thumb * (0.025 * s()), -fist.thumb, 0.0, scale_y, fist.n)
			c.to = other.palm().affine_inverse() * target
		c.grab_time = now_s
		c.grab_point = hold["hand"].palm().affine_inverse() * other.palm().origin
		c.pulled = false
		other.holding = {"kind": "carrot", "pose": "cap"}
		other.haptic(0.45)
		c.snack._play("carrot_pull", -14.0, 1.0)
		rig.hint("Bring the carrot tip to your mouth", 4.0)
		return
	if not other.down(other.grab_id()):
		if c.released:
			_cancel_hold()
		else:
			_put_carrot_back(c)
		return
	var blend := smoothstep(0.0, 0.18, now_s - float(c.grab_time))
	var offset := (c.from as Transform3D).interpolate_with(c.to, blend)
	c.stick.global_transform = other.palm() * offset
	# Bringing the whole box to the face must not count as taking out the stick.
	var relative: Vector3 = hold["hand"].palm().affine_inverse() * other.palm().origin
	if c.released or relative.distance_to(c.grab_point) >= 0.04 * s():
		c.pulled = true
	if not c.pulled:
		return
	var tip: Vector3 = c.stick.global_transform * Vector3(0, c.snack.tip_y[0], 0)
	if blend < 1.0 or tip.distance_to(_mouth()) > float(own["mouth_m"]) * s():
		return
	c.clock = c.snack.anim_items
	c.snack.anim_items = null
	c.bite_basis = c.stick.global_transform.basis
	c.last = float(c.snack.P_BITES[0]) - 0.01
	c.stage = 0
	hold["started"] = true
	hold["t0"] = now_s
	hold["hand"].holding = null
	other.holding = null
	other.haptic(0.35)
	_restore_parts()
	hold["node"].visible = false
	ii.PickupItemFromTable(hold["node"], hold["row"]["item_name"])
	_eat_carrot(0.0)

func _eat_carrot(elapsed: float) -> void:
	var c: Dictionary = hold["carrot"]
	var snack = c.snack
	var t := float(snack.P_BITES[0]) + elapsed
	snack._sounds(snack.P_SOUNDS, c.last, t, snack.P_LEVEL_DB)
	c.last = t
	var stage := 0
	for bite in snack.P_BITES:
		if t >= bite:
			stage += 1
	if stage != c.stage:
		c.stage = stage
		c.stick.mesh = snack.sticks[stage]
		snack._crumbs(_mouth(), 0.7, Vector3.UP)
	c.stick.visible = t < snack.P_POP
	if c.stick.visible:
		var b: Basis = c.bite_basis
		c.stick.global_transform = Transform3D(b, _mouth() - b.y * float(snack.tip_y[stage]))

# ---------- cigarettes: open the box, take one to your mouth, the box becomes the lighter, light it ----------
func cig_lit() -> bool:
	return hold != null and hold.has("cig") and str(hold["cig"]["stage"]) == "lit"

var _cig_mouth: Node3D = null       # the cigarette at your mouth
var _cig_mouth_offset := Transform3D.IDENTITY
var _cig_smoke: Node3D = null
var _cig_until := 0.0
var _flame: Node3D = null
var _cig_player: AudioStreamPlayer = null   # plays the game's own pack / lighter sounds, in time
var _cig_stop_at := 0.0

# Tachyon's Laboratory mounts its content as res://tlab/ when its PCK loads. Checked lazily (and cached)
# so the pack is already mounted by the time the first item is picked up.
var _tachyon_cache := -1
func _tachyon_active() -> bool:
	if _tachyon_cache < 0:
		_tachyon_cache = 1 if ResourceLoader.exists("res://tlab/core/mod.gd") else 0
	return _tachyon_cache == 1

# the hand rig in use: Manhattan Cafe's for Tachyon's Laboratory, the Dealer's otherwise
func _hand_rig() -> Dictionary:
	return D.TACHYON_RIG if _tachyon_active() else D.RIG

func _has_cig_sound(row) -> bool:
	var own: Dictionary = row["own"] if row.has("own") else {}
	var snd: Variant = own.get("sound")
	return snd is Dictionary and (snd as Dictionary).has("pack")

func _cig_fade_s() -> float:
	if hold != null and hold["row"]["own"].has("fade_s"):
		return float(hold["row"]["own"]["fade_s"])
	return 1.5

# the game's own cigarette sounds, cut from its use animation: the pack opening and the lighter. The whole
# recording is switched off in the animation (it would only play after the item is used) and the mod plays
# each slice the moment your hands do it.
func _cig_sound_setup(row) -> void:
	if anim_items == null or not anim_items.has_animation(str(row["use_anim"])):
		return
	var cfg: Dictionary = row["own"]["sound"]
	var a: Animation = anim_items.get_animation(str(row["use_anim"]))
	for t in a.get_track_count():
		if a.track_get_type(t) != Animation.TYPE_AUDIO or a.track_get_key_count(t) == 0:
			continue
		var st: AudioStream = a.audio_track_get_key_stream(t, 0)
		if st == null or not st.resource_path.contains(str(cfg["stream_has"])):
			continue
		a.track_set_enabled(t, false)      # the game's whole recording never plays by itself
		if _cig_player == null:
			_cig_player = AudioStreamPlayer.new()
			_cig_player.process_mode = Node.PROCESS_MODE_ALWAYS
			add_child(_cig_player)
		var root: Node = anim_items.get_node_or_null(anim_items.root_node)
		var sp: Node = root.get_node_or_null(a.track_get_path(t)) if root else null
		_cig_player.bus = str(sp.get("bus")) if sp != null and "bus" in sp else "Master"
		_cig_player.stream = st
		return
	rig.boot.log_line("%s: no game sound with '%s'" % [row["item_name"], cfg["stream_has"]])

func _cig_sound(from_s: float, len_s: float) -> void:
	if _cig_player == null or _cig_player.stream == null:
		return
	_cig_player.pitch_scale = randf_range(0.95, 1.05)
	_cig_player.play(from_s)
	_cig_stop_at = Time.get_ticks_msec() / 1000.0 + len_s

# the cigarette fades away as it burns out (alpha 1 -> 0) instead of vanishing from the mouth
func _set_cig_alpha(alpha: float) -> void:
	if _cig_mouth == null:
		return
	var a: float = clamp(alpha, 0.0, 1.0)
	var meshes: Array = _cig_mouth.find_children("*", "MeshInstance3D", true, false)
	if _cig_mouth is MeshInstance3D:
		meshes.append(_cig_mouth)
	for m in meshes:
		var mi := m as MeshInstance3D
		var faded := false
		for i in mi.get_surface_override_material_count():
			var mat: Material = mi.get_surface_override_material(i)
			if mat is BaseMaterial3D:
				if not bool(mat.get_meta("_cig_faded", false)):
					var dup := (mat as BaseMaterial3D).duplicate()
					dup.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
					dup.set_meta("_cig_faded", true)
					mi.set_surface_override_material(i, dup)
					mat = dup
				var bc: Color = (mat as BaseMaterial3D).albedo_color
				bc.a = a
				(mat as BaseMaterial3D).albedo_color = bc
				faded = true
		if not faded:
			mi.transparency = 1.0 - a      # a shader material: Godot's own per-instance fade

func _tick_cig(h, node: Node3D, now_s: float) -> void:
	var own: Dictionary = hold["row"]["own"]
	if not hold.has("cig"):
		hold["cig"] = {"stage": "take", "hand2": null, "cig": null, "lighter": null}
	var c: Dictionary = hold["cig"]
	var other = rig.other(h)
	match str(c["stage"]):
		"take":
			# the other hand grips at the open box: one cigarette comes out into it
			if other.holding == null and other.pressed(other.grab_id()) and other.palm().origin.distance_to(_visible_mid(node)) / s() <= float(own["take_reach_m"]):
				for pt in hold["parts"]:
					var v: Node3D = pt[0]
					if is_instance_valid(v) and str(v.name).to_lower().contains(str(own["cigarette_has"])):
						var cp := _copy_meshes(v)
						v.visible = false
						pt[1] = (pt[1] as Transform3D)      # stays in the box's list, hidden
						c["cig"] = cp
						c["cig_offset"] = other.palm().affine_inverse() * cp.global_transform
						c["hand2"] = other
						other.holding = {"kind": "cigarette"}
						other.haptic(0.5, 0.06)
						c["stage"] = "mouth"
						rig.boot.log_line("a cigarette out of the box")
						rig.hint("put it in your mouth", 3.0)
						break
		"mouth":
			var cp: Node3D = c["cig"]
			if not c["hand2"].down(c["hand2"].grab_id()) and c["hand2"].palm().origin.distance_to(_mouth()) / s() > float(own["mouth_m"]) * 2.0:
				pass      # still carried in the hand while grip is held; let go of it far from your mouth: it stays in the hand
			if _visible_mid(cp).distance_to(_mouth()) / s() <= float(own["mouth_m"]):
				_cig_mouth = cp
				_cig_mouth_offset = rig.head_xf().affine_inverse() * cp.global_transform
				c["hand2"].holding = null
				c["hand2"].haptic(0.4, 0.05)
				c["stage"] = "lighter"
				# the box becomes the game's lighter
				node.visible = false
				for pt in hold["parts"]:
					if is_instance_valid(pt[0]):
						(pt[0] as Node3D).visible = false
				var src: Node = scene.get_node_or_null("player item interaction parent/" + str(own["lighter"]))
				var lt := _copy_meshes_any(src)
				if lt != null:
					var palm: Transform3D = h.palm()
					var lo = _handle_offset(h, lt, own["lighter_handle"]) if own.has("lighter_handle") else null
					if lo == null:
						var up_basis := Basis.IDENTITY.scaled((src as Node3D).global_transform.basis.get_scale())
						lt.global_transform = Transform3D(up_basis, palm * Vector3(0, 0, -0.04 * s()))
						lo = palm.affine_inverse() * lt.global_transform
					lt.global_transform = palm * (lo as Transform3D)
					if own.has("lighter_lid_open") and anim_items != null and anim_items.has_animation(str(hold["row"]["use_anim"])):
						var lo2: Dictionary = own["lighter_lid_open"]
						var lid := lt.find_child(str(lo2["part"]), true, false) as Node3D
						var rot = _sample(anim_items.get_animation(str(hold["row"]["use_anim"])), str(lo2["track"]), float(lo2["at"]))
						if lid != null and rot != null:
							lid.transform = Transform3D(Basis.from_euler(rot).scaled(lid.transform.basis.get_scale()), lid.transform.origin)      # always open
					c["lighter"] = lt
					c["lighter_offset"] = lo
					if own.has("lighter_handle") and h.holding != null:
						h.holding["pose"] = str(own["lighter_handle"]["pose"])
				rig.boot.log_line("cigarette in your mouth; the box is now the lighter")
				rig.hint("pull the trigger to light the lighter", 3.0)
		"lighter":
			if h.pressed(h.trigger_id()):
				_flame_on(c)
				if _has_cig_sound(hold["row"]):
					var cs2: Dictionary = own["sound"]
					_cig_sound(float(cs2["lighter"][0]), float(cs2["lighter"][1]))
				c["stage"] = "flame"
				h.haptic(0.6, 0.08)
				rig.boot.log_line("lighter lit")
				rig.hint("bring the flame to the cigarette", 3.0)
		"flame":
			if _flame != null and _cig_mouth != null and _flame.global_position.distance_to(_cig_tip()) / s() <= float(own["flame_reach_m"]):
				c["stage"] = "lit"
				_smoke_on(float(own["smoke_s"]))
				h.haptic(0.5, 0.1)
				rig.boot.log_line("cigarette lit")

# the copy of a node's meshes, also when the game keeps the node hidden (the lighter waits unseen)
func _copy_meshes_any(n: Node) -> Node3D:
	if n == null or not (n is Node3D):
		return null
	var root := Node3D.new()
	root.name = "BuckshotVR copy of " + str(n.name)
	scene.add_child(root)
	root.global_transform = (n as Node3D).global_transform
	var list := n.find_children("*", "MeshInstance3D", true, false)
	if n is MeshInstance3D:
		list.append(n)      # the model's own mesh (the lighter's body) too
	for m in list:
		var src := m as MeshInstance3D
		if src.mesh == null:
			continue
		var mi := MeshInstance3D.new()
		mi.name = src.name      # named as the game's own part (the lighter's lid), so its top can be found
		mi.mesh = src.mesh
		for i in src.mesh.get_surface_count():
			mi.set_surface_override_material(i, src.get_active_material(i))
		root.add_child(mi)
		mi.global_transform = src.global_transform
	return root

func _mouth() -> Vector3:
	var head: Transform3D = rig.head_xf()
	return head.origin - head.basis.y.normalized() * float(D.GESTURES["to_mouth"]["params"]["below_eyes"]) * s()

# the cigarette's far end: of its two long ends, the one further from your mouth
func _cig_tip() -> Vector3:
	if _cig_mouth == null:
		return Vector3.INF
	var vis := _cig_mouth.find_children("*", "MeshInstance3D", true, false)
	if vis.is_empty():
		return _cig_mouth.global_position
	var mi := vis[0] as MeshInstance3D
	var ab: AABB = mi.get_aabb()
	var ax := 0
	if ab.size.y > ab.size[ax]:
		ax = 1
	if ab.size.z > ab.size[ax]:
		ax = 2
	var a := ab.get_center()
	var b := ab.get_center()
	a[ax] = ab.position[ax]
	b[ax] = ab.end[ax]
	var wa: Vector3 = mi.global_transform * a
	var wb: Vector3 = mi.global_transform * b
	return wa if wa.distance_to(_mouth()) > wb.distance_to(_mouth()) else wb

func _flame_on(c: Dictionary) -> void:
	var lt: Node3D = c.get("lighter")
	if lt == null:
		return
	_flame = Node3D.new()
	_flame.name = "BuckshotVR flame"
	lt.add_child(_flame)
	var ab := AABB()
	var first := true
	for m in lt.find_children("*", "MeshInstance3D", true, false):
		var b: AABB = (m as MeshInstance3D).global_transform * (m as MeshInstance3D).get_aabb()
		ab = b if first else ab.merge(b)
		first = false
	_flame.global_position = Vector3(ab.get_center().x, ab.end.y + 0.01 * s(), ab.get_center().z) if not first else lt.global_position
	var own: Dictionary = hold["row"]["own"] if hold != null else {}
	var src: Node = scene.get_node_or_null("player item interaction parent/" + str(own.get("lighter", "")))
	if src != null and own.has("flame_from"):
		# the game's own flame and its light, where they sit on the game's lighter
		var n_found := 0
		for nm in own["flame_from"]:
			var part := src.get_node_or_null(str(nm)) as Node3D
			if part == null:
				continue
			var dup := part.duplicate() as Node3D
			_flame.add_child(dup)
			dup.global_transform = lt.global_transform * part.transform
			if dup is GPUParticles3D:
				(dup as GPUParticles3D).emitting = true
			elif dup is Light3D:
				(dup as Light3D).light_energy = float(own.get("flame_energy", 1.0))
			n_found += 1
		if n_found > 0:
			rig.boot.log_line("lighter: the game's own flame (%d parts)" % n_found)
			return
	var light := OmniLight3D.new()
	light.light_color = Color(1.0, 0.6, 0.25)
	light.light_energy = 3.0
	light.omni_range = 0.4 * s()
	_flame.add_child(light)
	var p := CPUParticles3D.new()
	p.amount = 24
	p.lifetime = 0.25
	p.direction = Vector3.UP
	p.spread = 10.0
	p.initial_velocity_min = 0.08 * s()
	p.initial_velocity_max = 0.15 * s()
	p.gravity = Vector3.ZERO
	var q := QuadMesh.new()
	q.size = Vector2(0.008, 0.016) * s()
	var m2 := StandardMaterial3D.new()
	m2.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m2.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m2.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	m2.albedo_color = Color(1.0, 0.7, 0.2, 0.85)
	q.material = m2
	p.mesh = q
	_flame.add_child(p)
	p.emitting = true

func _smoke_on(secs: float) -> void:
	if _cig_mouth == null:
		return
	var own: Dictionary = hold["row"]["own"] if hold != null else {}
	var gs := scene.get_node_or_null(str(own.get("smoke_from", ""))) as GPUParticles3D
	if gs != null:
		# the game's own smoke puffs, faint, all the time while it burns
		var sm: Dictionary = own["smoke"]
		var dup := gs.duplicate() as GPUParticles3D
		scene.add_child(dup)
		dup.name = "BuckshotVR cigarette smoke"
		dup.global_transform = Transform3D(gs.global_transform.basis, _cig_tip())
		dup.one_shot = false
		dup.explosiveness = 0.0
		dup.amount = int(sm["amount"])
		dup.lifetime = float(sm["lifetime"])
		dup.transparency = float(sm["fade"])
		dup.emitting = true
		_cig_smoke = dup
		var em := OmniLight3D.new()
		em.light_color = Color(1.0, 0.35, 0.1)
		em.light_energy = 0.8
		em.omni_range = 0.12 * s()
		dup.add_child(em)
		_cig_until = Time.get_ticks_msec() / 1000.0 + secs
		return
	var cpu := CPUParticles3D.new()
	_cig_smoke = cpu
	cpu.name = "BuckshotVR cigarette smoke"
	scene.add_child(cpu)
	cpu.amount = 40
	cpu.lifetime = 2.2
	cpu.direction = Vector3.UP
	cpu.spread = 25.0
	cpu.initial_velocity_min = 0.05 * s()
	cpu.initial_velocity_max = 0.12 * s()
	cpu.gravity = Vector3(0, 0.03 * s(), 0)
	cpu.scale_amount_min = 1.0
	cpu.scale_amount_max = 3.0
	var q := QuadMesh.new()
	q.size = Vector2(0.03, 0.03) * s()
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	m.albedo_color = Color(0.8, 0.8, 0.8, 0.18)
	q.material = m
	cpu.mesh = q
	cpu.emitting = true
	var ember := OmniLight3D.new()
	ember.light_color = Color(1.0, 0.35, 0.1)
	ember.light_energy = 0.8
	ember.omni_range = 0.12 * s()
	_cig_smoke.add_child(ember)
	_cig_until = Time.get_ticks_msec() / 1000.0 + secs

# lit: the game's own use runs unseen (it adds your health); the lighter stays in your hand until it ends
func _cig_start_use() -> void:
	var c: Dictionary = hold["cig"]
	if c.get("lighter") != null:
		_ghost = c["lighter"]
		hold["ghost_offset"] = c["lighter_offset"]
	if _flame != null and is_instance_valid(_flame):
		get_tree().create_timer(1.2).timeout.connect(func(): if is_instance_valid(_flame): _flame.queue_free())

func _pin_cig() -> void:
	if _cig_player != null and _cig_player.playing and Time.get_ticks_msec() / 1000.0 >= _cig_stop_at:
		_cig_player.stop()      # one slice, never the rest of the game's recording
	if hold != null and hold.has("cig"):
		var c: Dictionary = hold["cig"]
		if str(c["stage"]) == "mouth" and c.get("cig") != null and is_instance_valid(c["cig"]) and c.get("hand2") != null:
			(c["cig"] as Node3D).global_transform = c["hand2"].palm() * c["cig_offset"]
		if c.get("lighter") != null and is_instance_valid(c["lighter"]) and not hold["started"]:
			(c["lighter"] as Node3D).global_transform = hold["hand"].palm() * c["lighter_offset"]
	if _cig_mouth != null and is_instance_valid(_cig_mouth):
		_cig_mouth.global_transform = rig.head_xf() * _cig_mouth_offset
		if _cig_smoke != null and is_instance_valid(_cig_smoke):
			_cig_smoke.global_position = _cig_tip()
		if _cig_until > 0.0:
			var now := Time.get_ticks_msec() / 1000.0
			var fade_s := _cig_fade_s()
			if now >= _cig_until:
				_cig_mouth.queue_free()
				_cig_mouth = null
				if _cig_smoke != null and is_instance_valid(_cig_smoke):
					_cig_smoke.queue_free()
				_cig_smoke = null
				_cig_until = 0.0
				rig.boot.log_line("cigarette smoked out")
			elif now >= _cig_until - fade_s:
				_set_cig_alpha((_cig_until - now) / fade_s)      # fades away instead of vanishing
				if _cig_smoke != null and is_instance_valid(_cig_smoke) and "emitting" in _cig_smoke:
					_cig_smoke.set("emitting", false)      # the last puffs drift off and fade
