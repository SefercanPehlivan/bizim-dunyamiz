extends Node

const AssetRegistry := preload("res://asset_registry.gd")

## Genişletilmiş Bölgesel Dinamik Şehir Sesleri, Araç Motoru & SFX Yöneticisi (WebGL Optimize)
## - .mp3 ve .ogg destekler (.remap / .import uyumlu tarama), eksik dosyaları sessizce atlar.
## - Eşzamanlı SFX limiti (MAX_CONCURRENT_SFX = 6) ve kategori bazlı cooldown içerir.
## - Klasörler:
##   * assets/audio/ambient/: porsuk, espark, street, park, night (19:30-06:00)
##   * assets/audio/vehicles/: engine_idle (hıza göre pitch), engine_rev, horn, door
##   * assets/audio/animals/: cat_meow, dog_bark, birds
##   * assets/audio/npcs/: npc_chatter_* (NPC yaklaşınca hafif mırıltı)
##   * assets/audio/player/: footstep, sefer_*, muge_*, laugh, emote
## - Radyo açıkken ortam sesleri yumuşakça kısılır (-7 dB); [X] Ses butonu tüm kanalları kontrol eder.

const SAMPLE_RATE := 22050
const MAX_CONCURRENT_SFX := 6

@onready var _player: Node3D = get_node_or_null("../Player") as Node3D
@onready var _city_gen: Node = get_node_or_null("../CityGenerator")

var _muted: bool = false
var _weather_active: bool = false
var _night_factor: float = 0.0
var _radio_ducking: bool = false

# 5 Bölgesel ortam kanalı (Porsuk, Espark/Kafe, Genel Sokak, Park, Gece)
var _porsuk_player: AudioStreamPlayer
var _espark_player: AudioStreamPlayer
var _street_player: AudioStreamPlayer
var _park_player: AudioStreamPlayer
var _night_player: AudioStreamPlayer

# Sabit efekt & motor kanalları
var _step_player: AudioStreamPlayer
var _engine_player: AudioStreamPlayer
var _bell_player: AudioStreamPlayer
var _chime_player: AudioStreamPlayer
var _sfx_pool: Array[AudioStreamPlayer] = []

# Harici ses havuzları
var _vehicle_sfx: Dictionary = {} # key -> AudioStream
var _animal_sfx: Dictionary = {}  # key -> AudioStream
var _npc_chatter_streams: Array[AudioStream] = []
var _player_sfx: Dictionary = {}  # key -> Array[AudioStream]

var _step_accum: float = 0.0
var _bell_cooldown: float = 0.0
var _cooldowns: Dictionary = {} # tag -> remaining sec
var _bird_timer: float = 12.0

var _porsuk_pts: PackedVector2Array = PackedVector2Array()
var _lively_spots: PackedVector2Array = PackedVector2Array()
var _park_centers: PackedVector2Array = PackedVector2Array()
var _rng_seed: int = 92626


func _ready() -> void:
	_load_external_audio_pools()

	_step_player = AudioStreamPlayer.new()
	var custom_step := _load_first_slot("res://assets/audio/player", "footstep", false)
	_step_player.stream = custom_step if custom_step != null else _synth_footstep()
	_step_player.volume_db = -14.0
	add_child(_step_player)

	_porsuk_player = _create_zone_player("ZonePorsuk", "porsuk", _synth_porsuk_loop())
	_espark_player = _create_zone_player("ZoneEspark", "espark", _synth_espark_loop())
	_street_player = _create_zone_player("ZoneStreet", "street", _synth_street_loop())
	_park_player = _create_zone_player("ZonePark", "park", null)
	_night_player = _create_zone_player("ZoneNight", "night", null)

	_engine_player = AudioStreamPlayer.new()
	_engine_player.name = "VehicleEngineIdle"
	var eng_stream := _load_first_slot("res://assets/audio/vehicles", "engine_idle", true)
	if eng_stream != null:
		_engine_player.stream = eng_stream
	_engine_player.volume_db = -60.0
	add_child(_engine_player)

	_bell_player = AudioStreamPlayer.new()
	_bell_player.stream = _synth_tram_bell()
	_bell_player.volume_db = -12.0
	add_child(_bell_player)

	_chime_player = AudioStreamPlayer.new()
	_chime_player.stream = _synth_interaction_chime()
	_chime_player.volume_db = -11.0
	add_child(_chime_player)

	for i in range(MAX_CONCURRENT_SFX):
		var sp := AudioStreamPlayer.new()
		sp.name = "SfxPool_%d" % i
		add_child(sp)
		_sfx_pool.append(sp)

	if _city_gen != null:
		if _city_gen.has_signal("city_data_ready"):
			_city_gen.connect("city_data_ready", _on_city_data_ready)
		if _city_gen.has_method("get_map_data"):
			var existing: Dictionary = _city_gen.call("get_map_data")
			if not existing.is_empty():
				_on_city_data_ready(existing)


