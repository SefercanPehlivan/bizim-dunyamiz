extends CharacterBody3D

## 3D Karakter & Sosyal Etkileşim Kontrolcüsü:
## WASD: yürüme | Shift: koşma | Space: zıplama / banktan kalkma
## Sağ tık sürükle: 360° yatay ve -10°..-75° dikey serbest kamera
## Fare tekerleği: 4 m (omuz üstü) - 45 m (kuşbakışı) pürüzsüz yakınlaştırma
## C: hazır kamera açıları (arabadayken Kokpit (İç) dahil)
## E: bank | F: araba | V: aracı çağır | H/K: sarıl/öp | R/N: araç radyosu

signal camera_preset_changed(preset_name: String)
signal interaction_prompt_changed(prompt_text: String)

const AvatarRigScript := preload("res://avatar_rig.gd")
const AssetRegistry := preload("res://asset_registry.gd")

const CAMERA_PRESETS: Array[Dictionary] = [
	{"name": "Omuz Üstü", "pitch": -14.0, "zoom": 3.4},
	{"name": "Sanalika İzometrik", "pitch": -34.0, "zoom": 8.5},
	{"name": "Geniş Bakış", "pitch": -52.0, "zoom": 12.0},
]

@export var walk_speed: float = 6.5
@export var run_speed: float = 18.0
@export var jump_velocity: float = 5.5
@export var mouse_sensitivity: float = 0.0045
@export var min_pitch_deg: float = -75.0
@export var max_pitch_deg: float = 70.0
@export var default_pitch_deg: float = -34.0
@export var min_zoom: float = 2.2
@export var max_zoom: float = 12.0
@export var zoom_step: float = 1.2
@export var zoom_smooth: float = 11.0
@export var pitch_smooth: float = 11.0
@export var bench_interact_distance: float = 2.6
@export var car_interact_distance: float = 3.6
@export var partner_interact_distance: float = 2.35

@onready var _camera_pivot: Node3D = $CameraPivot
@onready var _camera: Camera3D = $CameraPivot/Camera3D
@onready var _body_mesh: MeshInstance3D = $MeshInstance3D
@onready var _body_collision: CollisionShape3D = $CollisionShape3D
@onready var _speech_bubble: Label3D = $SpeechBubble
@onready var _city_gen: Node = get_node_or_null("../CityGenerator")
@onready var _living_city: Node = get_node_or_null("../LivingCity")
@onready var _city_audio: Node = get_node_or_null("../CityAudio")
@onready var _mp: Node = get_node_or_null("../MultiplayerManager")
@onready var _car: Node3D = get_node_or_null("../EskisehirCar") as Node3D
@onready var _partner: Node3D = get_node_or_null("../Partner") as Node3D

var is_chat_open: bool = false
var is_driving: bool = false
var touch_move_input: Vector2 = Vector2.ZERO

var _avatar_rig: Node3D = null
var _gravity: float = ProjectSettings.get_setting("physics/3d/default_gravity", 9.8)
var _yaw: float = 0.0
var _pitch: float = deg_to_rad(-38.0)
var _target_pitch: float = deg_to_rad(-38.0)
var _target_zoom: float = 16.0
var _current_zoom: float = 16.0
var _is_rotating: bool = false
var _preset_index: int = 1 # Sanalika İzometrik ile başla
var _is_cockpit_mode: bool = false
var _cockpit_look_yaw: float = 0.0
var _cockpit_look_pitch: float = 0.0
var _default_pivot_pos: Vector3 = Vector3(0.0, 2.0, 0.0)

var _is_sitting: bool = false
var _is_riding_boat: bool = false
var _is_carrying_partner: bool = false
var _is_holding_hands: bool = false
var _hold_hands_heart_accum: float = 0.0
var _emote_timer: float = 0.0
var _current_bench: Node3D = null
var _current_cafe: Node3D = null
var _nearby_bench: Node3D = null
var _nearby_cafe: Node3D = null
var _nearby_salep: Node3D = null
var _nearby_pier: Node3D = null
var _nearby_interior_door: Node3D = null
var _nearby_interior_exit: Node3D = null
var _nearby_memory: Node3D = null
var _nearby_winter_gift: Node3D = null
var _nearby_snowball: Node3D = null
var _nearby_npc: Node3D = null
var _nearby_pet: Node3D = null
var _last_prompt: String = ""

var _romance_timer: float = 0.0
var _romance_anim: String = "hug"
var _romance_face_yaw: float = 0.0
var _active_outfit_id: String = "glb:ben.glb"
var _playing_as_sevgilim: bool = false
var _last_sync_anim: String = "idle"

var _speech_timer: float = 0.0
var _blob_shadow: MeshInstance3D = null


func _ready() -> void:
	_yaw = rotation.y
	_pitch = deg_to_rad(clampf(default_pitch_deg, min_pitch_deg, max_pitch_deg))
	_target_pitch = _pitch
	_target_zoom = clampf(_camera.position.z, min_zoom, max_zoom)
	_current_zoom = _target_zoom
	_default_pivot_pos = _camera_pivot.position
	_apply_camera_transform()

	# Eski kırmızı kapsülü gizleyip GLB/stilize mavi-lacivert avatar yuvasını bağla
	if _body_mesh != null:
		_body_mesh.visible = false
	_avatar_rig = AvatarRigScript.new()
	_avatar_rig.name = "AvatarRig"
	add_child(_avatar_rig)
	_avatar_rig.call(
		"setup",
		"res://assets/avatars/ben.glb",
		1.78,
		Color(0.14, 0.24, 0.48), # Mavi-lacivert ceket
		Color(0.84, 0.91, 0.97), # Açık mavi-krem gömlek detayı
		false
	)

	_blob_shadow = AssetRegistry.create_blob_shadow(0.92, 0.92, 0.022)
	add_child(_blob_shadow)

	if _speech_bubble != null:
		_speech_bubble.visible = false
		_speech_bubble.text = ""

	if _mp != null and _mp.has_signal("remote_interaction_received"):
		_mp.connect("remote_interaction_received", _on_remote_interaction)


