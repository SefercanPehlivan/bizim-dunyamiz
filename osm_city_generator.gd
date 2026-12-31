extends Node3D

## Eskişehir (Espark - Haller - Porsuk Çayı bölgesi) için OpenStreetMap Overpass API'den
## bina, yol, yaya yolu, tramvay rayı, su kanalı/su alanı ve park verilerini indirip
## hafif prosedürel dokulu birleştirilmiş ArrayMesh katmanları, stilize MultiMesh ağaçlar,
## kıyı korkulukları, sokak lambaları, etkileşimli banklar, su sınırı sorgusu ve cadde isimleri
## oluşturan şehir üreteci.

signal city_data_ready(map_data: Dictionary)

const AssetRegistry := preload("res://asset_registry.gd")

const OVERPASS_URLS: PackedStringArray = [
	"https://overpass-api.de/api/interpreter",
	"https://overpass.kumi.systems/api/interpreter",
	"https://maps.mail.ru/osm/tools/overpass/api/interpreter",
]

const CACHE_PATH := "user://eskisehir_osm_cache_v3.json"

# Katman yükseklikleri (Z-fighting önleme: Zemin 0.0 < Park 0.015 < Su 0.035 < Yollar ~0.06 < Yaya ~0.088 < Tramvay ~0.12)
const Y_PARK := 0.015
const Y_WATER := 0.035
const Y_ROAD_BASE := 0.06
const Y_FOOTWAY_BASE := 0.088
const Y_TRAM_BALLAST := 0.116
const Y_TRAM_RAIL := 0.126
const MAX_WORLD_EXTENT := 960.0

@export_group("Harita Sınırları (Espark - Haller - Porsuk)")
@export var south: float = 39.7755
@export var west: float = 30.5055
@export var north: float = 39.7840
@export var east: float = 30.5145

@export_group("Üretim Ayarları")
@export var force_redownload: bool = false
@export var generate_building_collision: bool = true
@export var request_timeout_sec: float = 35.0
@export var max_tree_count: int = 420
@export var max_railing_count: int = 340
@export var max_lamp_count: int = 140

var _http_request: HTTPRequest
var _url_index: int = 0
var _center_lat: float = 0.0
var _center_lon: float = 0.0
var _meters_per_deg_lat: float = 111320.0
var _meters_per_deg_lon: float = 85500.0
var _bounds_min: Vector2 = Vector2(-400.0, -480.0)
var _bounds_max: Vector2 = Vector2(400.0, 480.0)

var _wall_tex_modern: ImageTexture
var _wall_tex_plaster: ImageTexture
var _wall_tex_brick: ImageTexture
var _wall_emission_tex: ImageTexture
var _roof_tex: ImageTexture
var _main_road_tex: ImageTexture
var _minor_road_tex: ImageTexture
var _sidewalk_tex: ImageTexture
var _water_tex: ImageTexture
var _ground_tex: ImageTexture

var _wall_mats: Array[StandardMaterial3D] = []
var _road_mats: Array[StandardMaterial3D] = []
var _shop_glass_mat: StandardMaterial3D = null
var _lamp_halo_mat: StandardMaterial3D = null
var _water_shader_mat: ShaderMaterial = null
var _lamp_glow_mat: StandardMaterial3D
var _moving_glow_mats: Array[StandardMaterial3D] = []
var _building_model_pool: Array[Dictionary] = []
var _street_prop_pool: Array[Dictionary] = []
var _nature_prop_pool: Array[Dictionary] = []
var _interior_prop_pool: Array[Dictionary] = []
var _trees_multimesh: MultiMeshInstance3D
var _shared_bench_mesh: ArrayMesh = null
var _shared_estram_mesh: ArrayMesh = null
var _cafe_post_mat: StandardMaterial3D = null
var _cafe_cream_mat: StandardMaterial3D = null
var _cafe_glow_mat: StandardMaterial3D = null
var _landmark_post_mat: StandardMaterial3D = null
var _trees_cast_shadow: bool = false
var _golden_hour_enabled: bool = false
var _map_data: Dictionary = {}

# Hareketli Estram tramvayları ve Porsuk Esbot / Gondol verileri
var _movers: Array[Dictionary] = []
var _mover_time: float = 0.0

# Su sınırı fiziği & cadde adı HUD'ı için çalışma zamanı verileri
var _water_polys: Array[PackedVector2Array] = []
var _water_aabbs: Array[Rect2] = []
var _water_segments: Array[Dictionary] = [] # {a, b, half_w}
var _bridge_segments: Array[Dictionary] = [] # {a, b, half_w}
var _named_streets: Array[Dictionary] = [] # {name, a, b, min_x, max_x, min_z, max_z}
var _porsuk_centerline: PackedVector2Array = PackedVector2Array()


func _ready() -> void:
	_center_lat = (south + north) * 0.5
	_center_lon = (west + east) * 0.5
	_meters_per_deg_lon = _meters_per_deg_lat * cos(deg_to_rad(_center_lat))

	var nw := _latlon_to_xz(north, west)
	var se := _latlon_to_xz(south, east)
	_bounds_min = Vector2(minf(nw.x, se.x), minf(nw.y, se.y))
	_bounds_max = Vector2(maxf(nw.x, se.x), maxf(nw.y, se.y))

	_ensure_procedural_textures()
	_apply_ground_material()

	if not force_redownload and FileAccess.file_exists(CACHE_PATH):
		print("[OSM] Önbellek dosyası bulundu, yerel veriden yükleniyor: ", CACHE_PATH)
		if _load_from_cache():
			return
		push_warning("[OSM] Önbellek dosyası okunamadı veya bozuk; Overpass API'den yeniden indirilecek.")

	_setup_http_request()
	_url_index = 0
	_send_overpass_request()


func _process(delta: float) -> void:
	if _movers.is_empty():
		return
	_mover_time += delta
	for m in _movers:
		var node: Node3D = m["node"]
		if node == null or not is_instance_valid(node):
			continue
		var total_len: float = float(m["total_len"])
		if total_len < 1.0:
			continue
		var dist: float = float(m["dist"])
		var dir_sign: float = float(m["dir"])
		var speed: float = float(m["speed"])
		dist += speed * dir_sign * delta
		if dist >= total_len:
			dist = total_len
			dir_sign = -1.0
		elif dist <= 0.0:
			dist = 0.0
			dir_sign = 1.0
		m["dist"] = dist
		m["dir"] = dir_sign

		var sample := _sample_path_at_distance(m["pts"], m["cum_lens"], dist)
		var pos2: Vector2 = sample[0]
		var tangent2: Vector2 = sample[1] * dir_sign
		var base_y: float = float(m["base_y"])
		var bob_amp: float = float(m["bob_amp"])
		var bob_phase: float = float(m["bob_phase"])
		var y_now := base_y + (sin(_mover_time * 2.1 + bob_phase) * bob_amp if bob_amp > 0.0 else 0.0)
		node.position = Vector3(pos2.x, y_now, pos2.y)
		if tangent2.length_squared() > 0.0001:
			var target_yaw := atan2(tangent2.x, tangent2.y)
			node.rotation.y = lerp_angle(node.rotation.y, target_yaw, minf(1.0, 6.0 * delta))
		if bob_amp > 0.0:
			node.rotation.z = sin(_mover_time * 1.7 + bob_phase) * 0.025


func get_map_data() -> Dictionary:
	return _map_data


func set_trees_cast_shadow(enabled: bool) -> void:
	_trees_cast_shadow = enabled
	if _trees_multimesh != null and is_instance_valid(_trees_multimesh):
		_trees_multimesh.cast_shadow = (
			GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			if enabled
			else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		)


func set_golden_hour_mode(enabled: bool) -> void:
	set_time_lighting(1.0 if enabled else 0.0)


func set_time_lighting(level: float) -> void:
	# level: 0.0 = Gündüz, 1.0 = Gün Batımı, 1.6 = Gece (19:30-06:00)
	_golden_hour_enabled = level >= 0.5
	var lit := level >= 0.5
	for wm in _wall_mats:
		if wm != null:
			wm.emission_enabled = lit
			wm.emission_energy_multiplier = 2.0 if level > 1.2 else (1.35 if lit else 0.0)
	# Gece yollarında ağır SSR olmadan hafif ıslak parıltı (roughness/specular)
	var night_wet := clampf((level - 0.9) / 0.7, 0.0, 1.0)
	for rmat in _road_mats:
		if rmat != null:
			rmat.roughness = lerpf(0.98, 0.36, night_wet)
			rmat.metallic_specular = lerpf(0.05, 0.52, night_wet)
	if _water_shader_mat != null:
		_water_shader_mat.set_shader_parameter("time_level", level)
	if _lamp_glow_mat != null:
		_lamp_glow_mat.emission_energy_multiplier = 5.4 if level > 1.2 else (4.2 if lit else 1.3)
	if _shop_glass_mat != null:
		_shop_glass_mat.emission_enabled = lit
		_shop_glass_mat.emission_energy_multiplier = 2.1 if level > 1.2 else (1.15 if lit else 0.0)
	if _lamp_halo_mat != null:
		var halo_alpha := clampf((level - 0.55) / 0.85, 0.0, 1.0) * 0.42
		_lamp_halo_mat.albedo_color = Color(1.0, 0.84, 0.48, halo_alpha)
	for gmat in _moving_glow_mats:
		if gmat != null:
			gmat.emission_energy_multiplier = 3.8 if level > 1.2 else (2.6 if lit else 0.35)


func is_position_in_water(pos_xz: Vector2) -> bool:
	# Köprü ve yaya/araç geçiş noktaları daima yürümeye açık kalır
	for bseg in _bridge_segments:
		var a: Vector2 = bseg["a"]
		var b: Vector2 = bseg["b"]
		var hw: float = float(bseg["half_w"])
		if pos_xz.x < minf(a.x, b.x) - hw or pos_xz.x > maxf(a.x, b.x) + hw:
			continue
		if pos_xz.y < minf(a.y, b.y) - hw or pos_xz.y > maxf(a.y, b.y) + hw:
			continue
		if _point_to_segment_dist_sq(pos_xz, a, b) <= hw * hw:
			return false

	# Kapalı su poligonları (Porsuk Çayı geniş alanları)
	for i in range(_water_aabbs.size()):
		if _water_aabbs[i].has_point(pos_xz):
			if Geometry2D.is_point_in_polygon(pos_xz, _water_polys[i]):
				return true

	# Nehir şeritleri
	for wseg in _water_segments:
		var a: Vector2 = wseg["a"]
		var b: Vector2 = wseg["b"]
		var hw: float = float(wseg["half_w"])
		if pos_xz.x < minf(a.x, b.x) - hw or pos_xz.x > maxf(a.x, b.x) + hw:
			continue
		if pos_xz.y < minf(a.y, b.y) - hw or pos_xz.y > maxf(a.y, b.y) + hw:
			continue
		if _point_to_segment_dist_sq(pos_xz, a, b) <= hw * hw:
			return true

	return false


func find_nearest_dry_position(pos_xz: Vector2) -> Vector2:
	if not is_position_in_water(pos_xz):
		return pos_xz
	for radius_step in range(1, 16):
		var r := float(radius_step) * 2.0
		for angle_idx in range(12):
			var ang := TAU * float(angle_idx) / 12.0
			var test_pt := pos_xz + Vector2(cos(ang), sin(ang)) * r
			if not is_position_in_water(test_pt):
				return test_pt
	return pos_xz


func get_nearest_street_name(pos_xz: Vector2, max_dist: float = 55.0) -> String:
	var best_name := ""
	var best_dist_sq := max_dist * max_dist

	for seg in _named_streets:
		if pos_xz.x < float(seg["min_x"]) - max_dist or pos_xz.x > float(seg["max_x"]) + max_dist:
			continue
		if pos_xz.y < float(seg["min_z"]) - max_dist or pos_xz.y > float(seg["max_z"]) + max_dist:
			continue
		var d_sq := _point_to_segment_dist_sq(pos_xz, seg["a"], seg["b"])
		if d_sq < best_dist_sq:
			best_dist_sq = d_sq
			best_name = str(seg["name"])

	# Porsuk kıyısına çok yakınsa ve çok yakın bir cadde adı yoksa Porsuk bilgisini göster
	if _porsuk_centerline.size() >= 2:
		var porsuk_dist_sq := INF
		for i in range(_porsuk_centerline.size() - 1):
			var d_sq := _point_to_segment_dist_sq(pos_xz, _porsuk_centerline[i], _porsuk_centerline[i + 1])
			if d_sq < porsuk_dist_sq:
				porsuk_dist_sq = d_sq
		if porsuk_dist_sq < 22.0 * 22.0 and (best_name.is_empty() or best_dist_sq > 18.0 * 18.0):
			return "Porsuk Çayı Kıyısı"

	return best_name


func _setup_http_request() -> void:
	if _http_request == null:
		_http_request = HTTPRequest.new()
		_http_request.name = "OverpassHTTPRequest"
		_http_request.timeout = request_timeout_sec
		add_child(_http_request)
		_http_request.request_completed.connect(_on_request_completed)


func _build_overpass_query() -> String:
	var bbox := "%.6f,%.6f,%.6f,%.6f" % [south, west, north, east]
	return (
		"[out:json][timeout:35];\n"
		+ "(\n"
		+ '  way["building"](%s);\n' % bbox
		+ '  way["highway"](%s);\n' % bbox
		+ '  way["railway"="tram"](%s);\n' % bbox
		+ '  way["waterway"](%s);\n' % bbox
		+ '  way["natural"="water"](%s);\n' % bbox
		+ '  way["waterway"="riverbank"](%s);\n' % bbox
		+ '  relation["natural"="water"](%s);\n' % bbox
		+ '  relation["waterway"="riverbank"](%s);\n' % bbox
		+ '  way["leisure"="park"](%s);\n' % bbox
		+ ");\n"
		+ "out geom;"
	)


func _send_overpass_request() -> void:
	if _url_index >= OVERPASS_URLS.size():
		push_error("[OSM] HATA: Tüm Overpass API sunucuları denendi ancak veri indirilemedi. İnternet bağlantınızı kontrol edin.")
		return

	var url := OVERPASS_URLS[_url_index]
	var query := _build_overpass_query()
	var body := "data=" + query.uri_encode()
	var headers := PackedStringArray([
		"Content-Type: application/x-www-form-urlencoded",
		"User-Agent: BizimDunyamizGodotPrototype/1.2",
	])

	print("[OSM] Overpass API'den Eskişehir verileri indiriliyor (%d/%d): %s" % [_url_index + 1, OVERPASS_URLS.size(), url])
	var err := _http_request.request(url, headers, HTTPClient.METHOD_POST, body)
	if err != OK:
		push_warning("[OSM] İstek başlatılamadı (hata kodu: %d): %s" % [err, url])
		_try_next_url()


func _try_next_url() -> void:
	_url_index += 1
	if _url_index < OVERPASS_URLS.size():
		print("[OSM] Yedek Overpass sunucusuna geçiliyor...")
		_send_overpass_request()
	else:
		push_error("[OSM] HATA: Tüm Overpass API sunucuları başarısız oldu. Daha sonra tekrar deneyin.")


