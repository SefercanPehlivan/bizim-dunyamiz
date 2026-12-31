extends Control

## Mobil & Tablet Dokunmatik Kontroller:
## - Dokunmatik cihazda otomatik açılır, PC'de [O] tuşuyla test için açılıp kapatılabilir.
## - Sol alt: sanal dokunmatik joystick (yürüme, koşma ve araç sürme)
## - Sağ / orta ekran: sürükleyerek kamera döndürme
## - Sağ alt: Etkileşim (E), Sarıl (H), Öp (K), Kucakla (L), Araba (F), Kamera (C) hızlı butonları
## - Üst: küçük Sohbet, Garaj (B), Zaman (T), Hava (Y) ikon butonları
## - Güvenli alan (Safe Area) ve yatay/dikey (landscape/portrait) ekran uyumu

signal action_pressed(action_key: String)
signal camera_dragged(relative: Vector2)
signal pinch_zoomed(delta_zoom: float)

var move_vector: Vector2 = Vector2.ZERO

var _joystick: _VirtualJoystick
var _cam_drag_zone: Control
var _action_grid: GridContainer
var _action_buttons: Array[Button] = []
var _top_bar: HBoxContainer
var _top_buttons: Array[Button] = []
var _cam_touches: Dictionary = {} # finger_id -> Vector2
var _prev_pinch_dist: float = 0.0
var _cam_touch_id: int = -1
var _last_cam_pos: Vector2 = Vector2.ZERO


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build_touch_ui()
	get_viewport().size_changed.connect(_layout_touch_ui)
	_layout_touch_ui()
	visible = DisplayServer.is_touchscreen_available()


func _get_safe_insets() -> Dictionary:
	var default_pad := 16.0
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
		left_pad = clampf(maxf(default_pad, l + 8.0), default_pad, 64.0)
		top_pad = clampf(maxf(default_pad, t + 8.0), default_pad, 64.0)
		right_pad = clampf(maxf(default_pad, r + 8.0), default_pad, 64.0)
		bottom_pad = clampf(maxf(default_pad, b + 8.0), default_pad, 56.0)
	return {
		"left": left_pad,
		"top": top_pad,
		"right": right_pad,
		"bottom": bottom_pad,
	}


func _build_touch_ui() -> void:
	# Kamera sürükleme alanı (arka planda, butonların altında)
	_cam_drag_zone = Control.new()
	_cam_drag_zone.name = "CameraDragZone"
	_cam_drag_zone.anchor_left = 0.40
	_cam_drag_zone.anchor_right = 1.0
	_cam_drag_zone.anchor_top = 0.14
	_cam_drag_zone.anchor_bottom = 0.84
	_cam_drag_zone.mouse_filter = Control.MOUSE_FILTER_PASS
	_cam_drag_zone.gui_input.connect(_on_cam_zone_input)
	add_child(_cam_drag_zone)

	# Sol alt: Sanal Joystick
	_joystick = _VirtualJoystick.new()
	_joystick.anchor_left = 0.0
	_joystick.anchor_right = 0.0
	_joystick.anchor_top = 1.0
	_joystick.anchor_bottom = 1.0
	_joystick.vector_changed.connect(func(v: Vector2) -> void:
		move_vector = v
	)
	add_child(_joystick)

	# Sağ alt: Hızlı aksiyon butonları (E, H, K, L, F, C)
	_action_grid = GridContainer.new()
	_action_grid.columns = 3
	_action_grid.add_theme_constant_override("h_separation", 10)
	_action_grid.add_theme_constant_override("v_separation", 10)
	_action_grid.anchor_left = 1.0
	_action_grid.anchor_right = 1.0
	_action_grid.anchor_top = 1.0
	_action_grid.anchor_bottom = 1.0
	add_child(_action_grid)

	var actions := [
		{"key": "E", "label": "E\nEtkileş"},
		{"key": "H", "label": "H\nSarıl"},
		{"key": "K", "label": "K\nÖp"},
		{"key": "L", "label": "L\nKucakla"},
		{"key": "F", "label": "F\nAraba"},
		{"key": "C", "label": "C\nKamera"},
	]
	for act in actions:
		var btn := _make_touch_btn(str(act["label"]), Vector2(62.0, 58.0), 12)
		var ak := str(act["key"])
		btn.pressed.connect(func() -> void:
			action_pressed.emit(ak)
		)
		_action_grid.add_child(btn)
		_action_buttons.append(btn)

	# Üst bar: küçük Sohbet, Garaj (B), Zaman (T), Hava (Y) ikon butonları
	_top_bar = HBoxContainer.new()
	_top_bar.add_theme_constant_override("separation", 6)
	_top_bar.anchor_left = 0.5
	_top_bar.anchor_right = 0.5
	_top_bar.anchor_top = 0.0
	_top_bar.anchor_bottom = 0.0
	add_child(_top_bar)

	var top_actions := [
		{"key": "CHAT", "label": "💬 Sohbet"},
		{"key": "U", "label": "👔 Kombin"},
		{"key": "B", "label": "🚗 Garaj"},
		{"key": "T", "label": "🌙 Zaman"},
		{"key": "Y", "label": "❄ Hava"},
	]
	for ta in top_actions:
		var btn := _make_touch_btn(str(ta["label"]), Vector2(76.0, 34.0), 11)
		var tk := str(ta["key"])
		btn.pressed.connect(func() -> void:
			action_pressed.emit(tk)
		)
		_top_bar.add_child(btn)
		_top_buttons.append(btn)


