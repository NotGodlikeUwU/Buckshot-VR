# Decode the phone loop once per session on a private,
# silent bus. Only game streams go to this bus. Remove it immediately afterwards.
extends Node

var clips := {}
var _queue := []
var _player: AudioStreamPlayer
var _record: AudioEffectRecord
var _bus := ""
var _time := 0.0

func request(key: String, source: AudioStream, start: float, length: float) -> void:
	if not source or clips.has(key) or source.get_length() < start + length:
		return
	clips[key] = null
	_queue.append([key, source, start, length])
	if _queue.size() == 1:
		_start()

func _start() -> void:
	if _bus.is_empty():
		_bus = "VR clip " + str(get_instance_id())
		var index := AudioServer.bus_count
		AudioServer.add_bus()
		AudioServer.set_bus_name(index, _bus)
		AudioServer.set_bus_volume_db(index, -100.0)
		_record = AudioEffectRecord.new()
		_record.format = AudioStreamWAV.FORMAT_16_BITS
		AudioServer.add_bus_effect(index, _record)
		_player = AudioStreamPlayer.new()
		add_child(_player)
		_player.bus = _bus
	_time = 0.0
	_player.stream = _queue[0][1]
	_record.set_recording_active(true)
	_player.play(_queue[0][2])
	set_process(true)

func _process(dt: float) -> void:
	if _queue.is_empty():
		set_process(false)
		return
	_time += dt
	var job: Array = _queue[0]
	if _time < float(job[3]) + 0.35 and _player.playing and _player.get_playback_position() < float(job[2]) + float(job[3]):
		return
	_player.stop()
	_record.set_recording_active(false)
	var wav := _record.get_recording()
	if wav and wav.get_length() >= float(job[3]) * 0.90:
		if job[0] == "phone":
			# Cut inside the glitch before the crack. A short crossfade smooths the seam.
			wav = _loop(wav)
		clips[job[0]] = wav
	_queue.pop_front()
	if _queue.is_empty():
		_close()
	else:
		_start()

func _loop(wav: AudioStreamWAV) -> AudioStreamWAV:
	var width := 4 if wav.stereo else 2
	var data := wav.data.slice(int(wav.mix_rate * 0.08) * width, int(wav.mix_rate * 0.49) * width)
	var fade := int(wav.mix_rate * 0.008) * width
	var end := data.size() - fade
	if end <= fade:
		return null
	for i in range(0, fade, 2):
		var v := lerpf(data.decode_s16(end + i), data.decode_s16(i), float(i) / fade)
		data.encode_s16(end + i, int(v))
	wav.data = data
	wav.loop_begin = int(fade / width)
	wav.loop_end = int(data.size() / width)
	wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
	return wav

func _close() -> void:
	set_process(false)
	if _bus.is_empty():
		return
	if _record.is_recording_active():
		_record.set_recording_active(false)
	if is_instance_valid(_player):
		_player.stop()
		_player.queue_free()
	var index := AudioServer.get_bus_index(_bus)
	if index > 0:
		AudioServer.remove_bus(index)
	_bus = ""
	_record = null

func _exit_tree() -> void:
	_close()