func _on_request_completed(result: int, response_code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	if result != HTTPRequest.RESULT_SUCCESS:
		push_warning("[OSM] Ağ/istek hatası oluştu (result=%d). Yedek sunucu deneniyor..." % result)
		_try_next_url()
		return

	if response_code != 200:
		push_warning("[OSM] Sunucu beklenmeyen HTTP yanıtı döndürdü (HTTP %d). Yedek sunucu deneniyor..." % response_code)
		_try_next_url()
		return

	var json_text := body.get_string_from_utf8()
	if json_text.is_empty():
		push_warning("[OSM] Sunucudan boş yanıt alındı. Yedek sunucu deneniyor...")
		_try_next_url()
		return

	var parsed: Variant = JSON.parse_string(json_text)
	if typeof(parsed) != TYPE_DICTIONARY or not parsed.has("elements"):
		push_warning("[OSM] İndirilen JSON geçerli Overpass formatında değil. Yedek sunucu deneniyor...")
		_try_next_url()
		return

	_save_cache(json_text)
	print("[OSM] Veriler başarıyla indirildi ve önbelleğe kaydedildi (%d KB)." % int(body.size() / 1024.0))
	_build_city_from_data(parsed)


func _save_cache(json_text: String) -> void:
	var file := FileAccess.open(CACHE_PATH, FileAccess.WRITE)
	if file == null:
		push_warning("[OSM] Önbellek dosyası yazılamadı: %s (hata: %d)" % [CACHE_PATH, FileAccess.get_open_error()])
		return
	file.store_string(json_text)
	file.close()


func _load_from_cache() -> bool:
	var file := FileAccess.open(CACHE_PATH, FileAccess.READ)
	if file == null:
		return false
	var json_text := file.get_as_text()
	file.close()

	var parsed: Variant = JSON.parse_string(json_text)
	if typeof(parsed) != TYPE_DICTIONARY or not parsed.has("elements"):
		return false

	_build_city_from_data(parsed)
	return true


func _latlon_to_xz(lat: float, lon: float) -> Vector2:
	var x := (lon - _center_lon) * _meters_per_deg_lon
	var z := -(lat - _center_lat) * _meters_per_deg_lat
	return Vector2(x, z)


func _extract_points(geometry: Array) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for entry in geometry:
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		if not entry.has("lat") or not entry.has("lon"):
			continue
		var p := _latlon_to_xz(float(entry["lat"]), float(entry["lon"]))
		if pts.is_empty() or not pts[pts.size() - 1].is_equal_approx(p):
			pts.append(p)
	return pts


func _clip_polyline_to_extent(pts: PackedVector2Array, margin: float = MAX_WORLD_EXTENT) -> Array[PackedVector2Array]:
	var runs: Array[PackedVector2Array] = []
	var current := PackedVector2Array()
	for p in pts:
		var inside := absf(p.x) <= margin and absf(p.y) <= margin
		if inside:
			current.append(p)
		else:
			if current.size() >= 2:
				runs.append(current)
			current = PackedVector2Array()
	if current.size() >= 2:
		runs.append(current)
	return runs


func _clear_previous_meshes() -> void:
	_trees_multimesh = null
	_shared_bench_mesh = null
	_shared_estram_mesh = null
	_cafe_post_mat = null
	_cafe_cream_mat = null
	_cafe_glow_mat = null
	_landmark_post_mat = null
	_wall_mats.clear()
	_road_mats.clear()
	_shop_glass_mat = null
	_lamp_halo_mat = null
	_water_shader_mat = null
	_lamp_glow_mat = null
	_moving_glow_mats.clear()
	_movers.clear()
	_water_polys.clear()
	_water_aabbs.clear()
	_water_segments.clear()
	_bridge_segments.clear()
	_named_streets.clear()
	_porsuk_centerline = PackedVector2Array()
	for child in get_children():
		if child != _http_request:
			child.queue_free()


func _build_city_from_data(data: Dictionary) -> void:
	_clear_previous_meshes()
	_ensure_procedural_textures()

	# Sınırsız .glb/.gltf/.obj havuzlarını tara (Aşama 1 + Aşama 2/4 hazırlığı)
	_building_model_pool = AssetRegistry.scan_models("res://assets/buildings", AssetRegistry.BUILDING_SLOTS)
	_street_prop_pool = AssetRegistry.scan_models("res://assets/props/street", AssetRegistry.STREET_PROP_SLOTS)
	_nature_prop_pool = AssetRegistry.scan_models("res://assets/props/nature", AssetRegistry.NATURE_PROP_SLOTS)
	_interior_prop_pool = AssetRegistry.scan_models("res://assets/props/interior")

	var elements: Array = data.get("elements", [])
	if elements.is_empty():
		push_warning("[OSM] İndirilen veride hiç öğe bulunamadı.")
		return

	var walls_modern_st := SurfaceTool.new()
	walls_modern_st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var walls_plaster_st := SurfaceTool.new()
	walls_plaster_st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var walls_brick_st := SurfaceTool.new()
	walls_brick_st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var wall_sts: Array[SurfaceTool] = [walls_modern_st, walls_plaster_st, walls_brick_st]

	var roofs_st := SurfaceTool.new()
	roofs_st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var shopfronts_st := SurfaceTool.new()
	shopfronts_st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var shop_glass_st := SurfaceTool.new()
	shop_glass_st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var balcony_st := SurfaceTool.new()
	balcony_st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var main_roads_st := SurfaceTool.new()
	main_roads_st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var minor_roads_st := SurfaceTool.new()
	minor_roads_st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var footways_st := SurfaceTool.new()
	footways_st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var tram_ballast_st := SurfaceTool.new()
	tram_ballast_st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var tram_rails_st := SurfaceTool.new()
	tram_rails_st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var water_st := SurfaceTool.new()
	water_st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var parks_st := SurfaceTool.new()
	parks_st.begin(Mesh.PRIMITIVE_TRIANGLES)

	# 2D harita, ağaç, korkuluk, lamba ve bank yerleşimi için toplanan veriler
	var map_buildings: Array[PackedVector2Array] = []
	var map_parks: Array[PackedVector2Array] = []
	var map_main_roads: Array[PackedVector2Array] = []
	var map_minor_roads: Array[PackedVector2Array] = []
	var map_footways: Array[PackedVector2Array] = []
	var map_trams: Array[PackedVector2Array] = []
	var map_water_polys: Array[PackedVector2Array] = []
	var map_water_lines: Array[Dictionary] = []

	var building_polys_all: Array[PackedVector2Array] = []
	var building_aabbs: Array[Rect2] = []
	var named_buildings: Array[Dictionary] = [] # {name, center, height}
	var blocked_segments: Array[Dictionary] = [] # {a, b, half_w}
	var all_crossing_candidates: Array[Dictionary] = [] # {a, b, half_w, is_bridge, is_footway}
	var tree_road_lines: Array[Dictionary] = [] # {pts, width}

	var building_count := 0
	var main_road_count := 0
	var minor_road_count := 0
	var footway_count := 0
	var tram_count := 0
	var water_count := 0
	var park_count := 0

	for element in elements:
		if typeof(element) != TYPE_DICTIONARY:
			continue

		var el_type := str(element.get("type", ""))
		var tags: Dictionary = element.get("tags", {})
		var el_id: int = int(element.get("id", 0))

		# Geniş su alanları (relation["natural"="water"] / relation["waterway"="riverbank"])
		if el_type == "relation":
			var is_water_rel := (
				str(tags.get("natural", "")) == "water"
				or str(tags.get("waterway", "")) == "riverbank"
			)
			if is_water_rel:
				var members: Array = element.get("members", [])
				var outer_rings := _extract_relation_outer_rings(members)
				for ring in outer_rings:
					var water_y := Y_WATER + float(absi(el_id) % 4) * 0.0005
					if _add_water_polygon(water_st, ring, water_y, Color.WHITE):
						water_count += 1
						_water_polys.append(ring)
						_water_aabbs.append(_compute_poly_rect(ring))
						if _poly_intersects_bounds(ring):
							map_water_polys.append(ring)
			continue

		if el_type != "way":
			continue

		var geom: Array = element.get("geometry", [])
		if geom.size() < 2:
			continue

		var pts := _extract_points(geom)
		if pts.size() < 2:
			continue

		var is_water_area := (
			str(tags.get("natural", "")) == "water"
			or str(tags.get("waterway", "")) == "riverbank"
		)
		var is_bridge := tags.has("bridge") and str(tags.get("bridge", "no")) != "no"

		if tags.has("building"):
			var cleaned_poly := _add_building(wall_sts, roofs_st, shopfronts_st, shop_glass_st, balcony_st, pts, tags, el_id)
			if cleaned_poly.size() >= 3:
				building_count += 1
				building_polys_all.append(cleaned_poly)
				building_aabbs.append(_compute_poly_rect(cleaned_poly))
				if _poly_intersects_bounds(cleaned_poly):
					map_buildings.append(cleaned_poly)
				var b_name := str(tags.get("name", "")).strip_edges()
				if not b_name.is_empty():
					var bc := Vector2.ZERO
					for bp in cleaned_poly:
						bc += bp
					bc /= float(cleaned_poly.size())
					named_buildings.append({
						"name": b_name,
						"center": bc,
						"height": _get_building_height(tags, el_id),
					})
		elif is_water_area:
			var water_y := Y_WATER + float(absi(el_id) % 5) * 0.0005
			if _add_water_polygon(water_st, pts, water_y, Color.WHITE):
				water_count += 1
				var cleaned_water := _clean_polygon(pts)
				if cleaned_water.size() >= 3:
					_water_polys.append(cleaned_water)
					_water_aabbs.append(_compute_poly_rect(cleaned_water))
					if _poly_intersects_bounds(cleaned_water):
						map_water_polys.append(cleaned_water)
			else:
				for run in _clip_polyline_to_extent(pts):
					_add_ribbon(water_st, run, 16.0, water_y, Color.WHITE, 10.0)
					_append_blocked_segments(blocked_segments, run, 9.5)
					_append_blocked_segments(_water_segments, run, 8.0)
					map_water_lines.append({"pts": run, "width": 16.0})
					water_count += 1
		elif tags.has("waterway"):
			var ww_type := str(tags.get("waterway", ""))
			var ww_name := str(tags.get("name", ""))
			var water_width := _get_waterway_width(ww_type, ww_name)
			var water_y := Y_WATER + 0.002 + float(absi(el_id) % 5) * 0.0005
			for run in _clip_polyline_to_extent(pts):
				_add_ribbon(water_st, run, water_width, water_y, Color.WHITE, 10.0)
				_append_blocked_segments(blocked_segments, run, water_width * 0.5 + 1.5)
				_append_blocked_segments(_water_segments, run, water_width * 0.5 - 0.5)
				map_water_lines.append({"pts": run, "width": water_width})
				if ww_type == "river" or ww_name.to_lower().contains("porsuk"):
					for p in run:
						if _point_in_bounds(p, 20.0):
							_porsuk_centerline.append(p)
				water_count += 1
		elif str(tags.get("railway", "")) == "tram":
			var tram_boost := 0.025 if is_bridge else 0.0
			for run in _clip_polyline_to_extent(pts):
				_add_tram_track(tram_ballast_st, tram_rails_st, run, el_id, tram_boost)
				_append_blocked_segments(blocked_segments, run, 2.2)
				for i in range(run.size() - 1):
					all_crossing_candidates.append({
						"a": run[i],
						"b": run[i + 1],
						"half_w": 2.4,
						"is_bridge": is_bridge,
						"is_footway": false,
					})
				map_trams.append(run)
				tram_count += 1
		elif tags.has("highway"):
			var highway_type := str(tags.get("highway", ""))
			var road_width := _get_highway_width(highway_type)
			var road_y := _get_highway_y(highway_type, el_id) + (0.025 if is_bridge else 0.0)
			var street_name := str(tags.get("name", "")).strip_edges()
			for run in _clip_polyline_to_extent(pts):
				_append_blocked_segments(blocked_segments, run, road_width * 0.5 + 1.0)
				for i in range(run.size() - 1):
					var p0 := run[i]
					var p1 := run[i + 1]
					all_crossing_candidates.append({
						"a": p0,
						"b": p1,
						"half_w": road_width * 0.5 + 1.4,
						"is_bridge": is_bridge,
						"is_footway": _is_footway_type(highway_type),
					})
					if not street_name.is_empty():
						_named_streets.append({
							"name": street_name,
							"a": p0,
							"b": p1,
							"min_x": minf(p0.x, p1.x),
							"max_x": maxf(p0.x, p1.x),
							"min_z": minf(p0.y, p1.y),
							"max_z": maxf(p0.y, p1.y),
						})
				if _is_footway_type(highway_type):
					_add_ribbon(footways_st, run, road_width, road_y, _get_footway_tint(highway_type), 4.0)
					map_footways.append(run)
					if highway_type in ["pedestrian", "living_street"]:
						tree_road_lines.append({"pts": run, "width": road_width})
					footway_count += 1
				elif _is_main_road_type(highway_type):
					_add_ribbon(main_roads_st, run, road_width, road_y, Color.WHITE, 8.0)
					map_main_roads.append(run)
					tree_road_lines.append({"pts": run, "width": road_width})
					main_road_count += 1
				else:
					_add_ribbon(minor_roads_st, run, road_width, road_y, Color.WHITE, 7.0)
					map_minor_roads.append(run)
					if highway_type in ["residential", "unclassified"]:
						tree_road_lines.append({"pts": run, "width": road_width})
					minor_road_count += 1
		elif str(tags.get("leisure", "")) == "park":
			var cleaned_park := _add_flat_polygon(parks_st, pts, Y_PARK, Color(0.28, 0.44, 0.24), 12.0)
			if cleaned_park.size() >= 3:
				park_count += 1
				map_parks.append(cleaned_park)

	# Köprü ve su geçiş koridorlarını tespit et (köprüler + su üstünden geçen yol/yaya yolları)
	for cand in all_crossing_candidates:
		var is_b: bool = bool(cand["is_bridge"])
		var a: Vector2 = cand["a"]
		var b: Vector2 = cand["b"]
		var mid := (a + b) * 0.5
		if is_b or _raw_point_in_water(mid) or _raw_point_in_water(a) or _raw_point_in_water(b):
			_bridge_segments.append({
				"a": a,
				"b": b,
				"half_w": float(cand["half_w"]),
				"is_footway": bool(cand.get("is_footway", false)),
			})

	if park_count > 0:
		var park_mat := _make_standard_material(_ground_tex, 0.98, 0.0, true, 0.03)
		_commit_layer("Parklar", parks_st, park_mat, false)

	if building_count > 0:
		var style_specs := [
			{"name": "BinalarModern", "st": walls_modern_st, "tex": _wall_tex_modern, "rough": 0.42, "metal": 0.22, "spec": 0.42},
			{"name": "BinalarSiva", "st": walls_plaster_st, "tex": _wall_tex_plaster, "rough": 0.88, "metal": 0.0, "spec": 0.12},
			{"name": "BinalarTugla", "st": walls_brick_st, "tex": _wall_tex_brick, "rough": 0.92, "metal": 0.0, "spec": 0.10},
		]
		for sp in style_specs:
			var wmat := _make_standard_material(sp["tex"], float(sp["rough"]), float(sp["metal"]), true, float(sp["spec"]))
			wmat.emission_texture = _wall_emission_tex
			wmat.emission = Color(1.0, 0.78, 0.42)
			wmat.emission_operator = BaseMaterial3D.EMISSION_OP_MULTIPLY
			wmat.emission_enabled = _golden_hour_enabled
			wmat.emission_energy_multiplier = 1.35 if _golden_hour_enabled else 0.0
			_wall_mats.append(wmat)
			var wall_mesh_inst := _commit_layer(str(sp["name"]), sp["st"], wmat, true)
			if generate_building_collision and wall_mesh_inst != null:
				wall_mesh_inst.create_trimesh_collision()

		var roof_mat := _make_standard_material(_roof_tex, 0.90, 0.0, true, 0.08)
		_commit_layer("BinalarCati", roofs_st, roof_mat, true)

		var shop_mat := _make_standard_material(null, 0.72, 0.12, true, 0.25)
		_commit_layer("DukkanVitrinleri", shopfronts_st, shop_mat, false)

		var sg_mat := _make_standard_material(null, 0.18, 0.35, true, 0.55)
		sg_mat.emission = Color(1.0, 0.78, 0.40)
		sg_mat.emission_enabled = _golden_hour_enabled
		sg_mat.emission_energy_multiplier = 1.4 if _golden_hour_enabled else 0.0
		_shop_glass_mat = sg_mat
		_commit_layer("DukkanCamVitrinleri", shop_glass_st, sg_mat, false)

		var balc_mat := _make_standard_material(null, 0.80, 0.14, true, 0.15)
		_commit_layer("ApartmanBalkonKlima", balcony_st, balc_mat, false)

	if main_road_count > 0:
		var main_road_mat := _make_standard_material(_main_road_tex, 0.98, 0.0, true, 0.05)
		main_road_mat.albedo_color = Color(0.84, 0.84, 0.84)
		_road_mats.append(main_road_mat)
		_commit_layer("AnaYollar", main_roads_st, main_road_mat, false)

	if minor_road_count > 0:
		var minor_road_mat := _make_standard_material(_minor_road_tex, 0.98, 0.0, true, 0.05)
		minor_road_mat.albedo_color = Color(0.86, 0.86, 0.86)
		_road_mats.append(minor_road_mat)
		_commit_layer("AraYollar", minor_roads_st, minor_road_mat, false)

	if footway_count > 0:
		var footway_mat := _make_standard_material(_sidewalk_tex, 0.96, 0.0, true, 0.05)
		_road_mats.append(footway_mat)
		_commit_layer("YayaYollari", footways_st, footway_mat, false)

	if tram_count > 0:
		var ballast_mat := _make_standard_material(null, 0.97, 0.0, true, 0.05)
		_commit_layer("TramvayTabani", tram_ballast_st, ballast_mat, false)

		var rail_mat := _make_standard_material(null, 0.36, 0.65, true, 0.5)
		_commit_layer("TramvayRaylari", tram_rails_st, rail_mat, false)

	if water_count > 0:
		_water_shader_mat = _create_water_shader_material()
		_commit_layer("SuKanallari", water_st, _water_shader_mat, false)

	# Porsuk etiketi konumu (harita sınırları içindeki Porsuk orta noktası)
	var porsuk_label_pos := Vector2.ZERO
	var has_porsuk := false
	if _porsuk_centerline.size() > 0:
		var best_pt := _porsuk_centerline[int(_porsuk_centerline.size() * 0.5)]
		var best_x_dist := INF
		for p in _porsuk_centerline:
			var dx := absf(p.x)
			if dx < best_x_dist:
				best_x_dist = dx
				best_pt = p
		porsuk_label_pos = best_pt
		has_porsuk = true
	elif map_water_polys.size() > 0:
		var acc := Vector2.ZERO
		var first_poly := map_water_polys[0]
		for p in first_poly:
			acc += p
		porsuk_label_pos = acc / float(first_poly.size())
		has_porsuk = true

	# Etkileşimli banklar (başlangıç yakını + Porsuk kenarı)
	var bench_positions := _spawn_interactive_benches(
		building_polys_all, building_aabbs,
		_water_polys, _water_aabbs,
		blocked_segments,
		_porsuk_centerline
	)

	# Porsuk kıyısı korkulukları, renkli köprüler, çift fenerli nostaljik lambalar ve OSM hizalı sokak mobilyaları
	var railing_count := _spawn_waterfront_railings(building_polys_all, building_aabbs)
	var bridge_arch_count := _spawn_porsuk_bridges()
	var lamp_count := _spawn_street_lamps(
		tree_road_lines,
		building_polys_all, building_aabbs,
		blocked_segments,
		bench_positions
	)
	_spawn_street_furniture_multimesh(
		tree_road_lines,
		building_polys_all, building_aabbs,
		blocked_segments,
		bench_positions
	)

	# Hareketli Estram tramvayları ve Porsuk'ta Esbot / Gondol
	var tram_mover_count := _spawn_estram_trams(map_trams)
	var boat_count := _spawn_porsuk_boats()

	# İkonik Eskişehir mekân tabelaları ve Adalar/Doktorlar kafe & çiğbörekçi tenteleri
	var map_landmarks := _spawn_landmarks_and_cafes(
		named_buildings,
		building_polys_all, building_aabbs,
		blocked_segments,
		bench_positions
	)

	# Stilize performans dostu MultiMesh ağaçlar (parklar + Porsuk kıyısı + yol kenarları)
	var tree_count := _spawn_stylized_trees(
		map_parks,
		tree_road_lines,
		_porsuk_centerline,
		building_polys_all, building_aabbs,
		_water_polys, _water_aabbs,
		blocked_segments,
		bench_positions
	)

	_map_data = {
		"bounds_min": _bounds_min,
		"bounds_max": _bounds_max,
		"buildings": map_buildings,
		"parks": map_parks,
		"main_roads": map_main_roads,
		"minor_roads": map_minor_roads,
		"footways": map_footways,
		"trams": map_trams,
		"water_polys": map_water_polys,
		"water_lines": map_water_lines,
		"has_porsuk": has_porsuk,
		"porsuk_label_pos": porsuk_label_pos,
		"porsuk_centerline": _porsuk_centerline,
		"benches": bench_positions,
		"landmarks": map_landmarks,
	}
	city_data_ready.emit(_map_data)

	print(
		"[OSM] Eskişehir 3D prototipi hazır! "
		+ "Bina: %d | Yol: %d | Su: %d | Köprü: %d (%d kemer) | Ağaç: %d | Korkuluk: %d | Lamba: %d | Estram: %d | Tekne: %d | Bank: %d | Cadde: %d"
		% [building_count, main_road_count + minor_road_count + footway_count, water_count, _bridge_segments.size(), bridge_arch_count, tree_count, railing_count, lamp_count, tram_mover_count, boat_count, bench_positions.size(), _named_streets.size()]
	)


func _raw_point_in_water(pos_xz: Vector2) -> bool:
	for i in range(_water_aabbs.size()):
		if _water_aabbs[i].has_point(pos_xz):
			if Geometry2D.is_point_in_polygon(pos_xz, _water_polys[i]):
				return true
	for wseg in _water_segments:
		var a: Vector2 = wseg["a"]
		var b: Vector2 = wseg["b"]
		var hw: float = float(wseg["half_w"])
		if pos_xz.x < minf(a.x, b.x) - hw or pos_xz.x > maxf(a.x, b.x) + hw:
			continue
		if pos_xz.y < minf(a.y, b.y) - hw or pos_xz.y > maxf(a.y, b.y) + hw:
			continue
		if _point_to_segment_dist_sq(pos_xz, a, b) <= hw * hw:
			return true
	return false


func _make_standard_material(
	tex: Texture2D,
	roughness_val: float,
	metallic_val: float,
	use_vertex_color: bool,
	specular_val: float = 0.25
) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_texture = tex
	mat.vertex_color_use_as_albedo = use_vertex_color
	mat.roughness = roughness_val
	mat.metallic = metallic_val
	mat.metallic_specular = specular_val
	mat.cull_mode = BaseMaterial3D.CULL_BACK
	mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_OPAQUE_ONLY
	mat.no_depth_test = false
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	return mat


func _apply_ground_material() -> void:
	var ground_mesh := get_node_or_null("../Ground/MeshInstance3D") as MeshInstance3D
	if ground_mesh == null:
		return
	var ground_mat := _make_standard_material(_ground_tex, 0.99, 0.0, false, 0.03)
	ground_mat.uv1_scale = Vector3(80.0, 80.0, 1.0)
	ground_mesh.material_override = ground_mat


func _commit_layer(layer_name: String, st: SurfaceTool, material: Material, cast_shadows: bool) -> MeshInstance3D:
	st.generate_normals()
	var array_mesh := st.commit()
	if array_mesh == null or array_mesh.get_surface_count() == 0:
		return null

	var mesh_instance := MeshInstance3D.new()
	mesh_instance.name = layer_name
	mesh_instance.mesh = array_mesh
	mesh_instance.material_override = material
	mesh_instance.cast_shadow = (
		GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		if cast_shadows
		else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	)
	add_child(mesh_instance)
	return mesh_instance


func _clean_polygon(raw_pts: PackedVector2Array) -> PackedVector2Array:
	var poly := PackedVector2Array()
	for p in raw_pts:
		if poly.is_empty() or not poly[poly.size() - 1].is_equal_approx(p):
			poly.append(p)
	if poly.size() >= 2 and poly[0].is_equal_approx(poly[poly.size() - 1]):
		poly.remove_at(poly.size() - 1)
	if poly.size() < 3:
		return PackedVector2Array()

	var signed_area := 0.0
	for i in range(poly.size()):
		var p0 := poly[i]
		var p1 := poly[(i + 1) % poly.size()]
		signed_area += p0.x * p1.y - p1.x * p0.y
	if absf(signed_area) < 1.0:
		return PackedVector2Array()
	if signed_area < 0.0:
		poly.reverse()
	return poly


func _is_commercial_district(centroid: Vector2) -> bool:
	var espark_c := _latlon_to_xz(39.7824, 30.5104)
	var doktorlar_c := _latlon_to_xz(39.7793, 30.5122)
	var adalar_c := _latlon_to_xz(39.7768, 30.5112)
	return (
		centroid.distance_squared_to(espark_c) < 115.0 * 115.0
		or centroid.distance_squared_to(doktorlar_c) < 115.0 * 115.0
		or centroid.distance_squared_to(adalar_c) < 105.0 * 105.0
	)


func _append_colored_box(st: SurfaceTool, center: Vector3, box_size: Vector3, yaw: float, col: Color) -> void:
	var xform := Transform3D(Basis(Vector3.UP, yaw), center)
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
		st.set_color(col)
		st.add_vertex(f[0])
		st.set_color(col)
		st.add_vertex(f[1])
		st.set_color(col)
		st.add_vertex(f[2])
		st.set_color(col)
		st.add_vertex(f[0])
		st.set_color(col)
		st.add_vertex(f[2])
		st.set_color(col)
		st.add_vertex(f[3])


func _add_building(
	wall_sts: Array[SurfaceTool],
	roofs_st: SurfaceTool,
	shopfronts_st: SurfaceTool,
	shop_glass_st: SurfaceTool,
	balcony_st: SurfaceTool,
	raw_pts: PackedVector2Array,
	tags: Dictionary,
	way_id: int
) -> PackedVector2Array:
	var poly := _clean_polygon(raw_pts)
	if poly.size() < 3:
		return PackedVector2Array()

	var centroid := Vector2.ZERO
	for p in poly:
		centroid += p
	centroid /= float(poly.size())

	var h_id := _hash_way_id(way_id)
	var height := _get_building_height(tags, way_id)
	var is_commercial := _is_commercial_district(centroid)

	# Semt karakterine göre Eskişehir mimari stili:
	# - Doktorlar/Adalar/Espark: modern geniş camlı cephe + zemin vitrin
	# - Bağlar/Çarşı/Ara sokaklar: balkonlu Türk apartmanı (sıva / tuğla) + klima detayı
	var style_idx := 1
	if is_commercial:
		if height >= 12.5 or (h_id % 3 == 0):
			style_idx = 0 # Modern cam/beton
		elif h_id % 3 == 1:
			style_idx = 1 # Sıcak sıvalı şehir apartmanı
		else:
			style_idx = 2 # Dükkanlı tuğla cephe
	else:
		if height >= 18.0:
			style_idx = 0
		elif h_id % 3 != 2:
			style_idx = 1 # Balkonlu Türk apartmanı (sıva)
		else:
			style_idx = 2 # Geleneksel tuğla / taş apartman

	var walls_st: SurfaceTool = wall_sts[style_idx]
	var is_modern_style := (style_idx == 0)
	var wall_color := _get_building_wall_tint(way_id)
	var wall_bottom_color := Color(wall_color.r * 0.75, wall_color.g * 0.75, wall_color.b * 0.75, 1.0)
	var roof_color := Color(0.38, 0.40, 0.43) if is_modern_style else _get_building_roof_tint(way_id)
	var trim_color := roof_color.darkened(0.18)

	# Duvar dokusu ölçeği: 8.0 m genişlik (4 pencere sütunu) x 6.4 m yükseklik (2 kat)
	var tile_w := 8.0
	var tile_h := 6.4
	var v_bottom := height / tile_h
	var parapet_h := 0.44 if is_modern_style else 0.36
	var has_shopfront := (is_commercial or (h_id % 3 == 0)) and height >= 6.0
	var has_balconies := (not is_modern_style) and height >= 6.4 and ((not is_commercial) or (h_id % 2 == 0))
	var shop_palette := [
		Color(0.68, 0.18, 0.20), # Kafe bordosu
		Color(0.12, 0.50, 0.52), # Eskişehir turkuazı
		Color(0.84, 0.62, 0.18), # Hardal / pastane
		Color(0.16, 0.26, 0.44), # Lacivert mağaza
		Color(0.24, 0.48, 0.30), # Yeşil market/kafe
	]
	var awning_col: Color = shop_palette[(h_id >> 3) % shop_palette.size()]
	var slab_col := wall_color.darkened(0.10)
	var rail_col := Color(0.18, 0.20, 0.22)
	var ac_col := Color(0.86, 0.87, 0.85)
	var shop_glass_col := Color(0.22, 0.28, 0.34)

	for i in range(poly.size()):
		var p0 := poly[i]
		var p1 := poly[(i + 1) % poly.size()]
		var edge_len := p0.distance_to(p1)
		if edge_len < 0.05:
			continue

		var u_end := edge_len / tile_w
		var b0 := Vector3(p0.x, 0.0, p0.y)
		var b1 := Vector3(p1.x, 0.0, p1.y)
		var t0 := Vector3(p0.x, height, p0.y)
		var t1 := Vector3(p1.x, height, p1.y)

		var uv_b0 := Vector2(0.0, v_bottom)
		var uv_b1 := Vector2(u_end, v_bottom)
		var uv_t0 := Vector2(0.0, 0.0)
		var uv_t1 := Vector2(u_end, 0.0)

		# Zeminle buluşan alt kenarda %25 fake ambient occlusion koyulaşması
		_add_triangle_uv_vc(walls_st, b0, b1, t1, uv_b0, uv_b1, uv_t1, wall_bottom_color, wall_bottom_color, wall_color)
		_add_triangle_uv_vc(walls_st, b0, t1, t0, uv_b0, uv_t1, uv_t0, wall_bottom_color, wall_color, wall_color)

		var edge_dir := (p1 - p0) / edge_len
		var out_n := Vector2(edge_dir.y, -edge_dir.x)
		if out_n.dot((p0 + p1) * 0.5 - centroid) < 0.0:
			out_n = -out_n
		var edge_yaw := atan2(-edge_dir.y, edge_dir.x)

		# Zemin kat vitrin camı (gece sıcak yanar) + renkli tente çıkıntısı
		if has_shopfront and i < 2 and edge_len >= 5.5 and edge_len <= 32.0:
			var s0 := p0 + edge_dir * 0.65
			var s1 := p1 - edge_dir * 0.65
			var out_off := out_n * 0.95
			var a0 := Vector3(s0.x, 3.15, s0.y)
			var a1 := Vector3(s1.x, 3.15, s1.y)
			var a2 := Vector3(s1.x + out_off.x, 2.75, s1.y + out_off.y)
			var a3 := Vector3(s0.x + out_off.x, 2.75, s0.y + out_off.y)
			_add_upward_triangle_uv(shopfronts_st, a0, a1, a2, Vector2.ZERO, Vector2.RIGHT, Vector2.ONE, awning_col)
			_add_upward_triangle_uv(shopfronts_st, a0, a2, a3, Vector2.ZERO, Vector2.ONE, Vector2.DOWN, awning_col)
			# Gece sıcak parlayan zemin kat vitrin camı
			var g_off := out_n * 0.06
			var gb0 := Vector3(s0.x + g_off.x, 0.35, s0.y + g_off.y)
			var gb1 := Vector3(s1.x + g_off.x, 0.35, s1.y + g_off.y)
			var gt1 := Vector3(s1.x + g_off.x, 2.72, s1.y + g_off.y)
			var gt0 := Vector3(s0.x + g_off.x, 2.72, s0.y + g_off.y)
			_add_triangle_uv(shop_glass_st, gb0, gb1, gt1, Vector2.ZERO, Vector2.RIGHT, Vector2.ONE, shop_glass_col)
			_add_triangle_uv(shop_glass_st, gb0, gt1, gt0, Vector2.ZERO, Vector2.ONE, Vector2.DOWN, shop_glass_col)

		# Bağlar / Çarşı / Apartman çıkma balkonları, ince demir korkuluk ve dış cephe klima ünitesi
		if has_balconies and i == 0 and edge_len >= 6.5 and edge_len <= 24.0:
			var floors := mini(int(height / 3.2) - 1, 3)
			var balc_w := clampf(edge_len * 0.34, 2.4, 4.2)
			var mid2 := (p0 + p1) * 0.5
			var balc_out := mid2 + out_n * 0.44
			for fl in range(floors):
				var fy := 3.25 + float(fl) * 3.2
				if fy + 1.2 >= height:
					break
				# Balkon beton tabanı
				_append_colored_box(balcony_st, Vector3(balc_out.x, fy, balc_out.y), Vector3(balc_w, 0.14, 0.88), edge_yaw, slab_col)
				# İnce demir ön korkuluk bandı ve üst küpeşte
				var rail_p := mid2 + out_n * 0.84
				_append_colored_box(balcony_st, Vector3(rail_p.x, fy + 0.92, rail_p.y), Vector3(balc_w, 0.06, 0.06), edge_yaw, rail_col)
				_append_colored_box(balcony_st, Vector3(rail_p.x, fy + 0.48, rail_p.y), Vector3(balc_w - 0.12, 0.72, 0.04), edge_yaw, rail_col.lightened(0.08))
				# Klima dış ünitesi (ilk veya ikinci katta)
				if fl == 0 and (h_id % 2 == 0):
					var ac_p := mid2 + edge_dir * (balc_w * 0.5 + 0.55) + out_n * 0.20
					_append_colored_box(balcony_st, Vector3(ac_p.x, fy + 0.55, ac_p.y), Vector3(0.68, 0.46, 0.26), edge_yaw, ac_col)

		# Çatı saçak / çerçeve bandı
		var r0 := Vector3(p0.x, height + parapet_h, p0.y)
		var r1 := Vector3(p1.x, height + parapet_h, p1.y)
		var u_roof := edge_len / 5.0
		_add_triangle_uv(roofs_st, t0, t1, r1, Vector2(0.0, 0.2), Vector2(u_roof, 0.2), Vector2(u_roof, 0.0), trim_color)
		_add_triangle_uv(roofs_st, t0, r1, r0, Vector2(0.0, 0.2), Vector2(u_roof, 0.0), Vector2(0.0, 0.0), trim_color)

	# Çatı yüzeyi: klasik binalarda eğimli kiremit çatı, modern binalarda düz gri teras + çatı mekanik kutusu
	var can_slope := (not is_modern_style) and poly.size() <= 8 and Geometry2D.is_point_in_polygon(centroid, poly)
	if can_slope:
		var max_r := 0.0
		for p in poly:
			max_r = maxf(max_r, p.distance_to(centroid))
		if max_r < 2.2 or max_r > 28.0:
			can_slope = false

	if can_slope:
		var ridge_h := height + parapet_h + clampf(0.85 + float(_hash_way_id(way_id + 13) % 4) * 0.22, 0.85, 1.55)
		var apex := Vector3(centroid.x, ridge_h, centroid.y)
		var uv_apex := Vector2(centroid.x / 6.0, centroid.y / 6.0)
		for i in range(poly.size()):
			var p0 := poly[i]
			var p1 := poly[(i + 1) % poly.size()]
			var v0 := Vector3(p0.x, height + parapet_h, p0.y)
			var v1 := Vector3(p1.x, height + parapet_h, p1.y)
			var uv0 := Vector2(p0.x / 6.0, p0.y / 6.0)
			var uv1 := Vector2(p1.x / 6.0, p1.y / 6.0)
			_add_upward_triangle_uv(roofs_st, v0, v1, apex, uv0, uv1, uv_apex, roof_color)
		return poly

	var indices := Geometry2D.triangulate_polygon(poly)
	if indices.size() >= 3:
		var tri_count := int(indices.size() / 3.0)
		var roof_y := height + parapet_h
		for t in range(tri_count):
			var p0 := poly[indices[t * 3]]
			var p1 := poly[indices[t * 3 + 1]]
			var p2 := poly[indices[t * 3 + 2]]
			var v0 := Vector3(p0.x, roof_y, p0.y)
			var v1 := Vector3(p1.x, roof_y, p1.y)
			var v2 := Vector3(p2.x, roof_y, p2.y)
			var uv0 := Vector2(p0.x / 6.0, p0.y / 6.0)
			var uv1 := Vector2(p1.x / 6.0, p1.y / 6.0)
			var uv2 := Vector2(p2.x / 6.0, p2.y / 6.0)
			_add_upward_triangle_uv(roofs_st, v0, v1, v2, uv0, uv1, uv2, roof_color)
		return poly

	return PackedVector2Array()


func _add_water_polygon(water_st: SurfaceTool, raw_pts: PackedVector2Array, y_pos: float, color: Color) -> bool:
	var poly := _clean_polygon(raw_pts)
	if poly.size() < 3:
		return false

	var indices := Geometry2D.triangulate_polygon(poly)
	if indices.size() < 3:
		return false

	var tri_count := int(indices.size() / 3.0)
	for t in range(tri_count):
		var p0 := poly[indices[t * 3]]
		var p1 := poly[indices[t * 3 + 1]]
		var p2 := poly[indices[t * 3 + 2]]
		var v0 := Vector3(p0.x, y_pos, p0.y)
		var v1 := Vector3(p1.x, y_pos, p1.y)
		var v2 := Vector3(p2.x, y_pos, p2.y)
		var uv0 := Vector2(p0.x / 14.0, p0.y / 14.0)
		var uv1 := Vector2(p1.x / 14.0, p1.y / 14.0)
		var uv2 := Vector2(p2.x / 14.0, p2.y / 14.0)
		_add_upward_triangle_uv(water_st, v0, v1, v2, uv0, uv1, uv2, color)
	return true


func _add_flat_polygon(st: SurfaceTool, raw_pts: PackedVector2Array, y_pos: float, color: Color, uv_scale: float) -> PackedVector2Array:
	var poly := _clean_polygon(raw_pts)
	if poly.size() < 3:
		return PackedVector2Array()
	var indices := Geometry2D.triangulate_polygon(poly)
	if indices.size() < 3:
		return PackedVector2Array()
	var tri_count := int(indices.size() / 3.0)
	for t in range(tri_count):
		var p0 := poly[indices[t * 3]]
		var p1 := poly[indices[t * 3 + 1]]
		var p2 := poly[indices[t * 3 + 2]]
		_add_upward_triangle_uv(
			st,
			Vector3(p0.x, y_pos, p0.y),
			Vector3(p1.x, y_pos, p1.y),
			Vector3(p2.x, y_pos, p2.y),
			Vector2(p0.x / uv_scale, p0.y / uv_scale),
			Vector2(p1.x / uv_scale, p1.y / uv_scale),
			Vector2(p2.x / uv_scale, p2.y / uv_scale),
			color
		)
	return poly


func _extract_relation_outer_rings(members: Array) -> Array[PackedVector2Array]:
	var rings: Array[PackedVector2Array] = []
	var open_chains: Array[PackedVector2Array] = []

	for m in members:
		if typeof(m) != TYPE_DICTIONARY:
			continue
		var role := str(m.get("role", ""))
		if role != "outer" and role != "":
			continue
		var geom: Array = m.get("geometry", [])
		if geom.size() < 2:
			continue
		var pts := _extract_points(geom)
		if pts.size() < 2:
			continue
		if pts.size() >= 4 and pts[0].distance_to(pts[pts.size() - 1]) < 1.5:
			var cleaned := _clean_polygon(pts)
			if cleaned.size() >= 3:
				rings.append(cleaned)
		else:
			open_chains.append(pts)

	while open_chains.size() > 0:
		var chain := open_chains.pop_back() as PackedVector2Array
		var stitched := true
		while stitched:
			stitched = false
			for i in range(open_chains.size() - 1, -1, -1):
				var other := open_chains[i]
				var c_end := chain[chain.size() - 1]
				if c_end.distance_to(other[0]) < 2.0:
					for k in range(1, other.size()):
						chain.append(other[k])
					open_chains.remove_at(i)
					stitched = true
					break
				elif c_end.distance_to(other[other.size() - 1]) < 2.0:
					for k in range(other.size() - 2, -1, -1):
						chain.append(other[k])
					open_chains.remove_at(i)
					stitched = true
					break
		var cleaned_chain := _clean_polygon(chain)
		if cleaned_chain.size() >= 3:
			rings.append(cleaned_chain)

	return rings


func _add_tram_track(ballast_st: SurfaceTool, rails_st: SurfaceTool, pts: PackedVector2Array, way_id: int, y_boost: float = 0.0) -> void:
	var micro := float(absi(way_id) % 5) * 0.0006 + y_boost
	_add_ribbon(ballast_st, pts, 1.7, Y_TRAM_BALLAST + micro, Color(0.24, 0.24, 0.23), 4.0)
	var left_rail := _offset_polyline(pts, -0.5)
	var right_rail := _offset_polyline(pts, 0.5)
	var rail_color := Color(0.36, 0.37, 0.40)
	_add_ribbon(rails_st, left_rail, 0.14, Y_TRAM_RAIL + micro, rail_color, 4.0)
	_add_ribbon(rails_st, right_rail, 0.14, Y_TRAM_RAIL + micro, rail_color, 4.0)


func _offset_polyline(pts: PackedVector2Array, offset: float) -> PackedVector2Array:
	var result := PackedVector2Array()
	var count := pts.size()
	if count < 2:
		return pts

	for i in range(count):
		var normal := Vector2.ZERO
		if i > 0:
			var d_prev := (pts[i] - pts[i - 1]).normalized()
			normal += Vector2(-d_prev.y, d_prev.x)
		if i < count - 1:
			var d_next := (pts[i + 1] - pts[i]).normalized()
			normal += Vector2(-d_next.y, d_next.x)

		if normal.length_squared() < 0.0001:
			normal = Vector2(1.0, 0.0)
		else:
			normal = normal.normalized()

		result.append(pts[i] + normal * offset)

	return result


func _add_ribbon(st: SurfaceTool, pts: PackedVector2Array, width: float, y_pos: float, color: Color, v_tile_meters: float = 8.0) -> void:
	var count := pts.size()
	if count < 2:
		return

	var half_w := width * 0.5
	var left_pts := PackedVector2Array()
	var right_pts := PackedVector2Array()

	for i in range(count):
		var miter := Vector2.ZERO
		var seg_dir := Vector2.ZERO

		if i == 0:
			seg_dir = (pts[1] - pts[0]).normalized()
			miter = Vector2(-seg_dir.y, seg_dir.x) * half_w
		elif i == count - 1:
			seg_dir = (pts[i] - pts[i - 1]).normalized()
			miter = Vector2(-seg_dir.y, seg_dir.x) * half_w
		else:
			var d0 := (pts[i] - pts[i - 1]).normalized()
			var d1 := (pts[i + 1] - pts[i]).normalized()
			var n0 := Vector2(-d0.y, d0.x)
			var n1 := Vector2(-d1.y, d1.x)
			var avg := n0 + n1
			if avg.length_squared() < 0.001:
				miter = n0 * half_w
			else:
				avg = avg.normalized()
				var denom := maxf(avg.dot(n0), 0.35)
				var miter_len := minf(half_w / denom, half_w * 2.2)
				miter = avg * miter_len

		left_pts.append(pts[i] - miter)
		right_pts.append(pts[i] + miter)

	var dist := 0.0
	for i in range(count - 1):
		var seg_len := pts[i].distance_to(pts[i + 1])
		var v0 := dist / v_tile_meters
		dist += seg_len
		var v1 := dist / v_tile_meters

		var l0 := Vector3(left_pts[i].x, y_pos, left_pts[i].y)
		var r0 := Vector3(right_pts[i].x, y_pos, right_pts[i].y)
		var r1 := Vector3(right_pts[i + 1].x, y_pos, right_pts[i + 1].y)
		var l1 := Vector3(left_pts[i + 1].x, y_pos, left_pts[i + 1].y)

		var uv_l0 := Vector2(0.0, v0)
		var uv_r0 := Vector2(1.0, v0)
		var uv_r1 := Vector2(1.0, v1)
		var uv_l1 := Vector2(0.0, v1)

		_add_upward_triangle_uv(st, l0, r0, r1, uv_l0, uv_r0, uv_r1, color)
		_add_upward_triangle_uv(st, l0, r1, l1, uv_l0, uv_r1, uv_l1, color)


func _add_triangle_uv(
	st: SurfaceTool,
	v0: Vector3, v1: Vector3, v2: Vector3,
	uv0: Vector2, uv1: Vector2, uv2: Vector2,
	color: Color
) -> void:
	st.set_color(color)
	st.set_uv(uv0)
	st.add_vertex(v0)
	st.set_color(color)
	st.set_uv(uv1)
	st.add_vertex(v1)
	st.set_color(color)
	st.set_uv(uv2)
	st.add_vertex(v2)


func _add_triangle_uv_vc(
	st: SurfaceTool,
	v0: Vector3, v1: Vector3, v2: Vector3,
	uv0: Vector2, uv1: Vector2, uv2: Vector2,
	c0: Color, c1: Color, c2: Color
) -> void:
	st.set_color(c0)
	st.set_uv(uv0)
	st.add_vertex(v0)
	st.set_color(c1)
	st.set_uv(uv1)
	st.add_vertex(v1)
	st.set_color(c2)
	st.set_uv(uv2)
	st.add_vertex(v2)


func _add_upward_triangle_uv(
	st: SurfaceTool,
	v0: Vector3, v1: Vector3, v2: Vector3,
	uv0: Vector2, uv1: Vector2, uv2: Vector2,
	color: Color
) -> void:
	var n := (v2 - v0).cross(v1 - v0)
	if n.y >= 0.0:
		_add_triangle_uv(st, v0, v1, v2, uv0, uv1, uv2, color)
	else:
		_add_triangle_uv(st, v0, v2, v1, uv0, uv2, uv1, color)


func _hash_way_id(way_id: int) -> int:
	return absi(((way_id * 1103515245) + 12345) ^ (way_id >> 4)) & 0x7fffffff


func _get_building_height(tags: Dictionary, way_id: int) -> float:
	if tags.has("height"):
		var h := str(tags["height"]).to_float()
		if h > 1.5 and h < 180.0:
			return h
	if tags.has("building:levels"):
		var levels := str(tags["building:levels"]).to_float()
		if levels > 0.0 and levels < 50.0:
			return levels * 3.2
	return 6.4 + float(_hash_way_id(way_id) % 5) * 3.2


func _get_building_wall_tint(way_id: int) -> Color:
	var h := _hash_way_id(way_id)
	# Eskişehir dokusuna uygun 6 belirgin mimari cephe tonu
	var palette := [
		Color(0.98, 0.92, 0.78), # 0: Sıcak krem
		Color(0.84, 0.56, 0.44), # 1: Kiremit / terakota
		Color(0.76, 0.78, 0.80), # 2: Açık gri
		Color(0.62, 0.71, 0.78), # 3: Modern camlı mavi-gri
		Color(0.95, 0.86, 0.58), # 4: Pastel sarı
		Color(0.87, 0.78, 0.65), # 5: Doğal kumtaşı beji
	]
	var base: Color = palette[h % palette.size()]
	var shade := ((h >> 5) % 9 - 4) * 0.012
	return Color(
		clampf(base.r + shade, 0.42, 1.0),
		clampf(base.g + shade, 0.42, 1.0),
		clampf(base.b + shade, 0.42, 1.0)
	)


func _get_building_roof_tint(way_id: int) -> Color:
	# Sıcak kiremit / kırmızı-terakota çatı tonları
	var h := _hash_way_id(way_id + 97)
	var palette := [
		Color(0.76, 0.36, 0.24), # Canlı kiremit
		Color(0.68, 0.31, 0.21), # Koyu kiremit
		Color(0.80, 0.43, 0.28), # Sıcak terakota
		Color(0.72, 0.34, 0.24), # Anadolu kiremidi
		Color(0.62, 0.30, 0.22), # Yanık tuğla kiremit
	]
	return palette[h % palette.size()]


func _is_footway_type(highway_type: String) -> bool:
	return highway_type in ["footway", "path", "steps", "pedestrian", "cycleway", "living_street"]


func _is_main_road_type(highway_type: String) -> bool:
	return highway_type in ["trunk", "primary", "primary_link", "secondary", "secondary_link", "tertiary", "tertiary_link"]


func _get_highway_y(highway_type: String, way_id: int) -> float:
	var micro := float(absi(way_id) % 7) * 0.0005
	match highway_type:
		"trunk", "primary", "primary_link":
			return Y_ROAD_BASE + 0.012 + micro
		"secondary", "secondary_link":
			return Y_ROAD_BASE + 0.008 + micro
		"tertiary", "tertiary_link":
			return Y_ROAD_BASE + 0.004 + micro
		"residential", "unclassified":
			return Y_ROAD_BASE + micro
		"service":
			return Y_ROAD_BASE - 0.004 + micro
		"pedestrian", "living_street":
			return Y_FOOTWAY_BASE - 0.002 + micro
		"footway", "path", "cycleway", "steps":
			return Y_FOOTWAY_BASE + 0.002 + micro
		_:
			return Y_ROAD_BASE - 0.002 + micro


func _get_highway_width(highway_type: String) -> float:
	match highway_type:
		"trunk", "primary", "primary_link":
			return 11.0
		"secondary", "secondary_link":
			return 9.0
		"tertiary", "tertiary_link":
			return 7.5
		"residential", "unclassified":
			return 6.0
		"pedestrian", "living_street":
			return 4.8
		"service":
			return 4.0
		"footway", "path", "cycleway", "steps":
			return 2.2
		_:
			return 5.0


func _get_footway_tint(highway_type: String) -> Color:
	match highway_type:
		"pedestrian", "living_street":
			return Color(0.95, 0.93, 0.89)
		"cycleway":
			return Color(0.84, 0.78, 0.75)
		_:
			return Color(0.90, 0.89, 0.86)


func _get_waterway_width(waterway_type: String, waterway_name: String = "") -> float:
	if waterway_name.to_lower().contains("porsuk"):
		return 18.0
	match waterway_type:
		"river":
			return 18.0
		"canal":
			return 11.0
		"stream":
			return 4.5
		_:
			return 6.5


# --- Mekânsal Yardımcılar ---

func _compute_poly_rect(poly: PackedVector2Array) -> Rect2:
	if poly.is_empty():
		return Rect2()
	var min_v := poly[0]
	var max_v := poly[0]
	for p in poly:
		min_v.x = minf(min_v.x, p.x)
		min_v.y = minf(min_v.y, p.y)
		max_v.x = maxf(max_v.x, p.x)
		max_v.y = maxf(max_v.y, p.y)
	return Rect2(min_v, max_v - min_v)


func _point_in_bounds(p: Vector2, pad: float = 0.0) -> bool:
	return (
		p.x >= _bounds_min.x - pad
		and p.x <= _bounds_max.x + pad
		and p.y >= _bounds_min.y - pad
		and p.y <= _bounds_max.y + pad
	)


func _poly_intersects_bounds(poly: PackedVector2Array) -> bool:
	var r := _compute_poly_rect(poly)
	var b := Rect2(_bounds_min, _bounds_max - _bounds_min)
	return r.intersects(b)


func _append_blocked_segments(out_list: Array[Dictionary], pts: PackedVector2Array, half_w: float) -> void:
	for i in range(pts.size() - 1):
		out_list.append({"a": pts[i], "b": pts[i + 1], "half_w": half_w})


func _point_to_segment_dist_sq(p: Vector2, a: Vector2, b: Vector2) -> float:
	var ab := b - a
	var len_sq := ab.length_squared()
	if len_sq < 0.0001:
		return p.distance_squared_to(a)
	var t := clampf((p - a).dot(ab) / len_sq, 0.0, 1.0)
	var proj := a + ab * t
	return p.distance_squared_to(proj)


func _is_point_near_bridge(p: Vector2, extra_margin: float = 1.5) -> bool:
	for bseg in _bridge_segments:
		var a: Vector2 = bseg["a"]
		var b: Vector2 = bseg["b"]
		var limit: float = float(bseg["half_w"]) + extra_margin
		if p.x < minf(a.x, b.x) - limit or p.x > maxf(a.x, b.x) + limit:
			continue
		if p.y < minf(a.y, b.y) - limit or p.y > maxf(a.y, b.y) + limit:
			continue
		if _point_to_segment_dist_sq(p, a, b) <= limit * limit:
			return true
	return false


func _is_point_in_buildings(p: Vector2, margin: float, building_polys: Array[PackedVector2Array], building_aabbs: Array[Rect2]) -> bool:
	for i in range(building_aabbs.size()):
		if building_aabbs[i].grow(margin).has_point(p):
			if Geometry2D.is_point_in_polygon(p, building_polys[i]):
				return true
	return false


func _is_point_blocked(
	p: Vector2,
	extra_margin: float,
	building_polys: Array[PackedVector2Array],
	building_aabbs: Array[Rect2],
	water_polys: Array[PackedVector2Array],
	water_aabbs: Array[Rect2],
	blocked_segments: Array[Dictionary]
) -> bool:
	if _is_point_in_buildings(p, extra_margin, building_polys, building_aabbs):
		return true

	for i in range(water_aabbs.size()):
		if water_aabbs[i].grow(extra_margin).has_point(p):
			if Geometry2D.is_point_in_polygon(p, water_polys[i]):
				return true

	for seg in blocked_segments:
		var a: Vector2 = seg["a"]
		var b: Vector2 = seg["b"]
		var limit: float = float(seg["half_w"]) + extra_margin
		var min_x := minf(a.x, b.x) - limit
		var max_x := maxf(a.x, b.x) + limit
		if p.x < min_x or p.x > max_x:
			continue
		var min_y := minf(a.y, b.y) - limit
		var max_y := maxf(a.y, b.y) + limit
		if p.y < min_y or p.y > max_y:
			continue
		if _point_to_segment_dist_sq(p, a, b) < limit * limit:
			return true

	return false


# --- Porsuk Kıyısı Korkulukları (MultiMeshInstance3D) ---

func _append_box_to_st(st: SurfaceTool, center: Vector3, box_size: Vector3) -> void:
	var hx := box_size.x * 0.5
	var hy := box_size.y * 0.5
	var hz := box_size.z * 0.5
	var c := center
	var v000 := Vector3(c.x - hx, c.y - hy, c.z - hz)
	var v100 := Vector3(c.x + hx, c.y - hy, c.z - hz)
	var v110 := Vector3(c.x + hx, c.y + hy, c.z - hz)
	var v010 := Vector3(c.x - hx, c.y + hy, c.z - hz)
	var v001 := Vector3(c.x - hx, c.y - hy, c.z + hz)
	var v101 := Vector3(c.x + hx, c.y - hy, c.z + hz)
	var v111 := Vector3(c.x + hx, c.y + hy, c.z + hz)
	var v011 := Vector3(c.x - hx, c.y + hy, c.z + hz)

	var faces := [
		[v001, v101, v111, v011], # +Z
		[v100, v000, v010, v110], # -Z
		[v101, v100, v110, v111], # +X
		[v000, v001, v011, v010], # -X
		[v011, v111, v110, v010], # +Y
		[v000, v100, v101, v001], # -Y
	]
	for f in faces:
		st.add_vertex(f[0])
		st.add_vertex(f[1])
		st.add_vertex(f[2])
		st.add_vertex(f[0])
		st.add_vertex(f[2])
		st.add_vertex(f[3])


func _create_railing_mesh() -> ArrayMesh:
	var mesh := ArrayMesh.new()

	# Yüzey 0: Sıcak taş kıyı kaidesi
	var stone_st := SurfaceTool.new()
	stone_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	_append_box_to_st(stone_st, Vector3(0.0, 0.10, 0.0), Vector3(3.05, 0.20, 0.24))
	stone_st.generate_normals()
	var stone_mat := StandardMaterial3D.new()
	stone_mat.albedo_color = Color(0.62, 0.59, 0.53)
	stone_mat.roughness = 0.90
	stone_mat.metallic_specular = 0.06
	stone_st.set_material(stone_mat)
	stone_st.commit(mesh)

	# Yüzey 1: Eskişehir imzalı koyu zümrüt yeşili / turkuaz ferforje korkuluk
	var iron_st := SurfaceTool.new()
	iron_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	_append_box_to_st(iron_st, Vector3(-1.45, 0.58, 0.0), Vector3(0.14, 0.96, 0.14))
	_append_box_to_st(iron_st, Vector3(1.45, 0.58, 0.0), Vector3(0.14, 0.96, 0.14))
	_append_box_to_st(iron_st, Vector3(0.0, 0.98, 0.0), Vector3(2.92, 0.07, 0.09))
	_append_box_to_st(iron_st, Vector3(0.0, 0.34, 0.0), Vector3(2.92, 0.05, 0.06))
	for bx: float in [-1.05, -0.70, -0.35, 0.0, 0.35, 0.70, 1.05]:
		_append_box_to_st(iron_st, Vector3(bx, 0.66, 0.0), Vector3(0.045, 0.64, 0.045))
	iron_st.generate_normals()
	var iron_mat := StandardMaterial3D.new()
	iron_mat.albedo_color = Color(0.08, 0.34, 0.31)
	iron_mat.roughness = 0.44
	iron_mat.metallic = 0.45
	iron_st.set_material(iron_mat)
	iron_st.commit(mesh)

	# Yüzey 2: Altın detaylı ferforje başlıklar ve orta motif
	var gold_st := SurfaceTool.new()
	gold_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	_append_box_to_st(gold_st, Vector3(-1.45, 1.12, 0.0), Vector3(0.16, 0.14, 0.16))
	_append_box_to_st(gold_st, Vector3(1.45, 1.12, 0.0), Vector3(0.16, 0.14, 0.16))
	_append_box_to_st(gold_st, Vector3(0.0, 0.66, 0.0), Vector3(0.24, 0.24, 0.07))
	gold_st.generate_normals()
	var gold_mat := StandardMaterial3D.new()
	gold_mat.albedo_color = Color(0.84, 0.68, 0.28)
	gold_mat.roughness = 0.34
	gold_mat.metallic = 0.72
	gold_st.set_material(gold_mat)
	gold_st.commit(mesh)

	return mesh


func _spawn_waterfront_railings(building_polys: Array[PackedVector2Array], building_aabbs: Array[Rect2]) -> int:
	var transforms: Array[Transform3D] = []
	var spacing := 3.1

	for poly in _water_polys:
		if poly.size() < 3:
			continue
		for i in range(poly.size()):
			if transforms.size() >= max_railing_count:
				break
			var p0 := poly[i]
			var p1 := poly[(i + 1) % poly.size()]
			var edge := p1 - p0
			var edge_len := edge.length()
			if edge_len < 2.2:
				continue

			var dir := edge / edge_len
			var yaw := atan2(-dir.y, dir.x)
			var steps := maxi(1, int(floor(edge_len / spacing)))
			for s in range(steps):
				if transforms.size() >= max_railing_count:
					break
				var t := (float(s) + 0.5) / float(steps)
				var pt := p0.lerp(p1, t)
				if not _point_in_bounds(pt, -2.0):
					continue
				if _is_point_near_bridge(pt, 2.0):
					continue
				if _is_point_in_buildings(pt, 0.8, building_polys, building_aabbs):
					continue
				transforms.append(Transform3D(Basis(Vector3.UP, yaw), Vector3(pt.x, 0.02, pt.y)))

	if transforms.is_empty():
		return 0

	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = _create_railing_mesh()
	mm.instance_count = transforms.size()
	for i in range(transforms.size()):
		mm.set_instance_transform(i, transforms[i])

	var mmi := MultiMeshInstance3D.new()
	mmi.name = "KiyiKorkuluklari"
	mmi.multimesh = mm
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mmi)
	return transforms.size()


