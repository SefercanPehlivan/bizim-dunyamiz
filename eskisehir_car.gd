extends CharacterBody3D

const AssetRegistry := preload("res://asset_registry.gd")

## Eskişehir "26 ESK 26" Plakalı Prosedürel Şehir Arabası / Taksi
## CharacterBody3D tabanlı kararlı sürüş fiziği:
## W/S: Gaz - Fren - Geri | A/D: Direksiyon | Space: El Freni (hafif drift)
## Binalara ve Porsuk Çayı su sınırına çarpmaz; köprülerden serbestçe geçer.

@export var max_forward_speed: float = 33.33 # 120 km/s
@export var max_reverse_speed: float = 11.0  # ~40 km/s
@export var acceleration: float = 15.0
@export var brake_deceleration: float = 28.0
@export var coast_drag: float = 5.5
@export var steer_rate: float = 2.45

@onready var _city_gen: Node = get_node_or_null("../CityGenerator")
@onready var _city_audio: Node = get_node_or_null("../CityAudio")

var _driver_active: bool = false
var _input_blocked: bool = false
var _golden_hour: bool = false
var _gravity: float = ProjectSettings.get_setting("physics/3d/default_gravity", 9.8)

var _vel_xz: Vector2 = Vector2.ZERO
var touch_drive_input: Vector2 = Vector2.ZERO
var _steer_visual: float = 0.0
var _is_braking: bool = false
var _is_handbraking: bool = false

var _front_pivots: Array[Node3D] = []
var _wheels: Array[MeshInstance3D] = []
var _steering_wheel: Node3D = null
var _headlight_mat: StandardMaterial3D
var _taillight_mat: StandardMaterial3D

# Garaj & .glb araç yuvası düğümleri
var _procedural_body_root: Node3D = null
var _glb_vehicle_root: Node3D = null
var _plates_root: Node3D = null
var _active_vehicle_id: String = "preset:classic_yellow"
var _garage_entries: Array[Dictionary] = []

# Araç radyosu (res://assets/audio/music/ ve res://assets/music/ *.mp3 / *.ogg)
var _radio_player: AudioStreamPlayer
var _radio_tracks: Array[Dictionary] = [] # {name, path}
var _radio_index: int = 0
var _radio_on: bool = true


func _ready() -> void:
	_build_collision()
	_procedural_body_root = Node3D.new()
	_procedural_body_root.name = "ProceduralBody"
	add_child(_procedural_body_root)

	_glb_vehicle_root = Node3D.new()
	_glb_vehicle_root.name = "GlbVehicleRoot"
	_glb_vehicle_root.visible = false
	add_child(_glb_vehicle_root)

	_plates_root = Node3D.new()
	_plates_root.name = "LicensePlates"
	add_child(_plates_root)

	var car_shadow := AssetRegistry.create_blob_shadow(2.35, 4.75, 0.032)
	add_child(car_shadow)

	_build_car_visuals("classic_yellow")
	_rebuild_plates(2.24)
	_setup_radio()

	# assets/vehicles/ içinde .glb varsa otomatik ilkini yükle
	var entries := get_garage_entries()
	if entries.size() > 0 and str(entries[0]["type"]) == "glb":
		select_vehicle(entries[0])


func set_driver_active(active: bool) -> void:
	var was_active := _driver_active
	_driver_active = active
	if was_active != active and _city_audio != null and _city_audio.has_method("play_vehicle_sfx"):
		_city_audio.call("play_vehicle_sfx", "door")
	if not active:
		_is_braking = false
		_is_handbraking = false
		if _radio_player != null and _radio_player.playing:
			_radio_player.stop()
		if _city_audio != null:
			if _city_audio.has_method("set_radio_ducking"):
				_city_audio.call("set_radio_ducking", false)
			if _city_audio.has_method("set_engine_state"):
				_city_audio.call("set_engine_state", false, 0.0)
		_update_light_materials()
	else:
		if _radio_tracks.size() > 0:
			if _radio_on:
				_play_current_track()
		if _city_audio != null and _city_audio.has_method("set_engine_state"):
			_city_audio.call("set_engine_state", true, get_speed_kmh())


func set_input_blocked(blocked: bool) -> void:
	_input_blocked = blocked


func set_golden_hour_mode(enabled: bool) -> void:
	_golden_hour = enabled
	_update_light_materials()


func get_speed_kmh() -> float:
	return clampf(_vel_xz.length() * 3.6, 0.0, 120.0)


func get_gear_text() -> String:
	var fwd := _get_forward_xz()
	var fwd_speed := _vel_xz.dot(fwd)
	if absf(fwd_speed) < 0.35:
		return "P" if not _driver_active else "N"
	if fwd_speed < -0.35:
		return "R"
	var kmh := fwd_speed * 3.6
	if kmh < 22.0:
		return "D1"
	elif kmh < 45.0:
		return "D2"
	elif kmh < 72.0:
		return "D3"
	elif kmh < 98.0:
		return "D4"
	return "D5"


func is_handbraking() -> bool:
	return _is_handbraking


