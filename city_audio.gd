extends Node

## Bölgesel Dinamik Şehir Sesleri & Ambiyans Yöneticisi
## - 3 ses bölgesi arasında yumuşak geçiş (crossfade):
##   1) Porsuk Çayı kıyısı (res://assets/audio/porsuk.ogg/.mp3 veya prosedürel su akışı)
##   2) Espark / Adalar / Kafe çevresi (res://assets/audio/espark.ogg/.mp3 veya prosedürel kafe/kalabalık)
##   3) Genel sokak/cadde (res://assets/audio/street.ogg/.mp3 veya prosedürel rüzgar/şehir)
## - Yürüme / koşma adım sesleri, yaklaşan Estram tramvay çanı ve etkileşim tınısı
## - [X] Ses butonu tüm kanalları birlikte kontrol eder

const SAMPLE_RATE := 22050

@onready var _player: Node3D = get_node_or_null("../Player") as Node3D
@onready var _city_gen: Node = get_node_or_null("../CityGenerator")

var _muted: bool = false
var _weather_active: bool = false

var _step_player: AudioStreamPlayer
var _porsuk_player: AudioStreamPlayer
var _espark_player: AudioStreamPlayer
var _street_player: AudioStreamPlayer
var _bell_player: AudioStreamPlayer
var _chime_player: AudioStreamPlayer

var _step_accum: float = 0.0
var _bell_cooldown: float = 0.0
var _porsuk_pts: PackedVector2Array = PackedVector2Array()
var _lively_spots: PackedVector2Array = PackedVector2Array()
var _rng_seed: int = 92626


func _ready() -> void:
	_step_player = AudioStreamPlayer.new()
	_step_player.stream = _synth_footstep()
	_step_player.volume_db = -14.0
	add_child(_step_player)

	_porsuk_player = _create_zone_player("ZonePorsuk", "porsuk", _synth_porsuk_loop())
	_espark_player = _create_zone_player("ZoneEspark", "espark", _synth_espark_loop())
	_street_player = _create_zone_player("ZoneStreet", "street", _synth_street_loop())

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


func _create_zone_player(node_name: String, base_filename: String, fallback_stream: AudioStream) -> AudioStreamPlayer:
	var player := AudioStreamPlayer.new()
	player.name = node_name
	var ext_stream := _try_load_zone_audio(base_filename)
	player.stream = ext_stream if ext_stream != null else fallback_stream
	player.volume_db = -60.0
	add_child(player)
	player.play()
	return player


func _try_load_zone_audio(base_name: String) -> AudioStream:
	var candidates: PackedStringArray = PackedStringArray([
		"res://assets/audio/%s.ogg" % base_name,
		"res://assets/audio/%s.mp3" % base_name,
	])
	for path in candidates:
		var stream: AudioStream = null
		if ResourceLoader.exists(path):
			var loaded := ResourceLoader.load(path)
			if loaded is AudioStream:
				stream = loaded as AudioStream
		elif FileAccess.file_exists(path):
			var abs_path := ProjectSettings.globalize_path(path)
			if path.ends_with(".mp3"):
				stream = AudioStreamMP3.load_from_file(abs_path)
			elif path.ends_with(".ogg"):
				stream = AudioStreamOggVorbis.load_from_file(abs_path)
		if stream != null:
			if stream is AudioStreamMP3:
				(stream as AudioStreamMP3).loop = true
			elif stream is AudioStreamOggVorbis:
				(stream as AudioStreamOggVorbis).loop = true
			return stream
	return null


func _on_city_data_ready(data: Dictionary) -> void:
	_porsuk_pts = data.get("porsuk_centerline", PackedVector2Array())
	_lively_spots = PackedVector2Array()
	for lm in data.get("landmarks", []):
		var lp: Vector2 = lm.get("pos", Vector2.ZERO)
		_lively_spots.append(lp)


func set_weather_active(active: bool) -> void:
	_weather_active = active


func is_muted() -> bool:
	return _muted


