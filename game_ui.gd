extends CanvasLayer

## Oyun Arayüzü ve Sistem Yöneticisi:
## - Sağ üstte gerçek OSM verisinden çizilen hafif 2D Mini Harita
## - M tuşuyla ekran ortasında Büyük Harita + sol tıkla dünya koordinatına (Y=1.5) ışınlanma
## - Enter ile Sanalika tarzı sohbet kutusu (3D konuşma balonu)
## - Yakındaki banklar için "[E] Otur" / "[E] Kalk" uyarısı
## - G tuşu ve köşe butonuyla 3 grafik modu: "Akıcı (GT 420M)" / "Yüksek Kalite" / "Gün Batımı"
## - Üst-ortada dinamik sokak / cadde ismi şeridi (OSM name etiketi)

const TouchControlsScript := preload("res://touch_controls.gd")
const WinterEventScript := preload("res://winter_event.gd")

enum GraphicsMode {
	FAST = 0,
	HIGH = 1,
}

enum TimeOfDay {
	DAY = 0,
	SUNSET = 1,
	NIGHT = 2,
}

enum WeatherMode {
	CLEAR = 0,
	SNOW = 1,
	RAIN = 2,
}

@onready var _city_gen: Node = get_node_or_null("../CityGenerator")
@onready var _living_city: Node = get_node_or_null("../LivingCity")
@onready var _city_audio: Node = get_node_or_null("../CityAudio")
@onready var _mp: Node = get_node_or_null("../MultiplayerManager")
@onready var _player: Node = get_node_or_null("../Player")
@onready var _partner: Node3D = get_node_or_null("../Partner") as Node3D
@onready var _car: Node3D = get_node_or_null("../EskisehirCar") as Node3D
@onready var _sun: DirectionalLight3D = get_node_or_null("../DirectionalLight3D") as DirectionalLight3D
@onready var _world_env: WorldEnvironment = get_node_or_null("../WorldEnvironment") as WorldEnvironment

var _is_big_map: bool = false
var _is_map_collapsed: bool = false
var _show_controls_help: bool = false
var _graphics_mode: int = GraphicsMode.FAST
var _time_mode: int = TimeOfDay.DAY
var _clock_hours: float = 16.5 # Başlangıç saati: 16:30
var _auto_time_flow: bool = true
var _clock_update_accum: float = 0.0
const CLOCK_HOURS_PER_SEC: float = 1.0 / 90.0 # ~1.5 sn = 1 oyun dakikası
var _weather_mode: int = WeatherMode.CLEAR
var _photo_mode: bool = false
var _map_data: Dictionary = {}

# Hafif 3D kar/yağmur parçacığı (oyuncuyu 30x30m alanda takip eder)
var _weather_particles: CPUParticles3D = null
var _snow_mesh: BoxMesh = null
var _rain_mesh: BoxMesh = null

# Gündüz varsayılan sahne renk/açı yedeği (doğal sıcak gün ışığı + mavi-gri gökyüzü dengesi)
var _day_sun_basis: Basis = Basis.IDENTITY
var _day_sun_color: Color = Color(1.0, 0.96, 0.89)
var _day_sky_top: Color = Color(0.28, 0.48, 0.74)
var _day_sky_horizon: Color = Color(0.76, 0.82, 0.88)
var _day_ground_horizon: Color = Color(0.64, 0.69, 0.73)
var _day_ambient_color: Color = Color(0.56, 0.62, 0.70)
var _day_fog_color: Color = Color(0.75, 0.81, 0.87)

# UI bileşenleri
var _backdrop: ColorRect
var _top_left: VBoxContainer
var _top_btns: HBoxContainer
var _info_panel: PanelContainer
var _controls_label: Label
var _help_button: Button
var _map_panel: PanelContainer
var _map_title_label: Label
var _map_toggle_btn: Button
var _map_canvas_holder: Control
var _map_viewport: SubViewport
var _map_texture_rect: TextureRect
var _map_static: _MapStaticCanvas
var _map_dynamic: _MapDynamicCanvas

var _quality_button: Button
var _audio_button: Button
var _network_button: Button
var _clock_button: Button
var _time_popover: PanelContainer
var _time_auto_btn: Button
var _camera_label: Label
var _env_status_label: Label
var _touch_controls: Control = null
var _mp_panel: PanelContainer
var _mp_role_ben_btn: Button
var _mp_role_sevgilim_btn: Button
var _mp_url_input: LineEdit
var _mp_room_input: LineEdit
var _mp_status_label: Label
var _selected_role: String = "ben"
var _street_panel: PanelContainer
var _street_label: Label
var _street_poll_accum: float = 0.0
var _last_street_name: String = ""
var _prompt_panel: PanelContainer
var _prompt_label: Label
var _drive_hud_panel: PanelContainer
var _radio_label: Label
var _speed_label: Label
var _gear_label: Label
var _handbrake_label: Label
var _garage_panel: PanelContainer
var _garage_list: VBoxContainer
var _wardrobe_panel: PanelContainer
var _wardrobe_player_list: VBoxContainer
var _wardrobe_partner_list: VBoxContainer
var _chat_panel: PanelContainer
var _chat_input: LineEdit
var _memory_panel: PanelContainer
var _memory_title_lbl: Label
var _memory_body_lbl: Label
var _boat_toggle_btn: Button
var _new_year_btn: Button
var _countdown_label: Label
var _magic_world_connected: bool = false
var _winter_event_connected: bool = false


func _ready() -> void:
	layer = 10
	_capture_daytime_defaults()
	_build_ui()
	_setup_weather_particles()
	_connect_signals()
	_apply_graphics_profile(GraphicsMode.FAST) # Varsayılan: Akıcı (GT 420M)
	_apply_weather_mode(WeatherMode.CLEAR)
	_set_mp_menu_open(true) # Açılışta şehir arka planda görünürken modern giriş/oda ekranı

	if _city_gen != null and _city_gen.has_method("get_map_data"):
		var existing: Dictionary = _city_gen.call("get_map_data")
		if not existing.is_empty():
			_on_city_data_ready(existing)

	get_viewport().size_changed.connect(_layout_all_ui)
	_layout_all_ui()
	_update_street_hud()


func _process(delta: float) -> void:
	if _map_dynamic != null and _player != null:
		_map_dynamic.player_world_xz = Vector2(_player.global_position.x, _player.global_position.z)
		if _player.has_method("get_look_yaw"):
			_map_dynamic.player_yaw = float(_player.call("get_look_yaw"))
		if _car != null and is_instance_valid(_car):
			_map_dynamic.has_car = true
			_map_dynamic.car_world_xz = Vector2(_car.global_position.x, _car.global_position.z)
		if _partner != null and is_instance_valid(_partner):
			_map_dynamic.has_partner = true
			_map_dynamic.partner_world_xz = Vector2(_partner.global_position.x, _partner.global_position.z)
		_map_dynamic.queue_redraw()

	_update_driving_hud()

	if _touch_controls != null:
		var tv: Vector2 = _touch_controls.get("move_vector") if _touch_controls.visible else Vector2.ZERO
		if _player != null:
			_player.set("touch_move_input", tv)
		if _car != null:
			_car.set("touch_drive_input", tv)

	if _weather_particles != null and _player != null and _weather_mode != WeatherMode.CLEAR:
		_weather_particles.global_position = _player.global_position + Vector3(0.0, 14.0, 0.0)

	_street_poll_accum += delta
	if _street_poll_accum >= 0.25:
		_street_poll_accum = 0.0
		_update_street_hud()
		if not _magic_world_connected:
			_try_connect_magic_world()
		if not _winter_event_connected:
			_try_connect_winter_event()

	# 24 saatlik dinamik gün döngüsü akışı
	if _auto_time_flow:
		_clock_hours = fmod(_clock_hours + delta * CLOCK_HOURS_PER_SEC, 24.0)
		_clock_update_accum += delta
		if _clock_update_accum >= 0.12:
			_clock_update_accum = 0.0
			_apply_time_atmosphere()


func _update_driving_hud() -> void:
	if _drive_hud_panel == null or _player == null or _car == null:
		return
	var driving: bool = bool(_player.get("is_driving"))
	_drive_hud_panel.visible = driving
	if not driving:
		return
	var kmh: int = int(round(float(_car.call("get_speed_kmh"))))
	var gear: String = str(_car.call("get_gear_text"))
	var hb: bool = bool(_car.call("is_handbraking"))
	_speed_label.text = "%d km/s" % kmh
	_gear_label.text = "Vites: %s" % gear
	_handbrake_label.visible = hb
	if _radio_label != null and _car.has_method("get_radio_status_text"):
		_radio_label.text = str(_car.call("get_radio_status_text"))


func _capture_daytime_defaults() -> void:
	if _sun != null:
		_day_sun_basis = _sun.transform.basis
		_day_sun_color = _sun.light_color
	if _world_env != null and _world_env.environment != null:
		var env := _world_env.environment
		_day_ambient_color = env.ambient_light_color
		_day_fog_color = env.fog_light_color
		if env.sky != null and env.sky.sky_material is ProceduralSkyMaterial:
			var sky_mat := env.sky.sky_material as ProceduralSkyMaterial
			_day_sky_top = sky_mat.sky_top_color
			_day_sky_horizon = sky_mat.sky_horizon_color
			_day_ground_horizon = sky_mat.ground_horizon_color


func _update_street_hud() -> void:
	if _street_label == null or _street_panel == null or _player == null:
		return
	var found := ""
	if _city_gen != null and _city_gen.has_method("get_nearest_street_name"):
		var pxz := Vector2(_player.global_position.x, _player.global_position.z)
		found = str(_city_gen.call("get_nearest_street_name", pxz, 55.0))
	var display_name := found if not found.is_empty() else "Eskişehir Merkez"
	if display_name != _last_street_name:
		_last_street_name = display_name
		_street_label.text = "📍 %s" % display_name


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey):
		return
	var ke := event as InputEventKey
	if not ke.pressed or ke.echo:
		return

	var chat_open := _is_chat_open()
	var mp_open := (_mp_panel != null and _mp_panel.visible)

	if ke.keycode == KEY_ENTER or ke.keycode == KEY_KP_ENTER:
		if not chat_open and not mp_open:
			_open_chat()
			get_viewport().set_input_as_handled()
		return

	if ke.keycode == KEY_ESCAPE:
		if chat_open:
			_close_chat()
			get_viewport().set_input_as_handled()
		elif _memory_panel != null and _memory_panel.visible:
			_memory_panel.visible = false
			get_viewport().set_input_as_handled()
		elif mp_open:
			_set_mp_menu_open(false)
			get_viewport().set_input_as_handled()
		elif _garage_panel != null and _garage_panel.visible:
			_set_garage_open(false)
			get_viewport().set_input_as_handled()
		elif _wardrobe_panel != null and _wardrobe_panel.visible:
			_set_wardrobe_open(false)
			get_viewport().set_input_as_handled()
		elif _is_big_map:
			_set_big_map(false)
			get_viewport().set_input_as_handled()
		return

	if chat_open or mp_open:
		return

	if ke.physical_keycode == KEY_M:
		if _garage_panel != null and _garage_panel.visible:
			_set_garage_open(false)
		if _wardrobe_panel != null and _wardrobe_panel.visible:
			_set_wardrobe_open(false)
		_set_big_map(not _is_big_map)
		get_viewport().set_input_as_handled()
	elif ke.physical_keycode == KEY_B:
		_set_garage_open(not (_garage_panel != null and _garage_panel.visible))
		get_viewport().set_input_as_handled()
	elif ke.physical_keycode == KEY_U:
		_set_wardrobe_open(not (_wardrobe_panel != null and _wardrobe_panel.visible))
		get_viewport().set_input_as_handled()
	elif ke.physical_keycode == KEY_T:
		_cycle_time_of_day()
		get_viewport().set_input_as_handled()
	elif ke.physical_keycode == KEY_Y:
		_cycle_weather_mode()
		get_viewport().set_input_as_handled()
	elif ke.physical_keycode == KEY_P:
		_photo_mode = not _photo_mode
		visible = not _photo_mode
		get_viewport().set_input_as_handled()
	elif ke.physical_keycode == KEY_X:
		_toggle_city_audio()
		get_viewport().set_input_as_handled()
	elif ke.physical_keycode == KEY_O:
		if _touch_controls != null:
			_touch_controls.visible = not _touch_controls.visible
			_layout_all_ui()
		get_viewport().set_input_as_handled()
	elif ke.physical_keycode == KEY_G:
		_cycle_graphics_profile()
		get_viewport().set_input_as_handled()
	elif ke.keycode == KEY_F9:
		if _player != null and _player.has_method("trigger_new_year_celebration"):
			_player.call("trigger_new_year_celebration", true)
		get_viewport().set_input_as_handled()