func apply_character_role(play_as_sevgilim: bool) -> void:
	_playing_as_sevgilim = play_as_sevgilim
	if _avatar_rig == null:
		return
	if play_as_sevgilim:
		_active_outfit_id = "glb:sevgilim.glb"
		_avatar_rig.call("setup", "res://assets/avatars/sevgilim.glb", 1.68, Color(0.56, 0.14, 0.22), Color(0.95, 0.90, 0.80), true)
	else:
		_active_outfit_id = "glb:ben.glb"
		_avatar_rig.call("setup", "res://assets/avatars/ben.glb", 1.78, Color(0.14, 0.24, 0.48), Color(0.84, 0.91, 0.97), false)


func get_sync_anim_state() -> String:
	if is_driving:
		return "sit_car"
	if _is_sitting:
		return "sit"
	if _romance_timer > 0.0:
		return _romance_anim
	if _emote_timer > 0.0:
		return "laugh"
	if _is_carrying_partner:
		return "carry"
	if _is_holding_hands:
		return "hold_hands"
	return _last_sync_anim


func _on_remote_interaction(kind: String) -> void:
	if kind == "hug" or kind == "kiss" or kind == "warm_hands":
		_try_start_romance(kind, false)
	elif kind == "hold_hands":
		if not _is_holding_hands:
			_toggle_hold_hands(false)
	elif kind == "hold_hands_stop":
		if _is_holding_hands:
			_toggle_hold_hands(false)
	elif kind == "laugh":
		_spawn_heart_particles(global_position + Vector3(0.0, 1.85, 0.0), 4, true)
		if _city_audio != null and _city_audio.has_method("play_player_sfx"):
			_city_audio.call("play_player_sfx", "laugh")
	elif kind == "carry_start":
		_spawn_heart_particles(global_position + Vector3(0.0, 1.8, 0.0), 5, false)
		if _city_audio != null and _city_audio.has_method("play_interaction_chime"):
			_city_audio.call("play_interaction_chime")
	elif kind == "new_year_2027":
		trigger_new_year_celebration(false)
	elif kind == "snowball":
		var we := _get_winter_event()
		if we != null and we.has_method("throw_snowball") and _partner != null and is_instance_valid(_partner):
			we.call("throw_snowball", _partner.global_position, global_position)


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_WINDOW_FOCUS_OUT and _is_rotating:
		_is_rotating = false
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _input(event: InputEvent) -> void:
	if _is_rotating and event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_RIGHT and not mb.pressed:
			_is_rotating = false
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_RIGHT:
			_is_rotating = mb.pressed
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if _is_rotating else Input.MOUSE_MODE_VISIBLE
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP and not _is_cockpit_mode:
			_target_zoom = clampf(_target_zoom - zoom_step, min_zoom, max_zoom)
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and not _is_cockpit_mode:
			_target_zoom = clampf(_target_zoom + zoom_step, min_zoom, max_zoom)
	elif event is InputEventMouseMotion and _is_rotating:
		var mm := event as InputEventMouseMotion
		if _is_cockpit_mode:
			_cockpit_look_yaw = clampf(_cockpit_look_yaw - mm.relative.x * mouse_sensitivity, deg_to_rad(-88.0), deg_to_rad(88.0))
			_cockpit_look_pitch = clampf(_cockpit_look_pitch - mm.relative.y * mouse_sensitivity, deg_to_rad(-24.0), deg_to_rad(28.0))
		else:
			_yaw = wrapf(_yaw - mm.relative.x * mouse_sensitivity, -PI, PI)
			_target_pitch = clampf(
				_target_pitch - mm.relative.y * mouse_sensitivity,
				deg_to_rad(min_pitch_deg),
				deg_to_rad(max_pitch_deg)
			)
			_pitch = _target_pitch
	elif event is InputEventKey and not is_chat_open:
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo:
			if ke.physical_keycode == KEY_C:
				_cycle_camera_preset()
				get_viewport().set_input_as_handled()
			elif ke.physical_keycode == KEY_E and not is_driving:
				_handle_context_e_interaction()
				get_viewport().set_input_as_handled()
			elif ke.physical_keycode == KEY_F:
				_toggle_car_interaction()
				get_viewport().set_input_as_handled()
			elif ke.physical_keycode == KEY_V and not is_driving:
				_summon_car()
				get_viewport().set_input_as_handled()
			elif ke.physical_keycode == KEY_L and not is_driving and not _is_sitting:
				_toggle_carry_partner()
				get_viewport().set_input_as_handled()
			elif ke.physical_keycode == KEY_H and not is_driving and not _is_sitting and not _is_carrying_partner:
				_try_start_romance("hug")
				get_viewport().set_input_as_handled()
			elif ke.physical_keycode == KEY_K and not is_driving and not _is_sitting and not _is_carrying_partner:
				_try_start_romance("kiss")
				get_viewport().set_input_as_handled()
			elif ke.physical_keycode == KEY_J and not is_driving and not _is_sitting and not _is_carrying_partner:
				_toggle_hold_hands()
				get_viewport().set_input_as_handled()
			elif ke.physical_keycode == KEY_Q and not is_driving and not _is_sitting:
				_trigger_laugh_emote()
				get_viewport().set_input_as_handled()
			elif ke.physical_keycode == KEY_R and is_driving and _car != null:
				if _car.has_method("toggle_radio"):
					_car.call("toggle_radio")
				get_viewport().set_input_as_handled()
			elif ke.physical_keycode == KEY_N and is_driving and _car != null:
				if _car.has_method("next_radio_track"):
					_car.call("next_radio_track")
				get_viewport().set_input_as_handled()


