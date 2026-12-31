extends Node3D

## Hazır .glb Avatar Yükleyici + Prosedürel Skeleton3D İskelet Animasyonu + Stilize Yedek Karakter
## - res://assets/avatars/ben.glb veya sevgilim.glb varsa otomatik yükler, hedef boya ölçekler,
##   glTF +Z yönünü Godot -Z ileri yönüne hizalar (rotation.y = PI).
## - Hazır animasyon yoksa Skeleton3D kemiklerini (Avaturn / Mixamo adları) set_bone_pose_rotation
##   ile çalışma anında doğal olarak canlandırır: Idle (kollar yanda), Walk/Run, Sit, Hug, Kiss.

var _using_glb: bool = false
var _is_partner_rig: bool = false
var _glb_root: Node3D = null
var _glb_base_y: float = 0.0
var _anim_player: AnimationPlayer = null
var _anim_map: Dictionary = {} # "idle", "walk", "sit", "hug", "kiss" -> StringName
var _has_glb_anims: bool = false
var _current_anim: String = ""

# Skeleton3D prosedürel kemik haritası ve rest pose önbelleği
var _skeleton: Skeleton3D = null
var _bone_ids: Dictionary = {} # logical key -> int bone_idx
var _bone_rest_q: Dictionary = {} # bone_idx -> Quaternion (local rest rotation)
var _bone_global_rest_q: Dictionary = {} # bone_idx -> Quaternion (skeleton-space rest rotation)
var _bone_current_q: Dictionary = {} # bone_idx -> Quaternion (smoothly interpolated pose)
var _anim_time: float = 0.0
var _walk_phase: float = 0.0

# Stilize yedek prosedürel karakter uzuv pivotları (.glb yoksa)
var _body_root: Node3D = null
var _left_arm: Node3D = null
var _right_arm: Node3D = null
var _left_leg: Node3D = null
var _right_leg: Node3D = null
var _head_pivot: Node3D = null
var _base_torso_y: float = 0.0


func setup(
	glb_path: String,
	target_height: float,
	primary_color: Color,
	secondary_color: Color,
	is_partner: bool
) -> void:
	for child in get_children():
		child.queue_free()

	_using_glb = false
	_is_partner_rig = is_partner
	_glb_root = null
	_glb_base_y = 0.0
	_anim_player = null
	_anim_map.clear()
	_has_glb_anims = false
	_current_anim = ""
	_skeleton = null
	_bone_ids.clear()
	_bone_rest_q.clear()
	_bone_global_rest_q.clear()
	_bone_current_q.clear()

	if _try_load_glb(glb_path, target_height):
		_using_glb = true
		return

	_build_stylized_fallback(target_height, primary_color, secondary_color, is_partner)


func setup_outfit_preset(preset_id: String, target_height: float, is_partner: bool) -> void:
	for child in get_children():
		child.queue_free()

	_using_glb = false
	_is_partner_rig = is_partner
	_glb_root = null
	_glb_base_y = 0.0
	_anim_player = null
	_anim_map.clear()
	_has_glb_anims = false
	_current_anim = ""
	_skeleton = null
	_bone_ids.clear()
	_bone_rest_q.clear()
	_bone_global_rest_q.clear()
	_bone_current_q.clear()

	var primary := Color(0.14, 0.24, 0.48)
	var secondary := Color(0.84, 0.91, 0.97)
	var pants := Color(0.14, 0.16, 0.21)
	var has_scarf := false
	var long_coat := is_partner
	var scarf_col := Color(0.68, 0.16, 0.20)

	match preset_id:
		"preset:kase_kaban":
			primary = Color(0.84, 0.76, 0.66) if is_partner else Color(0.68, 0.52, 0.36) # Vizon / Camel kaşe kaban
			secondary = Color(0.95, 0.93, 0.88)
			pants = Color(0.18, 0.16, 0.18)
			has_scarf = true
			long_coat = true
			scarf_col = Color(0.56, 0.14, 0.22) if is_partner else Color(0.14, 0.22, 0.38)
		"preset:siyah_beyaz":
			primary = Color(0.11, 0.12, 0.14) # Şık siyah palto
			secondary = Color(0.96, 0.96, 0.97) # Beyaz triko / gömlek
			pants = Color(0.10, 0.10, 0.12)
			has_scarf = is_partner
			long_coat = true
			scarf_col = Color(0.94, 0.94, 0.95)
		"preset:kapusonlu":
			primary = Color(0.64, 0.52, 0.74) if is_partner else Color(0.18, 0.38, 0.30) # Lila / Zümrüt hoodie
			secondary = Color(0.94, 0.92, 0.96) if is_partner else Color(0.84, 0.88, 0.85)
			pants = Color(0.24, 0.26, 0.30)
			has_scarf = false
			long_coat = false
		"preset:yilbasi":
			primary = Color(0.66, 0.10, 0.16) if is_partner else Color(0.52, 0.10, 0.14) # Yılbaşı kırmızı / bordo
			secondary = Color(0.96, 0.88, 0.68) # Altın-krem detay
			pants = Color(0.14, 0.12, 0.14)
			has_scarf = true
			long_coat = true
			scarf_col = Color(0.96, 0.90, 0.76)
		"preset:kot_kazak":
			primary = Color(0.92, 0.86, 0.78) if is_partner else Color(0.20, 0.30, 0.44) # Krem / Lacivert örgü kazak
			secondary = Color(0.82, 0.74, 0.66) if is_partner else Color(0.88, 0.90, 0.94)
			pants = Color(0.22, 0.34, 0.52) # Günlük mavi kot
			has_scarf = false
			long_coat = false
		_:
			primary = Color(0.56, 0.14, 0.22) if is_partner else Color(0.14, 0.24, 0.48)
			secondary = Color(0.95, 0.90, 0.80) if is_partner else Color(0.84, 0.91, 0.97)
			pants = Color(0.20, 0.16, 0.19) if is_partner else Color(0.14, 0.16, 0.21)

	_build_stylized_fallback(target_height, primary, secondary, is_partner, pants, has_scarf, scarf_col, long_coat)