func _connect_signals() -> void:
	if _city_gen != null and _city_gen.has_signal("city_data_ready"):
		_city_gen.connect("city_data_ready", _on_city_data_ready)

	if _player != null:
		if _player.has_signal("camera_preset_changed"):
			_player.connect("camera_preset_changed", _on_camera_preset_changed)
		if _player.has_signal("interaction_prompt_changed"):
			_player.connect("interaction_prompt_changed", _on_interaction_prompt_changed)
		if _player.has_method("get_current_preset_name") and _camera_label != null:
			_camera_label.text = "Kamera [C]: %s" % str(_player.call("get_current_preset_name"))

	if _mp != null:
		if _mp.has_signal("connection_status_changed"):
			_mp.connect("connection_status_changed", _on_mp_status_changed)
		if _mp.has_signal("remote_world_changed"):
			_mp.connect("remote_world_changed", _on_remote_world_changed)


func _on_mp_status_changed(status_text: String, is_conn: bool) -> void:
	if _mp_status_label != null:
		_mp_status_label.text = status_text
		_mp_status_label.add_theme_color_override("font_color", Color(0.55, 0.96, 0.68) if is_conn else Color(1.0, 0.82, 0.52))
	if _network_button != null:
		if _is_compact_or_touch():
			_network_button.text = "🌐 Bağlı" if is_conn else "🌐 Oda"
		else:
			_network_button.text = "🌐 Ağ: Bağlı" if is_conn else "🌐 Ağ / Oda"


func _on_remote_world_changed(new_time: int, new_weather: int) -> void:
	_time_mode = clampi(new_time, 0, 2)
	_auto_time_flow = false
	if _time_mode == TimeOfDay.DAY:
		_clock_hours = 10.5
	elif _time_mode == TimeOfDay.SUNSET:
		_clock_hours = 18.25
	else:
		_clock_hours = 20.5
	_apply_weather_mode(clampi(new_weather, 0, 2), false)
	_apply_graphics_profile(_graphics_mode)


func _set_mp_menu_open(opened: bool) -> void:
	if _mp_panel == null:
		return
	if opened:
		if _is_big_map:
			_set_big_map(false)
		if _garage_panel != null:
			_garage_panel.visible = false
		if _wardrobe_panel != null:
			_wardrobe_panel.visible = false
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_mp_panel.visible = opened
	if _player != null:
		_player.set("is_chat_open", opened or _is_chat_open())


func _select_role(role: String) -> void:
	_selected_role = role
	if _mp != null and _mp.has_method("set_local_role"):
		_mp.call("set_local_role", role)
	if _mp_role_ben_btn != null and _mp_role_sevgilim_btn != null:
		_mp_role_ben_btn.text = "✓ Sefer" if role == "ben" else "Sefer"
		_mp_role_sevgilim_btn.text = "✓ Müge" if role == "sevgilim" else "Müge"


func _on_city_data_ready(data: Dictionary) -> void:
	_map_data = data
	if _map_static != null:
		_map_static.set_map_data(data)
	if _map_dynamic != null:
		_map_dynamic.set_bounds(
			data.get("bounds_min", Vector2(-400, -480)),
			data.get("bounds_max", Vector2(400, 480))
		)
	_refresh_static_map_viewport()
	_update_street_hud()


func _on_camera_preset_changed(preset_name: String) -> void:
	if _camera_label != null:
		_camera_label.text = "Kamera [C]: %s" % preset_name


func _on_interaction_prompt_changed(prompt_text: String) -> void:
	if _prompt_panel == null or _prompt_label == null:
		return
	_prompt_label.text = prompt_text
	_prompt_panel.visible = not prompt_text.is_empty()


# --- Grafik Profili (G), Zaman Döngüsü (T) ve Hava Durumu (Y) ---

func _cycle_graphics_profile() -> void:
	_apply_graphics_profile((_graphics_mode + 1) % 2)


func _cycle_time_of_day() -> void:
	_time_mode = (_time_mode + 1) % 3
	if _time_mode == TimeOfDay.DAY:
		_set_clock_preset(10.5, false)
	elif _time_mode == TimeOfDay.SUNSET:
		_set_clock_preset(18.25, false)
	else:
		_set_clock_preset(20.5, false)


func _set_clock_preset(hours: float, auto_flow: bool) -> void:
	_clock_hours = fposmod(hours, 24.0)
	_auto_time_flow = auto_flow
	if _clock_hours >= 19.25 or _clock_hours < 6.0:
		_time_mode = TimeOfDay.NIGHT
	elif (_clock_hours >= 17.0 and _clock_hours < 19.25) or (_clock_hours >= 6.0 and _clock_hours < 7.5):
		_time_mode = TimeOfDay.SUNSET
	else:
		_time_mode = TimeOfDay.DAY
	if _time_auto_btn != null:
		_time_auto_btn.text = "✓ ⏱ Otomatik Akış" if _auto_time_flow else "⏱ Otomatik Akış"
	_apply_graphics_profile(_graphics_mode)
	_sync_partner_cold_state()
	if _mp != null and _mp.has_method("send_world_state"):
		_mp.call("send_world_state", _time_mode, _weather_mode)


func _toggle_auto_time_flow() -> void:
	_auto_time_flow = not _auto_time_flow
	if _time_auto_btn != null:
		_time_auto_btn.text = "✓ ⏱ Otomatik Akış" if _auto_time_flow else "⏱ Otomatik Akış"
	_update_clock_label()


func _format_clock_text() -> String:
	var total_mins := int(floor(_clock_hours * 60.0)) % 1440
	var hh := total_mins / 60
	var mm := total_mins % 60
	return "%02d:%02d" % [hh, mm]


func _update_clock_label() -> void:
	if _clock_button != null:
		_clock_button.text = "🕒 %s" % _format_clock_text()


func _get_night_factor() -> float:
	# 19:30 - 06:00 tam gece (18:30-19:30 ve 06:00-06:45 arası yumuşak geçiş)
	if _clock_hours >= 19.5 or _clock_hours < 6.0:
		return 1.0
	if _clock_hours >= 18.5:
		return clampf((_clock_hours - 18.5) / 1.0, 0.0, 1.0)
	if _clock_hours < 6.75:
		return clampf(1.0 - (_clock_hours - 6.0) / 0.75, 0.0, 1.0)
	return 0.0


func _get_sunset_factor() -> float:
	# Akşam gün batımı zirvesi ~18:15, sabah gün doğumu zirvesi ~06:30
	var eve := clampf(1.0 - absf(_clock_hours - 18.25) / 1.35, 0.0, 1.0)
	var dawn := clampf(1.0 - absf(_clock_hours - 6.5) / 1.1, 0.0, 1.0)
	return maxf(eve, dawn * 0.85)


func _apply_time_atmosphere() -> void:
	var is_high := (_graphics_mode == GraphicsMode.HIGH)
	var night_f := _get_night_factor()
	var sunset_f := _get_sunset_factor()
	var time_lit_level := clampf(night_f * 1.6 + sunset_f * 0.95, 0.0, 1.6)

	if night_f >= 0.7:
		_time_mode = TimeOfDay.NIGHT
	elif sunset_f >= 0.35:
		_time_mode = TimeOfDay.SUNSET
	else:
		_time_mode = TimeOfDay.DAY

	# Güneş açısı ve ışığı (saate göre yumuşak yay)
	if _sun != null:
		_sun.shadow_enabled = true
		var day_progress := clampf((_clock_hours - 6.0) / 13.0, 0.0, 1.0)
		var sun_elev_deg := -lerpf(8.0, 62.0, sin(day_progress * PI))
		var sun_azim_deg := lerpf(-78.0, 78.0, day_progress)
		var pitch_deg := lerpf(sun_elev_deg, -34.0, night_f)
		var yaw_deg := lerpf(sun_azim_deg, -38.0, night_f)
		_sun.transform.basis = Basis.from_euler(Vector3(deg_to_rad(pitch_deg), deg_to_rad(yaw_deg), 0.0))

		var day_col := Color(1.0, 0.96, 0.89)
		var sunset_col := Color(1.0, 0.64, 0.34)
		var night_col := Color(0.42, 0.56, 0.86)
		_sun.light_color = day_col.lerp(sunset_col, sunset_f).lerp(night_col, night_f)
		var day_energy := 1.24 if is_high else 1.14
		_sun.light_energy = lerpf(lerpf(day_energy, 1.28, sunset_f), 0.42, night_f)

	if _world_env != null and _world_env.environment != null:
		var env := _world_env.environment
		var sky_mat: ProceduralSkyMaterial = null
		if env.sky != null and env.sky.sky_material is ProceduralSkyMaterial:
			sky_mat = env.sky.sky_material as ProceduralSkyMaterial

		var sky_top := _day_sky_top.lerp(Color(0.18, 0.24, 0.44), sunset_f).lerp(Color(0.03, 0.05, 0.12), night_f)
		var sky_hor := _day_sky_horizon.lerp(Color(0.96, 0.56, 0.30), sunset_f).lerp(Color(0.09, 0.13, 0.24), night_f)
		var gnd_hor := _day_ground_horizon.lerp(Color(0.76, 0.46, 0.28), sunset_f).lerp(Color(0.06, 0.08, 0.14), night_f)
		if sky_mat != null:
			sky_mat.sky_top_color = sky_top
			sky_mat.sky_horizon_color = sky_hor
			sky_mat.ground_horizon_color = gnd_hor

		var amb_col := Color(0.56, 0.62, 0.70).lerp(Color(0.74, 0.50, 0.36), sunset_f).lerp(Color(0.24, 0.30, 0.46), night_f)
		env.ambient_light_color = amb_col
		env.ambient_light_energy = lerpf(lerpf(0.54, 0.58, sunset_f), 0.38, night_f)

		var fog_col := Color(0.75, 0.81, 0.87).lerp(Color(0.94, 0.58, 0.34), sunset_f).lerp(Color(0.08, 0.11, 0.20), night_f)
		if _weather_mode == WeatherMode.SNOW and night_f < 0.7:
			fog_col = fog_col.lerp(Color(0.84, 0.89, 0.96), 0.55)
		elif _weather_mode == WeatherMode.RAIN and night_f < 0.7:
			fog_col = fog_col.lerp(Color(0.54, 0.60, 0.68), 0.45)

		env.volumetric_fog_enabled = false
		env.fog_enabled = true
		env.fog_light_color = fog_col
		env.fog_sky_affect = lerpf(0.42, 0.50, maxf(sunset_f, night_f))
		var fog_scale := 0.65 if _weather_mode == WeatherMode.SNOW else (0.75 if _weather_mode == WeatherMode.RAIN else 1.0)
		env.fog_depth_begin = (220.0 if is_high else 110.0) * fog_scale
		env.fog_depth_end = (880.0 if is_high else 360.0) * fog_scale

		env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
		env.tonemap_exposure = lerpf(lerpf(1.02, 1.05, sunset_f), 1.08, night_f)
		var enable_glow := is_high or sunset_f > 0.25 or night_f > 0.25
		env.glow_enabled = enable_glow
		if enable_glow:
			env.glow_intensity = lerpf(lerpf(0.38, 0.50, sunset_f), 0.62, night_f)
			env.glow_strength = lerpf(0.78, 0.90, maxf(sunset_f, night_f))
			env.glow_bloom = lerpf(lerpf(0.10, 0.16, sunset_f), 0.22, night_f)
			env.glow_hdr_threshold = 0.80
		env.adjustment_enabled = is_high or sunset_f > 0.25
		if env.adjustment_enabled:
			env.adjustment_saturation = lerpf(1.15, 1.20, sunset_f)
			env.adjustment_contrast = 1.06
			env.adjustment_brightness = 1.02

	if _city_gen != null and _city_gen.has_method("set_time_lighting"):
		_city_gen.call("set_time_lighting", time_lit_level)

	if _living_city != null:
		if _living_city.has_method("set_time_lighting"):
			_living_city.call("set_time_lighting", time_lit_level)
		if _living_city.has_method("set_clock_hour"):
			_living_city.call("set_clock_hour", _clock_hours)
		if _living_city.has_method("set_night_factor"):
			_living_city.call("set_night_factor", night_f)

	if _car != null and _car.has_method("set_golden_hour_mode"):
		_car.call("set_golden_hour_mode", time_lit_level >= 0.45)

	if _city_audio != null and _city_audio.has_method("set_night_factor"):
		_city_audio.call("set_night_factor", night_f)

	if _partner != null and is_instance_valid(_partner) and _partner.has_method("set_environment_cold"):
		_partner.call("set_environment_cold", night_f >= 0.65 or _weather_mode == WeatherMode.SNOW)

	_update_clock_label()
	_update_env_status_label()


