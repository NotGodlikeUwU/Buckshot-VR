# The game's 2D screen (menus, dialogue, item descriptions) on a floating screen in VR.
# A SubViewport shares the game's World2D, so it draws exactly what the game draws; the laser
# clicks are pushed into the game's own viewport so its buttons work unchanged.
extends Node3D

var rig = null
var vp: SubViewport = null
var quad: MeshInstance3D = null
var base_size := Vector2(960, 540)
var width_m := 1.6
var dist_m := 1.45
var _hover_pos := Vector2(-1, -1)
var _mouse_down := false
var _target := Transform3D.IDENTITY
var _placed := false
var _sized_to_anchor := false

func setup(r) -> void:
	rig = r
	name = "ui screen"
	var root: Window = rig.get_tree().root
	base_size = Vector2(ProjectSettings.get_setting("display/window/size/viewport_width", 960), ProjectSettings.get_setting("display/window/size/viewport_height", 540))
	# One viewport for the whole session, under the root: Godot 4.1 never takes a freed viewport off the
	# World2D it shared, so a viewport freed at each room change stayed on the game's 2D world and every flat
	# speaker read the dead one as a listener (the whole mix turned to not-a-number: silence after deaths)
	vp = root.get_node_or_null("BuckshotVR Screen") as SubViewport
	if vp == null:
		vp = SubViewport.new()
		vp.name = "BuckshotVR Screen"
		vp.size = Vector2i(base_size)
		vp.world_2d = root.world_2d
		vp.disable_3d = true
		vp.transparent_bg = true
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		vp.gui_disable_input = true
		vp.audio_listener_enable_2d = false
		root.add_child.call_deferred(vp)
	quad = MeshInstance3D.new()
	var qm := QuadMesh.new()
	quad.mesh = qm
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_texture = vp.get_texture()
	m.no_depth_test = true
	m.render_priority = 10
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	quad.material_override = m
	quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(quad)
	_resize()
	_bind_subtitles.call_deferred()

# CanvasLayer has its own canvas, outside the shared World2D. Keep Lab's
# original label, timing, dialogue suppression and subtitles option intact.
func _bind_subtitles() -> void:
	if not is_inside_tree() or not vp.is_inside_tree():
		return
	get_tree().node_added.connect(_on_lab_layer)
	for layer in rig.scene.find_children("TLabSubtitles", "CanvasLayer", true, false):
		_on_lab_layer(layer)

func _on_lab_layer(node: Node) -> void:
	if node is CanvasLayer and node.name == &"TLabSubtitles" and rig.scene.is_ancestor_of(node):
		node.custom_viewport = vp

# Keep the entire 16:9 results panel within about 41 degrees, whether
# the ending uses the small car set or the full-size Lab lounge.
func show_results() -> void:
	width_m = 1.08
	_resize()
	_placed = false

func _resize() -> void:
	var s: float = rig.world_scale
	var h := width_m * base_size.y / base_size.x
	(quad.mesh as QuadMesh).size = Vector2(width_m * s, h * s)

func follow_head(head: Transform3D, dt: float) -> void:
	var s: float = rig.world_scale
	var fwd := -head.basis.z
	fwd.y = 0
	if fwd.length() < 0.01:
		fwd = Vector3.FORWARD
	fwd = fwd.normalized()
	var want_pos := head.origin + fwd * dist_m * s + Vector3(0, -0.12 * s, 0)
	var cur_fwd := -_target.basis.z
	cur_fwd.y = 0
	var need := not _placed or cur_fwd.length() < 0.01 or rad_to_deg(cur_fwd.normalized().angle_to(fwd)) > 38.0 or (_target.origin - want_pos).length() > 0.9 * s
	if need:
		_target = Transform3D(Basis.looking_at(fwd, Vector3.UP), want_pos)
		if not _placed:
			global_transform = _target
		_placed = true
	global_transform = global_transform.interpolate_with(_target, clamp(dt * 4.0, 0.0, 1.0))

# The screen hangs under a 3D thing (the menu's logo), facing you, so its buttons sit below it.
func under_node(n: VisualInstance3D, head: Transform3D) -> void:
	var ab: AABB = n.global_transform * n.get_aabb()
	var s: float = rig.world_scale
	var top := Vector3(ab.get_center().x, ab.position.y, ab.get_center().z)
	var to_head := head.origin - top
	to_head.y = 0
	if to_head.length() < 0.001:
		return
	var wlogo: float = max(ab.size.x, ab.size.z)
	if not _sized_to_anchor and wlogo > 0.01:
		_sized_to_anchor = true
		var qm := quad.mesh as QuadMesh
		qm.size = Vector2(wlogo * 2.2, wlogo * 2.2 * base_size.y / base_size.x)
	var h: float = (quad.mesh as QuadMesh).size.y
	var pos := top - Vector3(0, h * 0.25, 0) + to_head.normalized() * 0.05 * s
	global_transform = Transform3D(Basis.looking_at(-to_head.normalized(), Vector3.UP), pos)
	_placed = true

func snap_to_head(head: Transform3D) -> void:
	_placed = false
	follow_head(head, 1.0)

# Ray (origin, dir) against the screen. Returns the 2D point in game-screen coordinates or null.
func hit(o: Vector3, d: Vector3) -> Variant:
	if not visible:
		return null
	var xf := quad.global_transform
	var n := xf.basis.z.normalized()
	var denom := n.dot(d)
	if abs(denom) < 0.0001:
		return null
	var t := n.dot(xf.origin - o) / denom
	if t <= 0:
		return null
	var p := o + d * t
	var local := xf.affine_inverse() * p
	var sz := (quad.mesh as QuadMesh).size
	var u := local.x / sz.x + 0.5
	var v := 0.5 - local.y / sz.y
	if u < 0 or u > 1 or v < 0 or v > 1:
		return null
	return {"pos": Vector2(u * base_size.x, v * base_size.y), "dist": t}

func _push(ev: InputEvent) -> void:
	rig.get_tree().root.push_input(ev, true)

func hover(pos: Vector2) -> void:
	if pos == _hover_pos:
		return
	_hover_pos = pos
	var ev := InputEventMouseMotion.new()
	ev.position = pos
	ev.global_position = pos
	ev.button_mask = MOUSE_BUTTON_MASK_LEFT if _mouse_down else 0
	_push(ev)

func click(pos: Vector2, is_down: bool) -> void:
	hover(pos)
	_mouse_down = is_down
	var ev := InputEventMouseButton.new()
	ev.position = pos
	ev.global_position = pos
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.pressed = is_down
	ev.button_mask = MOUSE_BUTTON_MASK_LEFT if is_down else 0
	_push(ev)

func leave() -> void:
	if _hover_pos.x >= 0:
		hover(Vector2(-100, -100))
		_hover_pos = Vector2(-1, -1)
