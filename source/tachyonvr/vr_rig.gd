# The VR rig for one game scene: stereo XR camera (6-DOF head), two tracked hands, walking, smooth turn,
# the floating screen, fades, and the camera policy (free walk / follow the game's camera / table seat).
extends Node3D

var boot = null
var D = null
var scene: Node = null
var row = null                 # scenes-sheet row (or null for scenes the sheet doesn't know)
var vr := false
var view := false            # VR view (headset, or the flat check view)
var _tracked := false
var _t_ready := 0.0
var world_scale := 10.0
var origin: XROrigin3D = null
var cam: XRCamera3D = null
var left = null
var right = null
var ui = null
var game = null                # main-scene bridge (vr_game.gd)
var gestures = null
var fader: MeshInstance3D = null
var game_cam: Camera3D = null
var viewblocker: CanvasItem = null
var seat_pos := Vector3.ZERO
var seat_yaw_deg := -90.0
var policy := "free"
var _cam_players: Array = []   # [AnimationPlayer]
var _cam_anim_now := {}        # player -> anim name being tracked
var _cam_prev_pos := Vector3.ZERO
var _fade_t := 0.0
var _fade_hold := 0.0
var _last_us := 0
var _built_cols := false
var slide_hits := 0
var last_block := ""
var _placed_once := false
var _follow_logged := -10.0
var _head_ok = null          # last head position that was not inside a wall
var _col_queue: Array = []
var _col_count := 0
var _moving_cols: Array = []
var _hidden: Array = []
var _hint_label: Label3D = null
var _hint_until := 0.0
var _ready_done := false
var _accept_down := false
var _esc_down := false
var _title: Node3D = null        # the menu's own title logo, hidden and replaced by ours
var test = null
const WALK_LAYER := 1 << 19

func setup(b, sc: Node, r) -> void:
	boot = b
	D = b.D
	scene = sc
	row = r
	vr = b.vr_on
	view = vr or b.flat
	if row != null:
		world_scale = float(row["world_scale"])
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_priority = 1000

func _ready() -> void:
	if row != null and row["locomotion"]:
		_load_steps(D.ASSIST["footsteps"]["value"])
	_ear_2d()
	game_cam = scene.get_node_or_null(row["anchor_node"] if row else "Camera") as Camera3D
	origin = XROrigin3D.new()
	origin.name = "BuckshotVR Origin"
	origin.world_scale = world_scale
	add_child(origin)
	origin.top_level = true
	cam = XRCamera3D.new()
	cam.name = "BuckshotVR Head"
	cam.near = 0.02 * world_scale
	cam.far = 4000.0
	if game_cam:
		cam.environment = game_cam.environment
		cam.attributes = game_cam.attributes
		cam.cull_mask = game_cam.cull_mask
	origin.add_child(cam)
	if view:
		_setup_splatter()
		cam.current = true
	_find_seat()
	var Hand = load(boot.base + "/vr_hand.gd")
	left = Hand.new()
	add_child(left)
	left.setup(self, "left", vr)
	right = Hand.new()
	add_child(right)
	right.setup(self, "right", vr)
	_hand_path = OS.get_executable_path().get_base_dir().path_join("vr_hands.cfg")
	if not FileAccess.file_exists(_hand_path):
		var template := FileAccess.get_file_as_string(boot.base + "/vr_hands.example.cfg")
		if not template.is_empty():
			var out := FileAccess.open(_hand_path, FileAccess.WRITE)
			if out:
				out.store_string(template)
				out.close()
			else:
				boot.log_line("Cannot create " + _hand_path)
	_reload_hands()
	gestures = load(boot.base + "/vr_gestures.gd").new(self)
	_make_fader()
	_make_hint()
	if view:
		var UI = load(boot.base + "/vr_ui.gd")
		ui = UI.new()
		add_child(ui)
		ui.setup(self)
		ui.top_level = true
	if row != null:
		viewblocker = scene.get_node_or_null(row["viewblocker"]) as CanvasItem
		for p in row["hide_nodes"]:
			var n := scene.get_node_or_null(p)
			if n:
				_hidden.append(n)
	if game_cam and game_cam.has_method("get_selection"):
		game_cam.set_process(false)       # the game's mouse ray; the VR hands write its result instead
		game_cam.set("result", {})
	_scan_camera_players()
	if scene.has_node("standalone managers/interaction manager"):
		game = load(boot.base + "/vr_game.gd").new()
		game.name = "BuckshotVR Game Bridge"
		add_child(game)
		game.setup(self)
		_queue_walk_colliders()
	set_policy(row["default_camera_policy"] if row else "free", true)
	RenderingServer.frame_pre_draw.connect(_pre_draw)
	process_priority = 1000000      # after every game node: what the hands hold is placed last each frame
	_last_us = Time.get_ticks_usec()
	if boot.test_mode:
		test = load(boot.base + "/vr_test.gd").new()
		add_child(test)
		test.setup(self)
	if vr and boot.xr.has_signal("pose_recentered"):
		boot.xr.connect("pose_recentered", recenter)
	_setup_npr()
	boot.log_line("turn mode: smooth")
	_setup_menu()
	_t_ready = Time.get_ticks_msec() / 1000.0
	_ready_done = true
	boot.log_line("rig ready in '%s' (scale %.1f, policy %s, vr %s)" % [scene.name, world_scale, policy, vr])