func _cycle_weather_mode() -> void:
	_apply_weather_mode((_weather_mode + 1) % 3, true)


func _toggle_city_audio() -> void:
	if _city_audio == null or not _city_audio.has_method("toggle_mute"):
		return
	_city_audio.call("toggle_mute")
	var muted: bool = bool(_city_audio.call("is_muted"))
	if _audio_button != null:
		if _is_compact_or_touch():
			_audio_button.text = "🔇" if muted else "🔊"
		else:
			_audio_button.text = "🔇 Ses [X]: Kapalı" if muted else "🔊 Ses [X]: Açık"


func _sync_partner_cold_state() -> void:
	var cold_env := (_time_mode == TimeOfDay.NIGHT) or (_weather_mode == WeatherMode.SNOW)
	if _partner != null and is_instance_valid(_partner) and _partner.has_method("set_environment_cold"):
		_partner.call("set_environment_cold", cold_env)
	if _city_audio != null and _city_audio.has_method("set_weather_active"):
		_city_audio.call("set_weather_active", _weather_mode != WeatherMode.CLEAR)
	_apply_graphics_profile(_graphics_mode)
	_update_env_status_label()


func _update_env_status_label() -> void:
	if _env_status_label == null:
		return
	var t_txt := "☀ Gündüz"
	if _time_mode == TimeOfDay.SUNSET:
		t_txt = "🌇 Gün Batımı"
	elif _time_mode == TimeOfDay.NIGHT:
		t_txt = "🌙 Gece"

	var w_txt := "Açık"
	if _weather_mode == WeatherMode.SNOW:
		w_txt = "❄ Kar Yağışı"
	elif _weather_mode == WeatherMode.RAIN:
		w_txt = "🌧 Hafif Yağmur"

	_env_status_label.text = "%s  |  %s" % [t_txt, w_txt]


func _setup_weather_particles() -> void:
	var parent_3d := get_parent()
	if parent_3d == null:
		return
	_weather_particles = CPUParticles3D.new()
	_weather_particles.name = "WeatherParticles"
	_weather_particles.emitting = false
	_weather_particles.amount = 140
	_weather_particles.lifetime = 3.2
	_weather_particles.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
	_weather_particles.emission_box_extents = Vector3(15.0, 1.0, 15.0)
	_weather_particles.direction = Vector3(0.0, -1.0, 0.0)
	_weather_particles.spread = 8.0
	_weather_particles.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent_3d.add_child.call_deferred(_weather_particles)

	_snow_mesh = BoxMesh.new()
	_snow_mesh.size = Vector3(0.09, 0.09, 0.09)
	var snow_mat := StandardMaterial3D.new()
	snow_mat.albedo_color = Color(0.96, 0.98, 1.0, 0.90)
	snow_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_snow_mesh.material = snow_mat

	_rain_mesh = BoxMesh.new()
	_rain_mesh.size = Vector3(0.025, 0.42, 0.025)
	var rain_mat := StandardMaterial3D.new()
	rain_mat.albedo_color = Color(0.72, 0.84, 0.96, 0.62)
	rain_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	rain_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_rain_mesh.material = rain_mat


func _apply_weather_mode(mode: int, broadcast_mp: bool = false) -> void:
	_weather_mode = mode
	if _weather_particles != null:
		if mode == WeatherMode.CLEAR:
			_weather_particles.emitting = false
		elif mode == WeatherMode.SNOW:
			_weather_particles.mesh = _snow_mesh
			_weather_particles.amount = 140
			_weather_particles.lifetime = 3.8
			_weather_particles.gravity = Vector3(0.25, -1.6, 0.15)
			_weather_particles.initial_velocity_min = 1.4
			_weather_particles.initial_velocity_max = 2.4
			_weather_particles.emitting = true
		else:
			_weather_particles.mesh = _rain_mesh
			_weather_particles.amount = 160
			_weather_particles.lifetime = 1.25
			_weather_particles.gravity = Vector3(0.0, -16.0, 0.0)
			_weather_particles.initial_velocity_min = 10.0
			_weather_particles.initial_velocity_max = 14.0
			_weather_particles.emitting = true
	_sync_partner_cold_state()
	if broadcast_mp and _mp != null and _mp.has_method("send_world_state"):
		_mp.call("send_world_state", _time_mode, _weather_mode)


func _apply_graphics_profile(mode: int) -> void:
	_graphics_mode = mode
	var is_high := (mode == GraphicsMode.HIGH)

	if _sun != null:
		_sun.shadow_enabled = true
		if is_high:
			_sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
			_sun.directional_shadow_max_distance = 330.0
			_sun.shadow_bias = 0.04
			_sun.shadow_blur = 0.80
		else:
			_sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
			_sun.directional_shadow_max_distance = 70.0
			_sun.shadow_bias = 0.08
			_sun.shadow_blur = 1.0

	if is_high:
		RenderingServer.directional_shadow_atlas_set_size(4096, true)
		RenderingServer.directional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_SOFT_MEDIUM)
	else:
		RenderingServer.directional_shadow_atlas_set_size(1024, true)
		RenderingServer.directional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_SOFT_VERY_LOW)

	if _player != null and _player.has_method("get_camera"):
		var cam := _player.call("get_camera") as Camera3D
		if cam != null:
			cam.far = 1200.0 if is_high else 450.0

	if _city_gen != null and _city_gen.has_method("set_trees_cast_shadow"):
		_city_gen.call("set_trees_cast_shadow", is_high)

	if _quality_button != null:
		if _is_compact_or_touch():
			_quality_button.text = "Grafik: Yüksek" if is_high else "Grafik: Akıcı"
		else:
			_quality_button.text = "Grafik [G]: Yüksek Kalite" if is_high else "Grafik [G]: Akıcı (GT 420M)"

	_apply_time_atmosphere()


# --- Sohbet Kutusu (Enter) ---

func _is_chat_open() -> bool:
	return _chat_panel != null and _chat_panel.visible


func _open_chat() -> void:
	if _is_big_map:
		_set_big_map(false)
	if _garage_panel != null and _garage_panel.visible:
		_set_garage_open(false)
	if _wardrobe_panel != null and _wardrobe_panel.visible:
		_set_wardrobe_open(false)
	_chat_panel.visible = true
	_chat_input.text = ""
	if _player != null:
		_player.set("is_chat_open", true)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_chat_input.grab_focus()


func _close_chat() -> void:
	_chat_panel.visible = false
	_chat_input.release_focus()
	if _player != null:
		_player.set("is_chat_open", false)


func _on_chat_submitted(text: String) -> void:
	var msg := text.strip_edges()
	_close_chat()
	if not msg.is_empty() and _player != null and _player.has_method("show_speech_bubble"):
		_player.call("show_speech_bubble", msg)


# --- Garaj Menüsü (B tuşu) ---

func _set_garage_open(opened: bool) -> void:
	if _garage_panel == null:
		return
	if opened and _is_big_map:
		_set_big_map(false)
	if opened and _wardrobe_panel != null and _wardrobe_panel.visible:
		_set_wardrobe_open(false)
	_garage_panel.visible = opened
	if opened:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		_refresh_garage_list()


# --- Gardırop Menüsü (U tuşu) ---

func _set_wardrobe_open(opened: bool) -> void:
	if _wardrobe_panel == null:
		return
	if opened and _is_big_map:
		_set_big_map(false)
	if opened and _garage_panel != null and _garage_panel.visible:
		_set_garage_open(false)
	_wardrobe_panel.visible = opened
	if opened:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		_refresh_wardrobe_lists()


func _refresh_wardrobe_lists() -> void:
	_populate_outfit_column(_wardrobe_player_list, _player)
	_populate_outfit_column(_wardrobe_partner_list, _partner)


func _populate_outfit_column(container: VBoxContainer, target_node: Node) -> void:
	if container == null or target_node == null or not target_node.has_method("get_outfit_entries"):
		return
	for ch in container.get_children():
		ch.queue_free()

	var entries: Array = target_node.call("get_outfit_entries")
	var active_id: String = str(target_node.call("get_active_outfit_id")) if target_node.has_method("get_active_outfit_id") else ""

	for entry in entries:
		var btn := Button.new()
		var eid := str(entry.get("id", ""))
		var prefix := "✓ " if eid == active_id else "   "
		btn.text = prefix + str(entry.get("label", "Kombin"))
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		btn.focus_mode = Control.FOCUS_NONE
		btn.add_theme_font_size_override("font_size", 12)
		var captured_entry: Dictionary = entry
		btn.pressed.connect(func() -> void:
			if target_node != null and target_node.has_method("select_outfit"):
				target_node.call("select_outfit", captured_entry)
				_refresh_wardrobe_lists()
		)
		container.add_child(btn)


func _refresh_garage_list() -> void:
	if _garage_list == null or _car == null or not _car.has_method("get_garage_entries"):
		return
	for ch in _garage_list.get_children():
		ch.queue_free()

	var entries: Array = _car.call("get_garage_entries")
	var active_id: String = str(_car.call("get_active_vehicle_id")) if _car.has_method("get_active_vehicle_id") else ""

	for entry in entries:
		var btn := Button.new()
		var eid := str(entry.get("id", ""))
		var prefix := "✓ " if eid == active_id else "   "
		btn.text = prefix + str(entry.get("label", "Araç"))
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		btn.focus_mode = Control.FOCUS_NONE
		btn.add_theme_font_size_override("font_size", 13)
		var captured_entry: Dictionary = entry
		btn.pressed.connect(func() -> void:
			if _car != null and _car.has_method("select_vehicle"):
				_car.call("select_vehicle", captured_entry)
				_refresh_garage_list()
		)
		_garage_list.add_child(btn)


# --- Mobil / Kompakt Ekran, Safe Area ve Duyarlı Yerleşim ---

func _is_compact_or_touch() -> bool:
	var vp := get_viewport().get_visible_rect().size
	return DisplayServer.is_touchscreen_available() or vp.x < 900.0


func _is_touch_active() -> bool:
	return _touch_controls != null and _touch_controls.visible


