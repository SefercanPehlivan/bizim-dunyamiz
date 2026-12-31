extends Node3D

## Aşama 4 Sürpriz Dünyası (WebGL2 & Mobil Optimize):
## 1) Sazova Masal Şatosu (karşı kıyıda, tek birleştirilmiş ArrayMesh + altın pencere & su yansıması)
## 2) İskele + Binilebilir Sazova Sarı Ördek Deniz Bisikleti / Porsuk Gondolu (tek tıkla değişir)
## 3) Sıfır kasmalı gezilebilir sıcak iç mekan (şömineli özel kafe/oda; içeride dış şehir gizlenir)
## 4) 4 Gizli Anı Noktası + Tinkerbell Perisi (assets/characters/fairy.glb) & Elf Kadın (elf.glb)
## 5) Büyülü Gece Gökyüzü: Samanyolu, Kalp Nebulası (Heart Nebula) & Kayan Yıldız havuzu

const AssetRegistry := preload("res://asset_registry.gd")

signal memory_card_requested(title: String, body: String)
signal boat_ride_state_changed(riding: bool, boat_mode_name: String)

const INTERIOR_ORIGIN := Vector3(0.0, -45.0, 0.0)

var _city_gen: Node = null
var _living_city: Node = null
var _player: Node3D = null
var _partner: Node3D = null

# Masal Şatosu & Gece Işıkları
var _glow_mats: Array[StandardMaterial3D] = []
var _time_level: float = 0.0
var _night_factor: float = 0.0

# Binilebilir Bot (Sarı Ördek / Gondol)
var _porsuk_pts: PackedVector2Array = PackedVector2Array()
var _porsuk_cum: PackedFloat32Array = PackedFloat32Array()
var _porsuk_total_len: float = 0.0
var _pier_exit_pos: Vector3 = Vector3.ZERO
var _boat_root: Node3D = null
var _duck_boat_vis: Node3D = null
var _gondola_vis: Node3D = null
var _boat_mode: int = 0 # 0 = Sarı Ördek, 1 = Porsuk Gondolu
var _is_riding_boat: bool = false
var _boat_dist: float = 0.0
var _boat_dir: float = 1.0
var _boat_bob_time: float = 0.0

# Sıfır Kasmalı İç Mekan
var _interior_root: Node3D = null
var _interior_return_pos: Vector3 = Vector3.ZERO
var _in_interior: bool = false

# Gizli Anı Noktaları + Tinkerbell & Elf Sürpriz Karakterleri
var _fairy_node: Node3D = null
var _fairy_timer: float = 0.0
var _fairy_base_pos: Vector3 = Vector3.ZERO
var _elf_node: Node3D = null
var _elf_timer: float = 0.0
var _elf_base_pos: Vector3 = Vector3.ZERO
var _memory_beacons: Array[Node3D] = []

# Büyülü Gece Gökyüzü (Samanyolu + Kalp Nebulası + Kayan Yıldız havuzu)
var _night_sky_root: Node3D = null
var _night_sky_mat: ShaderMaterial = null
var _shooting_stars: Array[Dictionary] = []
var _shoot_timer: float = 4.5
var _rng_state: int = 44026


func setup_world(city_gen: Node, living_city: Node, player: Node3D, partner: Node3D, data: Dictionary) -> void:
	_city_gen = city_gen
	_living_city = living_city
	_player = player
	_partner = partner

	for ch in get_children():
		ch.queue_free()
	_glow_mats.clear()
	_memory_beacons.clear()
	_shooting_stars.clear()
	_fairy_node = null
	_elf_node = null
	_boat_root = null
	_interior_root = null
	_night_sky_root = null

	_porsuk_pts = data.get("porsuk_centerline", PackedVector2Array())
	_porsuk_cum = _build_cum_lengths(_porsuk_pts)
	_porsuk_total_len = _porsuk_cum[_porsuk_cum.size() - 1] if _porsuk_cum.size() > 0 else 0.0

	var adalar_pos := Vector2(100.0, 325.0)
	var espark_pos := Vector2(30.0, -295.0)
	var doktorlar_pos := Vector2(180.0, 50.0)
	for lm in data.get("landmarks", []):
		var nm := str(lm.get("name", "")).to_lower()
		var lp: Vector2 = lm.get("pos", Vector2.ZERO)
		if nm.contains("adalar"):
			adalar_pos = lp
		elif nm.contains("espark"):
			espark_pos = lp
		elif nm.contains("doktor"):
			doktorlar_pos = lp

	# Porsuk orta noktasından iskele ve tam karşısındaki Masal Şatosu konumunu hesapla
	var river_center := adalar_pos + Vector2(0.0, 12.0)
	var river_dir := Vector2(1.0, 0.0)
	if _porsuk_pts.size() >= 4:
		var mid_i := int(_porsuk_pts.size() * 0.5)
		river_center = _porsuk_pts[mid_i]
		var d := _porsuk_pts[mini(mid_i + 1, _porsuk_pts.size() - 1)] - _porsuk_pts[maxi(mid_i - 1, 0)]
		if d.length_squared() > 0.01:
			river_dir = d.normalized()
	var river_nrm := Vector2(-river_dir.y, river_dir.x)

	var pier_shore := _safe_dry(river_center - river_nrm * 12.5)
	var castle_shore := _safe_dry(river_center + river_nrm * 24.0)
	var to_castle := (castle_shore - pier_shore).normalized()
	var pier_yaw := atan2(to_castle.x, to_castle.y)

	_build_sazova_masal_satosu(castle_shore, pier_yaw + PI)
	_build_pier_and_rideable_boat(pier_shore, river_center, pier_yaw)
	_build_cozy_interior_and_door(_safe_dry(adalar_pos + Vector2(-22.0, -7.0)))
	_build_secret_memories(pier_shore, castle_shore, adalar_pos, espark_pos, doktorlar_pos)
	_build_magic_night_sky()

	set_time_lighting(_time_level)
	set_night_factor(_night_factor)


func _safe_dry(pos_xz: Vector2) -> Vector2:
	if _city_gen != null and _city_gen.has_method("find_nearest_dry_position"):
		return _city_gen.call("find_nearest_dry_position", pos_xz)
	return pos_xz


func _next_rand() -> int:
	_rng_state = (_rng_state * 1103515245 + 12345) & 0x7fffffff
	return _rng_state


func set_time_lighting(level: float) -> void:
	_time_level = level
	var mult := 4.0 if level > 1.2 else (2.4 if level >= 0.5 else 0.35)
	for m in _glow_mats:
		if m != null:
			m.emission_energy_multiplier = mult


func set_night_factor(night_f: float) -> void:
	_night_factor = clampf(night_f, 0.0, 1.0)
	if _night_sky_root != null:
		_night_sky_root.visible = (_night_factor > 0.02) and not _in_interior
	if _night_sky_mat != null:
		_night_sky_mat.set_shader_parameter("night_alpha", _night_factor)


func is_riding_boat() -> bool:
	return _is_riding_boat


func is_in_interior() -> bool:
	return _in_interior