# main-menu touches: disable the multiplayer button, and show your own logo instead of the game's
func _setup_menu() -> void:
	if scene.name != "menu":
		return
	for n in scene.find_children("*", "Control", true, false):
		if str(n.name).to_lower().contains("multiplayer"):
			if "disabled" in n:
				n.set("disabled", true)
			else:
				n.set("visible", false)
			boot.log_line("menu: multiplayer button disabled (%s)" % n.name)
	_title = scene.get_node_or_null("title") as Node3D
	if _title != null:
		var tex := _menu_logo()
		if tex != null:
			var sprite := Sprite3D.new()
			sprite.name = "BuckshotVR logo"
			sprite.texture = tex
			_title.get_parent().add_child(sprite)
			var ab: AABB = (_title as VisualInstance3D).global_transform * (_title as VisualInstance3D).get_aabb()
			var center := ab.get_center()
			sprite.global_position = center
			# behave like the menu buttons: follow the head's yaw but stay upright
			# (world-up billboard: no head tilt or roll)
			sprite.billboard = BaseMaterial3D.BILLBOARD_FIXED_Y
			# a little bigger than the title, keeping the logo's own aspect ratio
			var tw := float(tex.get_width())
			var th := float(tex.get_height())
			if tw > 0.0 and th > 0.0:
				sprite.pixel_size = float(max(ab.size.x, ab.size.z)) * 1.15 / float(max(tw, th))
			boot.log_line("menu: logo billboard-fixed-Y at %s" % center)

# load the mod's own logo PNG: ResourceLoader has no loader for a loose .png in an
# exported (PCK) build, so read the bytes and build the texture ourselves instead.
func _menu_logo() -> Texture2D:
	var img := Image.new()
	var b := FileAccess.get_file_as_bytes(boot.base + "/logo.png")
	if b.is_empty() or img.load_png_from_buffer(b) != OK:
		return null
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)

func _exit_tree() -> void:
	if RenderingServer.frame_pre_draw.is_connected(_pre_draw):
		RenderingServer.frame_pre_draw.disconnect(_pre_draw)
	if Engine.time_scale != 1.0 and game != null:
		Engine.time_scale = 1.0

# ---------- the game's look: its posterization filter, drawn in front of both eyes ----------
const NPR_SHADER := """
shader_type spatial;
render_mode unshaded, depth_test_disabled, depth_draw_never, cull_disabled, shadows_disabled;
uniform sampler2D screen_tex : hint_screen_texture, filter_nearest;
uniform vec3 levels = vec3(7.0);
uniform bool srgb = true;
void vertex() {
	POSITION = vec4(VERTEX.xy, 1.0, 1.0);      // the whole view of each eye
}
void fragment() {
	vec3 c = max(texture(screen_tex, SCREEN_UV).rgb, vec3(0.0));
	if (srgb) {
		c = pow(c, vec3(1.0 / 2.2));
	}
	c = floor(c * levels) / levels;
	if (srgb) {
		c = pow(c, vec3(2.2));
	}
	ALBEDO = c;
}
"""
var _npr: MeshInstance3D = null
var _npr_switch: CanvasItem = null
func _setup_npr() -> void:
	var cfg: Dictionary = boot.D.ASSIST["npr"]["value"]
	# Tachyon's Laboratory re-skins the game in an anime style (MMD characters and props): the game's flat
	# colour steps would posterize it, so the Umamusume version keeps the game's own smooth colours.
	if bool(cfg.get("tachyon_off", false)) and ResourceLoader.exists("res://tlab/core/mod.gd"):
		boot.log_line("look: posterization off (Tachyon's Laboratory: anime style)")
		return
	_npr_switch = scene.get_node_or_null(cfg["switch"]) as CanvasItem
	var src := scene.get_node_or_null(cfg["material"]) as CanvasItem
	if _npr_switch == null or src == null or not (src.material is ShaderMaterial):
		boot.log_line("look: no posterization in this room")
		return
	var sm := src.material as ShaderMaterial
	var lv := Vector3(7, 7, 7)
	for i in 3:
		var v = sm.get_shader_parameter(str(cfg["params"][i]))
		if v != null:
			lv[i] = float(v)
	var sh := Shader.new()
	sh.code = NPR_SHADER
	var mat := ShaderMaterial.new()
	mat.shader = sh
	mat.set_shader_parameter("levels", lv)
	mat.set_shader_parameter("srgb", bool(cfg["srgb"]))
	mat.render_priority = -128      # first of the see-through things: the floating screen and glows come after it
	var q := QuadMesh.new()
	q.size = Vector2(2, 2)
	_npr = MeshInstance3D.new()
	_npr.name = "BuckshotVR Look"
	_npr.mesh = q
	_npr.material_override = mat
	_npr.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_npr.custom_aabb = AABB(Vector3(-100000, -100000, -100000), Vector3(200000, 200000, 200000))      # never culled
	cam.add_child(_npr)
	_npr.position = Vector3(0, 0, -0.5)
	_npr.visible = _npr_switch.visible      # as the game set it (the mod hides the flat-screen copy from now on)
	boot.log_line("look: the game's posterization in the headset (%d/%d/%d steps)%s" % [lv.x, lv.y, lv.z, "" if _npr.visible else ", off in this room"])