func _get_safe_insets() -> Dictionary:
	var default_pad := 14.0
	var left_pad := default_pad
	var top_pad := default_pad
	var right_pad := default_pad
	var bottom_pad := default_pad

	var vp := get_viewport().get_visible_rect().size
	var safe_rect := DisplayServer.get_display_safe_area()
	var screen_sz := DisplayServer.screen_get_size()
	if safe_rect.size.x > 0 and safe_rect.size.y > 0 and screen_sz.x > 0 and screen_sz.y > 0 and vp.x > 0.0 and vp.y > 0.0:
		var sx := vp.x / float(screen_sz.x)
		var sy := vp.y / float(screen_sz.y)
		var l := float(maxi(0, safe_rect.position.x)) * sx
		var t := float(maxi(0, safe_rect.position.y)) * sy
		var r := float(maxi(0, screen_sz.x - (safe_rect.position.x + safe_rect.size.x))) * sx
		var b := float(maxi(0, screen_sz.y - (safe_rect.position.y + safe_rect.size.y))) * sy
		left_pad = clampf(maxf(default_pad, l + 6.0), default_pad, 64.0)
		top_pad = clampf(maxf(default_pad, t + 6.0), default_pad, 64.0)
		right_pad = clampf(maxf(default_pad, r + 6.0), default_pad, 64.0)
		bottom_pad = clampf(maxf(default_pad, b + 6.0), default_pad, 56.0)
	return {
		"left": left_pad,
		"top": top_pad,
		"right": right_pad,
		"bottom": bottom_pad,
	}


func _toggle_controls_help() -> void:
	_show_controls_help = not _show_controls_help
	_update_controls_help_visibility()


func _update_controls_help_visibility() -> void:
	var compact := _is_compact_or_touch()
	if _help_button != null:
		_help_button.visible = not compact
		_help_button.text = "[✕] Tuşlar" if _show_controls_help else "[?] Tuşlar"
	if _controls_label != null:
		_controls_label.visible = (not compact) and _show_controls_help


func _update_top_button_labels() -> void:
	var compact := _is_compact_or_touch()
	var is_high := (_graphics_mode == GraphicsMode.HIGH)
	if _quality_button != null:
		if compact:
			_quality_button.text = "Grafik: Yüksek" if is_high else "Grafik: Akıcı"
		else:
			_quality_button.text = "Grafik [G]: Yüksek Kalite" if is_high else "Grafik [G]: Akıcı (GT 420M)"
	if _audio_button != null:
		var muted := false
		if _city_audio != null and _city_audio.has_method("is_muted"):
			muted = bool(_city_audio.call("is_muted"))
		if compact:
			_audio_button.text = "🔇" if muted else "🔊"
		else:
			_audio_button.text = "🔇 Ses [X]: Kapalı" if muted else "🔊 Ses [X]: Açık"
	if _network_button != null:
		var is_conn := _network_button.text.contains("Bağlı")
		if compact:
			_network_button.text = "🌐 Bağlı" if is_conn else "🌐 Oda"
		else:
			_network_button.text = "🌐 Ağ: Bağlı" if is_conn else "🌐 Ağ / Oda"


func _toggle_map_collapsed() -> void:
	if _is_big_map:
		_set_big_map(false)
		return
	_is_map_collapsed = not _is_map_collapsed
	_layout_map_panel()


# --- Mini / Büyük Harita ve Tıklayıp Işınlanma ---

func _set_big_map(expanded: bool) -> void:
	_is_big_map = expanded
	_backdrop.visible = expanded
	if expanded:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		if _is_compact_or_touch():
			_map_title_label.text = "HARİTA — Işınlanmak için dokun"
		else:
			_map_title_label.text = "ESKİŞEHİR HARİTASI — Işınlanmak için sol tıkla  |  [M] Kapat"
	else:
		_map_title_label.text = "Harita" if _is_compact_or_touch() else "Mini Harita [M]"
	_map_dynamic.is_big_map = expanded
	_layout_map_panel()
	_refresh_static_map_viewport()
	_map_dynamic.queue_redraw()


func _refresh_static_map_viewport() -> void:
	if _map_viewport == null or _map_static == null or _map_panel == null:
		return
	if _map_canvas_holder != null and not _map_canvas_holder.visible:
		return
	var target_w := maxi(64, int(_map_panel.size.x) - 16)
	var target_h := maxi(64, int(_map_panel.size.y) - 42)
	var target_sz := Vector2i(target_w, target_h)
	if _map_viewport.size != target_sz:
		_map_viewport.size = target_sz
	_map_static.size = Vector2(target_sz)
	_map_static.queue_redraw()
	_map_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE


func _on_map_teleport_clicked(world_xz: Vector2) -> void:
	if not _is_big_map:
		return
	if _player != null and _player.has_method("teleport_to"):
		_player.call("teleport_to", world_xz)
	_set_big_map(false)


func _layout_map_panel() -> void:
	if _map_panel == null:
		return
	var vp := get_viewport().get_visible_rect().size
	var insets := _get_safe_insets()
	var ins_l: float = float(insets["left"])
	var ins_t: float = float(insets["top"])
	var ins_r: float = float(insets["right"])
	var ins_b: float = float(insets["bottom"])
	var compact := _is_compact_or_touch()
	var collapsed := _is_map_collapsed and not _is_big_map

	if _map_canvas_holder != null:
		_map_canvas_holder.visible = not collapsed

	if _map_toggle_btn != null:
		if _is_big_map:
			_map_toggle_btn.text = "✕"
		elif collapsed:
			_map_toggle_btn.text = "🗺"
		else:
			_map_toggle_btn.text = "–"

	if _is_big_map:
		if compact:
			_map_title_label.text = "HARİTA — Işınlanmak için dokun"
		else:
			_map_title_label.text = "ESKİŞEHİR HARİTASI — Işınlanmak için sol tıkla  |  [M] Kapat"
		var avail_w := maxf(240.0, vp.x - ins_l - ins_r - 24.0)
		var avail_h := maxf(240.0, vp.y - ins_t - ins_b - 56.0)
		var side := clampf(minf(avail_w, avail_h), 240.0, 620.0)
		var panel_w := minf(side + 16.0, vp.x - ins_l - ins_r)
		var panel_h := minf(side + 44.0, vp.y - ins_t - ins_b)
		_map_panel.position = Vector2((vp.x - panel_w) * 0.5, (vp.y - panel_h) * 0.5)
		_map_panel.size = Vector2(panel_w, panel_h)
	elif collapsed:
		_map_title_label.text = "Harita"
		var panel_w := 104.0
		var panel_h := 36.0
		_map_panel.position = Vector2(vp.x - panel_w - ins_r, ins_t)
		_map_panel.size = Vector2(panel_w, panel_h)
	else:
		_map_title_label.text = "Harita" if compact else "Mini Harita [M]"
		var side := clampf(minf(vp.x * 0.28, vp.y * 0.30), 136.0, 156.0) if compact else 216.0
		var panel_w := side + 12.0
		var panel_h := side + 38.0
		_map_panel.position = Vector2(vp.x - panel_w - ins_r, ins_t)
		_map_panel.size = Vector2(panel_w, panel_h)

	if not collapsed:
		_refresh_static_map_viewport()
		if _map_dynamic != null:
			_map_dynamic.queue_redraw()


func _layout_all_ui() -> void:
	var vp := get_viewport().get_visible_rect().size
	if vp.x <= 1.0 or vp.y <= 1.0:
		return
	var insets := _get_safe_insets()
	var ins_l: float = float(insets["left"])
	var ins_t: float = float(insets["top"])
	var ins_r: float = float(insets["right"])
	var ins_b: float = float(insets["bottom"])
	var compact := _is_compact_or_touch()
	var touch_on := _is_touch_active()
	var is_portrait := vp.x < vp.y

	# 1) Sol üst HUD ve Tuşlar rehberi
	if _top_left != null:
		_top_left.position = Vector2(ins_l, ins_t)
	_update_top_button_labels()
	_update_controls_help_visibility()

	# 2) Mini / Büyük Harita
	_layout_map_panel()

	# 3) Üst orta cadde adı şeridi (dar ekranlarda buton/harita ile çakışmasın)
	if _street_panel != null:
		var st_w: float
		var st_h: float
		var st_top: float
		if not compact:
			st_w = minf(340.0, maxf(180.0, vp.x - 560.0))
			st_h = 34.0
			st_top = ins_t
			if _street_label != null:
				_street_label.add_theme_font_size_override("font_size", 14)
		elif vp.x >= 640.0:
			st_w = minf(240.0, maxf(150.0, vp.x - 410.0))
			st_h = 30.0
			st_top = ins_t
			if _street_label != null:
				_street_label.add_theme_font_size_override("font_size", 12)
		else:
			st_w = minf(250.0, vp.x - ins_l - ins_r - 16.0)
			st_h = 28.0
			st_top = ins_t + 84.0
			if _street_label != null:
				_street_label.add_theme_font_size_override("font_size", 12)
		_street_panel.anchor_left = 0.5
		_street_panel.anchor_right = 0.5
		_street_panel.anchor_top = 0.0
		_street_panel.anchor_bottom = 0.0
		_street_panel.offset_left = -st_w * 0.5
		_street_panel.offset_right = st_w * 0.5
		_street_panel.offset_top = st_top
		_street_panel.offset_bottom = st_top + st_h

	# 4) Etkileşim uyarısı (_prompt_panel)
	if _prompt_panel != null:
		var pr_w := minf(500.0, vp.x - ins_l - ins_r - 16.0)
		var pr_h := 40.0 if not compact else 36.0
		var pr_bottom_gap: float = ins_b + 60.0
		if touch_on:
			pr_bottom_gap = ins_b + (168.0 if is_portrait else 88.0)
		_prompt_panel.anchor_left = 0.5
		_prompt_panel.anchor_right = 0.5
		_prompt_panel.anchor_top = 1.0
		_prompt_panel.anchor_bottom = 1.0
		_prompt_panel.offset_left = -pr_w * 0.5
		_prompt_panel.offset_right = pr_w * 0.5
		_prompt_panel.offset_bottom = -pr_bottom_gap
		_prompt_panel.offset_top = -(pr_bottom_gap + pr_h)
		if _prompt_label != null:
			_prompt_label.add_theme_font_size_override("font_size", 13 if compact else 15)

	# 5) Sürüş HUD'ı (_drive_hud_panel) — dokunmatikte aksiyon butonlarıyla çakışmasın
	if _drive_hud_panel != null:
		if touch_on or compact:
			var dh_w := minf(250.0, vp.x - ins_l - ins_r - 16.0)
			var dh_h := 104.0
			var dh_bottom: float = ins_b + (186.0 if is_portrait else 8.0)
			_drive_hud_panel.anchor_left = 0.5
			_drive_hud_panel.anchor_right = 0.5
			_drive_hud_panel.anchor_top = 1.0
			_drive_hud_panel.anchor_bottom = 1.0
			_drive_hud_panel.offset_left = -dh_w * 0.5
			_drive_hud_panel.offset_right = dh_w * 0.5
			_drive_hud_panel.offset_bottom = -dh_bottom
			_drive_hud_panel.offset_top = -(dh_bottom + dh_h)
		else:
			_drive_hud_panel.anchor_left = 1.0
			_drive_hud_panel.anchor_right = 1.0
			_drive_hud_panel.anchor_top = 1.0
			_drive_hud_panel.anchor_bottom = 1.0
			_drive_hud_panel.offset_right = -ins_r
			_drive_hud_panel.offset_left = -(ins_r + 252.0)
			_drive_hud_panel.offset_bottom = -ins_b
			_drive_hud_panel.offset_top = -(ins_b + 118.0)

	# 6) Sohbet kutusu (_chat_panel)
	if _chat_panel != null:
		var ch_w := minf(460.0, vp.x - ins_l - ins_r - 12.0)
		var ch_bottom: float = ins_b + 4.0
		_chat_panel.anchor_left = 0.5
		_chat_panel.anchor_right = 0.5
		_chat_panel.anchor_top = 1.0
		_chat_panel.anchor_bottom = 1.0
		_chat_panel.offset_left = -ch_w * 0.5
		_chat_panel.offset_right = ch_w * 0.5
		_chat_panel.offset_bottom = -ch_bottom
		_chat_panel.offset_top = -(ch_bottom + 46.0)

	# 7) Açılır ortalı paneller (_mp_panel, _garage_panel, _wardrobe_panel)
	var max_w := maxf(240.0, vp.x - ins_l - ins_r - 12.0)
	var max_h := maxf(200.0, vp.y - ins_t - ins_b - 12.0)

	if _mp_panel != null:
		var w := minf(450.0, max_w)
		var h := minf(390.0, max_h)
		_mp_panel.offset_left = -w * 0.5
		_mp_panel.offset_right = w * 0.5
		_mp_panel.offset_top = -h * 0.5
		_mp_panel.offset_bottom = h * 0.5

	if _garage_panel != null:
		var w := minf(360.0, max_w)
		var h := minf(300.0, max_h)
		_garage_panel.offset_left = -w * 0.5
		_garage_panel.offset_right = w * 0.5
		_garage_panel.offset_top = -h * 0.5
		_garage_panel.offset_bottom = h * 0.5

	if _wardrobe_panel != null:
		var w := minf(460.0, max_w)
		var h := minf(330.0, max_h)
		_wardrobe_panel.offset_left = -w * 0.5
		_wardrobe_panel.offset_right = w * 0.5
		_wardrobe_panel.offset_top = -h * 0.5
		_wardrobe_panel.offset_bottom = h * 0.5

	if _memory_panel != null:
		var w := minf(430.0, max_w)
		var h := minf(210.0, max_h)
		_memory_panel.offset_left = -w * 0.5
		_memory_panel.offset_right = w * 0.5
		_memory_panel.offset_top = -h * 0.5
		_memory_panel.offset_bottom = h * 0.5

	if _boat_toggle_btn != null:
		var bw := minf(240.0, vp.x - ins_l - ins_r - 20.0)
		var b_bot: float = ins_b + (214.0 if (touch_on and is_portrait) else 120.0)
		_boat_toggle_btn.anchor_left = 0.5
		_boat_toggle_btn.anchor_right = 0.5
		_boat_toggle_btn.anchor_top = 1.0
		_boat_toggle_btn.anchor_bottom = 1.0
		_boat_toggle_btn.offset_left = -bw * 0.5
		_boat_toggle_btn.offset_right = bw * 0.5
		_boat_toggle_btn.offset_bottom = -b_bot
		_boat_toggle_btn.offset_top = -(b_bot + 38.0)