# ==============================================================================
# 1) SAZOVA MASAL ŞATOSU (Tek Birleştirilmiş ArrayMesh + Su Yansıması)
# ==============================================================================

func _build_sazova_masal_satosu(pos_xz: Vector2, yaw: float) -> void:
	var castle := Node3D.new()
	castle.name = "SazovaMasalSatosu"
	castle.position = Vector3(pos_xz.x, 0.0, pos_xz.y)
	castle.rotation.y = yaw
	add_child(castle)

	# assets/landmarks/masal_satosu.glb varsa otomatik kullan
	var custom_path := AssetRegistry.find_model_slot("res://assets/landmarks", "masal_satosu")
	if not custom_path.is_empty():
		var inst := AssetRegistry.instantiate_normalized(custom_path, 24.0, false, false, true)
		if inst != null:
			castle.add_child(inst)
			_add_castle_label(castle, 25.5)
			return

	var stone_mat := StandardMaterial3D.new()
	stone_mat.albedo_color = Color(0.95, 0.92, 0.85)
	stone_mat.roughness = 0.84

	var trim_mat := StandardMaterial3D.new()
	trim_mat.albedo_color = Color(0.84, 0.78, 0.68)
	trim_mat.roughness = 0.80

	var spire_blue := StandardMaterial3D.new()
	spire_blue.albedo_color = Color(0.14, 0.56, 0.76)
	spire_blue.roughness = 0.42
	spire_blue.metallic = 0.25

	var spire_turq := StandardMaterial3D.new()
	spire_turq.albedo_color = Color(0.12, 0.68, 0.74)
	spire_turq.roughness = 0.38
	spire_turq.metallic = 0.28

	var gold_mat := StandardMaterial3D.new()
	gold_mat.albedo_color = Color(1.0, 0.84, 0.28)
	gold_mat.metallic = 0.75
	gold_mat.roughness = 0.25
	gold_mat.emission_enabled = true
	gold_mat.emission = Color(1.0, 0.80, 0.28)
	gold_mat.emission_energy_multiplier = 1.4
	_glow_mats.append(gold_mat)

	var win_glow := StandardMaterial3D.new()
	win_glow.albedo_color = Color(1.0, 0.90, 0.62)
	win_glow.emission_enabled = true
	win_glow.emission = Color(1.0, 0.78, 0.34)
	win_glow.emission_energy_multiplier = 2.4
	_glow_mats.append(win_glow)

	var flag_mat := StandardMaterial3D.new()
	flag_mat.albedo_color = Color(0.92, 0.20, 0.34)
	flag_mat.roughness = 0.65

	var gate_mat := StandardMaterial3D.new()
	gate_mat.albedo_color = Color(0.32, 0.20, 0.14)
	gate_mat.roughness = 0.82

	var batches: Dictionary = {}

	# Ana şato kaidesi, sur duvarları ve kemerli giriş kapısı
	_batch_box(batches, stone_mat, Vector3(17.5, 7.6, 12.5), Transform3D(Basis.IDENTITY, Vector3(0.0, 3.8, 0.0)))
	_batch_box(batches, trim_mat, Vector3(18.0, 0.7, 13.0), Transform3D(Basis.IDENTITY, Vector3(0.0, 7.7, 0.0)))
	_batch_box(batches, stone_mat, Vector3(11.0, 6.2, 8.8), Transform3D(Basis.IDENTITY, Vector3(0.0, 10.6, -0.6)))
	_batch_box(batches, gate_mat, Vector3(3.4, 4.6, 0.6), Transform3D(Basis.IDENTITY, Vector3(0.0, 2.3, 6.2)))
	_batch_box(batches, trim_mat, Vector3(4.4, 0.8, 0.9), Transform3D(Basis.IDENTITY, Vector3(0.0, 4.8, 6.3)))

	# Altın parlayan şato pencereleri (ön cephede)
	for wx: float in [-5.6, -2.8, 2.8, 5.6]:
		_batch_box(batches, win_glow, Vector3(1.1, 2.1, 0.3), Transform3D(Basis.IDENTITY, Vector3(wx, 4.8, 6.25)))
	for wx2: float in [-3.2, 0.0, 3.2]:
		_batch_box(batches, win_glow, Vector3(1.1, 2.3, 0.3), Transform3D(Basis.IDENTITY, Vector3(wx2, 10.8, 3.85)))

	# 6 İkonik yüksek mavi-turkuaz sivri konik kule + altın alemler & bayraklar
	var towers := [
		{"pos": Vector3(0.0, 0.0, -1.2), "r": 2.4, "h": 17.5, "cone_h": 7.6, "turq": false},
		{"pos": Vector3(-7.8, 0.0, 5.2), "r": 1.65, "h": 11.8, "cone_h": 5.4, "turq": true},
		{"pos": Vector3(7.8, 0.0, 5.2), "r": 1.65, "h": 11.8, "cone_h": 5.4, "turq": true},
		{"pos": Vector3(-8.2, 0.0, -5.0), "r": 1.85, "h": 13.8, "cone_h": 6.2, "turq": false},
		{"pos": Vector3(8.2, 0.0, -5.0), "r": 1.85, "h": 13.8, "cone_h": 6.2, "turq": false},
		{"pos": Vector3(0.0, 0.0, 5.6), "r": 1.35, "h": 13.2, "cone_h": 4.8, "turq": true},
	]
	for tw in towers:
		var tp: Vector3 = tw["pos"]
		var tr: float = float(tw["r"])
		var th: float = float(tw["h"])
		var ch: float = float(tw["cone_h"])
		var roof_m: Material = spire_turq if bool(tw["turq"]) else spire_blue
		_batch_cylinder(batches, stone_mat, tr * 0.94, tr, th, 10, Transform3D(Basis.IDENTITY, Vector3(tp.x, th * 0.5, tp.z)))
		_batch_cylinder(batches, trim_mat, tr * 1.12, tr * 1.04, 0.65, 10, Transform3D(Basis.IDENTITY, Vector3(tp.x, th, tp.z)))
		_batch_cylinder(batches, roof_m, 0.06, tr * 1.16, ch, 10, Transform3D(Basis.IDENTITY, Vector3(tp.x, th + ch * 0.5 + 0.25, tp.z)))
		var tip_y := th + ch + 0.45
		_batch_box(batches, gold_mat, Vector3(0.28, 1.1, 0.28), Transform3D(Basis.IDENTITY, Vector3(tp.x, tip_y + 0.45, tp.z)))
		_batch_box(batches, flag_mat, Vector3(1.1, 0.48, 0.08), Transform3D(Basis.IDENTITY, Vector3(tp.x + 0.55, tip_y + 0.72, tp.z)))
		_batch_box(batches, win_glow, Vector3(0.85, 1.65, 0.25), Transform3D(Basis.IDENTITY, Vector3(tp.x, th - 2.4, tp.z + tr * 0.92)))

	var castle_mi := MeshInstance3D.new()
	castle_mi.name = "MasalSatosuMesh"
	castle_mi.mesh = _commit_batches_to_mesh(batches)
	castle_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	castle.add_child(castle_mi)

	# Suya yansıyan sıcak altın ışık şeridi (unshaded yumuşak quad — +1 draw call)
	var refl_mat := StandardMaterial3D.new()
	refl_mat.albedo_color = Color(1.0, 0.84, 0.46, 0.30)
	refl_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	refl_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	refl_mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	refl_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	var refl_mi := MeshInstance3D.new()
	var rquad := QuadMesh.new()
	rquad.size = Vector2(14.0, 10.0)
	refl_mi.mesh = rquad
	refl_mi.material_override = refl_mat
	refl_mi.rotation.x = -PI * 0.5
	refl_mi.position = Vector3(0.0, 0.08, 13.5)
	refl_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	castle.add_child(refl_mi)

	# Hafif masalsı altın parıltı parçacıkları
	var sparkles := CPUParticles3D.new()
	sparkles.position = Vector3(0.0, 12.0, 4.0)
	sparkles.amount = 14
	sparkles.lifetime = 3.6
	sparkles.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
	sparkles.emission_box_extents = Vector3(8.5, 6.0, 5.5)
	sparkles.gravity = Vector3(0.0, 0.25, 0.0)
	sparkles.initial_velocity_min = 0.2
	sparkles.initial_velocity_max = 0.5
	var smesh := BoxMesh.new()
	smesh.size = Vector3(0.16, 0.16, 0.16)
	var smat := StandardMaterial3D.new()
	smat.albedo_color = Color(1.0, 0.90, 0.45)
	smat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	smesh.material = smat
	sparkles.mesh = smesh
	castle.add_child(sparkles)

	_add_castle_label(castle, 26.8)