func get_exit_position() -> Vector3:
	# Sol kapı hizasında (-X yerel yön) güvenli iniş noktası
	var right_3d := global_transform.basis.x
	var back_3d := global_transform.basis.z
	var candidates: Array[Vector3] = [
		global_position - right_3d * 2.05,
		global_position + right_3d * 2.05,
		global_position + back_3d * 2.8,
		global_position - back_3d * 2.8,
	]
	for cand in candidates:
		var xz := Vector2(cand.x, cand.z)
		if _city_gen == null or not _city_gen.has_method("is_position_in_water") or not bool(_city_gen.call("is_position_in_water", xz)):
			return Vector3(cand.x, 0.25, cand.z)
	return Vector3(global_position.x, 1.5, global_position.z)


func get_passenger_exit_position() -> Vector3:
	# Sağ kapı hizasında (+X yerel yön) partner iniş noktası
	var right_3d := global_transform.basis.x
	var back_3d := global_transform.basis.z
	var candidates: Array[Vector3] = [
		global_position + right_3d * 2.05,
		global_position + back_3d * 2.9,
		global_position - right_3d * 2.25,
	]
	for cand in candidates:
		var xz := Vector2(cand.x, cand.z)
		if _city_gen == null or not _city_gen.has_method("is_position_in_water") or not bool(_city_gen.call("is_position_in_water", xz)):
			return Vector3(cand.x, 0.25, cand.z)
	return Vector3(global_position.x, 1.5, global_position.z)


func get_cockpit_camera_transform() -> Transform3D:
	# Sürücü koltuğu göz hizası (tavan altında, ön camdan dışarı ve sağda partnere net bakış)
	var local_eye := Vector3(-0.40, 1.24, 0.14)
	return Transform3D(global_transform.basis, global_transform * local_eye)


func get_passenger_seat_transform() -> Transform3D:
	# Sağ ön yolcu koltuğu (alçaltılmış kabin içi oturma noktası - baş tavana değmez)
	var local_seat := Vector3(0.42, 0.24, 0.16)
	return Transform3D(global_transform.basis, global_transform * local_seat)


# --- Araç Radyosu (res://assets/music/) ---

func _setup_radio() -> void:
	_radio_player = AudioStreamPlayer.new()
	_radio_player.name = "CarRadioPlayer"
	_radio_player.volume_db = -6.0
	_radio_player.finished.connect(_on_radio_track_finished)
	add_child(_radio_player)
	_scan_music_folder()


func _scan_music_folder() -> void:
	_radio_tracks.clear()
	var seen_paths: Dictionary = {}
	var known_audio_music := PackedStringArray([
		"mp3indirdur-Yalin-Benimki",
		"mp3indirdur-Yalin-Kucugum",
		"mp3indirdur-Yalin-Tatliyla-Balla",
	])
	var known_legacy := PackedStringArray([
		"song_1", "song_2", "song_3", "sarki_1", "sarki_2", "sarki_3", "radyo", "music",
	])
	for entry in AssetRegistry.scan_audio("res://assets/audio/music", known_audio_music):
		var p := str(entry["path"])
		if not seen_paths.has(p):
			seen_paths[p] = true
			var clean_nm := str(entry["name"]).replace("mp3indirdur-", "").replace("-", " ").strip_edges()
			_radio_tracks.append({"name": clean_nm, "path": p})
	for entry in AssetRegistry.scan_audio("res://assets/music", known_legacy):
		var p := str(entry["path"])
		if not seen_paths.has(p):
			seen_paths[p] = true
			var clean_nm := str(entry["name"]).replace("mp3indirdur-", "").replace("-", " ").strip_edges()
			_radio_tracks.append({"name": clean_nm, "path": p})
	print("[Radyo] %d şarkı yüklendi" % _radio_tracks.size())


func toggle_radio() -> void:
	if _radio_tracks.is_empty():
		_scan_music_folder()
	if _radio_tracks.is_empty():
		_radio_on = false
		return
	_radio_on = not _radio_on
	if _radio_on:
		_play_current_track()
	else:
		if _radio_player != null:
			_radio_player.stop()
		if _city_audio != null and _city_audio.has_method("set_radio_ducking"):
			_city_audio.call("set_radio_ducking", false)


func next_radio_track() -> void:
	if _radio_tracks.is_empty():
		_scan_music_folder()
	if _radio_tracks.is_empty():
		return
	_radio_index = (_radio_index + 1) % _radio_tracks.size()
	_radio_on = true
	_play_current_track()


func _on_radio_track_finished() -> void:
	if _radio_on and _driver_active and not _radio_tracks.is_empty():
		_radio_index = (_radio_index + 1) % _radio_tracks.size()
		_play_current_track()


func _play_current_track() -> void:
	if _radio_tracks.is_empty() or _radio_player == null:
		return
	var track: Dictionary = _radio_tracks[_radio_index % _radio_tracks.size()]
	var path: String = str(track["path"])
	var single_loop := (_radio_tracks.size() == 1)
	var stream := AssetRegistry.load_audio_stream(path, single_loop)
	if stream != null:
		_radio_player.stream = stream
		_radio_player.play()
		if _city_audio != null and _city_audio.has_method("set_radio_ducking"):
			_city_audio.call("set_radio_ducking", true)


func get_radio_status_text() -> String:
	if _radio_tracks.is_empty():
		return "Radyo: assets/music klasörüne .mp3 ekle"
	if not _radio_on:
		return "Radyo [R]: Kapalı (%d şarkı)" % _radio_tracks.size()
	var nm := str(_radio_tracks[_radio_index % _radio_tracks.size()]["name"])
	if nm.length() > 26:
		nm = nm.substr(0, 25) + "…"
	return "♪ %s  [R/N]" % nm