func _try_connect_magic_world() -> void:
	if _living_city == null or not _living_city.has_method("get_magic_world"):
		return
	var mw: Node = _living_city.call("get_magic_world")
	if mw == null:
		return
	_magic_world_connected = true
	if mw.has_signal("memory_card_requested"):
		mw.connect("memory_card_requested", _on_memory_card_requested)
	if mw.has_signal("boat_ride_state_changed"):
		mw.connect("boat_ride_state_changed", _on_boat_ride_state_changed)
	if mw.has_method("set_night_factor"):
		mw.call("set_night_factor", _get_night_factor())


func _try_connect_winter_event() -> void:
	if _living_city == null or not _living_city.has_method("get_winter_event"):
		return
	var we: Node = _living_city.call("get_winter_event")
	if we == null:
		return
	_winter_event_connected = true
	if we.has_signal("new_year_card_requested"):
		we.connect("new_year_card_requested", _on_memory_card_requested)
	if we.has_signal("countdown_updated"):
		we.connect("countdown_updated", _on_countdown_updated)


func _on_countdown_updated(text_str: String, active: bool) -> void:
	if _countdown_label == null:
		return
	_countdown_label.text = text_str
	_countdown_label.visible = active and not text_str.is_empty()


func _on_memory_card_requested(title: String, body: String) -> void:
	if _memory_panel == null:
		return
	_memory_title_lbl.text = "✨ " + title
	_memory_body_lbl.text = body
	_memory_panel.visible = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _on_boat_ride_state_changed(riding: bool, mode_name: String) -> void:
	if _boat_toggle_btn == null:
		return
	_boat_toggle_btn.visible = riding
	_boat_toggle_btn.text = "%s  (Değiştir)" % mode_name


# --- UI Oluşturma ---

func _make_panel_style(bg: Color, border: Color, radius: int = 8) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(radius)
	sb.content_margin_left = 8
	sb.content_margin_right = 8
	sb.content_margin_top = 6
	sb.content_margin_bottom = 6
	return sb