func _try_load_glb(glb_path: String, target_height: float) -> bool:
	var loaded_node: Node3D = null

	if ResourceLoader.exists(glb_path):
		var res := ResourceLoader.load(glb_path)
		if res is PackedScene:
			var inst := (res as PackedScene).instantiate()
			if inst is Node3D:
				loaded_node = inst as Node3D

	if loaded_node == null and FileAccess.file_exists(glb_path):
		var doc := GLTFDocument.new()
		var state := GLTFState.new()
		var abs_path := ProjectSettings.globalize_path(glb_path)
		var err := doc.append_from_file(abs_path, state)
		if err == OK:
			var gen := doc.generate_scene(state)
			if gen is Node3D:
				loaded_node = gen as Node3D

	if loaded_node == null:
		return false

	_glb_root = loaded_node
	add_child(_glb_root)

	# glTF 2.0 (Avaturn / Mixamo) avatarları +Z yönüne bakar; Godot -Z ileri yönüne hizala
	_glb_root.rotation.y = PI

	# Dönüşümler dahil gerçek AABB ile boy, merkez (XZ) ve zemin (y = 0) hizalama
	var bounds := _compute_merged_aabb(_glb_root)
	if bounds.size.y > 0.05:
		var scale_f := target_height / bounds.size.y
		_glb_root.scale = Vector3(scale_f, scale_f, scale_f)
		var final_bounds := _compute_merged_aabb(_glb_root, _glb_root.transform)
		var center := final_bounds.get_center()
		_glb_base_y = -final_bounds.position.y
		_glb_root.position = Vector3(-center.x, _glb_base_y, -center.z)

	# AnimationPlayer bul ve varsa hazır animasyonları eşleştir
	_anim_player = _find_animation_player(_glb_root)
	if _anim_player != null:
		var anim_list := _anim_player.get_animation_list()
		for anim_name in anim_list:
			var low := str(anim_name).to_lower()
			if low == "reset":
				continue
			if not _anim_map.has("idle") and (low.contains("idle") or low.contains("stand") or low.contains("breath")):
				_anim_map["idle"] = anim_name
			elif not _anim_map.has("walk") and (low.contains("walk") or low.contains("run") or low.contains("jog") or low.contains("move")):
				_anim_map["walk"] = anim_name
			elif not _anim_map.has("sit") and (low.contains("sit") or low.contains("chair")):
				_anim_map["sit"] = anim_name
			elif not _anim_map.has("hug") and (low.contains("hug") or low.contains("embrace")):
				_anim_map["hug"] = anim_name
			elif not _anim_map.has("kiss") and low.contains("kiss"):
				_anim_map["kiss"] = anim_name
		_has_glb_anims = not _anim_map.is_empty()

	# Skeleton3D bul ve Avaturn / Mixamo kemik indekslerini önbelleğe al
	_skeleton = _find_skeleton(_glb_root)
	_try_load_external_animations()
	if _skeleton != null:
		_map_skeleton_bones()
		# İlk karede T-Pose görünmemesi için doğrudan Idle pozunu uygula
		if not _anim_map.has("idle"):
			_apply_procedural_skeleton_pose("idle", 0.0, 1.0, true)

	print("[Avatar] GLB yüklendi: %s (hedef boy: %.2fm | iskelet kemik eşleşme: %d)" % [glb_path, target_height, _bone_ids.size()])
	return true


func _try_load_external_animations() -> void:
	# res://assets/animations/ klasörüne ileride Mixamo .glb animasyonları atılırsa otomatik yükle
	if _glb_root == null:
		return
	var state_keys: PackedStringArray = PackedStringArray(["idle", "walk", "run", "sit", "hug", "kiss", "carry", "carried"])
	var found_paths: Dictionary = {}
	var dir := DirAccess.open("res://assets/animations")
	if dir != null:
		dir.list_dir_begin()
		var fname := dir.get_next()
		while not fname.is_empty():
			if not dir.current_is_dir():
				var low := fname.to_lower()
				if low.ends_with(".glb") and not low.ends_with(".import"):
					var base := low.get_basename()
					for sk in state_keys:
						if base == sk or base.begins_with(sk + "_"):
							if not found_paths.has(sk):
								found_paths[sk] = "res://assets/animations/" + fname
			fname = dir.get_next()
		dir.list_dir_end()

	for sk in state_keys:
		if not found_paths.has(sk):
			var candidate := "res://assets/animations/%s.glb" % sk
			if ResourceLoader.exists(candidate):
				found_paths[sk] = candidate

	if found_paths.is_empty():
		return

	if _anim_player == null:
		_anim_player = AnimationPlayer.new()
		_anim_player.name = "ExternalAnimPlayer"
		_glb_root.add_child(_anim_player)

	var ext_lib := AnimationLibrary.new()
	var loaded_count := 0
	for sk in found_paths.keys():
		var anim := _extract_first_animation(str(found_paths[sk]))
		if anim != null:
			var aname := StringName(str(sk))
			ext_lib.add_animation(aname, anim)
			_anim_map[str(sk)] = StringName("ext/" + str(sk))
			loaded_count += 1

	if loaded_count > 0:
		if _anim_player.has_animation_library("ext"):
			_anim_player.remove_animation_library("ext")
		_anim_player.add_animation_library("ext", ext_lib)
		_has_glb_anims = true
		print("[Avatar] Harici Mixamo animasyonları yüklendi: %d adet" % loaded_count)