# ---------- the flat speakers' own ear: a screen that never shrinks to nothing ----------
func _ear_2d() -> void:
	var root: Window = get_tree().root
	if root.get_node_or_null("BuckshotVR Ear2D") != null:
		return
	var cfg: Dictionary = boot.D.ASSIST["ear_2d"]["value"]
	var sz: Array = cfg["size"]
	var sv := SubViewport.new()
	sv.name = "BuckshotVR Ear2D"
	var win: Vector2 = root.get_visible_rect().size
	sv.size = Vector2i(win) if win.x >= 64 and win.y >= 64 else Vector2i(int(sz[0]), int(sz[1]))      # as loud as the game's own window made them
	sv.disable_3d = true
	sv.render_target_update_mode = SubViewport.UPDATE_DISABLED
	sv.world_2d = root.world_2d      # the game's own 2D world: its speakers are heard here
	sv.audio_listener_enable_2d = true
	root.audio_listener_enable_2d = false
	root.add_child.call_deferred(sv)
	# Optional tap on the main output (read by the sound watch). Off by default: on the 10 ms WASAPI
	# buffer a VR headset gets, every extra effect on the audio thread can cause an underrun (crackle).
	if bool(cfg.get("capture", true)):
		var has_tap := false
		for e in AudioServer.get_bus_effect_count(0):
			if AudioServer.get_bus_effect(0, e) is AudioEffectCapture:
				has_tap = true
		if not has_tap:
			var tap := AudioEffectCapture.new()
			tap.buffer_length = 0.2
			AudioServer.add_bus_effect(0, tap)
	# Godot 4.1's old limiter boosts and hard-clips (distortion); off unless a sheet turns it on.
	if bool(cfg.get("limiter", false)):
		var has_lim := false
		for e in AudioServer.get_bus_effect_count(0):
			if AudioServer.get_bus_effect(0, e) is AudioEffectLimiter:
				has_lim = true
		if not has_lim:
			var lim := AudioEffectLimiter.new()
			lim.threshold_db = -2.0
			lim.ceiling_db = -0.5
			AudioServer.add_bus_effect(0, lim)
	boot.log_line("sound: flat speakers heard from a %dx%d screen of their own (the game window was %s); main-output tap %s, limiter %s" % [sv.size.x, sv.size.y, root.get_visible_rect().size, "on" if bool(cfg.get("capture", true)) else "off", "on" if bool(cfg.get("limiter", false)) else "off"])

# ---------- helpers other modules use ----------
func head_xf() -> Transform3D:
	return cam.global_transform

func body_xf() -> Transform3D:
	var h := head_xf()
	var f := -h.basis.z
	f.y = 0
	if f.length() < 0.01:
		f = -h.basis.y
		f.y = 0
	return Transform3D(Basis.looking_at(f.normalized(), Vector3.UP), h.origin)

func seat_xf() -> Transform3D:
	return Transform3D(Basis(Vector3.UP, deg_to_rad(seat_yaw_deg)), seat_pos)

func seat_forward() -> Vector3:
	return -seat_xf().basis.z

func game_node(p: String) -> Node3D:
	return scene.get_node_or_null(p) as Node3D

func table_y() -> float:
	return game.table_y if game != null else -INF

func hint(text: String, secs := 3.0) -> void:
	if text == "" or not bool(D.ASSIST["hints"]["value"]):
		return
	_hint_label.text = text
	_hint_until = Time.get_ticks_msec() / 1000.0 + secs

func other(h) -> Variant:
	return left if h == right else right

func _find_seat() -> void:
	if game_cam:
		seat_pos = game_cam.global_position
		seat_yaw_deg = game_cam.global_rotation_degrees.y
	var cm := scene.get_node_or_null("standalone managers/camera manager")
	if cm and cm.get("socketArray") != null:
		for sock in cm.socketArray:
			if sock.socketName == "home":
				seat_pos = sock.pos
				seat_yaw_deg = sock.rot.y

# ---------- placement / policies ----------
# Put the player's head at p, facing yaw_deg (null keeps the current facing).
func place_head(p: Vector3, yaw_deg, fade := false) -> void:
	if fade:
		_fade_hold = 0.25
	var h := head_xf()
	if yaw_deg != null:
		var f := -h.basis.z
		f.y = 0
		var cur_yaw := atan2(-f.x, -f.z) if f.length() > 0.01 else 0.0
		var dy := deg_to_rad(float(yaw_deg)) - cur_yaw
		var o := origin.global_transform
		var pivot := h.origin
		o.origin = pivot + Basis(Vector3.UP, dy) * (o.origin - pivot)
		o.basis = Basis(Vector3.UP, dy) * o.basis
		origin.global_transform = o
	h = head_xf()
	origin.global_position += p - h.origin
	_head_ok = null
	if ui:
		ui.snap_to_head(head_xf())

