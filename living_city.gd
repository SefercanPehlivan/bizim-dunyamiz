extends Node3D

const AssetRegistry := preload("res://asset_registry.gd")
const MagicWorldScript := preload("res://magic_world.gd")
const WinterEventScript := preload("res://winter_event.gd")

## Yaşayan & Nefes Alan Eskişehir Modülü (GT 420M / 4 GB RAM / WebGL dostu - Batched Mesh):
## - 18 selamlaşan Eskişehir yayası (paylaşılan materyal + birleştirilmiş gövde/baş mesh)
## - 6 Porsuk ördeği/kuğusu (2 paylaşılan çok-yüzeyli ArrayMesh)
## - 6 sevilebilen sokak kedisi/köpeği (birleştirilmiş gövde/baş/bacak + animasyonlu kuyruk)
## - 5 gökyüzü kuşu
## - 4 açık hava Porsuk kafesi (her biri tek çok-yüzeyli ArrayMesh)
## - Kestaneci / Salep tezgâhı, Sokak Müzisyeni (35m nota sınırı), Espark Yılbaşı Ağacı

enum PetState {
	WANDER = 0,
	SIT_GROOM = 1,
	APPROACH_PLAYER = 2,
	HAPPY = 3,
}

const NPC_LINES: PackedStringArray = [
	"İyi akşamlar!",
	"Hava buz gibi bugün",
	"Porsuk harika görünüyor",
	"Espark tarafı bayağı canlı",
	"İyi gezmeler gençler!",
]

@onready var _city_gen: Node = get_node_or_null("../CityGenerator")
@onready var _city_audio: Node = get_node_or_null("../CityAudio")
@onready var _player: Node3D = get_node_or_null("../Player") as Node3D
@onready var _partner: Node3D = get_node_or_null("../Partner") as Node3D
@onready var _car: Node3D = get_node_or_null("../EskisehirCar") as Node3D

var _magic_world: Node3D = null
var _winter_event: Node3D = null

var _npcs: Array[Dictionary] = []
var _ducks: Array[Dictionary] = []
var _pets: Array[Dictionary] = []
var _birds: Array[Dictionary] = []
var _building_rects: Array[Rect2] = []
var _sky_moon: Node3D = null
var _sky_sun_glow: Node3D = null
var _sky_clouds: Array[Dictionary] = []
var _sky_airplane: Node3D = null
var _airplane_timer: float = 18.0
var _airplane_active: bool = false
var _airplane_progress: float = 0.0
var _clock_hour: float = 16.5
var _musician_arm: Node3D = null
var _musician_pos: Vector3 = Vector3.ZERO
var _note_timer: float = 0.0
var _glow_mats: Array[StandardMaterial3D] = []
var _time_acc: float = 0.0
var _time_level: float = 0.0
var _rng_state: int = 26026


func _ready() -> void:
	if _city_gen != null:
		if _city_gen.has_signal("city_data_ready"):
			_city_gen.connect("city_data_ready", _on_city_data_ready)
		if _city_gen.has_method("get_map_data"):
			var existing: Dictionary = _city_gen.call("get_map_data")
			if not existing.is_empty():
				_on_city_data_ready(existing)


func get_magic_world() -> Node3D:
	return _magic_world


func get_winter_event() -> Node3D:
	return _winter_event


func set_time_lighting(level: float) -> void:
	_time_level = level
	var mult := 4.4 if level > 1.2 else (2.8 if level >= 0.5 else 1.2)
	for m in _glow_mats:
		if m != null:
			m.emission_energy_multiplier = mult
	if _magic_world != null and _magic_world.has_method("set_time_lighting"):
		_magic_world.call("set_time_lighting", level)
	if _winter_event != null and _winter_event.has_method("set_time_lighting"):
		_winter_event.call("set_time_lighting", level)


func set_night_factor(night_f: float) -> void:
	if _magic_world != null and _magic_world.has_method("set_night_factor"):
		_magic_world.call("set_night_factor", night_f)


func set_clock_hour(hour: float) -> void:
	_clock_hour = fposmod(hour, 24.0)
	var is_night := (_clock_hour >= 19.25 or _clock_hour < 6.25)
	if _sky_moon != null and is_instance_valid(_sky_moon):
		_sky_moon.visible = is_night
		var night_t := fposmod(_clock_hour - 19.25, 24.0) / 11.0
		var moon_ang := lerpf(-0.9, 0.9, clampf(night_t, 0.0, 1.0))
		_sky_moon.position = Vector3(sin(moon_ang) * 260.0, 135.0 + cos(moon_ang) * 55.0, -240.0)
	if _sky_sun_glow != null and is_instance_valid(_sky_sun_glow):
		_sky_sun_glow.visible = not is_night
		var day_t := clampf((_clock_hour - 6.0) / 13.0, 0.0, 1.0)
		var sun_ang := lerpf(-1.2, 1.2, day_t)
		_sky_sun_glow.position = Vector3(sin(sun_ang) * 280.0, 75.0 + sin(day_t * PI) * 145.0, -260.0)


func _next_rand() -> int:
	_rng_state = (_rng_state * 1103515245 + 12345) & 0x7fffffff
	return _rng_state


func _on_city_data_ready(data: Dictionary) -> void:
	for ch in get_children():
		ch.queue_free()
	_npcs.clear()
	_ducks.clear()
	_pets.clear()
	_birds.clear()
	_building_rects.clear()
	_sky_clouds.clear()
	_sky_moon = null
	_sky_sun_glow = null
	_sky_airplane = null
	_glow_mats.clear()
	_musician_arm = null

	for bld in data.get("buildings", []):
		if bld is PackedVector2Array and bld.size() >= 3:
			var min_v: Vector2 = bld[0]
			var max_v: Vector2 = bld[0]
			for bp in bld:
				min_v.x = minf(min_v.x, bp.x)
				min_v.y = minf(min_v.y, bp.y)
				max_v.x = maxf(max_v.x, bp.x)
				max_v.y = maxf(max_v.y, bp.y)
			_building_rects.append(Rect2(min_v, max_v - min_v).grow(0.5))

	var espark_pos := Vector2(30.0, -295.0)
	var adalar_pos := Vector2(100.0, 325.0)
	var doktorlar_pos := Vector2(180.0, 50.0)
	for lm in data.get("landmarks", []):
		var nm := str(lm.get("name", "")).to_lower()
		var lp: Vector2 = lm.get("pos", Vector2.ZERO)
		if nm.contains("espark"):
			espark_pos = lp
		elif nm.contains("adalar"):
			adalar_pos = lp
		elif nm.contains("doktor"):
			doktorlar_pos = lp

	var porsuk_pts: PackedVector2Array = data.get("porsuk_centerline", PackedVector2Array())
	var footways: Array = data.get("footways", [])

	_spawn_pedestrians(footways, adalar_pos, doktorlar_pos, espark_pos)
	_spawn_porsuk_ducks(porsuk_pts)
	_spawn_street_pets(adalar_pos, espark_pos, doktorlar_pos, porsuk_pts)
	_spawn_sky_birds()
	_spawn_porsuk_cafes(adalar_pos)
	_spawn_kestaneci_stall(adalar_pos)
	_spawn_street_musician(adalar_pos)
	_spawn_christmas_tree(espark_pos + Vector2(0.0, 26.5))
	_spawn_sky_objects()

	_magic_world = MagicWorldScript.new()
	_magic_world.name = "MagicWorld"
	add_child(_magic_world)
	_magic_world.call("setup_world", _city_gen, self, _player, _partner, data)

	_winter_event = null
	if WinterEventScript.WINTER_EVENT_ENABLED:
		_winter_event = WinterEventScript.new()
		_winter_event.name = "WinterEvent"
		add_child(_winter_event)
		_winter_event.call("setup_event", _city_gen, _player, _partner, _city_audio, data)

	set_time_lighting(_time_level)
	set_clock_hour(_clock_hour)
	print("[LivingCity] Yayalar: %d | Ördek: %d | Kedi/Köpek: %d | Kuş: %d" % [_npcs.size(), _ducks.size(), _pets.size(), _birds.size()])


func _safe_dry(pos_xz: Vector2) -> Vector2:
	if _city_gen != null and _city_gen.has_method("find_nearest_dry_position"):
		return _city_gen.call("find_nearest_dry_position", pos_xz)
	return pos_xz


func _is_pet_spot_blocked(pos_xz: Vector2) -> bool:
	if _city_gen != null and _city_gen.has_method("is_position_in_water"):
		if bool(_city_gen.call("is_position_in_water", pos_xz)):
			return true
	for r in _building_rects:
		if r.has_point(pos_xz):
			return true
	return false


func _load_glb_packed_scene(glb_path: String) -> PackedScene:
	if ResourceLoader.exists(glb_path):
		var res := ResourceLoader.load(glb_path)
		if res is PackedScene:
			return res as PackedScene
	return null