func _physics_process(delta: float) -> void:
	_current_zoom = lerpf(_current_zoom, _target_zoom, minf(1.0, zoom_smooth * delta))
	_pitch = lerpf(_pitch, _target_pitch, minf(1.0, pitch_smooth * delta))

	if _speech_timer > 0.0:
		_speech_timer -= delta
		if _speech_timer <= 0.0 and _speech_bubble != null:
			_speech_bubble.visible = false
			_speech_bubble.text = ""

	_update_nearby_interactions()

	if _blob_shadow != null:
		_blob_shadow.visible = (not is_driving) and (not _is_riding_boat)

	if _is_riding_boat:
		var mw := _get_magic_world()
		if mw != null and mw.has_method("get_boat_seat_transform"):
			var seat_xf: Transform3D = mw.call("get_boat_seat_transform", false)
			global_position = seat_xf.origin
			if _avatar_rig != null:
				_avatar_rig.rotation.y = seat_xf.basis.get_euler().y
				_avatar_rig.call("update_animation", "sit", 0.0, delta)
		velocity = Vector3.ZERO
		_apply_camera_transform()
		return

	if is_driving and _car != null and is_instance_valid(_car):
		if _car.has_method("set_input_blocked"):
			_car.call("set_input_blocked", is_chat_open)
		global_position = _car.global_position
		velocity = Vector3.ZERO
		if _is_cockpit_mode:
			if not _is_rotating:
				_cockpit_look_yaw = lerpf(_cockpit_look_yaw, 0.0, minf(1.0, 3.0 * delta))
				_cockpit_look_pitch = lerpf(_cockpit_look_pitch, 0.0, minf(1.0, 3.0 * delta))
			_apply_cockpit_camera()
		else:
			if not _is_rotating:
				_yaw = lerp_angle(_yaw, _car.rotation.y, minf(1.0, 4.5 * delta))
			_apply_camera_transform()
		return

	_apply_camera_transform()

	if _romance_timer > 0.0:
		_romance_timer -= delta
		velocity = Vector3.ZERO
		if _avatar_rig != null:
			_avatar_rig.rotation.y = lerp_angle(_avatar_rig.rotation.y, _romance_face_yaw, minf(1.0, 10.0 * delta))
			_avatar_rig.call("update_animation", _romance_anim, 0.0, delta)
		if _romance_timer <= 0.0 and not is_driving and not _is_sitting:
			_body_collision.disabled = false
		return

	if _is_sitting:
		velocity = Vector3.ZERO
		if _avatar_rig != null:
			_avatar_rig.call("update_animation", "sit", 0.0, delta)
		if not is_chat_open and Input.is_physical_key_pressed(KEY_SPACE):
			_stand_up()
		return

	if not is_on_floor():
		velocity.y -= _gravity * delta
	elif not is_chat_open and Input.is_physical_key_pressed(KEY_SPACE):
		velocity.y = jump_velocity

	var input_x := 0.0
	var input_z := 0.0
	if not is_chat_open:
		input_x = float(Input.is_physical_key_pressed(KEY_D)) - float(Input.is_physical_key_pressed(KEY_A))
		input_z = float(Input.is_physical_key_pressed(KEY_S)) - float(Input.is_physical_key_pressed(KEY_W))
		if touch_move_input.length_squared() > 0.01:
			input_x += touch_move_input.x
			input_z += touch_move_input.y

	var move_basis := Basis(Vector3.UP, _yaw)
	var direction := (move_basis * Vector3(input_x, 0.0, input_z))
	direction.y = 0.0
	if direction.length_squared() > 0.001:
		direction = direction.normalized()
		var touch_sprint := touch_move_input.length() > 0.88
		var speed := run_speed if (Input.is_key_pressed(KEY_SHIFT) or touch_sprint) else walk_speed
		velocity.x = direction.x * speed
		velocity.z = direction.z * speed
		if _avatar_rig != null:
			var move_yaw := atan2(-direction.x, -direction.z)
			_avatar_rig.rotation.y = lerp_angle(_avatar_rig.rotation.y, move_yaw, minf(1.0, 11.0 * delta))
	else:
		velocity.x = move_toward(velocity.x, 0.0, walk_speed * 6.0 * delta)
		velocity.z = move_toward(velocity.z, 0.0, walk_speed * 6.0 * delta)

	_apply_water_boundary(delta)
	move_and_slide()

	if global_position.y < -20.0:
		global_position = Vector3(0.0, 2.0, 0.0)
		velocity = Vector3.ZERO

	if _avatar_rig != null:
		var h_speed := Vector2(velocity.x, velocity.z).length()
		var anim_state := "idle"
		if _emote_timer > 0.0:
			_emote_timer -= delta
			anim_state = "laugh"
		elif _is_carrying_partner:
			anim_state = "carry"
		elif _is_holding_hands:
			anim_state = "hold_hands"
			_hold_hands_heart_accum += delta
			if _hold_hands_heart_accum >= 3.2:
				_hold_hands_heart_accum = 0.0
				_spawn_heart_particles(global_position + Vector3(0.0, 1.65, 0.0), 2, false)
		elif h_speed > 0.3:
			anim_state = "walk"
		_last_sync_anim = "run" if (anim_state == "walk" and h_speed > 9.5) else anim_state
		_avatar_rig.call("update_animation", anim_state, h_speed, delta)
	if _blob_shadow != null:
		_blob_shadow.visible = not is_driving


func _apply_water_boundary(delta: float) -> void:
	if _city_gen == null or not _city_gen.has_method("is_position_in_water"):
		return
	var h_vel := Vector2(velocity.x, velocity.z)
	if h_vel.length_squared() < 0.0001:
		return

	var cur_xz := Vector2(global_position.x, global_position.z)
	if bool(_city_gen.call("is_position_in_water", cur_xz)):
		return

	var step_vec := h_vel * delta
	var probe_dir := h_vel.normalized()
	var probe_dist := maxf(step_vec.length(), 0.45)
	var next_xz := cur_xz + probe_dir * probe_dist
	if not bool(_city_gen.call("is_position_in_water", next_xz)):
		return

	var try_x := Vector2(cur_xz.x + signf(velocity.x) * maxf(absf(velocity.x * delta), 0.45), cur_xz.y)
	var try_z := Vector2(cur_xz.x, cur_xz.y + signf(velocity.z) * maxf(absf(velocity.z * delta), 0.45))
	var can_x := absf(velocity.x) > 0.01 and not bool(_city_gen.call("is_position_in_water", try_x))
	var can_z := absf(velocity.z) > 0.01 and not bool(_city_gen.call("is_position_in_water", try_z))
	if can_x and not can_z:
		velocity.z = 0.0
	elif can_z and not can_x:
		velocity.x = 0.0
	else:
		velocity.x = 0.0
		velocity.z = 0.0


func _apply_camera_transform() -> void:
	_camera_pivot.position = _default_pivot_pos
	_camera_pivot.rotation = Vector3(_pitch, _yaw, 0.0)
	var safe_z := _current_zoom
	if _pitch > 0.05:
		var max_z_above_ground := (_default_pivot_pos.y - 0.55) / maxf(sin(_pitch), 0.01)
		safe_z = minf(safe_z, maxf(1.85, max_z_above_ground))
	_camera.position = Vector3(0.0, 0.0, safe_z)


func apply_touch_pinch_zoom(delta_zoom: float) -> void:
	_target_zoom = clampf(_target_zoom + delta_zoom, min_zoom, max_zoom)


