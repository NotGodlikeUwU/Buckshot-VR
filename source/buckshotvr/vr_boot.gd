# BuckshotVR - Buckshot Roulette VR. Autoload added by override.cfg next to the game's exe.
# Turns on Godot's built-in OpenXR stereo rendering and attaches the VR rig to every scene.
# The player's hands are the bundled rigged hand model (hands/); nothing of the game's own content is shipped.
extends Node

const VERSION := "1.0"

var base := ""
var D = null
var xr: XRInterface = null
var vr_on := false
var test_mode := false
var flat := false        # --buckshotvr-flat: the VR view (floating screen, hands) on the desktop, no headset
var uiclick := false     # --buckshotvr-uiclick: in flat view, the right hand points at START and clicks it
var rig: Node = null
var _scene: Node = null
var _log: FileAccess = null
var _t0 := 0

func _ready() -> void:
	# override.cfg names the mod twice (Steam starts the game from its install folder, Melty from the exe's
	# folder); only one path exists, but never run twice.
	if Engine.has_meta("buckshotvr"):
		queue_free()
		return
	Engine.set_meta("buckshotvr", self)
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_priority = -1000
	_t0 = Time.get_ticks_msec()
	base = (get_script() as Script).resource_path.get_base_dir()
	if FileAccess.file_exists("user://buckshotvr.log"):
		DirAccess.rename_absolute(ProjectSettings.globalize_path("user://buckshotvr.log"), ProjectSettings.globalize_path("user://buckshotvr.prev.log"))
	_log = FileAccess.open("user://buckshotvr.log", FileAccess.WRITE)
	# The rig draws logo.png directly. External title packs can break menu reloads.
	D = load(base + "/vr_data.gd")
	uiclick = OS.get_cmdline_user_args().has("--buckshotvr-uiclick")
	flat = uiclick or OS.get_cmdline_user_args().has("--buckshotvr-flat")
	test_mode = flat or OS.get_cmdline_user_args().has("--buckshotvr-test") or load(base + "/vr_test.gd").active()
	xr = XRServer.find_interface("OpenXR")
	vr_on = xr != null and xr.is_initialized()
	log_line("BuckshotVR %s loaded from %s (Godot %s)" % [VERSION, base, Engine.get_version_info().string])
	_audio_setup()
	if vr_on:
		log_line("OpenXR running: %s" % [_runtime_name()])
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
		# render fewer pixels per eye (Virtual Desktop upscales) — the main fps lever in VR
		var mult: float = 0.85
		var env := OS.get_environment("BUCKSHOTVR_RENDER_SCALE")
		if env != "":
			mult = float(env)
		mult = clampf(mult, 0.5, 1.5)
		xr.set("render_target_size_multiplier", mult)
		log_line("render scale %.2f (set BUCKSHOTVR_RENDER_SCALE to change)" % mult)
		get_viewport().use_xr = true
		# The game's 2D screen is drawn on a floating VR screen instead (see vr_ui.gd).
		get_viewport().canvas_cull_mask = 0
	elif flat:
		get_viewport().canvas_cull_mask = 0
		log_line("flat VR view (no headset): screen and hands shown on the desktop")
	else:
		log_line("OpenXR not running (no headset/runtime found): the game stays flat%s" % [" - test mode drives the VR rig" if test_mode else ""])

func _runtime_name() -> String:
	if xr and xr.has_method("get_system_info"):
		var info = xr.get_system_info()
		return str(info)
	return "OpenXR"