func _instantiate_normalized_glb(packed: PackedScene, glb_path: String, target_height: float) -> Node3D:
	var loaded: Node3D = null
	if packed != null:
		var inst := packed.instantiate()
		if inst is Node3D:
			loaded = inst as Node3D
	elif FileAccess.file_exists(glb_path):
		var doc := GLTFDocument.new()
		var state := GLTFState.new()
		if doc.append_from_file(ProjectSettings.globalize_path(glb_path), state) == OK:
			var gen := doc.generate_scene(state)
			if gen is Node3D:
				loaded = gen as Node3D
	if loaded == null:
		return null

	var wrapper := Node3D.new()
	wrapper.add_child(loaded)
	loaded.rotation.y = PI
	var aabb := AABB()
	var has_any := false
	var stack: Array[Node] = [loaded]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		if cur is MeshInstance3D:
			var mi := cur as MeshInstance3D
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			if mi.mesh != null:
				var b := mi.mesh.get_aabb()
				aabb = b if not has_any else aabb.merge(b)
				has_any = true
		for ch in cur.get_children():
			stack.append(ch)
	if has_any and aabb.size.y > 0.05:
		var sf := target_height / aabb.size.y
		loaded.scale = Vector3(sf, sf, sf)
		loaded.position.y = -aabb.position.y * sf
	return wrapper


func _scan_npc_glb_paths() -> Array[String]:
	var paths: Array[String] = []
	var seen: Dictionary = {}
	# 1) Yeni merkezi assets/characters/ klasörü (npc_casual_1, npc_casual_2, npc_student + sınırsız ekstra npc_*)
	for entry in AssetRegistry.scan_models("res://assets/characters", AssetRegistry.CHARACTER_SLOTS):
		var eid := str(entry["id"])
		if eid.begins_with("npc") or eid.begins_with("yaya") or eid.begins_with("human"):
			var p := str(entry["path"])
			if not seen.has(p):
				seen[p] = true
				paths.append(p)
	# 2) Geriye uyumluluk: assets/npcs/ klasörü
	for entry in AssetRegistry.scan_models("res://assets/npcs", PackedStringArray(["npc_1", "npc_2", "npc_3", "yaya_1", "yaya_2"])):
		var p := str(entry["path"])
		if not seen.has(p):
			seen[p] = true
			paths.append(p)
	return paths


func _spawn_sky_objects() -> void:
	var sky_root := Node3D.new()
	sky_root.name = "GokyuzuObjeleri"
	add_child(sky_root)

	var moon_path := AssetRegistry.find_model_slot("res://assets/sky", "moon")
	if not moon_path.is_empty():
		_sky_moon = AssetRegistry.instantiate_normalized(moon_path, 22.0, false, false, true)
		if _sky_moon != null:
			_sky_moon.name = "SkyMoon"
			sky_root.add_child(_sky_moon)

	var sun_path := AssetRegistry.find_model_slot("res://assets/sky", "sun_glow")
	if not sun_path.is_empty():
		_sky_sun_glow = AssetRegistry.instantiate_normalized(sun_path, 28.0, false, false, true)
		if _sky_sun_glow != null:
			_sky_sun_glow.name = "SkySunGlow"
			sky_root.add_child(_sky_sun_glow)

	var cloud_paths: Array[String] = []
	for cslot in ["cloud_1", "cloud_2"]:
		var cp := AssetRegistry.find_model_slot("res://assets/sky", cslot)
		if not cp.is_empty():
			cloud_paths.append(cp)
	if not cloud_paths.is_empty():
		for ci in range(6):
			var c_inst := AssetRegistry.instantiate_normalized(cloud_paths[ci % cloud_paths.size()], 26.0 + float(ci % 3) * 8.0, true, false, true)
			if c_inst != null:
				c_inst.position = Vector3(-320.0 + float(ci) * 125.0, 92.0 + float(ci % 3) * 18.0, -260.0 + float((ci * 73) % 480))
				sky_root.add_child(c_inst)
				_sky_clouds.append({"node": c_inst, "speed": 1.6 + float(ci % 3) * 0.55})

	var plane_path := AssetRegistry.find_model_slot("res://assets/sky", "airplane_distant")
	if not plane_path.is_empty():
		_sky_airplane = AssetRegistry.instantiate_normalized(plane_path, 12.0, true, true, true)
		if _sky_airplane != null:
			_sky_airplane.name = "SkyAirplane"
			_sky_airplane.visible = false
			sky_root.add_child(_sky_airplane)


func _add_box(parent: Node3D, bsize: Vector3, pos: Vector3, mat: Material) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = bsize
	mi.mesh = bm
	mi.material_override = mat
	mi.position = pos
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	return mi


func _batch_box(batches: Dictionary, mat: Material, box_size: Vector3, xform: Transform3D) -> void:
	if not batches.has(mat):
		var new_st := SurfaceTool.new()
		new_st.begin(Mesh.PRIMITIVE_TRIANGLES)
		batches[mat] = new_st
	var st: SurfaceTool = batches[mat]
	var hx := box_size.x * 0.5
	var hy := box_size.y * 0.5
	var hz := box_size.z * 0.5
	var v000 := xform * Vector3(-hx, -hy, -hz)
	var v100 := xform * Vector3(hx, -hy, -hz)
	var v110 := xform * Vector3(hx, hy, -hz)
	var v010 := xform * Vector3(-hx, hy, -hz)
	var v001 := xform * Vector3(-hx, -hy, hz)
	var v101 := xform * Vector3(hx, -hy, hz)
	var v111 := xform * Vector3(hx, hy, hz)
	var v011 := xform * Vector3(-hx, hy, hz)
	var faces := [
		[v001, v101, v111, v011],
		[v100, v000, v010, v110],
		[v101, v100, v110, v111],
		[v000, v001, v011, v010],
		[v011, v111, v110, v010],
		[v000, v100, v101, v001],
	]
	for f in faces:
		st.add_vertex(f[0])
		st.add_vertex(f[1])
		st.add_vertex(f[2])
		st.add_vertex(f[0])
		st.add_vertex(f[2])
		st.add_vertex(f[3])


func _batch_cylinder(batches: Dictionary, mat: Material, top_r: float, bot_r: float, h: float, segs: int, xform: Transform3D) -> void:
	if not batches.has(mat):
		var new_st := SurfaceTool.new()
		new_st.begin(Mesh.PRIMITIVE_TRIANGLES)
		batches[mat] = new_st
	var st: SurfaceTool = batches[mat]
	var hh := h * 0.5
	var top_c := xform * Vector3(0.0, hh, 0.0)
	var bot_c := xform * Vector3(0.0, -hh, 0.0)
	for i in range(segs):
		var a0 := TAU * float(i) / float(segs)
		var a1 := TAU * float((i + 1) % segs) / float(segs)
		var b0 := xform * Vector3(cos(a0) * bot_r, -hh, sin(a0) * bot_r)
		var b1 := xform * Vector3(cos(a1) * bot_r, -hh, sin(a1) * bot_r)
		var t0 := xform * Vector3(cos(a0) * top_r, hh, sin(a0) * top_r)
		var t1 := xform * Vector3(cos(a1) * top_r, hh, sin(a1) * top_r)
		st.add_vertex(b0)
		st.add_vertex(t1)
		st.add_vertex(b1)
		st.add_vertex(b0)
		st.add_vertex(t0)
		st.add_vertex(t1)
		if top_r > 0.001:
			st.add_vertex(top_c)
			st.add_vertex(t0)
			st.add_vertex(t1)
		if bot_r > 0.001:
			st.add_vertex(bot_c)
			st.add_vertex(b1)
			st.add_vertex(b0)


func _commit_batches_to_mesh(batches: Dictionary) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	for mat in batches.keys():
		var st: SurfaceTool = batches[mat]
		st.generate_normals()
		st.set_material(mat)
		st.commit(mesh)
	return mesh


# --- 1) 18 Selamlaşan Eskişehir Yayası (paylaşılan materyal + birleştirilmiş gövde/baş) ---

