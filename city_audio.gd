extends Node

## Hafif Prosedürel Eskişehir Şehir Sesleri & Ambiyans Yöneticisi
## Harici .wav/.mp3 dosyası gerektirmez; açılışta bellek içinde düşük boyutlu AudioStreamWAV sentezler:
## - Yürüme / koşma adım sesleri (hıza uyumlu)
## - Porsuk Çayı su şırıltısı ve kar/yağmur rüzgar uğultusu (looping ambiyans)
## - Yaklaşan Estram tramvay çanı ("ding-ding")
## - Sarılma / öpüşme / kucaklama / hayvan sevme / salep alma yumuşak etkileşim tınısı

const SAMPLE_RATE := 22050

@onready var _player: Node3D = get_node_or_null("../Player") as Node3D
@onready var _city_gen: Node = get_node_or_null("../CityGenerator")

var _muted: bool = false
var _weather_active: bool = false

var _step_player: AudioStreamPlayer
var _ambient_player: AudioStreamPlayer
var _bell_player: AudioStreamPlayer
var _chime_player: AudioStreamPlayer

var _step_accum: float = 0.0
var _bell_cooldown: float = 0.0
var _porsuk_pts: PackedVector2Array = PackedVector2Array()
var _rng_seed: int = 92626


func _ready() -> void:
	_step_player = AudioStreamPlayer.new()
	_step_player.stream = _synth_footstep()
	_step_player.volume_db = -14.0
	add_child(_step_player)

	_ambient_player = AudioStreamPlayer.new()
	_ambient_player.stream = _synth_ambient_loop()
	_ambient_player.volume_db = -42.0
	add_child(_ambient_player)
	_ambient_player.play()

	_bell_player = AudioStreamPlayer.new()
	_bell_player.stream = _synth_tram_bell()
	_bell_player.volume_db = -12.0
	add_child(_bell_player)

	_chime_player = AudioStreamPlayer.new()
	_chime_player.stream = _synth_interaction_chime()
	_chime_player.volume_db = -11.0
	add_child(_chime_player)

	if _city_gen != null:
		if _city_gen.has_signal("city_data_ready"):
			_city_gen.connect("city_data_ready", _on_city_data_ready)
		if _city_gen.has_method("get_map_data"):
			var existing: Dictionary = _city_gen.call("get_map_data")
			if not existing.is_empty():
				_on_city_data_ready(existing)


func _on_city_data_ready(data: Dictionary) -> void:
	_porsuk_pts = data.get("porsuk_centerline", PackedVector2Array())


func set_weather_active(active: bool) -> void:
	_weather_active = active


func is_muted() -> bool:
	return _muted


func toggle_mute() -> void:
	_muted = not _muted
	if _muted:
		_ambient_player.volume_db = -80.0
		_step_player.stop()
		_bell_player.stop()
		_chime_player.stop()


func play_interaction_chime() -> void:
	if _muted or _chime_player == null:
		return
	_chime_player.pitch_scale = 0.96 + float(_next_rand() % 10) * 0.01
	_chime_player.play()


func _process(delta: float) -> void:
	if _muted or _player == null:
		return

	if _bell_cooldown > 0.0:
		_bell_cooldown -= delta

	# 1) Adım sesleri (yaya yürürken / koşarken)
	var driving: bool = bool(_player.get("is_driving"))
	if not driving and _player is CharacterBody3D:
		var cb := _player as CharacterBody3D
		var h_speed := Vector2(cb.velocity.x, cb.velocity.z).length()
		if h_speed > 0.8 and cb.is_on_floor():
			var step_interval := clampf(2.4 / maxf(h_speed, 1.0), 0.24, 0.52)
			_step_accum += delta
			if _step_accum >= step_interval:
				_step_accum = 0.0
				_step_player.pitch_scale = 0.90 + float(_next_rand() % 20) * 0.01
				_step_player.volume_db = -12.0 if h_speed > 9.5 else -16.0
				_step_player.play()
		else:
			_step_accum = 0.2

	# 2) Porsuk su şırıltısı + kar/yağmur rüzgar ambiyansı
	var p_xz := Vector2(_player.global_position.x, _player.global_position.z)
	var min_water_sq := INF
	for i in range(0, _porsuk_pts.size(), 3):
		var d_sq := p_xz.distance_squared_to(_porsuk_pts[i])
		if d_sq < min_water_sq:
			min_water_sq = d_sq

	var water_factor := clampf(1.0 - sqrt(min_water_sq) / 48.0, 0.0, 1.0) if min_water_sq < INF else 0.0
	var weather_factor := 0.55 if _weather_active else 0.0
	var amb_level := maxf(water_factor * 0.85, weather_factor)
	var target_db := lerpf(-48.0, -17.0, amb_level)
	_ambient_player.volume_db = lerpf(_ambient_player.volume_db, target_db, minf(1.0, 4.0 * delta))

	# 3) Yaklaşan Estram tramvayı "ding-ding" çanı
	if _bell_cooldown <= 0.0 and _city_gen != null:
		var tram_root := _city_gen.get_node_or_null("HareketliEstram")
		if tram_root != null:
			for ch in tram_root.get_children():
				if ch is Node3D:
					var td := (ch as Node3D).global_position.distance_squared_to(_player.global_position)
					if td < 18.0 * 18.0:
						_bell_player.play()
						_bell_cooldown = 11.0
						break


