extends CharacterBody3D

## Partner Karakteri:
## - res://assets/avatars/sevgilim.glb varsa 1.68m olarak yükler; yoksa bordo-krem stilize 3D karakter gösterir.
## - Oyuncuyu ~2m mesafeden yumuşakça takip eder, Porsuk Çayı'na ve binalara girmez, Shift koşusuna uyum sağlar.
## - Banka yanına oturur, arabaya yan koltuğa biner (kokpitten görünür), harita ışınlanmasında yanına gelir.
## - Sohbet komutlarını ("gel", "bekle", "porsuk", "espark", "adalar", "kanatli") ve romantik etkileşimleri (H/K) destekler.

const AvatarRigScript := preload("res://avatar_rig.gd")
const AssetRegistry := preload("res://asset_registry.gd")

enum PartnerMode {
	FOLLOW = 0,
	WAIT = 1,
	GOTO = 2,
	SITTING = 3,
	IN_CAR = 4,
	ROMANCE = 5,
	CARRIED = 6,
	HOLD_HANDS = 7,
	IN_BOAT = 8,
}

@export var walk_speed: float = 6.2
@export var run_speed: float = 17.5
@export var follow_stop_dist: float = 1.95
@export var follow_resume_dist: float = 2.45

@onready var _player: Node3D = get_node_or_null("../Player") as Node3D
@onready var _city_gen: Node = get_node_or_null("../CityGenerator")

var _mode: int = PartnerMode.FOLLOW
var _goto_target: Vector2 = Vector2.ZERO
var _gravity: float = ProjectSettings.get_setting("physics/3d/default_gravity", 9.8)

var _avatar_rig: Node3D
var _blob_shadow: MeshInstance3D = null
var _body_collision: CollisionShape3D
var _speech_bubble: Label3D
var _speech_timer: float = 0.0

var _car_ref: Node3D = null
var _boat_magic_ref: Node = null
var _carry_holder: Node3D = null
var _romance_timer: float = 0.0
var _romance_anim: String = "hug"
var _romance_target_pos: Vector3 = Vector3.ZERO
var _romance_face_yaw: float = 0.0
var _is_moving: bool = false
var _active_outfit_id: String = "glb:sevgilim.glb"
var _as_sevgilim: bool = true

# Multiplayer ağ kontrolü (ikinci oyuncu bağlıyken AI durur, kopunca AI geri döner)
var _network_controlled: bool = false
var _net_target_pos: Vector3 = Vector3.ZERO
var _net_target_yaw: float = 0.0
var _net_anim_state: String = "idle"
var _net_speed: float = 0.0

# Kar / Gece üşüme mekaniği
var _env_is_cold: bool = false
var _cold_accum: float = 0.0
var _is_cold: bool = false


func _ready() -> void:
	_build_nodes()


func _build_nodes() -> void:
	_body_collision = CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.32
	cap.height = 1.68
	_body_collision.shape = cap
	_body_collision.position = Vector3(0.0, 0.84, 0.0)
	add_child(_body_collision)

	_avatar_rig = AvatarRigScript.new()
	_avatar_rig.name = "AvatarRig"
	add_child(_avatar_rig)
	_avatar_rig.call(
		"setup",
		"res://assets/avatars/sevgilim.glb",
		1.68,
		Color(0.56, 0.14, 0.22), # Bordo ceket/hırka
		Color(0.95, 0.90, 0.80), # Krem detay
		true
	)

	_blob_shadow = AssetRegistry.create_blob_shadow(0.86, 0.86, 0.022)
	add_child(_blob_shadow)

	_speech_bubble = Label3D.new()
	_speech_bubble.name = "SpeechBubble"
	_speech_bubble.position = Vector3(0.0, 2.25, 0.0)
	_speech_bubble.visible = false
	_speech_bubble.pixel_size = 0.0060
	_speech_bubble.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_speech_bubble.render_priority = 10
	_speech_bubble.modulate = Color(1.0, 0.94, 0.96)
	_speech_bubble.outline_modulate = Color(0.28, 0.08, 0.14, 0.96)
	_speech_bubble.font_size = 40
	_speech_bubble.outline_size = 13
	_speech_bubble.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_speech_bubble.width = 400.0
	add_child(_speech_bubble)


