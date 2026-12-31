extends Node3D

## ============================================================================
## 31 ARALIK YILBAŞI ETKİNLİĞİ (TEK SATIRLA AÇILIP KAPANABİLİR GEÇİCİ MODÜL)
## Etkinlik bittiğinde aşağıdaki satırı `false` yapmanız yeterlidir; şehir ve
## tüm diğer sistemler hiç bozulmadan normal haline döner.
## ============================================================================
const WINTER_EVENT_ENABLED := true

signal new_year_card_requested(title: String, body: String)
signal countdown_updated(text_str: String, active: bool)

var _city_gen: Node = null
var _player: Node3D = null
var _partner: Node3D = null
var _city_audio: Node = null

var _snow_particles: CPUParticles3D = null
var _gift_lid: Node3D = null
var _gift_opened: bool = false
var _glow_mats: Array[StandardMaterial3D] = []

# 2027 Havai Fişek & Geri Sayım
var _show_origin: Vector3 = Vector3.ZERO
var _sky_2027_label: Label3D = null
var _firework_pool: Array[CPUParticles3D] = []
var _countdown_active: bool = false
var _countdown_val: float = 0.0
var _last_countdown_int: int = -1
var _fireworks_timer: float = 0.0
var _next_burst_timer: float = 0.0
var _burst_idx: int = 0
var _rng_state: int = 202731

# Kartopu animasyon listesi
var _snowballs: Array[Dictionary] = []
var _snowball_mesh: SphereMesh = null


func setup_event(city_gen: Node, player: Node3D, partner: Node3D, city_audio: Node, data: Dictionary) -> void:
	for ch in get_children():
		ch.queue_free()
	_glow_mats.clear()
	_firework_pool.clear()
	_snowballs.clear()
	_snow_particles = null
	_gift_lid = null
	_sky_2027_label = null

	if not WINTER_EVENT_ENABLED:
		return

	_city_gen = city_gen
	_player = player
	_partner = partner
	_city_audio = city_audio

	var adalar_pos := Vector2(100.0, 325.0)
	for lm in data.get("landmarks", []):
		if str(lm.get("name", "")).to_lower().contains("adalar"):
			adalar_pos = lm.get("pos", adalar_pos)
			break

	var porsuk_pts: PackedVector2Array = data.get("porsuk_centerline", PackedVector2Array())
	var river_mid := adalar_pos + Vector2(0.0, 12.0)
	var river_dir := Vector2(1.0, 0.0)
	if porsuk_pts.size() >= 4:
		var mi := int(porsuk_pts.size() * 0.5)
		river_mid = porsuk_pts[mi]
		var d := porsuk_pts[mini(mi + 1, porsuk_pts.size() - 1)] - porsuk_pts[maxi(mi - 1, 0)]
		if d.length_squared() > 0.01:
			river_dir = d.normalized()
	var river_nrm := Vector2(-river_dir.y, river_dir.x)

	# Masal Şatosu manzarasına bakan merkezi Yılbaşı Meydanı (iskele yanı)
	var plaza_pos := _safe_dry(river_mid - river_nrm * 15.0 + river_dir * 7.5)
	var castle_dir_pos := river_mid + river_nrm * 26.0
	_show_origin = Vector3(castle_dir_pos.x, 38.0, castle_dir_pos.y)

	_build_light_snowfall()
	_build_giant_tree_and_gift(plaza_pos)
	_build_snowman_and_cocoa(_safe_dry(plaza_pos + river_dir * 4.8))
	_build_fireworks_and_2027_sky()


func _safe_dry(pos_xz: Vector2) -> Vector2:
	if _city_gen != null and _city_gen.has_method("find_nearest_dry_position"):
		return _city_gen.call("find_nearest_dry_position", pos_xz)
	return pos_xz


func _next_rand() -> int:
	_rng_state = (_rng_state * 1103515245 + 12345) & 0x7fffffff
	return _rng_state


