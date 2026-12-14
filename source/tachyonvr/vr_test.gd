# Test mode: plays the game through the mod's own VR code with simulated hands, so a run with no one
# wearing the headset still proves the mod plays. Active only while Melty's test file exists
# (%LOCALAPPDATA%/Melty/test/buckshot-roulette-vr.json) or with --buckshotvr-test. Never quits the game.
extends Node

const SLUG := "buckshot-roulette-vr"
var rig = null
var checks_path := ""
var reported := {}
var step := "start"
var wait := 0.0
var name_i := 0
const NAME := ["m", "e", "l", "t", "y"]
var _shot_wait := 0.0
var _pump_t := 0.0
var _kicked_branch = null
var _type_t := 0.0
var _box_tries := 0
var _item_done := false
var _item_t := 0.0
var _item_let_go := false
var _door_mid := {}
var _waypoint := 0
var _kick_wait := 0.0
var _walk_t := 0.0
var _walk_mark := Vector3.ZERO
var _walk_mark_t := 0.0
var _pill_t := -1.0
var _cuff_t := -1.0
var _tried := {}
func _item_pref(n: String) -> int:
	if _tried.has(n):
		return 9
	return {"cigarettes": 0, "handsaw": 1}.get(n, 5)

# the cigarette steps with the left hand: take one from the box, to the mouth, light the lighter, flame to it
func _test_cig(g, dt: float) -> void:
	_tried["cigarettes"] = true
	var right = rig.right
	var left = rig.left
	var c: Dictionary = g.hold.get("cig", {"stage": "take"})
	var head: Transform3D = rig.head_xf()
	var mouth: Vector3 = g._mouth()
	match str(c.get("stage", "take")):
		"take":
			var at: Vector3 = g._visible_mid(g.hold["node"])
			_hand_at(left, at, at + (-head.basis.z) * rig.world_scale)
			_press(left, "grip", int(_item_t * 6.0) % 2 == 1)
		"mouth":
			_press(left, "grip", true)
			var lp: Vector3 = left.palm().origin
			_hand_at(left, lp.lerp(mouth, clamp(dt * 5.0, 0.0, 1.0)), mouth + (-head.basis.z) * rig.world_scale)
		"lighter":
			_press(left, "grip", false)
			_press(right, "trigger", int(_item_t * 6.0) % 2 == 1)
		"flame":
			_press(right, "trigger", false)
			var tip: Vector3 = g._cig_tip()
			if tip != Vector3.INF and g._flame != null:
				var corr: Vector3 = tip - g._flame.global_position
				_hand_at(right, right.palm().origin + corr * clamp(dt * 6.0, 0.0, 1.0), tip + (-head.basis.z) * rig.world_scale)
	if _item_t > 14.0:
		rig.boot.log_line("test: cigarettes stuck at step %s" % str(c.get("stage", "take")))
		_item_done = true
		_press(right, "grip", false)
var _cuff_vis := false

static func test_file() -> String:
	var la := OS.get_environment("LOCALAPPDATA")
	return (la.replace("\\", "/") + "/Melty/test/" + SLUG + ".json") if la != "" else ""

static func active() -> bool:
	var f := test_file()
	return f != "" and FileAccess.file_exists(f)

func setup(r) -> void:
	rig = r
	process_mode = Node.PROCESS_MODE_ALWAYS
	var f := test_file()
	if f != "" and FileAccess.file_exists(f):
		var j = JSON.parse_string(FileAccess.get_file_as_string(f))
		if j is Dictionary and j.has("checks"):
			checks_path = str(j["checks"])
			if j.has("seed"):
				seed(int(j["seed"]))
	if checks_path == "":
		checks_path = "user://buckshotvr_checks.txt"
	rig.boot.log_line("test mode in '%s', checks -> %s" % [rig.scene.name, checks_path])
	report("vr-rig", rig.origin != null and rig.cam != null and rig.left != null and rig.right != null, "the VR rig did not build")