func _layout_touch_ui() -> void:
	var vp := get_viewport().get_visible_rect().size
	if vp.x <= 1.0 or vp.y <= 1.0:
		return
	var insets := _get_safe_insets()
	var is_portrait := vp.x < vp.y
	var is_narrow := vp.x < 430.0

	# 1) Kamera sürükleme alanı
	if _cam_drag_zone != null:
		if is_portrait:
			_cam_drag_zone.anchor_left = 0.0
			_cam_drag_zone.anchor_right = 1.0
			_cam_drag_zone.anchor_top = 0.22
			_cam_drag_zone.anchor_bottom = 0.75
		else:
			_cam_drag_zone.anchor_left = 0.36
			_cam_drag_zone.anchor_right = 1.0
			_cam_drag_zone.anchor_top = 0.14
			_cam_drag_zone.anchor_bottom = 0.84

	# 2) Sol alt: Sanal Joystick (safe area uyumlu)
	if _joystick != null:
		var joy_sz := 144.0 if is_portrait else 160.0
		_joystick.set_radius(joy_sz * 0.34)
		var joy_left: float = insets["left"] + 8.0
		var joy_bottom: float = insets["bottom"] + 8.0
		_joystick.offset_left = joy_left
		_joystick.offset_right = joy_left + joy_sz
		_joystick.offset_bottom = -joy_bottom
		_joystick.offset_top = -(joy_bottom + joy_sz)

	# 3) Sağ alt: Aksiyon butonları (en az 56-62 px, başparmak dostu aralık)
	if _action_grid != null:
		var btn_w := 58.0 if is_narrow else 64.0
		var btn_h := 56.0 if is_narrow else 58.0
		var sep := 8 if is_narrow else 10
		_action_grid.add_theme_constant_override("h_separation", sep)
		_action_grid.add_theme_constant_override("v_separation", sep)
		for btn in _action_buttons:
			btn.custom_minimum_size = Vector2(btn_w, btn_h)
		var grid_w := btn_w * 3.0 + float(sep) * 2.0
		var grid_h := btn_h * 2.0 + float(sep)
		var right_pad: float = insets["right"] + 8.0
		var bottom_pad: float = insets["bottom"] + 8.0
		_action_grid.offset_right = -right_pad
		_action_grid.offset_left = -(right_pad + grid_w)
		_action_grid.offset_bottom = -bottom_pad
		_action_grid.offset_top = -(bottom_pad + grid_h)

	# 4) Üst hızlı buton çubuğu (üst HUD / cadde adı / mini harita ile çakışmasın)
	if _top_bar != null:
		var avail_w := maxf(240.0, vp.x - insets["left"] - insets["right"] - 12.0)
		var top_sep := 5
		_top_bar.add_theme_constant_override("separation", top_sep)
		var btn_count := maxi(1, _top_buttons.size())
		var t_btn_w := clampf((avail_w - float(top_sep) * float(btn_count - 1)) / float(btn_count), 54.0, 78.0)
		var t_btn_h := 36.0 if is_portrait else 34.0
		for tbtn in _top_buttons:
			tbtn.custom_minimum_size = Vector2(t_btn_w, t_btn_h)
		var bar_w := t_btn_w * float(btn_count) + float(top_sep) * float(btn_count - 1)
		var bar_top: float = insets["top"] + (118.0 if vp.x < 640.0 else 40.0)
		_top_bar.offset_left = -bar_w * 0.5
		_top_bar.offset_right = bar_w * 0.5
		_top_bar.offset_top = bar_top
		_top_bar.offset_bottom = bar_top + t_btn_h


func _make_touch_btn(text_str: String, min_sz: Vector2, font_sz: int) -> Button:
	var btn := Button.new()
	btn.text = text_str
	btn.custom_minimum_size = min_sz
	btn.focus_mode = Control.FOCUS_NONE
	btn.add_theme_font_size_override("font_size", font_sz)
	btn.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
	btn.add_theme_color_override("font_pressed_color", Color(1.0, 1.0, 1.0))

	var sb_normal := StyleBoxFlat.new()
	sb_normal.bg_color = Color(0.07, 0.10, 0.16, 0.64)
	sb_normal.border_color = Color(0.84, 0.92, 1.0, 0.42)
	sb_normal.set_border_width_all(1)
	sb_normal.set_corner_radius_all(14)
	btn.add_theme_stylebox_override("normal", sb_normal)

	var sb_hover := StyleBoxFlat.new()
	sb_hover.bg_color = Color(0.12, 0.17, 0.26, 0.74)
	sb_hover.border_color = Color(0.92, 0.96, 1.0, 0.62)
	sb_hover.set_border_width_all(1)
	sb_hover.set_corner_radius_all(14)
	btn.add_theme_stylebox_override("hover", sb_hover)

	var sb_pressed := StyleBoxFlat.new()
	sb_pressed.bg_color = Color(0.22, 0.48, 0.80, 0.86)
	sb_pressed.border_color = Color(1.0, 0.96, 0.82, 0.95)
	sb_pressed.set_border_width_all(2)
	sb_pressed.set_corner_radius_all(14)
	btn.add_theme_stylebox_override("pressed", sb_pressed)

	return btn


