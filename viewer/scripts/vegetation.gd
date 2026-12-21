extends RefCounted
## Végétation procédurale low-poly (arbres, buissons) en MultiMesh découpés en tuiles spatiales.
## Entrée : décor JSON `trees` = [[x, y, échelle, type], ...] (type 0 conifère, 1 feuillu).
## Sept variantes générées une fois (ArrayMesh à facettes, couleurs de sommets avec faux AO) :
##   conifères : épicéa à étages, sapin élancé (cyprès), pin sylvestre
##   feuillus  : feuillu rond multi-boules, feuillu ovale, bouleau à tronc clair, buisson
## La variante est tirée de façon déterministe par la position et le type ; la couleur
## d'instance (teinte) est multipliée par la couleur de sommet. Balancement au vent dans
## shaders/tree.gdshader (UV.x = poids de balancement, UV.y = 1 pour le feuillage).

const TILE := 128.0
const LOD_DIST := 150.0      # au-delà (distance caméra - centre de tuile), version simplifiée

enum { SPRUCE, FIR, PINE, ROUND, OVAL, BIRCH, BUSH, N_VARIANTS }

const TRUNK := Color(0.47, 0.35, 0.25)
const TRUNK_DARK := Color(0.38, 0.29, 0.22)
const CONIFER := Color(0.24, 0.42, 0.27)
const LEAF := Color(0.42, 0.62, 0.26)
const LEAF_DARK := Color(0.34, 0.54, 0.23)
const BIRCH_LEAF := Color(0.58, 0.72, 0.3)
const BUSH_COL := Color(0.36, 0.55, 0.24)


static func v3(x: float, y: float, h := 0.0) -> Vector3:
	return Vector3(x, h, -y)


# ---------------------------------------------------------------------------------------------
# construction de maillage à facettes (une normale et une couleur par triangle)

class MB:
	var v := PackedVector3Array()
	var n := PackedVector3Array()
	var c := PackedColorArray()
	var t := PackedVector2Array()
	var height := 8.0             # hauteur de référence pour le poids de balancement
	var foliage := 1.0

	func _sway(p: Vector3) -> float:
		var h := clampf(p.y / height, 0.0, 1.0)
		return h * h * (0.4 + 0.6 * foliage)

	## triangle a, b, c dans le sens trigo vu de l'extérieur
	func tri(a: Vector3, b: Vector3, cc: Vector3, col: Color) -> void:
		var nn := (b - a).cross(cc - a).normalized()
		for p in [a, cc, b]:
			v.append(p)
			n.append(nn)
			c.append(col)
			t.append(Vector2(_sway(p), foliage))

	func commit() -> ArrayMesh:
		var arr := []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = v
		arr[Mesh.ARRAY_NORMAL] = n
		arr[Mesh.ARRAY_COLOR] = c
		arr[Mesh.ARRAY_TEX_UV] = t
		var m := ArrayMesh.new()
		m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
		return m


## faux AO : assombrit le bas et l'intérieur du feuillage, éclaircit le haut ; légère variation par face
static func _shade(col: Color, rel_h: float, rng: RandomNumberGenerator, amount := 1.0) -> Color:
	var k := lerpf(0.58, 1.12, clampf(rel_h, 0.0, 1.0))
	k = lerpf(1.0, k, amount) * rng.randf_range(0.93, 1.07)
	return Color(col.r * k, col.g * k, col.b * k)


## tronc (tronc de cône sans bouchons), éventuellement courbé, en plusieurs segments
static func _trunk(mb: MB, base: Vector3, top: Vector3, r0: float, r1: float, sides: int, col: Color,
		rng: RandomNumberGenerator, segs := 1, bands := false) -> void:
	mb.foliage = 0.0
	var rings: Array = []
	for s in segs + 1:
		var f := float(s) / segs
		var ctr := base.lerp(top, f)
		var r := lerpf(r0, r1, f)
		var ring: Array = []
		for i in sides:
			var a := TAU * i / sides
			ring.append(ctr + Vector3(cos(a) * r, 0, -sin(a) * r))
		rings.append(ring)
	for s in segs:
		var cs := col
		if bands:
			# bouleau : écorce blanche avec des bandes sombres irrégulières
			cs = Color(0.88, 0.87, 0.82) if rng.randf() < 0.7 else Color(0.25, 0.23, 0.21)
		for i in sides:
			var a: Vector3 = rings[s][i]
			var b: Vector3 = rings[s][(i + 1) % sides]
			var cc: Vector3 = rings[s + 1][(i + 1) % sides]
			var d: Vector3 = rings[s + 1][i]
			var k := rng.randf_range(0.88, 1.08)
			var fc := Color(cs.r * k, cs.g * k, cs.b * k)
			mb.tri(a, b, cc, fc)
			mb.tri(a, cc, d, fc)
	mb.foliage = 1.0