# --- Garaj ve .glb Araç Yuvası (res://assets/vehicles/) ---

func get_active_vehicle_id() -> String:
	return _active_vehicle_id


func get_garage_entries() -> Array[Dictionary]:
	_garage_entries.clear()

	# 1) AssetRegistry ile res://assets/vehicles/ içindeki tüm sürülebilir .glb/.gltf/.obj araçları tara (sınırsız)
	var models := AssetRegistry.scan_models("res://assets/vehicles", AssetRegistry.VEHICLE_SLOTS)
	for m in models:
		var mid := str(m["id"])
		if mid in AssetRegistry.NON_DRIVABLE_VEHICLES:
			continue
		_garage_entries.append({
			"id": "glb:" + str(m["filename"]),
			"label": "🚗 %s" % str(m["name"]),
			"type": "glb",
			"path": str(m["path"]),
		})

	# 2) 3 hazır prosedürel araç stili (her zaman seçilebilir)
	_garage_entries.append({
		"id": "preset:classic_yellow",
		"label": "🚕 Klasik Sarı (Eskişehir Taksi)",
		"type": "preset",
		"preset": "classic_yellow",
	})
	_garage_entries.append({
		"id": "preset:black_sport",
		"label": "🏎 Siyah Spor Coupe",
		"type": "preset",
		"preset": "black_sport",
	})
	_garage_entries.append({
		"id": "preset:white_suv",
		"label": "🚙 Beyaz SUV / Jeep",
		"type": "preset",
		"preset": "white_suv",
	})

	return _garage_entries


func select_vehicle(entry: Dictionary) -> void:
	var v_type := str(entry.get("type", "preset"))
	var v_id := str(entry.get("id", "preset:classic_yellow"))

	if v_type == "glb":
		var glb_path := str(entry.get("path", ""))
		if _load_glb_vehicle(glb_path):
			_active_vehicle_id = v_id
			_procedural_body_root.visible = false
			_glb_vehicle_root.visible = true
			return

	var preset_key := str(entry.get("preset", "classic_yellow"))
	_active_vehicle_id = "preset:" + preset_key
	_glb_vehicle_root.visible = false
	_clear_children(_glb_vehicle_root)
	_build_car_visuals(preset_key)
	_procedural_body_root.visible = true
	var plate_z := 2.34 if preset_key == "white_suv" else 2.24
	_rebuild_plates(plate_z)


func _clear_children(node: Node) -> void:
	if node == null:
		return
	for ch in node.get_children():
		ch.queue_free()


func _load_glb_vehicle(glb_path: String) -> bool:
	var loaded_node := AssetRegistry.load_model_node(glb_path)
	if loaded_node == null:
		push_warning("[Garaj] GLB araç yüklenemedi: " + glb_path)
		return false

	_clear_children(_glb_vehicle_root)

	var pivot := Node3D.new()
	pivot.name = "GlbPivot"
	_glb_vehicle_root.add_child(pivot)
	pivot.add_child(loaded_node)

	# Dönüşümler dahil gerçek AABB ölçümü
	var bounds := AssetRegistry.compute_transformed_aabb(loaded_node, Transform3D.IDENTITY)
	if bounds.size.length() < 0.05:
		return false

	# Uzun eksen X ise 90° çevir; aksi halde glTF +Z ön yönünü Godot -Z sürüş yönüne hizala
	var rot_y := PI
	var raw_length := bounds.size.z
	if bounds.size.x > bounds.size.z * 1.15:
		rot_y = PI * 0.5
		raw_length = bounds.size.x

	var low_path := glb_path.to_lower()
	var target_length := 4.20
	if low_path.contains("scooter"):
		target_length = 2.05
	elif low_path.contains("bus"):
		target_length = 8.40
	var scale_f := target_length / maxf(raw_length, 0.05)

	loaded_node.rotation.y = rot_y
	loaded_node.scale = Vector3(scale_f, scale_f, scale_f)

	# Ölçek ve dönüş sonrası yeni AABB ile tam zemine (y = 0) ve merkeze oturt
	var final_bounds := AssetRegistry.compute_transformed_aabb(loaded_node, loaded_node.transform)
	var center_xz := final_bounds.get_center()
	loaded_node.position = Vector3(-center_xz.x, -final_bounds.position.y, -center_xz.z)

	# Metalik cila ve gece yanan emissive far/stop ekle
	AssetRegistry.apply_vehicle_metallic_sheen(loaded_node)
	var half_len := clampf(final_bounds.size.z * 0.5, 1.0, 4.4)
	var half_w := clampf(final_bounds.size.x * 0.36, 0.25, 1.1)
	var light_y := clampf(final_bounds.size.y * 0.44, 0.45, 0.95)
	for lx: float in [-half_w, half_w]:
		var hl := MeshInstance3D.new()
		var hbm := BoxMesh.new()
		hbm.size = Vector3(0.28, 0.14, 0.08)
		hl.mesh = hbm
		hl.material_override = _headlight_mat
		hl.position = Vector3(lx, light_y, -half_len - 0.01)
		hl.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		pivot.add_child(hl)

		var tl := MeshInstance3D.new()
		var tbm := BoxMesh.new()
		tbm.size = Vector3(0.32, 0.14, 0.08)
		tl.mesh = tbm
		tl.material_override = _taillight_mat
		tl.position = Vector3(lx, light_y + 0.04, half_len + 0.01)
		tl.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		pivot.add_child(tl)

	_rebuild_plates(half_len + 0.04)

	print("[Garaj] GLB araç yüklendi: %s (ölçek: %.3f | uzunluk: %.2fm)" % [glb_path, scale_f, final_bounds.size.z])
	return true