# The sound output: say what the driver really chose (the mix rate and the real latency, not the
# requested one) and let a user pick a device in buckshotvr_settings.cfg:
#   [audio]
#   device="Speakers"
# The exact names are in the "audio: ... devices [...]" log line. Some VR/USB audio devices crackle
# with Godot 4.1's WASAPI buffer (fixed in 4.3); a different device (or SteamVR audio mirroring to the
# desktop) is the workaround. SteamVR switches the Windows default to the headset as it starts, so the
# device is applied again a few seconds later (see _process).
func _audio_setup() -> void:
	var cfg := ConfigFile.new()
	var loaded := cfg.load("user://buckshotvr_settings.cfg") == OK
	var want := str(cfg.get_value("audio", "device", "Default")) if loaded else "Default"
	if not loaded or not cfg.has_section_key("audio", "device") or cfg.get_value("vr", "turn_mode", "") != "smooth":
		cfg.set_value("audio", "device", want)
		cfg.set_value("vr", "turn_mode", "smooth")
		cfg.save("user://buckshotvr_settings.cfg")
	var devs: PackedStringArray = AudioServer.get_output_device_list()
	if want != "" and want != "Default" and want != AudioServer.output_device:
		if not devs.has(want):
			# A piece of the name is enough ("Steam Streaming", "HyperX", ...). Prefer a real playback
			# device over the microphone/loopback entries Windows also lists under the same stem.
			var best := ""
			var needle := want.to_lower()
			for d in devs:
				var dl := str(d).to_lower()
				if dl.contains(needle) and not (dl.contains("microphone") or dl.contains("mic") or dl.contains("input")):
					best = str(d)
					break
			if best == "":
				for d in devs:
					if str(d).to_lower().contains(needle):
						best = str(d)
						break
			want = best
		if want != "" and devs.has(want) and want != AudioServer.output_device:
			log_line("audio: output -> '%s'" % want)
			AudioServer.output_device = want      # the setter reopens the driver; the next log line shows the result
	var fx := PackedStringArray()
	for b in AudioServer.bus_count:
		for e in AudioServer.get_bus_effect_count(b):
			var effect := AudioServer.get_bus_effect(b, e)
			fx.append("%s/%s%s" % [AudioServer.get_bus_name(b), effect.get_class(), "" if AudioServer.is_bus_effect_enabled(b, e) else " (off)"])
	log_line("audio: mix %.0f Hz, output '%s', latency %.1f ms, devices [%s]; effects [%s]" % [
		AudioServer.get_mix_rate(), AudioServer.output_device, AudioServer.get_output_latency() * 1000.0,
		", ".join(devs), ", ".join(fx)])
	if AudioServer.get_output_latency() > 0.0 and AudioServer.get_output_latency() < 0.02:
		log_line("audio: the device only gives a %.1f ms WASAPI buffer; Godot 4.1 can crackle on those - if it does, pick another output device in buckshotvr_settings.cfg (see README)" % (AudioServer.get_output_latency() * 1000.0))

var _flush_at := 0
func log_line(s: String) -> void:
	var line := "[%7.2f] %s" % [(Time.get_ticks_msec() - _t0) / 1000.0, s]
	print("BuckshotVR ", line)
	if _log:
		_log.store_line(line)
		var now := Time.get_ticks_msec()
		if now >= _flush_at:
			_log.flush()
			_flush_at = now + 2000

var clips = null
var _audio_recheck := -1.0
func _process(delta: float) -> void:
	if not (vr_on or test_mode):
		return
	# SteamVR switches the Windows default to the headset as the session starts; apply the chosen
	# device again after that switch, in case the first bind went to the old default.
	if _audio_recheck < 0.0:
		_audio_recheck = 0.0
	elif _audio_recheck < 3.0:
		_audio_recheck += delta
		if _audio_recheck >= 3.0:
			_audio_setup()
	if clips == null:
		clips = load(base + "/vr_clips.gd").new()
		add_child(clips)
	var cur := get_tree().current_scene
	if cur != _scene:
		_scene = cur
		if cur != null:
			_attach(cur)

func _attach(scene: Node) -> void:
	var row = null
	for k in D.SCENES:
		if D.SCENES[k]["scene_name"] == scene.name:
			row = D.SCENES[k]
	log_line("scene '%s' (%s)" % [scene.name, "known" if row != null else "generic"])
	var Rig = load(base + "/vr_rig.gd")
	rig = Rig.new()
	rig.name = "BuckshotVR Rig"
	rig.setup(self, scene, row)
	scene.add_child(rig)