func _spawn_pedestrians(footways: Array, adalar_pos: Vector2, doktorlar_pos: Vector2, espark_pos: Vector2) -> void:
	var npc_root := Node3D.new()
	npc_root.name = "EskisehirYayalari"
	add_child(npc_root)

	var routes: Array[Dictionary] = [
		{"a": _safe_dry(Vector2(-8.0, -10.0)), "b": _safe_dry(Vector2(14.0, -10.0))},
		{"a": _safe_dry(Vector2(-12.0, 8.0)), "b": _safe_dry(Vector2(-12.0, -14.0))},
		{"a": _safe_dry(adalar_pos + Vector2(-26.0, -2.0)), "b": _safe_dry(adalar_pos + Vector2(22.0, -2.0))},
		{"a": _safe_dry(adalar_pos + Vector2(-18.0, -6.0)), "b": _safe_dry(adalar_pos + Vector2(18.0, -8.0))},
		{"a": _safe_dry(adalar_pos + Vector2(6.0, -12.0)), "b": _safe_dry(adalar_pos + Vector2(36.0, -10.0))},
		{"a": _safe_dry(espark_pos + Vector2(-16.0, 20.0)), "b": _safe_dry(espark_pos + Vector2(16.0, 20.0))},
		{"a": _safe_dry(espark_pos + Vector2(-14.0, 28.0)), "b": _safe_dry(espark_pos + Vector2(14.0, 24.0))},
		{"a": _safe_dry(espark_pos + Vector2(12.0, 18.0)), "b": _safe_dry(espark_pos + Vector2(12.0, 34.0))},
		{"a": _safe_dry(doktorlar_pos + Vector2(-22.0, 0.0)), "b": _safe_dry(doktorlar_pos + Vector2(22.0, 2.0))},
		{"a": _safe_dry(doktorlar_pos + Vector2(-16.0, 6.0)), "b": _safe_dry(doktorlar_pos + Vector2(18.0, 6.0))},
	]

	for fw in footways:
		if routes.size() >= 18:
			break
		if fw is PackedVector2Array and fw.size() >= 2:
			var a: Vector2 = fw[0]
			var b: Vector2 = fw[fw.size() - 1]
			if a.distance_to(b) >= 14.0 and a.distance_to(b) <= 95.0:
				routes.append({"a": _safe_dry(a), "b": _safe_dry(b)})

	# Eskişehir kışlık & günlük 10 farklı palto/kıyafet renk paleti (paylaşılan materyal -> 0 ekstra draw call)
	var coat_colors: Array[Color] = [
		Color(0.18, 0.34, 0.54), # Lacivert kaban
		Color(0.64, 0.20, 0.24), # Bordo kaban
		Color(0.22, 0.42, 0.30), # Zümrüt mont
		Color(0.76, 0.56, 0.28), # Camel / hardal kaşe
		Color(0.36, 0.26, 0.48), # Koyu mürdüm / lila
		Color(0.20, 0.22, 0.25), # Antrasit palto
		Color(0.72, 0.34, 0.22), # Kiremit / tarçın mont
		Color(0.84, 0.78, 0.70), # Krem / vizon kaban
		Color(0.16, 0.46, 0.48), # Eskişehir turkuaz parka
		Color(0.42, 0.32, 0.24), # Kahverengi kışlık palto
	]

	# Paylaşılan materyaller (pants, denim, skin, atkı ve 10 coat_mat)
	var pants_mat := StandardMaterial3D.new()
	pants_mat.albedo_color = Color(0.16, 0.17, 0.20)
	pants_mat.roughness = 0.80
	var denim_mat := StandardMaterial3D.new()
	denim_mat.albedo_color = Color(0.22, 0.33, 0.50)
	denim_mat.roughness = 0.82
	var skin_mat := StandardMaterial3D.new()
	skin_mat.albedo_color = Color(0.92, 0.77, 0.65)
	skin_mat.roughness = 0.72
	var scarf_mat := StandardMaterial3D.new()
	scarf_mat.albedo_color = Color(0.86, 0.82, 0.74)
	scarf_mat.roughness = 0.86

	var coat_mats: Array[StandardMaterial3D] = []
	var body_meshes: Array[ArrayMesh] = []
	for ci in range(coat_colors.size()):
		var col := coat_colors[ci]
		var cm := StandardMaterial3D.new()
		cm.albedo_color = col
		cm.roughness = 0.72
		coat_mats.append(cm)
		var batches: Dictionary = {}
		_batch_box(batches, cm, Vector3(0.38, 0.58, 0.22), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.03, 0.0)))
		if ci % 2 == 0:
			# Kışlık atkı detayı (mevcut gövde mesh'ine birleştirilmiş -> 0 ekstra draw call)
			_batch_box(batches, scarf_mat, Vector3(0.28, 0.10, 0.26), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.33, 0.0)))
		_batch_box(batches, skin_mat, Vector3(0.26, 0.28, 0.26), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.48, 0.0)))
		body_meshes.append(_commit_batches_to_mesh(batches))

	var shared_arm_box := BoxMesh.new()
	shared_arm_box.size = Vector3(0.10, 0.48, 0.11)
	var shared_leg_box := BoxMesh.new()
	shared_leg_box.size = Vector3(0.13, 0.68, 0.14)

	# res://assets/npcs/ içinde .glb varsa paylaşılan kaynak olarak yükle
	var npc_glb_paths := _scan_npc_glb_paths()
	var npc_glb_scenes: Array[PackedScene] = []
	for np in npc_glb_paths:
		npc_glb_scenes.append(_load_glb_packed_scene(np))

	for i in range(routes.size()):
		var r: Dictionary = routes[i]
		var a: Vector2 = r["a"]
		var b: Vector2 = r["b"]
		var c_idx := i % coat_mats.size()

		var npc := Node3D.new()
		npc.name = "Yaya_%d" % (i + 1)
		npc.add_to_group("interactive_npc")
		npc_root.add_child(npc)
		npc.add_child(AssetRegistry.create_blob_shadow(0.76, 0.76, 0.02))

		var arm_r: Node3D = null
		var leg_l: Node3D = null
		var leg_r: Node3D = null
		var used_glb := false
		if not npc_glb_paths.is_empty():
			var g_idx := i % npc_glb_paths.size()
			var glb_inst := _instantiate_normalized_glb(npc_glb_scenes[g_idx], npc_glb_paths[g_idx], 1.72)
			if glb_inst != null:
				npc.add_child(glb_inst)
				used_glb = true

		if not used_glb:
			var torso_mi := MeshInstance3D.new()
			torso_mi.mesh = body_meshes[c_idx]
			torso_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			npc.add_child(torso_mi)

			arm_r = Node3D.new()
			arm_r.position = Vector3(0.24, 1.24, 0.0)
			npc.add_child(arm_r)
			var arm_mi := MeshInstance3D.new()
			arm_mi.mesh = shared_arm_box
			arm_mi.material_override = coat_mats[c_idx]
			arm_mi.position = Vector3(0.0, -0.22, 0.0)
			arm_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			arm_r.add_child(arm_mi)

			leg_l = Node3D.new()
			leg_l.position = Vector3(-0.10, 0.72, 0.0)
			npc.add_child(leg_l)
			var leg_mat := denim_mat if (i % 3 == 0) else pants_mat
			var leg_l_mi := MeshInstance3D.new()
			leg_l_mi.mesh = shared_leg_box
			leg_l_mi.material_override = leg_mat
			leg_l_mi.position = Vector3(0.0, -0.34, 0.0)
			leg_l_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			leg_l.add_child(leg_l_mi)

			leg_r = Node3D.new()
			leg_r.position = Vector3(0.10, 0.72, 0.0)
			npc.add_child(leg_r)
			var lr_mi := MeshInstance3D.new()
			lr_mi.mesh = shared_leg_box
			lr_mi.material_override = leg_mat
			lr_mi.position = Vector3(0.0, -0.34, 0.0)
			lr_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			leg_r.add_child(lr_mi)

		var lbl := Label3D.new()
		lbl.visible = false
		lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		lbl.position = Vector3(0.0, 2.08, 0.0)
		lbl.pixel_size = 0.0056
		lbl.font_size = 36
		lbl.outline_size = 11
		lbl.modulate = Color(1.0, 0.98, 0.90)
		lbl.outline_modulate = Color(0.10, 0.12, 0.16)
		lbl.shaded = false
		lbl.visibility_range_end = 70.0
		npc.add_child(lbl)

		var t0 := float(i % 5) * 0.2
		var p_start := a.lerp(b, t0)
		npc.position = Vector3(p_start.x, 0.05, p_start.y)
		npc.set_meta("npc_idx", i)

		_npcs.append({
			"node": npc,
			"a": a,
			"b": b,
			"t": t0,
			"dir": 1.0 if (i % 2 == 0) else -1.0,
			"speed": 1.25 + float(i % 4) * 0.22,
			"arm_r": arm_r,
			"leg_l": leg_l,
			"leg_r": leg_r,
			"label": lbl,
			"greet_timer": 0.0,
			"phase": float(i) * 1.1,
		})


func greet_npc(npc_node: Node3D, look_at_pos: Vector3) -> void:
	if npc_node == null or not npc_node.has_meta("npc_idx"):
		return
	var idx: int = int(npc_node.get_meta("npc_idx"))
	if idx < 0 or idx >= _npcs.size():
		return
	var item: Dictionary = _npcs[idx]
	item["greet_timer"] = 3.8
	var diff := Vector2(look_at_pos.x - npc_node.global_position.x, look_at_pos.z - npc_node.global_position.z)
	if diff.length_squared() > 0.01:
		npc_node.rotation.y = atan2(-diff.x, -diff.y)
	var lbl: Label3D = item["label"]
	var line_idx := _next_rand() % NPC_LINES.size()
	lbl.text = NPC_LINES[line_idx]
	lbl.visible = true


# --- 2) Porsuk Ördekleri (2 paylaşılan ArrayMesh), Sokak Hayvanları ve Gökyüzü Kuşları ---

func _spawn_porsuk_ducks(porsuk_pts: PackedVector2Array) -> void:
	if porsuk_pts.size() < 4:
		return
	var root := Node3D.new()
	root.name = "PorsukOrdekleri"
	add_child(root)

	var white_mat := StandardMaterial3D.new()
	white_mat.albedo_color = Color(0.96, 0.96, 0.94)
	white_mat.roughness = 0.6
	var green_head := StandardMaterial3D.new()
	green_head.albedo_color = Color(0.14, 0.44, 0.28)
	green_head.roughness = 0.55
	var beak_mat := StandardMaterial3D.new()
	beak_mat.albedo_color = Color(0.96, 0.56, 0.12)
	beak_mat.roughness = 0.5

	var swan_batches: Dictionary = {}
	_batch_box(swan_batches, white_mat, Vector3(0.36, 0.24, 0.54), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.12, 0.0)))
	_batch_box(swan_batches, white_mat, Vector3(0.14, 0.26, 0.14), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.28, -0.20)))
	_batch_box(swan_batches, beak_mat, Vector3(0.10, 0.06, 0.12), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.34, -0.30)))
	var swan_mesh := _commit_batches_to_mesh(swan_batches)

	var duck_batches: Dictionary = {}
	_batch_box(duck_batches, white_mat, Vector3(0.28, 0.20, 0.42), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.12, 0.0)))
	_batch_box(duck_batches, green_head, Vector3(0.14, 0.16, 0.14), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.22, -0.20)))
	_batch_box(duck_batches, beak_mat, Vector3(0.10, 0.06, 0.12), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.25, -0.30)))
	var duck_mesh := _commit_batches_to_mesh(duck_batches)

	var duck_glb_path := AssetRegistry.find_model_slot("res://assets/characters", "duck")

	for i in range(6):
		var duck: Node3D
		if not duck_glb_path.is_empty():
			var d_inst := AssetRegistry.instantiate_normalized(duck_glb_path, 0.42, false, true, true)
			duck = d_inst if d_inst != null else MeshInstance3D.new()
		else:
			var d_mi := MeshInstance3D.new()
			d_mi.mesh = swan_mesh if (i % 3 == 0) else duck_mesh
			d_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			duck = d_mi
		duck.name = "Ordek_%d" % (i + 1)
		root.add_child(duck)

		var idx := clampi(int(float(i + 1) / 7.0 * float(porsuk_pts.size() - 1)), 1, porsuk_pts.size() - 2)
		var center := porsuk_pts[idx]
		duck.position = Vector3(center.x, 0.05, center.y)
		_ducks.append({
			"node": duck,
			"center": center,
			"radius": 2.6 + float(i % 3) * 1.1,
			"angle": float(i) * 1.2,
			"speed": 0.45 + float(i % 3) * 0.14,
		})