func _extract_first_animation(glb_path: String) -> Animation:
	var scene_root: Node = null
	if ResourceLoader.exists(glb_path):
		var res := ResourceLoader.load(glb_path)
		if res is PackedScene:
			scene_root = (res as PackedScene).instantiate()
	if scene_root == null and FileAccess.file_exists(glb_path):
		var doc := GLTFDocument.new()
		var state := GLTFState.new()
		if doc.append_from_file(ProjectSettings.globalize_path(glb_path), state) == OK:
			scene_root = doc.generate_scene(state)
	if scene_root == null:
		return null

	var ap := _find_animation_player(scene_root)
	var out_anim: Animation = null
	if ap != null:
		for aname in ap.get_animation_list():
			if str(aname).to_lower() == "reset":
				continue
			var src := ap.get_animation(aname)
			if src != null:
				out_anim = src.duplicate() as Animation
				break
	scene_root.queue_free()
	return out_anim


func _map_skeleton_bones() -> void:
	if _skeleton == null:
		return
	var bone_patterns := {
		"hips": ["hips"],
		"spine": ["spine", "spine1"],
		"chest": ["spine2", "spine1", "upperchest", "chest"],
		"head": ["head"],
		"left_upper_arm": ["leftarm", "leftupperarm", "upperarm_l", "arm_l"],
		"right_upper_arm": ["rightarm", "rightupperarm", "upperarm_r", "arm_r"],
		"left_lower_arm": ["leftforearm", "leftlowerarm", "lowerarm_l", "forearm_l"],
		"right_lower_arm": ["rightforearm", "rightlowerarm", "lowerarm_r", "forearm_r"],
		"left_upper_leg": ["leftupleg", "leftupperleg", "upperleg_l", "thigh_l"],
		"right_upper_leg": ["rightupleg", "rightupperleg", "upperleg_r", "thigh_r"],
		"left_lower_leg": ["leftleg", "leftlowerleg", "lowerleg_l", "shin_l", "calf_l"],
		"right_lower_leg": ["rightleg", "rightlowerleg", "lowerleg_r", "shin_r", "calf_r"],
	}

	var count := _skeleton.get_bone_count()
	for key in bone_patterns.keys():
		var candidates: Array = bone_patterns[key]
		var found_idx := -1
		for pat in candidates:
			var pat_str := str(pat)
			for i in range(count):
				var norm := _normalize_bone_name(_skeleton.get_bone_name(i))
				if norm == pat_str:
					found_idx = i
					break
			if found_idx != -1:
				break
		if found_idx != -1:
			_bone_ids[key] = found_idx
			var rest_q := _skeleton.get_bone_rest(found_idx).basis.get_rotation_quaternion().normalized()
			var global_q := _skeleton.get_bone_global_rest(found_idx).basis.get_rotation_quaternion().normalized()
			_bone_rest_q[found_idx] = rest_q
			_bone_global_rest_q[found_idx] = global_q
			_bone_current_q[found_idx] = rest_q


func _normalize_bone_name(raw_name: String) -> String:
	var s := raw_name.to_lower()
	var colon := s.rfind(":")
	if colon != -1:
		s = s.substr(colon + 1)
	s = s.replace("mixamorig", "").replace("_", "").replace("-", "").replace(".", "").replace(" ", "")
	return s


func _set_bone_skel_rotation(key: String, skel_rot: Quaternion, blend: float, immediate: bool) -> void:
	if _skeleton == null or not _bone_ids.has(key):
		return
	var idx: int = int(_bone_ids[key])
	var rest_q: Quaternion = _bone_rest_q[idx]
	var g_q: Quaternion = _bone_global_rest_q[idx]
	# Skeleton3D rest uzayındaki dönüşü kemiğin yerel eksenine tam çevir
	var delta_local := (g_q.inverse() * skel_rot * g_q).normalized()
	var target_q := (rest_q * delta_local).normalized()
	var cur_q: Quaternion = _bone_current_q[idx]
	var next_q := target_q if immediate else cur_q.slerp(target_q, blend).normalized()
	_bone_current_q[idx] = next_q
	_skeleton.set_bone_pose_rotation(idx, next_q)


func _q_axis(axis: Vector3, deg: float) -> Quaternion:
	return Quaternion(axis.normalized(), deg_to_rad(deg))