func _add_castle_label(parent: Node3D, y_pos: float) -> void:
	var lbl := Label3D.new()
	lbl.text = "✨ SAZOVA MASAL ŞATOSU"
	lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	lbl.position = Vector3(0.0, y_pos, 0.0)
	lbl.pixel_size = 0.013
	lbl.font_size = 56
	lbl.outline_size = 16
	lbl.modulate = Color(1.0, 0.96, 0.80)
	lbl.outline_modulate = Color(0.10, 0.36, 0.54)
	lbl.shaded = false
	lbl.visibility_range_end = 260.0
	parent.add_child(lbl)


# ==============================================================================
# 2) İSKELE + BİNİLEBİLİR SARI ÖRDEK BOTU / PORSUK GONDOLU
# ==============================================================================

func _build_pier_and_rideable_boat(pier_xz: Vector2, river_xz: Vector2, yaw: float) -> void:
	var pier := Node3D.new()
	pier.name = "PorsukIskele"
	pier.position = Vector3(pier_xz.x, 0.0, pier_xz.y)
	pier.rotation.y = yaw
	pier.add_to_group("interactive_pier")
	add_child(pier)

	_pier_exit_pos = Vector3(pier_xz.x, 0.25, pier_xz.y)
	pier.set_meta("pier_exit_pos", _pier_exit_pos)

	var wood_mat := StandardMaterial3D.new()
	wood_mat.albedo_color = Color(0.50, 0.32, 0.18)
	wood_mat.roughness = 0.86
	var post_mat := StandardMaterial3D.new()
	post_mat.albedo_color = Color(0.32, 0.20, 0.12)
	post_mat.roughness = 0.90

	var batches: Dictionary = {}
	_batch_box(batches, wood_mat, Vector3(3.4, 0.16, 4.4), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.28, 1.4)))
	for px: float in [-1.5, 1.5]:
		for pz: float in [-0.4, 3.2]:
			_batch_cylinder(batches, post_mat, 0.10, 0.12, 1.35, 6, Transform3D(Basis.IDENTITY, Vector3(px, 0.52, pz)))
	var pier_mi := MeshInstance3D.new()
	pier_mi.mesh = _commit_batches_to_mesh(batches)
	pier_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	pier.add_child(pier_mi)

	var lbl := Label3D.new()
	lbl.text = "🦆 Gondol & Ördek Bot İskelesi"
	lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	lbl.position = Vector3(0.0, 2.35, 1.4)
	lbl.pixel_size = 0.0055
	lbl.font_size = 36
	lbl.outline_size = 10
	lbl.modulate = Color(1.0, 0.96, 0.78)
	lbl.outline_modulate = Color(0.10, 0.26, 0.36)
	lbl.shaded = false
	lbl.visibility_range_end = 85.0
	pier.add_child(lbl)

	# Binilebilir Bot Düğümü
	_boat_root = Node3D.new()
	_boat_root.name = "BinilebilirBot"
	_boat_root.position = Vector3(river_xz.x, 0.08, river_xz.y)
	add_child(_boat_root)
	_boat_dist = _porsuk_total_len * 0.5

	_duck_boat_vis = _create_duck_boat_visual()
	_boat_root.add_child(_duck_boat_vis)

	_gondola_vis = _create_rideable_gondola_visual()
	_gondola_vis.visible = false
	_boat_root.add_child(_gondola_vis)


func _create_duck_boat_visual() -> Node3D:
	var root := Node3D.new()
	root.name = "SazovaOrdekBot"
	var custom := AssetRegistry.find_model_slot("res://assets/vehicles", "sazova_duck_boat")
	if not custom.is_empty():
		var inst := AssetRegistry.instantiate_normalized(custom, 3.6, true, true, true)
		if inst != null:
			root.add_child(inst)
			return root

	var yellow := StandardMaterial3D.new()
	yellow.albedo_color = Color(0.98, 0.80, 0.12)
	yellow.roughness = 0.32
	var orange := StandardMaterial3D.new()
	orange.albedo_color = Color(0.96, 0.44, 0.10)
	orange.roughness = 0.42
	var seat_m := StandardMaterial3D.new()
	seat_m.albedo_color = Color(0.16, 0.46, 0.62)
	seat_m.roughness = 0.72
	var eye_m := StandardMaterial3D.new()
	eye_m.albedo_color = Color(0.08, 0.08, 0.10)

	var batches: Dictionary = {}
	_batch_box(batches, yellow, Vector3(1.95, 0.58, 3.15), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.32, 0.0)))
	# Ördek boynu, başı, gagası ve yan kanatları
	_batch_cylinder(batches, yellow, 0.28, 0.36, 0.95, 8, Transform3D(Basis.IDENTITY, Vector3(0.0, 0.95, -1.25)))
	_batch_box(batches, yellow, Vector3(0.68, 0.58, 0.72), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.52, -1.32)))
	_batch_box(batches, orange, Vector3(0.46, 0.18, 0.48), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.44, -1.82)))
	for ex: float in [-0.26, 0.26]:
		_batch_box(batches, eye_m, Vector3(0.10, 0.12, 0.10), Transform3D(Basis.IDENTITY, Vector3(ex, 1.62, -1.64)))
	for wx: float in [-1.05, 1.05]:
		_batch_box(batches, yellow, Vector3(0.18, 0.44, 1.65), Transform3D(Basis(Vector3.BACK, signf(wx) * 0.16), Vector3(wx, 0.56, 0.15)))
	# İkili yan yana koltuk
	_batch_box(batches, seat_m, Vector3(1.45, 0.14, 0.56), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.56, 0.35)))
	_batch_box(batches, seat_m, Vector3(1.45, 0.48, 0.12), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.84, 0.62)))

	var mi := MeshInstance3D.new()
	mi.mesh = _commit_batches_to_mesh(batches)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(mi)
	return root