func show_speech_bubble(message: String, duration: float = 4.5) -> void:
	var clean := message.strip_edges()
	if clean.is_empty() or _speech_bubble == null:
		return
	_speech_bubble.text = clean
	_speech_bubble.visible = true
	_speech_timer = duration
	_speech_bubble.scale = Vector3(0.65, 0.65, 0.65)
	var tw := create_tween()
	tw.tween_property(_speech_bubble, "scale", Vector3.ONE, 0.16).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)


func sit_on_bench(bench: Node3D) -> void:
	if bench == null or not is_instance_valid(bench):
		return
	_mode = PartnerMode.SITTING
	velocity = Vector3.ZERO
	_body_collision.disabled = true
	var bench_right := bench.global_transform.basis.x
	var seat_center: Vector3 = bench.get_meta("seat_position", bench.global_position + Vector3(0.0, 0.26, 0.0))
	global_position = seat_center + bench_right * 0.48
	var seat_yaw: float = float(bench.get_meta("seat_yaw", bench.rotation.y))
	rotation.y = wrapf(seat_yaw + PI, -PI, PI)


func sit_at_cafe(seat_pos: Vector3, face_yaw: float) -> void:
	_mode = PartnerMode.SITTING
	velocity = Vector3.ZERO
	_body_collision.disabled = true
	global_position = seat_pos
	rotation = Vector3(0.0, face_yaw, 0.0)
	show_speech_bubble("Kahveler harika! ☕", 3.5)


func stand_up_from_cafe(stand_pos: Vector3) -> void:
	if _mode != PartnerMode.SITTING:
		return
	_mode = PartnerMode.FOLLOW
	_body_collision.disabled = false
	global_position = stand_pos
	rotation = Vector3.ZERO
	velocity = Vector3.ZERO


func start_carried(holder: Node3D) -> void:
	_carry_holder = holder
	_mode = PartnerMode.CARRIED
	velocity = Vector3.ZERO
	_body_collision.disabled = true
	warm_up("Ay çok tatlısın! 💕")


func stop_carried(drop_pos: Vector3) -> void:
	if _mode != PartnerMode.CARRIED:
		return
	_carry_holder = null
	_mode = PartnerMode.FOLLOW
	_body_collision.disabled = false
	rotation = Vector3.ZERO
	global_position = drop_pos
	velocity = Vector3.ZERO


func start_holding_hands(holder: Node3D) -> void:
	_carry_holder = holder
	_mode = PartnerMode.HOLD_HANDS
	velocity = Vector3.ZERO
	show_speech_bubble("El ele gezelim 💕", 3.5)


func stop_holding_hands() -> void:
	if _mode != PartnerMode.HOLD_HANDS:
		return
	_carry_holder = null
	_mode = PartnerMode.FOLLOW


func set_environment_cold(cold_env: bool) -> void:
	_env_is_cold = cold_env
	if not cold_env:
		_cold_accum = 0.0
		_is_cold = false


func is_cold() -> bool:
	return _is_cold


func warm_up(msg: String = "Şimdi ısındım ❤️") -> void:
	_is_cold = false
	_cold_accum = 0.0
	if not msg.is_empty():
		show_speech_bubble(msg, 4.0)


func stand_up_from_bench(bench: Node3D) -> void:
	if _mode != PartnerMode.SITTING:
		return
	_mode = PartnerMode.FOLLOW
	_body_collision.disabled = false
	if bench != null and is_instance_valid(bench):
		var bench_right := bench.global_transform.basis.x
		var stand_base: Vector3 = bench.get_meta("stand_position", global_position + Vector3(0.0, 0.2, 1.0))
		global_position = stand_base + bench_right * 0.75
	velocity = Vector3.ZERO