func report(id: String, ok: bool, why := "") -> void:
	var key := id + str(ok)
	if reported.has(id) and reported[id] == true:
		return
	if reported.get(id + "_fail_sent", false) and not ok:
		return
	var f := FileAccess.open(checks_path, FileAccess.READ_WRITE) if FileAccess.file_exists(checks_path) else FileAccess.open(checks_path, FileAccess.WRITE)
	if f == null:
		return
	f.seek_end()
	f.store_line(("pass " + id) if ok else ("fail %s: %s" % [id, why]))
	f.close()
	if ok:
		reported[id] = true
	else:
		reported[id + "_fail_sent"] = true
	rig.boot.log_line("check %s %s" % [id, "pass" if ok else "fail: " + why])
	var _k = key

func _branches(alias: String) -> Array:
	var out := []
	for n in rig.scene.find_children("*", "Node", true, false):
		if "interactionAlias" in n and n.interactionAlias == alias:
			out.append(n)
	return out

func _collider_of(branch) -> Node3D:
	for c in branch.get_parent().get_children():
		if c is CollisionObject3D:
			return c
	return null

func _hand_at(h, p: Vector3, look_at = null) -> void:
	var xf := Transform3D(Basis.IDENTITY, p)
	if look_at != null and (look_at - p).length() > 0.001:
		xf = Transform3D(Basis.looking_at(look_at - p, Vector3.UP), p)
	h.grip_node.global_transform = xf
	h.aim_node.global_transform = xf

func _press(h, input: String, on: bool) -> void:
	h.test_inputs[input] = 1.0 if on else 0.0

func tick(dt: float, _now: float) -> void:
	if wait > 0.0:
		wait -= dt
		return
	var g = rig.game
	if rig.scene.name == "main" and not reported.has("rig-hands"):
		report("rig-hands", rig.right.visual != null and rig.right.visual.ok and rig.left.visual.ok, "the hand model did not load")
	match rig.scene.name:
		"menu":
			if step == "start":
				step = "menu_wait"
				wait = 6.0
			elif step == "menu_wait":
				var mm = rig.scene.get_node_or_null("standalone managers/menu manager")
				if mm:
					rig.boot.log_line("test: starting the game from the menu")
					mm.Start()
				step = "menu_done"
		"main":
			if g == null:
				return
			_main(g, dt)