# --- Sıcak Işıklı Sokak Lambaları (MultiMeshInstance3D, hafif emissive) ---

func _create_street_lamp_mesh() -> Mesh:
	for lamp_slot in ["street_lamp_classic", "street_lamp_modern"]:
		var lp := AssetRegistry.find_model_slot("res://assets/props/street", lamp_slot)
		if not lp.is_empty():
			var ext_m := AssetRegistry.extract_shared_mesh(lp, 4.6)
			if ext_m != null:
				return ext_m
	var mesh := ArrayMesh.new()

	# Yüzey 0: Eskişehir koyu zümrüt yeşili / turkuaz ferforje direk ve çift kol
	var pole_st := SurfaceTool.new()
	pole_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	_append_box_to_st(pole_st, Vector3(0.0, 0.28, 0.0), Vector3(0.36, 0.56, 0.36))
	_append_box_to_st(pole_st, Vector3(0.0, 2.25, 0.0), Vector3(0.12, 3.65, 0.12))
	_append_box_to_st(pole_st, Vector3(0.0, 4.08, 0.0), Vector3(1.24, 0.08, 0.09))
	_append_box_to_st(pole_st, Vector3(-0.58, 4.56, 0.0), Vector3(0.36, 0.08, 0.36))
	_append_box_to_st(pole_st, Vector3(0.58, 4.56, 0.0), Vector3(0.36, 0.08, 0.36))
	pole_st.generate_normals()
	var pole_mat := StandardMaterial3D.new()
	pole_mat.albedo_color = Color(0.07, 0.30, 0.27)
	pole_mat.roughness = 0.44
	pole_mat.metallic = 0.48
	pole_st.set_material(pole_mat)
	pole_st.commit(mesh)

	# Yüzey 1: Altın detaylı bilezikler, tepe alemi ve fener taçları
	var gold_st := SurfaceTool.new()
	gold_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	_append_box_to_st(gold_st, Vector3(0.0, 0.62, 0.0), Vector3(0.24, 0.10, 0.24))
	_append_box_to_st(gold_st, Vector3(0.0, 3.92, 0.0), Vector3(0.20, 0.12, 0.20))
	_append_box_to_st(gold_st, Vector3(0.0, 4.30, 0.0), Vector3(0.14, 0.28, 0.14))
	_append_box_to_st(gold_st, Vector3(-0.58, 4.66, 0.0), Vector3(0.12, 0.12, 0.12))
	_append_box_to_st(gold_st, Vector3(0.58, 4.66, 0.0), Vector3(0.12, 0.12, 0.12))
	gold_st.generate_normals()
	var gold_mat := StandardMaterial3D.new()
	gold_mat.albedo_color = Color(0.85, 0.69, 0.28)
	gold_mat.roughness = 0.32
	gold_mat.metallic = 0.72
	gold_st.set_material(gold_mat)
	gold_st.commit(mesh)

	# Yüzey 2: Çift nostaljik sıcak ışıklı fener fanusu (hafif emissive parıltı)
	var glow_st := SurfaceTool.new()
	glow_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	_append_box_to_st(glow_st, Vector3(-0.58, 4.32, 0.0), Vector3(0.26, 0.38, 0.26))
	_append_box_to_st(glow_st, Vector3(0.58, 4.32, 0.0), Vector3(0.26, 0.38, 0.26))
	glow_st.generate_normals()
	var glow_mat := StandardMaterial3D.new()
	glow_mat.albedo_color = Color(1.0, 0.93, 0.74)
	glow_mat.roughness = 0.25
	glow_mat.emission_enabled = true
	glow_mat.emission = Color(1.0, 0.76, 0.38)
	glow_mat.emission_energy_multiplier = 4.2 if _golden_hour_enabled else 1.4
	_lamp_glow_mat = glow_mat
	glow_st.set_material(glow_mat)
	glow_st.commit(mesh)

	return mesh