func _on_cam_zone_input(event: InputEvent) -> void:
	if not visible:
		return
	if event is InputEventScreenTouch:
		var st := event as InputEventScreenTouch
		if st.pressed:
			_cam_touches[st.index] = st.position
			if _cam_touches.size() == 2:
				var pts := _cam_touches.values()
				_prev_pinch_dist = (pts[0] as Vector2).distance_to(pts[1] as Vector2)
			elif _cam_touches.size() == 1:
				_cam_touch_id = st.index
				_last_cam_pos = st.position
		else:
			_cam_touches.erase(st.index)
			if st.index == _cam_touch_id:
				_cam_touch_id = -1
			if _cam_touches.size() < 2:
				_prev_pinch_dist = 0.0
	elif event is InputEventScreenDrag:
		var sd := event as InputEventScreenDrag
		if _cam_touches.has(sd.index):
			_cam_touches[sd.index] = sd.position
		if _cam_touches.size() == 2:
			var pts := _cam_touches.values()
			var cur_dist := (pts[0] as Vector2).distance_to(pts[1] as Vector2)
			if _prev_pinch_dist > 1.0:
				var diff := _prev_pinch_dist - cur_dist
				if absf(diff) > 0.5:
					pinch_zoomed.emit(diff * 0.022)
			_prev_pinch_dist = cur_dist
		elif _cam_touches.size() == 1 and sd.index == _cam_touch_id:
			camera_dragged.emit(sd.relative)
	elif event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				_cam_touch_id = 99
				_last_cam_pos = mb.position
			elif _cam_touch_id == 99:
				_cam_touch_id = -1
	elif event is InputEventMouseMotion and _cam_touch_id == 99:
		var mm := event as InputEventMouseMotion
		var rel := mm.position - _last_cam_pos
		_last_cam_pos = mm.position
		camera_dragged.emit(rel)


class _VirtualJoystick extends Control:
	signal vector_changed(vec: Vector2)

	var _active_id: int = -1
	var _knob_offset: Vector2 = Vector2.ZERO
	var _max_radius: float = 52.0

	func set_radius(new_radius: float) -> void:
		_max_radius = maxf(36.0, new_radius)
		queue_redraw()

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventScreenTouch:
			var st := event as InputEventScreenTouch
			if st.pressed and _active_id == -1:
				_active_id = st.index
				_update_knob(st.position)
				accept_event()
			elif not st.pressed and st.index == _active_id:
				_reset_knob()
				accept_event()
		elif event is InputEventScreenDrag:
			var sd := event as InputEventScreenDrag
			if sd.index == _active_id:
				_update_knob(sd.position)
				accept_event()
		elif event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			if mb.button_index == MOUSE_BUTTON_LEFT:
				if mb.pressed:
					_active_id = 99
					_update_knob(mb.position)
				else:
					_reset_knob()
				accept_event()
		elif event is InputEventMouseMotion and _active_id == 99:
			_update_knob((event as InputEventMouseMotion).position)
			accept_event()

	func _update_knob(local_pos: Vector2) -> void:
		var center := size * 0.5
		var delta := local_pos - center
		if delta.length() > _max_radius:
			delta = delta.normalized() * _max_radius
		_knob_offset = delta
		vector_changed.emit(_knob_offset / _max_radius)
		queue_redraw()

	func _reset_knob() -> void:
		_active_id = -1
		_knob_offset = Vector2.ZERO
		vector_changed.emit(Vector2.ZERO)
		queue_redraw()

	func _draw() -> void:
		var center := size * 0.5
		var is_active := (_active_id != -1)
		var ring_r := _max_radius + 12.0
		draw_circle(center, ring_r, Color(0.07, 0.10, 0.16, 0.54 if is_active else 0.44))
		draw_arc(center, ring_r, 0.0, TAU, 36, Color(0.75, 0.90, 1.0, 0.72 if is_active else 0.42), 2.0, true)
		var knob_r := 25.0 if is_active else 23.0
		var knob_col := Color(0.86, 0.95, 1.0, 0.90) if is_active else Color(0.92, 0.95, 1.0, 0.70)
		draw_circle(center + _knob_offset, knob_r, knob_col)
		draw_arc(center + _knob_offset, knob_r, 0.0, TAU, 24, Color(0.22, 0.48, 0.80, 0.85 if is_active else 0.40), 1.8, true)
