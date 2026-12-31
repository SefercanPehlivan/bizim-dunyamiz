extends Node

## Çapraz Platform (PC + Mobil + HTML5/Web) WebSocketPeer JSON Multiplayer Yöneticisi
## ENet veya WebSocketMultiplayerPeer yerine doğrudan WebSocketPeer + hafif JSON kullanır.
## Sunucuya ulaşılamazsa asla donmaz; temiz uyarı verip Solo moda izin verir.

signal connection_status_changed(status_text: String, connected: bool)
signal peer_presence_changed(peer_online: bool)
signal remote_chat_received(message: String)
signal remote_interaction_received(kind: String)
signal remote_world_changed(time_mode: int, weather_mode: int)

const SEND_INTERVAL := 0.055 # ~18 Hz yumuşak senkronizasyon
const CONNECT_TIMEOUT := 6.0

@onready var _player: Node3D = get_node_or_null("../Player") as Node3D
@onready var _partner: Node3D = get_node_or_null("../Partner") as Node3D
@onready var _car: Node3D = get_node_or_null("../EskisehirCar") as Node3D

var _socket: WebSocketPeer = null
var _is_connecting: bool = false
var _is_connected: bool = false
var _peer_online: bool = false
var _connect_elapsed: float = 0.0
var _send_accum: float = 0.0

var _room_code: String = "ESK26"
var _local_role: String = "ben" # "ben" | "sevgilim"
var _applying_remote_world: bool = false


func is_room_connected() -> bool:
	return _is_connected


func is_peer_online() -> bool:
	return _peer_online


func get_local_role() -> String:
	return _local_role


func set_local_role(role: String) -> void:
	_local_role = "sevgilim" if role == "sevgilim" else "ben"
	var play_as_partner := (_local_role == "sevgilim")
	if _player != null and _player.has_method("apply_character_role"):
		_player.call("apply_character_role", play_as_partner)
	if _partner != null and _partner.has_method("apply_character_role"):
		_partner.call("apply_character_role", not play_as_partner)


func connect_to_room(url: String, room: String, role: String) -> void:
	disconnect_from_room(false)
	set_local_role(role)

	var clean_url := url.strip_edges()
	if clean_url.is_empty():
		clean_url = "wss://bizim-dunyamiz-8p9x.onrender.com"
	_room_code = room.strip_edges().to_upper()
	if _room_code.is_empty():
		_room_code = "ESK26"

	_socket = WebSocketPeer.new()
	var err := _socket.connect_to_url(clean_url)
	if err != OK:
		_socket = null
		connection_status_changed.emit("Bağlantı başlatılamadı — Tek Oyunculu devam edebilirsin", false)
		return

	_is_connecting = true
	_is_connected = false
	_peer_online = false
	_connect_elapsed = 0.0
	connection_status_changed.emit("Sunucuya bağlanılıyor...", false)


func disconnect_from_room(emit_status: bool = true) -> void:
	if _socket != null:
		_socket.close()
		_socket = null
	_is_connecting = false
	_is_connected = false
	if _peer_online:
		_peer_online = false
		_set_partner_network_mode(false)
		peer_presence_changed.emit(false)
	if emit_status:
		connection_status_changed.emit("Tek Oyunculu (Solo) Mod", false)


func send_chat(message: String) -> void:
	if not _is_connected:
		return
	_send_json({"type": "chat", "text": message})


func send_interaction(kind: String) -> void:
	if not _is_connected:
		return
	_send_json({"type": "interaction", "kind": kind})


func send_outfit(outfit_id: String) -> void:
	if not _is_connected or outfit_id.is_empty():
		return
	_send_json({"type": "outfit", "id": outfit_id})


func send_world_state(time_mode: int, weather_mode: int) -> void:
	if not _is_connected or _applying_remote_world:
		return
	_send_json({"type": "world", "time": time_mode, "weather": weather_mode})


func _send_json(payload: Dictionary) -> void:
	if _socket == null or _socket.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return
	_socket.send_text(JSON.stringify(payload))


func _set_partner_network_mode(enabled: bool) -> void:
	if _partner != null and is_instance_valid(_partner) and _partner.has_method("set_network_controlled"):
		_partner.call("set_network_controlled", enabled)


func _process(delta: float) -> void:
	if _socket == null:
		return

	_socket.poll()
	var st := _socket.get_ready_state()

	if st == WebSocketPeer.STATE_CONNECTING:
		_connect_elapsed += delta
		if _connect_elapsed >= CONNECT_TIMEOUT:
			disconnect_from_room(false)
			connection_status_changed.emit("Sunucuya ulaşılamadı — Solo devam edebilirsin", false)
		return

	if st == WebSocketPeer.STATE_OPEN:
		if _is_connecting:
			_is_connecting = false
			_is_connected = true
			_send_json({"type": "join", "room": _room_code, "role": _local_role})
			var other_name := "Sefer" if _local_role == "sevgilim" else "Müge"
			connection_status_changed.emit("✓ Oda %s — %s bekleniyor..." % [_room_code, other_name], true)

		while _socket.get_available_packet_count() > 0:
			var raw := _socket.get_packet().get_string_from_utf8()
			_handle_incoming_json(raw)

		_send_accum += delta
		if _send_accum >= SEND_INTERVAL:
			_send_accum = 0.0
			_send_local_state()
		return

	if st == WebSocketPeer.STATE_CLOSED:
		var was_connecting := _is_connecting
		disconnect_from_room(false)
		if was_connecting:
			connection_status_changed.emit("Sunucuya ulaşılamadı — Solo devam edebilirsin", false)
		else:
			connection_status_changed.emit("Bağlantı kesildi — AI partner devrede", false)