## étage de conifère : base en étoile (pointes tombantes), sommet, dessous concave sombre
static func _tier(mb: MB, y0: float, y1: float, r: float, points: int, col: Color, rng: RandomNumberGenerator,
		h_total: float) -> void:
	var ring: Array = []
	var off := rng.randf() * TAU
	for i in points * 2:
		var a := off + TAU * i / (points * 2)
		var rr := r * (1.0 if i % 2 == 0 else 0.72) * rng.randf_range(0.9, 1.08)
		var droop := (0.0 if i % 2 == 0 else 0.18) * r
		ring.append(Vector3(cos(a) * rr, y0 + droop + rng.randf_range(-0.05, 0.05), -sin(a) * rr))
	var apex := Vector3(rng.randf_range(-0.05, 0.05), y1, rng.randf_range(-0.05, 0.05))
	var under := Vector3(0, y0 + (y1 - y0) * 0.3, 0)
	var m := ring.size()
	for i in m:
		var a: Vector3 = ring[i]
		var b: Vector3 = ring[(i + 1) % m]
		var mid := (a + b + apex) / 3.0
		mb.tri(a, b, apex, _shade(col, mid.y / h_total * 0.6 + 0.45, rng))
		mb.tri(b, a, under, _shade(col, 0.0, rng, 0.9))


## boule de feuillage : ellipsoïde latitude/longitude déformée aléatoirement
static func _blob(mb: MB, ctr: Vector3, rad: Vector3, segs: int, rings: int, col: Color, rng: RandomNumberGenerator,
		jitter := 0.12) -> void:
	var grid: Array = []
	var rot := rng.randf() * TAU
	for j in rings + 1:
		var lat := PI * (float(j) / rings - 0.5)
		var row: Array = []
		for i in segs:
			var lon := rot + TAU * (i + 0.5 * (j % 2)) / segs
			var p := Vector3(cos(lat) * cos(lon), sin(lat), -cos(lat) * sin(lon))
			var jj := 1.0 + rng.randf_range(-jitter, jitter) if (j > 0 and j < rings) else 1.0
			row.append(ctr + Vector3(p.x * rad.x, p.y * rad.y, p.z * rad.z) * jj)
		grid.append(row)
	var y_lo := ctr.y - rad.y
	var span := 2.0 * rad.y
	for j in rings:
		for i in segs:
			var a: Vector3 = grid[j][i]
			var b: Vector3 = grid[j][(i + 1) % segs]
			var cc: Vector3 = grid[j + 1][(i + 1) % segs]
			var d: Vector3 = grid[j + 1][i]
			# bandes polaires : un seul triangle non dégénéré
			if j > 0:
				var p1 := (a + b + cc) / 3.0
				mb.tri(a, b, cc, _shade(col, (p1.y - y_lo) / span, rng))
			if j < rings - 1:
				var p2 := (a + cc + d) / 3.0
				mb.tri(a, cc, d, _shade(col, (p2.y - y_lo) / span, rng))


# ---------------------------------------------------------------------------------------------
# variantes (hauteurs pour une échelle 1)

