extends RefCounted

## Merkezi Akıllı .GLB / .GLTF / .OBJ ve Ses (.MP3 / .OGG) Yöneticisi
## - Godot 4.7.2 WebGL2 (.pck) export uyumlu: .import ve .remap uzantılarını temizler.
## - 58 temel yuva + ilgili klasörlere sonradan eklenecek SINIRSIZ ekstra modeli dinamik tarar.
## - Paylaşılan kaynak önbelleği (PackedScene / Mesh / AudioStream) ile bellek ve draw call dostudur.
## - Boş yuvalar 0 hata ile mevcut prosedürel/varsayılan görünüme düşer.

const MODEL_EXTS: PackedStringArray = [".glb", ".gltf", ".obj"]
const AUDIO_EXTS: PackedStringArray = [".mp3", ".ogg"]

const VEHICLE_SLOTS: PackedStringArray = [
	"car_sport", "car_hatchback", "car_suv", "car_classic", "car_taxi",
	"estram", "bus_city", "scooter", "porsuk_gondol", "sazova_duck_boat",
]
const NON_DRIVABLE_VEHICLES: PackedStringArray = [
	"estram", "porsuk_gondol", "sazova_duck_boat",
]
const LANDMARK_SLOTS: PackedStringArray = [
	"espark", "haller", "kanatli", "masal_satosu",
	"adalar_bridge", "odunpazari_house", "tram_stop", "clock_tower",
]
const BUILDING_SLOTS: PackedStringArray = [
	"apt_balcony_1", "apt_balcony_2", "apt_balcony_3", "apt_shop_ground",
	"apt_modern", "cafe_building", "bakery_simit", "kiosk_bufe",
]
const STREET_PROP_SLOTS: PackedStringArray = [
	"street_lamp_modern", "street_lamp_classic", "bench_wood", "cafe_table_set",
	"trash_bin", "bollard", "traffic_light", "bus_stop_sign", "atm_kiosk",
	"flower_pot", "simit_cart", "ac_unit", "billboard", "parked_car_lowpoly",
]
const NATURE_PROP_SLOTS: PackedStringArray = [
	"tree_oak", "tree_pine", "tree_willow", "bush", "grass_patch", "rock_river",
]
const CHARACTER_SLOTS: PackedStringArray = [
	"cat", "dog", "duck", "pigeon", "npc_casual_1", "npc_casual_2", "npc_student",
]
const SKY_SLOTS: PackedStringArray = [
	"moon", "sun_glow", "cloud_1", "cloud_2", "airplane_distant",
]

static var _scene_cache: Dictionary = {} # path -> PackedScene or null
static var _mesh_cache: Dictionary = {}  # "path|height" -> Mesh
static var _audio_cache: Dictionary = {} # "path|loop" -> AudioStream
static var _blob_shadow_mat: StandardMaterial3D = null
static var _blob_shadow_quad: QuadMesh = null


static func create_blob_shadow(width: float, depth: float, y_height: float = 0.025) -> MeshInstance3D:
	if _blob_shadow_mat == null:
		var sz := 64
		var img := Image.create_empty(sz, sz, false, Image.FORMAT_RGBA8)
		var half := float(sz) * 0.5
		for y in range(sz):
			for x in range(sz):
				var dx := (float(x) + 0.5 - half) / half
				var dy := (float(y) + 0.5 - half) / half
				var r := sqrt(dx * dx + dy * dy)
				var alpha := clampf(1.0 - smoothstep(0.18, 0.96, r), 0.0, 1.0)
				alpha = alpha * alpha * 0.44
				img.set_pixel(x, y, Color(0.03, 0.04, 0.06, alpha))
		var tex := ImageTexture.create_from_image(img)
		_blob_shadow_mat = StandardMaterial3D.new()
		_blob_shadow_mat.albedo_texture = tex
		_blob_shadow_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_blob_shadow_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_blob_shadow_mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
		_blob_shadow_mat.cull_mode = BaseMaterial3D.CULL_DISABLED

	if _blob_shadow_quad == null:
		_blob_shadow_quad = QuadMesh.new()
		_blob_shadow_quad.size = Vector2(1.0, 1.0)

	var mi := MeshInstance3D.new()
	mi.name = "BlobShadow"
	mi.mesh = _blob_shadow_quad
	mi.material_override = _blob_shadow_mat
	mi.rotation.x = -PI * 0.5
	mi.scale = Vector3(width, depth, 1.0)
	mi.position = Vector3(0.0, y_height, 0.0)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mi