func _apply_procedural_skeleton_pose(state: String, move_speed: float, delta: float, immediate: bool = false) -> void:
	if _skeleton == null:
		return

	_anim_time += delta
	var blend := 1.0 if immediate else minf(1.0, 12.0 * delta)

	# Skeleton3D rest uzayı (Avaturn/Mixamo): +Y yukarı, +Z karakter önü, +X karakter solu
	var spine_q := Quaternion.IDENTITY
	var chest_q := Quaternion.IDENTITY
	var head_q := Quaternion.IDENTITY
	var l_arm_q := Quaternion.IDENTITY
	var r_arm_q := Quaternion.IDENTITY
	var l_fore_q := Quaternion.IDENTITY
	var r_fore_q := Quaternion.IDENTITY
	var l_uleg_q := Quaternion.IDENTITY
	var r_uleg_q := Quaternion.IDENTITY
	var l_leg_q := Quaternion.IDENTITY
	var r_leg_q := Quaternion.IDENTITY
	var target_y_offset := 0.0

	if state == "sit" or state == "sit_car":
		# Bankta veya araç içinde doğal oturma pozu (araçta tavan çakışmasını önlemek için kalça daha alçakta)
		target_y_offset = -0.58 if state == "sit_car" else -0.44
		spine_q = _q_axis(Vector3.RIGHT, 5.0 if state == "sit_car" else 3.0)
		l_uleg_q = _q_axis(Vector3.RIGHT, -88.0) * _q_axis(Vector3.UP, 5.0)
		r_uleg_q = _q_axis(Vector3.RIGHT, -88.0) * _q_axis(Vector3.UP, -5.0)
		l_leg_q = _q_axis(Vector3.RIGHT, 88.0)
		r_leg_q = _q_axis(Vector3.RIGHT, 88.0)
		l_arm_q = _q_axis(Vector3.UP, -18.0) * _q_axis(Vector3.BACK, -66.0)
		r_arm_q = _q_axis(Vector3.UP, 18.0) * _q_axis(Vector3.BACK, 66.0)
		l_fore_q = _q_axis(Vector3.UP, -44.0)
		r_fore_q = _q_axis(Vector3.UP, 44.0)
	elif state == "hug":
		# Bel kavrama & omuza sarılma: UP (öne süpürme) dışta, BACK (indirme) içte -> kollar asla arkaya/dışa açılmaz
		var sway := sin(_anim_time * 2.5) * 1.8
		if _is_partner_rig:
			# Partner (1.68m): kollar oyuncunun boynuna/omuzlarına sarılı, baş omuza yaslı
			spine_q = _q_axis(Vector3.RIGHT, 6.0) * _q_axis(Vector3.BACK, sway * 0.35)
			chest_q = _q_axis(Vector3.RIGHT, 4.0)
			head_q = _q_axis(Vector3.RIGHT, 4.0) * _q_axis(Vector3.UP, 16.0) * _q_axis(Vector3.BACK, -11.0)
			l_arm_q = _q_axis(Vector3.UP, -64.0) * _q_axis(Vector3.BACK, -26.0)
			r_arm_q = _q_axis(Vector3.UP, 64.0) * _q_axis(Vector3.BACK, 26.0)
			l_fore_q = _q_axis(Vector3.UP, -92.0)
			r_fore_q = _q_axis(Vector3.UP, 92.0)
		else:
			# Oyuncu (1.78m): üst kollar aşağı-öne, dirsekler içe bükülerek partnerin belini sıkıca kavrar
			spine_q = _q_axis(Vector3.RIGHT, 5.0) * _q_axis(Vector3.BACK, -sway * 0.35)
			chest_q = _q_axis(Vector3.RIGHT, 3.0)
			head_q = _q_axis(Vector3.RIGHT, 9.0) * _q_axis(Vector3.UP, 15.0) * _q_axis(Vector3.BACK, 10.0)
			l_arm_q = _q_axis(Vector3.UP, -54.0) * _q_axis(Vector3.BACK, -52.0)
			r_arm_q = _q_axis(Vector3.UP, 54.0) * _q_axis(Vector3.BACK, 52.0)
			l_fore_q = _q_axis(Vector3.UP, -88.0)
			r_fore_q = _q_axis(Vector3.UP, 88.0)
	elif state == "kiss":
		# Öpüşme: Oyuncu belden kavrar ve hafif aşağı eğilir; partner omuzlara sarılır ve hafif yukarı bakar
		if _is_partner_rig:
			spine_q = _q_axis(Vector3.RIGHT, 7.0)
			head_q = _q_axis(Vector3.RIGHT, -10.0) * _q_axis(Vector3.BACK, -9.0)
			l_arm_q = _q_axis(Vector3.UP, -58.0) * _q_axis(Vector3.BACK, -34.0)
			r_arm_q = _q_axis(Vector3.UP, 58.0) * _q_axis(Vector3.BACK, 34.0)
			l_fore_q = _q_axis(Vector3.UP, -84.0)
			r_fore_q = _q_axis(Vector3.UP, 84.0)
		else:
			spine_q = _q_axis(Vector3.RIGHT, 8.0)
			head_q = _q_axis(Vector3.RIGHT, 13.0) * _q_axis(Vector3.BACK, 9.0)
			l_arm_q = _q_axis(Vector3.UP, -52.0) * _q_axis(Vector3.BACK, -54.0)
			r_arm_q = _q_axis(Vector3.UP, 52.0) * _q_axis(Vector3.BACK, 54.0)
			l_fore_q = _q_axis(Vector3.UP, -84.0)
			r_fore_q = _q_axis(Vector3.UP, 84.0)
	elif state == "carry":
		# Gelin kucağı taşıma (Taşıyan): sol kol sırt üstü destek, sağ kol diz altı kavrama
		spine_q = _q_axis(Vector3.RIGHT, -5.0)
		chest_q = _q_axis(Vector3.RIGHT, -3.0)
		head_q = _q_axis(Vector3.RIGHT, 8.0) * _q_axis(Vector3.UP, 14.0) * _q_axis(Vector3.BACK, 4.0)
		l_arm_q = _q_axis(Vector3.UP, -62.0) * _q_axis(Vector3.BACK, -34.0)
		r_arm_q = _q_axis(Vector3.UP, 58.0) * _q_axis(Vector3.BACK, 48.0)
		l_fore_q = _q_axis(Vector3.UP, -96.0) * _q_axis(Vector3.RIGHT, -12.0)
		r_fore_q = _q_axis(Vector3.UP, 94.0) * _q_axis(Vector3.RIGHT, 10.0)
		if move_speed > 0.25:
			var is_running := move_speed > 9.5
			_walk_phase += delta * clampf(move_speed * 1.1, 6.0, 13.0)
			var s := sin(_walk_phase)
			var c := cos(_walk_phase)
			var leg_amp := 36.0 if is_running else 24.0
			l_uleg_q = _q_axis(Vector3.RIGHT, -s * leg_amp)
			r_uleg_q = _q_axis(Vector3.RIGHT, s * leg_amp)
			l_leg_q = _q_axis(Vector3.RIGHT, maxf(0.0, -c) * (leg_amp * 0.9) + 4.0)
			r_leg_q = _q_axis(Vector3.RIGHT, maxf(0.0, c) * (leg_amp * 0.9) + 4.0)
			target_y_offset = absf(c) * 0.025
	elif state == "carried":
		# Gelin kucağı (Taşınan): kalça/bel hafif kıvrık, dizler doğal bükülü, baş omza yaslı, bir kol boyna dolalı
		var sway := sin(_anim_time * 2.2) * 1.5
		spine_q = _q_axis(Vector3.RIGHT, 14.0) * _q_axis(Vector3.BACK, -8.0 + sway * 0.3)
		chest_q = _q_axis(Vector3.RIGHT, 10.0)
		head_q = _q_axis(Vector3.RIGHT, 12.0) * _q_axis(Vector3.UP, -18.0) * _q_axis(Vector3.BACK, -16.0)
		r_arm_q = _q_axis(Vector3.UP, 74.0) * _q_axis(Vector3.BACK, 16.0)
		r_fore_q = _q_axis(Vector3.UP, 98.0)
		l_arm_q = _q_axis(Vector3.UP, -54.0) * _q_axis(Vector3.BACK, -42.0)
		l_fore_q = _q_axis(Vector3.UP, -88.0)
		l_uleg_q = _q_axis(Vector3.RIGHT, -62.0) * _q_axis(Vector3.UP, 6.0)
		r_uleg_q = _q_axis(Vector3.RIGHT, -54.0) * _q_axis(Vector3.UP, -4.0)
		l_leg_q = _q_axis(Vector3.RIGHT, 86.0)
		r_leg_q = _q_axis(Vector3.RIGHT, 78.0)
	elif state == "shiver":
		# Üşüme (Partner): kollar göğüste toplanmış, hafif titreme ve el ovuşturma
		var trem := sin(_anim_time * 18.0) * 1.6
		spine_q = _q_axis(Vector3.RIGHT, 7.0) * _q_axis(Vector3.BACK, trem * 0.5)
		head_q = _q_axis(Vector3.RIGHT, 8.0) * _q_axis(Vector3.UP, trem * 0.8)
		l_arm_q = _q_axis(Vector3.UP, -48.0) * _q_axis(Vector3.BACK, -66.0)
		r_arm_q = _q_axis(Vector3.UP, 48.0) * _q_axis(Vector3.BACK, 66.0)
		l_fore_q = _q_axis(Vector3.UP, -104.0 + sin(_anim_time * 9.0) * 8.0)
		r_fore_q = _q_axis(Vector3.UP, 104.0 - sin(_anim_time * 9.0) * 8.0)
	elif state == "warm_hands":
		# El ısıtma: iki karakter ellerini öne uzatıp birbirinin ellerini ısıtır
		var rub := sin(_anim_time * 7.5) * 6.0
		spine_q = _q_axis(Vector3.RIGHT, 6.0)
		head_q = _q_axis(Vector3.RIGHT, 10.0)
		l_arm_q = _q_axis(Vector3.UP, -46.0) * _q_axis(Vector3.BACK, -58.0)
		r_arm_q = _q_axis(Vector3.UP, 46.0) * _q_axis(Vector3.BACK, 58.0)
		l_fore_q = _q_axis(Vector3.UP, -56.0 + rub)
		r_fore_q = _q_axis(Vector3.UP, 56.0 - rub)
	elif state == "hold_hands":
		# El ele tutuşma: yürürken veya dururken iç kol nazikçe yana/öne uzanır, dış kol doğal salınır
		var sway := sin(_anim_time * 2.2) * 1.6
		spine_q = _q_axis(Vector3.RIGHT, 2.0) * _q_axis(Vector3.BACK, sway * 0.4)
		head_q = _q_axis(Vector3.UP, -12.0 if _is_partner_rig else 12.0)
		if _is_partner_rig:
			l_arm_q = _q_axis(Vector3.BACK, -54.0) * _q_axis(Vector3.UP, -18.0)
			l_fore_q = _q_axis(Vector3.UP, -22.0)
			r_arm_q = _q_axis(Vector3.BACK, 76.0) * _q_axis(Vector3.UP, 4.0)
			r_fore_q = _q_axis(Vector3.UP, 14.0)
		else:
			r_arm_q = _q_axis(Vector3.BACK, 54.0) * _q_axis(Vector3.UP, 18.0)
			r_fore_q = _q_axis(Vector3.UP, 22.0)
			l_arm_q = _q_axis(Vector3.BACK, -76.0) * _q_axis(Vector3.UP, -4.0)
			l_fore_q = _q_axis(Vector3.UP, -14.0)
		if move_speed > 0.25:
			var freq := clampf(move_speed * 1.15, 6.0, 13.0)
			_walk_phase += delta * freq
			var s := sin(_walk_phase)
			var c := cos(_walk_phase)
			var leg_amp := 36.0 if move_speed > 9.5 else 24.0
			l_uleg_q = _q_axis(Vector3.RIGHT, -s * leg_amp)
			r_uleg_q = _q_axis(Vector3.RIGHT, s * leg_amp)
			l_leg_q = _q_axis(Vector3.RIGHT, maxf(0.0, -c) * (leg_amp * 0.9) + 4.0)
			r_leg_q = _q_axis(Vector3.RIGHT, maxf(0.0, c) * (leg_amp * 0.9) + 4.0)
			target_y_offset = absf(c) * 0.022
	elif state == "laugh":
		# Neşeli gülme / emote pozu
		var bob := sin(_anim_time * 11.0)
		spine_q = _q_axis(Vector3.RIGHT, -4.0 + bob * 3.0)
		chest_q = _q_axis(Vector3.RIGHT, bob * 3.5)
		head_q = _q_axis(Vector3.RIGHT, -10.0 + bob * 5.0) * _q_axis(Vector3.BACK, sin(_anim_time * 5.5) * 6.0)
		l_arm_q = _q_axis(Vector3.BACK, -66.0) * _q_axis(Vector3.UP, -18.0)
		r_arm_q = _q_axis(Vector3.BACK, 66.0) * _q_axis(Vector3.UP, 18.0)
		l_fore_q = _q_axis(Vector3.UP, -54.0 + bob * 8.0)
		r_fore_q = _q_axis(Vector3.UP, 54.0 - bob * 8.0)
		target_y_offset = absf(bob) * 0.018
	elif state == "walk" and move_speed > 0.25:
		var is_running := move_speed > 9.5
		var freq := clampf(move_speed * 1.15, 6.0, 14.0)
		_walk_phase += delta * freq
		var s := sin(_walk_phase)
		var c := cos(_walk_phase)

		var leg_amp := 42.0 if is_running else 26.0
		var arm_amp := 36.0 if is_running else 19.0
		var elbow_base := 40.0 if is_running else 14.0

		l_uleg_q = _q_axis(Vector3.RIGHT, -s * leg_amp)
		r_uleg_q = _q_axis(Vector3.RIGHT, s * leg_amp)
		l_leg_q = _q_axis(Vector3.RIGHT, maxf(0.0, -c) * (leg_amp * 0.95) + 4.0)
		r_leg_q = _q_axis(Vector3.RIGHT, maxf(0.0, c) * (leg_amp * 0.95) + 4.0)

		l_arm_q = _q_axis(Vector3.BACK, -75.0) * _q_axis(Vector3.UP, s * arm_amp)
		r_arm_q = _q_axis(Vector3.BACK, 75.0) * _q_axis(Vector3.UP, s * arm_amp)
		l_fore_q = _q_axis(Vector3.UP, -(elbow_base + maxf(0.0, -s) * 16.0))
		r_fore_q = _q_axis(Vector3.UP, (elbow_base + maxf(0.0, s) * 16.0))

		spine_q = _q_axis(Vector3.RIGHT, 7.0 if is_running else 2.5) * _q_axis(Vector3.UP, -s * 4.5)
		target_y_offset = absf(c) * (0.045 if is_running else 0.022)
	else:
		# Idle (Bekleme): Kollar vücuda yakın (~79°), dirsekler çok hafif doğal bükülü, yumuşak nefes ve hafif ağırlık salınımı
		var breath := sin(_anim_time * 1.9)
		var sway := sin(_anim_time * 0.95)
		spine_q = _q_axis(Vector3.RIGHT, breath * 1.1) * _q_axis(Vector3.BACK, sway * 0.9)
		chest_q = _q_axis(Vector3.RIGHT, breath * 1.4)
		head_q = _q_axis(Vector3.RIGHT, -breath * 0.7) * _q_axis(Vector3.UP, sway * 2.2)
		l_arm_q = _q_axis(Vector3.BACK, -79.0 - breath * 1.1) * _q_axis(Vector3.UP, -3.5)
		r_arm_q = _q_axis(Vector3.BACK, 79.0 + breath * 1.1) * _q_axis(Vector3.UP, 3.5)
		l_fore_q = _q_axis(Vector3.UP, -13.0)
		r_fore_q = _q_axis(Vector3.UP, 13.0)

	_set_bone_skel_rotation("spine", spine_q, blend, immediate)
	_set_bone_skel_rotation("chest", chest_q, blend, immediate)
	_set_bone_skel_rotation("head", head_q, blend, immediate)
	_set_bone_skel_rotation("left_upper_arm", l_arm_q, blend, immediate)
	_set_bone_skel_rotation("right_upper_arm", r_arm_q, blend, immediate)
	_set_bone_skel_rotation("left_lower_arm", l_fore_q, blend, immediate)
	_set_bone_skel_rotation("right_lower_arm", r_fore_q, blend, immediate)
	_set_bone_skel_rotation("left_upper_leg", l_uleg_q, blend, immediate)
	_set_bone_skel_rotation("right_upper_leg", r_uleg_q, blend, immediate)
	_set_bone_skel_rotation("left_lower_leg", l_leg_q, blend, immediate)
	_set_bone_skel_rotation("right_lower_leg", r_leg_q, blend, immediate)

	if _glb_root != null:
		var goal_y := _glb_base_y + target_y_offset
		_glb_root.position.y = goal_y if immediate else lerpf(_glb_root.position.y, goal_y, blend)