func _spawn_street_lamps(
	road_lines: Array[Dictionary],
	building_polys: Array[PackedVector2Array],
	building_aabbs: Array[Rect2],
	blocked_segments: Array[Dictionary],
	bench_positions: Array[Vector2]
) -> int:
	var candidates: Array[Vector2] = []

	# 1) Porsuk kıyısı boyunca (Adalar hattı öncelikli) her ~20 m'de bir lamba
	for poly in _water_polys:
		if poly.size() < 3:
			continue
		var accum := 0.0
		for i in range(poly.size()):
			var p0 := poly[i]
			var p1 := poly[(i + 1) % poly.size()]
			var edge := p1 - p0
			var seg_len := edge.length()
			if seg_len < 1.0:
				continue
			accum += seg_len
			if accum >= 20.0:
				accum = 0.0
				var dir := edge / seg_len
				var nrm := Vector2(-dir.y, dir.x)
				var mid := (p0 + p1) * 0.5
				var out_pt := mid + nrm * 1.4
				if _raw_point_in_water(out_pt):
					out_pt = mid - nrm * 1.4
				if not _raw_point_in_water(out_pt):
					candidates.append(out_pt)

	# 2) Ana caddeler ve yaya yolları kenarlarına sokak lambaları
	for road in road_lines:
		var pts: PackedVector2Array = road["pts"]
		var rw: float = float(road["width"])
		var offset := rw * 0.5 + 1.5
		var accum := 0.0
		for i in range(pts.size() - 1):
			var p0 := pts[i]
			var p1 := pts[i + 1]
			var seg_len := p0.distance_to(p1)
			if seg_len < 0.5:
				continue
			accum += seg_len
			if accum >= 38.0:
				accum = 0.0
				var dir := (p1 - p0).normalized()
				var nrm := Vector2(-dir.y, dir.x)
				var mid := (p0 + p1) * 0.5
				candidates.append(mid + nrm * offset)

	var accepted: Array[Vector2] = []
	for pt in candidates:
		if accepted.size() >= max_lamp_count:
			break
		if not _point_in_bounds(pt, -4.0):
			continue
		if _is_point_near_bridge(pt, 1.5):
			continue

		var too_close := false
		for prev in accepted:
			if pt.distance_squared_to(prev) < 16.0 * 16.0:
				too_close = true
				break
		if too_close:
			continue

		for bp in bench_positions:
			if pt.distance_squared_to(bp) < 6.0:
				too_close = true
				break
		if too_close:
			continue

		if _is_point_in_buildings(pt, 1.0, building_polys, building_aabbs):
			continue
		if _raw_point_in_water(pt):
			continue

		# Yola taşmayan kıyı lambalarına izin ver, sadece asfaltın tam ortasını engelle
		var on_road := false
		for seg in blocked_segments:
			var a: Vector2 = seg["a"]
			var b: Vector2 = seg["b"]
			var limit: float = maxf(0.8, float(seg["half_w"]) - 0.6)
			if pt.x < minf(a.x, b.x) - limit or pt.x > maxf(a.x, b.x) + limit:
				continue
			if pt.y < minf(a.y, b.y) - limit or pt.y > maxf(a.y, b.y) + limit:
				continue
			if _point_to_segment_dist_sq(pt, a, b) < limit * limit:
				on_road = true
				break
		if on_road:
			continue

		accepted.append(pt)

	if accepted.is_empty():
		return 0

	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = _create_street_lamp_mesh()
	mm.instance_count = accepted.size()
	for i in range(accepted.size()):
		var p := accepted[i]
		mm.set_instance_transform(i, Transform3D(Basis.IDENTITY, Vector3(p.x, 0.0, p.y)))

	var mmi := MultiMeshInstance3D.new()
	mmi.name = "SokakLambalari"
	mmi.multimesh = mm
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mmi)

	# Gece modunda her lambanın altına ağır OmniLight3D yerine hafif unshaded zemin ışık halesi (1 draw call)
	var halo_sz := 64
	var halo_img := Image.create_empty(halo_sz, halo_sz, false, Image.FORMAT_RGBA8)
	var half_h := float(halo_sz) * 0.5
	for hy in range(halo_sz):
		for hx in range(halo_sz):
			var dx := (float(hx) + 0.5 - half_h) / half_h
			var dy := (float(hy) + 0.5 - half_h) / half_h
			var r := sqrt(dx * dx + dy * dy)
			var a := clampf(1.0 - smoothstep(0.05, 0.98, r), 0.0, 1.0)
			halo_img.set_pixel(hx, hy, Color(1.0, 0.88, 0.58, a * a))
	var halo_tex := ImageTexture.create_from_image(halo_img)

	_lamp_halo_mat = StandardMaterial3D.new()
	_lamp_halo_mat.albedo_texture = halo_tex
	_lamp_halo_mat.albedo_color = Color(1.0, 0.84, 0.48, 0.35 if _golden_hour_enabled else 0.0)
	_lamp_halo_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_lamp_halo_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_lamp_halo_mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	_lamp_halo_mat.cull_mode = BaseMaterial3D.CULL_DISABLED

	var halo_quad := QuadMesh.new()
	halo_quad.size = Vector2(5.8, 5.8)
	halo_quad.material = _lamp_halo_mat

	var halo_mm := MultiMesh.new()
	halo_mm.transform_format = MultiMesh.TRANSFORM_3D
	halo_mm.mesh = halo_quad
	halo_mm.instance_count = accepted.size()
	var flat_basis := Basis(Vector3.RIGHT, -PI * 0.5)
	for i in range(accepted.size()):
		var p := accepted[i]
		halo_mm.set_instance_transform(i, Transform3D(flat_basis, Vector3(p.x, 0.098, p.y)))

	var halo_mmi := MultiMeshInstance3D.new()
	halo_mmi.name = "SokakLambaHaleleri"
	halo_mmi.multimesh = halo_mm
	halo_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(halo_mmi)

	return accepted.size()


func _create_trash_bin_mesh() -> Mesh:
	var bin_path := AssetRegistry.find_model_slot("res://assets/props/street", "trash_bin")
	if not bin_path.is_empty():
		var ext_m := AssetRegistry.extract_shared_mesh(bin_path, 0.95)
		if ext_m != null:
			return ext_m
	var body_mat := StandardMaterial3D.new()
	body_mat.albedo_color = Color(0.11, 0.32, 0.28)
	body_mat.roughness = 0.55
	body_mat.metallic = 0.35
	var lid_mat := StandardMaterial3D.new()
	lid_mat.albedo_color = Color(0.22, 0.24, 0.26)
	lid_mat.roughness = 0.45
	lid_mat.metallic = 0.55
	var batches: Dictionary = {}
	_batch_cylinder(batches, body_mat, 0.22, 0.19, 0.78, 8, Transform3D(Basis.IDENTITY, Vector3(0.0, 0.39, 0.0)))
	_batch_cylinder(batches, lid_mat, 0.24, 0.24, 0.12, 8, Transform3D(Basis.IDENTITY, Vector3(0.0, 0.84, 0.0)))
	return _commit_batches_to_mesh(batches)


func _create_cafe_table_set_mesh() -> Mesh:
	var tbl_path := AssetRegistry.find_model_slot("res://assets/props/street", "cafe_table_set")
	if not tbl_path.is_empty():
		var ext_m := AssetRegistry.extract_shared_mesh(tbl_path, 0.85)
		if ext_m != null:
			return ext_m
	var wood_mat := StandardMaterial3D.new()
	wood_mat.albedo_color = Color(0.48, 0.30, 0.18)
	wood_mat.roughness = 0.78
	var iron_mat := StandardMaterial3D.new()
	iron_mat.albedo_color = Color(0.16, 0.18, 0.20)
	iron_mat.roughness = 0.50
	iron_mat.metallic = 0.50
	var batches: Dictionary = {}
	_batch_cylinder(batches, iron_mat, 0.05, 0.18, 0.72, 6, Transform3D(Basis.IDENTITY, Vector3(0.0, 0.36, 0.0)))
	_batch_cylinder(batches, wood_mat, 0.44, 0.44, 0.06, 8, Transform3D(Basis.IDENTITY, Vector3(0.0, 0.74, 0.0)))
	for sx: float in [-0.66, 0.66]:
		_batch_box(batches, wood_mat, Vector3(0.38, 0.06, 0.38), Transform3D(Basis.IDENTITY, Vector3(sx, 0.45, 0.0)))
		_batch_box(batches, iron_mat, Vector3(0.06, 0.44, 0.36), Transform3D(Basis.IDENTITY, Vector3(sx + signf(sx) * 0.17, 0.68, 0.0)))
		_batch_box(batches, iron_mat, Vector3(0.05, 0.44, 0.05), Transform3D(Basis.IDENTITY, Vector3(sx, 0.22, 0.0)))
	return _commit_batches_to_mesh(batches)


func _spawn_street_furniture_multimesh(
	road_lines: Array[Dictionary],
	building_polys: Array[PackedVector2Array],
	building_aabbs: Array[Rect2],
	blocked_segments: Array[Dictionary],
	bench_positions: Array[Vector2]
) -> void:
	# 1) OSM ana cadde kaldırımları ve Porsuk kıyısı boyunca düzenli çöp kutuları (1 MultiMeshInstance3D)
	var bin_pts: Array[Vector2] = []
	for poly in _water_polys:
		if poly.size() < 3:
			continue
		var accum := 0.0
		for i in range(poly.size()):
			var p0 := poly[i]
			var p1 := poly[(i + 1) % poly.size()]
			var seg_len := p0.distance_to(p1)
			accum += seg_len
			if accum >= 30.0 and seg_len > 1.0:
				accum = 0.0
				var dir := (p1 - p0) / seg_len
				var nrm := Vector2(-dir.y, dir.x)
				var mid := (p0 + p1) * 0.5
				var out_pt := mid + nrm * 1.9
				if _raw_point_in_water(out_pt):
					out_pt = mid - nrm * 1.9
				if not _raw_point_in_water(out_pt):
					bin_pts.append(out_pt)

	for road in road_lines:
		var pts: PackedVector2Array = road["pts"]
		var rw: float = float(road["width"])
		var offset := rw * 0.5 + 1.35
		var accum := 0.0
		for i in range(pts.size() - 1):
			var p0 := pts[i]
			var p1 := pts[i + 1]
			var seg_len := p0.distance_to(p1)
			accum += seg_len
			if accum >= 42.0 and seg_len > 1.0:
				accum = 0.0
				var dir := (p1 - p0) / seg_len
				var nrm := Vector2(-dir.y, dir.x)
				bin_pts.append((p0 + p1) * 0.5 - nrm * offset)

	var accepted_bins: Array[Vector2] = []
	for pt in bin_pts:
		if accepted_bins.size() >= 65:
			break
		if not _point_in_bounds(pt, -6.0) or _is_point_near_bridge(pt, 2.0):
			continue
		if _is_point_blocked(pt, 0.7, building_polys, building_aabbs, _water_polys, _water_aabbs, blocked_segments):
			continue
		var too_close := false
		for prev in accepted_bins:
			if pt.distance_squared_to(prev) < 20.0 * 20.0:
				too_close = true
				break
		if too_close:
			continue
		accepted_bins.append(pt)

	if not accepted_bins.is_empty():
		var b_mm := MultiMesh.new()
		b_mm.transform_format = MultiMesh.TRANSFORM_3D
		b_mm.mesh = _create_trash_bin_mesh()
		b_mm.instance_count = accepted_bins.size()
		for i in range(accepted_bins.size()):
			var bp := accepted_bins[i]
			b_mm.set_instance_transform(i, Transform3D(Basis.IDENTITY, Vector3(bp.x, 0.02, bp.y)))
		var b_mmi := MultiMeshInstance3D.new()
		b_mmi.name = "CopKutulari"
		b_mmi.multimesh = b_mm
		b_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(b_mmi)

	# 2) Porsuk kıyısı gezinti hattı boyunca düzenli kafe masa-sandalye takımları (1 MultiMeshInstance3D)
	var table_xforms: Array[Transform3D] = []
	if _porsuk_centerline.size() >= 4:
		var accum := 0.0
		for i in range(_porsuk_centerline.size() - 1):
			if table_xforms.size() >= 22:
				break
			var p0 := _porsuk_centerline[i]
			var p1 := _porsuk_centerline[i + 1]
			var seg_len := p0.distance_to(p1)
			accum += seg_len
			if accum >= 18.0 and seg_len > 1.0:
				accum = 0.0
				var dir := (p1 - p0) / seg_len
				var nrm := Vector2(-dir.y, dir.x)
				var mid := (p0 + p1) * 0.5
				var cand := mid - nrm * 13.5
				if not _point_in_bounds(cand, -8.0) or _is_point_near_bridge(cand, 3.0):
					continue
				if _is_point_blocked(cand, 1.1, building_polys, building_aabbs, _water_polys, _water_aabbs, blocked_segments):
					continue
				var near_bench := false
				for bpos in bench_positions:
					if cand.distance_squared_to(bpos) < 9.0:
						near_bench = true
						break
				if near_bench:
					continue
				var yaw := atan2(-dir.y, dir.x)
				table_xforms.append(Transform3D(Basis(Vector3.UP, yaw), Vector3(cand.x, 0.02, cand.y)))

	if not table_xforms.is_empty():
		var t_mm := MultiMesh.new()
		t_mm.transform_format = MultiMesh.TRANSFORM_3D
		t_mm.mesh = _create_cafe_table_set_mesh()
		t_mm.instance_count = table_xforms.size()
		for i in range(table_xforms.size()):
			t_mm.set_instance_transform(i, table_xforms[i])
		var t_mmi := MultiMeshInstance3D.new()
		t_mmi.name = "KiyiMasaTakimlari"
		t_mmi.multimesh = t_mm
		t_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(t_mmi)