static func _clean_export_filename(fname: String) -> String:
	var out := fname
	if out.ends_with(".import"):
		out = out.substr(0, out.length() - 7)
	elif out.ends_with(".remap"):
		out = out.substr(0, out.length() - 6)
	return out


static func _has_any_ext(filename_lower: String, exts: PackedStringArray) -> bool:
	for ext in exts:
		if filename_lower.ends_with(ext):
			return true
	return false


static func scan_models(dir_path: String, known_stems: PackedStringArray = PackedStringArray()) -> Array[Dictionary]:
	var results: Array[Dictionary] = []
	var seen: Dictionary = {}
	var clean_dir := dir_path.rstrip("/")

	# 1) Dinamik sınırsız klasör taraması (WebGL .pck .import/.remap temizliği ile)
	var dir := DirAccess.open(clean_dir)
	if dir != null:
		dir.list_dir_begin()
		var fname := dir.get_next()
		while not fname.is_empty():
			if not dir.current_is_dir():
				var real_name := _clean_export_filename(fname)
				var low := real_name.to_lower()
				if _has_any_ext(low, MODEL_EXTS) and not seen.has(low):
					seen[low] = true
					var stem := real_name.get_basename()
					results.append({
						"id": stem.to_lower(),
						"name": stem.replace("_", " ").capitalize(),
						"filename": real_name,
						"path": clean_dir + "/" + real_name,
					})
			fname = dir.get_next()
		dir.list_dir_end()

	# 2) WebGL .pck fallback: bilinen temel yuvaları ResourceLoader.exists ile doğrula
	for stem in known_stems:
		var stem_low := stem.to_lower()
		var already := false
		for ext in MODEL_EXTS:
			if seen.has(stem_low + ext):
				already = true
				break
		if already:
			continue
		for ext in MODEL_EXTS:
			var candidate := clean_dir + "/" + stem + ext
			if ResourceLoader.exists(candidate):
				seen[stem_low + ext] = true
				results.append({
					"id": stem_low,
					"name": stem.replace("_", " ").capitalize(),
					"filename": stem + ext,
					"path": candidate,
				})
				break

	results.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return str(a["name"]).naturalnocasecmp_to(str(b["name"])) < 0
	)
	return results


static func find_model_slot(dir_path: String, slot_stem: String) -> String:
	var clean_dir := dir_path.rstrip("/")
	var target_low := slot_stem.to_lower()
	for ext in MODEL_EXTS:
		var p := clean_dir + "/" + slot_stem + ext
		if ResourceLoader.exists(p) or FileAccess.file_exists(p):
			return p
	var entries := scan_models(clean_dir)
	for entry in entries:
		if str(entry["id"]) == target_low:
			return str(entry["path"])
	return ""


static func load_model_node(model_path: String) -> Node3D:
	if model_path.is_empty():
		return null

	if _scene_cache.has(model_path):
		var cached: Variant = _scene_cache[model_path]
		if cached is PackedScene:
			var inst := (cached as PackedScene).instantiate()
			if inst is Node3D:
				return inst as Node3D
		elif cached is Mesh:
			var mi := MeshInstance3D.new()
			mi.mesh = cached as Mesh
			return mi
		return null

	if ResourceLoader.exists(model_path):
		var res := ResourceLoader.load(model_path)
		if res is PackedScene:
			_scene_cache[model_path] = res
			var inst := (res as PackedScene).instantiate()
			if inst is Node3D:
				return inst as Node3D
		elif res is Mesh:
			_scene_cache[model_path] = res
			var mi := MeshInstance3D.new()
			mi.mesh = res as Mesh
			return mi

	var low := model_path.to_lower()
	if FileAccess.file_exists(model_path) and (low.ends_with(".glb") or low.ends_with(".gltf")):
		var doc := GLTFDocument.new()
		var state := GLTFState.new()
		if doc.append_from_file(ProjectSettings.globalize_path(model_path), state) == OK:
			var gen := doc.generate_scene(state)
			if gen is Node3D:
				var packed := PackedScene.new()
				if packed.pack(gen) == OK:
					_scene_cache[model_path] = packed
				return gen as Node3D

	_scene_cache[model_path] = null
	return null