func _spawn_street_pets(adalar_pos: Vector2, espark_pos: Vector2, doktorlar_pos: Vector2, porsuk_pts: PackedVector2Array) -> void:
	var root := Node3D.new()
	root.name = "SokakHayvanlari"
	add_child(root)

	var porsuk_mid := adalar_pos + Vector2(-18.0, -4.0)
	var porsuk_east := adalar_pos + Vector2(28.0, -5.0)
	if porsuk_pts.size() >= 6:
		porsuk_mid = _safe_dry(porsuk_pts[int(porsuk_pts.size() * 0.35)] + Vector2(0.0, -11.0))
		porsuk_east = _safe_dry(porsuk_pts[int(porsuk_pts.size() * 0.70)] + Vector2(0.0, -11.0))

	# 14 Eskişehir sokak hayvanı (başlangıç, Adalar, Porsuk kıyısı, Espark önü, Doktorlar)
	var specs := [
		{"pos": _safe_dry(Vector2(-2.2, -3.2)), "is_dog": false, "col_idx": 0, "name": "Sarman"},
		{"pos": _safe_dry(Vector2(5.4, -4.6)), "is_dog": true, "col_idx": 1, "name": "Boncuk"},
		{"pos": _safe_dry(adalar_pos + Vector2(-6.0, -4.0)), "is_dog": true, "col_idx": 1, "name": "Porsuk Dostu"},
		{"pos": _safe_dry(adalar_pos + Vector2(14.0, -5.0)), "is_dog": false, "col_idx": 2, "name": "Kömür"},
		{"pos": _safe_dry(adalar_pos + Vector2(3.0, -8.5)), "is_dog": false, "col_idx": 4, "name": "Mırmır"},
		{"pos": porsuk_mid, "is_dog": true, "col_idx": 3, "name": "Zeytin"},
		{"pos": porsuk_east, "is_dog": false, "col_idx": 0, "name": "Fındık"},
		{"pos": _safe_dry(espark_pos + Vector2(-7.0, 19.0)), "is_dog": true, "col_idx": 3, "name": "Karamel"},
		{"pos": _safe_dry(espark_pos + Vector2(8.0, 20.0)), "is_dog": false, "col_idx": 4, "name": "Pamuk"},
		{"pos": _safe_dry(espark_pos + Vector2(-13.0, 25.0)), "is_dog": false, "col_idx": 5, "name": "Duman"},
		{"pos": _safe_dry(espark_pos + Vector2(13.0, 26.0)), "is_dog": true, "col_idx": 5, "name": "Pati"},
		{"pos": _safe_dry(doktorlar_pos + Vector2(-5.0, 4.0)), "is_dog": true, "col_idx": 1, "name": "Tarçın"},
		{"pos": _safe_dry(doktorlar_pos + Vector2(9.0, -4.0)), "is_dog": false, "col_idx": 2, "name": "Tekir"},
		{"pos": _safe_dry(doktorlar_pos + Vector2(-14.0, -3.0)), "is_dog": true, "col_idx": 3, "name": "Paşa"},
	]

	# Otomatik .glb/.gltf/.obj yuvası (öncelik assets/characters/cat & dog, yedek assets/animals/)
	var cat_glb_path := AssetRegistry.find_model_slot("res://assets/characters", "cat")
	if cat_glb_path.is_empty():
		cat_glb_path = AssetRegistry.find_model_slot("res://assets/animals", "cat")
	var dog_glb_path := AssetRegistry.find_model_slot("res://assets/characters", "dog")
	if dog_glb_path.is_empty():
		dog_glb_path = AssetRegistry.find_model_slot("res://assets/animals", "dog")
	var cat_glb_scene := _load_glb_packed_scene(cat_glb_path)
	var dog_glb_scene := _load_glb_packed_scene(dog_glb_path)

	# Paylaşılan prosedürel kürk renkleri, burun/kulak materyalleri ve birleştirilmiş gövde/baş meshleri
	var fur_palette: Array[Color] = [
		Color(0.88, 0.56, 0.24), # 0: Sarman
		Color(0.78, 0.64, 0.44), # 1: Açık bal / kum
		Color(0.22, 0.22, 0.25), # 2: Siyah / füme
		Color(0.46, 0.32, 0.22), # 3: Karamel kahve
		Color(0.93, 0.91, 0.87), # 4: Krem / beyaz
		Color(0.56, 0.58, 0.62), # 5: Gri / duman
	]
	var nose_mat := StandardMaterial3D.new()
	nose_mat.albedo_color = Color(0.14, 0.11, 0.12)
	nose_mat.roughness = 0.45
	var ear_inner_mat := StandardMaterial3D.new()
	ear_inner_mat.albedo_color = Color(0.86, 0.58, 0.62)
	ear_inner_mat.roughness = 0.75

	var fur_mats: Array[StandardMaterial3D] = []
	var cat_body_meshes: Array[ArrayMesh] = []
	var cat_head_meshes: Array[ArrayMesh] = []
	var dog_body_meshes: Array[ArrayMesh] = []
	var dog_head_meshes: Array[ArrayMesh] = []

	for col in fur_palette:
		var fm := StandardMaterial3D.new()
		fm.albedo_color = col
		fm.roughness = 0.82
		fur_mats.append(fm)

		# Kedi (orantılı ince gövde, sivri kulaklar, burun)
		var cs := 0.78
		var cb: Dictionary = {}
		_batch_cylinder(cb, fm, 0.12 * cs, 0.13 * cs, 0.46 * cs, 8, Transform3D(Basis(Vector3.RIGHT, PI * 0.5), Vector3(0.0, 0.25 * cs, 0.0)))
		for lx: float in [-0.075, 0.075]:
			for lz: float in [-0.15, 0.15]:
				_batch_cylinder(cb, fm, 0.032 * cs, 0.028 * cs, 0.22 * cs, 6, Transform3D(Basis.IDENTITY, Vector3(lx * cs, 0.11 * cs, lz * cs)))
		cat_body_meshes.append(_commit_batches_to_mesh(cb))

		var ch: Dictionary = {}
		_batch_box(ch, fm, Vector3(0.20 * cs, 0.18 * cs, 0.20 * cs), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.04 * cs, -0.04 * cs)))
		_batch_box(ch, fm, Vector3(0.10 * cs, 0.08 * cs, 0.08 * cs), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.01 * cs, -0.15 * cs)))
		_batch_box(ch, nose_mat, Vector3(0.04 * cs, 0.03 * cs, 0.03 * cs), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.02 * cs, -0.19 * cs)))
		for ex: float in [-0.065, 0.065]:
			_batch_cylinder(ch, fm, 0.008 * cs, 0.042 * cs, 0.09 * cs, 4, Transform3D(Basis.IDENTITY, Vector3(ex * cs, 0.15 * cs, -0.02 * cs)))
			_batch_box(ch, ear_inner_mat, Vector3(0.03 * cs, 0.04 * cs, 0.02 * cs), Transform3D(Basis.IDENTITY, Vector3(ex * cs, 0.14 * cs, -0.04 * cs)))
		cat_head_meshes.append(_commit_batches_to_mesh(ch))

		# Köpek (daha dolgun gövde, uzun burun/ağız, sarkık kulaklar)
		var ds := 1.18
		var db: Dictionary = {}
		_batch_cylinder(db, fm, 0.14 * ds, 0.15 * ds, 0.54 * ds, 8, Transform3D(Basis(Vector3.RIGHT, PI * 0.5), Vector3(0.0, 0.29 * ds, 0.0)))
		for lx: float in [-0.09, 0.09]:
			for lz: float in [-0.18, 0.18]:
				_batch_cylinder(db, fm, 0.038 * ds, 0.032 * ds, 0.26 * ds, 6, Transform3D(Basis.IDENTITY, Vector3(lx * ds, 0.13 * ds, lz * ds)))
		dog_body_meshes.append(_commit_batches_to_mesh(db))

		var dh: Dictionary = {}
		_batch_box(dh, fm, Vector3(0.22 * ds, 0.21 * ds, 0.24 * ds), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.05 * ds, -0.05 * ds)))
		_batch_box(dh, fm, Vector3(0.12 * ds, 0.10 * ds, 0.14 * ds), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.01 * ds, -0.20 * ds)))
		_batch_box(dh, nose_mat, Vector3(0.055 * ds, 0.045 * ds, 0.04 * ds), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.03 * ds, -0.27 * ds)))
		for ex: float in [-0.11, 0.11]:
			_batch_box(dh, fm, Vector3(0.05 * ds, 0.14 * ds, 0.09 * ds), Transform3D(Basis(Vector3.BACK, signf(ex) * 0.25), Vector3(ex * ds, 0.06 * ds, -0.02 * ds)))
		dog_head_meshes.append(_commit_batches_to_mesh(dh))

	var tail_box_cat := BoxMesh.new()
	tail_box_cat.size = Vector3(0.042, 0.24, 0.042)
	var tail_box_dog := BoxMesh.new()
	tail_box_dog.size = Vector3(0.065, 0.26, 0.065)

	for i in range(specs.size()):
		var sp: Dictionary = specs[i]
		var pet := Node3D.new()
		pet.name = "Hayvan_%d" % (i + 1)
		var p2: Vector2 = sp["pos"]
		pet.position = Vector3(p2.x, 0.04, p2.y)
		pet.add_to_group("interactive_pet")
		pet.set_meta("pet_idx", i)
		root.add_child(pet)

		var is_dog: bool = bool(sp["is_dog"])
		var c_idx: int = int(sp["col_idx"]) % fur_mats.size()
		var s := 1.18 if is_dog else 0.78

		pet.add_child(AssetRegistry.create_blob_shadow(0.50 if is_dog else 0.36, 0.68 if is_dog else 0.48, 0.018))

		var body_root := Node3D.new()
		pet.add_child(body_root)
		var head_pivot: Node3D = null
		var tail: Node3D = null

		var glb_inst: Node3D = null
		if is_dog and (dog_glb_scene != null or FileAccess.file_exists(dog_glb_path)):
			glb_inst = _instantiate_normalized_glb(dog_glb_scene, dog_glb_path, 0.58)
		elif not is_dog and (cat_glb_scene != null or FileAccess.file_exists(cat_glb_path)):
			glb_inst = _instantiate_normalized_glb(cat_glb_scene, cat_glb_path, 0.36)

		if glb_inst != null:
			body_root.add_child(glb_inst)
		else:
			var body_mi := MeshInstance3D.new()
			body_mi.mesh = dog_body_meshes[c_idx] if is_dog else cat_body_meshes[c_idx]
			body_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			body_root.add_child(body_mi)

			head_pivot = Node3D.new()
			head_pivot.position = Vector3(0.0, 0.36 * s, -0.22 * s)
			body_root.add_child(head_pivot)
			var head_mi := MeshInstance3D.new()
			head_mi.mesh = dog_head_meshes[c_idx] if is_dog else cat_head_meshes[c_idx]
			head_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			head_pivot.add_child(head_mi)

			tail = Node3D.new()
			tail.position = Vector3(0.0, 0.31 * s, 0.24 * s)
			body_root.add_child(tail)
			var tail_mi := MeshInstance3D.new()
			tail_mi.mesh = tail_box_dog if is_dog else tail_box_cat
			tail_mi.material_override = fur_mats[c_idx]
			tail_mi.position = Vector3(0.0, 0.11 * s, 0.05 * s)
			tail_mi.rotation.x = deg_to_rad(-24.0 if is_dog else -12.0)
			tail_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			tail.add_child(tail_mi)

		var react_lbl := Label3D.new()
		react_lbl.visible = false
		react_lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		react_lbl.shaded = false
		react_lbl.position = Vector3(0.0, 0.78 if is_dog else 0.58, 0.0)
		react_lbl.pixel_size = 0.0052
		react_lbl.font_size = 32
		react_lbl.outline_size = 9
		react_lbl.modulate = Color(1.0, 0.96, 0.88)
		react_lbl.outline_modulate = Color(0.18, 0.12, 0.14)
		react_lbl.visibility_range_end = 25.0
		pet.add_child(react_lbl)

		var init_state := PetState.SIT_GROOM if (i % 3 == 0) else PetState.WANDER
		_pets.append({
			"node": pet,
			"body": body_root,
			"head": head_pivot,
			"tail": tail,
			"label": react_lbl,
			"is_dog": is_dog,
			"home": p2,
			"target": p2,
			"base_y": 0.04,
			"state": init_state,
			"state_timer": 2.0 + float(i % 4) * 1.4,
			"happy_timer": 0.0,
			"react_timer": 0.0,
			"speed": 1.45 if is_dog else 1.15,
			"phase": float(i) * 1.37,
		})