func _create_rideable_gondola_visual() -> Node3D:
	var root := Node3D.new()
	root.name = "PorsukGondolBinilebilir"
	var custom := AssetRegistry.find_model_slot("res://assets/vehicles", "porsuk_gondol")
	if not custom.is_empty():
		var inst := AssetRegistry.instantiate_normalized(custom, 4.6, true, true, true)
		if inst != null:
			root.add_child(inst)
			return root

	var wood := StandardMaterial3D.new()
	wood.albedo_color = Color(0.14, 0.10, 0.09)
	wood.roughness = 0.30
	var velvet := StandardMaterial3D.new()
	velvet.albedo_color = Color(0.78, 0.14, 0.18)
	velvet.roughness = 0.78
	var gold := StandardMaterial3D.new()
	gold.albedo_color = Color(0.90, 0.74, 0.28)
	gold.metallic = 0.75
	gold.roughness = 0.28
	var lantern := StandardMaterial3D.new()
	lantern.albedo_color = Color(1.0, 0.92, 0.68)
	lantern.emission_enabled = true
	lantern.emission = Color(1.0, 0.78, 0.34)
	lantern.emission_energy_multiplier = 2.6
	_glow_mats.append(lantern)

	var batches: Dictionary = {}
	_batch_box(batches, wood, Vector3(1.55, 0.44, 4.45), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.22, 0.0)))
	_batch_box(batches, gold, Vector3(0.24, 0.88, 0.42), Transform3D(Basis(Vector3.RIGHT, deg_to_rad(-22.0)), Vector3(0.0, 0.66, -2.18)))
	_batch_box(batches, wood, Vector3(0.28, 0.66, 0.36), Transform3D(Basis(Vector3.RIGHT, deg_to_rad(18.0)), Vector3(0.0, 0.56, 2.12)))
	_batch_box(batches, velvet, Vector3(1.28, 0.22, 0.62), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.48, 0.20)))
	_batch_box(batches, velvet, Vector3(1.28, 0.48, 0.14), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.78, 0.50)))
	_batch_box(batches, lantern, Vector3(0.18, 0.24, 0.18), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.94, -1.85)))

	var mi := MeshInstance3D.new()
	mi.mesh = _commit_batches_to_mesh(batches)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(mi)
	return root


func start_boat_ride() -> void:
	if _boat_root == null:
		return
	_is_riding_boat = true
	boat_ride_state_changed.emit(true, get_boat_mode_name())


func stop_boat_ride() -> Vector3:
	_is_riding_boat = false
	boat_ride_state_changed.emit(false, get_boat_mode_name())
	return _pier_exit_pos


func toggle_boat_type() -> void:
	_boat_mode = (_boat_mode + 1) % 2
	if _duck_boat_vis != null:
		_duck_boat_vis.visible = (_boat_mode == 0)
	if _gondola_vis != null:
		_gondola_vis.visible = (_boat_mode == 1)
	boat_ride_state_changed.emit(_is_riding_boat, get_boat_mode_name())


func get_boat_mode_name() -> String:
	return "🦆 Sazova Ördek Botu" if _boat_mode == 0 else "🚣 Porsuk Gondolu"


func get_boat_seat_transform(is_partner: bool) -> Transform3D:
	if _boat_root == null:
		return Transform3D.IDENTITY
	var side_x := 0.36 if is_partner else -0.36
	var local_seat := Vector3(side_x, 0.34, 0.22)
	return Transform3D(_boat_root.global_transform.basis, _boat_root.global_transform * local_seat)


# ==============================================================================
# 3) SIFIR KASMALI GEZİLEBİLİR İÇ MEKAN (SICAK ÖZEL KAFE / ODA)
# ==============================================================================