func set_time_lighting(level: float) -> void:
	var mult := 4.4 if level > 1.2 else (2.8 if level >= 0.5 else 1.5)
	for m in _glow_mats:
		if m != null:
			m.emission_energy_multiplier = mult


# --- 1) Hafif WebGL2 Dostu Kar Yağışı ---

func _build_light_snowfall() -> void:
	_snow_particles = CPUParticles3D.new()
	_snow_particles.name = "EventSnowParticles"
	_snow_particles.emitting = true
	_snow_particles.amount = 110
	_snow_particles.lifetime = 3.8
	_snow_particles.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
	_snow_particles.emission_box_extents = Vector3(14.0, 1.0, 14.0)
	_snow_particles.direction = Vector3(0.0, -1.0, 0.0)
	_snow_particles.spread = 10.0
	_snow_particles.gravity = Vector3(0.22, -1.35, 0.14)
	_snow_particles.initial_velocity_min = 1.1
	_snow_particles.initial_velocity_max = 1.9
	_snow_particles.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	var sm := BoxMesh.new()
	sm.size = Vector3(0.085, 0.085, 0.085)
	var smat := StandardMaterial3D.new()
	smat.albedo_color = Color(0.96, 0.98, 1.0, 0.88)
	smat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	sm.material = smat
	_snow_particles.mesh = sm
	add_child(_snow_particles)


# --- 2) Dev Yılbaşı Ağacı + Ağaç Altı Sürpriz Hediye Kutusu ---

