extends Node3D

## Yaşayan & Nefes Alan Eskişehir Modülü (GT 420M / 4 GB RAM / WebGL dostu - Batched Mesh):
## - 18 selamlaşan Eskişehir yayası (paylaşılan materyal + birleştirilmiş gövde/baş mesh)
## - 6 Porsuk ördeği/kuğusu (2 paylaşılan çok-yüzeyli ArrayMesh)
## - 6 sevilebilen sokak kedisi/köpeği (birleştirilmiş gövde/baş/bacak + animasyonlu kuyruk)
## - 5 gökyüzü kuşu
## - 4 açık hava Porsuk kafesi (her biri tek çok-yüzeyli ArrayMesh)
## - Kestaneci / Salep tezgâhı, Sokak Müzisyeni (35m nota sınırı), Espark Yılbaşı Ağacı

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
@onready var _car: Node3D = get_node_or_null("../EskisehirCar") as Node3D

var _npcs: Array[Dictionary] = []
var _ducks: Array[Dictionary] = []
var _pets: Array[Dictionary] = []
var _birds: Array[Dictionary] = []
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


func set_time_lighting(level: float) -> void:
	_time_level = level
	var mult := 4.4 if level > 1.2 else (2.8 if level >= 0.5 else 1.2)
	for m in _glow_mats:
		if m != null:
			m.emission_energy_multiplier = mult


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
	_glow_mats.clear()
	_musician_arm = null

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
	_spawn_street_pets(adalar_pos, espark_pos, doktorlar_pos)
	_spawn_sky_birds()
	_spawn_porsuk_cafes(adalar_pos)
	_spawn_kestaneci_stall(adalar_pos)
	_spawn_street_musician(adalar_pos)
	_spawn_christmas_tree(espark_pos + Vector2(0.0, 26.5))

	set_time_lighting(_time_level)
	print("[LivingCity] Yayalar: %d | Ördek: %d | Kedi/Köpek: %d | Kuş: %d" % [_npcs.size(), _ducks.size(), _pets.size(), _birds.size()])


func _safe_dry(pos_xz: Vector2) -> Vector2:
	if _city_gen != null and _city_gen.has_method("find_nearest_dry_position"):
		return _city_gen.call("find_nearest_dry_position", pos_xz)
	return pos_xz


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

	var coat_colors: Array[Color] = [
		Color(0.20, 0.36, 0.56),
		Color(0.64, 0.22, 0.24),
		Color(0.24, 0.44, 0.32),
		Color(0.76, 0.54, 0.22),
		Color(0.36, 0.26, 0.48),
		Color(0.28, 0.30, 0.34),
		Color(0.72, 0.36, 0.24),
	]

	# Paylaşılan materyaller (18 yaya için tek pants_mat, tek skin_mat, 7 coat_mat)
	var pants_mat := StandardMaterial3D.new()
	pants_mat.albedo_color = Color(0.16, 0.17, 0.20)
	pants_mat.roughness = 0.80
	var skin_mat := StandardMaterial3D.new()
	skin_mat.albedo_color = Color(0.92, 0.77, 0.65)
	skin_mat.roughness = 0.72

	var coat_mats: Array[StandardMaterial3D] = []
	var body_meshes: Array[ArrayMesh] = []
	for col in coat_colors:
		var cm := StandardMaterial3D.new()
		cm.albedo_color = col
		cm.roughness = 0.72
		coat_mats.append(cm)
		var batches: Dictionary = {}
		_batch_box(batches, cm, Vector3(0.38, 0.56, 0.22), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.04, 0.0)))
		_batch_box(batches, skin_mat, Vector3(0.26, 0.28, 0.26), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.48, 0.0)))
		body_meshes.append(_commit_batches_to_mesh(batches))

	var shared_arm_box := BoxMesh.new()
	shared_arm_box.size = Vector3(0.10, 0.48, 0.11)
	var shared_leg_box := BoxMesh.new()
	shared_leg_box.size = Vector3(0.13, 0.68, 0.14)

	for i in range(routes.size()):
		var r: Dictionary = routes[i]
		var a: Vector2 = r["a"]
		var b: Vector2 = r["b"]
		var c_idx := i % coat_mats.size()

		var npc := Node3D.new()
		npc.name = "Yaya_%d" % (i + 1)
		npc.add_to_group("interactive_npc")
		npc_root.add_child(npc)

		var torso_mi := MeshInstance3D.new()
		torso_mi.mesh = body_meshes[c_idx]
		torso_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		npc.add_child(torso_mi)

		var arm_r := Node3D.new()
		arm_r.position = Vector3(0.24, 1.24, 0.0)
		npc.add_child(arm_r)
		var arm_mi := MeshInstance3D.new()
		arm_mi.mesh = shared_arm_box
		arm_mi.material_override = coat_mats[c_idx]
		arm_mi.position = Vector3(0.0, -0.22, 0.0)
		arm_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		arm_r.add_child(arm_mi)

		var leg_l := Node3D.new()
		leg_l.position = Vector3(-0.10, 0.72, 0.0)
		npc.add_child(leg_l)
		var ll_mi := MeshInstance3D.new()
		ll_mi.mesh = shared_leg_box
		ll_mi.material_override = pants_mat
		ll_mi.position = Vector3(0.0, -0.34, 0.0)
		ll_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		leg_l.add_child(ll_mi)

		var leg_r := Node3D.new()
		leg_r.position = Vector3(0.10, 0.72, 0.0)
		npc.add_child(leg_r)
		var lr_mi := MeshInstance3D.new()
		lr_mi.mesh = shared_leg_box
		lr_mi.material_override = pants_mat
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

	for i in range(6):
		var duck := MeshInstance3D.new()
		duck.name = "Ordek_%d" % (i + 1)
		duck.mesh = swan_mesh if (i % 3 == 0) else duck_mesh
		duck.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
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