func _compute_merged_aabb(node: Node3D, parent_xf: Transform3D = Transform3D.IDENTITY) -> AABB:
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
				var aabb := mi.mesh.get_aabb()
				for ci in range(8):
					var corner := xf * aabb.get_endpoint(ci)
					if not has_any:
						merged = AABB(corner, Vector3.ZERO)
						has_any = true
					else:
						merged = merged.expand(corner)
		for ch in cur.get_children():
			if ch is Node3D:
				stack.append({"node": ch, "xf": xf * (ch as Node3D).transform})
	return merged


func _find_animation_player(node: Node) -> AnimationPlayer:
	if node is AnimationPlayer:
		return node as AnimationPlayer
	for ch in node.get_children():
		var found := _find_animation_player(ch)
		if found != null:
			return found
	return null


func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node as Skeleton3D
	for ch in node.get_children():
		var found := _find_skeleton(ch)
		if found != null:
			return found
	return null


func _build_stylized_fallback(
	target_height: float,
	primary_color: Color,
	secondary_color: Color,
	is_partner: bool,
	pants_color: Color = Color(-1.0, 0.0, 0.0),
	has_scarf: bool = false,
	scarf_color: Color = Color(0.68, 0.16, 0.20),
	long_coat: bool = false
) -> void:
	var s := target_height / 1.75

	_body_root = Node3D.new()
	_body_root.name = "StylizedBody"
	add_child(_body_root)

	var coat_mat := StandardMaterial3D.new()
	coat_mat.albedo_color = primary_color
	coat_mat.roughness = 0.65

	var accent_mat := StandardMaterial3D.new()
	accent_mat.albedo_color = secondary_color
	accent_mat.roughness = 0.60

	var pants_mat := StandardMaterial3D.new()
	if pants_color.r >= 0.0:
		pants_mat.albedo_color = pants_color
	else:
		pants_mat.albedo_color = Color(0.14, 0.16, 0.21) if not is_partner else Color(0.20, 0.16, 0.19)
	pants_mat.roughness = 0.78

	var skin_mat := StandardMaterial3D.new()
	skin_mat.albedo_color = Color(0.93, 0.78, 0.66)
	skin_mat.roughness = 0.72

	var hair_mat := StandardMaterial3D.new()
	hair_mat.albedo_color = Color(0.14, 0.11, 0.09) if not is_partner else Color(0.24, 0.13, 0.09)
	hair_mat.roughness = 0.75

	var shoe_mat := StandardMaterial3D.new()
	shoe_mat.albedo_color = Color(0.18, 0.15, 0.14)
	shoe_mat.roughness = 0.70

	var torso_w := 0.42 * s if not is_partner else 0.36 * s
	var torso_h := 0.56 * s
	var torso_d := 0.24 * s
	_base_torso_y = 1.06 * s
	_add_box(_body_root, "Torso", Vector3(torso_w, torso_h, torso_d), Vector3(0.0, _base_torso_y, 0.0), coat_mat)
	_add_box(_body_root, "ChestAccent", Vector3(torso_w * 0.44, torso_h * 0.72, torso_d + 0.02), Vector3(0.0, _base_torso_y + 0.04 * s, -0.01), accent_mat)
	if is_partner or long_coat:
		_add_box(_body_root, "CoatHem", Vector3(torso_w * 1.10, 0.22 * s, torso_d * 1.08), Vector3(0.0, 0.72 * s, 0.0), coat_mat)
	if has_scarf:
		var scarf_mat := StandardMaterial3D.new()
		scarf_mat.albedo_color = scarf_color
		scarf_mat.roughness = 0.85
		_add_box(_body_root, "ScarfNeck", Vector3(torso_w * 0.72, 0.11 * s, torso_d * 1.18), Vector3(0.0, 1.35 * s, 0.0), scarf_mat)
		_add_box(_body_root, "ScarfTail", Vector3(0.11 * s, 0.34 * s, 0.05 * s), Vector3(0.09 * s, 1.15 * s, -torso_d * 0.56), scarf_mat)

	_head_pivot = Node3D.new()
	_head_pivot.position = Vector3(0.0, 1.48 * s, 0.0)
	_body_root.add_child(_head_pivot)

	var head_mesh := MeshInstance3D.new()
	var head_sphere := SphereMesh.new()
	head_sphere.radius = 0.165 * s
	head_sphere.height = 0.34 * s
	head_sphere.radial_segments = 12
	head_sphere.rings = 8
	head_mesh.mesh = head_sphere
	head_mesh.material_override = skin_mat
	_head_pivot.add_child(head_mesh)

	_add_box(_head_pivot, "HairTop", Vector3(0.32 * s, 0.13 * s, 0.33 * s), Vector3(0.0, 0.13 * s, 0.02 * s), hair_mat)
	if is_partner:
		_add_box(_head_pivot, "HairBack", Vector3(0.32 * s, 0.38 * s, 0.14 * s), Vector3(0.0, -0.06 * s, 0.13 * s), hair_mat)
	else:
		_add_box(_head_pivot, "HairBack", Vector3(0.30 * s, 0.16 * s, 0.10 * s), Vector3(0.0, 0.04 * s, 0.13 * s), hair_mat)

	var shoulder_x := (torso_w * 0.5) + 0.075 * s
	var shoulder_y := 1.28 * s
	_left_arm = Node3D.new()
	_left_arm.position = Vector3(-shoulder_x, shoulder_y, 0.0)
	_body_root.add_child(_left_arm)
	_add_box(_left_arm, "ArmL", Vector3(0.11 * s, 0.50 * s, 0.12 * s), Vector3(0.0, -0.22 * s, 0.0), coat_mat)
	_add_box(_left_arm, "HandL", Vector3(0.09 * s, 0.10 * s, 0.09 * s), Vector3(0.0, -0.49 * s, 0.0), skin_mat)

	_right_arm = Node3D.new()
	_right_arm.position = Vector3(shoulder_x, shoulder_y, 0.0)
	_body_root.add_child(_right_arm)
	_add_box(_right_arm, "ArmR", Vector3(0.11 * s, 0.50 * s, 0.12 * s), Vector3(0.0, -0.22 * s, 0.0), coat_mat)
	_add_box(_right_arm, "HandR", Vector3(0.09 * s, 0.10 * s, 0.09 * s), Vector3(0.0, -0.49 * s, 0.0), skin_mat)

	var hip_x := 0.105 * s
	var hip_y := 0.74 * s
	_left_leg = Node3D.new()
	_left_leg.position = Vector3(-hip_x, hip_y, 0.0)
	_body_root.add_child(_left_leg)
	_add_box(_left_leg, "LegL", Vector3(0.14 * s, 0.64 * s, 0.15 * s), Vector3(0.0, -0.32 * s, 0.0), pants_mat)
	_add_box(_left_leg, "ShoeL", Vector3(0.15 * s, 0.10 * s, 0.24 * s), Vector3(0.0, -0.68 * s, -0.04 * s), shoe_mat)

	_right_leg = Node3D.new()
	_right_leg.position = Vector3(hip_x, hip_y, 0.0)
	_body_root.add_child(_right_leg)
	_add_box(_right_leg, "LegR", Vector3(0.14 * s, 0.64 * s, 0.15 * s), Vector3(0.0, -0.32 * s, 0.0), pants_mat)
	_add_box(_right_leg, "ShoeR", Vector3(0.15 * s, 0.10 * s, 0.24 * s), Vector3(0.0, -0.68 * s, -0.04 * s), shoe_mat)