func enter_car(car: Node3D) -> void:
	if car == null or not is_instance_valid(car):
		return
	_car_ref = car
	_mode = PartnerMode.IN_CAR
	velocity = Vector3.ZERO
	_body_collision.disabled = true
	_sync_to_car_passenger_seat()


func exit_car(car: Node3D) -> void:
	_car_ref = null
	_mode = PartnerMode.FOLLOW
	_body_collision.disabled = false
	if car != null and is_instance_valid(car) and car.has_method("get_passenger_exit_position"):
		global_position = car.call("get_passenger_exit_position")
	velocity = Vector3.ZERO


func enter_boat(magic_world: Node) -> void:
	_boat_magic_ref = magic_world
	_mode = PartnerMode.IN_BOAT
	velocity = Vector3.ZERO
	_body_collision.disabled = true
	show_speech_bubble("Masal Şatosu manzarası harika! ✨", 4.0)


func exit_boat(exit_pos: Vector3) -> void:
	_boat_magic_ref = null
	_mode = PartnerMode.FOLLOW
	_body_collision.disabled = false
	global_position = exit_pos
	rotation = Vector3.ZERO
	velocity = Vector3.ZERO


func teleport_near(target_pos: Vector3) -> void:
	if _mode == PartnerMode.IN_CAR or _mode == PartnerMode.IN_BOAT:
		return
	if _mode == PartnerMode.SITTING:
		_mode = PartnerMode.FOLLOW
		_body_collision.disabled = false
	var desired := Vector2(target_pos.x - 1.8, target_pos.z + 0.8)
	if _city_gen != null and _city_gen.has_method("find_nearest_dry_position"):
		desired = _city_gen.call("find_nearest_dry_position", desired)
	global_position = Vector3(desired.x, 1.5, desired.y)
	velocity = Vector3.ZERO


func start_romance_interaction(kind: String, target_pos: Vector3, face_yaw: float) -> void:
	if _mode == PartnerMode.IN_CAR or _mode == PartnerMode.CARRIED:
		return
	_mode = PartnerMode.ROMANCE
	_romance_anim = kind
	_romance_timer = 2.2
	_romance_target_pos = target_pos
	_romance_face_yaw = face_yaw
	_body_collision.disabled = true
	velocity = Vector3.ZERO
	if kind == "warm_hands":
		warm_up("Şimdi ısındım ❤️")
	elif kind == "hug":
		if _is_cold:
			warm_up("Sarıldın, hemen ısındım ❤️")
		else:
			show_speech_bubble("Sarılalım 💕", 3.0)
	else:
		show_speech_bubble("😘❤️", 3.0)


# --- Gardırop Sistemi (assets/avatars/sevgilim*.glb) ---

func apply_character_role(as_sevgilim: bool) -> void:
	_as_sevgilim = as_sevgilim
	if _avatar_rig == null:
		return
	if as_sevgilim:
		_active_outfit_id = "glb:sevgilim.glb"
		_avatar_rig.call("setup", "res://assets/avatars/sevgilim.glb", 1.68, Color(0.56, 0.14, 0.22), Color(0.95, 0.90, 0.80), true)
	else:
		_active_outfit_id = "glb:ben.glb"
		_avatar_rig.call("setup", "res://assets/avatars/ben.glb", 1.78, Color(0.14, 0.24, 0.48), Color(0.84, 0.91, 0.97), false)


func set_network_controlled(enabled: bool) -> void:
	_network_controlled = enabled
	if enabled:
		_net_target_pos = global_position
		_net_target_yaw = rotation.y
		_body_collision.disabled = false
		show_speech_bubble("Bağlandım! ❤️", 3.5)
	else:
		_mode = PartnerMode.FOLLOW
		_body_collision.disabled = false


func apply_network_state(pos: Vector3, yaw: float, anim: String, speed: float) -> void:
	_net_target_pos = pos
	_net_target_yaw = yaw
	_net_anim_state = anim
	_net_speed = speed


func get_active_outfit_id() -> String:
	return _active_outfit_id