func _compute_transformed_aabb(node: Node3D, parent_xf: Transform3D) -> AABB:
	var has_any := false
	var merged := AABB()
	var stack: Array[Dictionary] = [{"node": node, "xf": parent_xf}]
	while not stack.is_empty():
		var item: Dictionary = stack.pop_back()
		var cur: Node = item["node"]
		var xf: Transform3D = item["xf"]
		if cur is MeshInstance3D:
			var mi := cur as MeshInstance3D
			if mi.mesh != null:
				var local_aabb := mi.mesh.get_aabb()
				for ci in range(8):
					var corner := xf * local_aabb.get_endpoint(ci)
					if not has_any:
						merged = AABB(corner, Vector3.ZERO)
						has_any = true
					else:
						merged = merged.expand(corner)
		for ch in cur.get_children():
			if ch is Node3D:
				stack.append({"node": ch, "xf": xf * (ch as Node3D).transform})
	return merged


func summon_near(player_pos: Vector3, player_yaw: float) -> void:
	var right_dir := Vector2(cos(player_yaw), -sin(player_yaw))
	var fwd_dir := Vector2(-sin(player_yaw), -cos(player_yaw))
	var desired := Vector2(player_pos.x, player_pos.z) + right_dir * 3.8 + fwd_dir * 1.5
	if _city_gen != null and _city_gen.has_method("find_nearest_dry_position"):
		desired = _city_gen.call("find_nearest_dry_position", desired)
	global_position = Vector3(desired.x, 0.15, desired.y)
	rotation = Vector3(0.0, player_yaw, 0.0)
	_vel_xz = Vector2.ZERO
	velocity = Vector3.ZERO


func _get_forward_xz() -> Vector2:
	# Godot standardı: -Z ileri yön
	var fwd3 := -global_transform.basis.z
	return Vector2(fwd3.x, fwd3.z).normalized()


func _physics_process(delta: float) -> void:
	var throttle := 0.0
	var steer_input := 0.0
	_is_handbraking = false
	_is_braking = false

	if _driver_active and not _input_blocked:
		throttle = float(Input.is_physical_key_pressed(KEY_W)) - float(Input.is_physical_key_pressed(KEY_S))
		steer_input = float(Input.is_physical_key_pressed(KEY_A)) - float(Input.is_physical_key_pressed(KEY_D))
		if touch_drive_input.length_squared() > 0.01:
			throttle = clampf(throttle - touch_drive_input.y, -1.0, 1.0)
			steer_input = clampf(steer_input - touch_drive_input.x, -1.0, 1.0)
		_is_handbraking = Input.is_physical_key_pressed(KEY_SPACE)

	var fwd := _get_forward_xz()
	var fwd_speed := _vel_xz.dot(fwd)
	var lat_vec := _vel_xz - fwd * fwd_speed

	if _driver_active and not _input_blocked:
		if throttle > 0.0:
			if fwd_speed < -0.5:
				fwd_speed = move_toward(fwd_speed, 0.0, brake_deceleration * delta)
				_is_braking = true
			else:
				fwd_speed = minf(fwd_speed + acceleration * delta, max_forward_speed)
		elif throttle < 0.0:
			if fwd_speed > 0.5:
				fwd_speed = move_toward(fwd_speed, 0.0, brake_deceleration * delta)
				_is_braking = true
			else:
				fwd_speed = maxf(fwd_speed - acceleration * 0.72 * delta, -max_reverse_speed)
				_is_braking = true
		else:
			fwd_speed = move_toward(fwd_speed, 0.0, coast_drag * delta)

		if _is_handbraking:
			_is_braking = true
			fwd_speed = move_toward(fwd_speed, 0.0, brake_deceleration * 0.45 * delta)
	else:
		# Sürücü yokken veya sohbet açıkken araç güvenle dursun
		fwd_speed = move_toward(fwd_speed, 0.0, brake_deceleration * 0.65 * delta)

	# Direksiyon dönüşü (hızla orantılı, el freninde hafif drift dönüşü)
	var speed_abs := absf(fwd_speed)
	if speed_abs > 0.25 and absf(steer_input) > 0.01:
		var dir_sign := 1.0 if fwd_speed >= 0.0 else -1.0
		var speed_factor := clampf(speed_abs / 5.5, 0.18, 1.0)
		var high_speed_damp := lerpf(1.0, 0.62, clampf(speed_abs / max_forward_speed, 0.0, 1.0))
		var drift_boost := 1.28 if _is_handbraking else 1.0
		rotation.y = wrapf(
			rotation.y + steer_input * steer_rate * speed_factor * high_speed_damp * drift_boost * dir_sign * delta,
			-PI,
			PI
		)

	# Yanal tutunma: normalde keskin, el freninde (Space) hafif kayma/drift
	var new_fwd := _get_forward_xz()
	var lateral_grip := 2.1 if _is_handbraking else 10.5
	var decayed_lat := lat_vec.move_toward(Vector2.ZERO, lateral_grip * maxf(1.0, lat_vec.length()) * delta)
	_vel_xz = new_fwd * fwd_speed + decayed_lat

	# Porsuk Çayı su sınırı (köprüler açık)
	_apply_water_boundary(delta)

	if not is_on_floor():
		velocity.y -= _gravity * delta
	else:
		velocity.y = 0.0

	velocity.x = _vel_xz.x
	velocity.z = _vel_xz.y

	move_and_slide()

	# Bina/duvar çarpışması sonrası hızı senkronize et
	_vel_xz = Vector2(velocity.x, velocity.z)

	if global_position.y < -15.0:
		global_position = Vector3(4.5, 1.0, 2.5)
		_vel_xz = Vector2.ZERO
		velocity = Vector3.ZERO

	# Tekerlek dönüşü, direksiyon simidi ve stop lambaları
	_steer_visual = lerpf(_steer_visual, steer_input * 0.48, minf(1.0, 12.0 * delta))
	for pivot in _front_pivots:
		pivot.rotation.y = _steer_visual
	if _steering_wheel != null:
		_steering_wheel.rotation.z = _steer_visual * 2.8

	var wheel_spin := (fwd_speed / 0.36) * delta
	for w in _wheels:
		w.rotation.x -= wheel_spin

	_update_light_materials()
	if _city_audio != null and _city_audio.has_method("set_engine_state"):
		_city_audio.call("set_engine_state", _driver_active, get_speed_kmh())
	if _driver_active and not _input_blocked and Input.is_physical_key_pressed(KEY_J):
		if _city_audio != null and _city_audio.has_method("play_vehicle_sfx"):
			_city_audio.call("play_vehicle_sfx", "horn")