static func _make(variant: int) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 1000 + variant * 77
	var mb := MB.new()
	match variant:
		SPRUCE:
			mb.height = 9.5
			_trunk(mb, Vector3.ZERO, Vector3(0, 2.2, 0), 0.24, 0.16, 5, TRUNK, rng)
			var tiers := [[1.4, 4.2, 2.5], [3.0, 5.9, 2.0], [4.6, 7.6, 1.5], [6.3, 9.5, 0.95]]
			for tdef in tiers:
				_tier(mb, tdef[0], tdef[1], tdef[2], 6, CONIFER, rng, 9.5)
		FIR:
			mb.height = 10.0
			_trunk(mb, Vector3.ZERO, Vector3(0, 1.2, 0), 0.2, 0.15, 5, TRUNK, rng)
			# fuseau élancé (cyprès / sapin étroit)
			var prof := [[0.8, 0.6], [1.8, 1.3], [3.3, 1.5], [5.0, 1.35], [6.6, 1.05], [8.1, 0.65], [9.2, 0.3], [10.0, 0.0]]
			var sides := 8
			var rings: Array = []
			for pr in prof:
				var ring: Array = []
				for i in sides:
					var a := TAU * (i + 0.5 * (rings.size() % 2)) / sides
					var r: float = pr[1] * rng.randf_range(0.88, 1.1)
					ring.append(Vector3(cos(a) * r, float(pr[0]) + rng.randf_range(-0.1, 0.1), -sin(a) * r))
				rings.append(ring)
			var col := CONIFER.lerp(Color(0.16, 0.32, 0.2), 0.5)
			for s in rings.size() - 1:
				for i in sides:
					var a: Vector3 = rings[s][i]
					var b: Vector3 = rings[s][(i + 1) % sides]
					var cc: Vector3 = rings[s + 1][(i + 1) % sides]
					var d: Vector3 = rings[s + 1][i]
					var rel := (a.y + cc.y) * 0.5 / 10.0
					mb.tri(a, b, cc, _shade(col, rel * 0.8 + 0.25, rng))
					if s < rings.size() - 2:
						mb.tri(a, cc, d, _shade(col, rel * 0.8 + 0.25, rng))
			var bottom: Array = rings[0]
			var bc := Vector3(0, 1.1, 0)
			for i in sides:
				mb.tri(bottom[(i + 1) % sides], bottom[i], bc, _shade(col, 0.0, rng))
		PINE:
			mb.height = 10.0
			var bark := Color(0.56, 0.38, 0.26)
			_trunk(mb, Vector3.ZERO, Vector3(0.2, 4.6, 0.1), 0.25, 0.17, 6, bark, rng, 2)
			_trunk(mb, Vector3(0.2, 4.6, 0.1), Vector3(0.05, 8.2, -0.1), 0.17, 0.09, 5, bark.lightened(0.1), rng)
			_trunk(mb, Vector3(0.2, 5.0, 0.08), Vector3(1.4, 6.4, 0.6), 0.09, 0.05, 4, bark, rng)
			_trunk(mb, Vector3(0.15, 5.6, 0.0), Vector3(-1.3, 7.0, -0.5), 0.08, 0.05, 4, bark, rng)
			var pc := Color(0.27, 0.46, 0.29)
			_blob(mb, Vector3(0.05, 8.7, -0.1), Vector3(1.7, 1.15, 1.6), 7, 4, pc.lightened(0.04), rng, 0.14)
			_blob(mb, Vector3(1.5, 6.8, 0.6), Vector3(1.4, 0.9, 1.3), 6, 4, pc, rng, 0.14)
			_blob(mb, Vector3(-1.3, 7.4, -0.6), Vector3(1.35, 0.9, 1.3), 6, 4, pc, rng, 0.14)
			_blob(mb, Vector3(0.3, 7.6, 1.0), Vector3(1.2, 0.85, 1.1), 6, 4, pc.darkened(0.04), rng, 0.14)
			_blob(mb, Vector3(-0.4, 6.2, -0.2), Vector3(1.1, 0.7, 1.1), 6, 4, pc.darkened(0.08), rng, 0.14)
		ROUND:
			mb.height = 8.0
			_trunk(mb, Vector3.ZERO, Vector3(0.1, 3.4, 0.0), 0.24, 0.17, 6, TRUNK, rng)
			_trunk(mb, Vector3(0.1, 3.0, 0.0), Vector3(1.1, 4.5, 0.3), 0.1, 0.06, 4, TRUNK, rng)
			_trunk(mb, Vector3(0.05, 3.2, 0.0), Vector3(-0.9, 4.7, -0.4), 0.1, 0.06, 4, TRUNK, rng)
			_blob(mb, Vector3(0.0, 5.4, 0.0), Vector3(2.3, 1.9, 2.3), 7, 4, LEAF, rng)
			_blob(mb, Vector3(1.3, 4.6, 0.6), Vector3(1.5, 1.3, 1.5), 6, 4, LEAF, rng)
			_blob(mb, Vector3(-1.2, 4.8, -0.7), Vector3(1.5, 1.3, 1.5), 6, 4, LEAF_DARK, rng)
			_blob(mb, Vector3(0.3, 6.6, -0.3), Vector3(1.4, 1.2, 1.4), 6, 4, LEAF.lightened(0.05), rng)
		OVAL:
			mb.height = 9.0
			_trunk(mb, Vector3.ZERO, Vector3(0, 2.8, 0), 0.22, 0.16, 6, TRUNK_DARK, rng)
			_blob(mb, Vector3(0, 5.6, 0), Vector3(1.9, 3.3, 1.9), 8, 6, LEAF_DARK, rng, 0.1)
			_blob(mb, Vector3(0.9, 4.4, 0.5), Vector3(1.1, 1.4, 1.1), 6, 4, LEAF_DARK, rng)
			_blob(mb, Vector3(-0.8, 6.4, -0.4), Vector3(1.0, 1.3, 1.0), 6, 4, LEAF_DARK.lightened(0.06), rng)
		BIRCH:
			mb.height = 8.5
			_trunk(mb, Vector3.ZERO, Vector3(0.15, 6.5, 0.05), 0.15, 0.07, 5, Color(0.88, 0.87, 0.82), rng, 4, true)
			_blob(mb, Vector3(0.1, 6.6, 0.0), Vector3(1.4, 1.6, 1.4), 6, 4, BIRCH_LEAF, rng, 0.15)
			_blob(mb, Vector3(0.7, 5.3, 0.4), Vector3(1.05, 1.15, 1.05), 6, 4, BIRCH_LEAF, rng, 0.15)
			_blob(mb, Vector3(-0.6, 5.0, -0.3), Vector3(1.0, 1.1, 1.0), 6, 4, BIRCH_LEAF.darkened(0.05), rng, 0.15)
			_blob(mb, Vector3(0.2, 7.7, 0.1), Vector3(0.8, 0.9, 0.8), 6, 4, BIRCH_LEAF.lightened(0.05), rng, 0.15)
		BUSH:
			mb.height = 2.2
			_blob(mb, Vector3(0, 0.75, 0), Vector3(1.25, 0.85, 1.2), 7, 4, BUSH_COL, rng, 0.15)
			_blob(mb, Vector3(0.8, 0.55, 0.45), Vector3(0.8, 0.6, 0.8), 6, 4, BUSH_COL.lightened(0.04), rng, 0.15)
			_blob(mb, Vector3(-0.7, 0.5, -0.5), Vector3(0.75, 0.55, 0.75), 6, 4, BUSH_COL.darkened(0.05), rng, 0.15)
	return mb.commit()


