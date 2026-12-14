# Gesture detectors, one per row of the gestures sheet. All distances in metres, speeds in m/s.
extends RefCounted

var rig = null
var D = null
var st := {}   # per-gesture running state, reset with reset()

func _init(r) -> void:
	rig = r
	D = r.boot.D

func reset() -> void:
	st = {}

func hint(id: String) -> String:
	return D.GESTURES[id]["player_hint"] if D.GESTURES.has(id) else ""

# hand: the hand holding the thing; other: the other hand; held: Node3D being held (may be null)
func check(id: String, hand, other, held: Node3D, now_s: float) -> bool:
	if not D.GESTURES.has(id):
		return false
	var row = D.GESTURES[id]
	var p: Dictionary = row["params"]
	var s: float = rig.world_scale
	var head: Transform3D = rig.head_xf()
	var hp: Vector3 = hand.palm().origin
	var ok := false
	match row["detector"]:
		"near_head":
			# the held thing (its middle) at your mouth, not the controller's handle
			var mouth := head.origin - head.basis.y.normalized() * float(p["below_eyes"]) * s
			var at := hp
			if held != null:
				var vis := held.find_children("*", "VisualInstance3D", true, false)
				if held is VisualInstance3D:
					vis.append(held)
				if vis.size() > 0:
					var ab: AABB = (vis[0] as VisualInstance3D).global_transform * (vis[0] as VisualInstance3D).get_aabb()
					for v in vis:
						ab = ab.merge((v as VisualInstance3D).global_transform * (v as VisualInstance3D).get_aabb())
					at = ab.get_center()
			var near := at.distance_to(mouth) / s <= float(p["max_dist"]) or hp.distance_to(mouth) / s <= float(p["max_dist"])
			if near:
				if not st.has("since"):
					st["since"] = now_s
				ok = now_s - st["since"] >= float(p["hold_s"])
			else:
				st.erase("since")
		"trigger":
			ok = hand.pressed(hand.trigger_id())
		"other_trigger":
			ok = other != null and other.pressed(other.trigger_id())
		"other_grip":
			ok = other != null and other.pressed(other.grab_id())
		"cigarette_lit":
			ok = rig.game != null and rig.game.cig_lit()
		"dose":
			# The game bridge tracks the loose pill and the hand gripping it.
			if held is MeshInstance3D and other != null and other.holding != null and other.holding.get("kind") == "dose":
				var tip: Vector3 = held.global_transform * held.get_aabb().get_center()
				var mouth := head.origin - head.basis.y.normalized() * float(D.GESTURES["to_mouth"]["params"]["below_eyes"]) * s
				ok = other.down(other.grab_id()) and tip.distance_to(mouth) <= float(p["mouth_m"]) * s
		"two_hand_or_twist":
			var target := held.global_position if held else hp
			ok = (other != null and other.down(other.grab_id()) and other.palm().origin.distance_to(target) / s <= float(p["two_hand_dist"]) * 2.0) or hand.ang_vel >= float(p["twist_deg_s"])
		"snap_phone":
			if other == null or held == null:
				return false
			var screen := held.get_node_or_null("burner phone pivot/burner phone screen_main") as MeshInstance3D
			var target := screen.global_transform * screen.get_aabb().get_center() if screen else held.global_position
			var relative: Transform3D = hand.palm().affine_inverse() * other.palm()
			if other.holding == null:
				if other.pressed(other.grab_id()) and other.palm().origin.distance_to(target) <= float(p["reach_m"]) * s:
					other.holding = {"kind": "phone_screen", "start": relative}
					if screen:
						other.holding["screen_offset"] = other.palm().affine_inverse() * screen.global_transform
					other.haptic(0.35)
			elif other.holding.get("kind") == "phone_screen":
				if not other.down(other.grab_id()):
					other.holding = null
				else:
					var initial: Transform3D = other.holding["start"]
					var bend := initial.basis.get_rotation_quaternion().angle_to(relative.basis.get_rotation_quaternion())
					var pull := (relative.origin.length() - initial.origin.length()) / s
					ok = bend >= deg_to_rad(float(p["bend_deg"])) or pull >= float(p["pull_m"])
					if ok:
						other.haptic(0.8)
		"fast_down_or_table":
			var table_y: float = rig.table_y()
			ok = (-hand.vel.y) >= float(p["down_speed"]) or (table_y > -INF and hp.y <= table_y + float(p["table_margin"]) * s and (-hand.vel.y) > 0.4)
		"back_and_forth":
			var near_node: Node3D = rig.game_node(p["near_node"]) if rig.has_method("game_node") else null
			var near := near_node == null or near_node.global_position.distance_to(hp) / s <= float(p["near_dist"]) * 1.6
			var sp: float = hand.vel.length()
			if near and sp >= float(p["min_speed"]):
				var dir: Vector3 = hand.vel.normalized()
				if st.has("dir") and dir.dot(st["dir"]) < -0.3:
					st["rev"] = int(st.get("rev", 0)) + 1
				st["dir"] = dir
			ok = int(st.get("rev", 0)) >= int(p["reversals"])
		"fast_cut":
			# one small slash near the thing to cut: a fast flick sets the start, then a little travel cuts it
			var cn: Node3D = rig.game_node(p["near_node"]) if rig.has_method("game_node") else null
			var cnear := cn == null or cn.global_position.distance_to(hp) / s <= float(p["near_dist"]) * 1.6
			if not cnear:
				st.erase("cut_start")
			else:
				if hand.vel.length() >= float(p["min_speed"]) and not st.has("cut_start"):
					st["cut_start"] = hp
				if st.has("cut_start"):
					ok = (hp - (st["cut_start"] as Vector3)).length() / s >= float(p["min_travel"])
		"toward_torso":
			var top: Vector3 = head.origin - Vector3(0, float(p["top_below_head"]) * s, 0)
			var bot: Vector3 = head.origin - Vector3(0, float(p["bottom_below_head"]) * s, 0)
			var to_q: Vector3 = Geometry3D.get_closest_point_to_segment(hp, top, bot) - hp
			ok = to_q.length() / s <= float(p["max_dist"]) and to_q.length() > 0.0001 and hand.vel.dot(to_q.normalized()) >= float(p["speed"])
		"fast_toward_body":
			var body := head.origin - Vector3(0, float(p["below_head"]) * s, 0)
			var to_body := (body - hp)
			var close := to_body.length() / s <= float(p["max_dist_body"])
			ok = close and hand.vel.dot(to_body.normalized()) >= float(p["speed"])
		"push_forward":
			var fwd: Vector3 = rig.seat_forward()
			if not st.has("start"):
				st["start"] = hp
			var moved: float = (hp - st["start"]).dot(fwd) / s
			ok = moved >= float(p["forward"]) or (hand.vel.dot(fwd) >= float(p["speed"]) and moved > 0.08)
		"rack_on_table":
			ok = rig.game != null and rig.game.rack_check()
		"beer_rack":
			ok = rig.game != null and rig.game.beer_rack_done()
		"pump_slide":
			ok = false   # handled by the shotgun bridge (needs the gun's axis)
		"button":
			ok = rig.right.pressed(p["control"]) or rig.left.pressed(p["control"])
	if ok:
		hand.haptic(float(row["haptic"]), 0.1)
	return ok