func _build_cozy_interior_and_door(door_xz: Vector2) -> void:
	# Dış mekan giriş kapısı (Adalar/Espark yakını)
	var ext_door := Node3D.new()
	ext_door.name = "SicakKafeGirisKapisi"
	ext_door.position = Vector3(door_xz.x, 0.0, door_xz.y)
	ext_door.add_to_group("interactive_interior_door")
	add_child(ext_door)

	_interior_return_pos = Vector3(door_xz.x, 0.25, door_xz.y + 1.8)

	var frame_mat := StandardMaterial3D.new()
	frame_mat.albedo_color = Color(0.32, 0.18, 0.12)
	frame_mat.roughness = 0.72
	var glow_door := StandardMaterial3D.new()
	glow_door.albedo_color = Color(1.0, 0.88, 0.62)
	glow_door.emission_enabled = true
	glow_door.emission = Color(1.0, 0.74, 0.32)
	glow_door.emission_energy_multiplier = 2.0
	_glow_mats.append(glow_door)

	var db: Dictionary = {}
	_batch_box(db, frame_mat, Vector3(1.65, 2.55, 0.26), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.275, 0.0)))
	_batch_box(db, glow_door, Vector3(1.18, 2.15, 0.30), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.18, 0.0)))
	var dmi := MeshInstance3D.new()
	dmi.mesh = _commit_batches_to_mesh(db)
	dmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	ext_door.add_child(dmi)

	var dlbl := Label3D.new()
	dlbl.text = "☕ Sıcak Özel Kafe / Oda"
	dlbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	dlbl.position = Vector3(0.0, 2.95, 0.0)
	dlbl.pixel_size = 0.0055
	dlbl.font_size = 36
	dlbl.outline_size = 10
	dlbl.modulate = Color(1.0, 0.94, 0.78)
	dlbl.outline_modulate = Color(0.28, 0.14, 0.08)
	dlbl.shaded = false
	dlbl.visibility_range_end = 85.0
	ext_door.add_child(dlbl)

	# İzole İç Mekan Odası (y = -45.0; normalde gizli -> 0 draw call!)
	_interior_root = Node3D.new()
	_interior_root.name = "SicakOzelOda"
	_interior_root.position = INTERIOR_ORIGIN
	_interior_root.visible = false
	add_child(_interior_root)

	var floor_body := StaticBody3D.new()
	var fcol := CollisionShape3D.new()
	var fbox := BoxShape3D.new()
	fbox.size = Vector3(10.0, 0.4, 9.0)
	fcol.shape = fbox
	fcol.position = Vector3(0.0, -0.2, 0.0)
	floor_body.add_child(fcol)
	_interior_root.add_child(floor_body)

	var floor_mat := StandardMaterial3D.new()
	floor_mat.albedo_color = Color(0.42, 0.26, 0.16)
	floor_mat.roughness = 0.65
	var wall_mat := StandardMaterial3D.new()
	wall_mat.albedo_color = Color(0.92, 0.86, 0.76)
	wall_mat.roughness = 0.86
	var brick_mat := StandardMaterial3D.new()
	brick_mat.albedo_color = Color(0.56, 0.28, 0.20)
	brick_mat.roughness = 0.88
	var sofa_mat := StandardMaterial3D.new()
	sofa_mat.albedo_color = Color(0.54, 0.16, 0.22)
	sofa_mat.roughness = 0.82
	var rug_mat := StandardMaterial3D.new()
	rug_mat.albedo_color = Color(0.76, 0.66, 0.54)
	rug_mat.roughness = 0.92
	var fire_glow := StandardMaterial3D.new()
	fire_glow.albedo_color = Color(1.0, 0.62, 0.18)
	fire_glow.emission_enabled = true
	fire_glow.emission = Color(1.0, 0.48, 0.10)
	fire_glow.emission_energy_multiplier = 3.8

	var rb: Dictionary = {}
	# Zemin, halı, 4 duvar ve tavan
	_batch_box(rb, floor_mat, Vector3(9.6, 0.16, 8.6), Transform3D(Basis.IDENTITY, Vector3(0.0, -0.08, 0.0)))
	_batch_box(rb, rug_mat, Vector3(4.8, 0.04, 3.6), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.02, -0.4)))
	_batch_box(rb, wall_mat, Vector3(9.6, 3.6, 0.24), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.8, -4.3)))
	_batch_box(rb, wall_mat, Vector3(9.6, 3.6, 0.24), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.8, 4.3)))
	_batch_box(rb, wall_mat, Vector3(0.24, 3.6, 8.6), Transform3D(Basis.IDENTITY, Vector3(-4.8, 1.8, 0.0)))
	_batch_box(rb, wall_mat, Vector3(0.24, 3.6, 8.6), Transform3D(Basis.IDENTITY, Vector3(4.8, 1.8, 0.0)))
	_batch_box(rb, wall_mat, Vector3(9.6, 0.20, 8.6), Transform3D(Basis.IDENTITY, Vector3(0.0, 3.6, 0.0)))
	# Şömine (arka duvarda) + sıcak alev
	_batch_box(rb, brick_mat, Vector3(2.4, 2.2, 0.85), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.1, -3.8)))
	_batch_box(rb, fire_glow, Vector3(1.2, 0.72, 0.35), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.45, -3.45)))
	# İkili rahat koltuk + orta sehpa + 2 fincan + sıcak sarkıt lamba
	_batch_box(rb, sofa_mat, Vector3(2.4, 0.46, 0.95), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.24, 1.35)))
	_batch_box(rb, sofa_mat, Vector3(2.4, 0.62, 0.24), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.74, 1.72)))
	_batch_box(rb, floor_mat, Vector3(1.5, 0.08, 0.90), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.48, -0.35)))
	_batch_box(rb, floor_mat, Vector3(0.10, 0.48, 0.10), Transform3D(Basis.IDENTITY, Vector3(-0.62, 0.24, -0.35)))
	_batch_box(rb, floor_mat, Vector3(0.10, 0.48, 0.10), Transform3D(Basis.IDENTITY, Vector3(0.62, 0.24, -0.35)))
	_batch_box(rb, glow_door, Vector3(0.55, 0.24, 0.55), Transform3D(Basis.IDENTITY, Vector3(0.0, 3.15, -0.35)))

	var room_mi := MeshInstance3D.new()
	room_mi.name = "InteriorRoomMesh"
	room_mi.mesh = _commit_batches_to_mesh(rb)
	room_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_interior_root.add_child(room_mi)

	# Şömine alev kıvılcımları
	var fire_fx := CPUParticles3D.new()
	fire_fx.position = Vector3(0.0, 0.55, -3.45)
	fire_fx.amount = 16
	fire_fx.lifetime = 1.1
	fire_fx.gravity = Vector3(0.0, 1.2, 0.0)
	fire_fx.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
	fire_fx.emission_box_extents = Vector3(0.45, 0.15, 0.12)
	var fmesh := BoxMesh.new()
	fmesh.size = Vector3(0.12, 0.12, 0.12)
	var fmat := StandardMaterial3D.new()
	fmat.albedo_color = Color(1.0, 0.68, 0.18)
	fmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	fmesh.material = fmat
	fire_fx.mesh = fmesh
	_interior_root.add_child(fire_fx)

	# İç mekan sıcak dolgu ışığı (sadece içerideyken görünür -> dışarıda 0 yük)
	var warm_light := OmniLight3D.new()
	warm_light.position = Vector3(0.0, 2.75, -0.5)
	warm_light.light_color = Color(1.0, 0.84, 0.62)
	warm_light.light_energy = 1.65
	warm_light.omni_range = 12.0
	warm_light.shadow_enabled = false
	_interior_root.add_child(warm_light)

	# assets/props/interior/ içine sonradan atılan .glb mobilyaları odaya otomatik yerleştir
	var int_models := AssetRegistry.scan_models("res://assets/props/interior")
	for idx in range(mini(int_models.size(), 6)):
		var mp := str(int_models[idx]["path"])
		var m_inst := AssetRegistry.instantiate_normalized(mp, 1.25, false, false, true)
		if m_inst != null:
			var side_x := -3.2 if (idx % 2 == 0) else 3.2
			var row_z := -2.2 + float(idx / 2) * 2.2
			m_inst.position = Vector3(side_x, 0.0, row_z)
			_interior_root.add_child(m_inst)

	# Çıkış Kapısı
	var exit_door := Node3D.new()
	exit_door.name = "IcMekanCikisKapisi"
	exit_door.position = Vector3(0.0, 0.0, 3.95)
	exit_door.add_to_group("interactive_interior_exit")
	_interior_root.add_child(exit_door)

	var elbl := Label3D.new()
	elbl.text = "🚪 [E] Eskişehir'e Dön"
	elbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	elbl.position = Vector3(0.0, 2.25, -0.2)
	elbl.pixel_size = 0.0055
	elbl.font_size = 36
	elbl.outline_size = 10
	elbl.modulate = Color(1.0, 0.96, 0.82)
	elbl.outline_modulate = Color(0.18, 0.12, 0.08)
	elbl.shaded = false
	exit_door.add_child(elbl)


func enter_interior() -> Vector3:
	_in_interior = true
	if _interior_root != null:
		_interior_root.visible = true
	if _city_gen != null:
		_city_gen.visible = false
	if _living_city != null:
		for ch in _living_city.get_children():
			if ch != self and ch is Node3D:
				(ch as Node3D).visible = false
	if _night_sky_root != null:
		_night_sky_root.visible = false
	return INTERIOR_ORIGIN + Vector3(0.0, 0.25, 2.4)


func exit_interior() -> Vector3:
	_in_interior = false
	if _interior_root != null:
		_interior_root.visible = false
	if _city_gen != null:
		_city_gen.visible = true
	if _living_city != null:
		for ch in _living_city.get_children():
			if ch != self and ch is Node3D:
				(ch as Node3D).visible = true
	if _night_sky_root != null:
		_night_sky_root.visible = (_night_factor > 0.02)
	return _interior_return_pos


# ==============================================================================
# 4) GİZLİ ANI NOKTALARI + TİNKERBELL PERİSİ & ELF KADIN SÜRPRİZLERİ
# ==============================================================================