func _next_rand() -> int:
	_rng_seed = (_rng_seed * 1103515245 + 12345) & 0x7fffffff
	return _rng_seed


func _rand_float() -> float:
	return (float(_next_rand() % 20001) / 10000.0) - 1.0


func _make_wav(samples: PackedFloat32Array, loop: bool) -> AudioStreamWAV:
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = SAMPLE_RATE
	wav.stereo = false
	wav.loop_mode = AudioStreamWAV.LOOP_FORWARD if loop else AudioStreamWAV.LOOP_DISABLED
	wav.loop_end = samples.size()

	var bytes := PackedByteArray()
	bytes.resize(samples.size() * 2)
	for i in range(samples.size()):
		var v := clampi(int(samples[i] * 32767.0), -32768, 32767)
		bytes[i * 2] = v & 0xFF
		bytes[i * 2 + 1] = (v >> 8) & 0xFF
	wav.data = bytes
	return wav


func _synth_footstep() -> AudioStreamWAV:
	var count := int(SAMPLE_RATE * 0.085)
	var buf := PackedFloat32Array()
	buf.resize(count)
	var lp := 0.0
	for i in range(count):
		var t := float(i) / float(SAMPLE_RATE)
		var env := exp(-t * 42.0)
		var thump := sin(TAU * 115.0 * t) * 0.55
		var n := _rand_float()
		lp = lp * 0.72 + n * 0.28
		buf[i] = clampf((thump + lp * 0.65) * env * 0.65, -0.95, 0.95)
	return _make_wav(buf, false)


func _synth_ambient_loop() -> AudioStreamWAV:
	var count := int(SAMPLE_RATE * 2.0)
	var buf := PackedFloat32Array()
	buf.resize(count)
	var b0 := 0.0
	var b1 := 0.0
	for i in range(count):
		var n := _rand_float()
		b0 = b0 * 0.92 + n * 0.08
		b1 = b1 * 0.96 + b0 * 0.04
		var swell := 0.85 + 0.15 * sin(TAU * float(i) / float(count))
		buf[i] = clampf(b1 * 2.6 * swell, -0.7, 0.7)
	# Pürüzsüz döngü baş-son geçişi
	var fade := 600
	for i in range(fade):
		var w := float(i) / float(fade)
		buf[i] = lerpf(buf[count - fade + i], buf[i], w)
	return _make_wav(buf, true)


func _synth_tram_bell() -> AudioStreamWAV:
	var count := int(SAMPLE_RATE * 0.75)
	var buf := PackedFloat32Array()
	buf.resize(count)
	for i in range(count):
		var t := float(i) / float(SAMPLE_RATE)
		var s := 0.0
		# İlk "ding"
		var e1 := exp(-t * 8.5)
		s += (sin(TAU * 1046.5 * t) * 0.6 + sin(TAU * 2093.0 * t) * 0.25) * e1
		# İkinci "ding" (0.24 sn sonra)
		if t >= 0.24:
			var t2 := t - 0.24
			var e2 := exp(-t2 * 7.5)
			s += (sin(TAU * 1046.5 * t2) * 0.65 + sin(TAU * 2093.0 * t2) * 0.25) * e2
		buf[i] = clampf(s * 0.48, -0.95, 0.95)
	return _make_wav(buf, false)


func _synth_interaction_chime() -> AudioStreamWAV:
	var count := int(SAMPLE_RATE * 0.55)
	var buf := PackedFloat32Array()
	buf.resize(count)
	for i in range(count):
		var t := float(i) / float(SAMPLE_RATE)
		var s := sin(TAU * 523.25 * t) * exp(-t * 7.0) * 0.45
		if t >= 0.11:
			var t2 := t - 0.11
			s += sin(TAU * 659.25 * t2) * exp(-t2 * 6.5) * 0.45
		if t >= 0.22:
			var t3 := t - 0.22
			s += sin(TAU * 783.99 * t3) * exp(-t3 * 7.0) * 0.35
		buf[i] = clampf(s * 0.65, -0.95, 0.95)
	return _make_wav(buf, false)