func _load_external_audio_pools() -> void:
	for vkey in ["engine_rev", "horn", "door"]:
		var vs := _load_first_slot("res://assets/audio/vehicles", vkey, false)
		if vs != null:
			_vehicle_sfx[vkey] = vs

	for akey in ["cat_meow", "dog_bark", "birds"]:
		var a_s := _load_first_slot("res://assets/audio/animals", akey, false)
		if a_s != null:
			_animal_sfx[akey] = a_s

	var npc_files := AssetRegistry.scan_audio("res://assets/audio/npcs", PackedStringArray(["npc_chatter_1", "npc_chatter_2", "npc_chatter_3"]))
	for nf in npc_files:
		var st := AssetRegistry.load_audio_stream(str(nf["path"]), false)
		if st != null:
			_npc_chatter_streams.append(st)

	var p_files := AssetRegistry.scan_audio("res://assets/audio/player", PackedStringArray(["laugh", "emote", "sefer_1", "muge_1"]))
	for pf in p_files:
		var pid := str(pf["id"])
		var st := AssetRegistry.load_audio_stream(str(pf["path"]), false)
		if st == null:
			continue
		var bucket := "emote"
		if pid.begins_with("sefer"):
			bucket = "sefer"
		elif pid.begins_with("muge"):
			bucket = "muge"
		elif pid.begins_with("laugh"):
			bucket = "laugh"
		elif pid == "footstep":
			continue
		if not _player_sfx.has(bucket):
			_player_sfx[bucket] = []
		(_player_sfx[bucket] as Array).append(st)


func _load_first_slot(dir_path: String, stem: String, loop_enabled: bool) -> AudioStream:
	var p := AssetRegistry.find_audio_slot(dir_path, stem)
	if p.is_empty():
		return null
	return AssetRegistry.load_audio_stream(p, loop_enabled)


func _create_zone_player(node_name: String, base_filename: String, fallback_stream: AudioStream) -> AudioStreamPlayer:
	var player := AudioStreamPlayer.new()
	player.name = node_name
	var ext_stream := _load_first_slot("res://assets/audio/ambient", base_filename, true)
	if ext_stream == null:
		ext_stream = _load_first_slot("res://assets/audio", base_filename, true)
	player.stream = ext_stream if ext_stream != null else fallback_stream
	player.volume_db = -60.0
	add_child(player)
	if player.stream != null:
		player.play()
	return player


func _on_city_data_ready(data: Dictionary) -> void:
	_porsuk_pts = data.get("porsuk_centerline", PackedVector2Array())
	_lively_spots = PackedVector2Array()
	for lm in data.get("landmarks", []):
		_lively_spots.append(lm.get("pos", Vector2.ZERO))
	_park_centers = PackedVector2Array()
	for park in data.get("parks", []):
		if park is PackedVector2Array and park.size() >= 3:
			var acc := Vector2.ZERO
			for pt in park:
				acc += pt
			_park_centers.append(acc / float(park.size()))


func set_weather_active(active: bool) -> void:
	_weather_active = active


func set_night_factor(night_f: float) -> void:
	_night_factor = clampf(night_f, 0.0, 1.0)


func set_radio_ducking(active: bool) -> void:
	_radio_ducking = active


func set_engine_state(active: bool, speed_kmh: float) -> void:
	if _engine_player == null or _engine_player.stream == null:
		return
	if _muted or not active:
		if _engine_player.playing:
			_engine_player.stop()
		return
	if not _engine_player.playing:
		_engine_player.play()
	var t := clampf(speed_kmh / 100.0, 0.0, 1.0)
	_engine_player.pitch_scale = lerpf(0.88, 1.85, t)
	_engine_player.volume_db = lerpf(-18.0, -10.0, t) - (4.0 if _radio_ducking else 0.0)


func is_muted() -> bool:
	return _muted


func toggle_mute() -> void:
	_muted = not _muted
	if _muted:
		for zp in [_porsuk_player, _espark_player, _street_player, _park_player, _night_player]:
			if zp != null:
				zp.volume_db = -80.0
		if _engine_player != null and _engine_player.playing:
			_engine_player.stop()
		_step_player.stop()
		_bell_player.stop()
		_chime_player.stop()
		for sp in _sfx_pool:
			sp.stop()