func _get_magic_world() -> Node:
	if _living_city != null and _living_city.has_method("get_magic_world"):
		return _living_city.call("get_magic_world")
	return null


func _get_winter_event() -> Node:
	if _living_city != null and _living_city.has_method("get_winter_event"):
		return _living_city.call("get_winter_event")
	return null


func trigger_new_year_celebration(broadcast_mp: bool = true) -> void:
	var we := _get_winter_event()
	if we == null or not we.has_method("start_new_year_celebration"):
		return
	we.call("start_new_year_celebration")
	if broadcast_mp and _mp != null and _mp.has_method("send_interaction"):
		_mp.call("send_interaction", "new_year_2027")


func _apply_cockpit_camera() -> void:
	if _car == null or not is_instance_valid(_car) or not _car.has_method("get_cockpit_camera_transform"):
		_apply_camera_transform()
		return
	var cockpit_xf: Transform3D = _car.call("get_cockpit_camera_transform")
	_camera_pivot.global_position = cockpit_xf.origin
	var look_basis := cockpit_xf.basis * Basis(Vector3.UP, _cockpit_look_yaw) * Basis(Vector3.RIGHT, _cockpit_look_pitch)
	_camera_pivot.global_basis = look_basis
	_camera.position = Vector3.ZERO


func _cycle_camera_preset() -> void:
	if is_driving:
		# Arabadayken 4 mod: Omuz Üstü -> Sanalika İzometrik -> Kuşbakışı -> Kokpit (İç)
		if _is_cockpit_mode:
			_is_cockpit_mode = false
			_preset_index = 0
		elif _preset_index == CAMERA_PRESETS.size() - 1:
			_is_cockpit_mode = true
			_cockpit_look_yaw = 0.0
			_cockpit_look_pitch = 0.0
			camera_preset_changed.emit("Kokpit (İç)")
			return
		else:
			_preset_index = (_preset_index + 1) % CAMERA_PRESETS.size()
	else:
		_is_cockpit_mode = false
		_preset_index = (_preset_index + 1) % CAMERA_PRESETS.size()

	var preset: Dictionary = CAMERA_PRESETS[_preset_index]
	_target_pitch = deg_to_rad(clampf(float(preset["pitch"]), min_pitch_deg, max_pitch_deg))
	_target_zoom = clampf(float(preset["zoom"]), min_zoom, max_zoom)
	camera_preset_changed.emit(str(preset["name"]))


func get_current_preset_name() -> String:
	if _is_cockpit_mode:
		return "Kokpit (İç)"
	return str(CAMERA_PRESETS[_preset_index]["name"])


func get_look_yaw() -> float:
	if _is_cockpit_mode and _car != null and is_instance_valid(_car):
		return wrapf(_car.rotation.y + _cockpit_look_yaw, -PI, PI)
	return _yaw


func get_avatar_yaw() -> float:
	if _avatar_rig != null:
		return _avatar_rig.rotation.y
	return _yaw


func get_camera() -> Camera3D:
	return _camera


func apply_touch_camera_delta(rel: Vector2) -> void:
	if _is_cockpit_mode:
		_cockpit_look_yaw = clampf(_cockpit_look_yaw - rel.x * mouse_sensitivity * 1.2, deg_to_rad(-88.0), deg_to_rad(88.0))
		_cockpit_look_pitch = clampf(_cockpit_look_pitch - rel.y * mouse_sensitivity * 1.2, deg_to_rad(-24.0), deg_to_rad(28.0))
	else:
		_yaw = wrapf(_yaw - rel.x * mouse_sensitivity * 1.2, -PI, PI)
		_target_pitch = clampf(
			_target_pitch - rel.y * mouse_sensitivity * 1.2,
			deg_to_rad(min_pitch_deg),
			deg_to_rad(max_pitch_deg)
		)
		_pitch = _target_pitch


func trigger_touch_action(action_key: String) -> void:
	if is_chat_open:
		return
	match action_key:
		"E":
			if not is_driving:
				_handle_context_e_interaction()
		"H":
			if not is_driving and not _is_sitting and not _is_carrying_partner:
				_try_start_romance("hug")
		"K":
			if not is_driving and not _is_sitting and not _is_carrying_partner:
				_try_start_romance("kiss")
		"L":
			if not is_driving and not _is_sitting:
				_toggle_carry_partner()
		"F":
			_toggle_car_interaction()
		"C":
			_cycle_camera_preset()


func teleport_to(world_xz: Vector2) -> void:
	if _is_carrying_partner:
		_put_down_partner()
	if is_driving:
		_exit_car()
	if _is_sitting:
		_stand_up()
	var target_xz := world_xz
	if _city_gen != null and _city_gen.has_method("find_nearest_dry_position"):
		target_xz = _city_gen.call("find_nearest_dry_position", world_xz)
	global_position = Vector3(target_xz.x, 1.5, target_xz.y)
	velocity = Vector3.ZERO
	if _partner != null and is_instance_valid(_partner) and _partner.has_method("teleport_near"):
		_partner.call("teleport_near", global_position)


func show_speech_bubble(message: String) -> void:
	var clean := message.strip_edges()
	if clean.is_empty():
		return

	var low_clean := clean.to_lower()
	if low_clean == "/yeniyil" or low_clean == "/yeniyıl" or low_clean == "/2027":
		trigger_new_year_celebration(true)
		return

	# Partner sohbet komutlarını kontrol et
	var action_tag := ""
	if _partner != null and is_instance_valid(_partner) and _partner.has_method("handle_chat_command"):
		action_tag = str(_partner.call("handle_chat_command", clean))

	if action_tag == "romance_hug":
		_try_start_romance("hug")
		return
	elif action_tag == "romance_kiss":
		_try_start_romance("kiss")
		return
	elif action_tag == "hold_hands":
		_toggle_hold_hands()
		return
	elif action_tag == "laugh":
		_trigger_laugh_emote()
		return

	if _mp != null and _mp.has_method("send_chat"):
		_mp.call("send_chat", clean)

	if _speech_bubble == null:
		return
	if clean.length() > 140:
		clean = clean.substr(0, 140) + "..."
	var sender_name := "Müge" if _playing_as_sevgilim else "Sefer"
	_speech_bubble.text = "%s: %s" % [sender_name, clean]
	_speech_bubble.visible = true
	_speech_timer = 5.0

	_speech_bubble.scale = Vector3(0.65, 0.65, 0.65)
	var tw := create_tween()
	tw.tween_property(_speech_bubble, "scale", Vector3.ONE, 0.16).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)


