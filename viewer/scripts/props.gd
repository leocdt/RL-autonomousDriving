extends RefCounted
## Mobilier urbain et objets génériques générés par code (aucun fichier externe) :
## feux tricolores à potence avec visières, panneaux stop, lampadaires ; voitures et piétons
## (délégués à car_factory.gd et ped_factory.gd, fonctions gardées ici pour compatibilité).
## Convention : l'avant des objets est l'axe +X local ; rotation.y = cap de la simulation ;
## l'axe +Z local est à droite de l'objet (vers la chaussée pour les feux et lampadaires).

const CarFactory = preload("res://scripts/car_factory.gd")
const PedFactory = preload("res://scripts/ped_factory.gd")

const LIGHT_COLORS := [Color(1, 0.13, 0.08), Color(1, 0.62, 0.05), Color(0.15, 1, 0.45)]

static var _cache := {}


static func mat(c: Color, rough := 0.8, metal := 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = rough
	m.metallic = metal
	return m


static func emissive(c: Color, energy := 2.0) -> StandardMaterial3D:
	var m := mat(c, 0.4)
	m.emission_enabled = true
	m.emission = c
	m.emission_energy_multiplier = energy
	return m


static func _cached_mat(key: String, c: Color, rough := 0.8, metal := 0.0) -> StandardMaterial3D:
	if not _cache.has(key):
		_cache[key] = mat(c, rough, metal)
	return _cache[key]


static func box(size: Vector3, pos: Vector3, m: Material) -> MeshInstance3D:
	var mesh := BoxMesh.new()
	mesh.size = size
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.position = pos
	mi.material_override = m
	return mi


static func cylinder(r_top: float, r_bot: float, h: float, pos: Vector3, m: Material, seg := 12) -> MeshInstance3D:
	var mesh := CylinderMesh.new()
	mesh.top_radius = r_top
	mesh.bottom_radius = r_bot
	mesh.height = h
	mesh.radial_segments = seg
	mesh.rings = 1
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.position = pos
	mi.material_override = m
	return mi


static func sphere(r: float, pos: Vector3, m: Material) -> MeshInstance3D:
	var mesh := SphereMesh.new()
	mesh.radius = r
	mesh.height = 2.0 * r
	mesh.radial_segments = 12
	mesh.rings = 6
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.position = pos
	mi.material_override = m
	return mi


# ---------------------------------------------------------------------------------------------
# outils SurfaceTool (pièces fusionnées dans un seul maillage)

## Triangle orienté vers la normale n (Godot : faces avant dans le sens horaire).
static func st_tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, na: Vector3, nb := Vector3.ZERO, nc := Vector3.ZERO) -> void:
	if nb == Vector3.ZERO:
		nb = na
	if nc == Vector3.ZERO:
		nc = na
	if (b - a).cross(c - a).dot(na + nb + nc) > 0.0:
		var t := b
		b = c
		c = t
		var tn := nb
		nb = nc
		nc = tn
	st.set_normal(na)
	st.add_vertex(a)
	st.set_normal(nb)
	st.add_vertex(b)
	st.set_normal(nc)
	st.add_vertex(c)

static func st_box(st: SurfaceTool, c: Vector3, size: Vector3, basis := Basis()) -> void:
	var h := size / 2.0
	var faces := [[Vector3.RIGHT, Vector3.UP, Vector3.BACK], [Vector3.LEFT, Vector3.UP, Vector3.FORWARD],
		[Vector3.UP, Vector3.BACK, Vector3.RIGHT], [Vector3.DOWN, Vector3.FORWARD, Vector3.RIGHT],
		[Vector3.BACK, Vector3.RIGHT, Vector3.UP], [Vector3.FORWARD, Vector3.LEFT, Vector3.UP]]
	for f in faces:
		var n: Vector3 = f[0]
		var u: Vector3 = f[1]
		var v: Vector3 = f[2]
		var o := n * h
		var q := [o - u * h - v * h, o + u * h - v * h, o + u * h + v * h, o - u * h + v * h]
		var wn := (basis * n).normalized()
		var w: Array = []
		for k in 4:
			w.append(c + basis * q[k])
		st_tri(st, w[0], w[1], w[2], wn)
		st_tri(st, w[0], w[2], w[3], wn)