func get_outfit_entries() -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	var seen: Dictionary = {}
	var prefix := "sevgilim" if _as_sevgilim else "ben"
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

	# Web/HTML5 .pck export fallback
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
			select_outfit(entry)
			return


func select_outfit(entry: Dictionary) -> void:
	if _avatar_rig == null:
		return
	_active_outfit_id = str(entry.get("id", "preset:kase_kaban"))
	var path := str(entry.get("path", ""))
	var target_h := 1.68 if _as_sevgilim else 1.78
	if _active_outfit_id.begins_with("preset:") and _avatar_rig.has_method("setup_outfit_preset"):
		_avatar_rig.call("setup_outfit_preset", _active_outfit_id, target_h, _as_sevgilim)
	elif _as_sevgilim:
		_avatar_rig.call("setup", path, 1.68, Color(0.56, 0.14, 0.22), Color(0.95, 0.90, 0.80), true)
	else:
		_avatar_rig.call("setup", path, 1.78, Color(0.14, 0.24, 0.48), Color(0.84, 0.91, 0.97), false)


func handle_chat_command(raw_message: String) -> String:
	var low := raw_message.strip_edges().to_lower()
	if low.is_empty():
		return ""

	if low == "/saril" or low == "/sarıl":
		return "romance_hug"
	if low == "/op" or low == "/öp":
		return "romance_kiss"
	if low == "/elele" or low == "/el ele":
		return "hold_hands"
	if low == "/gul" or low == "/gül" or low == "/haha":
		return "laugh"

	if _mode == PartnerMode.IN_CAR:
		if low.contains("porsuk") or low.contains("adalar"):
			show_speech_bubble("Porsuk kenarına sürelim aşkım! 🌊", 4.0)
		elif low.contains("espark"):
			show_speech_bubble("Espark tarafına gidelim mi? ☕", 4.0)
		elif low.contains("kanat"):
			show_speech_bubble("Kanatlı'ya doğru sürelim!", 4.0)
		return ""

	if low.contains("bekle") or low == "dur":
		_mode = PartnerMode.WAIT
		show_speech_bubble("Tamam, burada bekliyorum.", 4.0)
		return ""
	if low.contains("gel") or low.contains("takip"):
		_mode = PartnerMode.FOLLOW
		show_speech_bubble("Geliyorum aşkım! 💕", 4.0)
		return ""

	var lm_target := _find_landmark_pos(low)
	if lm_target != Vector2.INF:
		_goto_target = lm_target
		_mode = PartnerMode.GOTO
		if low.contains("porsuk"):
			show_speech_bubble("Porsuk kenarında yürüyelim! 🌊", 4.5)
		elif low.contains("adalar"):
			show_speech_bubble("Adalar'a doğru geçelim! 💙", 4.5)
		elif low.contains("espark"):
			show_speech_bubble("Espark'ta kahve içelim mi? ☕", 4.5)
		elif low.contains("kanat"):
			show_speech_bubble("Kanatlı AVM tarafına gidiyorum!", 4.5)
		return ""

	return ""


func _find_landmark_pos(low_msg: String) -> Vector2:
	if _city_gen == null or not _city_gen.has_method("get_map_data"):
		return Vector2.INF
	var data: Dictionary = _city_gen.call("get_map_data")
	if low_msg.contains("porsuk") and bool(data.get("has_porsuk", false)):
		var p_pos: Vector2 = data.get("porsuk_label_pos", Vector2.ZERO)
		return _city_gen.call("find_nearest_dry_position", p_pos)
	for lm in data.get("landmarks", []):
		var nm := str(lm.get("name", "")).to_lower()
		if (low_msg.contains("espark") and nm.contains("espark")) \
			or ((low_msg.contains("kanatli") or low_msg.contains("kanatlı")) and nm.contains("kanat")) \
			or (low_msg.contains("adalar") and nm.contains("adalar")) \
			or (low_msg.contains("doktorlar") and nm.contains("doktor")):
			return _city_gen.call("find_nearest_dry_position", lm.get("pos", Vector2.ZERO))
	return Vector2.INF