func _add_box(parent: Node3D, part_name: String, box_size: Vector3, pos: Vector3, mat: Material) -> void:
	var mi := MeshInstance3D.new()
	mi.name = part_name
	var bm := BoxMesh.new()
	bm.size = box_size
	mi.mesh = bm
	mi.material_override = mat
	mi.position = pos
	parent.add_child(mi)


func update_animation(state: String, move_speed: float, delta: float) -> void:
	if _using_glb:
		var anim_key := "run" if (state == "walk" and move_speed > 9.5 and _anim_map.has("run")) else state
		if _has_glb_anims and _anim_player != null and _anim_map.has(anim_key):
			_update_glb_animation(anim_key, delta)
		elif _skeleton != null:
			if _anim_player != null and _anim_player.is_playing():
				_anim_player.stop()
			_apply_procedural_skeleton_pose(state, move_speed, delta)
		return
	_update_procedural_animation(state, move_speed, delta)


func _update_glb_animation(state: String, delta: float) -> void:
	var target_key := state
	if not _anim_map.has(target_key):
		target_key = "idle"
	if _anim_map.has(target_key):
		var anim_name := str(_anim_map[target_key])
		if anim_name != _current_anim or not _anim_player.is_playing():
			_current_anim = anim_name
			_anim_player.play(anim_name, 0.18)

	if _glb_root != null:
		var target_tilt := 0.0
		if state == "hug":
			target_tilt = deg_to_rad(-10.0)
		elif state == "kiss":
			target_tilt = deg_to_rad(-14.0)
		_glb_root.rotation.x = lerpf(_glb_root.rotation.x, target_tilt, minf(1.0, 8.0 * delta))