## Cylindre (ou tronc de cône) d'axe local `axis` (unitaire), du point a au point b.
static func st_cyl(st: SurfaceTool, a: Vector3, b: Vector3, ra: float, rb: float, seg := 10, caps := true) -> void:
	var ax := (b - a).normalized()
	var t := ax.cross(Vector3.UP if absf(ax.y) < 0.9 else Vector3.RIGHT).normalized()
	var u := ax.cross(t)
	for k in seg:
		var a0 := TAU * k / seg
		var a1 := TAU * (k + 1) / seg
		var d0 := t * cos(a0) + u * sin(a0)
		var d1 := t * cos(a1) + u * sin(a1)
		st_tri(st, a + d0 * ra, b + d0 * rb, b + d1 * rb, d0, d0, d1)
		st_tri(st, a + d0 * ra, b + d1 * rb, a + d1 * ra, d0, d1, d1)
		if caps:
			st_tri(st, a, a + d0 * ra, a + d1 * ra, -ax)
			st_tri(st, b, b + d0 * rb, b + d1 * rb, ax)


# ---------------------------------------------------------------------------------------------
# feux tricolores

## Boîtier (3 feux + visières + plaque de contraste), centré en `c`, face vers +X.
static func _head_mesh(scale_k: float) -> ArrayMesh:
	var key := "head_%.2f" % scale_k
	if _cache.has(key):
		return _cache[key]
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var s := scale_k
	st_box(st, Vector3(0, 0, 0), Vector3(0.26, 0.86, 0.3) * s)                 # boîtier
	st_box(st, Vector3(-0.02 * s, 0, 0), Vector3(0.03, 1.08, 0.52) * s)        # plaque de contraste
	for i in 3:
		var y := (0.27 - 0.27 * i) * s
		# visière : demi-tube au-dessus de chaque feu
		for k in 6:
			var a0 := PI * k / 6.0
			var a1 := PI * (k + 1) / 6.0
			var r := 0.115 * s
			var p0 := Vector3(0.13 * s, y + cos(a0 - PI / 2.0) * 0.0, 0)
			var d0 := Vector3(0, sin(a0), cos(a0)) * r
			var d1 := Vector3(0, sin(a1), cos(a1)) * r
			var q := [p0 + d0, p0 + d0 + Vector3(0.2 * s, 0.02 * s, 0), p0 + d1 + Vector3(0.2 * s, 0.02 * s, 0), p0 + d1]
			var n0 := d0.normalized()
			st_tri(st, q[0], q[1], q[2], n0)
			st_tri(st, q[0], q[2], q[3], n0)
			st_tri(st, q[0], q[1], q[2], -n0)
			st_tri(st, q[0], q[2], q[3], -n0)
	var mesh := st.commit()
	_cache[key] = mesh
	return mesh


static func _lens_mesh() -> SphereMesh:
	if not _cache.has("lens"):
		var m := SphereMesh.new()
		m.radius = 0.1
		m.height = 0.08
		m.radial_segments = 14
		m.rings = 4
		m.is_hemisphere = false
		_cache["lens"] = m
	return _cache["lens"]


## Feu tricolore à potence : mât au bord de la chaussée, bras au-dessus de la voie (+Z local),
## boîtier principal suspendu au-dessus de la voie et répétiteur à hauteur des yeux sur le mât.
static func make_traffic_light(arm := 2.9) -> Node3D:
	var n := Node3D.new()
	var metal := _cached_mat("tl_metal", Color(0.16, 0.17, 0.18), 0.55, 0.5)
	var body := _cached_mat("tl_body", Color(0.04, 0.04, 0.045), 0.7)
	var key := "tl_static_%.2f" % arm
	if not _cache.has(key):
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		st_cyl(st, Vector3(0, 0, 0), Vector3(0, 6.0, 0), 0.1, 0.075, 12)
		st_cyl(st, Vector3(0, 0, 0), Vector3(0, 0.4, 0), 0.16, 0.13, 12)             # socle
		st_cyl(st, Vector3(0, 5.75, 0), Vector3(0, 5.75, arm + 0.25), 0.06, 0.05, 8)  # bras
		st_cyl(st, Vector3(0, 4.6, 0), Vector3(0, 5.72, arm * 0.45), 0.035, 0.035, 6) # hauban
		st_cyl(st, Vector3(0, 5.75, arm), Vector3(0, 5.4, arm), 0.03, 0.03, 6)         # suspente
		_cache[key] = st.commit()
	var pole := MeshInstance3D.new()
	pole.mesh = _cache[key]
	pole.material_override = metal
	n.add_child(pole)
	var mats: Array = []
	for i in 3:
		var m := StandardMaterial3D.new()
		m.albedo_color = LIGHT_COLORS[i].darkened(0.85)
		m.roughness = 0.15
		m.emission_enabled = true
		m.emission = LIGHT_COLORS[i]
		m.emission_energy_multiplier = 0.0
		mats.append(m)
	for h in [[Vector3(0.0, 4.95, arm), 1.0], [Vector3(0.12, 2.55, 0.0), 0.72]]:
		var c: Vector3 = h[0]
		var s: float = h[1]
		var head := MeshInstance3D.new()
		head.mesh = _head_mesh(s)
		head.material_override = body
		head.position = c
		n.add_child(head)
		for i in 3:
			var lens := MeshInstance3D.new()
			lens.mesh = _lens_mesh()
			lens.material_override = mats[i]
			lens.position = c + Vector3(0.12 * s, (0.27 - 0.27 * i) * s, 0)
			lens.scale = Vector3(0.6, 1, 1) * s
			lens.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			n.add_child(lens)
	n.set_meta("lamps", mats)
	return n