func _pick_pet_wander_target(home: Vector2) -> Vector2:
	for _try in range(8):
		var ang := float(_next_rand() % 360) * PI / 180.0
		var dist := 2.5 + float(_next_rand() % 55) * 0.1
		var cand := home + Vector2(cos(ang), sin(ang)) * dist
		if not _is_pet_spot_blocked(cand):
			return cand
	return home


func pet_animal(pet_node: Node3D) -> void:
	if pet_node == null or not pet_node.has_meta("pet_idx"):
		return
	var idx: int = int(pet_node.get_meta("pet_idx"))
	if idx < 0 or idx >= _pets.size():
		return
	var item: Dictionary = _pets[idx]
	item["state"] = PetState.HAPPY
	item["happy_timer"] = 2.2
	var lbl: Label3D = item["label"]
	if lbl != null:
		lbl.text = "Hav hav! ❤" if bool(item["is_dog"]) else "Mırrr ❤"
		lbl.visible = true
		item["react_timer"] = 2.2
	if _city_audio != null and _city_audio.has_method("play_interaction_chime"):
		_city_audio.call("play_interaction_chime")

	var heart := Label3D.new()
	heart.text = "❤"
	heart.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	heart.shaded = false
	heart.pixel_size = 0.008
	heart.font_size = 44
	heart.modulate = Color(1.0, 0.34, 0.56)
	heart.position = pet_node.global_position + Vector3(0.0, 0.85, 0.0)
	add_child(heart)
	var tw := create_tween()
	tw.set_parallel(true)
	tw.tween_property(heart, "position", heart.position + Vector3(0.0, 1.1, 0.0), 1.3).set_trans(Tween.TRANS_SINE)
	tw.tween_property(heart, "modulate:a", 0.0, 0.6).set_delay(0.7)
	tw.chain().tween_callback(heart.queue_free)


func _spawn_sky_birds() -> void:
	var root := Node3D.new()
	root.name = "GokyuzuKuslari"
	add_child(root)

	var bird_mat := StandardMaterial3D.new()
	bird_mat.albedo_color = Color(0.92, 0.93, 0.95)
	bird_mat.roughness = 0.6

	var body_box := BoxMesh.new()
	body_box.size = Vector3(0.18, 0.12, 0.45)
	var wing_box := BoxMesh.new()
	wing_box.size = Vector3(0.55, 0.04, 0.22)

	var pigeon_path := AssetRegistry.find_model_slot("res://assets/characters", "pigeon")
	for i in range(5):
		var bird := Node3D.new()
		root.add_child(bird)
		var wl := Node3D.new()
		var wr := Node3D.new()
		var used_pigeon := false
		if not pigeon_path.is_empty():
			var p_inst := AssetRegistry.instantiate_normalized(pigeon_path, 0.32, false, true, true)
			if p_inst != null:
				bird.add_child(p_inst)
				used_pigeon = true
		if not used_pigeon:
			var bmi := MeshInstance3D.new()
			bmi.mesh = body_box
			bmi.material_override = bird_mat
			bmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			bird.add_child(bmi)

			bird.add_child(wl)
			var wl_mi := MeshInstance3D.new()
			wl_mi.mesh = wing_box
			wl_mi.material_override = bird_mat
			wl_mi.position = Vector3(-0.30, 0.0, 0.0)
			wl_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			wl.add_child(wl_mi)

			bird.add_child(wr)
			var wr_mi := MeshInstance3D.new()
			wr_mi.mesh = wing_box
			wr_mi.material_override = bird_mat
			wr_mi.position = Vector3(0.30, 0.0, 0.0)
			wr_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			wr.add_child(wr_mi)
		else:
			bird.add_child(wl)
			bird.add_child(wr)

		_birds.append({
			"node": bird,
			"wl": wl,
			"wr": wr,
			"center": Vector2(float((i - 2) * 45), float((i % 2) * 80 - 40)),
			"radius": 28.0 + float(i) * 9.0,
			"height": 27.0 + float(i % 3) * 4.5,
			"angle": float(i) * 1.3,
			"speed": 0.35 + float(i % 3) * 0.08,
		})


# --- 3) 4 Açık Hava Porsuk Kafesi, Kestaneci/Salepçi, Sokak Müzisyeni ve Yılbaşı Ağacı ---