func _build_giant_tree_and_gift(pos_xz: Vector2) -> void:
	var tree_root := Node3D.new()
	tree_root.name = "DevYilbasiAgaci"
	tree_root.position = Vector3(pos_xz.x, 0.04, pos_xz.y)
	add_child(tree_root)

	var pine_mat := StandardMaterial3D.new()
	pine_mat.albedo_color = Color(0.07, 0.32, 0.15)
	pine_mat.roughness = 0.85
	var snow_tip := StandardMaterial3D.new()
	snow_tip.albedo_color = Color(0.94, 0.97, 1.0)
	snow_tip.roughness = 0.90
	var trunk_mat := StandardMaterial3D.new()
	trunk_mat.albedo_color = Color(0.36, 0.22, 0.12)
	trunk_mat.roughness = 0.90

	var star_mat := StandardMaterial3D.new()
	star_mat.albedo_color = Color(1.0, 0.94, 0.38)
	star_mat.emission_enabled = true
	star_mat.emission = Color(1.0, 0.84, 0.22)
	star_mat.emission_energy_multiplier = 3.2
	_glow_mats.append(star_mat)

	var light_colors: Array[Color] = [
		Color(1.0, 0.22, 0.28),
		Color(1.0, 0.82, 0.18),
		Color(0.24, 0.84, 1.0),
		Color(1.0, 0.36, 0.78),
	]
	var orn_mats: Array[StandardMaterial3D] = []
	for c in light_colors:
		var om := StandardMaterial3D.new()
		om.albedo_color = c
		om.emission_enabled = true
		om.emission = c
		om.emission_energy_multiplier = 2.6
		_glow_mats.append(om)
		orn_mats.append(om)

	var batches: Dictionary = {}
	_batch_cylinder(batches, trunk_mat, 0.42, 0.55, 1.5, 8, Transform3D(Basis.IDENTITY, Vector3(0.0, 0.75, 0.0)))

	var tiers := [
		{"y": 2.4, "r": 3.4, "h": 2.8},
		{"y": 4.4, "r": 2.7, "h": 2.6},
		{"y": 6.2, "r": 2.0, "h": 2.4},
		{"y": 7.8, "r": 1.35, "h": 2.1},
		{"y": 9.2, "r": 0.75, "h": 1.6},
	]
	for ti in range(tiers.size()):
		var td: Dictionary = tiers[ti]
		var ty: float = float(td["y"])
		var tr: float = float(td["r"])
		var th: float = float(td["h"])
		_batch_cylinder(batches, pine_mat, 0.10, tr, th, 10, Transform3D(Basis.IDENTITY, Vector3(0.0, ty, 0.0)))
		# Karlı dal uçları halkası
		_batch_cylinder(batches, snow_tip, tr * 0.92, tr * 1.02, 0.16, 10, Transform3D(Basis.IDENTITY, Vector3(0.0, ty - th * 0.44, 0.0)))
		var orn_cnt := 8 - ti
		for oi in range(orn_cnt):
			var ang := TAU * float(oi) / float(orn_cnt) + float(ti) * 0.55
			var r_o := tr * 0.84
			_batch_box(
				batches,
				orn_mats[(ti + oi) % orn_mats.size()],
				Vector3(0.24, 0.24, 0.24),
				Transform3D(Basis.IDENTITY, Vector3(cos(ang) * r_o, ty - th * 0.28, sin(ang) * r_o))
			)

	# Tepedeki dev parlayan yılbaşı yıldızı
	_batch_box(batches, star_mat, Vector3(0.95, 0.95, 0.26), Transform3D(Basis.IDENTITY, Vector3(0.0, 10.45, 0.0)))
	_batch_box(batches, star_mat, Vector3(0.95, 0.95, 0.26), Transform3D(Basis(Vector3.BACK, PI * 0.25), Vector3(0.0, 10.45, 0.0)))

	var tree_mi := MeshInstance3D.new()
	tree_mi.name = "GiantTreeMesh"
	tree_mi.mesh = _commit_batches_to_mesh(batches)
	tree_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	tree_root.add_child(tree_mi)

	# Ağaç Altı Sürpriz Hediye Kutusu (interactive_winter_gift)
	var gift := Node3D.new()
	gift.name = "SurprizHediyeKutusu"
	gift.position = Vector3(0.0, 0.0, 2.65)
	gift.add_to_group("interactive_winter_gift")
	tree_root.add_child(gift)

	var red_box := StandardMaterial3D.new()
	red_box.albedo_color = Color(0.84, 0.10, 0.18)
	red_box.roughness = 0.36
	var gold_rib := StandardMaterial3D.new()
	gold_rib.albedo_color = Color(1.0, 0.84, 0.24)
	gold_rib.emission_enabled = true
	gold_rib.emission = Color(1.0, 0.78, 0.20)
	gold_rib.emission_energy_multiplier = 2.0
	_glow_mats.append(gold_rib)

	var gb: Dictionary = {}
	_batch_box(gb, red_box, Vector3(1.15, 0.88, 1.15), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.44, 0.0)))
	_batch_box(gb, gold_rib, Vector3(1.20, 0.90, 0.18), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.44, 0.0)))
	_batch_box(gb, gold_rib, Vector3(0.18, 0.90, 1.20), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.44, 0.0)))
	var gmi := MeshInstance3D.new()
	gmi.mesh = _commit_batches_to_mesh(gb)
	gmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	gift.add_child(gmi)

	# Açılabilen hediye kapağı
	_gift_lid = Node3D.new()
	_gift_lid.position = Vector3(0.0, 0.90, -0.58)
	gift.add_child(_gift_lid)
	var lb: Dictionary = {}
	_batch_box(lb, red_box, Vector3(1.24, 0.18, 1.24), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.08, 0.58)))
	_batch_box(lb, gold_rib, Vector3(1.28, 0.20, 0.20), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.09, 0.58)))
	_batch_box(lb, gold_rib, Vector3(0.20, 0.20, 1.28), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.09, 0.58)))
	_batch_box(lb, gold_rib, Vector3(0.42, 0.26, 0.42), Transform3D(Basis.IDENTITY, Vector3(0.0, 0.24, 0.58)))
	var lmi := MeshInstance3D.new()
	lmi.mesh = _commit_batches_to_mesh(lb)
	lmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_gift_lid.add_child(lmi)

	var glbl := Label3D.new()
	glbl.text = "🎁 Sürpriz Yılbaşı Hediyesi"
	glbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	glbl.position = Vector3(0.0, 1.72, 0.0)
	glbl.pixel_size = 0.0056
	glbl.font_size = 36
	glbl.outline_size = 10
	glbl.modulate = Color(1.0, 0.92, 0.62)
	glbl.outline_modulate = Color(0.48, 0.06, 0.12)
	glbl.shaded = false
	glbl.visibility_range_end = 60.0
	gift.add_child(glbl)