static func set_light_state(n: Node3D, state: int) -> void:
	## state : 0 vert, 1 orange, 2 rouge
	if n.has_meta("state") and int(n.get_meta("state")) == state:
		return
	n.set_meta("state", state)
	var lamps: Array = n.get_meta("lamps")
	var on := [state == 2, state == 1, state == 0]
	for i in 3:
		var m: StandardMaterial3D = lamps[i]
		m.emission_energy_multiplier = 5.0 if on[i] else 0.0
		m.albedo_color = LIGHT_COLORS[i] if on[i] else LIGHT_COLORS[i].darkened(0.85)


# ---------------------------------------------------------------------------------------------
# panneau stop

static func _octagon(st: SurfaceTool, c: Vector3, r: float, nx: float) -> void:
	for k in 8:
		var a0 := TAU * (k + 0.5) / 8.0
		var a1 := TAU * (k + 1.5) / 8.0
		st_tri(st, c, c + Vector3(0, sin(a0), cos(a0)) * r, c + Vector3(0, sin(a1), cos(a1)) * r, Vector3(nx, 0, 0))


## « Cédez le passage » : triangle pointe en bas, bord rouge, face vers +X.
static func make_yield_sign() -> Node3D:
	var n := Node3D.new()
	if not _cache.has("yield_parts"):
		var parts: Array = []
		for q in [[0.0, 0.52, -1.0], [0.012, 0.52, 1.0], [0.02, 0.33, 1.0]]:
			var st := SurfaceTool.new()
			st.begin(Mesh.PRIMITIVE_TRIANGLES)
			var r: float = q[1]
			var c := Vector3(q[0], 2.2, 0)
			st_tri(st, c + Vector3(0, r * 0.5, r * 0.87), c + Vector3(0, r * 0.5, -r * 0.87), c + Vector3(0, -r, 0), Vector3(q[2], 0, 0))
			parts.append(st.commit())
		var pole := SurfaceTool.new()
		pole.begin(Mesh.PRIMITIVE_TRIANGLES)
		st_cyl(pole, Vector3(-0.04, 0, 0), Vector3(-0.04, 2.45, 0), 0.035, 0.035, 8)
		parts.append(pole.commit())
		_cache["yield_parts"] = parts
	var grey := _cached_mat("stop_pole", Color(0.62, 0.63, 0.65), 0.45, 0.6)
	var mats := [_two_sided("yield_back", Color(0.6, 0.61, 0.63)), _two_sided("yield_red", Color(0.78, 0.04, 0.05)),
			_two_sided("yield_white", Color(0.95, 0.95, 0.95)), grey]
	for i in 4:
		var mi := MeshInstance3D.new()
		mi.mesh = _cache["yield_parts"][i]
		mi.material_override = mats[i]
		n.add_child(mi)
	return n


static func _two_sided(key: String, c: Color) -> StandardMaterial3D:
	if not _cache.has(key):
		var m := mat(c, 0.5)
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
		_cache[key] = m
	return _cache[key]


static func make_stop_sign() -> Node3D:
	var n := Node3D.new()
	if not _cache.has("stop_parts"):
		var pole := SurfaceTool.new()
		pole.begin(Mesh.PRIMITIVE_TRIANGLES)
		st_cyl(pole, Vector3(0, 0, 0), Vector3(0, 2.55, 0), 0.035, 0.035, 8)
		_octagon(pole, Vector3(0.0, 2.2, 0), 0.47, -1.0)              # dos gris
		var white := SurfaceTool.new()
		white.begin(Mesh.PRIMITIVE_TRIANGLES)
		_octagon(white, Vector3(0.012, 2.2, 0), 0.47, 1.0)
		var red := SurfaceTool.new()
		red.begin(Mesh.PRIMITIVE_TRIANGLES)
		_octagon(red, Vector3(0.02, 2.2, 0), 0.425, 1.0)
		_cache["stop_parts"] = [pole.commit(), white.commit(), red.commit()]
	var parts: Array = _cache["stop_parts"]
	var mats := [_cached_mat("stop_pole", Color(0.62, 0.63, 0.65), 0.45, 0.6),
			_cached_mat("stop_white", Color(0.95, 0.95, 0.95), 0.5), _cached_mat("stop_red", Color(0.78, 0.04, 0.05), 0.45)]
	for i in 3:
		var mi := MeshInstance3D.new()
		mi.mesh = parts[i]
		mi.material_override = mats[i]
		n.add_child(mi)
	var lbl := Label3D.new()
	lbl.text = "STOP"
	lbl.font_size = 96
	lbl.pixel_size = 0.0026
	lbl.outline_size = 0
	lbl.modulate = Color(1, 1, 1)
	lbl.double_sided = false
	lbl.position = Vector3(0.03, 2.2, 0)
	lbl.rotation = Vector3(0, PI / 2, 0)
	n.add_child(lbl)
	return n