## version lointaine (~25-50 triangles) : même silhouette et mêmes couleurs, moins de facettes
static func _make_lod(variant: int) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 5000 + variant * 77
	var mb := MB.new()
	match variant:
		SPRUCE:
			mb.height = 9.5
			_trunk(mb, Vector3.ZERO, Vector3(0, 2.0, 0), 0.24, 0.16, 3, TRUNK, rng)
			_tier(mb, 1.4, 5.6, 2.45, 3, CONIFER, rng, 9.5)
			_tier(mb, 4.2, 9.5, 1.6, 3, CONIFER, rng, 9.5)
		FIR:
			mb.height = 10.0
			_trunk(mb, Vector3.ZERO, Vector3(0, 1.2, 0), 0.2, 0.15, 3, TRUNK, rng)
			var col := CONIFER.lerp(Color(0.16, 0.32, 0.2), 0.5)
			var prof := [[0.8, 0.6], [3.3, 1.5], [6.6, 1.05], [10.0, 0.0]]
			var sides := 5
			var rings: Array = []
			for pr in prof:
				var ring: Array = []
				for i in sides:
					var a := TAU * (i + 0.5 * (rings.size() % 2)) / sides
					ring.append(Vector3(cos(a) * pr[1], pr[0], -sin(a) * pr[1]))
				rings.append(ring)
			for st in rings.size() - 1:
				for i in sides:
					var a: Vector3 = rings[st][i]
					var b: Vector3 = rings[st][(i + 1) % sides]
					var cc: Vector3 = rings[st + 1][(i + 1) % sides]
					var d: Vector3 = rings[st + 1][i]
					var rel := (a.y + cc.y) * 0.5 / 10.0
					mb.tri(a, b, cc, _shade(col, rel * 0.8 + 0.25, rng))
					if st < rings.size() - 2:
						mb.tri(a, cc, d, _shade(col, rel * 0.8 + 0.25, rng))
			for i in sides:
				mb.tri(rings[0][(i + 1) % sides], rings[0][i], Vector3(0, 1.1, 0), _shade(col, 0.0, rng))
		PINE:
			mb.height = 10.0
			var bark := Color(0.56, 0.38, 0.26)
			_trunk(mb, Vector3.ZERO, Vector3(0.1, 7.8, 0.0), 0.24, 0.1, 3, bark, rng)
			var pc := Color(0.27, 0.46, 0.29)
			_blob(mb, Vector3(0.05, 8.5, -0.1), Vector3(1.9, 1.2, 1.8), 5, 3, pc.lightened(0.04), rng, 0.1)
			_blob(mb, Vector3(0.0, 6.9, 0.2), Vector3(2.1, 0.9, 1.9), 5, 3, pc.darkened(0.04), rng, 0.1)
		ROUND:
			mb.height = 8.0
			_trunk(mb, Vector3.ZERO, Vector3(0.1, 3.6, 0.0), 0.24, 0.16, 3, TRUNK, rng)
			_blob(mb, Vector3(0.0, 5.3, 0.0), Vector3(2.6, 2.1, 2.6), 6, 3, LEAF, rng, 0.08)
			_blob(mb, Vector3(0.6, 4.6, 0.3), Vector3(1.8, 1.4, 1.8), 5, 3, LEAF_DARK, rng, 0.08)
		OVAL:
			mb.height = 9.0
			_trunk(mb, Vector3.ZERO, Vector3(0, 2.8, 0), 0.22, 0.16, 3, TRUNK_DARK, rng)
			_blob(mb, Vector3(0, 5.6, 0), Vector3(2.0, 3.4, 2.0), 6, 4, LEAF_DARK, rng, 0.06)
		BIRCH:
			mb.height = 8.5
			_trunk(mb, Vector3.ZERO, Vector3(0.15, 6.0, 0.05), 0.15, 0.08, 3, Color(0.88, 0.87, 0.82), rng, 2, true)
			_blob(mb, Vector3(0.1, 6.3, 0.0), Vector3(1.6, 1.9, 1.6), 5, 3, BIRCH_LEAF, rng, 0.1)
			_blob(mb, Vector3(0.2, 5.0, 0.2), Vector3(1.3, 1.2, 1.3), 5, 3, BIRCH_LEAF.darkened(0.05), rng, 0.1)
		BUSH:
			mb.height = 2.2
			_blob(mb, Vector3(0, 0.7, 0), Vector3(1.6, 0.9, 1.5), 6, 3, BUSH_COL, rng, 0.1)
	return mb.commit()