# --- 3) Sevimli Kardan Adam + Sıcak Çikolata & Kartopu Köşesi ---

func _build_snowman_and_cocoa(pos_xz: Vector2) -> void:
	var sm_root := Node3D.new()
	sm_root.name = "KardanAdamVeKartopu"
	sm_root.position = Vector3(pos_xz.x, 0.04, pos_xz.y)
	sm_root.add_to_group("interactive_snowball")
	add_child(sm_root)

	var snow := StandardMaterial3D.new()
	snow.albedo_color = Color(0.96, 0.98, 1.0)
	snow.roughness = 0.88
	var carrot := StandardMaterial3D.new()
	carrot.albedo_color = Color(0.96, 0.44, 0.10)
	var scarf := StandardMaterial3D.new()
	scarf.albedo_color = Color(0.84, 0.14, 0.20)
	var hat := StandardMaterial3D.new()
	hat.albedo_color = Color(0.12, 0.12, 0.15)
	var wood := StandardMaterial3D.new()
	wood.albedo_color = Color(0.42, 0.26, 0.14)

	var b: Dictionary = {}
	# Kardan adam gövde, baş, şapka, atkı, havuç burun ve dallar
	_batch_cylinder(b, snow, 0.48, 0.56, 0.72, 10, Transform3D(Basis.IDENTITY, Vector3(0.0, 0.36, 0.0)))
	_batch_cylinder(b, snow, 0.36, 0.44, 0.56, 10, Transform3D(Basis.IDENTITY, Vector3(0.0, 0.96, 0.0)))
	_batch_cylinder(b, snow, 0.25, 0.28, 0.40, 10, Transform3D(Basis.IDENTITY, Vector3(0.0, 1.42, 0.0)))
	_batch_cylinder(b, scarf, 0.30, 0.32, 0.12, 10, Transform3D(Basis.IDENTITY, Vector3(0.0, 1.24, 0.0)))
	_batch_box(b, carrot, Vector3(0.08, 0.08, 0.28), Transform3D(Basis.IDENTITY, Vector3(0.0, 1.42, 0.34)))
	_batch_cylinder(b, hat, 0.36, 0.36, 0.06, 10, Transform3D(Basis.IDENTITY, Vector3(0.0, 1.64, 0.0)))
	_batch_cylinder(b, hat, 0.24, 0.24, 0.34, 10, Transform3D(Basis.IDENTITY, Vector3(0.0, 1.82, 0.0)))
	for ax: float in [-1.0, 1.0]:
		_batch_box(b, wood, Vector3(0.55, 0.06, 0.06), Transform3D(Basis(Vector3.BACK, ax * 0.32), Vector3(ax * 0.56, 1.04, 0.0)))
	# Küçük sıcak çikolata & kartopu sepeti
	_batch_box(b, wood, Vector3(0.85, 0.72, 0.58), Transform3D(Basis.IDENTITY, Vector3(1.15, 0.36, 0.0)))
	_batch_box(b, scarf, Vector3(0.14, 0.16, 0.14), Transform3D(Basis.IDENTITY, Vector3(1.0, 0.80, 0.0)))
	_batch_box(b, scarf, Vector3(0.14, 0.16, 0.14), Transform3D(Basis.IDENTITY, Vector3(1.3, 0.80, 0.0)))

	var mi := MeshInstance3D.new()
	mi.mesh = _commit_batches_to_mesh(b)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	sm_root.add_child(mi)

	var lbl := Label3D.new()
	lbl.text = "⛄ Kartopu & Sıcak Çikolata"
	lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	lbl.position = Vector3(0.45, 2.35, 0.0)
	lbl.pixel_size = 0.0054
	lbl.font_size = 34
	lbl.outline_size = 10
	lbl.modulate = Color(0.92, 0.98, 1.0)
	lbl.outline_modulate = Color(0.12, 0.24, 0.36)
	lbl.shaded = false
	lbl.visibility_range_end = 55.0
	sm_root.add_child(lbl)

	_snowball_mesh = SphereMesh.new()
	_snowball_mesh.radius = 0.11
	_snowball_mesh.height = 0.22
	_snowball_mesh.radial_segments = 8
	_snowball_mesh.rings = 6
	_snowball_mesh.material = snow