func _build_secret_memories(pier_xz: Vector2, _castle_xz: Vector2, adalar_pos: Vector2, espark_pos: Vector2, doktorlar_pos: Vector2) -> void:
	var spots := [
		{
			"id": "tinkerbell",
			"pos": _safe_dry(pier_xz + Vector2(-4.5, -1.5)),
			"icon": "✨",
			"title": "Tinkerbell'im • Altın Saçlım",
			"body": "Pardon ama... sen benden bile iyisin, gerçek Tinkerbell sensin! Altın saçlım.",
		},
		{
			"id": "elf",
			"pos": _safe_dry(adalar_pos + Vector2(18.0, -4.0)),
			"icon": "🌿",
			"title": "Elf Bebeğim • Okyanus Gözlüm",
			"body": "Bir elf olarak itiraf ediyorum... seni gerçekten kıskanıyorum! Bebek bu kız bebek, okyanus gözlüm.",
		},
		{
			"id": "espark_mem",
			"pos": _safe_dry(espark_pos + Vector2(0.0, 20.5)),
			"icon": "💖",
			"title": "Bebek Bu Kız Bebek",
			"body": "Espark'ın bütün ışıkları bir araya gelse, benim Tinkerbell'imin yanında sönük kalır. Bebek bu kız bebek!",
		},
		{
			"id": "porsuk_mem",
			"pos": _safe_dry(doktorlar_pos + Vector2(-3.0, 3.0)),
			"icon": "🌟",
			"title": "Elf Bebeğim & Tinkerbell'im",
			"body": "Eskişehir sokakları bile ışıldıyor, Elf Bebeğim gülümseyince... İyi ki varsın, Tinkerbell'im.",
		},
	]

	for sp in spots:
		var p2: Vector2 = sp["pos"]
		var beacon := Node3D.new()
		beacon.name = "AniNoktasi_" + str(sp["id"])
		beacon.position = Vector3(p2.x, 0.0, p2.y)
		beacon.add_to_group("interactive_memory")
		beacon.set_meta("memory_id", str(sp["id"]))
		beacon.set_meta("memory_title", str(sp["title"]))
		beacon.set_meta("memory_body", str(sp["body"]))
		add_child(beacon)

		var lbl := Label3D.new()
		lbl.text = "%s Anı Noktası" % str(sp["icon"])
		lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		lbl.position = Vector3(0.0, 1.45, 0.0)
		lbl.pixel_size = 0.0056
		lbl.font_size = 36
		lbl.outline_size = 10
		lbl.modulate = Color(1.0, 0.90, 0.56)
		lbl.outline_modulate = Color(0.32, 0.12, 0.24)
		lbl.shaded = false
		lbl.visibility_range_end = 45.0
		beacon.add_child(lbl)
		_memory_beacons.append(beacon)

		if str(sp["id"]) == "tinkerbell":
			_fairy_base_pos = Vector3(p2.x, 1.65, p2.y)
			_fairy_node = _create_tinkerbell_fairy()
			_fairy_node.position = _fairy_base_pos
			_fairy_node.visible = false
			add_child(_fairy_node)
		elif str(sp["id"]) == "elf":
			_elf_base_pos = Vector3(p2.x, 0.05, p2.y)
			_elf_node = _create_elf_woman()
			_elf_node.position = _elf_base_pos
			_elf_node.visible = false
			add_child(_elf_node)


func _create_tinkerbell_fairy() -> Node3D:
	var root := Node3D.new()
	root.name = "TinkerbellPerisi"
	var custom := AssetRegistry.find_model_slot("res://assets/characters", "fairy")
	if not custom.is_empty():
		var inst := AssetRegistry.instantiate_normalized(custom, 0.65, false, true, true)
		if inst != null:
			root.add_child(inst)
	else:
		var dress := StandardMaterial3D.new()
		dress.albedo_color = Color(0.42, 0.88, 0.28)
		dress.emission_enabled = true
		dress.emission = Color(0.35, 0.85, 0.25)
		dress.emission_energy_multiplier = 1.2
		var hair := StandardMaterial3D.new()
		hair.albedo_color = Color(1.0, 0.86, 0.28)
		hair.emission_enabled = true
		hair.emission = Color(1.0, 0.82, 0.24)
		hair.emission_energy_multiplier = 0.8
		var skin := StandardMaterial3D.new()
		skin.albedo_color = Color(0.98, 0.86, 0.76)
		var wing := StandardMaterial3D.new()
		wing.albedo_color = Color(0.84, 0.98, 1.0, 0.62)
		wing.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		wing.emission_enabled = true
		wing.emission = Color(0.80, 0.96, 1.0)
		wing.emission_energy_multiplier = 2.0

		var b: Dictionary = {}
		_batch_cylinder(b, dress, 0.06, 0.16, 0.28, 8, Transform3D(Basis.IDENTITY, Vector3(0.0, 0.0, 0.0)))
		_batch_box(b, skin, Vector3(0.14, 0.14, 0.14), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.22, 0.0)))
		_batch_box(b, hair, Vector3(0.16, 0.11, 0.16), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.30, 0.02)))
		for sx: float in [-1.0, 1.0]:
			_batch_box(b, wing, Vector3(0.26, 0.20, 0.02), Transform3D(Basis(Vector3.UP, sx * 0.45), Vector3(sx * 0.16, 0.12, 0.10)))
		var mi := MeshInstance3D.new()
		mi.mesh = _commit_batches_to_mesh(b)
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(mi)

	# Altın peri tozu parçacıkları
	var dust := CPUParticles3D.new()
	dust.amount = 18
	dust.lifetime = 1.6
	dust.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	dust.emission_sphere_radius = 0.42
	dust.gravity = Vector3(0.0, -0.35, 0.0)
	var dm := BoxMesh.new()
	dm.size = Vector3(0.06, 0.06, 0.06)
	var dmat := StandardMaterial3D.new()
	dmat.albedo_color = Color(1.0, 0.90, 0.34)
	dmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	dm.material = dmat
	dust.mesh = dm
	root.add_child(dust)
	return root


func _create_elf_woman() -> Node3D:
	var root := Node3D.new()
	root.name = "ElfKadin"
	var custom := AssetRegistry.find_model_slot("res://assets/characters", "elf")
	if not custom.is_empty():
		var inst := AssetRegistry.instantiate_normalized(custom, 1.72, false, true, true)
		if inst != null:
			root.add_child(inst)
			return root

	var robe := StandardMaterial3D.new()
	robe.albedo_color = Color(0.14, 0.48, 0.46)
	robe.roughness = 0.55
	var silver := StandardMaterial3D.new()
	silver.albedo_color = Color(0.88, 0.94, 0.98)
	silver.emission_enabled = true
	silver.emission = Color(0.55, 0.86, 1.0)
	silver.emission_energy_multiplier = 1.1
	var skin := StandardMaterial3D.new()
	skin.albedo_color = Color(0.96, 0.86, 0.78)
	var hair := StandardMaterial3D.new()
	hair.albedo_color = Color(0.94, 0.88, 0.72)

	var b: Dictionary = {}
	_batch_cylinder(b, robe, 0.18, 0.32, 1.28, 10, Transform3D(Basis.IDENTITY, Vector3(0.0, 0.64, 0.0)))
	_batch_box(b, silver, Vector3(0.36, 0.12, 0.24), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.22, 0.0)))
	_batch_box(b, skin, Vector3(0.24, 0.26, 0.24), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.48, 0.0)))
	_batch_box(b, hair, Vector3(0.28, 0.46, 0.16), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.38, 0.10)))
	# Zarif sivri elf kulakları
	for ex: float in [-1.0, 1.0]:
		_batch_box(b, skin, Vector3(0.14, 0.06, 0.05), Transform3D(Basis(Vector3.BACK, ex * 0.35), Vector3(ex * 0.17, 1.49, 0.0)))
	var mi := MeshInstance3D.new()
	mi.mesh = _commit_batches_to_mesh(b)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(mi)
	return root