func _spawn_porsuk_cafes(adalar_pos: Vector2) -> void:
	var root := Node3D.new()
	root.name = "PorsukKafeleri"
	add_child(root)

	var wood_mat := StandardMaterial3D.new()
	wood_mat.albedo_color = Color(0.46, 0.28, 0.16)
	wood_mat.roughness = 0.8
	var cup_mat := StandardMaterial3D.new()
	cup_mat.albedo_color = Color(0.96, 0.94, 0.90)
	cup_mat.roughness = 0.35
	var sign_glow := StandardMaterial3D.new()
	sign_glow.albedo_color = Color(1.0, 0.92, 0.70)
	sign_glow.emission_enabled = true
	sign_glow.emission = Color(1.0, 0.78, 0.36)
	sign_glow.emission_energy_multiplier = 1.4
	_glow_mats.append(sign_glow)

	var cafe_defs := [
		{"name": "Adalar Kahve", "pos": _safe_dry(adalar_pos + Vector2(-15.0, -5.0)), "col": Color(0.14, 0.64, 0.66)},
		{"name": "Porsuk Teras", "pos": _safe_dry(adalar_pos + Vector2(5.0, -6.0)), "col": Color(0.84, 0.26, 0.24)},
		{"name": "Venedik Kafe", "pos": _safe_dry(adalar_pos + Vector2(22.0, -7.0)), "col": Color(0.92, 0.60, 0.16)},
		{"name": "Eskişehir Çay", "pos": _safe_dry(Vector2(-7.5, -5.0)), "col": Color(0.20, 0.48, 0.68)},
	]

	for i in range(cafe_defs.size()):
		var cd: Dictionary = cafe_defs[i]
		var pos2: Vector2 = cd["pos"]
		var cafe := Node3D.new()
		cafe.name = "Kafe_%d" % (i + 1)
		cafe.position = Vector3(pos2.x, 0.0, pos2.y)
		cafe.add_to_group("interactive_cafe")
		root.add_child(cafe)

		var umb_mat := StandardMaterial3D.new()
		umb_mat.albedo_color = cd["col"]
		umb_mat.roughness = 0.75

		var batches: Dictionary = {}
		_batch_box(batches, wood_mat, Vector3(0.95, 0.08, 0.95), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.74, 0.0)))
		_batch_box(batches, wood_mat, Vector3(0.10, 0.74, 0.10), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.37, 0.0)))
		_batch_box(batches, cup_mat, Vector3(0.10, 0.12, 0.10), Transform3D(Basis.IDENTITY, Vector3(-0.22, 0.84, 0.0)))
		_batch_box(batches, cup_mat, Vector3(0.10, 0.12, 0.10), Transform3D(Basis.IDENTITY, Vector3(0.22, 0.84, 0.0)))
		for sx: float in [-0.85, 0.85]:
			_batch_box(batches, wood_mat, Vector3(0.46, 0.08, 0.46), Transform3D(Basis.IDENTITY, Vector3(sx, 0.46, 0.0)))
			_batch_box(batches, wood_mat, Vector3(0.08, 0.48, 0.46), Transform3D(Basis.IDENTITY, Vector3(sx + signf(sx) * 0.21, 0.72, 0.0)))
		_batch_box(batches, wood_mat, Vector3(0.07, 2.35, 0.07), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.25, 0.0)))
		_batch_box(batches, umb_mat, Vector3(2.35, 0.12, 2.35), Transform3D(Basis.IDENTITY, Vector3(0.0, 2.42, 0.0)))
		_batch_box(batches, sign_glow, Vector3(0.36, 0.10, 0.36), Transform3D(Basis.IDENTITY, Vector3(0.0, 2.32, 0.0)))

		var mi := MeshInstance3D.new()
		mi.name = "CafeMesh"
		mi.mesh = _commit_batches_to_mesh(batches)
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		cafe.add_child(mi)

		var lbl := Label3D.new()
		lbl.text = str(cd["name"])
		lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		lbl.position = Vector3(0.0, 2.85, 0.0)
		lbl.pixel_size = 0.0052
		lbl.font_size = 34
		lbl.outline_size = 10
		lbl.modulate = Color(1.0, 0.96, 0.86)
		lbl.outline_modulate = Color(0.16, 0.10, 0.08)
		lbl.shaded = false
		lbl.visibility_range_end = 70.0
		cafe.add_child(lbl)

		cafe.set_meta("seat_a", Vector3(pos2.x - 0.85, 0.26, pos2.y))
		cafe.set_meta("yaw_a", -PI * 0.5)
		cafe.set_meta("seat_b", Vector3(pos2.x + 0.85, 0.26, pos2.y))
		cafe.set_meta("yaw_b", PI * 0.5)
		cafe.set_meta("stand_pos", Vector3(pos2.x, 0.15, pos2.y + 1.45))

		# İlk kafedeki 2 kahve fincanından yükselen hafif sıcak kahve buharı
		if i == 0:
			var coffee_steam := CPUParticles3D.new()
			coffee_steam.position = Vector3(0.0, 0.94, 0.0)
			coffee_steam.amount = 10
			coffee_steam.lifetime = 1.4
			coffee_steam.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
			coffee_steam.emission_box_extents = Vector3(0.28, 0.04, 0.06)
			coffee_steam.gravity = Vector3(0.0, 0.35, 0.0)
			var cmesh := BoxMesh.new()
			cmesh.size = Vector3(0.06, 0.06, 0.06)
			var cmat := StandardMaterial3D.new()
			cmat.albedo_color = Color(0.98, 0.96, 0.94, 0.45)
			cmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			cmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			cmesh.material = cmat
			coffee_steam.mesh = cmesh
			cafe.add_child(coffee_steam)


func _spawn_kestaneci_stall(adalar_pos: Vector2) -> void:
	var pos2 := _safe_dry(adalar_pos + Vector2(-4.0, -3.5))
	var stall := Node3D.new()
	stall.name = "KestaneciSalepTezgahi"
	stall.position = Vector3(pos2.x, 0.0, pos2.y)
	stall.add_to_group("interactive_salep")
	add_child(stall)

	var red_mat := StandardMaterial3D.new()
	red_mat.albedo_color = Color(0.76, 0.14, 0.14)
	red_mat.roughness = 0.65
	var warm_glow := StandardMaterial3D.new()
	warm_glow.albedo_color = Color(1.0, 0.86, 0.52)
	warm_glow.emission_enabled = true
	warm_glow.emission = Color(1.0, 0.68, 0.22)
	warm_glow.emission_energy_multiplier = 2.0
	_glow_mats.append(warm_glow)

	var batches: Dictionary = {}
	_batch_box(batches, red_mat, Vector3(1.85, 0.98, 1.05), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.49, 0.0)))
	_batch_box(batches, red_mat, Vector3(1.95, 0.16, 1.25), Transform3D(Basis.IDENTITY, Vector3(0.0, 2.25, 0.0)))
	for px: float in [-0.85, 0.85]:
		_batch_box(batches, red_mat, Vector3(0.08, 1.25, 0.08), Transform3D(Basis.IDENTITY, Vector3(px, 1.60, 0.42)))
	_batch_box(batches, warm_glow, Vector3(0.75, 0.28, 0.55), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.10, 0.0)))

	var mi := MeshInstance3D.new()
	mi.name = "StallMesh"
	mi.mesh = _commit_batches_to_mesh(batches)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	stall.add_child(mi)

	var steam := CPUParticles3D.new()
	steam.position = Vector3(0.0, 1.28, 0.0)
	steam.amount = 14
	steam.lifetime = 1.6
	steam.direction = Vector3(0.0, 1.0, 0.0)
	steam.spread = 18.0
	steam.gravity = Vector3(0.0, 0.35, 0.0)
	steam.initial_velocity_min = 0.35
	steam.initial_velocity_max = 0.65
	var pmesh := BoxMesh.new()
	pmesh.size = Vector3(0.14, 0.14, 0.14)
	var pmat := StandardMaterial3D.new()
	pmat.albedo_color = Color(0.95, 0.94, 0.92, 0.42)
	pmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	pmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	pmesh.material = pmat
	steam.mesh = pmesh
	stall.add_child(steam)

	var lbl := Label3D.new()
	lbl.text = "☕ Sıcak Salep & Kestane"
	lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	lbl.position = Vector3(0.0, 2.78, 0.0)
	lbl.pixel_size = 0.0055
	lbl.font_size = 36
	lbl.outline_size = 11
	lbl.modulate = Color(1.0, 0.92, 0.70)
	lbl.outline_modulate = Color(0.32, 0.10, 0.06)
	lbl.shaded = false
	lbl.visibility_range_end = 70.0
	stall.add_child(lbl)


func _spawn_street_musician(adalar_pos: Vector2) -> void:
	var pos2 := _safe_dry(adalar_pos + Vector2(12.0, -3.5))
	var mus := Node3D.new()
	mus.name = "SokakMuzisyeni"
	mus.position = Vector3(pos2.x, 0.0, pos2.y)
	add_child(mus)
	_musician_pos = Vector3(pos2.x, 1.7, pos2.y)

	var jacket := StandardMaterial3D.new()
	jacket.albedo_color = Color(0.24, 0.22, 0.34)
	jacket.roughness = 0.72
	var guitar_mat := StandardMaterial3D.new()
	guitar_mat.albedo_color = Color(0.68, 0.38, 0.16)
	guitar_mat.roughness = 0.55
	var skin := StandardMaterial3D.new()
	skin.albedo_color = Color(0.92, 0.78, 0.65)
	skin.roughness = 0.72

	var batches: Dictionary = {}
	_batch_box(batches, jacket, Vector3(0.38, 0.58, 0.24), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.02, 0.0)))
	_batch_box(batches, skin, Vector3(0.26, 0.28, 0.26), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.46, 0.0)))
	_batch_box(batches, jacket, Vector3(0.32, 0.72, 0.22), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.36, 0.0)))
	var g_rot := Basis(Vector3.BACK, deg_to_rad(18.0))
	_batch_box(batches, guitar_mat, Vector3(0.46, 0.30, 0.12), Transform3D(g_rot, Vector3(0.05, 0.98, -0.22)))
	_batch_box(batches, guitar_mat, Vector3(0.55, 0.08, 0.08), Transform3D(g_rot, Vector3(-0.32, 1.12, -0.22)))

	var mi := MeshInstance3D.new()
	mi.name = "MusicianMesh"
	mi.mesh = _commit_batches_to_mesh(batches)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mus.add_child(mi)

	_musician_arm = Node3D.new()
	_musician_arm.position = Vector3(0.24, 1.20, -0.05)
	mus.add_child(_musician_arm)
	_add_box(_musician_arm, Vector3(0.11, 0.42, 0.11), Vector3(0.0, -0.18, -0.10), jacket)