func _update_procedural_animation(state: String, move_speed: float, delta: float) -> void:
	if _body_root == null:
		return
	var lerp_t := minf(1.0, 11.0 * delta)

	if state == "sit" or state == "sit_car":
		_body_root.position.y = lerpf(_body_root.position.y, -0.46 if state == "sit_car" else -0.34, lerp_t)
		_body_root.rotation.x = lerpf(_body_root.rotation.x, 0.0, lerp_t)
		_left_leg.rotation.x = lerpf(_left_leg.rotation.x, deg_to_rad(84.0), lerp_t)
		_right_leg.rotation.x = lerpf(_right_leg.rotation.x, deg_to_rad(84.0), lerp_t)
		_left_arm.rotation.x = lerpf(_left_arm.rotation.x, deg_to_rad(26.0), lerp_t)
		_right_arm.rotation.x = lerpf(_right_arm.rotation.x, deg_to_rad(26.0), lerp_t)
		_left_arm.rotation.z = lerpf(_left_arm.rotation.z, 0.0, lerp_t)
		_right_arm.rotation.z = lerpf(_right_arm.rotation.z, 0.0, lerp_t)
	elif state == "hug":
		_body_root.position.y = lerpf(_body_root.position.y, 0.0, lerp_t)
		_body_root.rotation.x = lerpf(_body_root.rotation.x, deg_to_rad(-9.0), lerp_t)
		_left_leg.rotation.x = lerpf(_left_leg.rotation.x, 0.0, lerp_t)
		_right_leg.rotation.x = lerpf(_right_leg.rotation.x, 0.0, lerp_t)
		_left_arm.rotation.x = lerpf(_left_arm.rotation.x, deg_to_rad(72.0), lerp_t)
		_right_arm.rotation.x = lerpf(_right_arm.rotation.x, deg_to_rad(72.0), lerp_t)
		_left_arm.rotation.z = lerpf(_left_arm.rotation.z, deg_to_rad(-24.0), lerp_t)
		_right_arm.rotation.z = lerpf(_right_arm.rotation.z, deg_to_rad(24.0), lerp_t)
	elif state == "kiss":
		_body_root.position.y = lerpf(_body_root.position.y, 0.0, lerp_t)
		_body_root.rotation.x = lerpf(_body_root.rotation.x, deg_to_rad(-13.0), lerp_t)
		_left_leg.rotation.x = lerpf(_left_leg.rotation.x, 0.0, lerp_t)
		_right_leg.rotation.x = lerpf(_right_leg.rotation.x, 0.0, lerp_t)
		_left_arm.rotation.x = lerpf(_left_arm.rotation.x, deg_to_rad(46.0), lerp_t)
		_right_arm.rotation.x = lerpf(_right_arm.rotation.x, deg_to_rad(46.0), lerp_t)
		_left_arm.rotation.z = lerpf(_left_arm.rotation.z, deg_to_rad(-14.0), lerp_t)
		_right_arm.rotation.z = lerpf(_right_arm.rotation.z, deg_to_rad(14.0), lerp_t)
	elif state == "walk" and move_speed > 0.25:
		_walk_phase += delta * clampf(move_speed * 1.45, 5.5, 16.0)
		var swing := sin(_walk_phase) * clampf(move_speed * 0.09, 0.28, 0.72)
		_body_root.position.y = lerpf(_body_root.position.y, absf(cos(_walk_phase)) * 0.04, lerp_t)
		_body_root.rotation.x = lerpf(_body_root.rotation.x, 0.0, lerp_t)
		_left_leg.rotation.x = lerpf(_left_leg.rotation.x, swing, lerp_t)
		_right_leg.rotation.x = lerpf(_right_leg.rotation.x, -swing, lerp_t)
		_left_arm.rotation.x = lerpf(_left_arm.rotation.x, -swing * 0.85, lerp_t)
		_right_arm.rotation.x = lerpf(_right_arm.rotation.x, swing * 0.85, lerp_t)
		_left_arm.rotation.z = lerpf(_left_arm.rotation.z, 0.0, lerp_t)
		_right_arm.rotation.z = lerpf(_right_arm.rotation.z, 0.0, lerp_t)
	else:
		_walk_phase += delta * 2.0
		_body_root.position.y = lerpf(_body_root.position.y, sin(_walk_phase) * 0.012, lerp_t)
		_body_root.rotation.x = lerpf(_body_root.rotation.x, 0.0, lerp_t)
		_left_leg.rotation.x = lerpf(_left_leg.rotation.x, 0.0, lerp_t)
		_right_leg.rotation.x = lerpf(_right_leg.rotation.x, 0.0, lerp_t)
		_left_arm.rotation.x = lerpf(_left_arm.rotation.x, 0.0, lerp_t)
		_right_arm.rotation.x = lerpf(_right_arm.rotation.x, 0.0, lerp_t)
		_left_arm.rotation.z = lerpf(_left_arm.rotation.z, 0.0, lerp_t)
		_right_arm.rotation.z = lerpf(_right_arm.rotation.z, 0.0, lerp_t)