func _try_start_romance(kind: String, broadcast_mp: bool = true) -> void:
	if _partner == null or not is_instance_valid(_partner) or is_driving or _is_sitting:
		return
	var diff := Vector2(_partner.global_position.x - global_position.x, _partner.global_position.z - global_position.z)
	var dist := diff.length()
	if dist > partner_interact_distance + 1.2:
		return

	var dir := diff.normalized() if dist > 0.01 else Vector2(0.0, -1.0)
	var close_dist := 0.50 if kind == "warm_hands" else (0.34 if kind == "hug" else 0.30)
	var partner_target := Vector3(
		global_position.x + dir.x * close_dist,
		global_position.y,
		global_position.z + dir.y * close_dist
	)
	_romance_face_yaw = atan2(-dir.x, -dir.y)
	var partner_face_yaw := atan2(dir.x, dir.y)
	_romance_anim = kind
	_romance_timer = 2.2
	_body_collision.disabled = true
	velocity = Vector3.ZERO

	if _partner.has_method("start_romance_interaction"):
		_partner.call("start_romance_interaction", kind, partner_target, partner_face_yaw)

	var mid_pos := (global_position + partner_target) * 0.5 + Vector3(0.0, 1.35 if kind == "warm_hands" else 1.55, 0.0)
	_spawn_heart_particles(mid_pos, 7 if kind == "kiss" else 6, kind == "warm_hands")
	if _city_audio != null:
		if _city_audio.has_method("play_player_sfx"):
			_city_audio.call("play_player_sfx", "muge" if _playing_as_sevgilim else "sefer")
		if _city_audio.has_method("play_interaction_chime"):
			_city_audio.call("play_interaction_chime")
	if broadcast_mp and _mp != null and _mp.has_method("send_interaction"):
		_mp.call("send_interaction", kind)


func _toggle_hold_hands(broadcast_mp: bool = true) -> void:
	if _is_holding_hands:
		_is_holding_hands = false
		if _partner != null and is_instance_valid(_partner) and _partner.has_method("stop_holding_hands"):
			_partner.call("stop_holding_hands")
		if broadcast_mp and _mp != null and _mp.has_method("send_interaction"):
			_mp.call("send_interaction", "hold_hands_stop")
		_update_nearby_interactions()
		return
	if _partner == null or not is_instance_valid(_partner) or is_driving or _is_sitting or _is_carrying_partner:
		return
	var d := Vector2(global_position.x - _partner.global_position.x, global_position.z - _partner.global_position.z).length()
	if d > partner_interact_distance + 1.2:
		return
	_is_holding_hands = true
	_hold_hands_heart_accum = 0.0
	if _partner.has_method("start_holding_hands"):
		_partner.call("start_holding_hands", self)
	_spawn_heart_particles(global_position + Vector3(0.0, 1.55, 0.0), 4, false)
	if _city_audio != null:
		if _city_audio.has_method("play_player_sfx"):
			_city_audio.call("play_player_sfx", "emote")
		if _city_audio.has_method("play_interaction_chime"):
			_city_audio.call("play_interaction_chime")
	if broadcast_mp and _mp != null and _mp.has_method("send_interaction"):
		_mp.call("send_interaction", "hold_hands")
	_update_nearby_interactions()


func _trigger_laugh_emote(broadcast_mp: bool = true) -> void:
	_emote_timer = 2.0
	_spawn_heart_particles(global_position + Vector3(0.0, 1.85, 0.0), 4, true)
	show_speech_bubble("Hahaha! 😊✨")
	if _city_audio != null and _city_audio.has_method("play_player_sfx"):
		_city_audio.call("play_player_sfx", "laugh")
	if broadcast_mp and _mp != null and _mp.has_method("send_interaction"):
		_mp.call("send_interaction", "laugh")


func _spawn_heart_particles(origin: Vector3, count: int, warm_gold: bool = false) -> void:
	var parent_node := get_parent()
	if parent_node == null:
		return
	var colors: Array[Color] = []
	if warm_gold:
		colors.assign([
			Color(1.0, 0.78, 0.24),
			Color(1.0, 0.48, 0.66),
			Color(1.0, 0.90, 0.44),
		])
	else:
		colors.assign([
			Color(1.0, 0.25, 0.42),
			Color(1.0, 0.52, 0.70),
			Color(0.96, 0.18, 0.30),
		])
	for i in range(count):
		var heart := Label3D.new()
		heart.text = "✨" if (warm_gold and i % 2 == 0) else ("❤" if (i % 2 == 0) else "💕")
		heart.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		heart.shaded = false
		heart.pixel_size = 0.0085
		heart.font_size = 44
		heart.outline_size = 6
		heart.modulate = colors[i % colors.size()]
		heart.outline_modulate = Color(1.0, 0.94, 0.96, 0.9)
		var angle := TAU * float(i) / float(count)
		var start_pos := origin + Vector3(cos(angle) * 0.22, float(i % 3) * 0.10, sin(angle) * 0.22)
		var end_pos := start_pos + Vector3(cos(angle) * 0.48, 1.35 + float(i % 3) * 0.25, sin(angle) * 0.48)
		heart.position = start_pos
		heart.scale = Vector3(0.35, 0.35, 0.35)
		parent_node.add_child(heart)

		var tw := create_tween()
		tw.set_parallel(true)
		tw.tween_property(heart, "position", end_pos, 1.7 + float(i % 3) * 0.15).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
		tw.tween_property(heart, "scale", Vector3.ONE, 0.35).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
		tw.tween_property(heart, "modulate:a", 0.0, 0.65).set_delay(1.05)
		tw.tween_property(heart, "outline_modulate:a", 0.0, 0.65).set_delay(1.05)
		tw.chain().tween_callback(heart.queue_free)


func _find_nearest_in_group(group_name: String, max_dist: float) -> Node3D:
	var best: Node3D = null
	var best_sq := max_dist * max_dist
	for node in get_tree().get_nodes_in_group(group_name):
		if not (node is Node3D):
			continue
		var n3 := node as Node3D
		var d_sq := Vector2(global_position.x - n3.global_position.x, global_position.z - n3.global_position.z).length_squared()
		if d_sq < best_sq:
			best_sq = d_sq
			best = n3
	return best