static func instantiate_normalized(
	model_path: String,
	target_size: float,
	fit_by_length: bool = false,
	align_front_neg_z: bool = true,
	disable_shadows: bool = true
) -> Node3D:
	var loaded := load_model_node(model_path)
	if loaded == null:
		return null

	var wrapper := Node3D.new()
	wrapper.add_child(loaded)

	var bounds := compute_transformed_aabb(loaded, Transform3D.IDENTITY)
	if bounds.size.length() < 0.01:
		wrapper.queue_free()
		return null

	var rot_y := PI if align_front_neg_z else 0.0
	var raw_ref := bounds.size.y
	if fit_by_length:
		raw_ref = bounds.size.z
		if bounds.size.x > bounds.size.z * 1.15:
			rot_y = PI * 0.5
			raw_ref = bounds.size.x

	var scale_f := target_size / maxf(raw_ref, 0.05)
	loaded.rotation.y = rot_y
	loaded.scale = Vector3(scale_f, scale_f, scale_f)

	var final_bounds := compute_transformed_aabb(loaded, loaded.transform)
	var center := final_bounds.get_center()
	loaded.position = Vector3(-center.x, -final_bounds.position.y, -center.z)

	if disable_shadows:
		set_shadow_casting_recursive(wrapper, GeometryInstance3D.SHADOW_CASTING_SETTING_OFF)

	return wrapper


static func extract_shared_mesh(model_path: String, target_height: float = 0.0) -> Mesh:
	if model_path.is_empty():
		return null
	var cache_key := "%s|%.2f" % [model_path, target_height]
	if _mesh_cache.has(cache_key):
		return _mesh_cache[cache_key] as Mesh

	var node := load_model_node(model_path)
	if node == null:
		return null

	var found_mesh: Mesh = null
	var stack: Array[Node] = [node]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		if cur is MeshInstance3D and (cur as MeshInstance3D).mesh != null:
			found_mesh = (cur as MeshInstance3D).mesh
			break
		for ch in cur.get_children():
			stack.append(ch)
	node.queue_free()
	if found_mesh != null:
		_mesh_cache[cache_key] = found_mesh
	return found_mesh


static func compute_transformed_aabb(node: Node3D, parent_xf: Transform3D) -> AABB:
	var has_any := false
	var merged := AABB()
	var stack: Array[Dictionary] = [{"node": node, "xf": parent_xf}]
	while not stack.is_empty():
		var item: Dictionary = stack.pop_back()
		var cur: Node = item["node"]
		var xf: Transform3D = item["xf"]
		if cur is MeshInstance3D:
			var mi := cur as MeshInstance3D
			if mi.mesh != null:
				var local_aabb := mi.mesh.get_aabb()
				for ci in range(8):
					var corner := xf * local_aabb.get_endpoint(ci)
					if not has_any:
						merged = AABB(corner, Vector3.ZERO)
						has_any = true
					else:
						merged = merged.expand(corner)
		for ch in cur.get_children():
			if ch is Node3D:
				stack.append({"node": ch, "xf": xf * (ch as Node3D).transform})
	return merged


static func set_shadow_casting_recursive(node: Node, mode: GeometryInstance3D.ShadowCastingSetting) -> void:
	var stack: Array[Node] = [node]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		if cur is GeometryInstance3D:
			(cur as GeometryInstance3D).cast_shadow = mode
		for ch in cur.get_children():
			stack.append(ch)