func toggle_mute() -> void:
	_muted = not _muted
	if _muted:
		_porsuk_player.volume_db = -80.0
		_espark_player.volume_db = -80.0
		_street_player.volume_db = -80.0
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

	# 2) Bölgesel dinamik ambiyans crossfade (Porsuk / Espark-Adalar-Kafe / Genel Sokak)
	var p_xz := Vector2(_player.global_position.x, _player.global_position.z)

	var min_water_sq := INF
	for i in range(0, _porsuk_pts.size(), 3):
		var d_sq := p_xz.distance_squared_to(_porsuk_pts[i])
		if d_sq < min_water_sq:
			min_water_sq = d_sq
	var porsuk_w := clampf(1.0 - sqrt(min_water_sq) / 46.0, 0.0, 1.0) if min_water_sq < INF else 0.0

	var min_lively_sq := INF
	for lp in _lively_spots:
		var d_sq := p_xz.distance_squared_to(lp)
		if d_sq < min_lively_sq:
			min_lively_sq = d_sq
	for cafe_node in get_tree().get_nodes_in_group("interactive_cafe"):
		if cafe_node is Node3D:
			var cp := (cafe_node as Node3D).global_position
			var d_sq := p_xz.distance_squared_to(Vector2(cp.x, cp.z))
			if d_sq < min_lively_sq:
				min_lively_sq = d_sq
	var espark_w := clampf(1.0 - sqrt(min_lively_sq) / 52.0, 0.0, 1.0) if min_lively_sq < INF else 0.0

	var street_base := clampf(1.0 - maxf(porsuk_w, espark_w) * 0.72, 0.22, 1.0)
	var street_w := maxf(street_base, 0.72 if _weather_active else 0.0)

	var fade_t := minf(1.0, 2.8 * delta)
	_porsuk_player.volume_db = lerpf(_porsuk_player.volume_db, lerpf(-60.0, -17.0, porsuk_w), fade_t)
	_espark_player.volume_db = lerpf(_espark_player.volume_db, lerpf(-60.0, -19.0, espark_w), fade_t)
	_street_player.volume_db = lerpf(_street_player.volume_db, lerpf(-56.0, -21.0, street_w), fade_t)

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


func _smooth_loop_ends(buf: PackedFloat32Array, fade: int = 800) -> void:
	var count := buf.size()
	var f := mini(fade, count / 4)
	for i in range(f):
		var w := float(i) / float(f)
		buf[i] = lerpf(buf[count - f + i], buf[i], w)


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


func _synth_porsuk_loop() -> AudioStreamWAV:
	# Yumuşak akan su şırıltısı + uzak sakin doğa dalgalanması
	var count := int(SAMPLE_RATE * 2.4)
	var buf := PackedFloat32Array()
	buf.resize(count)
	var b0 := 0.0
	var b1 := 0.0
	for i in range(count):
		var n := _rand_float()
		b0 = b0 * 0.86 + n * 0.14
		b1 = b1 * 0.94 + b0 * 0.06
		var t := float(i) / float(SAMPLE_RATE)
		var ripple := 0.82 + 0.18 * sin(TAU * 0.85 * t)
		var high_sparkle := (b0 - b1) * 0.55
		buf[i] = clampf((b1 * 2.1 + high_sparkle) * ripple, -0.7, 0.7)
	_smooth_loop_ends(buf)
	return _make_wav(buf, true)


func _synth_espark_loop() -> AudioStreamWAV:
	# Sıcak, yumuşak kafe / meydan uğultusu (düşük frekanslı canlı ambiyans)
	var count := int(SAMPLE_RATE * 2.4)
	var buf := PackedFloat32Array()
	buf.resize(count)
	var lp1 := 0.0
	var lp2 := 0.0
	for i in range(count):
		var n := _rand_float()
		lp1 = lp1 * 0.95 + n * 0.05
		lp2 = lp2 * 0.985 + lp1 * 0.015
		var t := float(i) / float(SAMPLE_RATE)
		var murmur := 0.75 + 0.25 * sin(TAU * 1.25 * t) * cos(TAU * 0.42 * t)
		var warm_hum := sin(TAU * 165.0 * t) * 0.018 + sin(TAU * 247.0 * t) * 0.012
		buf[i] = clampf((lp2 * 2.8 * murmur) + warm_hum, -0.65, 0.65)
	_smooth_loop_ends(buf)
	return _make_wav(buf, true)


func _synth_street_loop() -> AudioStreamWAV:
	# Hafif rüzgar + uzak şehir nefesi
	var count := int(SAMPLE_RATE * 2.4)
	var buf := PackedFloat32Array()
	buf.resize(count)
	var b0 := 0.0
	var b1 := 0.0
	for i in range(count):
		var n := _rand_float()
		b0 = b0 * 0.96 + n * 0.04
		b1 = b1 * 0.99 + b0 * 0.01
		var t := float(i) / float(SAMPLE_RATE)
		var breeze := 0.78 + 0.22 * sin(TAU * 0.42 * t)
		buf[i] = clampf(b1 * 3.0 * breeze, -0.6, 0.6)
	_smooth_loop_ends(buf)
	return _make_wav(buf, true)


func _synth_tram_bell() -> AudioStreamWAV:
	var count := int(SAMPLE_RATE * 0.75)
	var buf := PackedFloat32Array()
	buf.resize(count)
	for i in range(count):
		var t := float(i) / float(SAMPLE_RATE)
		var s := 0.0
		var e1 := exp(-t * 8.5)
		s += (sin(TAU * 1046.5 * t) * 0.6 + sin(TAU * 2093.0 * t) * 0.25) * e1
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