func _update_nearby_interactions() -> void:
	var prompt := ""
	if is_driving:
		prompt = ""
	elif _is_riding_boat:
		prompt = "[E] İskelede İn  |  W/S: Süzül"
	elif _is_sitting:
		prompt = "[E] Kalk"
	elif _is_carrying_partner:
		prompt = "[L] Yere İndir"
	else:
		_nearby_bench = _find_nearest_in_group("interactive_bench", bench_interact_distance)
		_nearby_cafe = _find_nearest_in_group("interactive_cafe", 2.8)
		_nearby_salep = _find_nearest_in_group("interactive_salep", 3.0)
		_nearby_pier = _find_nearest_in_group("interactive_pier", 3.8)
		_nearby_interior_door = _find_nearest_in_group("interactive_interior_door", 3.2)
		_nearby_interior_exit = _find_nearest_in_group("interactive_interior_exit", 3.2)
		_nearby_memory = _find_nearest_in_group("interactive_memory", 3.0)
		_nearby_winter_gift = _find_nearest_in_group("interactive_winter_gift", 3.0)
		_nearby_snowball = _find_nearest_in_group("interactive_snowball", 3.2)
		_nearby_pet = _find_nearest_in_group("interactive_pet", 2.4)
		_nearby_npc = _find_nearest_in_group("interactive_npc", 2.6)

		var car_dist_sq := INF
		if _car != null and is_instance_valid(_car):
			car_dist_sq = Vector2(global_position.x - _car.global_position.x, global_position.z - _car.global_position.z).length_squared()

		var partner_dist_sq := INF
		var partner_cold := false
		if _partner != null and is_instance_valid(_partner):
			partner_dist_sq = Vector2(global_position.x - _partner.global_position.x, global_position.z - _partner.global_position.z).length_squared()
			if _partner.has_method("is_cold"):
				partner_cold = bool(_partner.call("is_cold"))

		var parts: PackedStringArray = PackedStringArray()
		if car_dist_sq <= car_interact_distance * car_interact_distance:
			parts.append("[F] Arabaya Bin")

		if _nearby_interior_exit != null:
			parts.append("[E] Eskişehir'e Dön")
		elif _nearby_interior_door != null:
			parts.append("[E] Sıcak Kafe / Odaya Gir")
		elif _nearby_pier != null:
			parts.append("[E] Gondol / Ördek Botuna Bin")
		elif _nearby_winter_gift != null:
			parts.append("[E] Sürpriz Hediyeyi Aç 🎁")
		elif _nearby_snowball != null:
			parts.append("[E] Kartopu At & Sıcak Çikolata ⛄")
		elif _nearby_memory != null:
			parts.append("[E] Anı Noktasına Bak")
		elif _nearby_salep != null:
			parts.append("[E] Sıcak Salep & Kestane Al")
		elif _nearby_cafe != null:
			parts.append("[E] Kafede Otur")
		elif partner_cold and partner_dist_sq <= partner_interact_distance * partner_interact_distance:
			parts.append("[E] Ellerini Isıt")
		elif _nearby_pet != null:
			parts.append("[E] Sev")
		elif _nearby_npc != null:
			parts.append("[E] Selam Ver")
		elif _nearby_bench != null:
			parts.append("[E] Otur")

		if partner_dist_sq <= partner_interact_distance * partner_interact_distance and _romance_timer <= 0.0:
			if _is_holding_hands:
				parts.append("[J] Elini Bırak | [H] Sarıl | [K] Öp")
			else:
				parts.append("[H] Sarıl | [K] Öp | [J] El Ele | [L] Kucakla")

		prompt = "   ".join(parts)

	if prompt != _last_prompt:
		_last_prompt = prompt
		interaction_prompt_changed.emit(prompt)


func _handle_context_e_interaction() -> void:
	if _is_riding_boat:
		_exit_boat()
		return
	if _is_sitting:
		_stand_up()
		return
	if _is_carrying_partner:
		return

	var mw := _get_magic_world()
	if _nearby_interior_exit != null and mw != null and mw.has_method("exit_interior"):
		var ret_pos: Vector3 = mw.call("exit_interior")
		global_position = ret_pos
		velocity = Vector3.ZERO
		if _partner != null and is_instance_valid(_partner):
			_partner.global_position = ret_pos + Vector3(1.2, 0.0, 0.0)
		_update_nearby_interactions()
		return

	if _nearby_interior_door != null and mw != null and mw.has_method("enter_interior"):
		if _is_holding_hands:
			_toggle_hold_hands()
		var in_pos: Vector3 = mw.call("enter_interior")
		global_position = in_pos
		velocity = Vector3.ZERO
		if _partner != null and is_instance_valid(_partner):
			_partner.global_position = in_pos + Vector3(1.0, 0.0, -0.4)
		_target_pitch = deg_to_rad(-16.0)
		_target_zoom = 3.8
		_update_nearby_interactions()
		return

	if _nearby_pier != null and mw != null and mw.has_method("start_boat_ride"):
		_enter_boat(mw)
		return

	var we := _get_winter_event()
	if _nearby_winter_gift != null and we != null and we.has_method("open_surprise_gift"):
		we.call("open_surprise_gift")
		_spawn_heart_particles(global_position + Vector3(0.0, 1.85, 0.0), 8, true)
		return

	if _nearby_snowball != null and we != null and we.has_method("throw_snowball"):
		var target_p := _partner.global_position if (_partner != null and is_instance_valid(_partner)) else (global_position - global_transform.basis.z * 5.0)
		we.call("throw_snowball", global_position, target_p)
		show_speech_bubble("Kartopu geliyor & sıcak çikolata! ⛄☕")
		if _partner != null and is_instance_valid(_partner) and _partner.has_method("warm_up"):
			_partner.call("warm_up", "Hey kartopu! Sıcak çikolata süper ☕❄️")
		if _mp != null and _mp.has_method("send_interaction"):
			_mp.call("send_interaction", "snowball")
		return

	if _nearby_memory != null and mw != null and mw.has_method("trigger_memory_spot"):
		mw.call("trigger_memory_spot", _nearby_memory, global_position)
		_spawn_heart_particles(global_position + Vector3(0.0, 1.8, 0.0), 6, true)
		if _city_audio != null and _city_audio.has_method("play_interaction_chime"):
			_city_audio.call("play_interaction_chime")
		return

	if _nearby_salep != null and is_instance_valid(_nearby_salep):
		show_speech_bubble("İki sıcak salep ve kestane alalım! ☕")
		if _partner != null and is_instance_valid(_partner) and _partner.has_method("warm_up"):
			_partner.call("warm_up", "Tam zamanında, içim ısındı! ☕❤️")
		_spawn_heart_particles(global_position + Vector3(0.0, 1.8, 0.0), 5, true)
		if _city_audio != null and _city_audio.has_method("play_interaction_chime"):
			_city_audio.call("play_interaction_chime")
		return

	if _nearby_cafe != null and is_instance_valid(_nearby_cafe):
		_sit_at_cafe(_nearby_cafe)
		return

	if _partner != null and is_instance_valid(_partner) and _partner.has_method("is_cold") and bool(_partner.call("is_cold")):
		var pd := Vector2(global_position.x - _partner.global_position.x, global_position.z - _partner.global_position.z).length()
		if pd <= partner_interact_distance + 0.5:
			_try_start_romance("warm_hands")
			return

	if _nearby_pet != null and is_instance_valid(_nearby_pet) and _living_city != null and _living_city.has_method("pet_animal"):
		_living_city.call("pet_animal", _nearby_pet)
		return

	if _nearby_npc != null and is_instance_valid(_nearby_npc) and _living_city != null and _living_city.has_method("greet_npc"):
		_living_city.call("greet_npc", _nearby_npc, global_position)
		return

	_toggle_bench_interaction()