func _apply_water_boundary(delta: float) -> void:
	if _city_gen == null or not _city_gen.has_method("is_position_in_water"):
		return
	if _vel_xz.length_squared() < 0.01:
		return

	var cur_xz := Vector2(global_position.x, global_position.z)
	if bool(_city_gen.call("is_position_in_water", cur_xz)):
		return

	var move_dir := _vel_xz.normalized()
	var probe_dist := maxf(_vel_xz.length() * delta + 1.85, 2.1)
	var next_xz := cur_xz + move_dir * probe_dist
	if not bool(_city_gen.call("is_position_in_water", next_xz)):
		return

	# Kıyıdan yumuşak sekme / kayma, suya giriş engeli
	var try_x := Vector2(cur_xz.x + signf(_vel_xz.x) * 2.1, cur_xz.y)
	var try_z := Vector2(cur_xz.x, cur_xz.y + signf(_vel_xz.y) * 2.1)
	var can_x := absf(_vel_xz.x) > 0.1 and not bool(_city_gen.call("is_position_in_water", try_x))
	var can_z := absf(_vel_xz.y) > 0.1 and not bool(_city_gen.call("is_position_in_water", try_z))
	if can_x and not can_z:
		_vel_xz.y = 0.0
		_vel_xz.x *= 0.7
	elif can_z and not can_x:
		_vel_xz.x = 0.0
		_vel_xz.y *= 0.7
	else:
		_vel_xz = Vector2.ZERO


func _update_light_materials() -> void:
	if _headlight_mat != null:
		if _golden_hour:
			_headlight_mat.emission_energy_multiplier = 4.4 if _driver_active else 3.0
		else:
			_headlight_mat.emission_energy_multiplier = 2.4 if _driver_active else 1.2
	if _taillight_mat != null:
		if _is_braking:
			_taillight_mat.albedo_color = Color(1.0, 0.14, 0.10)
			_taillight_mat.emission_energy_multiplier = 4.6
		else:
			_taillight_mat.albedo_color = Color(0.65, 0.08, 0.08)
			_taillight_mat.emission_energy_multiplier = 1.6 if _golden_hour else 0.55


# --- Prosedürel 3D "26 ESK 26" Sedan / Taksi Modeli ---

func _build_collision() -> void:
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1.88, 1.22, 4.25)
	col.shape = box
	col.position = Vector3(0.0, 0.76, 0.0)
	add_child(col)