func _try_load_tree_glb() -> Node3D:
	var glb_path := "res://assets/props/yilbasi_agaci.glb"
	var loaded: Node3D = null
	if ResourceLoader.exists(glb_path):
		var res := ResourceLoader.load(glb_path)
		if res is PackedScene:
			var inst := (res as PackedScene).instantiate()
			if inst is Node3D:
				loaded = inst as Node3D
	if loaded == null and FileAccess.file_exists(glb_path):
		var doc := GLTFDocument.new()
		var state := GLTFState.new()
		if doc.append_from_file(ProjectSettings.globalize_path(glb_path), state) == OK:
			var gen := doc.generate_scene(state)
			if gen is Node3D:
				loaded = gen as Node3D
	if loaded == null:
		return null

	var wrapper := Node3D.new()
	wrapper.add_child(loaded)
	var aabb := AABB()
	var has_any := false
	var stack: Array[Node] = [loaded]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		if cur is MeshInstance3D and (cur as MeshInstance3D).mesh != null:
			var b := (cur as MeshInstance3D).mesh.get_aabb()
			aabb = b if not has_any else aabb.merge(b)
			has_any = true
		for ch in cur.get_children():
			stack.append(ch)
	if has_any and aabb.size.y > 0.1:
		var sf := 8.5 / aabb.size.y
		loaded.scale = Vector3(sf, sf, sf)
		loaded.position.y = -aabb.position.y * sf
	return wrapper


func _spawn_christmas_tree(pos2: Vector2) -> void:
	var tree := Node3D.new()
	tree.name = "EsparkYilbasiAgaci"
	tree.position = Vector3(pos2.x, 0.06, pos2.y)
	add_child(tree)

	var custom_tree := _try_load_tree_glb()
	if custom_tree != null:
		tree.add_child(custom_tree)
		return

	var pine_mat := StandardMaterial3D.new()
	pine_mat.albedo_color = Color(0.08, 0.34, 0.16)
	pine_mat.roughness = 0.85
	var trunk_mat := StandardMaterial3D.new()
	trunk_mat.albedo_color = Color(0.38, 0.24, 0.14)
	trunk_mat.roughness = 0.9

	var star_mat := StandardMaterial3D.new()
	star_mat.albedo_color = Color(1.0, 0.92, 0.32)
	star_mat.emission_enabled = true
	star_mat.emission = Color(1.0, 0.82, 0.20)
	star_mat.emission_energy_multiplier = 2.6
	_glow_mats.append(star_mat)

	var orn_colors: Array[Color] = [
		Color(1.0, 0.20, 0.26),
		Color(1.0, 0.78, 0.16),
		Color(0.24, 0.76, 1.0),
		Color(1.0, 0.34, 0.78),
	]
	var orn_mats: Array[StandardMaterial3D] = []
	for oc in orn_colors:
		var om := StandardMaterial3D.new()
		om.albedo_color = oc
		om.emission_enabled = true
		om.emission = oc
		om.emission_energy_multiplier = 2.2
		_glow_mats.append(om)
		orn_mats.append(om)

	var batches: Dictionary = {}
	_batch_box(batches, trunk_mat, Vector3(0.7, 1.1, 0.7), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.55, 0.0)))

	var tiers := [
		{"y": 2.1, "r": 2.7, "h": 2.4},
		{"y": 3.8, "r": 2.15, "h": 2.2},
		{"y": 5.3, "r": 1.55, "h": 2.0},
		{"y": 6.6, "r": 0.95, "h": 1.8},
	]
	for ti in range(tiers.size()):
		var td: Dictionary = tiers[ti]
		_batch_cylinder(batches, pine_mat, 0.08, float(td["r"]), float(td["h"]), 10, Transform3D(Basis.IDENTITY, Vector3(0.0, float(td["y"]), 0.0)))
		var orn_count := 6 - ti
		var r_orn := float(td["r"]) * 0.82
		for oi in range(orn_count):
			var ang := TAU * float(oi) / float(orn_count) + float(ti) * 0.5
			_batch_box(
				batches,
				orn_mats[(ti + oi) % orn_mats.size()],
				Vector3(0.22, 0.22, 0.22),
				Transform3D(Basis.IDENTITY, Vector3(cos(ang) * r_orn, float(td["y"]) - float(td["h"]) * 0.30, sin(ang) * r_orn))
			)

	_batch_box(batches, star_mat, Vector3(0.68, 0.68, 0.22), Transform3D(Basis.IDENTITY, Vector3(0.0, 7.85, 0.0)))
	_batch_box(batches, star_mat, Vector3(0.68, 0.68, 0.22), Transform3D(Basis(Vector3.BACK, PI * 0.25), Vector3(0.0, 7.85, 0.0)))

	var tree_mi := MeshInstance3D.new()
	tree_mi.name = "ChristmasTreeMesh"
	tree_mi.mesh = _commit_batches_to_mesh(batches)
	tree_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	tree.add_child(tree_mi)


# --- Canlı Şehir Animasyon Döngüsü ---