func set_policy(p: String, initial := false, fade := false) -> void:
	if p == "keep":
		return
	if p == "follow_position":
		p = "follow"
	if p == "first":
		if _placed_once:
			return
		_placed_once = true
		p = "free"
	policy = p
	match p:
		"free":
			if game_cam:
				place_head(game_cam.global_position, game_cam.global_rotation_degrees.y, fade)
		"seat":
			place_head(seat_pos, seat_yaw_deg, fade)
		"follow":
			if game_cam:
				place_head(game_cam.global_position, game_cam.global_rotation_degrees.y, fade)
	if not initial:
		boot.log_line("camera policy -> %s" % p)

# XR reports the local head pose in the new units on the next tracking update.
# Keep the landing aligned through that update and the first camera animation key.
var _ending_camera: Camera3D
var _ending_frames := 0

func _start_ending(camera: Camera3D, scale: float) -> void:
	policy = "free"
	set_world_scale(scale)
	if ui:
		ui.show_results()
	_ending_camera = camera
	_results = scene.get_node_or_null("standalone managers/ending manager")
	_ending_frames = 3
	_fade_hold = 0.25
	_step_last = null
	_step_dist = 0.0

func _align_ending() -> void:
	if _ending_frames <= 0 or not is_instance_valid(_ending_camera):
		return
	place_head(_ending_camera.global_position, _ending_camera.global_rotation_degrees.y)
	_ending_frames -= 1
	if _ending_frames == 0:
		boot.log_line("ending: head %s, camera %s, scale %.2f" % [head_xf().origin, _ending_camera.global_position, world_scale])

func recenter() -> void:
	if is_instance_valid(_ending_camera):
		place_head(_ending_camera.global_position, _ending_camera.global_rotation_degrees.y, true)
		return
	match policy:
		"seat":
			place_head(seat_pos, seat_yaw_deg, true)
		_:
			place_head(head_xf().origin, null)

# the ending's car scene lives at about 1 unit to the metre, not the room's 11: shrink the rig to it there
func set_world_scale(scale: float) -> void:
	if is_equal_approx(scale, world_scale):
		return
	world_scale = scale
	for hand in [left, right]:
		if hand != null and hand.visual != null:
			hand.visual.set_world_scale(scale)
	if _hint_label:
		_hint_label.pixel_size = 0.0006 * scale
		_hint_label.position = Vector3(0, -0.18, -0.7) * scale
	if origin:
		origin.world_scale = scale
	if cam:
		cam.near = 0.02 * scale
	boot.log_line("world scale -> %.2f" % scale)

func _scan_camera_players() -> void:
	_cam_players.clear()
	for ap in scene.find_children("*", "AnimationPlayer", true, false):
		var hit := false
		for lib_name in ap.get_animation_library_list():
			var lib: AnimationLibrary = ap.get_animation_library(lib_name)
			for an in lib.get_animation_list():
				var a: Animation = lib.get_animation(an)
				for t in a.get_track_count():
					var path := str(a.track_get_path(t))
					if path.ends_with("Camera:position"):
						hit = true
						break
				if hit:
					break
			if hit:
				break
		if hit:
			_cam_players.append(ap)

func _phase_for(ap: AnimationPlayer, anim: String) -> Variant:
	var rel := str(scene.get_path_to(ap))
	var fallback = null
	for k in D.CAMERA_PHASES:
		var r = D.CAMERA_PHASES[k]
		if r["anim"] == anim and (r["player"] == "*" or r["player"] == rel):
			return r
		if r["anim"] == "*":
			fallback = r
	return fallback

# The Lab replaces the car with the original lounge at room scale. Use its
# camera as the initial viewpoint only, keeping XR tracking in control afterwards.
var _dawn := false
func _enter_dawn() -> bool:
	if _dawn:
		_align_ending()
		return true
	if not view or not scene.has_node("TLabDawn/TLabDawnCamera"):
		return false
	var dawn := scene.get_node("TLabDawn/TLabDawnCamera") as Camera3D
	dawn.get_parent().set_process(false)
	_dawn = true
	_start_ending(dawn, float(D.SCENES["main"]["world_scale"]))
	_align_ending()
	return true

func _watch_camera_players() -> void:
	for ap in _cam_players:
		if not is_instance_valid(ap):
			continue
		var now: String = ap.current_animation if ap.is_playing() else ""
		var was: String = _cam_anim_now.get(ap, "")
		if now == was:
			continue
		_cam_anim_now[ap] = now
		if now != "":
			boot.log_line("camera anim: %s" % now)
		if was != "":
			var r_end = _phase_for(ap, was)
			if r_end != null and now == "":
				set_policy(r_end["after"], false, bool(r_end["comfort_fade"]))
		if now != "":
			var r = _phase_for(ap, now)
			if r != null:
				if now == "camera loop car" and game_cam:
					_start_ending(game_cam, float(D.ASSIST["ending_scale"]["value"]))
				else:
					set_policy(r["policy"], false, bool(r["comfort_fade"]) and r["policy"] != policy)
	_align_ending()