var _wall_t := -1.0
var _wall_start := Vector3.ZERO
func _main(g, dt: float) -> void:
	var right = rig.right
	# idle hands rest low in front of you (no headset in a test run); the steps below move them as needed
	for h in [rig.left, rig.right]:
		if h.holding == null and not (g.support_hand == h):
			var head: Transform3D = rig.body_xf()
			var x := -0.2 if h == rig.left else 0.2
			var at: Vector3 = head * (Vector3(x, -0.45, -0.3) * rig.world_scale)
			_hand_at(h, at, at + (-head.basis.z) * rig.world_scale)
	# test runs only: the Dealer can't end the run before the item box (you're revived instead)
	var rmh = rig.scene.get_node_or_null("standalone managers/round manager")
	if rmh and rmh.health_player < 3:
		rmh.health_player = 3
	if g.poke_count >= NAME.size() + 1:
		report("typed-name", true)
	# handcuffed for 3 s once you sit at the table (test runs only): both hands must lock in the cuffs
	if reported.has("typed-name") and _cuff_t < 3.5 and rmh != null:
		var hm = rig.scene.get_node_or_null("standalone managers/handcuff manager")
		var cuffs: Node3D = hm.get("handcuffs_player") if hm else null
		if cuffs != null:
			if _cuff_t < 0.0:
				_cuff_t = 0.0
				_cuff_vis = cuffs.visible
				cuffs.visible = true
				rmh.playerCuffed = true
				rig.boot.log_line("test: handcuffed for 3 s")
			_cuff_t += dt
			if _cuff_t > 1.0 and not reported.has("cuffed-hands"):
				var d: float = rig.right.visual.global_position.distance_to(cuffs.global_position) / rig.world_scale
				rig.boot.log_line("test: cuffed hands %s, right hand %.2f m from the cuffs" % [g._cuffed, d])
				report("cuffed-hands", g._cuffed and d < 0.4, "hands not locked in the cuffs (%.2f m away)" % d)
			if _cuff_t >= 3.0:
				_cuff_t = 9.0
				rmh.playerCuffed = false
				cuffs.visible = _cuff_vis
				rig.boot.log_line("test: handcuffs off")
			return
	# the bathroom pill bottle: reach for it, grip, hold it up in front of you for 8 s, let go
	if _pill_t < 9.0 and g._pill_node != null and is_instance_valid(g._pill_node):
		var pb = g._pill_branches.get("pill bottle")
		if _pill_t < 0.0:
			if pb == null or not g.allowed(pb):
				return
			_pill_t = 0.0
			rig.boot.log_line("test: reaching for the pill bottle")
		_pill_t += dt
		var bp: Vector3 = g._pill_home.origin
		var head2: Transform3D = rig.head_xf()
		if _pill_t < 0.5:
			_hand_at(right, bp + Vector3(0, 0.03, 0) * rig.world_scale, bp + (-head2.basis.z) * rig.world_scale)
			_press(right, "grip", _pill_t > 0.25)
		elif _pill_t < 8.5:
			_press(right, "grip", true)
			var up: Vector3 = head2 * (Vector3(0.05, -0.15, -0.35) * rig.world_scale)
			_hand_at(right, up, up + (-head2.basis.z) * rig.world_scale)
			if g._pill_hand != null and g.held_bottle_ok():
				report("pill-held", true)
			# the other hand on the cap from 2 s, turning it round the bottle until it comes off
			var left = rig.left
			if _pill_t >= 2.0 and not g._pill_open:
				var cp: Vector3 = g._pill_cap_point()
				var ax: Vector3 = g._pill_up()
				var turn: float = (_pill_t - 2.0) * 2.5 if _pill_t >= 2.4 else 0.0
				var b := Basis(ax, turn) * Basis.looking_at(-head2.basis.z, ax)
				left.grip_node.global_transform = Transform3D(b, cp)
				left.aim_node.global_transform = Transform3D(b, cp)
				_press(left, "grip", _pill_t >= 2.2)
			if g._pill_open:
				report("pill-open", true)
		else:
			_press(right, "grip", false)
			_press(rig.left, "grip", false)
			if not reported.get("pill-open", false):
				report("pill-open", false, "the cap did not come off")
			if not reported.get("pill-held", false):
				report("pill-held", false, "the pill bottle did not stay in the hand")
		return
	# walk straight at the closed bathroom door for 4 s: it must stop you in front of it
	if _wall_t < 4.0 and rig.policy == "free" and rig._built_cols and OS.get_cmdline_user_args().has("--buckshotvr-walltest"):
		var door: Node3D = rig.scene.get_node_or_null("intro parent/bathroom door")
		if door == null:
			_wall_t = 9.0
			return
		var dc: Vector3 = door.global_transform * (door as VisualInstance3D).get_aabb().get_center()
		if _wall_t < 0.0:
			_wall_t = 0.0
			var to: Vector3 = dc - rig.head_xf().origin
			to.y = 0
			rig.place_head(rig.head_xf().origin, rad_to_deg(atan2(-to.x, -to.z)))
			_wall_start = rig.head_xf().origin
		_wall_t += dt
		rig.left.test_inputs["primary"] = Vector2(0, 1)
		if int(_wall_t * 4.0) != int((_wall_t - dt) * 4.0):
			rig.boot.log_line("walltest t=%.2f head %s door %s fwd %s" % [_wall_t, rig.head_xf().origin, dc, -rig.body_xf().basis.z])
		if _wall_t >= 4.0:
			rig.left.test_inputs["primary"] = Vector2.ZERO
			var h: Vector3 = rig.head_xf().origin
			var a: Vector3 = dc - _wall_start
			a.y = 0
			var b: Vector3 = dc - h
			b.y = 0
			var n: Vector3 = a.normalized()
			var passed: bool = (h - dc).dot(n) > 0.1 * rig.world_scale
			rig.boot.log_line("walltest: start %.2f m from the door, now %.2f m, %s" % [a.length() / rig.world_scale, b.length() / rig.world_scale, "WENT THROUGH" if passed else "stopped on this side", ])
			report("walls-block", not passed, "walked through the closed door")
		return
	# a kicked door must open on the first kick: the game closes it to kicking right away
	if _kicked_branch != null:
		_kick_wait += dt
		if not g.allowed(_kicked_branch):
			report("door-kicked", true)
			_kicked_branch = null
		elif _kick_wait > 1.5:
			report("door-kicked", false, "the first kick did not open " + _kicked_branch.interactionAlias)
			_kicked_branch = null
		return
	# kick doors: walk with the stick to the door the game allows (the hallway too), stand off its centre
	# (the side away from the hinge), press the kick button once
	for alias in ["bathroom door", "backroom door"]:
		for b in _branches(alias):
			if g.allowed(b) and g.kick_t < 0.0:
				var c := _collider_of(b)
				if c == null:
					continue
				var vi := b.get_parent() as VisualInstance3D
				var ab: AABB = vi.global_transform * vi.get_aabb()
				var dc: Vector3 = ab.get_center()
				var head: Vector3 = rig.head_xf().origin
				var to: Vector3 = dc - head
				to.y = 0
				# through the bathroom doorway first (its middle, then a step beyond), then on to the door
				var goal: Vector3 = dc
				if alias == "backroom door" and _door_mid.has("bathroom door"):
					var mid: Vector3 = _door_mid["bathroom door"]
					var along: Vector3 = dc - mid
					along.y = 0
					var past: Vector3 = mid + along.normalized() * 1.0 * rig.world_scale
					var hm := Vector3(head.x, 0, head.z)
					if _waypoint == 0 and hm.distance_to(Vector3(mid.x, 0, mid.z)) < 0.3 * rig.world_scale:
						_waypoint = 1
					if _waypoint == 1 and hm.distance_to(Vector3(past.x, 0, past.z)) < 0.3 * rig.world_scale:
						_waypoint = 2
					goal = [mid, past, dc][_waypoint]
				var steer: Vector3 = goal - head
				steer.y = 0
				var near: Vector3 = g._closest_point(c, head) - head
				near.y = 0
				if near.length() > 1.0 * rig.world_scale and _walk_t < 25.0:
					# walk there with the left stick, steering at the door
					_walk_t += dt
					rig.place_head(head, rad_to_deg(atan2(-steer.x, -steer.z)))
					rig.left.test_inputs["primary"] = Vector2(0, 1)
					if int(_walk_t) != int(_walk_t - dt):
						rig.boot.log_line("test: walking to the %s, %.1f m left, blocked steps %d by %s at %s" % [alias, near.length() / rig.world_scale, rig.slide_hits, rig.last_block, head])
					if _walk_t - _walk_mark_t > 2.0:
						if head.distance_to(_walk_mark) < 0.2 * rig.world_scale:
							rig.boot.log_line("test: stuck walking to the %s at %s (%.1f m left)" % [alias, head, near.length() / rig.world_scale])
							_walk_t = 99.0
						_walk_mark = head
						_walk_mark_t = _walk_t
					return
				rig.left.test_inputs["primary"] = Vector2.ZERO
				if _walk_t >= 25.0:
					report("walk-to-door", false, "could not walk to the " + alias)
					var stand0: Vector3 = dc - to.normalized() * 0.9 * rig.world_scale
					stand0.y = head.y
					rig.place_head(stand0, rad_to_deg(atan2(-to.x, -to.z)))
				elif alias == "backroom door":
					report("walk-to-door", true)
				_walk_t = 0.0
				# step to the side of the door's middle, then face the door's middle
				var side: Vector3 = to.normalized().cross(Vector3.UP) * 0.3 * rig.world_scale
				var stand: Vector3 = rig.head_xf().origin + side
				var to2: Vector3 = dc - stand
				to2.y = 0
				rig.place_head(stand, rad_to_deg(atan2(-to2.x, -to2.z)))
				rig.boot.log_line("test: kicking the %s from %.2f m" % [alias, to2.length() / rig.world_scale])
				_door_mid[alias] = dc
				right.test_inputs["primary_click"] = true
				step = "kicked " + alias
				_kicked_branch = b
				_kick_wait = 0.0
				await get_tree().process_frame
				await get_tree().process_frame
				right.test_inputs["primary_click"] = false
				return
	# the waiver and the name
	for b in _branches("release form on table"):
		if g.allowed(b):
			g.click_collider(_collider_of(b))
			wait = 2.5
			return
	var buttons := _branches("signature machine button") if name_i <= NAME.size() else []
	for b in buttons:
		if not g.allowed(b):
			continue
		var want: String = NAME[name_i] if name_i < NAME.size() else "enter"
		var hit = null
		for b2 in buttons:
			if (want == "enter" and b2.signatureButton_specialAlias == "enter") or (want != "enter" and b2.signatureButton_letterAlias == want):
				hit = b2
		if hit != null:
			# type with the index fingertip: hover over the key, touch it, lift off
			if right.pose_id != "typing":
				report("finger-points", false, "the hand did not point while typing (pose %s)" % right.pose_id)
			else:
				report("finger-points", true)
			var c := _collider_of(hit)
			var cs: CollisionShape3D = null
			for ch in c.get_children():
				if ch is CollisionShape3D:
					cs = ch
			var key: Vector3 = cs.global_transform * g._shape_box(cs.shape).get_center() if cs else c.global_position
			var up: Vector3 = Vector3.UP * rig.world_scale
			var phase := int(_type_t / 0.2)
			_type_t += dt
			var aim: Vector3 = key + up * (0.04 if phase == 0 else (-0.004 if phase == 1 else 0.05))
			var look: Transform3D = Transform3D(Basis.looking_at(Vector3.DOWN + rig.seat_forward() * 0.5, rig.seat_forward()), Vector3.ZERO)
			right.grip_node.global_transform = Transform3D(look.basis, right.grip_node.global_position)
			right.aim_node.global_transform = Transform3D(look.basis, right.aim_node.global_position)
			var off: Vector3 = right.aim_node.global_position - right.tip()
			right.grip_node.global_position = aim + off
			right.aim_node.global_position = aim + off
			if int(_type_t / 0.2) != int((_type_t - dt) / 0.2) or _type_t <= dt:
				rig.boot.log_line("test: phase %d key %s at %s, fingertip %s (%.3f m from the key), box %s" % [phase, want, key, right.tip(), g._dist_to_collider(c, right.tip()) / rig.world_scale, g._shape_box(cs.shape) if cs else "-"])
			if phase >= 3:
				_type_t = 0.0
				name_i += 1
				if name_i > NAME.size():
					report("typed-name", g.poke_count >= NAME.size() + 1, "the fingertip pressed %d of %d keys" % [g.poke_count, NAME.size() + 1])
		return
	# the shotgun: grab it with the right hand, aim at the Dealer, pull the trigger, pump
	# the item box: point at it and grip, the item comes into the hand, let go over a free square
	if g.carry != null:
		report("box-item", true)
		var ch = g.carry["hand"]
		var best: Node3D = null
		for i in g.itm.gridParentArray.size():
			if not g.itm.gridOccupiedArray[i]:
				best = g.itm.gridParentArray[i]
				break
		if best != null:
			_hand_at(ch, best.global_position + Vector3.UP * 0.05 * rig.world_scale)
			_press(ch, "grip", true)
			await get_tree().process_frame
			await get_tree().process_frame
			_press(ch, "grip", false)
			await get_tree().process_frame
			await get_tree().process_frame
			if g.carry == null:
				report("box-item-placed", true)
			wait = 0.5
		return
	for b in _branches("briefcase intake"):
		if g.allowed(b) and g.carry == null and right.holding == null:
			var ic := _collider_of(b)
			var ip: Vector3 = g._collider_mid(ic)
			_hand_at(right, ip + (rig.head_xf().origin - ip).normalized() * 0.5 * rig.world_scale, ip)
			await get_tree().process_frame
			await get_tree().process_frame
			_press(right, "grip", true)
			await get_tree().process_frame
			await get_tree().process_frame
			_press(right, "grip", false)
			wait = 1.5
			if _box_tries > 4:
				report("box-item", false, "the item from the box never reached the hand")
			_box_tries += 1
			return
	# an item from your side of the table: take it, bring it to your mouth; it must stay in the hand
	if not _item_done and g.hold == null and g.carry == null:
		var pick_list := _branches("item")
		pick_list.sort_custom(func(a, b): return _item_pref(str(a.get("itemName"))) < _item_pref(str(b.get("itemName"))))
		for b in pick_list:
			if g.allowed(b) and b.get("isPlayerSide") == true and str(b.get("itemName")) != "":
				var c := _collider_of(b)
				var ip: Vector3 = g._collider_mid(c)
				_hand_at(right, ip + (rig.head_xf().origin - ip).normalized() * 0.4 * rig.world_scale, ip)
				await get_tree().process_frame
				await get_tree().process_frame
				_press(right, "grip", true)
				_item_t = 0.0
				return
	if g.hold != null and g.hold["hand"] == right and not _item_done:
		_item_t += dt
		var head: Transform3D = rig.head_xf()
		var mouth: Vector3 = head.origin - head.basis.y.normalized() * 0.06 * rig.world_scale + (-head.basis.z) * 0.08 * rig.world_scale
		var from: Vector3 = right.palm().origin
		if g.hold["row"]["start_gesture"] == "smash" and _item_t > 0.5:
			# brought down hard onto the table
			var tbl: Vector3 = Vector3(from.x, rig.table_y() + 0.02 * rig.world_scale, from.z)
			_hand_at(right, from.lerp(tbl, clamp(dt * 20.0, 0.0, 1.0)), tbl + (-head.basis.z) * rig.world_scale)
		else:
			_hand_at(right, from.lerp(mouth, clamp(dt * 4.0, 0.0, 1.0)), mouth + (-head.basis.z) * rig.world_scale)
		if is_instance_valid(g.hold["node"]):
			var apart: float = float(g.hold.get("apart", INF))
			if (_item_t > 0.6 or g.hold["started"]) and not reported.has("item-in-hand"):      # also when it was used quickly
				report("item-in-hand", apart < 0.25, "the held item stayed %.2f m from the hand" % apart)
		var iname: String = str(g.hold["row"]["item_name"])
		if not g.hold.get("opened", true):
			if g.hold["row"]["open"]["gesture"] == "trigger_press":
				_press(right, "trigger", int(_item_t * 6.0) % 2 == 1)      # the holding hand unfolds the blade
			else:
				_press(rig.left, "trigger", int(_item_t * 6.0) % 2 == 1)      # the other hand pries it open
			return
		var tachyon_carrot: bool = iname == "cigarettes" and g._tachyon_active()
		if iname == "cigarettes" and not g.hold["started"] and not tachyon_carrot:
			_test_cig(g, dt)
			return
		if iname == "handsaw" and not g.hold["started"]:
			_press(right, "trigger", false)
			var seg: Node3D = rig.scene.get_node_or_null("tabletop parent/shotgun main parent/shotgun parent new/shotgun cut segment")
			if seg:
				var gun_ax: Vector3 = (seg.global_position - rig.scene.get_node("tabletop parent/shotgun main parent").global_position).normalized()
				var off: float = sin(_item_t * 14.0) * 0.06 * rig.world_scale
				_hand_at(right, seg.global_position + Vector3.UP * 0.03 * rig.world_scale + gun_ax.cross(Vector3.UP).normalized() * off, seg.global_position + gun_ax * rig.world_scale)
			if _item_t > 8.0:
				rig.boot.log_line("test: handsaw NOT used by sawing")
				_item_done = true
				_press(right, "grip", false)
			return
		# Tachyon's Laboratory turns the cigarette pack into a carrot: eating it is a mouth gesture too,
		# even though the item row's own start gesture is still the cigarette one.
		var mouth_item: bool = g.hold["row"]["start_gesture"] == "to_mouth" or tachyon_carrot
		if g.hold["started"]:
			rig.boot.log_line("test: %s used by bringing it to the mouth" % g.hold["row"]["item_name"])
			_item_done = true
		elif _item_t > (4.0 if mouth_item else 1.5):
			rig.boot.log_line("test: %s %s" % [g.hold["row"]["item_name"], "NOT used at the mouth" if mouth_item else "held (not a mouth item)"])
			_item_done = true
			_press(right, "grip", false)
		return
	if _item_done and g.hold == null and not _item_let_go:
		_item_let_go = true      # once: grip later holds the shotgun
		_press(right, "grip", false)
	# reach: point the open hand at the gun from 0.6 m away; it lights up, grip pulls it into the hand
	if not g.has_gun:
		for b in _branches("shotgun"):
			if g.allowed(b) and g.gun:
				var gc := _collider_of(b)
				var gp: Vector3 = g._collider_mid(gc) if gc else g.gun.global_position
				var from: Vector3 = gp + (rig.head_xf().origin - gp).normalized() * 0.6 * rig.world_scale
				_hand_at(right, from, gp)
				await get_tree().process_frame
				await get_tree().process_frame
				if g._target.get(right) == null:
					report("reach-grab", false, "pointing at the shotgun from 0.6 m did not highlight it")
					return
				_press(right, "grip", true)
				await get_tree().process_frame
				await get_tree().process_frame
				if g.has_gun:
					report("reach-grab", true)
				return
		_press(right, "grip", false)
		return
	if g.has_gun and g.gun_hand != null and not g.fired:
		var gh = g.gun_hand
		var target: Vector3 = g._aabb_center(g.dealer_head) if g.dealer_head else rig.seat_pos + rig.seat_forward() * 20.0
		_shot_wait += dt
		var wave := Vector3.ZERO
		if _shot_wait < 2.5:
			var side: Vector3 = rig.seat_forward().cross(Vector3.UP)
			wave = (side * sin(_shot_wait * 3.0) * 0.2 + Vector3(0, cos(_shot_wait * 3.0) * 0.12, 0)) * rig.world_scale
		var p: Vector3 = rig.head_xf().origin + rig.seat_forward() * 0.35 * rig.world_scale - Vector3(0, 0.25 * rig.world_scale, 0) + wave
		_hand_at(gh, p, target + wave * 4.0)
		# test runs must reach the item box: knowing the chamber, a blank goes at yourself (you keep the
		# turn), a live round at the Dealer
		var rm = rig.scene.get_node_or_null("standalone managers/round manager")
		if _shot_wait > 2.5 and rm and rm.shellSpawner.sequenceArray.size() > 0 and rm.shellSpawner.sequenceArray[0] == "blank":
			var head: Vector3 = rig.head_xf().origin
			_hand_at(gh, head + rig.seat_forward() * 0.45 * rig.world_scale - Vector3(0, 0.1 * rig.world_scale, 0), head)
		if _shot_wait > 3.0:
			_press(gh, "trigger", true)
			await get_tree().process_frame
			await get_tree().process_frame
			_press(gh, "trigger", false)
			if g.fired:
				report("shotgun-fired", true)
			_shot_wait = 0.0
		return
	# pump by hand: left hand onto the pump, pull back, push forward
	if g.has_gun and g.fired and not g.pump_done and g.gun_hand != null:
		var left = rig.other(g.gun_hand)
		if Time.get_ticks_usec() / 1000000.0 - g._fired_at < 0.6:
			return      # the pump unlocks a moment after the shot
		var back: Vector3 = -g._muzzle_dir() * 0.1 * rig.world_scale
		if g.support_hand != left:
			_hand_at(left, g.fore_center())
			_press(left, "grip", true)
			_pump_t = 0.0
			return
		_pump_t += dt
		var f: float = clamp(_pump_t / 0.4, 0.0, 1.0) if _pump_t < 0.5 else clamp(1.0 - (_pump_t - 0.5) / 0.4, 0.0, 1.0)
		_hand_at(left, g.support_start + back * f)
		return
	if g.pump_done:
		_press(rig.left, "grip", false)
		if g.gun_hand != rig.right:
			_press(rig.right, "grip", false)
		report("pumped", true)