# ---------------------------------------------------------------------------------------------
# panneau de limitation de vitesse (disque rouge, fond blanc, nombre noir), face vers +X

static func _disc(st: SurfaceTool, c: Vector3, r: float, nx: float, seg := 20) -> void:
	for k in seg:
		var a0 := TAU * k / seg
		var a1 := TAU * (k + 1) / seg
		st_tri(st, c, c + Vector3(0, sin(a0), cos(a0)) * r, c + Vector3(0, sin(a1), cos(a1)) * r, Vector3(nx, 0, 0))


static func make_speed_sign(limit: int) -> Node3D:
	var n := Node3D.new()
	if not _cache.has("speed_parts"):
		var pole := SurfaceTool.new()
		pole.begin(Mesh.PRIMITIVE_TRIANGLES)
		st_cyl(pole, Vector3(0, 0, 0), Vector3(0, 2.35, 0), 0.035, 0.035, 8)
		_disc(pole, Vector3(-0.005, 2.0, 0), 0.36, -1.0)
		var red := SurfaceTool.new()
		red.begin(Mesh.PRIMITIVE_TRIANGLES)
		_disc(red, Vector3(0.012, 2.0, 0), 0.36, 1.0)
		var white := SurfaceTool.new()
		white.begin(Mesh.PRIMITIVE_TRIANGLES)
		_disc(white, Vector3(0.02, 2.0, 0), 0.27, 1.0)
		_cache["speed_parts"] = [pole.commit(), red.commit(), white.commit()]
	var parts: Array = _cache["speed_parts"]
	var mats := [_cached_mat("stop_pole", Color(0.62, 0.63, 0.65), 0.45, 0.6),
			_cached_mat("stop_red", Color(0.78, 0.04, 0.05), 0.45), _cached_mat("stop_white", Color(0.95, 0.95, 0.95), 0.5)]
	for i in 3:
		var mi := MeshInstance3D.new()
		mi.mesh = parts[i]
		mi.material_override = mats[i]
		n.add_child(mi)
	var lbl := Label3D.new()
	lbl.text = str(limit)
	lbl.font_size = 96
	lbl.pixel_size = 0.0032 if limit < 100 else 0.0026
	lbl.outline_size = 0
	lbl.modulate = Color(0.05, 0.05, 0.05)
	lbl.double_sided = false
	lbl.position = Vector3(0.03, 2.0, 0)
	lbl.rotation = Vector3(0, PI / 2, 0)
	n.add_child(lbl)
	return n


# ---------------------------------------------------------------------------------------------
# lampadaire : mât, crosse vers +Z local (au-dessus de la chaussée), tête plate

static func lamp_meshes() -> Array:
	if not _cache.has("lamp"):
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		st_cyl(st, Vector3(0, 0, 0), Vector3(0, 7.2, 0), 0.1, 0.06, 10)
		st_cyl(st, Vector3(0, 0, 0), Vector3(0, 0.6, 0), 0.15, 0.13, 10)
		var prev := Vector3(0, 7.2, 0)
		for k in range(1, 7):                                     # crosse courbe
			var a := PI / 2.0 * k / 6.0
			var p := Vector3(0, 7.2 + sin(a) * 0.5, (1.0 - cos(a)) * 1.0)
			st_cyl(st, prev, p, 0.05, 0.045, 6, false)
			prev = p
		st_cyl(st, prev, prev + Vector3(0, 0.0, 0.9), 0.045, 0.04, 6)
		var hc := prev + Vector3(0, -0.02, 1.15)
		st_box(st, hc, Vector3(0.36, 0.12, 0.75))
		var glass := SurfaceTool.new()
		glass.begin(Mesh.PRIMITIVE_TRIANGLES)
		st_box(glass, hc + Vector3(0, -0.07, 0), Vector3(0.3, 0.03, 0.62))
		_cache["lamp"] = [st.commit(), glass.commit(), hc]
	return _cache["lamp"]


# ---------------------------------------------------------------------------------------------
# compatibilité

static func make_car(color: Color, model := -1, seed := 0, dynamic_lights := false, parked := false) -> Node3D:
	return CarFactory.make_car(color, model, seed, dynamic_lights, parked)


static func make_ped(id: int) -> Node3D:
	return PedFactory.make_ped(id)