# ---------- per frame ----------
var _hand_path := ""
var _hand_text := ""
var _next_hand_check := 0

func _reload_hands() -> void:
	var file := FileAccess.open(_hand_path, FileAccess.READ)
	if not file:
		return
	var content := file.get_as_text()
	if content == _hand_text or content.strip_edges().is_empty():
		return
	_hand_text = content
	var cfg := ConfigFile.new()
	if cfg.parse(content) != OK:
		boot.log_line("Invalid vr_hands.cfg, keeping previous calibration")
		return
	var values := {}
	for section in ["both", "left", "right"]:
		var numbers := PackedFloat32Array()
		for key in ["x_mm", "y_mm", "z_mm", "pitch_deg", "yaw_deg", "roll_deg"]:
			var v = cfg.get_value(section, key, "")
			if not (v is float or v is int) or not is_finite(float(v)) or absf(float(v)) > (300.0 if key.ends_with("_mm") else 360.0):
				boot.log_line("Invalid vr_hands.cfg [%s] %s, keeping previous calibration" % [section, key])
				return
			numbers.append(float(v))
		values[section] = [Vector3(numbers[0], numbers[1], numbers[2]), Vector3(numbers[3], numbers[4], numbers[5])]
	for hand in [left, right]:
		var extra = values[hand.side]
		hand.visual.set_trim(values.both[0] + extra[0], values.both[1] + extra[1])
	boot.log_line("Applied vr_hands.cfg")

func _process(_d: float) -> void:
	if not _ready_done:
		return
	var now_us := Time.get_ticks_usec()
	if now_us >= _next_hand_check:
		_next_hand_check = now_us + 500000
		_reload_hands()
	var dt: float = clamp((now_us - _last_us) / 1000000.0, 0.0, 0.1)   # real time, unaffected by game slow-mo
	_last_us = now_us
	var now_s := now_us / 1000000.0
	if not _tracked and (not vr or cam.position != Vector3.ZERO or now_s - _t_ready > 1.5):
		if vr and now_s - _t_ready > 0.15:
			_tracked = true
			set_policy(policy, true, true)
			boot.log_line("seated: head placed at the game camera (height corrected)")
		elif not vr:
			_tracked = true
	# the headset always sees through the VR head: if anything makes the game's own camera current,
	# take the view back (otherwise the game's camera moves would play in the headset)
	if view and get_viewport().get_camera_3d() != cam:
		var other_cam := get_viewport().get_camera_3d()
		boot.log_line("view taken back from %s" % [other_cam.get_path() if other_cam else "nothing"])
		cam.current = true
	left.poll(D.CONTROLS)
	right.poll(D.CONTROLS)
	left.track(now_s)
	right.track(now_s)
	if not _enter_dawn():
		_watch_camera_players()
	if policy == "follow" and game_cam:
		place_head(game_cam.global_position, null)      # carried along with the game's cutscene camera
		if now_s - _follow_logged > 2.0:
			_follow_logged = now_s
			boot.log_line("following the game camera at %s" % game_cam.global_position)
	_locomotion(dt)
	_keep_head_out_of_walls()
	_footsteps()
	_buttons()
	_build_colliders_step()
	if game:
		game.game_dt = _d      # this frame's game time (the game's speed applied)
		game.tick(dt, now_s)
		game.pin()      # after every game script and animation this frame (the rig processes last)
	_pointers()
	if ui:
		if row != null and row["ui_anchor"] != "" and scene.get_node_or_null(row["ui_anchor"]) is VisualInstance3D:
			ui.under_node(scene.get_node(row["ui_anchor"]), head_xf())
		else:
			ui.follow_head(head_xf(), dt)
	left.update_visual(dt)
	right.update_visual(dt)
	for n in _hidden:
		if is_instance_valid(n):
			_hide(n)
	if _title != null and is_instance_valid(_title) and _title.visible:
		_title.visible = false      # keep our logo's place: the game's boot sequence re-shows the title
	_update_fade(dt)
	_hint_label.visible = now_s < _hint_until
	if test:
		test.tick(dt, now_s)
	if boot.flat and not vr and ui and row != null and row["ui_anchor"] != "":
		var target: Vector3 = ui.global_position
		if (target - cam.global_position).length() > 0.01:
			cam.look_at(target, Vector3.UP)
	if boot.uiclick and scene.name == "menu" and ui and now_s - _t_ready > 11.0 and not has_meta("ui_clicked"):
		_ui_click_test(now_s)

func _hide(n: Node) -> void:
	if n is CanvasItem:
		(n as CanvasItem).visible = false
	else:
		for c in n.get_children():
			_hide(c)

# Keep the original material and fade animation as the game's writable source.
var _blood_source: MeshInstance3D
var _blood_overlay: MeshInstance3D