func _send_local_state() -> void:
	if _player == null or not is_instance_valid(_player):
		return
	var p := _player.global_position
	var ay: float = float(_player.call("get_avatar_yaw")) if _player.has_method("get_avatar_yaw") else _player.rotation.y
	var anim: String = str(_player.call("get_sync_anim_state")) if _player.has_method("get_sync_anim_state") else "idle"
	var spd: float = 0.0
	if _player is CharacterBody3D:
		var cb := _player as CharacterBody3D
		spd = Vector2(cb.velocity.x, cb.velocity.z).length()
	var drv: bool = bool(_player.get("is_driving"))

	var msg: Dictionary = {
		"type": "state",
		"p": [snappedf(p.x, 0.01), snappedf(p.y, 0.01), snappedf(p.z, 0.01)],
		"ry": snappedf(ay, 0.01),
		"anim": anim,
		"spd": snappedf(spd, 0.1),
		"drv": drv,
	}
	if drv and _car != null and is_instance_valid(_car):
		var cp := _car.global_position
		msg["cp"] = [snappedf(cp.x, 0.01), snappedf(cp.y, 0.01), snappedf(cp.z, 0.01)]
		msg["cry"] = snappedf(_car.rotation.y, 0.01)

	_send_json(msg)


func _handle_incoming_json(raw: String) -> void:
	var parsed: Variant = JSON.parse_string(raw)
	if typeof(parsed) != TYPE_DICTIONARY:
		return
	var data: Dictionary = parsed
	var mtype := str(data.get("type", ""))

	match mtype:
		"joined":
			var peer_cnt: int = int(data.get("peers", 0))
			if peer_cnt > 0:
				_activate_remote_peer()
		"peer_joined":
			_activate_remote_peer()
		"peer_left":
			if _peer_online:
				_peer_online = false
				_set_partner_network_mode(false)
				peer_presence_changed.emit(false)
			var left_name := "Sefer" if _local_role == "sevgilim" else "Müge"
			connection_status_changed.emit("✓ Oda %s — %s ayrıldı (AI aktif)" % [_room_code, left_name], true)
		"state":
			if not _peer_online:
				_activate_remote_peer()
			_apply_remote_state(data)
		"chat":
			var txt := str(data.get("text", "")).strip_edges()
			if not txt.is_empty():
				var sender := "Sefer" if _local_role == "sevgilim" else "Müge"
				if _partner != null and _partner.has_method("show_speech_bubble"):
					_partner.call("show_speech_bubble", "%s: %s" % [sender, txt], 5.0)
				remote_chat_received.emit(txt)
		"interaction":
			var kind := str(data.get("kind", ""))
			if not kind.is_empty():
				remote_interaction_received.emit(kind)
		"outfit":
			var oid := str(data.get("id", ""))
			if not oid.is_empty() and _partner != null and _partner.has_method("apply_outfit_by_id"):
				_partner.call("apply_outfit_by_id", oid)
		"world":
			_applying_remote_world = true
			remote_world_changed.emit(int(data.get("time", 0)), int(data.get("weather", 0)))
			_applying_remote_world = false


func _activate_remote_peer() -> void:
	_peer_online = true
	_set_partner_network_mode(true)
	peer_presence_changed.emit(true)
	connection_status_changed.emit("✓ Oda %s — Birlikte bağlısınız!" % _room_code, true)
	if _player != null and _player.has_method("get_active_outfit_id"):
		send_outfit(str(_player.call("get_active_outfit_id")))


func _apply_remote_state(data: Dictionary) -> void:
	var pos_arr: Variant = data.get("p", [])
	if typeof(pos_arr) == TYPE_ARRAY and (pos_arr as Array).size() >= 3:
		var arr := pos_arr as Array
		var rpos := Vector3(float(arr[0]), float(arr[1]), float(arr[2]))
		var ry := float(data.get("ry", 0.0))
		var anim := str(data.get("anim", "idle"))
		var spd := float(data.get("spd", 0.0))
		if _partner != null and _partner.has_method("apply_network_state"):
			_partner.call("apply_network_state", rpos, ry, anim, spd)

	var remote_driving: bool = bool(data.get("drv", false))
	var local_driving: bool = _player != null and bool(_player.get("is_driving"))
	if remote_driving and not local_driving and _car != null and is_instance_valid(_car):
		var c_arr: Variant = data.get("cp", [])
		if typeof(c_arr) == TYPE_ARRAY and (c_arr as Array).size() >= 3:
			var ca := c_arr as Array
			var target_cp := Vector3(float(ca[0]), float(ca[1]), float(ca[2]))
			var target_cry := float(data.get("cry", _car.rotation.y))
			_car.global_position = _car.global_position.lerp(target_cp, 0.35)
			_car.rotation.y = lerp_angle(_car.rotation.y, target_cry, 0.35)