func _process(delta: float) -> void:
	_time_acc += delta

	var p_pos := _player.global_position if _player != null else Vector3(9999, 0, 9999)
	var c_pos := _car.global_position if _car != null else Vector3(9999, 0, 9999)
	for item in _npcs:
		var node: Node3D = item["node"]
		var gt: float = float(item["greet_timer"])
		var arm_r: Node3D = item["arm_r"]
		var leg_l: Node3D = item["leg_l"]
		var leg_r: Node3D = item["leg_r"]
		if gt > 0.0:
			gt -= delta
			item["greet_timer"] = gt
			if arm_r != null:
				arm_r.rotation.z = deg_to_rad(135.0 + sin(_time_acc * 12.0) * 18.0)
			if leg_l != null:
				leg_l.rotation.x = 0.0
			if leg_r != null:
				leg_r.rotation.x = 0.0
			if gt <= 0.0:
				(item["label"] as Label3D).visible = false
				if arm_r != null:
					arm_r.rotation.z = 0.0
			continue

		var dp := Vector2(node.global_position.x - p_pos.x, node.global_position.z - p_pos.z).length_squared()
		if dp < 5.5 * 5.5 and _city_audio != null and _city_audio.has_method("try_play_npc_chatter"):
			_city_audio.call("try_play_npc_chatter")
		var dc := Vector2(node.global_position.x - c_pos.x, node.global_position.z - c_pos.z).length_squared()
		if dp < 2.2 * 2.2 or dc < 4.5 * 4.5:
			if leg_l != null:
				leg_l.rotation.x = 0.0
			if leg_r != null:
				leg_r.rotation.x = 0.0
			continue

		var a: Vector2 = item["a"]
		var b: Vector2 = item["b"]
		var seg_len := maxf(a.distance_to(b), 1.0)
		var t: float = float(item["t"]) + (float(item["speed"]) * float(item["dir"]) / seg_len) * delta
		if t >= 1.0:
			t = 1.0
			item["dir"] = -1.0
		elif t <= 0.0:
			t = 0.0
			item["dir"] = 1.0
		item["t"] = t
		var cur2 := a.lerp(b, t)
		var walk_t := _time_acc * (5.8 + float(item["speed"]) * 0.8) + float(item["phase"])
		var swing := sin(walk_t) * 0.44
		var step_bob := absf(cos(walk_t)) * 0.032
		node.position = Vector3(cur2.x, 0.05 + step_bob, cur2.y)
		var move_dir := ((b - a) * float(item["dir"])).normalized()
		var target_yaw := atan2(-move_dir.x, -move_dir.y)
		node.rotation.y = lerp_angle(node.rotation.y, target_yaw, minf(1.0, 8.0 * delta))
		node.rotation.z = lerpf(node.rotation.z, sin(walk_t) * 0.025, minf(1.0, 10.0 * delta))

		if leg_l != null:
			leg_l.rotation.x = lerpf(leg_l.rotation.x, swing, minf(1.0, 12.0 * delta))
		if leg_r != null:
			leg_r.rotation.x = lerpf(leg_r.rotation.x, -swing, minf(1.0, 12.0 * delta))
		if arm_r != null:
			arm_r.rotation.x = lerpf(arm_r.rotation.x, -swing * 0.65, minf(1.0, 12.0 * delta))

	for d in _ducks:
		var ang: float = float(d["angle"]) + float(d["speed"]) * delta
		d["angle"] = ang
		var c: Vector2 = d["center"]
		var r: float = float(d["radius"])
		var nx := c.x + cos(ang) * r
		var nz := c.y + sin(ang) * r
		var dn: Node3D = d["node"]
		dn.position = Vector3(nx, 0.05 + sin(_time_acc * 3.0 + ang) * 0.015, nz)
		dn.rotation.y = atan2(sin(ang), -cos(ang))

	var p_xz := Vector2(p_pos.x, p_pos.z)
	for pet in _pets:
		var pn: Node3D = pet["node"]
		var body_root: Node3D = pet["body"]
		var head_piv: Node3D = pet["head"]
		var tail: Node3D = pet["tail"]
		var lbl: Label3D = pet["label"]
		var is_dog: bool = bool(pet["is_dog"])
		var phase: float = float(pet["phase"])
		var st: int = int(pet["state"])

		var rt: float = float(pet["react_timer"])
		if rt > 0.0:
			rt -= delta
			pet["react_timer"] = rt
			if rt <= 0.0 and lbl != null:
				lbl.visible = false

		var pet_xz := Vector2(pn.position.x, pn.position.z)
		var to_player := p_xz - pet_xz
		var dist_player := to_player.length()

		if st == PetState.HAPPY:
			var ht: float = float(pet["happy_timer"]) - delta
			pet["happy_timer"] = ht
			pn.position.y = float(pet["base_y"]) + absf(sin(_time_acc * 11.0 + phase)) * 0.22
			if body_root != null:
				body_root.position.y = lerpf(body_root.position.y, 0.0, minf(1.0, 10.0 * delta))
			if tail != null:
				tail.rotation.z = sin(_time_acc * 22.0 + phase) * 0.58
			if head_piv != null:
				head_piv.rotation = head_piv.rotation.lerp(Vector3(deg_to_rad(10.0), 0.0, 0.0), minf(1.0, 8.0 * delta))
			if ht <= 0.0:
				pet["state"] = PetState.APPROACH_PLAYER if dist_player < 7.0 else PetState.WANDER
				pet["state_timer"] = 4.0
			continue

		# Oyuncu 7m yakına gelince merakla yaklaşma durumuna geç
		if dist_player < 7.0 and st != PetState.APPROACH_PLAYER:
			pet["state"] = PetState.APPROACH_PLAYER
			st = PetState.APPROACH_PLAYER
			if lbl != null and float(pet["react_timer"]) <= 0.0:
				lbl.text = "Hav! 🐾" if is_dog else "Miyav~ 🐾"
				lbl.visible = true
				pet["react_timer"] = 2.4
			if _city_audio != null and _city_audio.has_method("play_animal_sound"):
				_city_audio.call("play_animal_sound", "dog_bark" if is_dog else "cat_meow")

		if st == PetState.APPROACH_PLAYER:
			pn.position.y = float(pet["base_y"])
			if dist_player > 9.5:
				pet["state"] = PetState.WANDER
				pet["target"] = _pick_pet_wander_target(pet["home"])
				pet["state_timer"] = 5.0
				continue
			if dist_player > 0.1:
				var look_yaw := atan2(-to_player.x, -to_player.y)
				pn.rotation.y = lerp_angle(pn.rotation.y, look_yaw, minf(1.0, 7.0 * delta))
			if dist_player > 1.75:
				var step := to_player.normalized() * (float(pet["speed"]) * 1.15) * delta
				var next_xz := pet_xz + step
				if not _is_pet_spot_blocked(next_xz):
					pn.position.x = next_xz.x
					pn.position.z = next_xz.y
					if body_root != null:
						body_root.position.y = absf(sin(_time_acc * 9.5 + phase)) * 0.03
			else:
				if body_root != null:
					body_root.position.y = lerpf(body_root.position.y, -0.04, minf(1.0, 6.0 * delta))
			if tail != null:
				tail.rotation.z = sin(_time_acc * 13.0 + phase) * 0.42
			if head_piv != null:
				head_piv.rotation = head_piv.rotation.lerp(Vector3(deg_to_rad(14.0), 0.0, sin(_time_acc * 3.0 + phase) * 0.12), minf(1.0, 7.0 * delta))
		elif st == PetState.SIT_GROOM:
			pn.position.y = float(pet["base_y"])
			if body_root != null:
				body_root.position.y = lerpf(body_root.position.y, -0.07, minf(1.0, 6.0 * delta))
			if tail != null:
				tail.rotation.z = sin(_time_acc * 3.2 + phase) * 0.16
			if head_piv != null:
				if is_dog:
					# Köpek oturup merakla etrafa bakar
					head_piv.rotation = head_piv.rotation.lerp(Vector3(0.0, sin(_time_acc * 1.4 + phase) * 0.45, 0.0), minf(1.0, 5.0 * delta))
				else:
					# Kedi başını eğip patisini / kendini temizler
					var lick := sin(_time_acc * 6.0 + phase) * 0.24
					head_piv.rotation = head_piv.rotation.lerp(Vector3(deg_to_rad(-28.0) + lick, 0.35, 0.28), minf(1.0, 6.0 * delta))
			var st_t: float = float(pet["state_timer"]) - delta
			pet["state_timer"] = st_t
			if st_t <= 0.0:
				pet["state"] = PetState.WANDER
				pet["target"] = _pick_pet_wander_target(pet["home"])
				pet["state_timer"] = 4.5 + float(_next_rand() % 40) * 0.1
		else:
			# WANDER: kuru alanlarda serbest dolaşım
			pn.position.y = float(pet["base_y"])
			var tgt: Vector2 = pet["target"]
			var diff := tgt - pet_xz
			var d_tgt := diff.length()
			var st_t: float = float(pet["state_timer"]) - delta
			pet["state_timer"] = st_t
			if d_tgt < 0.45 or st_t <= 0.0:
				pet["state"] = PetState.SIT_GROOM
				pet["state_timer"] = 3.5 + float(_next_rand() % 35) * 0.1
			else:
				var move_dir := diff / d_tgt
				var next_xz := pet_xz + move_dir * float(pet["speed"]) * delta
				if _is_pet_spot_blocked(next_xz):
					pet["target"] = _pick_pet_wander_target(pet["home"])
				else:
					pn.position.x = next_xz.x
					pn.position.z = next_xz.y
					pn.rotation.y = lerp_angle(pn.rotation.y, atan2(-move_dir.x, -move_dir.y), minf(1.0, 6.0 * delta))
					if body_root != null:
						body_root.position.y = absf(sin(_time_acc * 8.0 + phase)) * 0.025
			if tail != null:
				tail.rotation.z = sin(_time_acc * 5.0 + phase) * 0.20
			if head_piv != null:
				head_piv.rotation = head_piv.rotation.lerp(Vector3.ZERO, minf(1.0, 6.0 * delta))

	for b in _birds:
		var ang: float = float(b["angle"]) + float(b["speed"]) * delta
		b["angle"] = ang
		var c: Vector2 = b["center"]
		var r: float = float(b["radius"])
		var bn: Node3D = b["node"]
		bn.position = Vector3(c.x + cos(ang) * r, float(b["height"]) + sin(_time_acc * 1.4 + ang) * 1.2, c.y + sin(ang) * r)
		bn.rotation.y = atan2(sin(ang), -cos(ang))
		var flap := sin(_time_acc * 8.5 + ang * 2.0) * 0.45
		(b["wl"] as Node3D).rotation.z = flap
		(b["wr"] as Node3D).rotation.z = -flap

	# Gökyüzü bulutları ve uzak uçak animasyonu (assets/sky/ modelleri yüklüyse)
	for cl in _sky_clouds:
		var cn: Node3D = cl["node"]
		if cn != null and is_instance_valid(cn):
			cn.position.x += float(cl["speed"]) * delta
			if cn.position.x > 420.0:
				cn.position.x = -420.0

	if _sky_airplane != null and is_instance_valid(_sky_airplane):
		if _airplane_active:
			_airplane_progress += delta * 0.032
			_sky_airplane.position = Vector3(lerpf(-460.0, 460.0, _airplane_progress), 148.0, -180.0 + _airplane_progress * 110.0)
			_sky_airplane.rotation.y = deg_to_rad(-78.0)
			if _airplane_progress >= 1.0:
				_airplane_active = false
				_sky_airplane.visible = false
				_airplane_timer = 35.0 + float(_next_rand() % 30)
		else:
			_airplane_timer -= delta
			if _airplane_timer <= 0.0:
				_airplane_active = true
				_airplane_progress = 0.0
				_sky_airplane.visible = true

	if _musician_arm != null:
		_musician_arm.rotation.x = sin(_time_acc * 9.0) * 0.35
		_note_timer += delta
		if _note_timer >= 1.5:
			_note_timer = 0.0
			_spawn_music_note()


func _spawn_music_note() -> void:
	if _player == null or _player.global_position.distance_squared_to(_musician_pos) > 35.0 * 35.0:
		return
	var note := Label3D.new()
	note.text = "♪" if (_next_rand() % 2 == 0) else "♫"
	note.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	note.shaded = false
	note.pixel_size = 0.0075
	note.font_size = 42
	note.modulate = Color(1.0, 0.88, 0.42)
	note.outline_modulate = Color(0.24, 0.14, 0.06)
	note.outline_size = 8
	note.position = _musician_pos + Vector3(((_next_rand() % 10) - 5) * 0.05, 0.1, 0.0)
	add_child(note)
	var tw := create_tween()
	tw.set_parallel(true)
	tw.tween_property(note, "position", note.position + Vector3(0.25, 1.45, 0.0), 1.8).set_trans(Tween.TRANS_SINE)
	tw.tween_property(note, "modulate:a", 0.0, 0.6).set_delay(1.2)
	tw.chain().tween_callback(note.queue_free)