func trigger_memory_spot(beacon: Node3D, viewer_pos: Vector3) -> void:
	if beacon == null:
		return
	var mid := str(beacon.get_meta("memory_id", ""))
	var title := str(beacon.get_meta("memory_title", "Anı Noktası"))
	var body := str(beacon.get_meta("memory_body", ""))

	if mid == "tinkerbell" and _fairy_node != null:
		_fairy_node.visible = true
		_fairy_timer = 11.0
		var diff := Vector2(viewer_pos.x - _fairy_node.global_position.x, viewer_pos.z - _fairy_node.global_position.z)
		if diff.length_squared() > 0.01:
			_fairy_node.rotation.y = atan2(-diff.x, -diff.y)
	elif mid == "elf" and _elf_node != null:
		_elf_node.visible = true
		_elf_timer = 11.0
		var diff := Vector2(viewer_pos.x - _elf_node.global_position.x, viewer_pos.z - _elf_node.global_position.z)
		if diff.length_squared() > 0.01:
			_elf_node.rotation.y = atan2(-diff.x, -diff.y)

	memory_card_requested.emit(title, body)


# ==============================================================================
# 5) BÜYÜLÜ GECE GÖKYÜZÜ: SAMANYOLU, KALP NEBULASI & KAYAN YILDIZLAR (WEBGL2)
# ==============================================================================

func _build_magic_night_sky() -> void:
	_night_sky_root = Node3D.new()
	_night_sky_root.name = "BuyuluGeceGokyuzu"
	_night_sky_root.visible = false
	add_child(_night_sky_root)

	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode unshaded, cull_front, depth_draw_never, blend_add;

uniform float night_alpha = 0.0;

varying vec3 v_dir;

float hash31(vec3 p) {
	p = fract(p * vec3(443.8975, 397.2973, 491.1871));
	p += dot(p.zxy, p.yxz + 19.19);
	return fract(p.x * p.y * p.z);
}

void vertex() {
	v_dir = normalize(VERTEX);
}