func _enter_boat(mw: Node) -> void:
	if _is_holding_hands:
		_toggle_hold_hands()
	_is_riding_boat = true
	velocity = Vector3.ZERO
	_body_collision.disabled = true
	mw.call("start_boat_ride")
	if _partner != null and is_instance_valid(_partner) and _partner.has_method("enter_boat"):
		_partner.call("enter_boat", mw)
	_target_pitch = deg_to_rad(-18.0)
	_target_zoom = 6.2
	_update_nearby_interactions()


func _exit_boat() -> void:
	if not _is_riding_boat:
		return
	_is_riding_boat = false
	_body_collision.disabled = false
	var mw := _get_magic_world()
	var exit_pos := global_position + Vector3(0.0, 0.5, 0.0)
	if mw != null and mw.has_method("stop_boat_ride"):
		exit_pos = mw.call("stop_boat_ride")
	global_position = exit_pos
	velocity = Vector3.ZERO
	if _partner != null and is_instance_valid(_partner) and _partner.has_method("exit_boat"):
		_partner.call("exit_boat", exit_pos + Vector3(1.1, 0.0, 0.0))
	_update_nearby_interactions()


func _sit_at_cafe(cafe: Node3D) -> void:
	_is_sitting = true
	_current_cafe = cafe
	_current_bench = null
	velocity = Vector3.ZERO
	_body_collision.disabled = true
	var seat_a: Vector3 = cafe.get_meta("seat_a", cafe.global_position)
	var yaw_a: float = float(cafe.get_meta("yaw_a", 0.0))
	global_position = seat_a
	if _avatar_rig != null:
		_avatar_rig.rotation.y = yaw_a
	if _partner != null and is_instance_valid(_partner) and _partner.has_method("sit_at_cafe"):
		var seat_b: Vector3 = cafe.get_meta("seat_b", cafe.global_position + Vector3(1.5, 0.0, 0.0))
		var yaw_b: float = float(cafe.get_meta("yaw_b", PI))
		_partner.call("sit_at_cafe", seat_b, yaw_b)
	# Romantik kahve sohbeti kamera açısı
	_target_pitch = deg_to_rad(-16.0)
	_target_zoom = 3.6
	_update_nearby_interactions()


func _toggle_carry_partner() -> void:
	if _is_carrying_partner:
		_put_down_partner()
		return
	if _partner == null or not is_instance_valid(_partner):
		return
	var d := Vector2(global_position.x - _partner.global_position.x, global_position.z - _partner.global_position.z).length()
	if d > partner_interact_distance + 0.6:
		return
	_is_carrying_partner = true
	if _partner.has_method("start_carried"):
		_partner.call("start_carried", self)
	_spawn_heart_particles(global_position + Vector3(0.0, 1.85, 0.0), 5, false)
	if _city_audio != null and _city_audio.has_method("play_interaction_chime"):
		_city_audio.call("play_interaction_chime")
	if _mp != null and _mp.has_method("send_interaction"):
		_mp.call("send_interaction", "carry_start")
	_update_nearby_interactions()


func _put_down_partner() -> void:
	if not _is_carrying_partner:
		return
	_is_carrying_partner = false
	if _partner != null and is_instance_valid(_partner) and _partner.has_method("stop_carried"):
		var ay := get_avatar_yaw()
		var drop := global_position + Vector3(-sin(ay), 0.0, -cos(ay)) * 0.95
		drop.y = 0.15
		_partner.call("stop_carried", drop)
	if _mp != null and _mp.has_method("send_interaction"):
		_mp.call("send_interaction", "carry_stop")
	_update_nearby_interactions()


func _toggle_car_interaction() -> void:
	if _car == null or not is_instance_valid(_car):
		return
	if is_driving:
		_exit_car()
		return
	var d_sq := Vector2(global_position.x - _car.global_position.x, global_position.z - _car.global_position.z).length_squared()
	if d_sq <= car_interact_distance * car_interact_distance:
		_enter_car()


func _enter_car() -> void:
	if _car == null or not is_instance_valid(_car):
		return
	if _is_carrying_partner:
		_put_down_partner()
	if _is_sitting:
		_stand_up()
	is_driving = true
	velocity = Vector3.ZERO
	if _avatar_rig != null:
		_avatar_rig.visible = false
	_body_collision.disabled = true
	if _car.has_method("set_driver_active"):
		_car.call("set_driver_active", true)
	if _partner != null and is_instance_valid(_partner) and _partner.has_method("enter_car"):
		_partner.call("enter_car", _car)
	global_position = _car.global_position
	_target_pitch = deg_to_rad(-22.0)
	_target_zoom = clampf(9.0, min_zoom, max_zoom)
	_update_nearby_interactions()