func _build_ui() -> void:
	# Büyük harita arka karartması
	_backdrop = ColorRect.new()
	_backdrop.name = "BigMapBackdrop"
	_backdrop.color = Color(0.03, 0.05, 0.08, 0.52)
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.visible = false
	_backdrop.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventMouseButton and (ev as InputEventMouseButton).pressed:
			_set_big_map(false)
	)
	add_child(_backdrop)

	# Sol üst: Grafik profili butonu + kısa durum çubuğu
	_top_left = VBoxContainer.new()
	_top_left.position = Vector2(14.0, 14.0)
	_top_left.add_theme_constant_override("separation", 6)
	add_child(_top_left)

	_top_btns = HBoxContainer.new()
	_top_btns.add_theme_constant_override("separation", 6)
	_top_left.add_child(_top_btns)

	_quality_button = Button.new()
	_quality_button.text = "Grafik [G]: Akıcı (GT 420M)"
	_quality_button.focus_mode = Control.FOCUS_NONE
	_quality_button.add_theme_font_size_override("font_size", 12)
	_quality_button.pressed.connect(_cycle_graphics_profile)
	_top_btns.add_child(_quality_button)

	_audio_button = Button.new()
	_audio_button.text = "🔊 Ses [X]: Açık"
	_audio_button.focus_mode = Control.FOCUS_NONE
	_audio_button.add_theme_font_size_override("font_size", 12)
	_audio_button.pressed.connect(_toggle_city_audio)
	_top_btns.add_child(_audio_button)

	_network_button = Button.new()
	_network_button.text = "🌐 Ağ / Oda"
	_network_button.focus_mode = Control.FOCUS_NONE
	_network_button.add_theme_font_size_override("font_size", 12)
	_network_button.pressed.connect(func() -> void:
		_set_mp_menu_open(not (_mp_panel != null and _mp_panel.visible))
	)
	_top_btns.add_child(_network_button)

	_clock_button = Button.new()
	_clock_button.text = "🕒 16:30"
	_clock_button.focus_mode = Control.FOCUS_NONE
	_clock_button.add_theme_font_size_override("font_size", 12)
	_clock_button.pressed.connect(func() -> void:
		if _time_popover != null:
			_time_popover.visible = not _time_popover.visible
	)
	_top_btns.add_child(_clock_button)

	if WinterEventScript.WINTER_EVENT_ENABLED:
		_new_year_btn = Button.new()
		_new_year_btn.text = "🎆 2027"
		_new_year_btn.focus_mode = Control.FOCUS_NONE
		_new_year_btn.add_theme_font_size_override("font_size", 12)
		_new_year_btn.pressed.connect(func() -> void:
			if _player != null and _player.has_method("trigger_new_year_celebration"):
				_player.call("trigger_new_year_celebration", true)
		)
		_top_btns.add_child(_new_year_btn)

	_help_button = Button.new()
	_help_button.text = "[?] Tuşlar"
	_help_button.focus_mode = Control.FOCUS_NONE
	_help_button.add_theme_font_size_override("font_size", 12)
	_help_button.pressed.connect(_toggle_controls_help)
	_top_btns.add_child(_help_button)

	# Tek tıkla açılıp kapanan sade 24 saat kontrol çubuğu (mobil dostu)
	_time_popover = PanelContainer.new()
	_time_popover.name = "TimePopover"
	_time_popover.visible = false
	_time_popover.add_theme_stylebox_override("panel", _make_panel_style(Color(0.07, 0.10, 0.15, 0.90), Color(0.96, 0.80, 0.42, 0.55), 8))
	_top_left.add_child(_time_popover)

	var tp_hb := HBoxContainer.new()
	tp_hb.add_theme_constant_override("separation", 4)
	_time_popover.add_child(tp_hb)

	var btn_morning := Button.new()
	btn_morning.text = "☀ 10:30"
	btn_morning.focus_mode = Control.FOCUS_NONE
	btn_morning.add_theme_font_size_override("font_size", 11)
	btn_morning.pressed.connect(func() -> void:
		_set_clock_preset(10.5, false)
		_time_popover.visible = false
	)
	tp_hb.add_child(btn_morning)

	var btn_sunset := Button.new()
	btn_sunset.text = "🌇 18:15"
	btn_sunset.focus_mode = Control.FOCUS_NONE
	btn_sunset.add_theme_font_size_override("font_size", 11)
	btn_sunset.pressed.connect(func() -> void:
		_set_clock_preset(18.25, false)
		_time_popover.visible = false
	)
	tp_hb.add_child(btn_sunset)

	var btn_night := Button.new()
	btn_night.text = "🌙 20:30"
	btn_night.focus_mode = Control.FOCUS_NONE
	btn_night.add_theme_font_size_override("font_size", 11)
	btn_night.pressed.connect(func() -> void:
		_set_clock_preset(20.5, false)
		_time_popover.visible = false
	)
	tp_hb.add_child(btn_night)

	_time_auto_btn = Button.new()
	_time_auto_btn.text = "✓ ⏱ Otomatik Akış"
	_time_auto_btn.focus_mode = Control.FOCUS_NONE
	_time_auto_btn.add_theme_font_size_override("font_size", 11)
	_time_auto_btn.pressed.connect(func() -> void:
		_toggle_auto_time_flow()
		_time_popover.visible = false
	)
	tp_hb.add_child(_time_auto_btn)

	# Üst orta: Dinamik cadde / sokak ismi şeridi
	_street_panel = PanelContainer.new()
	_street_panel.name = "StreetHudPanel"
	_street_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_street_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.07, 0.10, 0.14, 0.78), Color(0.55, 0.78, 0.98, 0.35), 14))
	_street_panel.anchor_left = 0.5
	_street_panel.anchor_right = 0.5
	_street_panel.anchor_top = 0.0
	_street_panel.anchor_bottom = 0.0
	_street_panel.offset_left = -170.0
	_street_panel.offset_right = 170.0
	_street_panel.offset_top = 14.0
	_street_panel.offset_bottom = 48.0
	add_child(_street_panel)

	_street_label = Label.new()
	_street_label.text = "📍 Eskişehir Merkez"
	_street_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_street_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_street_label.add_theme_font_size_override("font_size", 14)
	_street_label.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
	_street_panel.add_child(_street_label)

	_info_panel = PanelContainer.new()
	_info_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.08, 0.10, 0.13, 0.72), Color(1, 1, 1, 0.15), 6))
	_top_left.add_child(_info_panel)

	var info_vbox := VBoxContainer.new()
	info_vbox.add_theme_constant_override("separation", 2)
	_info_panel.add_child(info_vbox)

	_camera_label = Label.new()
	_camera_label.text = "Kamera [C]: Sanalika İzometrik"
	_camera_label.add_theme_font_size_override("font_size", 12)
	_camera_label.add_theme_color_override("font_color", Color(0.95, 0.96, 0.98))
	info_vbox.add_child(_camera_label)

	_env_status_label = Label.new()
	_env_status_label.text = "☀ Gündüz  |  Açık"
	_env_status_label.add_theme_font_size_override("font_size", 12)
	_env_status_label.add_theme_color_override("font_color", Color(1.0, 0.90, 0.64))
	info_vbox.add_child(_env_status_label)

	_controls_label = Label.new()
	_controls_label.text = "WASD: Yürü/Sür | C: Kamera | M: Harita | B: Garaj | U: Gardırop | E: Etkileşim | F: Araba | V: Çağır\nH/K: Sarıl-Öp | [L] Kucağına Al | [T] Zaman | [Y] Hava | [P] Fotoğraf | [X] Ses | [O] Mobil | R/N: Radyo"
	_controls_label.add_theme_font_size_override("font_size", 11)
	_controls_label.add_theme_color_override("font_color", Color(0.78, 0.82, 0.88))
	_controls_label.visible = false
	info_vbox.add_child(_controls_label)

	# Sağ üst (M ile ortada büyüyen): Mini / Büyük Harita Paneli
	_map_panel = PanelContainer.new()
	_map_panel.name = "MapPanel"
	_map_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.07, 0.09, 0.12, 0.88), Color(0.45, 0.72, 0.96, 0.45), 8))
	add_child(_map_panel)

	var map_vbox := VBoxContainer.new()
	map_vbox.add_theme_constant_override("separation", 4)
	_map_panel.add_child(map_vbox)

	var map_header := HBoxContainer.new()
	map_header.add_theme_constant_override("separation", 4)
	map_vbox.add_child(map_header)

	_map_title_label = Label.new()
	_map_title_label.text = "Mini Harita [M]"
	_map_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_map_title_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_map_title_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_map_title_label.add_theme_font_size_override("font_size", 12)
	_map_title_label.add_theme_color_override("font_color", Color(0.92, 0.95, 1.0))
	map_header.add_child(_map_title_label)

	_map_toggle_btn = Button.new()
	_map_toggle_btn.text = "–"
	_map_toggle_btn.custom_minimum_size = Vector2(26.0, 22.0)
	_map_toggle_btn.focus_mode = Control.FOCUS_NONE
	_map_toggle_btn.add_theme_font_size_override("font_size", 12)
	_map_toggle_btn.pressed.connect(_toggle_map_collapsed)
	map_header.add_child(_map_toggle_btn)

	_map_canvas_holder = Control.new()
	_map_canvas_holder.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_map_canvas_holder.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_map_canvas_holder.clip_contents = true
	map_vbox.add_child(_map_canvas_holder)

	# Statik OSM harita katmanı tek karelik SubViewport (UPDATE_ONCE) ile önbelleklenir -> her karede 1 draw call
	_map_viewport = SubViewport.new()
	_map_viewport.name = "StaticMapViewport"
	_map_viewport.disable_3d = true
	_map_viewport.transparent_bg = false
	_map_viewport.size = Vector2i(216, 216)
	_map_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	_map_canvas_holder.add_child(_map_viewport)

	_map_static = _MapStaticCanvas.new()
	_map_static.size = Vector2(216.0, 216.0)
	_map_static.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_map_viewport.add_child(_map_static)

	_map_texture_rect = TextureRect.new()
	_map_texture_rect.name = "StaticMapTexture"
	_map_texture_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_map_texture_rect.stretch_mode = TextureRect.STRETCH_SCALE
	_map_texture_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_map_texture_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_map_texture_rect.texture = _map_viewport.get_texture()
	_map_canvas_holder.add_child(_map_texture_rect)

	_map_dynamic = _MapDynamicCanvas.new()
	_map_dynamic.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_map_dynamic.mouse_filter = Control.MOUSE_FILTER_STOP
	_map_dynamic.teleport_requested.connect(_on_map_teleport_clicked)
	_map_dynamic.mini_map_clicked.connect(func() -> void:
		if not _is_big_map:
			_set_big_map(true)
	)
	_map_canvas_holder.add_child(_map_dynamic)

	# Alt orta üstü: "[E] Otur" / "[E] Kalk" etkileşim uyarısı
	_prompt_panel = PanelContainer.new()
	_prompt_panel.visible = false
	_prompt_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.08, 0.11, 0.15, 0.86), Color(0.96, 0.82, 0.42, 0.85), 10))
	_prompt_panel.anchor_left = 0.5
	_prompt_panel.anchor_right = 0.5
	_prompt_panel.anchor_top = 1.0
	_prompt_panel.anchor_bottom = 1.0
	_prompt_panel.offset_left = -260.0
	_prompt_panel.offset_right = 260.0
	_prompt_panel.offset_top = -112.0
	_prompt_panel.offset_bottom = -74.0
	add_child(_prompt_panel)

	_prompt_label = Label.new()
	_prompt_label.text = "[E] Otur"
	_prompt_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_prompt_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_prompt_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_prompt_label.add_theme_font_size_override("font_size", 15)
	_prompt_label.add_theme_color_override("font_color", Color(1.0, 0.95, 0.78))
	_prompt_panel.add_child(_prompt_label)

	# Sağ alt: Sadece araçtayken görünen radyo + sürüş hız göstergesi HUD'ı
	_drive_hud_panel = PanelContainer.new()
	_drive_hud_panel.name = "DrivingHudPanel"
	_drive_hud_panel.visible = false
	_drive_hud_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_drive_hud_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.06, 0.08, 0.12, 0.86), Color(0.95, 0.76, 0.18, 0.70), 10))
	_drive_hud_panel.anchor_left = 1.0
	_drive_hud_panel.anchor_right = 1.0
	_drive_hud_panel.anchor_top = 1.0
	_drive_hud_panel.anchor_bottom = 1.0
	_drive_hud_panel.offset_left = -268.0
	_drive_hud_panel.offset_right = -16.0
	_drive_hud_panel.offset_top = -134.0
	_drive_hud_panel.offset_bottom = -16.0
	add_child(_drive_hud_panel)

	var drive_vbox := VBoxContainer.new()
	drive_vbox.add_theme_constant_override("separation", 4)
	_drive_hud_panel.add_child(drive_vbox)

	_radio_label = Label.new()
	_radio_label.text = "Radyo: assets/music klasörüne .mp3 ekle"
	_radio_label.add_theme_font_size_override("font_size", 11)
	_radio_label.add_theme_color_override("font_color", Color(0.62, 0.88, 1.0))
	drive_vbox.add_child(_radio_label)

	var drive_top := HBoxContainer.new()
	drive_top.add_theme_constant_override("separation", 10)
	drive_vbox.add_child(drive_top)

	_speed_label = Label.new()
	_speed_label.text = "0 km/s"
	_speed_label.add_theme_font_size_override("font_size", 24)
	_speed_label.add_theme_color_override("font_color", Color(1.0, 0.96, 0.84))
	drive_top.add_child(_speed_label)

	_gear_label = Label.new()
	_gear_label.text = "Vites: N"
	_gear_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_gear_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_gear_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_gear_label.add_theme_font_size_override("font_size", 14)
	_gear_label.add_theme_color_override("font_color", Color(0.95, 0.78, 0.26))
	drive_top.add_child(_gear_label)

	_handbrake_label = Label.new()
	_handbrake_label.text = "● EL FRENİ"
	_handbrake_label.visible = false
	_handbrake_label.add_theme_font_size_override("font_size", 12)
	_handbrake_label.add_theme_color_override("font_color", Color(1.0, 0.30, 0.24))
	drive_vbox.add_child(_handbrake_label)

	var drive_hint := Label.new()
	drive_hint.text = "26 ESK 26 | Space: Drift | [B] Garaj | [F] İn"
	drive_hint.add_theme_font_size_override("font_size", 11)
	drive_hint.add_theme_color_override("font_color", Color(0.76, 0.82, 0.88))
	drive_vbox.add_child(drive_hint)

	# Ekran ortası: [B] Garaj Menüsü paneli
	_garage_panel = PanelContainer.new()
	_garage_panel.name = "GaragePanel"
	_garage_panel.visible = false
	_garage_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.07, 0.09, 0.13, 0.92), Color(0.95, 0.76, 0.22, 0.75), 10))
	_garage_panel.anchor_left = 0.5
	_garage_panel.anchor_right = 0.5
	_garage_panel.anchor_top = 0.5
	_garage_panel.anchor_bottom = 0.5
	_garage_panel.offset_left = -180.0
	_garage_panel.offset_right = 180.0
	_garage_panel.offset_top = -150.0
	_garage_panel.offset_bottom = 150.0
	add_child(_garage_panel)

	var garage_vbox := VBoxContainer.new()
	garage_vbox.add_theme_constant_override("separation", 8)
	_garage_panel.add_child(garage_vbox)

	var garage_title := Label.new()
	garage_title.text = "🚗 GARAJ — Araç Seçimi  [B / Esc: Kapat]"
	garage_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	garage_title.add_theme_font_size_override("font_size", 14)
	garage_title.add_theme_color_override("font_color", Color(1.0, 0.94, 0.76))
	garage_vbox.add_child(garage_title)

	var garage_scroll := ScrollContainer.new()
	garage_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	garage_vbox.add_child(garage_scroll)

	_garage_list = VBoxContainer.new()
	_garage_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_garage_list.add_theme_constant_override("separation", 5)
	garage_scroll.add_child(_garage_list)

	var garage_tip := Label.new()
	garage_tip.text = "İpucu: Kendi .glb aracını assets/vehicles/ klasörüne ekle"
	garage_tip.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	garage_tip.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	garage_tip.add_theme_font_size_override("font_size", 11)
	garage_tip.add_theme_color_override("font_color", Color(0.72, 0.78, 0.86))
	garage_vbox.add_child(garage_tip)

	# Ekran ortası: [U] Gardırop Menüsü paneli (Oyuncu + Partner .glb kombinleri)
	_wardrobe_panel = PanelContainer.new()
	_wardrobe_panel.name = "WardrobePanel"
	_wardrobe_panel.visible = false
	_wardrobe_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.07, 0.09, 0.13, 0.92), Color(0.92, 0.42, 0.62, 0.75), 10))
	_wardrobe_panel.anchor_left = 0.5
	_wardrobe_panel.anchor_right = 0.5
	_wardrobe_panel.anchor_top = 0.5
	_wardrobe_panel.anchor_bottom = 0.5
	_wardrobe_panel.offset_left = -230.0
	_wardrobe_panel.offset_right = 230.0
	_wardrobe_panel.offset_top = -155.0
	_wardrobe_panel.offset_bottom = 155.0
	add_child(_wardrobe_panel)

	var wardrobe_scroll := ScrollContainer.new()
	wardrobe_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	wardrobe_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	wardrobe_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_wardrobe_panel.add_child(wardrobe_scroll)

	var wardrobe_vbox := VBoxContainer.new()
	wardrobe_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	wardrobe_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	wardrobe_vbox.add_theme_constant_override("separation", 8)
	wardrobe_scroll.add_child(wardrobe_vbox)

	var wardrobe_title := Label.new()
	wardrobe_title.text = "👔 GARDIROP — Kombin Seçimi  [U / Esc: Kapat]"
	wardrobe_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	wardrobe_title.add_theme_font_size_override("font_size", 14)
	wardrobe_title.add_theme_color_override("font_color", Color(1.0, 0.92, 0.96))
	wardrobe_vbox.add_child(wardrobe_title)

	var cols := HBoxContainer.new()
	cols.size_flags_vertical = Control.SIZE_EXPAND_FILL
	cols.add_theme_constant_override("separation", 12)
	wardrobe_vbox.add_child(cols)

	# Sol sütun: Sefer (ben*.glb)
	var col_p := VBoxContainer.new()
	col_p.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col_p.add_theme_constant_override("separation", 5)
	cols.add_child(col_p)
	var lbl_p := Label.new()
	lbl_p.text = "Sefer (ben*.glb)"
	lbl_p.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl_p.add_theme_font_size_override("font_size", 12)
	lbl_p.add_theme_color_override("font_color", Color(0.68, 0.86, 1.0))
	col_p.add_child(lbl_p)
	var sc_p := ScrollContainer.new()
	sc_p.size_flags_vertical = Control.SIZE_EXPAND_FILL
	col_p.add_child(sc_p)
	_wardrobe_player_list = VBoxContainer.new()
	_wardrobe_player_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_wardrobe_player_list.add_theme_constant_override("separation", 4)
	sc_p.add_child(_wardrobe_player_list)

	# Sağ sütun: Müge (sevgilim*.glb)
	var col_s := VBoxContainer.new()
	col_s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col_s.add_theme_constant_override("separation", 5)
	cols.add_child(col_s)
	var lbl_s := Label.new()
	lbl_s.text = "Müge (sevgilim*.glb)"
	lbl_s.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl_s.add_theme_font_size_override("font_size", 12)
	lbl_s.add_theme_color_override("font_color", Color(1.0, 0.72, 0.84))
	col_s.add_child(lbl_s)
	var sc_s := ScrollContainer.new()
	sc_s.size_flags_vertical = Control.SIZE_EXPAND_FILL
	col_s.add_child(sc_s)
	_wardrobe_partner_list = VBoxContainer.new()
	_wardrobe_partner_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_wardrobe_partner_list.add_theme_constant_override("separation", 4)
	sc_s.add_child(_wardrobe_partner_list)

	var wardrobe_tip := Label.new()
	wardrobe_tip.text = "İpucu: ben_2.glb / sevgilim_2.glb gibi dosyaları assets/avatars/ klasörüne ekle"
	wardrobe_tip.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	wardrobe_tip.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	wardrobe_tip.add_theme_font_size_override("font_size", 11)
	wardrobe_tip.add_theme_color_override("font_color", Color(0.72, 0.78, 0.86))
	wardrobe_vbox.add_child(wardrobe_tip)

	# Alt orta: Enter ile açılan Sanalika tarzı sohbet kutusu
	_chat_panel = PanelContainer.new()
	_chat_panel.visible = false
	_chat_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.07, 0.09, 0.12, 0.90), Color(0.45, 0.74, 0.98, 0.75), 8))
	_chat_panel.anchor_left = 0.5
	_chat_panel.anchor_right = 0.5
	_chat_panel.anchor_top = 1.0
	_chat_panel.anchor_bottom = 1.0
	_chat_panel.offset_left = -230.0
	_chat_panel.offset_right = 230.0
	_chat_panel.offset_top = -62.0
	_chat_panel.offset_bottom = -16.0
	add_child(_chat_panel)

	_chat_input = LineEdit.new()
	_chat_input.placeholder_text = "Mesaj yaz... (Gönder: Enter | İptal: Esc)"
	_chat_input.max_length = 140
	_chat_input.add_theme_font_size_override("font_size", 14)
	_chat_input.text_submitted.connect(_on_chat_submitted)
	_chat_panel.add_child(_chat_input)

	# Mobil & Tablet Dokunmatik Kontroller (dokunmatik cihazda otomatik, PC'de [O] ile aç/kapa)
	_touch_controls = TouchControlsScript.new()
	_touch_controls.name = "TouchControls"
	_touch_controls.connect("camera_dragged", func(rel: Vector2) -> void:
		if _player != null and _player.has_method("apply_touch_camera_delta"):
			_player.call("apply_touch_camera_delta", rel)
	)
	_touch_controls.connect("pinch_zoomed", func(dz: float) -> void:
		if _player != null and _player.has_method("apply_touch_pinch_zoom"):
			_player.call("apply_touch_pinch_zoom", dz)
	)
	_touch_controls.connect("action_pressed", func(action_key: String) -> void:
		match action_key:
			"CHAT":
				if _is_chat_open():
					_close_chat()
				else:
					_open_chat()
			"B":
				_set_garage_open(not (_garage_panel != null and _garage_panel.visible))
			"U":
				_set_wardrobe_open(not (_wardrobe_panel != null and _wardrobe_panel.visible))
			"T":
				_cycle_time_of_day()
			"Y":
				_cycle_weather_mode()
			_:
				if _player != null and _player.has_method("trigger_touch_action"):
					_player.call("trigger_touch_action", action_key)
	)
	add_child(_touch_controls)

	# Modern Giriş & Oda (Multiplayer / Solo) Paneli
	_mp_panel = PanelContainer.new()
	_mp_panel.name = "MultiplayerMenuPanel"
	_mp_panel.visible = false
	_mp_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.06, 0.08, 0.13, 0.92), Color(0.95, 0.45, 0.68, 0.78), 14))
	_mp_panel.anchor_left = 0.5
	_mp_panel.anchor_right = 0.5
	_mp_panel.anchor_top = 0.5
	_mp_panel.anchor_bottom = 0.5
	_mp_panel.offset_left = -225.0
	_mp_panel.offset_right = 225.0
	_mp_panel.offset_top = -185.0
	_mp_panel.offset_bottom = 185.0
	add_child(_mp_panel)

	var mp_scroll := ScrollContainer.new()
	mp_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mp_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	mp_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_mp_panel.add_child(mp_scroll)

	var mp_vb := VBoxContainer.new()
	mp_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mp_vb.add_theme_constant_override("separation", 10)
	mp_scroll.add_child(mp_vb)

	var mp_title := Label.new()
	mp_title.text = "BİZİM DÜNYAMIZ — Eskişehir"
	mp_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	mp_title.add_theme_font_size_override("font_size", 18)
	mp_title.add_theme_color_override("font_color", Color(1.0, 0.94, 0.96))
	mp_vb.add_child(mp_title)

	var role_lbl := Label.new()
	role_lbl.text = "Karakter Seçimi:"
	role_lbl.add_theme_font_size_override("font_size", 12)
	role_lbl.add_theme_color_override("font_color", Color(0.78, 0.84, 0.92))
	mp_vb.add_child(role_lbl)

	var role_hb := HBoxContainer.new()
	role_hb.add_theme_constant_override("separation", 8)
	mp_vb.add_child(role_hb)

	_mp_role_ben_btn = Button.new()
	_mp_role_ben_btn.text = "✓ Sefer"
	_mp_role_ben_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mp_role_ben_btn.focus_mode = Control.FOCUS_NONE
	_mp_role_ben_btn.pressed.connect(func() -> void: _select_role("ben"))
	role_hb.add_child(_mp_role_ben_btn)

	_mp_role_sevgilim_btn = Button.new()
	_mp_role_sevgilim_btn.text = "Müge"
	_mp_role_sevgilim_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mp_role_sevgilim_btn.focus_mode = Control.FOCUS_NONE
	_mp_role_sevgilim_btn.pressed.connect(func() -> void: _select_role("sevgilim"))
	role_hb.add_child(_mp_role_sevgilim_btn)

	var solo_btn := Button.new()
	solo_btn.text = "🚶 Tek Oyunculu Gir (AI Partner)"
	solo_btn.focus_mode = Control.FOCUS_NONE
	solo_btn.add_theme_font_size_override("font_size", 14)
	solo_btn.pressed.connect(func() -> void:
		if _mp != null and _mp.has_method("disconnect_from_room"):
			_mp.call("disconnect_from_room", true)
		_set_mp_menu_open(false)
	)
	mp_vb.add_child(solo_btn)

	var sep := HSeparator.new()
	mp_vb.add_child(sep)

	var mp_sub := Label.new()
	mp_sub.text = "Birlikte Oyna (PC + Mobil / Web Multiplayer):"
	mp_sub.add_theme_font_size_override("font_size", 12)
	mp_sub.add_theme_color_override("font_color", Color(0.72, 0.88, 1.0))
	mp_vb.add_child(mp_sub)

	_mp_url_input = LineEdit.new()
	_mp_url_input.text = "wss://bizim-dunyamiz-8p9x.onrender.com"
	_mp_url_input.placeholder_text = "Sunucu adresi (ws://... veya wss://...)"
	_mp_url_input.add_theme_font_size_override("font_size", 13)
	mp_vb.add_child(_mp_url_input)

	var room_hb := HBoxContainer.new()
	room_hb.add_theme_constant_override("separation", 8)
	mp_vb.add_child(room_hb)

	_mp_room_input = LineEdit.new()
	_mp_room_input.text = "ESK26"
	_mp_room_input.placeholder_text = "Oda Kodu"
	_mp_room_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mp_room_input.add_theme_font_size_override("font_size", 13)
	room_hb.add_child(_mp_room_input)

	var join_btn := Button.new()
	join_btn.text = "🌐 Oda Kur / Katıl"
	join_btn.focus_mode = Control.FOCUS_NONE
	join_btn.add_theme_font_size_override("font_size", 13)
	join_btn.pressed.connect(func() -> void:
		if _mp != null and _mp.has_method("connect_to_room"):
			_mp.call("connect_to_room", _mp_url_input.text, _mp_room_input.text, _selected_role)
		_set_mp_menu_open(false)
	)
	room_hb.add_child(join_btn)

	_mp_status_label = Label.new()
	_mp_status_label.text = "Tek Oyunculu (Solo) Mod hazır"
	_mp_status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_mp_status_label.add_theme_font_size_override("font_size", 11)
	_mp_status_label.add_theme_color_override("font_color", Color(0.76, 0.84, 0.92))
	mp_vb.add_child(_mp_status_label)

	# Tek tıkla Ördek Bot / Porsuk Gondolu değiştirme butonu (yalnızca bottayken görünür)
	_boat_toggle_btn = Button.new()
	_boat_toggle_btn.name = "BoatToggleButton"
	_boat_toggle_btn.text = "🦆 Sazova Ördek Botu  (Değiştir)"
	_boat_toggle_btn.visible = false
	_boat_toggle_btn.focus_mode = Control.FOCUS_NONE
	_boat_toggle_btn.add_theme_font_size_override("font_size", 13)
	_boat_toggle_btn.pressed.connect(func() -> void:
		if _living_city != null and _living_city.has_method("get_magic_world"):
			var mw: Node = _living_city.call("get_magic_world")
			if mw != null and mw.has_method("toggle_boat_type"):
				mw.call("toggle_boat_type")
	)
	add_child(_boat_toggle_btn)

	# Gizli Anı Noktası Romantik Konuşma Kartı (Tinkerbell / Elf / Anı)
	_memory_panel = PanelContainer.new()
	_memory_panel.name = "MemoryCardPanel"
	_memory_panel.visible = false
	_memory_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.08, 0.06, 0.14, 0.94), Color(1.0, 0.72, 0.84, 0.85), 14))
	_memory_panel.anchor_left = 0.5
	_memory_panel.anchor_right = 0.5
	_memory_panel.anchor_top = 0.5
	_memory_panel.anchor_bottom = 0.5
	add_child(_memory_panel)

	var mem_vb := VBoxContainer.new()
	mem_vb.add_theme_constant_override("separation", 10)
	_memory_panel.add_child(mem_vb)

	_memory_title_lbl = Label.new()
	_memory_title_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_memory_title_lbl.add_theme_font_size_override("font_size", 16)
	_memory_title_lbl.add_theme_color_override("font_color", Color(1.0, 0.88, 0.58))
	mem_vb.add_child(_memory_title_lbl)

	_memory_body_lbl = Label.new()
	_memory_body_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_memory_body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_memory_body_lbl.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_memory_body_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_memory_body_lbl.add_theme_font_size_override("font_size", 14)
	_memory_body_lbl.add_theme_color_override("font_color", Color(0.98, 0.95, 1.0))
	mem_vb.add_child(_memory_body_lbl)

	var mem_close := Button.new()
	mem_close.text = "❤ Kapat"
	mem_close.focus_mode = Control.FOCUS_NONE
	mem_close.add_theme_font_size_override("font_size", 13)
	mem_close.pressed.connect(func() -> void: _memory_panel.visible = false)
	mem_vb.add_child(mem_close)

	# 2027 Geri Sayım & Kutlama Overlay (10..1 -> MUTLU YILLAR 2027!)
	_countdown_label = Label.new()
	_countdown_label.name = "CountdownLabel"
	_countdown_label.visible = false
	_countdown_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_countdown_label.anchor_left = 0.0
	_countdown_label.anchor_right = 1.0
	_countdown_label.anchor_top = 0.20
	_countdown_label.anchor_bottom = 0.44
	_countdown_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_countdown_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_countdown_label.add_theme_font_size_override("font_size", 58)
	_countdown_label.add_theme_color_override("font_color", Color(1.0, 0.92, 0.42))
	_countdown_label.add_theme_color_override("font_outline_color", Color(0.55, 0.10, 0.28))
	_countdown_label.add_theme_constant_override("outline_size", 10)
	add_child(_countdown_label)