static func apply_vehicle_metallic_sheen(node: Node) -> void:
	var stack: Array[Node] = [node]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		if cur is MeshInstance3D:
			var mi := cur as MeshInstance3D
			if mi.mesh != null:
				for si in range(mi.mesh.get_surface_count()):
					var mat := mi.get_active_material(si)
					if mat is StandardMaterial3D:
						var sm := mat as StandardMaterial3D
						if sm.transparency == BaseMaterial3D.TRANSPARENCY_DISABLED and sm.roughness > 0.35:
							var dup := sm.duplicate() as StandardMaterial3D
							dup.metallic = maxf(dup.metallic, 0.32)
							dup.roughness = minf(dup.roughness, 0.30)
							dup.clearcoat_enabled = true
							dup.clearcoat = 0.45
							dup.clearcoat_roughness = 0.18
							mi.set_surface_override_material(si, dup)
		for ch in cur.get_children():
			stack.append(ch)


# --- Ses Tarayıcı (.mp3 / .ogg, WebGL .pck uyumlu) ---

static func scan_audio(dir_path: String, known_stems: PackedStringArray = PackedStringArray()) -> Array[Dictionary]:
	var results: Array[Dictionary] = []
	var seen: Dictionary = {}
	var clean_dir := dir_path.rstrip("/")

	var dir := DirAccess.open(clean_dir)
	if dir != null:
		dir.list_dir_begin()
		var fname := dir.get_next()
		while not fname.is_empty():
			if not dir.current_is_dir():
				var real_name := _clean_export_filename(fname)
				var low := real_name.to_lower()
				if _has_any_ext(low, AUDIO_EXTS) and not seen.has(low):
					seen[low] = true
					var stem := real_name.get_basename()
					results.append({
						"id": stem.to_lower(),
						"name": stem.replace("_", " "),
						"filename": real_name,
						"path": clean_dir + "/" + real_name,
					})
			fname = dir.get_next()
		dir.list_dir_end()

	for stem in known_stems:
		var stem_low := stem.to_lower()
		var already := false
		for ext in AUDIO_EXTS:
			if seen.has(stem_low + ext):
				already = true
				break
		if already:
			continue
		for ext in AUDIO_EXTS:
			var candidate := clean_dir + "/" + stem + ext
			if ResourceLoader.exists(candidate):
				seen[stem_low + ext] = true
				results.append({
					"id": stem_low,
					"name": stem.replace("_", " "),
					"filename": stem + ext,
					"path": candidate,
				})
				break

	results.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return str(a["name"]).naturalnocasecmp_to(str(b["name"])) < 0
	)
	return results


static func find_audio_slot(dir_path: String, stem: String) -> String:
	var clean_dir := dir_path.rstrip("/")
	for ext in AUDIO_EXTS:
		var p := clean_dir + "/" + stem + ext
		if ResourceLoader.exists(p) or FileAccess.file_exists(p):
			return p
	return ""


static func load_audio_stream(audio_path: String, loop_enabled: bool = false) -> AudioStream:
	if audio_path.is_empty():
		return null
	var cache_key := "%s|%s" % [audio_path, str(loop_enabled)]
	if _audio_cache.has(cache_key):
		return _audio_cache[cache_key] as AudioStream

	var stream: AudioStream = null
	if ResourceLoader.exists(audio_path):
		var loaded := ResourceLoader.load(audio_path)
		if loaded is AudioStream:
			stream = loaded as AudioStream

	if stream == null and FileAccess.file_exists(audio_path):
		var abs_path := ProjectSettings.globalize_path(audio_path)
		var low := audio_path.to_lower()
		if low.ends_with(".mp3"):
			stream = AudioStreamMP3.load_from_file(abs_path)
		elif low.ends_with(".ogg"):
			stream = AudioStreamOggVorbis.load_from_file(abs_path)

	if stream != null:
		if stream is AudioStreamMP3:
			(stream as AudioStreamMP3).loop = loop_enabled
		elif stream is AudioStreamOggVorbis:
			(stream as AudioStreamOggVorbis).loop = loop_enabled
		_audio_cache[cache_key] = stream
	return stream