void fragment() {
	vec3 d = normalize(v_dir);
	float horizon_mask = smoothstep(0.02, 0.24, d.y);
	if (horizon_mask <= 0.001 || night_alpha <= 0.01) {
		ALBEDO = vec3(0.0);
		ALPHA = 0.0;
	} else {
		vec3 col = vec3(0.0);

		// 1) Samanyolu (Milky Way) diyagonal derin lacivert-mor-kehribar kuşağı
		float band_coord = dot(d, normalize(vec3(0.42, 0.56, 0.71)));
		float band = exp(-band_coord * band_coord * 14.0);
		float dust = 0.55 + 0.45 * sin(d.x * 11.0 + d.z * 9.0) * cos(d.y * 13.0 - d.x * 7.0);
		vec3 mw_col = mix(vec3(0.10, 0.14, 0.34), vec3(0.32, 0.18, 0.38), dust);
		mw_col += vec3(0.24, 0.14, 0.06) * band * dust * 0.55;
		col += mw_col * band * 0.52;

		// 2) Romantik Kalp Nebulası (Heart Nebula) - gökyüzünün belirgin üst bölgesinde
		vec3 heart_center = normalize(vec3(0.18, 0.62, 0.76));
		vec3 right_v = normalize(cross(vec3(0.0, 1.0, 0.0), heart_center));
		vec3 up_v = normalize(cross(heart_center, right_v));
		vec2 hp = vec2(dot(d, right_v), dot(d, up_v)) * 4.4;
		hp.y -= 0.10;
		float a_h = hp.x * hp.x + hp.y * hp.y - 0.55;
		float heart_eq = a_h * a_h * a_h - hp.x * hp.x * hp.y * hp.y * hp.y * 1.35;
		float heart_mask = smoothstep(0.28, -0.06, heart_eq) * smoothstep(0.0, 0.6, dot(d, heart_center));
		float neb_tex = 0.6 + 0.4 * sin(hp.x * 9.0 + hp.y * 7.0) * cos(hp.y * 11.0 - hp.x * 6.0);
		vec3 neb_col = mix(vec3(0.88, 0.24, 0.28), vec3(1.0, 0.48, 0.62), neb_tex);
		col += neb_col * heart_mask * 0.58;

		// 3) Çok katmanlı, farklı boyut/renklerde göz kırpan (twinkle) yıldızlar
		vec3 cell1 = floor(d * 110.0);
		float h1 = hash31(cell1);
		if (h1 > 0.968) {
			float tw1 = 0.65 + 0.35 * sin(TIME * (1.8 + fract(h1 * 37.0) * 3.0) + h1 * 90.0);
			vec3 scol = mix(vec3(0.76, 0.88, 1.0), vec3(1.0, 0.88, 0.62), fract(h1 * 17.0));
			if (fract(h1 * 53.0) > 0.72) scol = vec3(1.0, 0.76, 0.88);
			col += scol * tw1 * 0.95;
		}
		vec3 cell2 = floor(d * 185.0);
		float h2 = hash31(cell2);
		if (h2 > 0.976) {
			float tw2 = 0.55 + 0.45 * sin(TIME * (2.5 + fract(h2 * 23.0) * 3.5) + h2 * 120.0);
			vec3 scol2 = mix(vec3(0.82, 0.92, 1.0), vec3(1.0, 0.95, 0.84), fract(h2 * 13.0));
			col += scol2 * tw2 * (0.65 + heart_mask * 0.85);
		}

		ALBEDO = col * horizon_mask * night_alpha;
		ALPHA = clamp(length(col) * horizon_mask * night_alpha, 0.0, 1.0);
	}
}
"""
	_night_sky_mat = ShaderMaterial.new()
	_night_sky_mat.shader = shader
	_night_sky_mat.set_shader_parameter("night_alpha", 0.0)

	var dome := MeshInstance3D.new()
	dome.name = "StarfieldDome"
	var sphere := SphereMesh.new()
	sphere.radius = 320.0
	sphere.height = 640.0
	sphere.radial_segments = 24
	sphere.rings = 14
	dome.mesh = sphere
	dome.material_override = _night_sky_mat
	dome.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_night_sky_root.add_child(dome)

	# Kayan yıldız obje havuzu (3 adet yeniden kullanılan hafif iz -> 0 kasma)
	var shoot_mat := StandardMaterial3D.new()
	shoot_mat.albedo_color = Color(0.94, 0.98, 1.0)
	shoot_mat.emission_enabled = true
	shoot_mat.emission = Color(0.86, 0.95, 1.0)
	shoot_mat.emission_energy_multiplier = 3.5
	shoot_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED

	var streak_mesh := BoxMesh.new()
	streak_mesh.size = Vector3(0.28, 0.28, 14.0)

	for i in range(3):
		var smi := MeshInstance3D.new()
		smi.name = "ShootingStar_%d" % i
		smi.mesh = streak_mesh
		smi.material_override = shoot_mat
		smi.visible = false
		smi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_night_sky_root.add_child(smi)
		_shooting_stars.append({
			"node": smi,
			"active": false,
			"start": Vector3.ZERO,
			"end": Vector3.ZERO,
			"t": 0.0,
			"dur": 1.1,
		})


func _process(delta: float) -> void:
	_boat_bob_time += delta

	# 1) Binilebilir bot hareketi (Porsuk üzerinde yumuşak süzülme)
	if _boat_root != null and _porsuk_pts.size() >= 2 and _porsuk_total_len > 10.0:
		if _is_riding_boat:
			var throttle := 0.0
			if _player != null and not bool(_player.get("is_chat_open")):
				throttle = float(Input.is_physical_key_pressed(KEY_W)) - float(Input.is_physical_key_pressed(KEY_S))
				var tv: Variant = _player.get("touch_move_input")
				if tv is Vector2 and (tv as Vector2).length_squared() > 0.02:
					throttle = clampf(throttle - (tv as Vector2).y, -1.0, 1.0)
			# Tuş basılmıyorsa da çok yumuşak romantik süzülme
			var move_spd := throttle * 4.8 if absf(throttle) > 0.05 else 1.2 * _boat_dir
			_boat_dist += move_spd * delta
			if _boat_dist >= _porsuk_total_len - 4.0:
				_boat_dist = _porsuk_total_len - 4.0
				_boat_dir = -1.0
			elif _boat_dist <= 4.0:
				_boat_dist = 4.0
				_boat_dir = 1.0

		var sample := _sample_porsuk(_boat_dist)
		var pos2: Vector2 = sample[0]
		var tan2: Vector2 = sample[1] * (1.0 if _boat_dir >= 0.0 else -1.0)
		_boat_root.position = Vector3(pos2.x, 0.08 + sin(_boat_bob_time * 2.2) * 0.03, pos2.y)
		if tan2.length_squared() > 0.001:
			var target_yaw := atan2(-tan2.x, -tan2.y)
			_boat_root.rotation.y = lerp_angle(_boat_root.rotation.y, target_yaw, minf(1.0, 5.0 * delta))
		_boat_root.rotation.z = sin(_boat_bob_time * 1.8) * 0.025

	# 2) Anı noktası ikonları hafif salınımı + Tinkerbell/Elf sürpriz animasyonları
	for b in _memory_beacons:
		if b != null and is_instance_valid(b):
			b.position.y = sin(_boat_bob_time * 2.4 + b.position.x * 0.1) * 0.12

	if _fairy_node != null and _fairy_node.visible:
		_fairy_timer -= delta
		_fairy_node.position = _fairy_base_pos + Vector3(sin(_boat_bob_time * 2.2) * 0.35, sin(_boat_bob_time * 3.6) * 0.22, cos(_boat_bob_time * 2.0) * 0.35)
		if _fairy_timer <= 0.0:
			_fairy_node.visible = false

	if _elf_node != null and _elf_node.visible:
		_elf_timer -= delta
		_elf_node.position.y = _elf_base_pos.y + sin(_boat_bob_time * 2.0) * 0.04
		if _elf_timer <= 0.0:
			_elf_node.visible = false

	# 3) Gece gökyüzü oyuncuyu takip eder + 4-8 saniyede bir kayan yıldız
	if _night_sky_root != null and _night_sky_root.visible:
		if _player != null:
			_night_sky_root.global_position = Vector3(_player.global_position.x, 0.0, _player.global_position.z)

		_shoot_timer -= delta
		if _shoot_timer <= 0.0:
			_shoot_timer = 4.0 + float(_next_rand() % 41) * 0.1
			_spawn_shooting_star()

		for ss in _shooting_stars:
			if not bool(ss["active"]):
				continue
			var t: float = float(ss["t"]) + delta / float(ss["dur"])
			ss["t"] = t
			var sn: Node3D = ss["node"]
			if t >= 1.0:
				ss["active"] = false
				sn.visible = false
			else:
				var p_now: Vector3 = (ss["start"] as Vector3).lerp(ss["end"] as Vector3, t)
				sn.position = p_now
				var sc := sin(t * PI)
				sn.scale = Vector3(1.0, 1.0, maxf(0.15, sc))


func _spawn_shooting_star() -> void:
	for ss in _shooting_stars:
		if not bool(ss["active"]):
			var az := float(_next_rand() % 360) * PI / 180.0
			var elev := deg_to_rad(32.0 + float(_next_rand() % 38))
			var start_dir := Vector3(cos(az) * cos(elev), sin(elev), sin(az) * cos(elev))
			var end_dir := Vector3(cos(az + 0.42) * cos(elev - 0.18), sin(elev - 0.18), sin(az + 0.42) * cos(elev - 0.18))
			var start_p := start_dir * 275.0
			var end_p := end_dir * 275.0
			var sn: Node3D = ss["node"]
			sn.position = start_p
			sn.look_at(_night_sky_root.global_position + end_p, Vector3.UP)
			sn.visible = true
			ss["start"] = start_p
			ss["end"] = end_p
			ss["t"] = 0.0
			ss["dur"] = 0.95 + float(_next_rand() % 5) * 0.12
			ss["active"] = true
			return


# --- Geometri & Yol Yardımcıları ---

func _build_cum_lengths(pts: PackedVector2Array) -> PackedFloat32Array:
	var cum := PackedFloat32Array()
	cum.resize(pts.size())
	if pts.is_empty():
		return cum
	cum[0] = 0.0
	var acc := 0.0
	for i in range(1, pts.size()):
		acc += pts[i - 1].distance_to(pts[i])
		cum[i] = acc
	return cum


func _sample_porsuk(dist: float) -> Array:
	var count := _porsuk_pts.size()
	if count < 2:
		return [Vector2.ZERO, Vector2.RIGHT]
	if dist <= 0.0:
		return [_porsuk_pts[0], (_porsuk_pts[1] - _porsuk_pts[0]).normalized()]
	if dist >= _porsuk_total_len:
		return [_porsuk_pts[count - 1], (_porsuk_pts[count - 1] - _porsuk_pts[count - 2]).normalized()]
	for i in range(count - 1):
		if dist <= _porsuk_cum[i + 1]:
			var seg := maxf(_porsuk_cum[i + 1] - _porsuk_cum[i], 0.001)
			var t := (dist - _porsuk_cum[i]) / seg
			return [_porsuk_pts[i].lerp(_porsuk_pts[i + 1], t), (_porsuk_pts[i + 1] - _porsuk_pts[i]).normalized()]
	return [_porsuk_pts[count - 1], Vector2.RIGHT]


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