func _play_pooled_sfx(stream: AudioStream, vol_db: float, pitch: float, cooldown_key: String, cooldown_sec: float) -> void:
	if _muted or stream == null:
		return
	if float(_cooldowns.get(cooldown_key, 0.0)) > 0.0:
		return
	for sp in _sfx_pool:
		if not sp.playing:
			sp.stream = stream
			sp.volume_db = vol_db
			sp.pitch_scale = pitch
			sp.play()
			_cooldowns[cooldown_key] = cooldown_sec
			return


func play_vehicle_sfx(kind: String) -> void:
	if not _vehicle_sfx.has(kind):
		return
	var cd := 0.8 if kind == "horn" else 0.45
	_play_pooled_sfx(_vehicle_sfx[kind] as AudioStream, -10.0, 1.0, "veh_" + kind, cd)


func play_animal_sound(kind: String) -> void:
	if not _animal_sfx.has(kind):
		return
	var pitch := 0.94 + float(_next_rand() % 14) * 0.01
	_play_pooled_sfx(_animal_sfx[kind] as AudioStream, -13.0, pitch, "ani_" + kind, 4.5)


func try_play_npc_chatter() -> void:
	if _npc_chatter_streams.is_empty():
		return
	var st := _npc_chatter_streams[_next_rand() % _npc_chatter_streams.size()]
	var pitch := 0.96 + float(_next_rand() % 10) * 0.01
	_play_pooled_sfx(st, -17.0, pitch, "npc_chatter", 9.0)


func play_player_sfx(bucket: String) -> void:
	if not _player_sfx.has(bucket):
		return
	var arr: Array = _player_sfx[bucket]
	if arr.is_empty():
		return
	var st := arr[_next_rand() % arr.size()] as AudioStream
	_play_pooled_sfx(st, -11.0, 1.0, "plr_" + bucket, 1.5)


func play_interaction_chime() -> void:
	if _muted or _chime_player == null:
		return
	if _player_sfx.has("emote"):
		play_player_sfx("emote")
		return
	_chime_player.pitch_scale = 0.96 + float(_next_rand() % 10) * 0.01
	_chime_player.play()


func _process(delta: float) -> void:
	for k in _cooldowns.keys():
		var rem: float = float(_cooldowns[k]) - delta
		if rem <= 0.0:
			_cooldowns.erase(k)
		else:
			_cooldowns[k] = rem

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

	# 2) Bölgesel dinamik ambiyans crossfade (Porsuk / Espark / Sokak / Park / Gece + Radyo kısma)
	var p_xz := Vector2(_player.global_position.x, _player.global_position.z)
	var duck_db := -7.0 if _radio_ducking else 0.0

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

	var min_park_sq := INF
	for pc in _park_centers:
		var d_sq := p_xz.distance_squared_to(pc)
		if d_sq < min_park_sq:
			min_park_sq = d_sq
	var park_w := clampf(1.0 - sqrt(min_park_sq) / 48.0, 0.0, 1.0) if min_park_sq < INF else 0.0

	var street_base := clampf(1.0 - maxf(porsuk_w, espark_w) * 0.72, 0.22, 1.0)
	var street_w := maxf(street_base, 0.72 if _weather_active else 0.0) * (1.0 - _night_factor * 0.45)

	var fade_t := minf(1.0, 2.8 * delta)
	_porsuk_player.volume_db = lerpf(_porsuk_player.volume_db, lerpf(-60.0, -17.0 + duck_db, porsuk_w), fade_t)
	_espark_player.volume_db = lerpf(_espark_player.volume_db, lerpf(-60.0, -19.0 + duck_db, espark_w), fade_t)
	_street_player.volume_db = lerpf(_street_player.volume_db, lerpf(-56.0, -21.0 + duck_db, street_w), fade_t)
	if _park_player.stream != null:
		_park_player.volume_db = lerpf(_park_player.volume_db, lerpf(-60.0, -18.0 + duck_db, park_w), fade_t)
	if _night_player.stream != null:
		_night_player.volume_db = lerpf(_night_player.volume_db, lerpf(-60.0, -18.0 + duck_db, _night_factor), fade_t)

	# Gündüz park/Porsuk yakınında arada bir kuş sesi (assets/audio/animals/birds varsa)
	if _night_factor < 0.4 and _animal_sfx.has("birds") and (park_w > 0.25 or porsuk_w > 0.25):
		_bird_timer -= delta
		if _bird_timer <= 0.0:
			_bird_timer = 14.0 + float(_next_rand() % 14)
			play_animal_sound("birds")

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