func open_surprise_gift() -> void:
	if not WINTER_EVENT_ENABLED:
		return
	if _gift_lid != null and not _gift_opened:
		_gift_opened = true
		var tw := create_tween()
		tw.tween_property(_gift_lid, "rotation:x", deg_to_rad(-108.0), 0.55).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	if _city_audio != null and _city_audio.has_method("play_interaction_chime"):
		_city_audio.call("play_interaction_chime")
	new_year_card_requested.emit(
		"🎄 2027 • Bizim Yılımız",
		"Birlikte giremesek de oyunda yeni yıla beraber gireceğiz... İyi ki varsın Tinkerbell'im, Elf Bebeğim! 2027 bizim yılımız olsun."
	)


func throw_snowball(from_pos: Vector3, to_pos: Vector3) -> void:
	if not WINTER_EVENT_ENABLED or _snowball_mesh == null:
		return
	var sb := MeshInstance3D.new()
	sb.mesh = _snowball_mesh
	sb.position = from_pos + Vector3(0.0, 1.35, 0.0)
	sb.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(sb)
	_snowballs.append({
		"node": sb,
		"start": sb.position,
		"end": to_pos + Vector3(0.0, 1.25, 0.0),
		"t": 0.0,
	})
	if _city_audio != null and _city_audio.has_method("play_interaction_chime"):
		_city_audio.call("play_interaction_chime")


# --- 4) 2027 Havai Fişek Gösterisi & 10'dan Geriye Sayım ---

func _build_fireworks_and_2027_sky() -> void:
	_sky_2027_label = Label3D.new()
	_sky_2027_label.name = "Sky2027Banner"
	_sky_2027_label.text = "✨ 2027 ✨"
	_sky_2027_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_sky_2027_label.shaded = false
	_sky_2027_label.pixel_size = 0.09
	_sky_2027_label.font_size = 112
	_sky_2027_label.outline_size = 24
	_sky_2027_label.modulate = Color(1.0, 0.90, 0.36)
	_sky_2027_label.outline_modulate = Color(1.0, 0.32, 0.56)
	_sky_2027_label.position = _show_origin + Vector3(0.0, 18.0, 0.0)
	_sky_2027_label.visible = false
	add_child(_sky_2027_label)

	# 5 yeniden kullanılan WebGL2 dostu havai fişek patlama havuzu (sıfır kasma)
	var fw_colors: Array[Color] = [
		Color(1.0, 0.84, 0.24), # Altın
		Color(1.0, 0.32, 0.62), # Pembe
		Color(0.24, 0.88, 1.0), # Turkuaz
		Color(1.0, 0.28, 0.24), # Kırmızı
		Color(0.76, 0.44, 1.0), # Mor
	]
	for i in range(fw_colors.size()):
		var p := CPUParticles3D.new()
		p.name = "FireworkBurst_%d" % i
		p.one_shot = true
		p.explosiveness = 0.94
		p.emitting = false
		p.amount = 34
		p.lifetime = 1.65
		p.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
		p.emission_sphere_radius = 0.4
		p.direction = Vector3(0.0, 1.0, 0.0)
		p.spread = 180.0
		p.gravity = Vector3(0.0, -4.2, 0.0)
		p.initial_velocity_min = 9.0
		p.initial_velocity_max = 17.0
		p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

		var fm := BoxMesh.new()
		fm.size = Vector3(0.32, 0.32, 0.32)
		var fmat := StandardMaterial3D.new()
		fmat.albedo_color = fw_colors[i]
		fmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		fm.material = fmat
		p.mesh = fm
		add_child(p)
		_firework_pool.append(p)