# ==============================================================================
# İç Sınıflar: Hafif 2D OSM Harita Katmanları (_draw tabanlı)
# ==============================================================================

class _MapStaticCanvas extends Control:
	var _data: Dictionary = {}
	var _bounds_min: Vector2 = Vector2(-400.0, -480.0)
	var _bounds_max: Vector2 = Vector2(400.0, 480.0)

	func set_map_data(data: Dictionary) -> void:
		_data = data
		_bounds_min = data.get("bounds_min", Vector2(-400.0, -480.0))
		_bounds_max = data.get("bounds_max", Vector2(400.0, 480.0))
		queue_redraw()

	func _world_to_canvas(world_xz: Vector2) -> Vector2:
		var span := _bounds_max - _bounds_min
		if span.x <= 0.01 or span.y <= 0.01:
			return size * 0.5
		var pad := 8.0
		var usable := size - Vector2(pad * 2.0, pad * 2.0)
		var scale_f := minf(usable.x / span.x, usable.y / span.y)
		var draw_size := span * scale_f
		var origin := (size - draw_size) * 0.5
		return origin + (world_xz - _bounds_min) * scale_f

	func _draw() -> void:
		# Şehir zemini arka planı
		draw_rect(Rect2(Vector2.ZERO, size), Color(0.14, 0.18, 0.15, 1.0), true)

		if _data.is_empty():
			var font := ThemeDB.fallback_font
			draw_string(font, Vector2(12.0, size.y * 0.5), "OSM haritası yükleniyor...", HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color(0.8, 0.85, 0.9))
			return

		var scale_factor := size.x / 220.0

		# 1) Parklar
		for park in _data.get("parks", []):
			var pts := _convert_poly(park)
			if pts.size() >= 3:
				draw_colored_polygon(pts, Color(0.20, 0.38, 0.22, 0.95))

		# 2) Binalar
		for bld in _data.get("buildings", []):
			var pts := _convert_poly(bld)
			if pts.size() >= 3:
				draw_colored_polygon(pts, Color(0.58, 0.55, 0.50, 0.90))

		# 3) Yaya yolları
		for fw in _data.get("footways", []):
			var pts := _convert_poly(fw)
			if pts.size() >= 2:
				draw_polyline(pts, Color(0.68, 0.66, 0.62, 0.55), maxf(1.0, 0.9 * scale_factor), true)

		# 4) Ara yollar
		for rd in _data.get("minor_roads", []):
			var pts := _convert_poly(rd)
			if pts.size() >= 2:
				draw_polyline(pts, Color(0.32, 0.33, 0.35, 0.95), maxf(1.2, 1.6 * scale_factor), true)

		# 5) Ana yollar
		for rd in _data.get("main_roads", []):
			var pts := _convert_poly(rd)
			if pts.size() >= 2:
				draw_polyline(pts, Color(0.45, 0.46, 0.48, 1.0), maxf(2.0, 2.8 * scale_factor), true)

		# 6) Estram Tramvay hattı (belirgin turuncu-altın çizgi)
		for tram_line in _data.get("trams", []):
			var pts := _convert_poly(tram_line)
			if pts.size() >= 2:
				draw_polyline(pts, Color(0.95, 0.58, 0.16, 0.95), maxf(1.6, 2.2 * scale_factor), true)

		# 7) Porsuk Çayı ve su alanları (belirgin canlı mavi)
		var porsuk_blue := Color(0.14, 0.58, 0.98, 1.0)
		var porsuk_edge := Color(0.42, 0.78, 1.0, 0.95)
		for wp in _data.get("water_polys", []):
			var pts := _convert_poly(wp)
			if pts.size() >= 3:
				draw_colored_polygon(pts, porsuk_blue)
				draw_polyline(pts, porsuk_edge, maxf(1.0, 1.2 * scale_factor), true)

		for wl in _data.get("water_lines", []):
			var pts := _convert_poly(wl["pts"])
			if pts.size() >= 2:
				var w_px := clampf(float(wl.get("width", 14.0)) * 0.28 * scale_factor, 2.8, 12.0)
				draw_polyline(pts, porsuk_blue, w_px, true)

		# 8) "Porsuk" etiketi
		if bool(_data.get("has_porsuk", false)):
			var p_pos := _world_to_canvas(_data.get("porsuk_label_pos", Vector2.ZERO))
			var font := ThemeDB.fallback_font
			var fsize := 14 if size.x > 300.0 else 11
			var label_text := "Porsuk"
			var text_size := font.get_string_size(label_text, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize)
			var box_pos := p_pos - Vector2(text_size.x * 0.5 + 5.0, text_size.y * 0.5 + 3.0)
			var box_rect := Rect2(box_pos, text_size + Vector2(10.0, 6.0))
			draw_rect(box_rect, Color(0.05, 0.18, 0.34, 0.85), true)
			draw_rect(box_rect, Color(0.45, 0.80, 1.0, 0.9), false, 1.0)
			draw_string(
				font,
				Vector2(box_pos.x + 5.0, box_pos.y + text_size.y + 1.0),
				label_text,
				HORIZONTAL_ALIGNMENT_LEFT,
				-1,
				fsize,
				Color(0.86, 0.96, 1.0)
			)

		# 9) İkonik Eskişehir mekân etiketleri (Espark, Kanatlı, Doktorlar, Adalar)
		var lm_font := ThemeDB.fallback_font
		var lm_fsize := 12 if size.x > 300.0 else 9
		for lm in _data.get("landmarks", []):
			var lm_pos := _world_to_canvas(lm.get("pos", Vector2.ZERO))
			var lm_name := str(lm.get("name", ""))
			var lm_col: Color = lm.get("color", Color(1.0, 0.85, 0.35))
			if lm_name.is_empty():
				continue
			draw_circle(lm_pos, 3.4 if size.x > 300.0 else 2.6, lm_col)
			var t_size := lm_font.get_string_size(lm_name, HORIZONTAL_ALIGNMENT_LEFT, -1, lm_fsize)
			var b_pos := lm_pos + Vector2(-t_size.x * 0.5 - 4.0, -t_size.y - 7.0)
			b_pos.x = clampf(b_pos.x, 4.0, size.x - t_size.x - 10.0)
			b_pos.y = clampf(b_pos.y, 4.0, size.y - t_size.y - 8.0)
			var b_rect := Rect2(b_pos, t_size + Vector2(8.0, 4.0))
			draw_rect(b_rect, Color(0.06, 0.08, 0.12, 0.82), true)
			draw_rect(b_rect, lm_col, false, 1.0)
			draw_string(
				lm_font,
				Vector2(b_pos.x + 4.0, b_pos.y + t_size.y),
				lm_name,
				HORIZONTAL_ALIGNMENT_LEFT,
				-1,
				lm_fsize,
				Color(0.98, 0.98, 0.96)
			)

	func _convert_poly(world_pts: PackedVector2Array) -> PackedVector2Array:
		var out := PackedVector2Array()
		out.resize(world_pts.size())
		for i in range(world_pts.size()):
			out[i] = _world_to_canvas(world_pts[i])
		return out