func _build_car_visuals(style: String = "classic_yellow") -> void:
	_clear_children(_procedural_body_root)
	_front_pivots.clear()
	_wheels.clear()
	_steering_wheel = null

	var is_sport := (style == "black_sport")
	var is_suv := (style == "white_suv")

	var body_color := Color(0.95, 0.74, 0.12) # Klasik Sarı
	if is_sport:
		body_color = Color(0.09, 0.10, 0.12) # Siyah Spor
	elif is_suv:
		body_color = Color(0.94, 0.95, 0.96) # Beyaz SUV

	var body_mat := StandardMaterial3D.new()
	body_mat.albedo_color = body_color
	body_mat.roughness = 0.22 if is_sport else 0.32
	body_mat.metallic = 0.42 if is_sport else 0.22

	var trim_mat := StandardMaterial3D.new()
	trim_mat.albedo_color = Color(0.14, 0.15, 0.17)
	trim_mat.roughness = 0.65

	var sport_stripe_mat := StandardMaterial3D.new()
	sport_stripe_mat.albedo_color = Color(0.86, 0.14, 0.16)
	sport_stripe_mat.roughness = 0.30

	var glass_mat := StandardMaterial3D.new()
	glass_mat.albedo_color = Color(0.68, 0.82, 0.90, 0.22)
	glass_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	glass_mat.roughness = 0.14
	glass_mat.metallic = 0.20
	glass_mat.cull_mode = BaseMaterial3D.CULL_DISABLED

	var dash_mat := StandardMaterial3D.new()
	dash_mat.albedo_color = Color(0.12, 0.13, 0.16)
	dash_mat.roughness = 0.72

	var seat_mat := StandardMaterial3D.new()
	seat_mat.albedo_color = Color(0.32, 0.12, 0.12) if is_sport else Color(0.24, 0.20, 0.18)
	seat_mat.roughness = 0.85

	var wheel_mat := StandardMaterial3D.new()
	wheel_mat.albedo_color = Color(0.11, 0.11, 0.12)
	wheel_mat.roughness = 0.85

	var rim_mat := StandardMaterial3D.new()
	rim_mat.albedo_color = Color(0.86, 0.86, 0.88) if is_sport else Color(0.78, 0.80, 0.82)
	rim_mat.roughness = 0.35
	rim_mat.metallic = 0.65

	_headlight_mat = StandardMaterial3D.new()
	_headlight_mat.albedo_color = Color(1.0, 0.96, 0.82)
	_headlight_mat.emission_enabled = true
	_headlight_mat.emission = Color(1.0, 0.88, 0.56)
	_headlight_mat.emission_energy_multiplier = 1.2

	_taillight_mat = StandardMaterial3D.new()
	_taillight_mat.albedo_color = Color(0.65, 0.08, 0.08)
	_taillight_mat.emission_enabled = true
	_taillight_mat.emission = Color(1.0, 0.12, 0.08)
	_taillight_mat.emission_energy_multiplier = 0.55

	var lift_y := 0.14 if is_suv else (-0.04 if is_sport else 0.0)
	var body_w := 1.96 if is_sport else (1.98 if is_suv else 1.88)
	var roof_y := 1.82 if is_suv else (1.58 if is_sport else 1.66)
	var wheel_r := 0.43 if is_suv else 0.36

	var chrome_mat := StandardMaterial3D.new()
	chrome_mat.albedo_color = Color(0.86, 0.88, 0.90)
	chrome_mat.roughness = 0.20
	chrome_mat.metallic = 0.85

	# Alt gövde: eğimli kaput, arka bagaj, taban, yan kapılar ve belirgin çamurluk çıkıntıları
	var hood_part := _add_box_part("KaputOn", Vector3(body_w - 0.06, 0.56 if not is_suv else 0.66, 1.38), Vector3(0.0, 0.66 + lift_y, -1.44), body_mat, true)
	hood_part.rotation.x = deg_to_rad(5.0 if is_sport else 3.0)
	var trunk_part := _add_box_part("BagajArka", Vector3(body_w - 0.06, 0.60 if not is_suv else 0.72, 1.18 if is_suv else 1.06), Vector3(0.0, 0.68 + lift_y, 1.56), body_mat, true)
	trunk_part.rotation.x = deg_to_rad(-3.0 if not is_suv else 0.0)
	_add_box_part("Taban", Vector3(body_w - 0.08, 0.12, 1.98), Vector3(0.0, 0.34 + lift_y, 0.08), dash_mat, false)
	_add_box_part("KapiSol", Vector3(0.11, 0.58, 1.92), Vector3(-body_w * 0.47, 0.68 + lift_y, 0.08), body_mat, false)
	_add_box_part("KapiSag", Vector3(0.11, 0.58, 1.92), Vector3(body_w * 0.47, 0.68 + lift_y, 0.08), body_mat, false)
	# Alt yan marşpiyel (trim)
	for sx: float in [-body_w * 0.48, body_w * 0.48]:
		_add_box_part("Marspiyel", Vector3(0.08, 0.14, 2.05), Vector3(sx, 0.36 + lift_y, 0.08), trim_mat, false)

	# 4 Belirgin çamurluk kemeri (fenders)
	for fx: float in [-body_w * 0.48, body_w * 0.48]:
		for fz: float in [-1.32, 1.32]:
			_add_box_part("Camurluk", Vector3(0.14, 0.24, 0.86), Vector3(fx, 0.76 + lift_y, fz), trim_mat if is_suv else body_mat, false)

	# Ön ve arka tampon + krom ızgara çıtası + sis farları
	_add_box_part("OnTampon", Vector3(body_w + 0.04, 0.26, 0.22), Vector3(0.0, 0.42 + lift_y, -2.14), trim_mat, false)
	_add_box_part("ArkaTampon", Vector3(body_w + 0.04, 0.26, 0.22), Vector3(0.0, 0.42 + lift_y, 2.14), trim_mat, false)
	_add_box_part("OnIzgara", Vector3(0.98, 0.24, 0.08), Vector3(0.0, 0.66 + lift_y, -2.14), trim_mat, false)
	_add_box_part("IzgaraKrom", Vector3(0.92, 0.05, 0.10), Vector3(0.0, 0.68 + lift_y, -2.16), chrome_mat, false)

	# Sol ve sağ yan aynalar
	for mx: float in [-1.0, 1.0]:
		_add_box_part("AynaKol", Vector3(0.16, 0.05, 0.06), Vector3(mx * (body_w * 0.50 + 0.05), 0.98 + lift_y, -0.58), trim_mat, false)
		_add_box_part("YanAyna", Vector3(0.18, 0.11, 0.12), Vector3(mx * (body_w * 0.50 + 0.14), 1.00 + lift_y, -0.56), body_mat, false)

	# Tavan ve eğimli A / C sütunları (gerçekçi otomobil profili, bol baş mesafesi)
	var roof_len := 2.38 if is_suv else (1.68 if is_sport else 1.88)
	var roof_z := 0.26 if is_suv else 0.18
	_add_box_part("Tavan", Vector3(body_w - 0.24, 0.08, roof_len), Vector3(0.0, roof_y, roof_z), body_mat, true)
	var pillar_h := roof_y - (0.94 + lift_y)
	var pillar_y := (0.94 + lift_y) + pillar_h * 0.5
	var front_tilt := deg_to_rad(28.0 if is_sport else (16.0 if is_suv else 24.0))
	var rear_tilt := deg_to_rad(-28.0 if is_sport else (-10.0 if is_suv else -22.0))
	for px: float in [-(body_w * 0.42), body_w * 0.42]:
		var a_pil := _add_box_part("OnSutun", Vector3(0.07, pillar_h * 1.12, 0.08), Vector3(px, pillar_y, -0.76), body_mat, false)
		a_pil.rotation.x = front_tilt
		var c_pil := _add_box_part("ArkaSutun", Vector3(0.08, pillar_h * 1.10, 0.12), Vector3(px, pillar_y, 1.46 if is_suv else 1.12), body_mat, false)
		c_pil.rotation.x = rear_tilt

	# Eğimli yarı saydam ön ve arka cam
	var front_glass := _add_box_part("OnCam", Vector3(body_w - 0.30, pillar_h * 1.06, 0.03), Vector3(0.0, pillar_y, -0.76), glass_mat, false)
	front_glass.rotation.x = front_tilt
	var rear_glass := _add_box_part("ArkaCam", Vector3(body_w - 0.30, pillar_h * 1.04, 0.03), Vector3(0.0, pillar_y, 1.46 if is_suv else 1.12), glass_mat, false)
	rear_glass.rotation.x = rear_tilt

	# Stil bazlı özel detaylar
	if style == "classic_yellow":
		var roof_sign_mat := StandardMaterial3D.new()
		roof_sign_mat.albedo_color = Color(1.0, 0.94, 0.68)
		roof_sign_mat.emission_enabled = true
		roof_sign_mat.emission = Color(1.0, 0.82, 0.34)
		roof_sign_mat.emission_energy_multiplier = 1.4
		_add_box_part("TaksiTepe", Vector3(0.62, 0.18, 0.26), Vector3(0.0, roof_y + 0.09, 0.08), roof_sign_mat, false)
	elif is_sport:
		_add_box_part("YarisSeridi", Vector3(0.30, 0.02, 1.32), Vector3(0.0, 0.96 + lift_y, -1.44), sport_stripe_mat, false)
		_add_box_part("SpoylerKanat", Vector3(body_w - 0.06, 0.07, 0.30), Vector3(0.0, 1.18 + lift_y, 1.98), trim_mat, false)
		for sx: float in [-0.58, 0.58]:
			_add_box_part("SpoylerAyak", Vector3(0.08, 0.22, 0.14), Vector3(sx, 1.04 + lift_y, 1.98), trim_mat, false)
	elif is_suv:
		for rx: float in [-0.72, 0.72]:
			_add_box_part("TavanRayi", Vector3(0.07, 0.08, 2.15), Vector3(rx, roof_y + 0.07, 0.32), trim_mat, false)
		_add_box_part("Stepne", Vector3(0.68, 0.68, 0.24), Vector3(0.0, 1.08 + lift_y, 2.22), trim_mat, false)

	# Kokpit içi: Torpido, orta konsol, alçaltılmış koltuklar ve dönen direksiyon simidi
	_add_box_part("Torpido", Vector3(body_w - 0.24, 0.34, 0.42), Vector3(0.0, 0.88 + lift_y, -0.66), dash_mat, false)
	_add_box_part("OrtaKonsol", Vector3(0.24, 0.28, 1.10), Vector3(0.0, 0.58 + lift_y, 0.02), dash_mat, false)
	for sx: float in [-0.42, 0.42]:
		_add_box_part("KoltukOturak", Vector3(0.52, 0.10, 0.52), Vector3(sx, 0.44 + lift_y, 0.16), seat_mat, false)
		_add_box_part("KoltukSirt", Vector3(0.50, 0.58, 0.10), Vector3(sx, 0.76 + lift_y, 0.40), seat_mat, false)

	_steering_wheel = Node3D.new()
	_steering_wheel.name = "Direksiyon"
	_steering_wheel.position = Vector3(-0.40, 1.02 + lift_y, -0.42)
	_steering_wheel.rotation.x = deg_to_rad(-22.0)
	_procedural_body_root.add_child(_steering_wheel)

	var wheel_ring := MeshInstance3D.new()
	var torus := TorusMesh.new()
	torus.inner_radius = 0.14
	torus.outer_radius = 0.18
	torus.rings = 14
	torus.ring_segments = 8
	wheel_ring.mesh = torus
	wheel_ring.material_override = trim_mat
	wheel_ring.rotation.x = PI * 0.5
	wheel_ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_steering_wheel.add_child(wheel_ring)

	var spoke := MeshInstance3D.new()
	var spoke_box := BoxMesh.new()
	spoke_box.size = Vector3(0.30, 0.04, 0.04)
	spoke.mesh = spoke_box
	spoke.material_override = rim_mat
	spoke.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_steering_wheel.add_child(spoke)

	# Detaylı ön farlar + sis farları (-Z) ve geniş arka LED stop lambaları (+Z)
	for lx: float in [-0.66, 0.66]:
		_add_box_part("OnFar", Vector3(0.40, 0.18, 0.10), Vector3(lx, 0.70 + lift_y, -2.12), _headlight_mat, false)
		_add_box_part("SisFari", Vector3(0.18, 0.09, 0.08), Vector3(lx * 1.05, 0.44 + lift_y, -2.22), _headlight_mat, false)
	for rx: float in [-0.66, 0.66]:
		_add_box_part("ArkaStop", Vector3(0.46, 0.18, 0.10), Vector3(rx, 0.74 + lift_y, 2.12), _taillight_mat, false)
	_add_box_part("ArkaSeritStop", Vector3(0.90, 0.06, 0.08), Vector3(0.0, 0.74 + lift_y, 2.13), _taillight_mat, false)

	# 4 Dönen tekerlek
	var wx := body_w * 0.5
	var wheel_positions := [
		{"pos": Vector3(-wx, wheel_r, -1.32), "front": true},
		{"pos": Vector3(wx, wheel_r, -1.32), "front": true},
		{"pos": Vector3(-wx, wheel_r, 1.32), "front": false},
		{"pos": Vector3(wx, wheel_r, 1.32), "front": false},
	]
	for wp in wheel_positions:
		var pivot := Node3D.new()
		pivot.position = wp["pos"]
		_procedural_body_root.add_child(pivot)
		if bool(wp["front"]):
			_front_pivots.append(pivot)

		var tire := MeshInstance3D.new()
		var cyl := CylinderMesh.new()
		cyl.top_radius = wheel_r
		cyl.bottom_radius = wheel_r
		cyl.height = 0.26 if is_suv else 0.24
		cyl.radial_segments = 12
		tire.mesh = cyl
		tire.material_override = wheel_mat
		tire.rotation.z = PI * 0.5
		tire.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		pivot.add_child(tire)

		var hub := MeshInstance3D.new()
		var hcyl := CylinderMesh.new()
		hcyl.top_radius = wheel_r * 0.56
		hcyl.bottom_radius = wheel_r * 0.56
		hcyl.height = 0.28 if is_suv else 0.26
		hcyl.radial_segments = 8
		hub.mesh = hcyl
		hub.material_override = rim_mat
		hub.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		tire.add_child(hub)

		_wheels.append(tire)

	_update_light_materials()