func _setup_splatter() -> void:
	_blood_source = scene.get_node_or_null("Camera/blood splatter plane") as MeshInstance3D
	if not _blood_source or not (_blood_source.material_override is BaseMaterial3D):
		return
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode unshaded, blend_add, depth_test_disabled, depth_draw_never, cull_disabled, shadows_disabled;
uniform sampler2D splatter : source_color;
uniform float opacity;
void vertex() { POSITION = vec4(VERTEX.xy, 0.0, 1.0); }
void fragment() {
	vec4 stain = texture(splatter, UV);
	ALBEDO = stain.rgb;
	ALPHA = stain.a * opacity;
}
"""
	if ResourceLoader.exists("res://tlab/core/mod.gd"):
		shader.code = shader.code.replace("blend_add", "blend_mix")
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.render_priority = 8  # beneath the comfort fade
	var quad := QuadMesh.new()
	quad.size = Vector2(2, 2)
	_blood_overlay = MeshInstance3D.new()
	_blood_overlay.mesh = quad
	_blood_overlay.material_override = mat
	_blood_overlay.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_blood_overlay.extra_cull_margin = 100.0
	_blood_overlay.visible = false
	cam.add_child(_blood_overlay)
	_blood_overlay.position.z = -1.0
	_blood_source.layers = 0

func _update_splatter() -> void:
	if not is_instance_valid(_blood_overlay):
		return
	_blood_overlay.visible = is_instance_valid(_blood_source) and _blood_source.is_visible_in_tree() and _blood_source.transparency < 1.0
	if _blood_overlay.visible:
		var mat := _blood_overlay.material_override as ShaderMaterial
		mat.set_shader_parameter("splatter", (_blood_source.material_override as BaseMaterial3D).albedo_texture)
		var tint := (_blood_source.material_override as BaseMaterial3D).albedo_color
		mat.set_shader_parameter("opacity", tint.a * (1.0 - _blood_source.transparency))

func _pre_draw() -> void:
	_update_splatter()
	if game and is_instance_valid(game):
		game.pin()

var _results = null
var _continue_pending := false
var _leaving_results := false

# The game starts the prompt animation 0.8 seconds before accepting input.
# Remember a fresh press during that interval, never a held control or touch.
func _results_prompt() -> bool:
	return is_instance_valid(_results) and not _leaving_results and _results.isActive and (
		_results.waitingForInput or _results.animator_anykey.current_animation == "flicker")

func _input(event: InputEvent) -> void:
	if not (event is InputEventKey or event is InputEventJoypadButton or event is InputEventMouseButton):
		return
	if event.is_pressed() and not event.is_echo() and _results_prompt():
		_continue_pending = true
		get_viewport().set_input_as_handled()

func _buttons() -> void:
	if _results_prompt():
		if left.continue_pressed() or right.continue_pressed():
			_continue_pending = true
		if _continue_pending and _results.waitingForInput:
			_leaving_results = true
			_results.waitingForInput = false
			_results.ExitGame()
		return
	if left.pressed("recenter"):
		recenter()
	var acc: bool = right.down("accept")
	if acc != _accept_down:
		_accept_down = acc
		_key(KEY_ENTER, acc)
	var esc: bool = left.down("pause")
	if esc != _esc_down:
		_esc_down = esc
		_key(KEY_ESCAPE, esc)

func _key(code: Key, is_down: bool) -> void:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.physical_keycode = code
	ev.pressed = is_down
	Input.parse_input_event(ev)

func _locomotion(dt: float) -> void:
	# Continuous yaw around the headset, with a rescaled dead zone.
	var x: float = right.stick().x
	var dead: float = D.CONTROLS["turn"]["threshold"]
	if absf(x) > dead:
		var amount := signf(x) * clampf((absf(x) - dead) / (1.0 - dead), 0.0, 1.0)
		var pivot := head_xf().origin
		var o := origin.global_transform
		var yaw := Basis(Vector3.UP, deg_to_rad(-float(D.ASSIST["turn_speed"]["value"]) * amount * dt))
		o.origin = pivot + yaw * (o.origin - pivot)
		o.basis = yaw * o.basis
		origin.global_transform = o
	# walking (left stick)
	if row == null or not row["locomotion"]:
		return
	var m: Vector2 = left.stick()
	if m.length() < D.CONTROLS["move"]["threshold"]:
		return
	var b := body_xf().basis
	var dir := (b.x * m.x + (-b.z) * m.y)
	dir.y = 0
	var speed := 1.5 * world_scale
	var delta := dir * speed * dt
	delta = _slide(delta)
	origin.global_position += delta

# Load loose MP3 files once per walking scene, without Godot import metadata.
var _step_players: Array[AudioStreamPlayer] = []
var _step_order := []
var _step_previous := -1
var _step_dist := 0.0
var _step_last = null

func _load_steps(f: Dictionary) -> void:
	for filename in f["files"]:
		var path: String = boot.base.path_join(filename)
		var clip := AudioStreamMP3.new()
		clip.data = FileAccess.get_file_as_bytes(path)
		if clip.get_length() <= 0.0:
			boot.log_line("Cannot load step " + path)
			continue
		var player := AudioStreamPlayer.new()
		player.stream = clip
		player.volume_db = float(f["volume_db"])
		if AudioServer.get_bus_index("interactions") >= 0:
			player.bus = "interactions"
		add_child(player)
		_step_players.append(player)

func _play_step() -> void:
	if _step_order.is_empty():
		_step_order = range(_step_players.size())
		_step_order.shuffle()
		if _step_order.size() > 1 and _step_order.back() == _step_previous:
			_step_order.push_front(_step_order.pop_back())
	_step_previous = _step_order.pop_back()
	_step_players[_step_previous].play()

func _footsteps() -> void:
	if row == null or not row["locomotion"] or _step_players.is_empty():
		return
	var f: Dictionary = D.ASSIST["footsteps"]["value"]
	var h: Vector3 = head_xf().origin
	h.y = 0
	if _step_last == null or _fade_hold > 0.0:
		_step_last = h
		return
	var moved: float = (h - _step_last).length() / world_scale
	_step_last = h
	if moved > 0.5:       # a placement, not a step
		return
	_step_dist += moved
	if _step_dist >= float(f["stride_m"]):
		_step_dist = 0.0
		_play_step()

# Walls stop you: a step is taken only if your body (two spheres, chest and head height) would not end
# up inside a wall, door or furniture; otherwise you slide along it (each axis tried on its own).
func _blocked_at(head: Vector3) -> bool:
	var space := get_world_3d().direct_space_state
	var shape := SphereShape3D.new()
	shape.radius = 0.15 * world_scale
	for drop in [0.15, 0.6]:
		var q := PhysicsShapeQueryParameters3D.new()
		q.shape = shape
		q.collision_mask = WALK_LAYER
		q.transform = Transform3D(Basis.IDENTITY, head - Vector3(0, drop * world_scale, 0))
		var hits := space.intersect_shape(q, 1)
		if not hits.is_empty():
			last_block = str(hits[0]["collider"].get_meta("src", "?"))
			return true
	return false

func _slide(delta: Vector3) -> Vector3:
	if delta.length() < 0.00001 or not _built_cols:
		return delta
	var head := head_xf().origin
	if _blocked_at(head):
		return delta     # already inside something (e.g. stood up into it): let the player get out
	if not _blocked_at(head + delta):
		return delta
	slide_hits += 1
	for axis in [Vector3(delta.x, 0, 0), Vector3(0, 0, delta.z)]:
		if axis.length() > 0.00001 and not _blocked_at(head + axis):
			return axis
	return Vector3.ZERO

# Your head (walking with the stick, or in real life) can't pass through walls: if it went through one
# since last frame, the world is moved back so you stay on the right side.
func _keep_head_out_of_walls() -> void:
	if row == null or not row["locomotion"] or not _built_cols:
		return
	var h: Vector3 = head_xf().origin
	if _head_ok == null:
		_head_ok = h
		return
	if _blocked_at(h) and not _blocked_at(_head_ok):
		# you leaned or walked (in real life) into a wall: the world moves back so you stay outside it
		var back: Vector3 = _head_ok - h
		back.y = 0
		origin.global_position += back
	else:
		_head_ok = h

# Static collision for walls, floors, furniture and doors, only on the mod's own layer (the game never sees it).
func _queue_walk_colliders() -> void:
	var skip := ["tabletop parent", "dealer model parent", "dealer hands main1", "player item interaction parent", "Camera", "BuckshotVR Rig"]
	for mi in scene.find_children("*", "MeshInstance3D", true, false):
		var p := str(scene.get_path_to(mi))
		var bad := false
		for s in skip:
			if p.begins_with(s):
				bad = true
		# hidden things (the game's leg before a kick, selection markers) never block you
		if bad or mi.mesh == null or not mi.is_visible_in_tree() or p.contains("player leg") or p.contains("bracket"):
			continue
		var ab: AABB = mi.global_transform * mi.get_aabb()
		if max(ab.size.x, max(ab.size.y, ab.size.z)) >= 0.3 * world_scale:
			_col_queue.append(mi)

func _build_colliders_step() -> void:
	var n := 0
	while _col_queue.size() > 0 and n < 12:
		var mi: MeshInstance3D = _col_queue.pop_back()
		n += 1
		if not is_instance_valid(mi):
			continue
		# The game's meshes are often scaled (even mirrored), which physics shapes don't handle, so the
		# triangles are baked into world space and the body itself is never scaled.
		var faces: PackedVector3Array = mi.mesh.get_faces()
		if faces.is_empty():
			continue
		var xf: Transform3D = mi.global_transform
		for k in faces.size():
			faces[k] = xf * faces[k]
		var shape := ConcavePolygonShape3D.new()
		shape.backface_collision = true
		shape.set_faces(faces)
		var body := StaticBody3D.new()
		body.name = "buckshotvr walk collision"
		body.set_meta("src", str(scene.get_path_to(mi)))
		body.collision_layer = WALK_LAYER
		body.collision_mask = 0
		var cs := CollisionShape3D.new()
		cs.shape = shape
		body.add_child(cs)
		add_child(body)
		body.top_level = true
		body.global_transform = Transform3D.IDENTITY
		if str(scene.get_path_to(mi)).contains("door"):
			_moving_cols.append([mi, body, xf])     # doors swing open: the body follows them
		_col_count += 1
	if _col_queue.is_empty() and not _built_cols and game != null:
		_built_cols = true
		boot.log_line("walk collision ready (%d pieces)" % _col_count)
	for e in _moving_cols:
		if is_instance_valid(e[0]):
			var now_xf: Transform3D = e[0].global_transform
			e[1].global_transform = now_xf * (e[2] as Transform3D).affine_inverse()

# ---------- pointers: laser + poke for the game's clickable things and the floating screen ----------
func _pointers() -> void:
	var busy_l: bool = left.holding != null
	var busy_r: bool = right.holding != null
	var any_ui := false
	var lasers_on: bool = row != null and bool(row["lasers"]) and (game == null or game.lasers_allowed())
	for h in [right, left]:
		if not lasers_on or h.fist_active or (h == left and busy_l) or (h == right and busy_r):
			h.show_laser(false, 0)
			continue
		var r: Array = h.ray()
		var ui_hit = ui.hit(r[0], r[1]) if ui else null
		var game_hit = game.laser_target(r[0], r[1]) if game else null
		if ui_hit != null and (game_hit == null or ui_hit["dist"] < game_hit["dist"]):
			if not any_ui:
				any_ui = true
				if game:
					game.clear_ray()
				ui.hover(ui_hit["pos"])
				if h.pressed(h.trigger_id()):
					ui.click(ui_hit["pos"], true)
					h.haptic(0.2)
				elif h.released(h.trigger_id()):
					ui.click(ui_hit["pos"], false)
			h.show_laser(true, ui_hit["dist"])
		elif game_hit != null:
			h.show_laser(true, game_hit["dist"])
			if h.pressed(h.trigger_id()):
				game.click(game_hit, h)
		else:
			h.show_laser(false, 0)
	if ui and not any_ui:
		ui.leave()

# flat check: point the right hand at START on the floating screen and pull the trigger
func _ui_click_test(now_s: float) -> void:
	var mm := scene.get_node_or_null("standalone managers/menu manager")
	if mm == null:
		return
	var btn: Control = mm.buttons[0].get_parent()
	var c: Vector2 = btn.get_global_rect().get_center()
	var q: MeshInstance3D = ui.quad
	var sz: Vector2 = (q.mesh as QuadMesh).size
	var p3: Vector3 = q.global_transform * Vector3((c.x / ui.base_size.x - 0.5) * sz.x, (0.5 - c.y / ui.base_size.y) * sz.y, 0)
	var from := head_xf().origin + Vector3(0, -0.3 * world_scale, 0)
	var xf := Transform3D(Basis.looking_at(p3 - from, Vector3.UP), from)
	right.grip_node.global_transform = xf
	right.aim_node.global_transform = xf
	if not has_meta("ui_aim"):
		set_meta("ui_aim", now_s)
		boot.log_line("uiclick: aiming at START %s (screen %s)" % [p3, c])
	elif now_s - float(get_meta("ui_aim")) > 1.0 and not right.test_inputs.has("trigger"):
		right.test_inputs["trigger"] = 1.0
	elif now_s - float(get_meta("ui_aim")) > 1.3:
		right.test_inputs.erase("trigger")
		set_meta("ui_clicked", true)
		boot.log_line("uiclick: clicked")

# ---------- fades ----------
func _make_fader() -> void:
	fader = MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 0.15 * world_scale
	sm.height = 0.3 * world_scale
	sm.flip_faces = true
	fader.mesh = sm
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_color = Color(0, 0, 0, 0)
	m.no_depth_test = true
	m.render_priority = 9
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	fader.material_override = m
	fader.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	cam.add_child(fader)

func _update_fade(dt: float) -> void:
	var a := 0.0
	if viewblocker and is_instance_valid(viewblocker) and viewblocker.is_visible_in_tree():
		var c: Color = viewblocker.get("color") if viewblocker.get("color") != null else Color.BLACK
		a = c.a * viewblocker.modulate.a * viewblocker.self_modulate.a
	if _fade_hold > 0:
		_fade_hold -= dt
		_fade_t = 1.0
	else:
		_fade_t = max(_fade_t - dt * 4.0, 0.0)
	a = max(a, _fade_t)
	var m: StandardMaterial3D = fader.material_override
	m.albedo_color = Color(0, 0, 0, clamp(a, 0.0, 1.0))
	fader.visible = a > 0.001

func _make_hint() -> void:
	_hint_label = Label3D.new()
	_hint_label.pixel_size = 0.0006 * world_scale
	_hint_label.font_size = 28
	_hint_label.outline_size = 8
	_hint_label.no_depth_test = true
	_hint_label.render_priority = 11
	_hint_label.position = Vector3(0, -0.18 * world_scale, -0.7 * world_scale)
	_hint_label.visible = false
	var f = load("res://fonts/fake receipt.otf")
	if f:
		_hint_label.font = f
	cam.add_child(_hint_label)