class _MapDynamicCanvas extends Control:
	signal teleport_requested(world_xz: Vector2)
	signal mini_map_clicked()

	var is_big_map: bool = false
	var player_world_xz: Vector2 = Vector2.ZERO
	var player_yaw: float = 0.0
	var has_car: bool = false
	var car_world_xz: Vector2 = Vector2.ZERO
	var has_partner: bool = false
	var partner_world_xz: Vector2 = Vector2.ZERO

	var _bounds_min: Vector2 = Vector2(-400.0, -480.0)
	var _bounds_max: Vector2 = Vector2(400.0, 480.0)
	var _hover_pos: Vector2 = Vector2(-1.0, -1.0)

	func set_bounds(b_min: Vector2, b_max: Vector2) -> void:
		_bounds_min = b_min
		_bounds_max = b_max
		queue_redraw()

	func _get_transform_params() -> Array:
		var span := _bounds_max - _bounds_min
		var pad := 8.0
		var usable := size - Vector2(pad * 2.0, pad * 2.0)
		var scale_f := minf(usable.x / maxf(span.x, 1.0), usable.y / maxf(span.y, 1.0))
		var draw_size := span * scale_f
		var origin := (size - draw_size) * 0.5
		return [origin, scale_f]

	func _world_to_canvas(world_xz: Vector2) -> Vector2:
		var tp := _get_transform_params()
		var origin: Vector2 = tp[0]
		var scale_f: float = tp[1]
		return origin + (world_xz - _bounds_min) * scale_f

	func _canvas_to_world(local_pos: Vector2) -> Vector2:
		var tp := _get_transform_params()
		var origin: Vector2 = tp[0]
		var scale_f: float = tp[1]
		return _bounds_min + (local_pos - origin) / maxf(scale_f, 0.0001)

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseMotion:
			_hover_pos = (event as InputEventMouseMotion).position
			if is_big_map:
				queue_redraw()
		elif event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
				if is_big_map:
					var world_xz := _canvas_to_world(mb.position)
					teleport_requested.emit(world_xz)
				else:
					mini_map_clicked.emit()
				accept_event()

	func _draw() -> void:
		# Büyük haritada fare hedef halkası
		if is_big_map and _hover_pos.x >= 0.0 and _hover_pos.y >= 0.0 and _hover_pos.x <= size.x and _hover_pos.y <= size.y:
			draw_arc(_hover_pos, 10.0, 0.0, TAU, 24, Color(0.95, 0.98, 1.0, 0.8), 1.5, true)
			draw_line(_hover_pos + Vector2(-5, 0), _hover_pos + Vector2(5, 0), Color(0.95, 0.98, 1.0, 0.7), 1.0)
			draw_line(_hover_pos + Vector2(0, -5), _hover_pos + Vector2(0, 5), Color(0.95, 0.98, 1.0, 0.7), 1.0)

		# 26 ESK 26 araç konumu işaretçisi (sarı kare)
		if has_car:
			var cp := _world_to_canvas(car_world_xz)
			cp.x = clampf(cp.x, 5.0, size.x - 5.0)
			cp.y = clampf(cp.y, 5.0, size.y - 5.0)
			var cs := 4.5 if is_big_map else 3.2
			draw_rect(Rect2(cp - Vector2(cs, cs), Vector2(cs * 2.0, cs * 2.0)), Color(0.98, 0.78, 0.14, 1.0), true)
			draw_rect(Rect2(cp - Vector2(cs, cs), Vector2(cs * 2.0, cs * 2.0)), Color(0.1, 0.1, 0.12, 0.9), false, 1.0)

		# Partner konumu işaretçisi (bordo-pembe nokta)
		if has_partner:
			var pp := _world_to_canvas(partner_world_xz)
			pp.x = clampf(pp.x, 5.0, size.x - 5.0)
			pp.y = clampf(pp.y, 5.0, size.y - 5.0)
			var pr := 4.4 if is_big_map else 3.2
			draw_circle(pp, pr + 1.0, Color(1.0, 0.96, 0.98, 0.9))
			draw_circle(pp, pr, Color(0.92, 0.24, 0.46, 1.0))

		# Oyuncu konumu ve bakış yönü oku
		var p := _world_to_canvas(player_world_xz)
		p.x = clampf(p.x, 6.0, size.x - 6.0)
		p.y = clampf(p.y, 6.0, size.y - 6.0)

		var look_dir := Vector2(-sin(player_yaw), -cos(player_yaw)).normalized()
		var side_dir := Vector2(-look_dir.y, look_dir.x)
		var arrow_scale := 1.35 if is_big_map else 1.0

		var tip := p + look_dir * (11.0 * arrow_scale)
		var left_wing := p - look_dir * (5.0 * arrow_scale) + side_dir * (5.5 * arrow_scale)
		var right_wing := p - look_dir * (5.0 * arrow_scale) - side_dir * (5.5 * arrow_scale)

		# Ok gölgesi / dış çerçeve
		draw_circle(p, 5.2 * arrow_scale, Color(0.05, 0.06, 0.08, 0.9))
		draw_colored_polygon(PackedVector2Array([tip, left_wing, right_wing]), Color(1.0, 0.30, 0.20, 1.0))
		draw_polyline(PackedVector2Array([tip, left_wing, right_wing, tip]), Color(1.0, 1.0, 1.0, 0.95), 1.3, true)
		draw_circle(p, 2.4 * arrow_scale, Color(1.0, 0.96, 0.85, 1.0))