func _rebuild_plates(z_dist: float) -> void:
	_clear_children(_plates_root)
	_add_license_plate(Vector3(0.0, 0.46, -z_dist), PI)
	_add_license_plate(Vector3(0.0, 0.48, z_dist), 0.0)


func _add_box_part(part_name: String, box_size: Vector3, pos: Vector3, mat: Material, cast_shadow: bool) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.name = part_name
	var bm := BoxMesh.new()
	bm.size = box_size
	mi.mesh = bm
	mi.material_override = mat
	mi.position = pos
	mi.cast_shadow = (
		GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		if cast_shadow
		else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	)
	_procedural_body_root.add_child(mi)
	return mi


func _add_license_plate(pos: Vector3, rot_y: float) -> void:
	var plate_root := Node3D.new()
	plate_root.position = pos
	plate_root.rotation.y = rot_y
	_plates_root.add_child(plate_root)

	var white_mat := StandardMaterial3D.new()
	white_mat.albedo_color = Color(0.97, 0.97, 0.96)
	white_mat.roughness = 0.5

	var tr_blue_mat := StandardMaterial3D.new()
	tr_blue_mat.albedo_color = Color(0.08, 0.26, 0.74)
	tr_blue_mat.roughness = 0.5

	var bg := MeshInstance3D.new()
	var bg_box := BoxMesh.new()
	bg_box.size = Vector3(0.62, 0.16, 0.02)
	bg.mesh = bg_box
	bg.material_override = white_mat
	bg.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	plate_root.add_child(bg)

	var blue_strip := MeshInstance3D.new()
	var blue_box := BoxMesh.new()
	blue_box.size = Vector3(0.08, 0.16, 0.024)
	blue_strip.mesh = blue_box
	blue_strip.material_override = tr_blue_mat
	blue_strip.position = Vector3(-0.27, 0.0, 0.0)
	blue_strip.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	plate_root.add_child(blue_strip)

	var lbl := Label3D.new()
	lbl.text = "26 ESK 26"
	lbl.position = Vector3(0.03, 0.0, 0.016)
	lbl.pixel_size = 0.0024
	lbl.font_size = 42
	lbl.outline_size = 4
	lbl.modulate = Color(0.08, 0.09, 0.11)
	lbl.outline_modulate = Color(0.96, 0.96, 0.96)
	lbl.shaded = false
	plate_root.add_child(lbl)