## variante déterministe selon la position et le type JSON
static func _variant(x: float, y: float, kind: int, city: bool) -> int:
	var r := fposmod(sin(x * 12.9898 + y * 78.233) * 43758.5453, 1.0)
	if kind == 0:
		if city:
			return SPRUCE if r < 0.5 else (FIR if r < 0.8 else PINE)
		return SPRUCE if r < 0.5 else (FIR if r < 0.7 else PINE)
	if city:
		return ROUND if r < 0.45 else (OVAL if r < 0.75 else (BIRCH if r < 0.9 else BUSH))
	return ROUND if r < 0.4 else (OVAL if r < 0.62 else (BIRCH if r < 0.8 else BUSH))


static func _blocked(obs: Dictionary, p: Vector2, s: float) -> bool:
	var k := Vector2i(floori(p.x / 16.0), floori(p.y / 16.0))
	for dx in range(-1, 2):
		for dy in range(-1, 2):
			var cell = obs.get(Vector2i(k.x + dx, k.y + dy))
			if cell == null:
				continue
			for o in cell:
				if p.distance_to(o[0]) < float(o[1]) + 0.9 * s:
					return true
	return false


static func build(parent: Node3D, items: Array, city: bool) -> void:
	if items.is_empty():
		return
	var t0 := Time.get_ticks_usec()
	var meshes: Array = []
	var lods: Array = []
	for k in N_VARIANTS:
		meshes.append(_make(k))
		lods.append(_make_lod(k))
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/tree.gdshader")
	# obstacles posés par buildings.gd (silos, bottes de foin) : grille de 16 m
	var obs := {}
	var B = load("res://scripts/buildings.gd")
	for o in B.obstacles:
		var k := Vector2i(floori(o[0].x / 16.0), floori(o[0].y / 16.0))
		if not obs.has(k):
			obs[k] = []
		obs[k].append(o)
	# regroupement par (tuile, variante)
	var groups := {}
	for tr in items:
		var x: float = tr[0]
		var y: float = tr[1]
		if not obs.is_empty() and _blocked(obs, Vector2(x, y), float(tr[2])):
			continue
		var s: float = tr[2]
		var kind := int(tr[3])
		var vt := _variant(x, y, kind, city)
		var h := hash(Vector2i(roundi(x * 100.0), roundi(y * 100.0)))
		var r1 := float(h & 0xffff) / 65535.0
		var r2 := float((h >> 16) & 0xffff) / 65535.0
		var r3 := fposmod(r1 * 7.31 + r2 * 3.17, 1.0)
		var sh := s * lerpf(0.88, 1.15, r2)
		var sw := s * lerpf(0.9, 1.1, r3)
		if vt == BUSH:
			sw *= 0.9
			sh *= 0.9
		var basis := Basis(Vector3.UP, r1 * TAU).scaled(Vector3(sw, sh, sw))
		var p := v3(x, y, -0.05)
		# teinte : légère variation de luminosité et de nuance (quelques arbres plus jaunes)
		var b := lerpf(0.85, 1.12, r3)
		var tint := Color(b * lerpf(0.94, 1.06, r2), b, b * lerpf(0.9, 1.05, r1))
		if kind == 1 and r2 > 0.93 and not city:
			tint = Color(1.25, 1.08, 0.75)
		var key := Vector3i(floori(p.x / TILE), floori(p.z / TILE), vt)
		if not groups.has(key):
			groups[key] = [[], []]
		groups[key][0].append(Transform3D(basis, p))
		groups[key][1].append(tint)
	for key in groups:
		var xs: Array = groups[key][0]
		var cs: Array = groups[key][1]
		# deux niveaux de détail par tuile : complet près de la caméra, simplifié au loin
		for lod in 2:
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_colors = true
			mm.mesh = meshes[key.z] if lod == 0 else lods[key.z]
			mm.instance_count = xs.size()
			for i in xs.size():
				mm.set_instance_transform(i, xs[i])
				mm.set_instance_color(i, cs[i])
			var mmi := MultiMeshInstance3D.new()
			mmi.name = "Vegetation_%d_%d_%d_%d" % [key.x, key.y, key.z, lod]
			mmi.multimesh = mm
			mmi.material_override = mat
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			if lod == 0:
				mmi.visibility_range_end = LOD_DIST
			else:
				mmi.visibility_range_begin = LOD_DIST
			parent.add_child(mmi)
	var ntri := 0
	var nlod := 0
	for k in N_VARIANTS:
		ntri += (meshes[k] as ArrayMesh).surface_get_array_len(0) / 3
		nlod += (lods[k] as ArrayMesh).surface_get_array_len(0) / 3
	print("Végétation : %d arbres, %d groupes, %.0f triangles par arbre (%.0f au loin), %.0f ms" % [items.size(),
			groups.size(), float(ntri) / N_VARIANTS, float(nlod) / N_VARIANTS, (Time.get_ticks_usec() - t0) / 1000.0])