func _sync_to_car_passenger_seat() -> void:
	if _car_ref == null or not is_instance_valid(_car_ref):
		return
	if _car_ref.has_method("get_passenger_seat_transform"):
		var seat_xf: Transform3D = _car_ref.call("get_passenger_seat_transform")
		global_transform = seat_xf


func _physics_process(delta: float) -> void:
	if _speech_timer > 0.0:
		_speech_timer -= delta
		if _speech_timer <= 0.0 and _speech_bubble != null:
			_speech_bubble.visible = false
			_speech_bubble.text = ""

	if _blob_shadow != null:
		_blob_shadow.visible = (_mode != PartnerMode.IN_CAR and _mode != PartnerMode.CARRIED and _mode != PartnerMode.IN_BOAT)

	# Multiplayer aktifken gerçek ikinci oyuncunun konum, yön ve animasyonunu yumuşak takip et
	if _network_controlled:
		global_position = global_position.lerp(_net_target_pos, minf(1.0, 12.0 * delta))
		rotation.y = lerp_angle(rotation.y, _net_target_yaw, minf(1.0, 12.0 * delta))
		var anim_play := "walk" if _net_anim_state == "run" else _net_anim_state
		var spd_play := 14.0 if _net_anim_state == "run" else _net_speed
		_avatar_rig.call("update_animation", anim_play, spd_play, delta)
		return

	if _mode == PartnerMode.HOLD_HANDS:
		if _carry_holder != null and is_instance_valid(_carry_holder):
			var holder_yaw: float = float(_carry_holder.call("get_avatar_yaw")) if _carry_holder.has_method("get_avatar_yaw") else _carry_holder.rotation.y
			var right := Vector3(cos(holder_yaw), 0.0, -sin(holder_yaw))
			var target_p := _carry_holder.global_position + right * 0.68
			var prev_p := global_position
			global_position = global_position.lerp(Vector3(target_p.x, _carry_holder.global_position.y, target_p.z), minf(1.0, 10.0 * delta))
			rotation.y = lerp_angle(rotation.y, holder_yaw, minf(1.0, 10.0 * delta))
			var step_spd := Vector2(global_position.x - prev_p.x, global_position.z - prev_p.z).length() / maxf(delta, 0.001)
			_avatar_rig.call("update_animation", "hold_hands", step_spd, delta)
		return

	if _mode == PartnerMode.CARRIED:
		if _carry_holder != null and is_instance_valid(_carry_holder):
			var holder_yaw: float = float(_carry_holder.call("get_avatar_yaw")) if _carry_holder.has_method("get_avatar_yaw") else _carry_holder.rotation.y
			var fwd := Vector3(-sin(holder_yaw), 0.0, -cos(holder_yaw))
			var right := Vector3(cos(holder_yaw), 0.0, -sin(holder_yaw))
			# Gerçekçi "gelin kucağı" (bridal carry): göğse yakın, kalça merkezli, baş sol omza yaslı hafif yatış
			var carry_basis := Basis(Vector3.UP, holder_yaw + PI) * Basis(Vector3.BACK, deg_to_rad(-68.0)) * Basis(Vector3.RIGHT, deg_to_rad(18.0))
			var pelvis_target := _carry_holder.global_position + fwd * 0.36 + right * 0.20 + Vector3(0.0, 1.04, 0.0)
			global_basis = carry_basis
			global_position = pelvis_target - carry_basis * Vector3(0.0, 0.84, 0.0)
		_avatar_rig.call("update_animation", "carried", 0.0, delta)
		return

	if _mode == PartnerMode.IN_BOAT:
		if _boat_magic_ref != null and is_instance_valid(_boat_magic_ref) and _boat_magic_ref.has_method("get_boat_seat_transform"):
			var b_xf: Transform3D = _boat_magic_ref.call("get_boat_seat_transform", true)
			global_transform = b_xf
		_avatar_rig.call("update_animation", "sit", 0.0, delta)
		return

	if _mode == PartnerMode.IN_CAR:
		_sync_to_car_passenger_seat()
		_avatar_rig.call("update_animation", "sit_car", 0.0, delta)
		return

	if _mode == PartnerMode.SITTING:
		_avatar_rig.call("update_animation", "sit", 0.0, delta)
		return

	if _mode == PartnerMode.ROMANCE:
		_romance_timer -= delta
		global_position = global_position.lerp(_romance_target_pos, minf(1.0, 9.0 * delta))
		rotation.y = lerp_angle(rotation.y, _romance_face_yaw, minf(1.0, 10.0 * delta))
		_avatar_rig.call("update_animation", _romance_anim, 0.0, delta)
		if _romance_timer <= 0.0:
			_body_collision.disabled = false
			_mode = PartnerMode.FOLLOW
		return

	# Kar yağarken veya Gece modunda ~28 saniye sonra üşüme başlar
	if _env_is_cold and not _is_cold:
		_cold_accum += delta
		if _cold_accum >= 28.0:
			_is_cold = true
			show_speech_bubble("Çok üşüdüm, ellerimi ısıtır mısın? ❄️", 5.5)

	if not is_on_floor():
		velocity.y -= _gravity * delta
	else:
		velocity.y = 0.0

	var move_dir := Vector2.ZERO
	var move_speed := 0.0

	if _mode == PartnerMode.FOLLOW and _player != null and is_instance_valid(_player):
		var to_player := Vector2(_player.global_position.x - global_position.x, _player.global_position.z - global_position.z)
		var dist := to_player.length()
		if dist > 38.0:
			teleport_near(_player.global_position)
		elif dist > follow_resume_dist or (_is_moving and dist > follow_stop_dist):
			_is_moving = true
			move_dir = to_player / maxf(dist, 0.001)
			var player_running := Input.is_key_pressed(KEY_SHIFT) or dist > 5.0
			move_speed = run_speed if player_running else walk_speed
		else:
			_is_moving = false
	elif _mode == PartnerMode.GOTO:
		var to_goal := _goto_target - Vector2(global_position.x, global_position.z)
		var dist := to_goal.length()
		if dist < 2.2:
			_mode = PartnerMode.WAIT
			show_speech_bubble("Geldik! 😊", 3.5)
		else:
			move_dir = to_goal / maxf(dist, 0.001)
			move_speed = walk_speed * 1.15
	else:
		_is_moving = false

	if move_speed > 0.1:
		velocity.x = move_dir.x * move_speed
		velocity.z = move_dir.y * move_speed
		var target_yaw := atan2(-move_dir.x, -move_dir.y)
		rotation.y = lerp_angle(rotation.y, target_yaw, minf(1.0, 9.0 * delta))
	else:
		velocity.x = move_toward(velocity.x, 0.0, walk_speed * 6.0 * delta)
		velocity.z = move_toward(velocity.z, 0.0, walk_speed * 6.0 * delta)

	_apply_water_boundary(delta)
	move_and_slide()

	if global_position.y < -20.0 and _player != null:
		teleport_near(_player.global_position)

	var horiz_speed := Vector2(velocity.x, velocity.z).length()
	var anim_state := "walk" if horiz_speed > 0.3 else ("shiver" if _is_cold else "idle")
	_avatar_rig.call("update_animation", anim_state, horiz_speed, delta)


func _apply_water_boundary(delta: float) -> void:
	if _city_gen == null or not _city_gen.has_method("is_position_in_water"):
		return
	var h_vel := Vector2(velocity.x, velocity.z)
	if h_vel.length_squared() < 0.0001:
		return
	var cur_xz := Vector2(global_position.x, global_position.z)
	if bool(_city_gen.call("is_position_in_water", cur_xz)):
		return
	var probe_dist := maxf((h_vel * delta).length(), 0.45)
	var next_xz := cur_xz + h_vel.normalized() * probe_dist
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