func _exit_car() -> void:
	if not is_driving:
		return
	is_driving = false
	if _is_cockpit_mode:
		_is_cockpit_mode = false
		_preset_index = 1
		var preset: Dictionary = CAMERA_PRESETS[_preset_index]
		_target_pitch = deg_to_rad(float(preset["pitch"]))
		_target_zoom = float(preset["zoom"])
		camera_preset_changed.emit(str(preset["name"]))

	var exit_pos := global_position + Vector3(-2.0, 0.25, 0.0)
	if _car != null and is_instance_valid(_car):
		if _car.has_method("set_driver_active"):
			_car.call("set_driver_active", false)
		if _car.has_method("get_exit_position"):
			exit_pos = _car.call("get_exit_position")
		if _partner != null and is_instance_valid(_partner) and _partner.has_method("exit_car"):
			_partner.call("exit_car", _car)
	global_position = exit_pos
	velocity = Vector3.ZERO
	if _avatar_rig != null:
		_avatar_rig.visible = true
	_body_collision.disabled = false
	_update_nearby_interactions()


func _summon_car() -> void:
	if _car == null or not is_instance_valid(_car) or is_driving:
		return
	if _car.has_method("summon_near"):
		_car.call("summon_near", global_position, _yaw)


# --- Gardırop Sistemi (assets/avatars/ben*.glb) ---

func get_active_outfit_id() -> String:
	return _active_outfit_id


func get_outfit_entries() -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	var seen: Dictionary = {}
	var prefix := "sevgilim" if _playing_as_sevgilim else "ben"
	var dir := DirAccess.open("res://assets/avatars")
	if dir != null:
		var files: Array[String] = []
		dir.list_dir_begin()
		var fname := dir.get_next()
		while not fname.is_empty():
			if not dir.current_is_dir():
				var low := fname.to_lower()
				if low.begins_with(prefix) and low.ends_with(".glb") and not low.ends_with(".import"):
					files.append(fname)
			fname = dir.get_next()
		dir.list_dir_end()
		files.sort()
		for gf in files:
			seen[gf] = true
			entries.append({
				"id": "glb:" + gf,
				"label": gf.get_basename().replace("_", " ").capitalize(),
				"path": "res://assets/avatars/" + gf,
			})

	# Web/HTML5 .pck export ortamında DirAccess boş dönerse ResourceLoader.exists ile güvenli fallback
	for known in [prefix + ".glb", prefix + "_2.glb", prefix + "_3.glb"]:
		if not seen.has(known) and ResourceLoader.exists("res://assets/avatars/" + known):
			entries.append({
				"id": "glb:" + known,
				"label": known.get_basename().replace("_", " ").capitalize(),
				"path": "res://assets/avatars/" + known,
			})

	# 5 şık Eskişehir kış & günlük gardırop kombini
	entries.append({"id": "preset:kase_kaban", "label": "🧥 Uzun Kaşe Kaban & Atkı", "path": ""})
	entries.append({"id": "preset:siyah_beyaz", "label": "🖤 Şık Siyah-Beyaz Kombin", "path": ""})
	entries.append({"id": "preset:kapusonlu", "label": "👟 Rahat Kapüşonlu & Spor", "path": ""})
	entries.append({"id": "preset:yilbasi", "label": "🎄 Yılbaşı Özel Kırmızı/Bordo", "path": ""})
	entries.append({"id": "preset:kot_kazak", "label": "👖 Günlük Kot & Kazak", "path": ""})
	return entries


func apply_outfit_by_id(outfit_id: String) -> void:
	for entry in get_outfit_entries():
		if str(entry.get("id", "")) == outfit_id:
			select_outfit(entry, false)
			return


func select_outfit(entry: Dictionary, broadcast_mp: bool = true) -> void:
	if _avatar_rig == null:
		return
	_active_outfit_id = str(entry.get("id", "preset:kase_kaban"))
	var path := str(entry.get("path", ""))
	var target_h := 1.68 if _playing_as_sevgilim else 1.78
	if _active_outfit_id.begins_with("preset:") and _avatar_rig.has_method("setup_outfit_preset"):
		_avatar_rig.call("setup_outfit_preset", _active_outfit_id, target_h, _playing_as_sevgilim)
	elif _playing_as_sevgilim:
		_avatar_rig.call("setup", path, 1.68, Color(0.56, 0.14, 0.22), Color(0.95, 0.90, 0.80), true)
	else:
		_avatar_rig.call("setup", path, 1.78, Color(0.14, 0.24, 0.48), Color(0.84, 0.91, 0.97), false)
	if broadcast_mp and _mp != null and _mp.has_method("send_outfit"):
		_mp.call("send_outfit", _active_outfit_id)


func _toggle_bench_interaction() -> void:
	if _is_sitting:
		_stand_up()
		return
	if _nearby_bench == null or not is_instance_valid(_nearby_bench):
		return

	_is_sitting = true
	_current_bench = _nearby_bench
	velocity = Vector3.ZERO
	_body_collision.disabled = true

	var bench_right := _current_bench.global_transform.basis.x
	var seat_center: Vector3 = _current_bench.get_meta("seat_position", _current_bench.global_position + Vector3(0.0, 0.26, 0.0))
	global_position = seat_center - bench_right * 0.42
	if _avatar_rig != null:
		var seat_yaw: float = float(_current_bench.get_meta("seat_yaw", _current_bench.rotation.y))
		_avatar_rig.rotation.y = wrapf(seat_yaw + PI, -PI, PI)

	if _partner != null and is_instance_valid(_partner) and _partner.has_method("sit_on_bench"):
		_partner.call("sit_on_bench", _current_bench)

	_update_nearby_interactions()


func _stand_up() -> void:
	if not _is_sitting:
		return
	var prev_bench := _current_bench
	var prev_cafe := _current_cafe
	var return_pos := global_position + Vector3(0.0, 0.3, 1.0)
	if prev_cafe != null and is_instance_valid(prev_cafe):
		return_pos = prev_cafe.get_meta("stand_pos", return_pos)
	elif prev_bench != null and is_instance_valid(prev_bench):
		return_pos = prev_bench.get_meta("stand_position", return_pos)
	_is_sitting = false
	_current_bench = null
	_current_cafe = null
	_body_collision.disabled = false
	global_position = return_pos
	velocity = Vector3.ZERO
	if _partner != null and is_instance_valid(_partner):
		if prev_cafe != null and _partner.has_method("stand_up_from_cafe"):
			_partner.call("stand_up_from_cafe", return_pos + Vector3(1.1, 0.0, 0.0))
		elif _partner.has_method("stand_up_from_bench"):
			_partner.call("stand_up_from_bench", prev_bench)
	_update_nearby_interactions()