func _spawn_street_pets(adalar_pos: Vector2, espark_pos: Vector2, doktorlar_pos: Vector2) -> void:
	var root := Node3D.new()
	root.name = "SokakHayvanlari"
	add_child(root)

	var specs := [
		{"pos": _safe_dry(Vector2(-2.2, -3.2)), "is_dog": false, "col": Color(0.88, 0.56, 0.24), "name": "Sarman Kedi"},
		{"pos": _safe_dry(adalar_pos + Vector2(-6.0, -4.0)), "is_dog": true, "col": Color(0.76, 0.62, 0.42), "name": "Porsuk Dostu"},
		{"pos": _safe_dry(adalar_pos + Vector2(14.0, -5.0)), "is_dog": false, "col": Color(0.24, 0.24, 0.26), "name": "Kömür"},
		{"pos": _safe_dry(espark_pos + Vector2(-7.0, 19.0)), "is_dog": true, "col": Color(0.42, 0.30, 0.22), "name": "Karamel"},
		{"pos": _safe_dry(espark_pos + Vector2(8.0, 20.0)), "is_dog": false, "col": Color(0.94, 0.92, 0.88), "name": "Pamuk"},
		{"pos": _safe_dry(doktorlar_pos + Vector2(-5.0, 4.0)), "is_dog": true, "col": Color(0.84, 0.72, 0.48), "name": "Tarçın"},
	]

	for i in range(specs.size()):
		var sp: Dictionary = specs[i]
		var pet := Node3D.new()
		pet.name = "Hayvan_%d" % (i + 1)
		var p2: Vector2 = sp["pos"]
		pet.position = Vector3(p2.x, 0.04, p2.y)
		pet.add_to_group("interactive_pet")
		pet.set_meta("pet_idx", i)
		root.add_child(pet)

		var fur_mat := StandardMaterial3D.new()
		fur_mat.albedo_color = sp["col"]
		fur_mat.roughness = 0.82

		var is_dog: bool = bool(sp["is_dog"])
		var s := 1.25 if is_dog else 0.78

		# Gövde + baş + 4 bacak tek ArrayMesh içinde
		var batches: Dictionary = {}
		_batch_box(batches, fur_mat, Vector3(0.26 * s, 0.24 * s, 0.52 * s), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.26 * s, 0.0)))
		_batch_box(batches, fur_mat, Vector3(0.22 * s, 0.22 * s, 0.24 * s), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.40 * s, -0.28 * s)))
		for lx: float in [-0.09, 0.09]:
			for lz: float in [-0.16, 0.16]:
				_batch_box(batches, fur_mat, Vector3(0.07 * s, 0.22 * s, 0.07 * s), Transform3D(Basis.IDENTITY, Vector3(lx * s, 0.11 * s, lz * s)))

		var body_mi := MeshInstance3D.new()
		body_mi.mesh = _commit_batches_to_mesh(batches)
		body_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		pet.add_child(body_mi)

		# Sadece sallanan kuyruk pivotu ayrı
		var tail := Node3D.new()
		tail.position = Vector3(0.0, 0.32 * s, 0.26 * s)
		pet.add_child(tail)
		_add_box(tail, Vector3(0.06 * s, 0.24 * s, 0.06 * s), Vector3(0.0, 0.10 * s, 0.06 * s), fur_mat)

		_pets.append({
			"node": pet,
			"tail": tail,
			"base_y": 0.04,
			"happy_timer": 0.0,
		})


