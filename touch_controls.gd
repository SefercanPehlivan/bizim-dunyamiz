extends Control

## Mobil & Tablet Dokunmatik Kontroller:
## - Dokunmatik cihazda otomatik açılır, PC'de [O] tuşuyla test için açılıp kapatılabilir.
## - Sol alt: sanal dokunmatik joystick (yürüme, koşma ve araç sürme)
## - Sağ ekran: sürükleyerek kamera döndürme
## - Sağ alt: Etkileşim (E), Sarıl (H), Öp (K), Kucakla (L), Araba (F) hızlı butonları
## - Üst: küçük Garaj (B), Zaman (T), Hava (Y) ikon butonları

signal action_pressed(action_key: String)
signal camera_dragged(relative: Vector2)

var move_vector: Vector2 = Vector2.ZERO

var _joystick: _VirtualJoystick
var _cam_drag_zone: Control
var _cam_touch_id: int = -1
var _last_cam_pos: Vector2 = Vector2.ZERO


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build_touch_ui()
	visible = DisplayServer.is_touchscreen_available()


func _build_touch_ui() -> void:
	# Sağ yarı ekran: kamera sürükleme alanı (arka planda, butonların altında)
	_cam_drag_zone = Control.new()
	_cam_drag_zone.name = "CameraDragZone"
	_cam_drag_zone.anchor_left = 0.45
	_cam_drag_zone.anchor_right = 1.0
	_cam_drag_zone.anchor_top = 0.12
	_cam_drag_zone.anchor_bottom = 0.85
	_cam_drag_zone.mouse_filter = Control.MOUSE_FILTER_PASS
	_cam_drag_zone.gui_input.connect(_on_cam_zone_input)
	add_child(_cam_drag_zone)

	# Sol alt: Sanal Joystick
	_joystick = _VirtualJoystick.new()
	_joystick.anchor_left = 0.0
	_joystick.anchor_right = 0.0
	_joystick.anchor_top = 1.0
	_joystick.anchor_bottom = 1.0
	_joystick.offset_left = 26.0
	_joystick.offset_right = 176.0
	_joystick.offset_top = -176.0
	_joystick.offset_bottom = -26.0
	_joystick.vector_changed.connect(func(v: Vector2) -> void:
		move_vector = v
	)
	add_child(_joystick)

	# Sağ alt: Hızlı aksiyon butonları (E, H, K, L, F)
	var action_grid := GridContainer.new()
	action_grid.columns = 3
	action_grid.add_theme_constant_override("h_separation", 8)
	action_grid.add_theme_constant_override("v_separation", 8)
	action_grid.anchor_left = 1.0
	action_grid.anchor_right = 1.0
	action_grid.anchor_top = 1.0
	action_grid.anchor_bottom = 1.0
	action_grid.offset_left = -228.0
	action_grid.offset_right = -20.0
	action_grid.offset_top = -150.0
	action_grid.offset_bottom = -24.0
	add_child(action_grid)

	var actions := [
		{"key": "E", "label": "E\nEtkileş"},
		{"key": "H", "label": "H\nSarıl"},
		{"key": "K", "label": "K\nÖp"},
		{"key": "L", "label": "L\nKucakla"},
		{"key": "F", "label": "F\nAraba"},
		{"key": "C", "label": "C\nKamera"},
	]
	for act in actions:
		var btn := _make_touch_btn(str(act["label"]), Vector2(64.0, 56.0), 11)
		var ak := str(act["key"])
		btn.pressed.connect(func() -> void:
			action_pressed.emit(ak)
		)
		action_grid.add_child(btn)

	# Üst orta-altı: küçük Sohbet, Garaj (B), Zaman (T), Hava (Y) ikon butonları
	var top_bar := HBoxContainer.new()
	top_bar.add_theme_constant_override("separation", 6)
	top_bar.anchor_left = 0.5
	top_bar.anchor_right = 0.5
	top_bar.anchor_top = 0.0
	top_bar.anchor_bottom = 0.0
	top_bar.offset_left = -164.0
	top_bar.offset_right = 164.0
	top_bar.offset_top = 56.0
	top_bar.offset_bottom = 92.0
	add_child(top_bar)

	var top_actions := [
		{"key": "CHAT", "label": "💬 Sohbet"},
		{"key": "B", "label": "🚗 Garaj"},
		{"key": "T", "label": "🌙 Zaman"},
		{"key": "Y", "label": "❄ Hava"},
	]
	for ta in top_actions:
		var btn := _make_touch_btn(str(ta["label"]), Vector2(76.0, 32.0), 11)
		var tk := str(ta["key"])
		btn.pressed.connect(func() -> void:
			action_pressed.emit(tk)
		)
		top_bar.add_child(btn)


func _make_touch_btn(text_str: String, min_sz: Vector2, font_sz: int) -> Button:
	var btn := Button.new()
	btn.text = text_str
	btn.custom_minimum_size = min_sz
	btn.focus_mode = Control.FOCUS_NONE
	btn.add_theme_font_size_override("font_size", font_sz)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.08, 0.11, 0.16, 0.62)
	sb.border_color = Color(0.85, 0.92, 1.0, 0.45)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(12)
	btn.add_theme_stylebox_override("normal", sb)
	return btn


func _on_cam_zone_input(event: InputEvent) -> void:
	if not visible:
		return
	if event is InputEventScreenTouch:
		var st := event as InputEventScreenTouch
		if st.pressed and _cam_touch_id == -1:
			_cam_touch_id = st.index
			_last_cam_pos = st.position
		elif not st.pressed and st.index == _cam_touch_id:
			_cam_touch_id = -1
	elif event is InputEventScreenDrag:
		var sd := event as InputEventScreenDrag
		if sd.index == _cam_touch_id:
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
		draw_circle(center, _max_radius + 10.0, Color(0.08, 0.11, 0.16, 0.45))
		draw_arc(center, _max_radius + 10.0, 0.0, TAU, 32, Color(0.85, 0.92, 1.0, 0.45), 2.0, true)
		draw_circle(center + _knob_offset, 22.0, Color(0.95, 0.96, 1.0, 0.72))