func start_new_year_celebration() -> void:
	if not WINTER_EVENT_ENABLED:
		return
	_countdown_active = true
	_countdown_val = 10.0
	_last_countdown_int = -1
	_fireworks_timer = 0.0
	if _sky_2027_label != null:
		_sky_2027_label.visible = false


func _launch_firework_burst() -> void:
	if _firework_pool.is_empty():
		return
	var p := _firework_pool[_burst_idx % _firework_pool.size()]
	_burst_idx += 1
	var ox := float((_next_rand() % 64) - 32)
	var oy := float((_next_rand() % 24) - 4)
	var oz := float((_next_rand() % 44) - 22)
	# Oyuncu konumuna yakın gökyüzü yönü (Masal Şatosu & Samanyolu üstü)
	var base := _show_origin
	if _player != null and _player.global_position.distance_to(_show_origin) > 160.0:
		base = Vector3(_player.global_position.x, 38.0, _player.global_position.z - 42.0)
	p.global_position = base + Vector3(ox, oy, oz)
	p.restart()
	p.emitting = true
	if _city_audio != null and _city_audio.has_method("play_interaction_chime"):
		_city_audio.call("play_interaction_chime")


func _process(delta: float) -> void:
	if not WINTER_EVENT_ENABLED:
		return

	if _snow_particles != null and _player != null:
		var in_interior := (_player.global_position.y < -10.0)
		_snow_particles.emitting = not in_interior
		if not in_interior:
			_snow_particles.global_position = _player.global_position + Vector3(0.0, 13.0, 0.0)

	# Kartopu uçuş animasyonları
	for i in range(_snowballs.size() - 1, -1, -1):
		var item: Dictionary = _snowballs[i]
		var t: float = float(item["t"]) + delta * 1.9
		item["t"] = t
		var sn: Node3D = item["node"]
		if t >= 1.0:
			sn.queue_free()
			_snowballs.remove_at(i)
		else:
			var p_now: Vector3 = (item["start"] as Vector3).lerp(item["end"] as Vector3, t)
			p_now.y += sin(t * PI) * 1.65
			sn.position = p_now

	# 10'dan geriye sayım
	if _countdown_active:
		_countdown_val -= delta
		var cur_int := int(ceil(_countdown_val))
		if cur_int != _last_countdown_int:
			_last_countdown_int = cur_int
			if cur_int > 0:
				countdown_updated.emit("%d" % cur_int, true)
			else:
				_countdown_active = false
				_fireworks_timer = 24.0
				_next_burst_timer = 0.0
				countdown_updated.emit("🎉 MUTLU YILLAR 2027! ✨", true)
				if _sky_2027_label != null:
					var base := _show_origin
					if _player != null and _player.global_position.distance_to(_show_origin) > 160.0:
						base = Vector3(_player.global_position.x, 42.0, _player.global_position.z - 45.0)
					_sky_2027_label.global_position = base + Vector3(0.0, 14.0, 0.0)
					_sky_2027_label.visible = true
				_launch_firework_burst()
				_launch_firework_burst()

	# 2027 Havai Fişek Gösterisi
	if _fireworks_timer > 0.0:
		_fireworks_timer -= delta
		_next_burst_timer -= delta
		if _next_burst_timer <= 0.0:
			_next_burst_timer = 0.72 + float(_next_rand() % 8) * 0.08
			_launch_firework_burst()
		if _fireworks_timer <= 20.0:
			countdown_updated.emit("", false)
		if _sky_2027_label != null and _sky_2027_label.visible:
			var pulse := 1.0 + sin(_fireworks_timer * 4.5) * 0.08
			_sky_2027_label.scale = Vector3(pulse, pulse, pulse)
		if _fireworks_timer <= 0.0 and _sky_2027_label != null:
			_sky_2027_label.visible = false


# --- Geometri Birleştirme Yardımcıları ---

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