# --- Stilize Performans Dostu MultiMesh Ağaçlar ---

func _create_stylized_tree_mesh() -> Mesh:
	for tree_slot in ["tree_oak", "tree_pine", "tree_willow"]:
		var tp := AssetRegistry.find_model_slot("res://assets/props/nature", tree_slot)
		if not tp.is_empty():
			var ext_m := AssetRegistry.extract_shared_mesh(tp, 4.5)
			if ext_m != null:
				return ext_m
	var mesh := ArrayMesh.new()

	var trunk_st := SurfaceTool.new()
	trunk_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var segs := 6
	var r_bot := 0.26
	var r_top := 0.16
	var h_trunk := 2.1
	for i in range(segs):
		var a0 := TAU * float(i) / float(segs)
		var a1 := TAU * float((i + 1) % segs) / float(segs)
		var b0 := Vector3(cos(a0) * r_bot, 0.0, sin(a0) * r_bot)
		var b1 := Vector3(cos(a1) * r_bot, 0.0, sin(a1) * r_bot)
		var t0 := Vector3(cos(a0) * r_top, h_trunk, sin(a0) * r_top)
		var t1 := Vector3(cos(a1) * r_top, h_trunk, sin(a1) * r_top)
		trunk_st.add_vertex(b0)
		trunk_st.add_vertex(t1)
		trunk_st.add_vertex(b1)
		trunk_st.add_vertex(b0)
		trunk_st.add_vertex(t0)
		trunk_st.add_vertex(t1)
	trunk_st.generate_normals()
	var trunk_mat := StandardMaterial3D.new()
	trunk_mat.albedo_color = Color(0.42, 0.28, 0.18)
	trunk_mat.roughness = 0.94
	trunk_mat.metallic_specular = 0.05
	trunk_mat.vertex_color_use_as_albedo = false
	trunk_st.set_material(trunk_mat)
	trunk_st.commit(mesh)

	var canopy_st := SurfaceTool.new()
	canopy_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	_append_lowpoly_canopy_tier(canopy_st, Vector3(0.0, 2.55, 0.0), 1.45, 1.35, 7)
	_append_lowpoly_canopy_tier(canopy_st, Vector3(0.0, 3.65, 0.0), 1.05, 1.15, 7)
	canopy_st.generate_normals()
	var canopy_mat := StandardMaterial3D.new()
	canopy_mat.albedo_color = Color.WHITE
	canopy_mat.vertex_color_use_as_albedo = true
	canopy_mat.roughness = 0.90
	canopy_mat.metallic_specular = 0.08
	canopy_st.set_material(canopy_mat)
	canopy_st.commit(mesh)

	return mesh


func _append_lowpoly_canopy_tier(st: SurfaceTool, center: Vector3, radius: float, height: float, sides: int) -> void:
	var bot := center + Vector3(0.0, -height * 0.45, 0.0)
	var top := center + Vector3(0.0, height * 0.65, 0.0)
	var mid_y := center.y
	for i in range(sides):
		var a0 := TAU * float(i) / float(sides)
		var a1 := TAU * float((i + 1) % sides) / float(sides)
		var p0 := Vector3(center.x + cos(a0) * radius, mid_y, center.z + sin(a0) * radius)
		var p1 := Vector3(center.x + cos(a1) * radius, mid_y, center.z + sin(a1) * radius)

		st.set_color(Color(1.0, 1.0, 1.0))
		st.add_vertex(p0)
		st.set_color(Color(1.0, 1.0, 1.0))
		st.add_vertex(top)
		st.set_color(Color(1.0, 1.0, 1.0))
		st.add_vertex(p1)

		st.set_color(Color(0.76, 0.78, 0.74))
		st.add_vertex(p0)
		st.set_color(Color(0.76, 0.78, 0.74))
		st.add_vertex(p1)
		st.set_color(Color(0.76, 0.78, 0.74))
		st.add_vertex(bot)


func _spawn_stylized_trees(
	park_polys: Array[PackedVector2Array],
	road_lines: Array[Dictionary],
	porsuk_pts: PackedVector2Array,
	building_polys: Array[PackedVector2Array],
	building_aabbs: Array[Rect2],
	water_polys: Array[PackedVector2Array],
	water_aabbs: Array[Rect2],
	blocked_segments: Array[Dictionary],
	bench_positions: Array[Vector2]
) -> int:
	var candidates: Array[Vector2] = []
	var rng := 13379

	for park in park_polys:
		var rect := _compute_poly_rect(park)
		var step := 10.5
		var x := rect.position.x + 3.0
		while x < rect.end.x - 2.0:
			var z := rect.position.y + 3.0
			while z < rect.end.y - 2.0:
				rng = _next_rng(rng)
				var jx := ((rng % 100) / 100.0 - 0.5) * 3.5
				rng = _next_rng(rng)
				var jz := ((rng % 100) / 100.0 - 0.5) * 3.5
				var pt := Vector2(x + jx, z + jz)
				if Geometry2D.is_point_in_polygon(pt, park):
					candidates.append(pt)
				z += step
			x += step

	if porsuk_pts.size() >= 2:
		var accum := 0.0
		for i in range(porsuk_pts.size() - 1):
			var p0 := porsuk_pts[i]
			var p1 := porsuk_pts[i + 1]
			var d := p0.distance_to(p1)
			accum += d
			if accum >= 15.0:
				accum = 0.0
				var dir := (p1 - p0).normalized()
				var nrm := Vector2(-dir.y, dir.x)
				var mid := (p0 + p1) * 0.5
				candidates.append(mid + nrm * 13.5)
				candidates.append(mid - nrm * 13.5)

	for road in road_lines:
		var pts: PackedVector2Array = road["pts"]
		var rw: float = float(road["width"])
		var offset := rw * 0.5 + 2.4
		var accum := 0.0
		for i in range(pts.size() - 1):
			var p0 := pts[i]
			var p1 := pts[i + 1]
			var seg_len := p0.distance_to(p1)
			if seg_len < 0.5:
				continue
			accum += seg_len
			if accum >= 24.0:
				accum = 0.0
				var dir := (p1 - p0).normalized()
				var nrm := Vector2(-dir.y, dir.x)
				var mid := (p0 + p1) * 0.5
				rng = _next_rng(rng)
				var side := 1.0 if (rng % 2 == 0) else -1.0
				candidates.append(mid + nrm * offset * side)

	var accepted: Array[Vector2] = []
	var cell_size := 7.0
	var grid: Dictionary = {}

	for pt in candidates:
		if accepted.size() >= max_tree_count:
			break
		if not _point_in_bounds(pt, 0.0):
			continue
		if pt.length_squared() < 36.0:
			continue

		var near_bench := false
		for bp in bench_positions:
			if pt.distance_squared_to(bp) < 16.0:
				near_bench = true
				break
		if near_bench:
			continue

		var cx := int(floor(pt.x / cell_size))
		var cz := int(floor(pt.y / cell_size))
		var too_close := false
		for dx in range(-1, 2):
			for dz in range(-1, 2):
				var key := Vector2i(cx + dx, cz + dz)
				if grid.has(key):
					for other_pt in grid[key]:
						if pt.distance_squared_to(other_pt) < 30.0:
							too_close = true
							break
				if too_close:
					break
			if too_close:
				break
		if too_close:
			continue

		if _is_point_blocked(pt, 1.3, building_polys, building_aabbs, water_polys, water_aabbs, blocked_segments):
			continue

		accepted.append(pt)
		var gkey := Vector2i(cx, cz)
		if not grid.has(gkey):
			grid[gkey] = []
		grid[gkey].append(pt)

	if accepted.is_empty():
		return 0

	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = _create_stylized_tree_mesh()
	mm.instance_count = accepted.size()

	var greens := [
		Color(0.25, 0.54, 0.24),
		Color(0.30, 0.60, 0.26),
		Color(0.22, 0.48, 0.23),
		Color(0.36, 0.62, 0.27),
		Color(0.28, 0.56, 0.29),
	]

	for i in range(accepted.size()):
		var p := accepted[i]
		rng = _next_rng(rng)
		var rot_y := (float(rng % 360) / 360.0) * TAU
		rng = _next_rng(rng)
		var s := 0.82 + (float(rng % 45) / 100.0)
		var xform := Transform3D(Basis(Vector3.UP, rot_y).scaled(Vector3(s, s * (0.95 + float(i % 3) * 0.08), s)), Vector3(p.x, 0.0, p.y))
		mm.set_instance_transform(i, xform)
		mm.set_instance_color(i, greens[i % greens.size()])

	var mmi := MultiMeshInstance3D.new()
	mmi.name = "Agaclar"
	mmi.multimesh = mm
	mmi.cast_shadow = (
		GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		if _trees_cast_shadow
		else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	)
	add_child(mmi)
	_trees_multimesh = mmi
	return accepted.size()


# --- Etkileşimli Banklar ([E] Otur) ---

func _spawn_interactive_benches(
	building_polys: Array[PackedVector2Array],
	building_aabbs: Array[Rect2],
	water_polys: Array[PackedVector2Array],
	water_aabbs: Array[Rect2],
	blocked_segments: Array[Dictionary],
	porsuk_pts: PackedVector2Array
) -> Array[Vector2]:
	var placed: Array[Vector2] = []
	var benches_root := Node3D.new()
	benches_root.name = "EtkilesimliBanklar"
	add_child(benches_root)

	var spawn_candidates := [
		{"pos": Vector2(-3.6, -5.2), "yaw": 0.25},
		{"pos": Vector2(3.8, -5.2), "yaw": -0.25},
		{"pos": Vector2(-5.5, 2.5), "yaw": 1.2},
		{"pos": Vector2(5.5, 2.5), "yaw": -1.2},
		{"pos": Vector2(0.0, -7.5), "yaw": 0.0},
	]
	var spawn_placed := 0
	for cand in spawn_candidates:
		if spawn_placed >= 2:
			break
		var pos: Vector2 = cand["pos"]
		if not _is_point_blocked(pos, 0.6, building_polys, building_aabbs, water_polys, water_aabbs, blocked_segments):
			_create_bench_node(benches_root, "BaslangicBank_%d" % (spawn_placed + 1), pos, float(cand["yaw"]))
			placed.append(pos)
			spawn_placed += 1

	if spawn_placed == 0:
		var fallback := Vector2(-3.2, -4.5)
		_create_bench_node(benches_root, "BaslangicBank_1", fallback, 0.2)
		placed.append(fallback)

	if porsuk_pts.size() >= 3:
		var best_idx := int(porsuk_pts.size() * 0.5)
		var best_abs_x := INF
		for i in range(1, porsuk_pts.size() - 1):
			var ax := absf(porsuk_pts[i].x)
			if ax < best_abs_x:
				best_abs_x = ax
				best_idx = i

		var porsuk_placed := 0
		var offsets_idx := [0, 4, -4, 8, -8]
		for oi in offsets_idx:
			if porsuk_placed >= 2:
				break
			var idx := clampi(best_idx + oi, 1, porsuk_pts.size() - 2)
			var p_mid := porsuk_pts[idx]
			var dir := (porsuk_pts[idx + 1] - porsuk_pts[idx - 1]).normalized()
			var nrm := Vector2(-dir.y, dir.x)
			for side: float in [1.0, -1.0]:
				var candidate: Vector2 = p_mid + nrm * (13.0 * side)
				if not _point_in_bounds(candidate, -8.0):
					continue
				var too_near := false
				for prev in placed:
					if candidate.distance_squared_to(prev) < 25.0:
						too_near = true
						break
				if too_near:
					continue
				if not _is_point_blocked(candidate, 0.6, building_polys, building_aabbs, water_polys, water_aabbs, blocked_segments):
					var to_water: Vector2 = (p_mid - candidate).normalized()
					var yaw := atan2(to_water.x, to_water.y)
					_create_bench_node(benches_root, "PorsukBank_%d" % (porsuk_placed + 1), candidate, yaw)
					placed.append(candidate)
					porsuk_placed += 1
					break

	return placed


func _get_or_create_bench_mesh() -> Mesh:
	if _shared_bench_mesh != null:
		return _shared_bench_mesh
	var bench_path := AssetRegistry.find_model_slot("res://assets/props/street", "bench_wood")
	if not bench_path.is_empty():
		var ext_m := AssetRegistry.extract_shared_mesh(bench_path, 0.95)
		if ext_m != null:
			return ext_m
	var wood_mat := StandardMaterial3D.new()
	wood_mat.albedo_color = Color(0.56, 0.34, 0.18)
	wood_mat.roughness = 0.85
	wood_mat.metallic_specular = 0.1

	var iron_mat := StandardMaterial3D.new()
	iron_mat.albedo_color = Color(0.16, 0.17, 0.19)
	iron_mat.roughness = 0.55
	iron_mat.metallic = 0.6

	var batches: Dictionary = {}
	_batch_box(batches, wood_mat, Vector3(1.85, 0.1, 0.58), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.48, 0.0)))
	_batch_box(batches, wood_mat, Vector3(1.85, 0.42, 0.08), Transform3D(Basis(Vector3.RIGHT, deg_to_rad(-12.0)), Vector3(0.0, 0.78, -0.26)))
	for lx: float in [-0.74, 0.74]:
		_batch_box(batches, iron_mat, Vector3(0.10, 0.48, 0.52), Transform3D(Basis.IDENTITY, Vector3(lx, 0.24, 0.0)))

	_shared_bench_mesh = _commit_batches_to_mesh(batches)
	return _shared_bench_mesh


func _create_bench_node(parent: Node3D, bench_name: String, pos_xz: Vector2, yaw: float) -> void:
	var bench := StaticBody3D.new()
	bench.name = bench_name
	bench.position = Vector3(pos_xz.x, 0.0, pos_xz.y)
	bench.rotation.y = yaw
	bench.add_to_group("interactive_bench")

	var mesh_inst := MeshInstance3D.new()
	mesh_inst.name = "BenchMesh"
	mesh_inst.mesh = _get_or_create_bench_mesh()
	mesh_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	bench.add_child(mesh_inst)

	var col := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(1.9, 0.95, 0.65)
	col.shape = shape
	col.position = Vector3(0.0, 0.475, -0.02)
	bench.add_child(col)

	var forward_dir := Vector3(sin(yaw), 0.0, cos(yaw))
	var seat_world := Vector3(pos_xz.x, 0.26, pos_xz.y) + forward_dir * 0.05
	var stand_world := Vector3(pos_xz.x, 0.15, pos_xz.y) + forward_dir * 1.15
	bench.set_meta("seat_position", seat_world)
	bench.set_meta("stand_position", stand_world)
	bench.set_meta("seat_yaw", yaw)

	parent.add_child(bench)


# --- Hafif Prosedürel Dokular (256x256, mipmap açık, dış dosya gerektirmez) ---

func _ensure_procedural_textures() -> void:
	if _wall_tex_modern == null:
		_wall_tex_modern = _create_building_wall_modern_texture()
	if _wall_tex_plaster == null:
		_wall_tex_plaster = _create_building_wall_plaster_texture()
	if _wall_tex_brick == null:
		_wall_tex_brick = _create_building_wall_brick_texture()
	if _wall_emission_tex == null:
		_wall_emission_tex = _create_building_emission_texture()
	if _roof_tex == null:
		_roof_tex = _create_building_roof_texture()
	if _main_road_tex == null:
		_main_road_tex = _create_road_texture(true)
	if _minor_road_tex == null:
		_minor_road_tex = _create_road_texture(false)
	if _sidewalk_tex == null:
		_sidewalk_tex = _create_sidewalk_texture()
	if _water_tex == null:
		_water_tex = _create_water_texture()
	if _ground_tex == null:
		_ground_tex = _create_ground_texture()


func _create_water_shader_material() -> ShaderMaterial:
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode cull_back, depth_draw_opaque;

uniform float time_level = 0.0;

varying vec3 v_world_pos;