func pet_animal(pet_node: Node3D) -> void:
	if pet_node == null or not pet_node.has_meta("pet_idx"):
		return
	var idx: int = int(pet_node.get_meta("pet_idx"))
	if idx < 0 or idx >= _pets.size():
		return
	_pets[idx]["happy_timer"] = 2.0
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

	for i in range(5):
		var bird := Node3D.new()
		root.add_child(bird)
		var bmi := MeshInstance3D.new()
		bmi.mesh = body_box
		bmi.material_override = bird_mat
		bmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		bird.add_child(bmi)

		var wl := Node3D.new()
		bird.add_child(wl)
		var wl_mi := MeshInstance3D.new()
		wl_mi.mesh = wing_box
		wl_mi.material_override = bird_mat
		wl_mi.position = Vector3(-0.30, 0.0, 0.0)
		wl_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		wl.add_child(wl_mi)

		var wr := Node3D.new()
		bird.add_child(wr)
		var wr_mi := MeshInstance3D.new()
		wr_mi.mesh = wing_box
		wr_mi.material_override = bird_mat
		wr_mi.position = Vector3(0.30, 0.0, 0.0)
		wr_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		wr.add_child(wr_mi)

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
			arm_r.rotation.z = deg_to_rad(135.0 + sin(_time_acc * 12.0) * 18.0)
			leg_l.rotation.x = 0.0
			leg_r.rotation.x = 0.0
			if gt <= 0.0:
				(item["label"] as Label3D).visible = false
				arm_r.rotation.z = 0.0
			continue

		var dp := Vector2(node.global_position.x - p_pos.x, node.global_position.z - p_pos.z).length_squared()
		var dc := Vector2(node.global_position.x - c_pos.x, node.global_position.z - c_pos.z).length_squared()
		if dp < 2.2 * 2.2 or dc < 4.5 * 4.5:
			leg_l.rotation.x = 0.0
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
		node.position = Vector3(cur2.x, 0.05, cur2.y)
		var move_dir := ((b - a) * float(item["dir"])).normalized()
		node.rotation.y = atan2(-move_dir.x, -move_dir.y)

		var swing := sin(_time_acc * 6.5 + float(item["phase"])) * 0.42
		leg_l.rotation.x = swing
		leg_r.rotation.x = -swing
		arm_r.rotation.x = -swing * 0.6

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

	for pet in _pets:
		var tail: Node3D = pet["tail"]
		var ht: float = float(pet["happy_timer"])
		var pn: Node3D = pet["node"]
		if ht > 0.0:
			ht -= delta
			pet["happy_timer"] = ht
			tail.rotation.z = sin(_time_acc * 22.0) * 0.55
			pn.position.y = float(pet["base_y"]) + absf(sin(_time_acc * 10.0)) * 0.22
		else:
			tail.rotation.z = sin(_time_acc * 4.5) * 0.18
			pn.position.y = float(pet["base_y"])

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