void vertex() {
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 p = v_world_pos.xz;
	float t = TIME;

	// İki katmanlı hafif hareketli akış dalga normali (hint_screen_texture / hint_depth_texture yok - WebGL2 dostu)
	float w1 = sin(p.x * 0.55 + p.y * 0.32 + t * 1.15) * 0.5 + cos(p.x * 0.24 - p.y * 0.62 + t * 0.85) * 0.5;
	float w2 = sin(p.x * 1.45 - p.y * 1.10 - t * 1.75) * 0.5 + cos(p.x * 1.15 + p.y * 1.65 + t * 1.35) * 0.5;

	float dx = (cos(p.x * 0.55 + p.y * 0.32 + t * 1.15) * 0.55 - sin(p.x * 0.24 - p.y * 0.62 + t * 0.85) * 0.24) * 0.075
			 + (cos(p.x * 1.45 - p.y * 1.10 - t * 1.75) * 1.45 - sin(p.x * 1.15 + p.y * 1.65 + t * 1.35) * 1.15) * 0.025;
	float dz = (cos(p.x * 0.55 + p.y * 0.32 + t * 1.15) * 0.32 + sin(p.x * 0.24 - p.y * 0.62 + t * 0.85) * 0.62) * 0.075
			 + (-cos(p.x * 1.45 - p.y * 1.10 - t * 1.75) * 1.10 - sin(p.x * 1.15 + p.y * 1.65 + t * 1.35) * 1.65) * 0.025;

	vec3 world_n = normalize(vec3(-dx, 1.0, -dz));
	NORMAL = normalize((VIEW_MATRIX * vec4(world_n, 0.0)).xyz);

	float fresnel = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 3.0);

	// Gerçekçi koyu zümrüt-mavi derinlik + gün saatine göre gökyüzü yansıması
	vec3 deep_col = vec3(0.035, 0.145, 0.195);
	vec3 shallow_col = vec3(0.075, 0.255, 0.305);
	vec3 base_water = mix(deep_col, shallow_col, clamp(0.5 + (w1 + w2 * 0.5) * 0.28, 0.0, 1.0));

	vec3 sky_day = vec3(0.52, 0.68, 0.82);
	vec3 sky_sunset = vec3(0.88, 0.52, 0.30);
	vec3 sky_night = vec3(0.08, 0.13, 0.24);
	float sunset_k = clamp(time_level, 0.0, 1.0) * (1.0 - clamp((time_level - 1.0) * 1.6, 0.0, 1.0));
	float night_k = clamp((time_level - 1.0) * 1.6, 0.0, 1.0);
	vec3 sky_refl = mix(mix(sky_day, sky_sunset, sunset_k), sky_night, night_k);

	// Hafif güneş pırıltısı
	vec3 sun_dir = normalize(vec3(0.45, 0.55, 0.68));
	vec3 view_w = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);
	vec3 half_v = normalize(sun_dir + view_w);
	float spec = pow(max(dot(world_n, half_v), 0.0), 48.0) * (1.0 - night_k * 0.75);
	vec3 glint_col = mix(vec3(1.0, 0.96, 0.86), vec3(1.0, 0.68, 0.36), sunset_k);

	ALBEDO = mix(base_water, sky_refl, fresnel * 0.62) + glint_col * spec * 0.42;
	ROUGHNESS = 0.12 + abs(w2) * 0.06;
	METALLIC = 0.08;
	SPECULAR = 0.68;
}
"""
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.set_shader_parameter("time_level", 1.0 if _golden_hour_enabled else 0.0)
	return mat


func _create_building_wall_modern_texture() -> ImageTexture:
	# Stil 0: Modern cam/beton ofis & AVM cephesi (geniş koyu cam bantlar + antrasit beton)
	var size := 256
	var img := Image.create_empty(size, size, false, Image.FORMAT_RGB8)
	img.fill(Color(0.84, 0.86, 0.88))

	for floor_idx in range(2):
		var fy := floor_idx * 128
		# Beton kat kirişi
		img.fill_rect(Rect2i(0, fy, size, 18), Color(0.76, 0.78, 0.80))
		img.fill_rect(Rect2i(0, fy + 18, size, 3), Color(0.56, 0.58, 0.62))
		img.fill_rect(Rect2i(0, fy + 112, size, 16), Color(0.72, 0.74, 0.78))
		# Geniş modern cam bant (2x4 pencere emisyon maskesiyle hizalı)
		for col in range(4):
			var wx := col * 64 + 8
			var wy := fy + 24
			var ww := 48
			var wh := 78
			img.fill_rect(Rect2i(wx - 2, wy - 2, ww + 4, wh + 4), Color(0.28, 0.32, 0.36))
			var g_col := Color(0.18, 0.28, 0.36) if ((floor_idx + col) % 2 == 0) else Color(0.15, 0.24, 0.32)
			img.fill_rect(Rect2i(wx, wy, ww, wh), g_col)
			# Gökyüzü yansıma şeridi
			img.fill_rect(Rect2i(wx + 2, wy + 2, ww - 4, 22), g_col.lightened(0.18))
			img.fill_rect(Rect2i(wx + int(ww * 0.5) - 1, wy, 2, wh), Color(0.32, 0.36, 0.40))

	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


func _create_building_wall_plaster_texture() -> ImageTexture:
	# Stil 1: Sıcak sıvalı, balkonlu Eskişehir apartmanı
	var size := 256
	var img := Image.create_empty(size, size, false, Image.FORMAT_RGB8)
	img.fill(Color(0.95, 0.94, 0.92))

	var rng := 4219
	for _i in range(850):
		rng = _next_rng(rng)
		var rx := rng % (size - 3)
		rng = _next_rng(rng)
		var ry := rng % (size - 3)
		rng = _next_rng(rng)
		var delta := ((rng % 11) - 5) * 0.010
		var v := clampf(0.94 + delta, 0.84, 1.0)
		img.fill_rect(Rect2i(rx, ry, 3, 2), Color(v, v - 0.004, v - 0.010))

	for floor_idx in range(2):
		var fy := floor_idx * 128
		img.fill_rect(Rect2i(0, fy, size, 4), Color(0.99, 0.98, 0.96))
		img.fill_rect(Rect2i(0, fy + 4, size, 3), Color(0.76, 0.74, 0.72))

		for col in range(4):
			var wx := col * 64 + 14
			var wy := fy + 26
			var ww := 36
			var wh := 68
			img.fill_rect(Rect2i(wx - 2, wy - 2, ww + 4, wh + 4), Color(0.72, 0.70, 0.68))
			img.fill_rect(Rect2i(wx, wy, ww, wh), Color(0.88, 0.87, 0.86))
			var glass_base := Color(0.22, 0.27, 0.33)
			img.fill_rect(Rect2i(wx + 3, wy + 3, ww - 6, wh - 6), glass_base)
			img.fill_rect(Rect2i(wx + 3, wy + 3, ww - 6, 16), glass_base.lightened(0.15))
			img.fill_rect(Rect2i(wx + int(ww * 0.5) - 1, wy + 2, 2, wh - 4), Color(0.84, 0.83, 0.82))
			img.fill_rect(Rect2i(wx + 2, wy + 22, ww - 4, 2), Color(0.84, 0.83, 0.82))
			# Balkon korkuluğu (her iki sütunda bir)
			if col == 1 or col == 3:
				img.fill_rect(Rect2i(wx - 6, wy + wh - 10, ww + 12, 16), Color(0.68, 0.67, 0.65))
				img.fill_rect(Rect2i(wx - 6, wy + wh - 12, ww + 12, 3), Color(0.32, 0.34, 0.36))
				for bx in range(wx - 4, wx + ww + 4, 6):
					img.fill_rect(Rect2i(bx, wy + wh - 10, 2, 14), Color(0.36, 0.38, 0.40))
			else:
				img.fill_rect(Rect2i(wx - 3, wy + wh + 1, ww + 6, 4), Color(0.92, 0.91, 0.90))
				img.fill_rect(Rect2i(wx - 3, wy + wh + 5, ww + 6, 2), Color(0.68, 0.67, 0.65))

	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


func _create_building_wall_brick_texture() -> ImageTexture:
	# Stil 2: Tuğla / dükkanlı geleneksel Eskişehir cephesi
	var size := 256
	var img := Image.create_empty(size, size, false, Image.FORMAT_RGB8)
	img.fill(Color(0.90, 0.86, 0.82))

	# Belirgin tuğla sıraları ve derz çizgileri
	for by in range(0, size, 12):
		img.fill_rect(Rect2i(0, by, size, 2), Color(0.76, 0.73, 0.70))
		var bx_off := ((by / 12) % 2) * 14
		for bx in range(bx_off, size, 28):
			img.fill_rect(Rect2i(bx, by, 2, 12), Color(0.78, 0.75, 0.72))

	var rng := 8191
	for _i in range(600):
		rng = _next_rng(rng)
		var rx := rng % (size - 4)
		rng = _next_rng(rng)
		var ry := rng % (size - 4)
		rng = _next_rng(rng)
		var delta := ((rng % 13) - 6) * 0.012
		var v := clampf(0.88 + delta, 0.74, 0.98)
		img.fill_rect(Rect2i(rx, ry, 4, 3), Color(v, v - 0.03, v - 0.05))

	for floor_idx in range(2):
		var fy := floor_idx * 128
		img.fill_rect(Rect2i(0, fy, size, 5), Color(0.72, 0.68, 0.64))
		img.fill_rect(Rect2i(0, fy + 114, size, 14), Color(0.80, 0.77, 0.73))

		for col in range(4):
			var wx := col * 64 + 14
			var wy := fy + 26
			var ww := 36
			var wh := 68
			# Taş söve çerçevesi
			img.fill_rect(Rect2i(wx - 4, wy - 4, ww + 8, wh + 8), Color(0.84, 0.82, 0.78))
			img.fill_rect(Rect2i(wx - 1, wy - 1, ww + 2, wh + 2), Color(0.56, 0.54, 0.52))
			var glass_base := Color(0.20, 0.24, 0.29)
			img.fill_rect(Rect2i(wx + 3, wy + 3, ww - 6, wh - 6), glass_base)
			img.fill_rect(Rect2i(wx + 3, wy + 3, ww - 6, 14), glass_base.lightened(0.14))
			img.fill_rect(Rect2i(wx + int(ww * 0.5) - 1, wy + 2, 2, wh - 4), Color(0.72, 0.66, 0.60))
			img.fill_rect(Rect2i(wx + 2, wy + 24, ww - 4, 2), Color(0.72, 0.66, 0.60))
			img.fill_rect(Rect2i(wx - 4, wy + wh + 2, ww + 8, 5), Color(0.88, 0.85, 0.80))

	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


func _next_rng(state: int) -> int:
	return (state * 1103515245 + 12345) & 0x7fffffff


func _create_building_wall_texture() -> ImageTexture:
	var size := 256
	var img := Image.create_empty(size, size, false, Image.FORMAT_RGB8)
	img.fill(Color(0.95, 0.95, 0.94))

	# İnce tuğla / sıva yatay derz dokusu (plastik görünümü kırar, 6 cephe rengiyle uyumlu)
	for by in range(0, size, 16):
		img.fill_rect(Rect2i(0, by, size, 1), Color(0.88, 0.88, 0.87))
		var bx_off := ((by >> 4) % 2) * 16
		for bx in range(bx_off, size, 32):
			img.fill_rect(Rect2i(bx, by, 1, 16), Color(0.90, 0.90, 0.89))

	var rng := 4219
	for _i in range(720):
		rng = _next_rng(rng)
		var rx := rng % (size - 3)
		rng = _next_rng(rng)
		var ry := rng % (size - 3)
		rng = _next_rng(rng)
		var delta := ((rng % 11) - 5) * 0.009
		var v := clampf(0.95 + delta, 0.84, 1.0)
		img.fill_rect(Rect2i(rx, ry, 3, 2), Color(v, v, v - 0.004))

	for floor_idx in range(2):
		var fy := floor_idx * 128

		img.fill_rect(Rect2i(0, fy, size, 3), Color(0.99, 0.99, 0.98))
		img.fill_rect(Rect2i(0, fy + 3, size, 3), Color(0.76, 0.76, 0.75))
		img.fill_rect(Rect2i(0, fy + 114, size, 14), Color(0.90, 0.90, 0.89))

		for col in range(4):
			var wx := col * 64 + 14
			var wy := fy + 26
			var ww := 36
			var wh := 68

			img.fill_rect(Rect2i(wx - 2, wy - 2, ww + 4, wh + 4), Color(0.70, 0.70, 0.69))
			img.fill_rect(Rect2i(wx, wy, ww, wh), Color(0.88, 0.88, 0.87))

			var variant := (floor_idx * 4 + col) % 3
			var glass_base := Color(0.22, 0.27, 0.33)
			if variant == 1:
				glass_base = Color(0.26, 0.31, 0.36)
			elif variant == 2:
				glass_base = Color(0.20, 0.24, 0.29)

			img.fill_rect(Rect2i(wx + 3, wy + 3, ww - 6, wh - 6), glass_base)
			img.fill_rect(Rect2i(wx + 3, wy + 3, ww - 6, 16), glass_base.lightened(0.14))

			var frame_col := Color(0.80, 0.80, 0.79)
			img.fill_rect(Rect2i(wx + int(ww / 2.0) - 1, wy + 2, 2, wh - 4), frame_col)
			img.fill_rect(Rect2i(wx + 2, wy + 22, ww - 4, 2), frame_col)

			img.fill_rect(Rect2i(wx - 3, wy + wh + 1, ww + 6, 4), Color(0.92, 0.92, 0.91))
			img.fill_rect(Rect2i(wx - 3, wy + wh + 5, ww + 6, 2), Color(0.70, 0.70, 0.69))

	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


func _create_building_emission_texture() -> ImageTexture:
	# Gün Batımı modunda binalarda sıcak yanan pencere maskesi (2x4 pencere düzeniyle tam hizalı)
	var size := 256
	var img := Image.create_empty(size, size, false, Image.FORMAT_RGB8)
	img.fill(Color.BLACK)

	var lit_pattern := [
		[1.0, 0.0, 0.72, 0.92],
		[0.45, 0.95, 0.0, 0.80],
	]

	for floor_idx in range(2):
		var fy := floor_idx * 128
		for col in range(4):
			var intensity: float = float(lit_pattern[floor_idx][col])
			if intensity <= 0.01:
				continue
			var wx := col * 64 + 14
			var wy := fy + 26
			var ww := 36
			var wh := 68
			var warm_col := Color(1.0 * intensity, 0.80 * intensity, 0.44 * intensity)
			img.fill_rect(Rect2i(wx + 4, wy + 4, ww - 8, wh - 8), warm_col)
			# Pencere doğramaları ışığı hafifçe bölsün
			img.fill_rect(Rect2i(wx + int(ww / 2.0) - 1, wy + 4, 2, wh - 8), Color.BLACK)
			img.fill_rect(Rect2i(wx + 4, wy + 22, ww - 8, 2), Color.BLACK)

	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


func _create_building_roof_texture() -> ImageTexture:
	var size := 256
	var img := Image.create_empty(size, size, false, Image.FORMAT_RGB8)
	img.fill(Color(0.92, 0.90, 0.88))

	# Kiremit sıraları (yatay bindirme gölgesi + dikey kiremit olukları)
	for row in range(0, size, 16):
		img.fill_rect(Rect2i(0, row, size, 3), Color(0.68, 0.65, 0.63))
		img.fill_rect(Rect2i(0, row + 3, size, 2), Color(0.98, 0.96, 0.94))
		var x_offset := ((row >> 4) % 2) * 12
		for x in range(x_offset, size, 24):
			img.fill_rect(Rect2i(x, row, 2, 16), Color(0.74, 0.71, 0.69))

	var rng := 7331
	for _i in range(420):
		rng = _next_rng(rng)
		var rx := rng % (size - 4)
		rng = _next_rng(rng)
		var ry := rng % (size - 4)
		rng = _next_rng(rng)
		var delta := ((rng % 13) - 6) * 0.014
		img.fill_rect(Rect2i(rx, ry, 4, 3), Color(0.90 + delta, 0.88 + delta, 0.86 + delta))

	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


func _create_road_texture(is_main_road: bool) -> ImageTexture:
	# Nötr koyu asfalt + belirgin bordür/kaldırım birleşim hattı + ince agrega greni
	var size := 256
	var img := Image.create_empty(size, size, false, Image.FORMAT_RGB8)
	var base_g := 0.25 if is_main_road else 0.29
	img.fill(Color(base_g, base_g, base_g))

	# Kaldırım-asfalt birleşiminde belirgin bordür + oluk gölgesi
	var curb_light := Color(0.58, 0.57, 0.55)
	var gutter_dark := Color(base_g - 0.08, base_g - 0.08, base_g - 0.08)
	img.fill_rect(Rect2i(0, 0, 5, size), curb_light)
	img.fill_rect(Rect2i(5, 0, 6, size), gutter_dark)
	img.fill_rect(Rect2i(size - 5, 0, 5, size), curb_light)
	img.fill_rect(Rect2i(size - 11, 0, 6, size), gutter_dark)

	# Tekerlek izi (hafif koyulaşma)
	var track_g := base_g - 0.025
	img.fill_rect(Rect2i(56, 0, 26, size), Color(track_g, track_g, track_g))
	img.fill_rect(Rect2i(174, 0, 26, size), Color(track_g, track_g, track_g))

	var rng := 9187 if is_main_road else 5113
	for _i in range(1400):
		rng = _next_rng(rng)
		var rx := 11 + (rng % (size - 24))
		rng = _next_rng(rng)
		var ry := rng % (size - 2)
		rng = _next_rng(rng)
		var delta := ((rng % 15) - 7) * 0.0085
		var g := clampf(base_g + delta, 0.14, 0.42)
		img.fill_rect(Rect2i(rx, ry, 2, 2), Color(g, g, g))

	# Kesikli beyaz orta şerit çizgileri
	if is_main_road:
		var line_col := Color(0.92, 0.91, 0.88)
		img.fill_rect(Rect2i(125, 16, 6, 84), line_col)
		img.fill_rect(Rect2i(125, 144, 6, 84), line_col)
		var side_col := Color(0.74, 0.74, 0.72)
		img.fill_rect(Rect2i(15, 0, 2, size), side_col)
		img.fill_rect(Rect2i(size - 17, 0, 2, size), side_col)
	else:
		var minor_line := Color(0.80, 0.80, 0.78)
		img.fill_rect(Rect2i(126, 24, 4, 68), minor_line)
		img.fill_rect(Rect2i(126, 152, 4, 68), minor_line)

	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


func _create_sidewalk_texture() -> ImageTexture:
	# Daha belirgin kontrastlı parke taşı / bordürlü kaldırım dokusu
	var size := 256
	var img := Image.create_empty(size, size, false, Image.FORMAT_RGB8)
	img.fill(Color(0.38, 0.37, 0.35))

	var tile_h := 16
	var tile_w := 32
	for row in range(0, size, tile_h):
		var x_off := ((row >> 4) % 2) * 16
		for x in range(-16, size, tile_w):
			var px := x + x_off
			if px < 0 or px + tile_w > size:
				continue
			var shade := (((px >> 4) * 7 + (row >> 4) * 13) % 9 - 4) * 0.016
			img.fill_rect(
				Rect2i(px + 1, row + 1, tile_w - 2, tile_h - 2),
				Color(0.66 + shade, 0.64 + shade, 0.60 + shade)
			)
	# Kaldırım kenar bordür çizgisi
	img.fill_rect(Rect2i(0, 0, 6, size), Color(0.76, 0.74, 0.70))
	img.fill_rect(Rect2i(6, 0, 2, size), Color(0.32, 0.31, 0.30))
	img.fill_rect(Rect2i(size - 6, 0, 6, size), Color(0.76, 0.74, 0.70))
	img.fill_rect(Rect2i(size - 8, 0, 2, size), Color(0.32, 0.31, 0.30))

	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


func _create_water_texture() -> ImageTexture:
	# Dikişsiz hafif dalgalı Porsuk Çayı suyu (UV akışı ile canlı su hissi)
	var size := 256
	var noise := FastNoiseLite.new()
	noise.seed = 3307
	noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise.frequency = 0.06
	noise.fractal_octaves = 3
	var raw := noise.get_seamless_image(size, size, false, false)
	var img := Image.create_empty(size, size, false, Image.FORMAT_RGB8)

	var deep_blue := Color(0.11, 0.44, 0.76)
	var ripple_blue := Color(0.24, 0.62, 0.90)
	for y in range(size):
		for x in range(size):
			var n := raw.get_pixel(x, y).r
			img.set_pixel(x, y, deep_blue.lerp(ripple_blue, clampf(n * 1.1, 0.0, 1.0)))

	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


func _create_ground_texture() -> ImageTexture:
	var size := 256
	var noise := FastNoiseLite.new()
	noise.seed = 6421
	noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise.frequency = 0.045
	noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	noise.fractal_octaves = 4
	noise.fractal_gain = 0.48

	var raw_noise := noise.get_seamless_image(size, size, false, false)
	var img := Image.create_empty(size, size, false, Image.FORMAT_RGB8)

	var grass_dark := Color(0.21, 0.28, 0.17)
	var grass_mid := Color(0.28, 0.36, 0.21)
	var earth_soft := Color(0.34, 0.31, 0.23)

	var rng := 3191
	for y in range(size):
		for x in range(size):
			var n := raw_noise.get_pixel(x, y).r
			var c: Color
			if n < 0.58:
				c = grass_dark.lerp(grass_mid, n / 0.58)
			else:
				c = grass_mid.lerp(earth_soft, (n - 0.58) / 0.42)
			rng = _next_rng(rng)
			var grain := ((rng % 9) - 4) * 0.0055
			img.set_pixel(x, y, Color(clampf(c.r + grain, 0.0, 1.0), clampf(c.g + grain, 0.0, 1.0), clampf(c.b + grain, 0.0, 1.0)))

	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


# ==============================================================================
# Faz 1B: Renkli Porsuk Köprüleri, Hareketli Estram, Esbot/Gondol ve İkonik Mekânlar
# ==============================================================================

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


func _spawn_porsuk_bridges() -> int:
	if _bridge_segments.is_empty():
		return 0

	# Gerçekçi mat metalik turkuaz / arduvaz mavi / antrasit çelik köprü paleti (havada neon çubuk yok)
	var bridge_palette: Array[Color] = [
		Color(0.11, 0.42, 0.44), # Mat metalik turkuaz
		Color(0.18, 0.30, 0.42), # Arduvaz mavi çelik
		Color(0.22, 0.24, 0.27), # Mat antrasit çelik
	]

	var accent_mats: Array[StandardMaterial3D] = []
	for col in bridge_palette:
		var am := StandardMaterial3D.new()
		am.albedo_color = col
		am.roughness = 0.56
		am.metallic = 0.52
		accent_mats.append(am)

	var pier_mat := StandardMaterial3D.new()
	pier_mat.albedo_color = Color(0.50, 0.49, 0.46)
	pier_mat.roughness = 0.90
	pier_mat.metallic = 0.0

	var handrail_mat := StandardMaterial3D.new()
	handrail_mat.albedo_color = Color(0.76, 0.77, 0.78)
	handrail_mat.roughness = 0.48
	handrail_mat.metallic = 0.45

	var warm_strip_mat := StandardMaterial3D.new()
	warm_strip_mat.albedo_color = Color(0.95, 0.88, 0.72)
	warm_strip_mat.emission_enabled = true
	warm_strip_mat.emission = Color(1.0, 0.80, 0.44)
	warm_strip_mat.emission_energy_multiplier = 2.4 if _golden_hour_enabled else 0.0
	_moving_glow_mats.append(warm_strip_mat)

	var batches: Dictionary = {}
	var group_centers: Array[Vector2] = []
	var group_mat_ids: Array[int] = []
	var created := 0

	for seg in _bridge_segments:
		var a: Vector2 = seg["a"]
		var b: Vector2 = seg["b"]
		var seg_len := a.distance_to(b)
		if seg_len < 3.5:
			continue
		var mid := (a + b) * 0.5
		if not _point_in_bounds(mid, 10.0):
			continue

		var color_idx := -1
		for gi in range(group_centers.size()):
			if group_centers[gi].distance_to(mid) < 16.0:
				color_idx = gi
				break
		if color_idx == -1:
			color_idx = group_centers.size()
			group_centers.append(mid)
			group_mat_ids.append(color_idx % accent_mats.size())

		var accent_mat := accent_mats[group_mat_ids[color_idx]]
		var half_w := clampf(float(seg.get("half_w", 2.6)) - 0.5, 1.5, 4.8)
		var dir := (b - a) / seg_len
		var yaw := atan2(-dir.y, dir.x)
		var base_xf := Transform3D(Basis(Vector3.UP, yaw), Vector3(mid.x, 0.08, mid.y))

		var arch_span := minf(seg_len, 22.0)
		var half_span := arch_span * 0.5
		var arch_h := 1.45
		var seg_w := arch_span * 0.34
		var rib_size := Vector3(seg_w, 0.16, 0.18)

		for side: float in [-1.0, 1.0]:
			var z_off := half_w * side
			# Suya/zemine oturan beton köprü ayakları (iki uçta ve orta destek)
			for px: float in [-half_span + 0.35, 0.0, half_span - 0.35]:
				_batch_box(batches, pier_mat, Vector3(0.55, 0.90, 0.44), base_xf * Transform3D(Basis.IDENTITY, Vector3(px, -0.32, z_off)))
			# Köprü kenar beton bordür kirişi
			_batch_box(batches, pier_mat, Vector3(arch_span + 0.2, 0.24, 0.28), base_xf * Transform3D(Basis.IDENTITY, Vector3(0.0, 0.12, z_off)))
			# Mat metalik korkuluk alt/üst çerçevesi ve dikmeler
			_batch_box(batches, accent_mat, Vector3(arch_span, 0.08, 0.12), base_xf * Transform3D(Basis.IDENTITY, Vector3(0.0, 0.34, z_off)))
			_batch_box(batches, handrail_mat, Vector3(arch_span + 0.1, 0.09, 0.20), base_xf * Transform3D(Basis.IDENTITY, Vector3(0.0, 0.98, z_off)))
			_batch_box(batches, warm_strip_mat, Vector3(arch_span * 0.92, 0.04, 0.06), base_xf * Transform3D(Basis.IDENTITY, Vector3(0.0, 0.90, z_off * 0.96)))
			var post_count := maxi(4, int(arch_span / 2.2))
			for pi in range(post_count + 1):
				var t := float(pi) / float(post_count)
				var px := lerpf(-half_span + 0.15, half_span - 0.15, t)
				_batch_box(batches, accent_mat, Vector3(0.10, 0.78, 0.12), base_xf * Transform3D(Basis.IDENTITY, Vector3(px, 0.60, z_off)))
			# Ayaklara oturan çelik kemer kaburgaları ve düşey askı çubukları
			_batch_box(batches, accent_mat, rib_size, base_xf * Transform3D(Basis(Vector3.BACK, deg_to_rad(24.0)), Vector3(-arch_span * 0.29, 0.96 + arch_h * 0.32, z_off)))
			_batch_box(batches, accent_mat, rib_size, base_xf * Transform3D(Basis.IDENTITY, Vector3(0.0, 0.96 + arch_h * 0.66, z_off)))
			_batch_box(batches, accent_mat, rib_size, base_xf * Transform3D(Basis(Vector3.BACK, deg_to_rad(-24.0)), Vector3(arch_span * 0.29, 0.96 + arch_h * 0.32, z_off)))
			for hx: float in [-arch_span * 0.20, 0.0, arch_span * 0.20]:
				var hanger_h := arch_h * (0.64 if absf(hx) < 0.1 else 0.44)
				_batch_box(batches, accent_mat, Vector3(0.07, hanger_h, 0.07), base_xf * Transform3D(Basis.IDENTITY, Vector3(hx, 0.96 + hanger_h * 0.5, z_off)))

		created += 1

	if created > 0:
		var bridges_mi := MeshInstance3D.new()
		bridges_mi.name = "PorsukKopruleri"
		bridges_mi.mesh = _commit_batches_to_mesh(batches)
		bridges_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(bridges_mi)

	return created


func _build_cumulative_lengths(pts: PackedVector2Array) -> PackedFloat32Array:
	var cum := PackedFloat32Array()
	cum.resize(pts.size())
	var acc := 0.0
	cum[0] = 0.0
	for i in range(1, pts.size()):
		acc += pts[i - 1].distance_to(pts[i])
		cum[i] = acc
	return cum


func _sample_path_at_distance(pts: PackedVector2Array, cum_lens: PackedFloat32Array, dist: float) -> Array:
	var count := pts.size()
	if count == 0:
		return [Vector2.ZERO, Vector2.RIGHT]
	if count == 1:
		return [pts[0], Vector2.RIGHT]
	if dist <= 0.0:
		return [pts[0], (pts[1] - pts[0]).normalized()]
	var total := cum_lens[count - 1]
	if dist >= total:
		return [pts[count - 1], (pts[count - 1] - pts[count - 2]).normalized()]

	for i in range(count - 1):
		if dist <= cum_lens[i + 1]:
			var seg_len := maxf(cum_lens[i + 1] - cum_lens[i], 0.0001)
			var t := (dist - cum_lens[i]) / seg_len
			var pos := pts[i].lerp(pts[i + 1], t)
			var tan_dir := (pts[i + 1] - pts[i]).normalized()
			return [pos, tan_dir]

	return [pts[count - 1], (pts[count - 1] - pts[count - 2]).normalized()]


func _spawn_estram_trams(map_trams: Array[PackedVector2Array]) -> int:
	if map_trams.is_empty():
		return 0

	# Yeterince uzun tramvay hatlarını seç
	var valid_tracks: Array[PackedVector2Array] = []
	for track in map_trams:
		if track.size() < 2:
			continue
		var cum := _build_cumulative_lengths(track)
		if cum[cum.size() - 1] >= 45.0:
			valid_tracks.append(track)

	if valid_tracks.is_empty():
		return 0

	var trams_root := Node3D.new()
	trams_root.name = "HareketliEstram"
	add_child(trams_root)

	var spawn_specs := [
		{"track_idx": 0, "phase": 0.14, "dir": 1.0, "speed": 7.6},
		{"track_idx": 1 % valid_tracks.size(), "phase": 0.62, "dir": -1.0, "speed": 7.2},
		{"track_idx": 0, "phase": 0.82, "dir": -1.0, "speed": 7.8},
	]

	var spawned := 0
	for i in range(spawn_specs.size()):
		var spec: Dictionary = spawn_specs[i]
		var pts: PackedVector2Array = valid_tracks[int(spec["track_idx"])]
		var cum := _build_cumulative_lengths(pts)
		var total_len := cum[cum.size() - 1]
		var start_dist := total_len * float(spec["phase"])
		var tram_node := _create_estram_node("Estram_%d" % (i + 1))
		trams_root.add_child(tram_node)

		var sample := _sample_path_at_distance(pts, cum, start_dist)
		var p2: Vector2 = sample[0]
		var t2: Vector2 = sample[1] * float(spec["dir"])
		tram_node.position = Vector3(p2.x, 0.16, p2.y)
		if t2.length_squared() > 0.0001:
			tram_node.rotation.y = atan2(t2.x, t2.y)

		_movers.append({
			"node": tram_node,
			"pts": pts,
			"cum_lens": cum,
			"total_len": total_len,
			"dist": start_dist,
			"dir": float(spec["dir"]),
			"speed": float(spec["speed"]),
			"base_y": 0.16,
			"bob_amp": 0.0,
			"bob_phase": 0.0,
		})
		spawned += 1

	return spawned


func _try_instantiate_estram_glb() -> Node3D:
	var estram_path := AssetRegistry.find_model_slot("res://assets/vehicles", "estram")
	if estram_path.is_empty():
		return null
	return AssetRegistry.instantiate_normalized(estram_path, 17.0, true, false, true)


func _get_or_create_shared_estram_mesh() -> ArrayMesh:
	if _shared_estram_mesh != null:
		return _shared_estram_mesh

	var white_mat := StandardMaterial3D.new()
	white_mat.albedo_color = Color(0.95, 0.96, 0.97)
	white_mat.roughness = 0.30

	var red_mat := StandardMaterial3D.new()
	red_mat.albedo_color = Color(0.84, 0.14, 0.16)
	red_mat.roughness = 0.34

	var orange_mat := StandardMaterial3D.new()
	orange_mat.albedo_color = Color(0.96, 0.50, 0.10)
	orange_mat.roughness = 0.36

	var dark_mat := StandardMaterial3D.new()
	dark_mat.albedo_color = Color(0.14, 0.15, 0.17)
	dark_mat.roughness = 0.55

	var glass_mat := StandardMaterial3D.new()
	glass_mat.albedo_color = Color(0.10, 0.16, 0.22)
	glass_mat.roughness = 0.16
	glass_mat.metallic = 0.35
	glass_mat.emission_enabled = true
	glass_mat.emission = Color(1.0, 0.80, 0.44)
	glass_mat.emission_energy_multiplier = 2.4 if _golden_hour_enabled else 0.18
	_moving_glow_mats.append(glass_mat)

	var led_mat := StandardMaterial3D.new()
	led_mat.albedo_color = Color(1.0, 0.72, 0.18)
	led_mat.emission_enabled = true
	led_mat.emission = Color(1.0, 0.68, 0.14)
	led_mat.emission_energy_multiplier = 2.6

	var headlight_mat := StandardMaterial3D.new()
	headlight_mat.albedo_color = Color(1.0, 0.96, 0.82)
	headlight_mat.emission_enabled = true
	headlight_mat.emission = Color(1.0, 0.90, 0.62)
	headlight_mat.emission_energy_multiplier = 3.4 if _golden_hour_enabled else 1.8
	_moving_glow_mats.append(headlight_mat)

	var batches: Dictionary = {}

	# 3 körüklü Estram vagonu tek çok-yüzeyli ArrayMesh içinde
	for car_z: float in [-5.4, 0.0, 5.4]:
		var car_len := 4.8 if absf(car_z) > 1.0 else 4.2
		_batch_box(batches, white_mat, Vector3(2.28, 2.52, car_len), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.62, car_z)))
		_batch_box(batches, red_mat, Vector3(2.34, 0.62, car_len + 0.04), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.72, car_z)))
		_batch_box(batches, orange_mat, Vector3(2.36, 0.16, car_len + 0.06), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.12, car_z)))
		_batch_box(batches, glass_mat, Vector3(2.34, 1.04, car_len - 0.36), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.92, car_z)))
		for pillar_off: float in [-1.2, 0.0, 1.2]:
			_batch_box(batches, white_mat, Vector3(2.36, 1.06, 0.14), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.92, car_z + pillar_off)))
		_batch_box(batches, dark_mat, Vector3(1.86, 0.36, car_len - 0.6), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.22, car_z)))
		_batch_box(batches, white_mat, Vector3(1.55, 0.20, car_len * 0.55), Transform3D(Basis.IDENTITY, Vector3(0.0, 2.98, car_z)))

	for jz: float in [-2.55, 2.55]:
		_batch_box(batches, dark_mat, Vector3(2.06, 2.38, 0.88), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.56, jz)))

	# Orta vagon üstünde açılı elmas pantograf
	_batch_box(batches, dark_mat, Vector3(1.10, 0.12, 1.10), Transform3D(Basis.IDENTITY, Vector3(0.0, 3.12, 0.0)))
	_batch_box(batches, dark_mat, Vector3(0.08, 0.08, 1.35), Transform3D(Basis(Vector3.RIGHT, deg_to_rad(-34.0)), Vector3(0.0, 3.55, -0.35)))
	_batch_box(batches, dark_mat, Vector3(0.08, 0.08, 1.35), Transform3D(Basis(Vector3.RIGHT, deg_to_rad(34.0)), Vector3(0.0, 3.55, 0.35)))
	_batch_box(batches, dark_mat, Vector3(1.55, 0.06, 0.14), Transform3D(Basis.IDENTITY, Vector3(0.0, 3.96, 0.0)))

	# Eğimli ön/arka kokpit camları + LED hat tabelası + farlar
	for end_sign: float in [1.0, -1.0]:
		var nose_z := end_sign * 7.85
		_batch_box(batches, red_mat, Vector3(2.24, 0.92, 0.58), Transform3D(Basis(Vector3.RIGHT, deg_to_rad(end_sign * 10.0)), Vector3(0.0, 0.84, nose_z)))
		_batch_box(batches, glass_mat, Vector3(2.14, 1.24, 0.16), Transform3D(Basis(Vector3.RIGHT, deg_to_rad(-end_sign * 18.0)), Vector3(0.0, 1.90, nose_z + end_sign * 0.08)))
		_batch_box(batches, led_mat, Vector3(1.24, 0.20, 0.10), Transform3D(Basis.IDENTITY, Vector3(0.0, 2.58, nose_z - end_sign * 0.06)))
		for lx: float in [-0.72, 0.72]:
			_batch_box(batches, headlight_mat, Vector3(0.32, 0.20, 0.10), Transform3D(Basis.IDENTITY, Vector3(lx, 0.86, nose_z + end_sign * 0.28)))

	_shared_estram_mesh = _commit_batches_to_mesh(batches)
	return _shared_estram_mesh


func _create_estram_node(tram_name: String) -> Node3D:
	var root := Node3D.new()
	root.name = tram_name

	# res://assets/vehicles/estram.glb varsa otomatik kullan
	var custom_glb := _try_instantiate_estram_glb()
	if custom_glb != null:
		root.add_child(custom_glb)
		return root

	var mi := MeshInstance3D.new()
	mi.name = "EstramMesh"
	mi.mesh = _get_or_create_shared_estram_mesh()
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(mi)
	return root


func _add_tram_box(parent: Node3D, bsize: Vector3, pos: Vector3, mat: Material) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = bsize
	mi.mesh = bm
	mi.material_override = mat
	mi.position = pos
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	return mi


func _spawn_porsuk_boats() -> int:
	if _porsuk_centerline.size() < 4:
		return 0

	var pts := _porsuk_centerline
	var cum := _build_cumulative_lengths(pts)
	var total_len := cum[cum.size() - 1]
	if total_len < 30.0:
		return 0

	var boats_root := Node3D.new()
	boats_root.name = "PorsukTekneleri"
	add_child(boats_root)

	# 1) "Nasrettin Hoca" Esbotu
	var esbot := _create_esbot_node()
	boats_root.add_child(esbot)
	var esbot_dist := total_len * 0.32
	var s1 := _sample_path_at_distance(pts, cum, esbot_dist)
	esbot.position = Vector3((s1[0] as Vector2).x, 0.08, (s1[0] as Vector2).y)
	esbot.rotation.y = atan2((s1[1] as Vector2).x, (s1[1] as Vector2).y)
	_movers.append({
		"node": esbot,
		"pts": pts,
		"cum_lens": cum,
		"total_len": total_len,
		"dist": esbot_dist,
		"dir": 1.0,
		"speed": 2.4,
		"base_y": 0.08,
		"bob_amp": 0.03,
		"bob_phase": 0.0,
	})

	# 2) Porsuk Gondolu
	var gondol := _create_gondola_node()
	boats_root.add_child(gondol)
	var gondol_dist := total_len * 0.68
	var s2 := _sample_path_at_distance(pts, cum, gondol_dist)
	gondol.position = Vector3((s2[0] as Vector2).x, 0.07, (s2[0] as Vector2).y)
	gondol.rotation.y = atan2(-(s2[1] as Vector2).x, -(s2[1] as Vector2).y)
	_movers.append({
		"node": gondol,
		"pts": pts,
		"cum_lens": cum,
		"total_len": total_len,
		"dist": gondol_dist,
		"dir": -1.0,
		"speed": 1.75,
		"base_y": 0.07,
		"bob_amp": 0.025,
		"bob_phase": 2.1,
	})

	return 2


func _create_esbot_node() -> Node3D:
	var root := Node3D.new()
	root.name = "Esbot_NasrettinHoca"

	var custom_boat := AssetRegistry.find_model_slot("res://assets/vehicles", "sazova_duck_boat")
	if not custom_boat.is_empty():
		var inst := AssetRegistry.instantiate_normalized(custom_boat, 6.2, true, false, true)
		if inst != null:
			root.add_child(inst)
			return root

	var hull_mat := StandardMaterial3D.new()
	hull_mat.albedo_color = Color(0.95, 0.96, 0.98)
	hull_mat.roughness = 0.35

	var blue_mat := StandardMaterial3D.new()
	blue_mat.albedo_color = Color(0.10, 0.50, 0.78)
	blue_mat.roughness = 0.38

	var cabin_glass := StandardMaterial3D.new()
	cabin_glass.albedo_color = Color(1.0, 0.92, 0.72)
	cabin_glass.emission_enabled = true
	cabin_glass.emission = Color(1.0, 0.80, 0.44)
	cabin_glass.emission_energy_multiplier = 3.2 if _golden_hour_enabled else 1.25
	_moving_glow_mats.append(cabin_glass)

	var batches: Dictionary = {}
	_batch_box(batches, hull_mat, Vector3(2.2, 0.62, 6.4), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.32, 0.0)))
	_batch_box(batches, blue_mat, Vector3(2.28, 0.22, 6.46), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.48, 0.0)))
	_batch_box(batches, cabin_glass, Vector3(1.88, 0.92, 4.3), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.06, -0.15)))
	_batch_box(batches, hull_mat, Vector3(2.04, 0.14, 4.8), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.58, -0.1)))

	var mi := MeshInstance3D.new()
	mi.name = "EsbotMesh"
	mi.mesh = _commit_batches_to_mesh(batches)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(mi)

	var lbl := Label3D.new()
	lbl.text = "Nasrettin Hoca"
	lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	lbl.position = Vector3(0.0, 2.25, 0.0)
	lbl.pixel_size = 0.0055
	lbl.font_size = 34
	lbl.outline_size = 10
	lbl.modulate = Color(0.92, 0.98, 1.0)
	lbl.outline_modulate = Color(0.06, 0.20, 0.34)
	lbl.visibility_range_end = 85.0
	root.add_child(lbl)

	return root


func _try_load_prop_glb(glb_path: String, target_len: float) -> Node3D:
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
	if has_any and aabb.size.length() > 0.05:
		var raw_len := maxf(aabb.size.x, aabb.size.z)
		var sf := target_len / maxf(raw_len, 0.05)
		loaded.scale = Vector3(sf, sf, sf)
		loaded.position.y = -aabb.position.y * sf
	return wrapper


func _create_gondola_node() -> Node3D:
	var root := Node3D.new()
	root.name = "PorsukGondol"

	# assets/vehicles/porsuk_gondol veya assets/props/gondol.glb varsa otomatik yükle
	var gondol_path := AssetRegistry.find_model_slot("res://assets/vehicles", "porsuk_gondol")
	if gondol_path.is_empty():
		gondol_path = AssetRegistry.find_model_slot("res://assets/props", "gondol")
	if not gondol_path.is_empty():
		var custom_gondol := AssetRegistry.instantiate_normalized(gondol_path, 4.8, true, false, true)
		if custom_gondol != null:
			root.add_child(custom_gondol)
			return root

	var dark_wood := StandardMaterial3D.new()
	dark_wood.albedo_color = Color(0.14, 0.10, 0.09)
	dark_wood.roughness = 0.32

	var velvet := StandardMaterial3D.new()
	velvet.albedo_color = Color(0.78, 0.14, 0.18)
	velvet.roughness = 0.78

	var white_tente := StandardMaterial3D.new()
	white_tente.albedo_color = Color(0.97, 0.95, 0.92)
	white_tente.roughness = 0.75

	var gold := StandardMaterial3D.new()
	gold.albedo_color = Color(0.88, 0.72, 0.28)
	gold.metallic = 0.75
	gold.roughness = 0.30

	var lantern_mat := StandardMaterial3D.new()
	lantern_mat.albedo_color = Color(1.0, 0.90, 0.65)
	lantern_mat.emission_enabled = true
	lantern_mat.emission = Color(1.0, 0.76, 0.34)
	lantern_mat.emission_energy_multiplier = 3.5 if _golden_hour_enabled else 1.5
	_moving_glow_mats.append(lantern_mat)

	var batches: Dictionary = {}
	_batch_box(batches, dark_wood, Vector3(1.18, 0.44, 4.8), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.22, 0.0)))
	_batch_box(batches, gold, Vector3(0.28, 0.92, 0.45), Transform3D(Basis(Vector3.RIGHT, deg_to_rad(20.0)), Vector3(0.0, 0.66, 2.38)))
	_batch_box(batches, dark_wood, Vector3(0.32, 0.68, 0.40), Transform3D(Basis(Vector3.RIGHT, deg_to_rad(-18.0)), Vector3(0.0, 0.56, -2.32)))
	_batch_box(batches, velvet, Vector3(0.90, 0.34, 1.55), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.48, -0.15)))

	for px: float in [-0.50, 0.50]:
		for pz: float in [-0.95, 0.65]:
			_batch_box(batches, gold, Vector3(0.05, 1.25, 0.05), Transform3D(Basis.IDENTITY, Vector3(px, 1.05, pz)))
	for si in range(5):
		var z_slat := -0.85 + float(si) * 0.35
		_batch_box(batches, velvet if (si % 2 == 0) else white_tente, Vector3(1.22, 0.08, 0.35), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.68, z_slat)))

	_batch_box(batches, lantern_mat, Vector3(0.18, 0.24, 0.18), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.96, 2.02)))
	_batch_box(batches, lantern_mat, Vector3(0.16, 0.20, 0.16), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.54, 0.72)))

	var mi := MeshInstance3D.new()
	mi.name = "GondolMesh"
	mi.mesh = _commit_batches_to_mesh(batches)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(mi)

	return root


func _spawn_landmarks_and_cafes(
	named_buildings: Array[Dictionary],
	building_polys: Array[PackedVector2Array],
	building_aabbs: Array[Rect2],
	blocked_segments: Array[Dictionary],
	bench_positions: Array[Vector2]
) -> Array[Dictionary]:
	var root := Node3D.new()
	root.name = "IkonikMekanlar"
	add_child(root)

	# Gerçek Eskişehir koordinatları (OSM etiketinde varsa doğrudan o binaya/caddeye kilitlenir)
	var espark_pos := _latlon_to_xz(39.7824, 30.5104)
	var espark_y := 16.5
	var kanatli_pos := _latlon_to_xz(39.7782, 30.5136)
	var kanatli_y := 15.5
	var doktorlar_pos := _latlon_to_xz(39.7793, 30.5122)
	var adalar_pos := _latlon_to_xz(39.7768, 30.5112)

	for nb in named_buildings:
		var low := str(nb["name"]).to_lower()
		var c: Vector2 = nb["center"]
		var h: float = float(nb["height"])
		if low.contains("espark"):
			espark_pos = c
			espark_y = h + 3.2
		elif low.contains("kanat"):
			kanatli_pos = c
			kanatli_y = h + 3.2

	for ns in _named_streets:
		var low := str(ns["name"]).to_lower()
		if low.contains("ismet") or low.contains("doktorlar"):
			var mid: Vector2 = (ns["a"] + ns["b"]) * 0.5
			if _point_in_bounds(mid, -20.0):
				doktorlar_pos = mid
				break

	if _porsuk_centerline.size() > 2:
		var target_adalar := _latlon_to_xz(39.7768, 30.5112)
		var best_p := adalar_pos
		var best_d := INF
		for p in _porsuk_centerline:
			var d := p.distance_squared_to(target_adalar)
			if d < best_d:
				best_d = d
				best_p = p
		adalar_pos = find_nearest_dry_position(best_p + Vector2(0.0, -12.0))

	var landmarks_def := [
		{"name": "ESPARK AVM", "short": "Espark", "pos": espark_pos, "y": espark_y, "color": Color(1.0, 0.62, 0.18)},
		{"name": "KANATLI AVM", "short": "Kanatlı", "pos": kanatli_pos, "y": kanatli_y, "color": Color(0.26, 0.84, 0.88)},
		{"name": "DOKTORLAR CADDESİ", "short": "Doktorlar", "pos": doktorlar_pos, "y": 6.8, "color": Color(1.0, 0.82, 0.34)},
		{"name": "ADALAR", "short": "Adalar", "pos": adalar_pos, "y": 5.8, "color": Color(0.24, 0.82, 0.72)},
	]

	var map_landmarks: Array[Dictionary] = []
	for lm in landmarks_def:
		var p: Vector2 = lm["pos"]
		var col: Color = lm["color"]
		_create_landmark_sign(root, str(lm["name"]), p, float(lm["y"]), col)
		map_landmarks.append({
			"name": str(lm["short"]),
			"pos": p,
			"color": col,
		})

	# Espark AVM, Haller Gençlik Merkezi ve Kanatlı AVM özel mimari silüetleri (assets/landmarks/*.glb varsa otomatik yerini alır)
	_build_espark_hero(root, espark_pos, maxf(espark_y - 3.2, 13.5))
	var haller_pos := _latlon_to_xz(39.7812, 30.5082)
	_build_haller_hero(root, haller_pos)
	_build_kanatli_hero(root, kanatli_pos, maxf(kanatli_y - 3.2, 13.0))

	# Diğer ikonik Eskişehir yapı yuvaları (assets/landmarks/: masal_satosu, adalar_bridge, odunpazari_house, tram_stop, clock_tower)
	var extra_landmarks := [
		{"slot": "masal_satosu", "pos": _latlon_to_xz(39.7760, 30.5072), "size": 18.0},
		{"slot": "adalar_bridge", "pos": adalar_pos + Vector2(0.0, 9.0), "size": 14.0},
		{"slot": "odunpazari_house", "pos": _latlon_to_xz(39.7764, 30.5130), "size": 9.5},
		{"slot": "tram_stop", "pos": doktorlar_pos + Vector2(-8.0, 2.0), "size": 4.2},
		{"slot": "clock_tower", "pos": doktorlar_pos + Vector2(6.0, -4.0), "size": 11.0},
	]
	for el in extra_landmarks:
		var slot_name := str(el["slot"])
		var mpath := AssetRegistry.find_model_slot("res://assets/landmarks", slot_name)
		if not mpath.is_empty():
			var inst := AssetRegistry.instantiate_normalized(mpath, float(el["size"]), false, false, true)
			if inst != null:
				var ep: Vector2 = el["pos"]
				inst.name = "LandmarkGLB_" + slot_name
				inst.position = Vector3(ep.x, 0.0, ep.y)
				root.add_child(inst)

	# Adalar ve Doktorlar hattına sıcak ışıklı kafe / çiğbörekçi tenteleri
	var cafe_spots := [
		{"label": "Porsuk Kafe", "pos": adalar_pos + Vector2(-12.0, -3.0), "yaw": 0.15, "stripe": Color(0.14, 0.64, 0.66)},
		{"label": "Çiğbörekçi", "pos": adalar_pos + Vector2(11.0, -4.0), "yaw": -0.15, "stripe": Color(0.84, 0.24, 0.22)},
		{"label": "Adalar Çay Evi", "pos": adalar_pos + Vector2(28.0, -6.0), "yaw": -0.25, "stripe": Color(0.90, 0.56, 0.16)},
		{"label": "Doktorlar Kafe", "pos": doktorlar_pos + Vector2(-10.0, 6.0), "yaw": 1.4, "stripe": Color(0.80, 0.26, 0.26)},
		{"label": "Eskişehir Çiğbörek", "pos": doktorlar_pos + Vector2(10.0, -7.0), "yaw": -1.4, "stripe": Color(0.16, 0.58, 0.62)},
	]
	for i in range(cafe_spots.size()):
		var cs: Dictionary = cafe_spots[i]
		var base_p: Vector2 = cs["pos"]
		var final_p := _find_clear_cafe_spot(base_p, building_polys, building_aabbs, blocked_segments, bench_positions)
		if final_p != Vector2.INF:
			_create_cafe_awning(root, "KafeTente_%d" % (i + 1), str(cs["label"]), final_p, float(cs["yaw"]), cs["stripe"])

	return map_landmarks


func _find_clear_cafe_spot(
	origin: Vector2,
	building_polys: Array[PackedVector2Array],
	building_aabbs: Array[Rect2],
	blocked_segments: Array[Dictionary],
	bench_positions: Array[Vector2]
) -> Vector2:
	var offsets := [
		Vector2.ZERO,
		Vector2(4, 0), Vector2(-4, 0), Vector2(0, 4), Vector2(0, -4),
		Vector2(8, 4), Vector2(-8, -4), Vector2(6, -6), Vector2(-6, 6),
	]
	for off: Vector2 in offsets:
		var cand := origin + off
		if not _point_in_bounds(cand, -6.0):
			continue
		if _raw_point_in_water(cand):
			continue
		var near_bench := false
		for bp in bench_positions:
			if cand.distance_squared_to(bp) < 12.0:
				near_bench = true
				break
		if near_bench:
			continue
		if not _is_point_blocked(cand, 1.4, building_polys, building_aabbs, _water_polys, _water_aabbs, blocked_segments):
			return cand
	return Vector2.INF


func _create_landmark_sign(parent: Node3D, title: String, pos_xz: Vector2, height_y: float, accent: Color) -> void:
	var holder := Node3D.new()
	holder.name = "Tabela_" + title.replace(" ", "_")
	holder.position = Vector3(pos_xz.x, height_y, pos_xz.y)
	parent.add_child(holder)

	if _landmark_post_mat == null:
		_landmark_post_mat = StandardMaterial3D.new()
		_landmark_post_mat.albedo_color = Color(0.14, 0.16, 0.19)
		_landmark_post_mat.roughness = 0.5

	var glow_mat := StandardMaterial3D.new()
	glow_mat.albedo_color = accent
	glow_mat.emission_enabled = true
	glow_mat.emission = accent
	glow_mat.emission_energy_multiplier = 2.4 if _golden_hour_enabled else 1.4
	_moving_glow_mats.append(glow_mat)

	var batches: Dictionary = {}
	_batch_box(batches, _landmark_post_mat, Vector3(0.22, 2.8, 0.22), Transform3D(Basis.IDENTITY, Vector3(0.0, -1.6, 0.0)))
	_batch_box(batches, glow_mat, Vector3(3.6, 0.14, 0.24), Transform3D(Basis.IDENTITY, Vector3(0.0, -0.35, 0.0)))

	var mi := MeshInstance3D.new()
	mi.mesh = _commit_batches_to_mesh(batches)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	holder.add_child(mi)

	var lbl := Label3D.new()
	lbl.text = title
	lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	lbl.position = Vector3(0.0, 0.45, 0.0)
	lbl.pixel_size = 0.011
	lbl.font_size = 56
	lbl.outline_size = 16
	lbl.modulate = Color(1.0, 0.99, 0.94)
	lbl.outline_modulate = accent.darkened(0.55)
	lbl.shaded = false
	lbl.visibility_range_end = 260.0
	holder.add_child(lbl)


func _create_cafe_awning(parent: Node3D, node_name: String, label_text: String, pos_xz: Vector2, yaw: float, stripe_color: Color) -> void:
	var cafe := Node3D.new()
	cafe.name = node_name
	cafe.position = Vector3(pos_xz.x, 0.0, pos_xz.y)
	cafe.rotation.y = yaw
	parent.add_child(cafe)

	if _cafe_post_mat == null:
		_cafe_post_mat = StandardMaterial3D.new()
		_cafe_post_mat.albedo_color = Color(0.15, 0.26, 0.24)
		_cafe_post_mat.roughness = 0.55
	if _cafe_cream_mat == null:
		_cafe_cream_mat = StandardMaterial3D.new()
		_cafe_cream_mat.albedo_color = Color(0.97, 0.94, 0.88)
		_cafe_cream_mat.roughness = 0.82
	if _cafe_glow_mat == null:
		_cafe_glow_mat = StandardMaterial3D.new()
		_cafe_glow_mat.albedo_color = Color(1.0, 0.90, 0.68)
		_cafe_glow_mat.emission_enabled = true
		_cafe_glow_mat.emission = Color(1.0, 0.76, 0.36)
		_cafe_glow_mat.emission_energy_multiplier = 3.2 if _golden_hour_enabled else 1.35
		_moving_glow_mats.append(_cafe_glow_mat)

	var stripe_mat := StandardMaterial3D.new()
	stripe_mat.albedo_color = stripe_color
	stripe_mat.roughness = 0.78

	var batches: Dictionary = {}
	for px: float in [-1.65, 1.65]:
		for pz: float in [-1.05, 1.05]:
			_batch_box(batches, _cafe_post_mat, Vector3(0.10, 2.55, 0.10), Transform3D(Basis.IDENTITY, Vector3(px, 1.275, pz)))

	var slat_basis := Basis(Vector3.RIGHT, deg_to_rad(10.0))
	for s_idx in range(5):
		var mat_s: Material = stripe_mat if (s_idx % 2 == 0) else _cafe_cream_mat
		_batch_box(batches, mat_s, Vector3(0.72, 0.10, 2.45), Transform3D(slat_basis, Vector3(-1.44 + float(s_idx) * 0.72, 2.60, 0.0)))

	_batch_box(batches, _cafe_glow_mat, Vector3(3.1, 0.10, 0.14), Transform3D(Basis.IDENTITY, Vector3(0.0, 2.38, 0.95)))
	_batch_box(batches, _cafe_cream_mat, Vector3(2.4, 0.95, 0.65), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.475, -0.55)))

	var mi := MeshInstance3D.new()
	mi.name = "CafeAwningMesh"
	mi.mesh = _commit_batches_to_mesh(batches)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	cafe.add_child(mi)

	var lbl := Label3D.new()
	lbl.text = label_text
	lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	lbl.position = Vector3(0.0, 3.25, 0.0)
	lbl.pixel_size = 0.0052
	lbl.font_size = 34
	lbl.outline_size = 10
	lbl.modulate = Color(1.0, 0.96, 0.86)
	lbl.outline_modulate = Color(0.18, 0.12, 0.08)
	lbl.shaded = false
	lbl.visibility_range_end = 85.0
	cafe.add_child(lbl)


func _build_espark_hero(parent: Node3D, center_xz: Vector2, height_m: float) -> void:
	var espark := Node3D.new()
	espark.name = "EsparkAVM_Hero"
	espark.position = Vector3(center_xz.x, 0.0, center_xz.y)
	parent.add_child(espark)

	# assets/landmarks/espark.glb/.gltf/.obj varsa kutu yapının yerini otomatik al
	var custom_espark := AssetRegistry.find_model_slot("res://assets/landmarks", "espark")
	if not custom_espark.is_empty():
		var espark_glb := AssetRegistry.instantiate_normalized(custom_espark, maxf(height_m, 15.0), false, false, true)
		if espark_glb != null:
			espark.add_child(espark_glb)
			return

	var anthracite_mat := StandardMaterial3D.new()
	anthracite_mat.albedo_color = Color(0.16, 0.18, 0.21)
	anthracite_mat.roughness = 0.36
	anthracite_mat.metallic = 0.62

	var dark_glass_mat := StandardMaterial3D.new()
	dark_glass_mat.albedo_color = Color(0.10, 0.15, 0.22)
	dark_glass_mat.roughness = 0.14
	dark_glass_mat.metallic = 0.48
	dark_glass_mat.emission_enabled = true
	dark_glass_mat.emission = Color(1.0, 0.82, 0.56)
	dark_glass_mat.emission_energy_multiplier = 1.6 if _golden_hour_enabled else 0.22
	_moving_glow_mats.append(dark_glass_mat)

	var magenta_neon := StandardMaterial3D.new()
	magenta_neon.albedo_color = Color(1.0, 0.16, 0.68)
	magenta_neon.emission_enabled = true
	magenta_neon.emission = Color(1.0, 0.14, 0.66)
	magenta_neon.emission_energy_multiplier = 3.8 if _golden_hour_enabled else 1.8
	_moving_glow_mats.append(magenta_neon)

	var purple_glass := StandardMaterial3D.new()
	purple_glass.albedo_color = Color(0.56, 0.16, 0.54)
	purple_glass.roughness = 0.18
	purple_glass.metallic = 0.30
	purple_glass.emission_enabled = true
	purple_glass.emission = Color(0.84, 0.22, 0.72)
	purple_glass.emission_energy_multiplier = 2.6 if _golden_hour_enabled else 0.9
	_moving_glow_mats.append(purple_glass)

	var warm_spot := StandardMaterial3D.new()
	warm_spot.albedo_color = Color(1.0, 0.95, 0.80)
	warm_spot.emission_enabled = true
	warm_spot.emission = Color(1.0, 0.86, 0.56)
	warm_spot.emission_energy_multiplier = 3.6 if _golden_hour_enabled else 1.5
	_moving_glow_mats.append(warm_spot)

	var column_mat := StandardMaterial3D.new()
	column_mat.albedo_color = Color(0.76, 0.78, 0.80)
	column_mat.roughness = 0.35
	column_mat.metallic = 0.55

	var black_frame := StandardMaterial3D.new()
	black_frame.albedo_color = Color(0.11, 0.12, 0.14)
	black_frame.roughness = 0.55

	var plaza_light := StandardMaterial3D.new()
	plaza_light.albedo_color = Color(0.80, 0.78, 0.74)
	plaza_light.roughness = 0.92
	plaza_light.metallic_specular = 0.05

	var plaza_stripe := StandardMaterial3D.new()
	plaza_stripe.albedo_color = Color(0.56, 0.55, 0.54)
	plaza_stripe.roughness = 0.92
	plaza_stripe.metallic_specular = 0.05

	var orange_dot := StandardMaterial3D.new()
	orange_dot.albedo_color = Color(1.0, 0.46, 0.08)
	orange_dot.emission_enabled = true
	orange_dot.emission = Color(1.0, 0.44, 0.06)
	orange_dot.emission_energy_multiplier = 2.6 if _golden_hour_enabled else 1.5
	_moving_glow_mats.append(orange_dot)

	var terrace_glass := StandardMaterial3D.new()
	terrace_glass.albedo_color = Color(0.68, 0.80, 0.88, 0.28)
	terrace_glass.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	terrace_glass.roughness = 0.16

	var h := clampf(height_m, 13.5, 17.5)
	var batches: Dictionary = {}

	# Çizgili taş ön meydan
	_batch_box(batches, plaza_light, Vector3(42.0, 0.06, 26.0), Transform3D(Basis.IDENTITY, Vector3(0.0, Y_FOOTWAY_BASE + 0.014, 24.0)))
	for sz: float in [14.0, 18.0, 22.0, 26.0, 30.0, 34.0]:
		_batch_box(batches, plaza_stripe, Vector3(41.6, 0.065, 0.9), Transform3D(Basis.IDENTITY, Vector3(0.0, Y_FOOTWAY_BASE + 0.017, sz)))

	# Koyu antrasit üst cephe + 2 katlı geniş cam vitrin + siyah dikmeler
	_batch_box(batches, anthracite_mat, Vector3(32.0, h - 6.8, 13.5), Transform3D(Basis.IDENTITY, Vector3(0.0, 6.8 + (h - 6.8) * 0.5, 4.0)))
	_batch_box(batches, dark_glass_mat, Vector3(31.2, 6.8, 12.8), Transform3D(Basis.IDENTITY, Vector3(0.0, 3.4, 4.2)))
	for mx: float in [-14.0, -7.0, 0.0, 7.0, 14.0]:
		_batch_box(batches, black_frame, Vector3(0.32, 6.9, 0.35), Transform3D(Basis.IDENTITY, Vector3(mx, 3.45, 10.65)))

	# Parlak pembe/magenta neon ışık şeridi + mor-pembe ışıklı cam bant
	_batch_box(batches, magenta_neon, Vector3(32.5, 0.36, 0.36), Transform3D(Basis.IDENTITY, Vector3(0.0, 7.25, 10.82)))
	_batch_box(batches, purple_glass, Vector3(32.3, 1.85, 0.24), Transform3D(Basis.IDENTITY, Vector3(0.0, 8.45, 10.78)))
	_batch_box(batches, magenta_neon, Vector3(32.5, 0.26, 0.34), Transform3D(Basis.IDENTITY, Vector3(0.0, 9.52, 10.82)))

	# Sol üst turuncu logo noktası + sağ üst renkli AVM marka tabelaları
	_batch_box(batches, orange_dot, Vector3(1.1, 1.1, 0.25), Transform3D(Basis.IDENTITY, Vector3(-14.6, h - 1.9, 10.85)))
	var brand_colors: Array[Color] = [
		Color(0.92, 0.16, 0.18),
		Color(0.98, 0.50, 0.10),
		Color(0.98, 0.80, 0.14),
	]
	for bi in range(brand_colors.size()):
		var bmat := StandardMaterial3D.new()
		bmat.albedo_color = brand_colors[bi]
		bmat.emission_enabled = true
		bmat.emission = brand_colors[bi]
		bmat.emission_energy_multiplier = 2.6 if _golden_hour_enabled else 1.3
		_moving_glow_mats.append(bmat)
		_batch_box(batches, bmat, Vector3(3.4, 1.45, 0.28), Transform3D(Basis.IDENTITY, Vector3(4.5 + float(bi) * 4.2, h - 1.9, 10.85)))

	# İki büyük yuvarlak sütunlu, sıcak spotlu geniş giriş saçağı
	_batch_box(batches, anthracite_mat, Vector3(15.2, 0.46, 5.8), Transform3D(Basis.IDENTITY, Vector3(0.0, 4.75, 13.5)))
	_batch_box(batches, magenta_neon, Vector3(15.3, 0.14, 0.18), Transform3D(Basis.IDENTITY, Vector3(0.0, 4.98, 16.42)))
	for sx: float in [-5.4, 5.4]:
		_batch_cylinder(batches, column_mat, 0.48, 0.52, 4.65, 14, Transform3D(Basis.IDENTITY, Vector3(sx, 2.325, 15.6)))
	for lx: float in [-4.5, -1.5, 1.5, 4.5]:
		_batch_box(batches, warm_spot, Vector3(0.45, 0.08, 0.45), Transform3D(Basis.IDENTITY, Vector3(lx, 4.49, 14.2)))

	# Siyah çerçeveli camlı açık hava kafe terası
	for tx: float in [-11.5, 11.5]:
		_batch_box(batches, black_frame, Vector3(7.2, 0.10, 4.4), Transform3D(Basis.IDENTITY, Vector3(tx, 0.12, 13.8)))
		_batch_box(batches, terrace_glass, Vector3(7.2, 1.05, 0.08), Transform3D(Basis.IDENTITY, Vector3(tx, 0.68, 16.0)))
		_batch_box(batches, black_frame, Vector3(7.3, 0.08, 0.12), Transform3D(Basis.IDENTITY, Vector3(tx, 1.22, 16.0)))
		_batch_box(batches, terrace_glass, Vector3(0.08, 1.05, 4.4), Transform3D(Basis.IDENTITY, Vector3(tx - 3.6, 0.68, 13.8)))
		_batch_box(batches, terrace_glass, Vector3(0.08, 1.05, 4.4), Transform3D(Basis.IDENTITY, Vector3(tx + 3.6, 0.68, 13.8)))

	var espark_mi := MeshInstance3D.new()
	espark_mi.name = "EsparkMesh"
	espark_mi.mesh = _commit_batches_to_mesh(batches)
	espark_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	espark.add_child(espark_mi)

	var espark_lbl := Label3D.new()
	espark_lbl.text = "espark"
	espark_lbl.position = Vector3(-9.6, h - 1.9, 10.95)
	espark_lbl.pixel_size = 0.025
	espark_lbl.font_size = 76
	espark_lbl.outline_size = 14
	espark_lbl.modulate = Color(1.0, 0.98, 0.95)
	espark_lbl.outline_modulate = Color(0.96, 0.42, 0.08)
	espark_lbl.shaded = false
	espark_lbl.visibility_range_end = 260.0
	espark.add_child(espark_lbl)


func _build_haller_hero(parent: Node3D, center_xz: Vector2) -> void:
	# Haller Gençlik Merkezi: tarihi taş-tuğla kemerli çarşı salonu, kiremit beşik çatı ve cam fener
	var haller := Node3D.new()
	haller.name = "HallerGenclikMerkezi_Hero"
	haller.position = Vector3(center_xz.x, 0.0, center_xz.y)
	parent.add_child(haller)

	var custom_haller := AssetRegistry.find_model_slot("res://assets/landmarks", "haller")
	if not custom_haller.is_empty():
		var inst := AssetRegistry.instantiate_normalized(custom_haller, 12.0, false, false, true)
		if inst != null:
			haller.add_child(inst)
			return

	var stone_mat := StandardMaterial3D.new()
	stone_mat.albedo_color = Color(0.84, 0.76, 0.64)
	stone_mat.roughness = 0.90

	var brick_trim := StandardMaterial3D.new()
	brick_trim.albedo_color = Color(0.68, 0.34, 0.24)
	brick_trim.roughness = 0.86

	var warm_arch_glass := StandardMaterial3D.new()
	warm_arch_glass.albedo_color = Color(0.18, 0.22, 0.26)
	warm_arch_glass.roughness = 0.20
	warm_arch_glass.emission_enabled = true
	warm_arch_glass.emission = Color(1.0, 0.78, 0.40)
	warm_arch_glass.emission_energy_multiplier = 2.0 if _golden_hour_enabled else 0.25
	_moving_glow_mats.append(warm_arch_glass)

	var roof_mat := StandardMaterial3D.new()
	roof_mat.albedo_color = Color(0.72, 0.32, 0.22)
	roof_mat.roughness = 0.88

	var batches: Dictionary = {}
	# Ana tarihi taş gövde + ritmik tuğla pilastrlar ve ışıklı kemer camları
	_batch_box(batches, stone_mat, Vector3(22.0, 7.6, 13.0), Transform3D(Basis.IDENTITY, Vector3(0.0, 3.8, 0.0)))
	for ax: float in [-8.0, -4.0, 0.0, 4.0, 8.0]:
		_batch_box(batches, warm_arch_glass, Vector3(2.5, 4.6, 13.2), Transform3D(Basis.IDENTITY, Vector3(ax, 2.8, 0.0)))
		_batch_box(batches, brick_trim, Vector3(2.8, 0.45, 13.4), Transform3D(Basis.IDENTITY, Vector3(ax, 5.25, 0.0)))
	for px: float in [-10.6, -6.0, -2.0, 2.0, 6.0, 10.6]:
		_batch_box(batches, brick_trim, Vector3(0.65, 7.8, 13.45), Transform3D(Basis.IDENTITY, Vector3(px, 3.9, 0.0)))
	# Kiremit kırma çatı + merkezi cam ışıklık feneri
	_batch_box(batches, roof_mat, Vector3(23.2, 0.45, 7.6), Transform3D(Basis(Vector3.RIGHT, deg_to_rad(22.0)), Vector3(0.0, 8.8, 3.3)))
	_batch_box(batches, roof_mat, Vector3(23.2, 0.45, 7.6), Transform3D(Basis(Vector3.RIGHT, deg_to_rad(-22.0)), Vector3(0.0, 8.8, -3.3)))
	_batch_box(batches, warm_arch_glass, Vector3(12.0, 1.4, 3.4), Transform3D(Basis.IDENTITY, Vector3(0.0, 10.3, 0.0)))
	_batch_box(batches, brick_trim, Vector3(12.6, 0.28, 3.9), Transform3D(Basis.IDENTITY, Vector3(0.0, 11.1, 0.0)))

	var mi := MeshInstance3D.new()
	mi.name = "HallerMesh"
	mi.mesh = _commit_batches_to_mesh(batches)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	haller.add_child(mi)

	var lbl := Label3D.new()
	lbl.text = "HALLER GENÇLİK MERKEZİ"
	lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	lbl.position = Vector3(0.0, 12.6, 0.0)
	lbl.pixel_size = 0.011
	lbl.font_size = 50
	lbl.outline_size = 14
	lbl.modulate = Color(1.0, 0.96, 0.86)
	lbl.outline_modulate = Color(0.46, 0.18, 0.10)
	lbl.shaded = false
	lbl.visibility_range_end = 260.0
	haller.add_child(lbl)


func _build_kanatli_hero(parent: Node3D, center_xz: Vector2, height_m: float) -> void:
	# Kanatlı AVM: kademeli modern cam-turkuaz cephe ve gümüş yatay kuşaklar
	var kanatli := Node3D.new()
	kanatli.name = "KanatliAVM_Hero"
	kanatli.position = Vector3(center_xz.x, 0.0, center_xz.y)
	parent.add_child(kanatli)

	var custom_kanatli := AssetRegistry.find_model_slot("res://assets/landmarks", "kanatli")
	if not custom_kanatli.is_empty():
		var inst := AssetRegistry.instantiate_normalized(custom_kanatli, maxf(height_m, 14.0), false, false, true)
		if inst != null:
			kanatli.add_child(inst)
			return

	var silver_mat := StandardMaterial3D.new()
	silver_mat.albedo_color = Color(0.76, 0.79, 0.82)
	silver_mat.roughness = 0.34
	silver_mat.metallic = 0.58

	var glass_mat := StandardMaterial3D.new()
	glass_mat.albedo_color = Color(0.14, 0.30, 0.38)
	glass_mat.roughness = 0.15
	glass_mat.metallic = 0.45
	glass_mat.emission_enabled = true
	glass_mat.emission = Color(0.42, 0.82, 0.92)
	glass_mat.emission_energy_multiplier = 1.6 if _golden_hour_enabled else 0.18
	_moving_glow_mats.append(glass_mat)

	var turq_accent := StandardMaterial3D.new()
	turq_accent.albedo_color = Color(0.10, 0.62, 0.68)
	turq_accent.emission_enabled = true
	turq_accent.emission = Color(0.12, 0.76, 0.82)
	turq_accent.emission_energy_multiplier = 2.6 if _golden_hour_enabled else 0.65
	_moving_glow_mats.append(turq_accent)

	var h := clampf(height_m, 13.0, 16.5)
	var batches: Dictionary = {}
	_batch_box(batches, glass_mat, Vector3(24.0, h, 14.0), Transform3D(Basis.IDENTITY, Vector3(0.0, h * 0.5, 0.0)))
	# Yatay gümüş kat bantları ve köşe silindirik cam kule
	for by: float in [3.6, 7.2, 10.8, h]:
		_batch_box(batches, silver_mat, Vector3(24.6, 0.46, 14.6), Transform3D(Basis.IDENTITY, Vector3(0.0, by, 0.0)))
	_batch_cylinder(batches, glass_mat, 4.2, 4.2, h + 1.6, 12, Transform3D(Basis.IDENTITY, Vector3(-11.0, (h + 1.6) * 0.5, 6.2)))
	_batch_cylinder(batches, turq_accent, 4.35, 4.35, 0.42, 12, Transform3D(Basis.IDENTITY, Vector3(-11.0, h + 1.4, 6.2)))
	_batch_box(batches, turq_accent, Vector3(24.8, 0.34, 0.34), Transform3D(Basis.IDENTITY, Vector3(0.0, h + 0.35, 7.25)))
	_batch_box(batches, silver_mat, Vector3(11.0, 0.40, 3.8), Transform3D(Basis.IDENTITY, Vector3(1.5, 4.1, 8.6)))

	var mi := MeshInstance3D.new()
	mi.name = "KanatliMesh"
	mi.mesh = _commit_batches_to_mesh(batches)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	kanatli.add_child(mi)

	var lbl := Label3D.new()
	lbl.text = "KANATLI AVM"
	lbl.position = Vector3(1.5, h + 1.35, 7.35)
	lbl.pixel_size = 0.020
	lbl.font_size = 64
	lbl.outline_size = 14
	lbl.modulate = Color(0.95, 0.99, 1.0)
	lbl.outline_modulate = Color(0.06, 0.42, 0.48)
	lbl.shaded = false
	lbl.visibility_range_end = 260.0
	kanatli.add_child(lbl)
