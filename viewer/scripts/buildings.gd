extends RefCounted
## Bâtiments procéduraux low-poly (immeubles haussmanniens, modernes, en brique, tours de bureaux,
## maisons de ville ; maisons de campagne, granges, silos, bottes de foin, clôtures).
## Toute la géométrie est générée ici puis fusionnée en un ArrayMesh par tuile de TILE mètres
## (frustum culling + peu d'appels de rendu). Un seul shader (shaders/building.gdshader) dessine
## fenêtres, vitrines, tuiles, tôle… selon le style de surface porté par les sommets :
##   UV = coordonnées de surface en mètres, UV2 = (style, graine), COLOR = couleur de base
##   (alpha = variante / 32), CUSTOM0 = paramètres du style (trame des fenêtres, etc.).
## Entrée : décor JSON `buildings` = [[x, y, w, d, h, rot, "#couleur"], ...] (coordonnées simu).
## Coordonnées : simulation (x, y) -> Godot (x, hauteur, -y) ; rot = cap (sens trigo) de l'axe w.
## Repère local d'un bâtiment : X le long de la rue, Y vers le haut, façade sur rue en z = -d/2.

const TILE := 128.0          # taille des tuiles de fusion (m)
const CELL := 16.0           # grille de hachage des points de route (m)
const ROAD_HW := 4.0         # demi-largeur de chaussée (m)

# styles de surface (synchronisés avec shaders/building_common.gdshaderinc)
const S_WALL := 0
const S_RESI := 1
const S_OFFICE := 2
const S_CURTAIN := 3
const S_SHOP := 4
const S_GRAVEL := 5
const S_TILES := 6
const S_SLATE := 7
const S_ZINC := 8
const S_CORR := 9
const S_WOOD := 10
const S_AWNING := 11
const S_SIGN := 12
const S_DOOR := 13
const S_HOUSE := 14
const S_MANSARD := 15
const S_BRICK := 16
const S_METAL := 17
const S_BARNDOOR := 18
const S_HAY := 19
const S_CONCRETE := 20
const S_RAILING := 21
const S_FENCE := 22
const S_GLASS := 23
const S_STONE := 24
const S_HEDGE := 25

# matériaux de mur (variante = matériau * 4 + type de fenêtre)
const W_PLASTER := 0
const W_STONE := 1
const W_BRICK := 2
const W_CONCRETE := 3
const W_ROUGH := 4

const AWNING_COLS := ["#a3232b", "#1d6a43", "#1f3b70", "#74203c", "#d17a26", "#24767b", "#3a3a3a", "#b8921f"]
const SIGN_COLS := ["#1d3557", "#8d1c1c", "#2b5d34", "#1e1e1e", "#5e3a6b", "#c25e00", "#0f6e74", "#e9e4d4",
		"#a4161a", "#d8b13a", "#2f4858"]
const BRICK_COLS := ["#9a4a35", "#8a3f2e", "#a8593d", "#7d4636", "#b06a4c"]
const TILE_COLS := ["#a85a40", "#9b4f38", "#b3684a", "#8f5340", "#a8664c"]
const SLATE_COLS := ["#4b5059", "#40454c", "#555b63"]
const ZINC_COLS := ["#6c7680", "#77818a", "#626d77"]
const BARN_COLS := ["#8e2a20", "#76281f", "#7d766c", "#5e4a38", "#4a5e46", "#a03a2a"]
const CORR_COLS := ["#8d9297", "#6f7479", "#9a3b2e", "#4f6b55", "#a9aba8", "#7a3328"]
const SILO_COLS := ["#b9bec2", "#9fa8ae", "#c9c4b8"]
const HOUSE_COLS := ["#efe6d2", "#e8d6b5", "#f2efe7", "#dcc49a", "#e9d9c3", "#d9c7a6", "#c9b08a"]
const FENCE_COLS := ["#f0eee8", "#8a6a48", "#6e5236", "#d8d2c4"]

## Obstacles ajoutés autour des bâtiments (silos, bottes de foin) : [[centre simu Vector2, rayon], ...].
## Lu par vegetation.gd (construite après) pour ne pas planter d'arbre dedans.
static var obstacles: Array = []
## Façades latérales (gauche -X, droite +X) donnant sur une rue transversale (immeubles d'angle).
static var _corner := [false, false]


# ---------------------------------------------------------------------------------------------
# accumulateur de géométrie (triangles non indexés, normales par face => rendu à facettes)

class Geo:
	var v := PackedVector3Array()
	var n := PackedVector3Array()
	var c := PackedColorArray()
	var t := PackedVector2Array()
	var t2 := PackedVector2Array()
	var cu := PackedFloat32Array()
	var xf := Transform3D.IDENTITY      # repère local du bâtiment -> monde
	var seed := 0.0
	var _col := Color.WHITE
	var _s2 := Vector2.ZERO
	var _p := Vector4.ZERO

	## style : S_* ; col : couleur de base ; variant : entier 0..31 ; par : paramètres du style.
	func mat(style: int, col: Color, variant := 0, par := Vector4.ZERO) -> void:
		_col = Color(col.r, col.g, col.b, (float(variant) + 0.5) / 32.0)
		_s2 = Vector2(style, seed)
		_p = par

	func _vx(p: Vector3, nn: Vector3, uv: Vector2) -> void:
		v.append(xf * p)
		n.append(nn)
		c.append(_col)
		t.append(uv)
		t2.append(_s2)
		cu.append(_p.x)
		cu.append(_p.y)
		cu.append(_p.z)
		cu.append(_p.w)

	## triangle a, b, c dans le sens trigo vu de l'extérieur
	func tri(a: Vector3, b: Vector3, cc: Vector3, ta: Vector2, tb: Vector2, tc: Vector2) -> void:
		var nn := (xf.basis * (b - a).cross(cc - a)).normalized()
		_vx(a, nn, ta)
		_vx(cc, nn, tc)
		_vx(b, nn, tb)

	## quadrilatère : bas-gauche, bas-droit, haut-droit, haut-gauche vu de l'extérieur
	func quad(a: Vector3, b: Vector3, cc: Vector3, d: Vector3, ta: Vector2, tb: Vector2, tc: Vector2, td: Vector2) -> void:
		var e := (b - a).cross(d - a)
		if e.length_squared() < 1e-10:
			e = (cc - b).cross(a - b)
		var nn := (xf.basis * e).normalized()
		_vx(a, nn, ta)
		_vx(d, nn, td)
		_vx(cc, nn, tc)
		_vx(a, nn, ta)
		_vx(cc, nn, tc)
		_vx(b, nn, tb)

	## mur vertical de (x0, z0) à (x1, z1) (de gauche à droite vu de l'extérieur), hauteurs y0..y1 ;
	## u part de u0 (m), v = hauteur absolue.
	func wall(x0: float, z0: float, x1: float, z1: float, y0: float, y1: float, u0 := 0.0) -> void:
		var L := Vector2(x1 - x0, z1 - z0).length()
		quad(Vector3(x0, y0, z0), Vector3(x1, y0, z1), Vector3(x1, y1, z1), Vector3(x0, y1, z0),
			Vector2(u0, y0), Vector2(u0 + L, y0), Vector2(u0 + L, y1), Vector2(u0, y1))

	## rectangle horizontal (dessus si up, dessous sinon) ; uv = (x, z)
	func hquad(x0: float, x1: float, z0: float, z1: float, y: float, up := true) -> void:
		if up:
			quad(Vector3(x0, y, z1), Vector3(x1, y, z1), Vector3(x1, y, z0), Vector3(x0, y, z0),
				Vector2(x0, z1), Vector2(x1, z1), Vector2(x1, z0), Vector2(x0, z0))
		else:
			quad(Vector3(x0, y, z0), Vector3(x1, y, z0), Vector3(x1, y, z1), Vector3(x0, y, z1),
				Vector2(x0, z0), Vector2(x1, z0), Vector2(x1, z1), Vector2(x0, z1))

	## pavé aligné sur les axes locaux (4 côtés + dessus, dessous en option)
	func box(x0: float, x1: float, y0: float, y1: float, z0: float, z1: float, top := true, bottom := false) -> void:
		wall(x1, z0, x0, z0, y0, y1)
		wall(x0, z0, x0, z1, y0, y1)
		wall(x0, z1, x1, z1, y0, y1)
		wall(x1, z1, x1, z0, y0, y1)
		if top:
			hquad(x0, x1, z0, z1, y1, true)
		if bottom:
			hquad(x0, x1, z0, z1, y0, false)

	## cylindre vertical (axe Y) ; u = longueur d'arc, v = hauteur
	func cyl(cx: float, cz: float, r: float, y0: float, y1: float, seg: int, top := false) -> void:
		var per := TAU * r
		for i in seg:
			var a0 := TAU * i / seg
			var a1 := TAU * (i + 1) / seg
			var p0 := Vector3(cx + cos(a0) * r, 0, cz - sin(a0) * r)
			var p1 := Vector3(cx + cos(a1) * r, 0, cz - sin(a1) * r)
			# vu de l'extérieur, a0 -> a1 va de gauche à droite
			quad(Vector3(p0.x, y0, p0.z), Vector3(p1.x, y0, p1.z), Vector3(p1.x, y1, p1.z), Vector3(p0.x, y1, p0.z),
				Vector2(per * i / seg, y0), Vector2(per * (i + 1) / seg, y0),
				Vector2(per * (i + 1) / seg, y1), Vector2(per * i / seg, y1))
			if top:
				tri(Vector3(p0.x, y1, p0.z), Vector3(p1.x, y1, p1.z), Vector3(cx, y1, cz),
					Vector2(p0.x, p0.z), Vector2(p1.x, p1.z), Vector2(cx, cz))

	func commit(mesh: ArrayMesh, m: Material) -> void:
		if v.is_empty():
			return
		var arr := []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = v
		arr[Mesh.ARRAY_NORMAL] = n
		arr[Mesh.ARRAY_COLOR] = c
		arr[Mesh.ARRAY_TEX_UV] = t
		arr[Mesh.ARRAY_TEX_UV2] = t2
		arr[Mesh.ARRAY_CUSTOM0] = cu
		var fmt := Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr, [], {}, fmt)
		mesh.surface_set_material(mesh.get_surface_count() - 1, m)


# ---------------------------------------------------------------------------------------------

static func v3(x: float, y: float, h := 0.0) -> Vector3:
	return Vector3(x, h, -y)


static func _pick(rng: RandomNumberGenerator, arr: Array) -> Color:
	return Color(arr[rng.randi() % arr.size()])


## largeur de travée : divise exactement `length` en travées proches de `target`
static func _bay(length: float, target: float) -> float:
	return length / maxf(1.0, roundf(length / target))


## variante de mur : matériau * 4 + type de fenêtre (0 française, 1 moderne, 2 maison, 3 lucarne)
static func _wv(wall_mat: int, kind: int) -> int:
	return wall_mat * 4 + kind


## coins (x, z) d'un rectangle, dans l'ordre des façades avant, gauche, arrière, droite
## (chaque façade i va du coin i au coin i+1, de gauche à droite vue de l'extérieur).
static func _cycle(x0: float, x1: float, z0: float, z1: float) -> Array:
	return [Vector2(x1, z0), Vector2(x0, z0), Vector2(x0, z1), Vector2(x1, z1)]


# ---------------------------------------------------------------------------------------------
# routes : grille de hachage pour trouver vite le point de route le plus proche

static func _road_grid(roads: Array) -> Dictionary:
	var g := {}
	for r in roads:
		for p in r["pts"]:
			var k := Vector2i(floori(float(p[0]) / CELL), floori(float(p[1]) / CELL))
			if not g.has(k):
				g[k] = []
			g[k].append(Vector2(float(p[0]), float(p[1])))
	return g


static func _nearest_road(g: Dictionary, p: Vector2, rad := 3) -> Vector2:
	var k := Vector2i(floori(p.x / CELL), floori(p.y / CELL))
	var best := INF
	var bp := p + Vector2(1e6, 0)
	for dx in range(-rad, rad + 1):
		for dy in range(-rad, rad + 1):
			var cell = g.get(Vector2i(k.x + dx, k.y + dy))
			if cell == null:
				continue
			for q in cell:
				var d2: float = p.distance_squared_to(q)
				if d2 < best:
					best = d2
					bp = q
	return bp


## distance (approchée par excès d'au plus ~1 m) à l'axe de route le plus proche
static func _road_dist(g: Dictionary, p: Vector2) -> float:
	return p.distance_to(_nearest_road(g, p, 2))


## point local (x, z) d'un bâtiment (centre c, cap th) -> coordonnées simu
static func _l2s(c: Vector2, th: float, lx: float, lz: float) -> Vector2:
	return c + Vector2(cos(th), sin(th)) * lx - Vector2(-sin(th), cos(th)) * lz


## indice du bâtiment (autre que self_i) contenant le point simu p, ou -1
static func _inside_any(rects: Array, p: Vector2, self_i: int) -> int:
	for i in rects.size():
		if i == self_i:
			continue
		var r: Array = rects[i]
		var d: Vector2 = p - r[0]
		if d.length() > 40.0:
			continue
		var th: float = r[1]
		if absf(d.dot(Vector2(cos(th), sin(th)))) < float(r[2]) and absf(d.dot(Vector2(-sin(th), cos(th)))) < float(r[3]):
			return i
	return -1


## un point simu est-il libre (hors chaussée + marge, hors des autres bâtiments) ?
static func _free(g: Dictionary, rects: Array, p: Vector2, margin: float, self_i: int) -> bool:
	if _road_dist(g, p) < ROAD_HW + 2.0 + margin:
		return false
	for i in rects.size():
		if i == self_i:
			continue
		var r: Array = rects[i]
		var d: Vector2 = p - r[0]
		if d.length() > 40.0:
			continue
		var th: float = r[1]
		var lx := absf(d.dot(Vector2(cos(th), sin(th))))
		var ly := absf(d.dot(Vector2(-sin(th), cos(th))))
		if lx < float(r[2]) + margin and ly < float(r[3]) + margin:
			return false
	return true


# ---------------------------------------------------------------------------------------------

## parent : nœud où ajouter les maillages ; items : liste JSON ; city : ville ou campagne ;
## roads : liste JSON des routes ({pts: [[x, y], ...]}) pour savoir de quel côté est la rue.
static func build(parent: Node3D, items: Array, city: bool, roads: Array) -> void:
	if items.is_empty():
		return
	var t0 := Time.get_ticks_usec()
	obstacles = []
	var grid := _road_grid(roads)
	var specs: Array = []
	var rects: Array = []
	for b in items:
		var c := Vector2(float(b[0]), float(b[1]))
		var rot := float(b[5])
		var near := _nearest_road(grid, c)
		var left := Vector2(-sin(rot), cos(rot))
		# la façade sur rue est en -Z local, c.-à-d. du côté « gauche » du cap : sinon on fait demi-tour
		var th := rot if (near - c).dot(left) >= 0.0 else rot + PI
		var col := Color.from_string(str(b[6]), Color(0.8, 0.75, 0.65))
		specs.append([c, th, float(b[2]), float(b[3]), float(b[4]), col])
		rects.append([c, th, float(b[2]) * 0.5, float(b[3]) * 0.5])
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/building.gdshader")
	var mat_cut := ShaderMaterial.new()
	mat_cut.shader = load("res://shaders/building_cutout.gdshader")
	var tiles := {}
	for i in specs.size():
		var s: Array = specs[i]
		var c: Vector2 = s[0]
		var th: float = s[1]
		var gp := v3(c.x, c.y)
		var key := Vector2i(floori(gp.x / TILE), floori(gp.z / TILE))
		if not tiles.has(key):
			tiles[key] = [Geo.new(), Geo.new()]
		var g: Geo = tiles[key][0]
		var gc: Geo = tiles[key][1]
		var xf := Transform3D(Basis(Vector3.UP, th), gp)
		g.xf = xf
		gc.xf = xf
		var rng := RandomNumberGenerator.new()
		rng.seed = hash(Vector2i(roundi(c.x * 10.0), roundi(c.y * 10.0)))
		g.seed = rng.randf()
		gc.seed = g.seed
		if city:
			_corner = [false, false]
			var ax := Vector2(cos(th), sin(th))
			for k in 2:
				var sd := -1.0 if k == 0 else 1.0
				var face := c + ax * sd * float(s[2]) * 0.5
				if _road_dist(grid, face + ax * sd * 11.0) < ROAD_HW + 0.5 and _road_dist(grid, face + ax * sd * 1.5) > ROAD_HW + 1.0:
					# rien entre la façade et la rue (pas d'autre bâtiment)
					_corner[k] = _inside_any(rects, face + ax * sd * 3.0, i) < 0 and _inside_any(rects, face + ax * sd * 6.5, i) < 0
			_city_building(g, gc, s[2], s[3], s[4], s[5], rng)
		else:
			_country_building(g, gc, s[2], s[3], s[4], s[5], rng, c, th, grid, rects, i)
	var ntri := 0
	for key in tiles:
		var am := ArrayMesh.new()
		var pair: Array = tiles[key]
		ntri += (pair[0].v.size() + pair[1].v.size()) / 3
		pair[0].commit(am, mat)
		pair[1].commit(am, mat_cut)
		if am.get_surface_count() == 0:
			continue
		var mi := MeshInstance3D.new()
		mi.name = "Batiments_%d_%d" % [key.x, key.y]
		mi.mesh = am
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		parent.add_child(mi)
	print("Bâtiments : %d en %d tuiles, %d triangles, %.0f ms" % [items.size(), tiles.size(), ntri,
			(Time.get_ticks_usec() - t0) / 1000.0])


# =============================================================================================
# VILLE

static func _city_building(g: Geo, gc: Geo, w: float, d: float, h: float, col: Color, rng: RandomNumberGenerator) -> void:
	var gf := rng.randf_range(3.8, 4.4)
	var r := rng.randf()
	if h >= 24.0:
		if r < 0.7:
			_tower(g, gc, w, d, h, col, rng)
		elif r < 0.85:
			_modern(g, gc, w, d, h, gf, col, rng)
		else:
			_haussmann(g, gc, w, d, h, gf, col, rng)
	elif h >= 10.5:
		if r < 0.38:
			_haussmann(g, gc, w, d, h, gf, col, rng)
		elif r < 0.66:
			_modern(g, gc, w, d, h, gf, col, rng)
		elif r < 0.86:
			_brick(g, gc, w, d, h, gf, col, rng)
		else:
			_tower(g, gc, w, d, h, col, rng)
	else:
		if r < 0.4:
			_townhouse(g, gc, w, d, h, gf, col, rng)
		elif r < 0.72:
			_brick(g, gc, w, d, h, gf, col, rng)
		else:
			_modern(g, gc, w, d, h, gf, col, rng)


## rez-de-chaussée commercial de la façade avant (z = z0) : vitrines, enseignes, stores
static func _shops(g: Geo, x0: float, x1: float, z0: float, gf: float, col: Color, rng: RandomNumberGenerator,
		entrance := true) -> void:
	var w := x1 - x0
	var n := maxi(1, roundi(w / rng.randf_range(4.6, 6.4)))
	var uw := w / n
	var door := rng.randi_range(0, n - 1) if entrance and n >= 2 else -9
	g.mat(S_SHOP, col, 0, Vector4(uw, gf, door, 0))
	g.wall(x1, z0, x0, z0, 0.0, gf)
	var awn_col := _pick(rng, AWNING_COLS)
	var same_awn := rng.randf() < 0.3
	for i in n:
		if i == door:
			continue
		var xa := x1 - (i + 1) * uw
		var xb := x1 - i * uw
		# enseigne en applique au-dessus de la vitrine
		var sc := _pick(rng, SIGN_COLS)
		var sy0 := gf - 0.78
		var sy1 := gf - 0.18
		var sa := xa + 0.35
		var sb := xb - 0.35
		g.mat(S_SIGN, sc, rng.randi_range(0, 31), Vector4(sb - sa, sy0, sy1, 0))
		g.wall(sb, z0 - 0.12, sa, z0 - 0.12, sy0, sy1)
		g.mat(S_CONCRETE, sc.darkened(0.3))
		g.wall(sa, z0 - 0.12, sa, z0, sy0, sy1)
		g.wall(sb, z0, sb, z0 - 0.12, sy0, sy1)
		g.hquad(sa, sb, z0 - 0.12, z0, sy1, true)
		g.hquad(sa, sb, z0 - 0.12, z0, sy0, false)
		# store à rayures au-dessus du trottoir
		if rng.randf() < 0.6:
			var ac := awn_col if same_awn else _pick(rng, AWNING_COLS)
			_awning(g, xa + 0.3, xb - 0.3, z0, 2.85, rng.randf_range(1.1, 1.5), ac, 1 if rng.randf() < 0.15 else 0)


## pied des façades latérales : hauteur de départ du mur (au-dessus des commerces si angle de rue)
static func _y0(k: int, gf: float) -> float:
	return gf if _corner[k] else 0.0


## commerces sur les façades latérales des immeubles d'angle (repère tourné de ±90°)
static func _side_shops(g: Geo, w: float, d: float, gf: float, col: Color, rng: RandomNumberGenerator) -> void:
	for k in 2:
		if not _corner[k]:
			continue
		var base := g.xf
		g.xf = base * Transform3D(Basis(Vector3.UP, PI * 0.5 if k == 0 else -PI * 0.5), Vector3.ZERO)
		_shops(g, -d * 0.5, d * 0.5, -w * 0.5, gf, col, rng, false)
		g.xf = base


## store incliné : accroché au mur à la hauteur ya, avancée dep
static func _awning(g: Geo, xa: float, xb: float, z0: float, ya: float, dep: float, col: Color, variant: int) -> void:
	var drop := dep * 0.45
	var zf := z0 - dep
	var yf := ya - drop
	var L := xb - xa
	var sl := sqrt(dep * dep + drop * drop)
	var val := 0.28
	g.mat(S_AWNING, col, variant)
	# dessus et dessous
	g.quad(Vector3(xb, yf, zf), Vector3(xa, yf, zf), Vector3(xa, ya, z0), Vector3(xb, ya, z0),
		Vector2(0, 0), Vector2(L, 0), Vector2(L, sl), Vector2(0, sl))
	g.quad(Vector3(xa, yf, zf), Vector3(xb, yf, zf), Vector3(xb, ya, z0), Vector3(xa, ya, z0),
		Vector2(L, 0), Vector2(0, 0), Vector2(0, sl), Vector2(L, sl))
	# lambrequin (bande verticale à l'avant), deux faces
	g.quad(Vector3(xb, yf - val, zf), Vector3(xa, yf - val, zf), Vector3(xa, yf, zf), Vector3(xb, yf, zf),
		Vector2(0, 0), Vector2(L, 0), Vector2(L, val), Vector2(0, val))
	g.quad(Vector3(xa, yf - val, zf), Vector3(xb, yf - val, zf), Vector3(xb, yf, zf), Vector3(xa, yf, zf),
		Vector2(L, 0), Vector2(0, 0), Vector2(0, val), Vector2(L, val))
	# joues latérales triangulaires, deux faces
	for x in [xa, xb]:
		var a := Vector3(x, ya, z0)
		var b := Vector3(x, yf, zf)
		var cc := Vector3(x, yf - val, zf)
		g.tri(a, b, cc, Vector2(0, 0), Vector2(dep, 0), Vector2(dep, 0.3))
		g.tri(a, cc, b, Vector2(0, 0), Vector2(dep, 0.3), Vector2(dep, 0))


## bandeau / corniche : anneau saillant autour du bâtiment
static func _ring(g: Geo, x0: float, x1: float, z0: float, z1: float, y0: float, y1: float, out: float) -> void:
	var xa := x0 - out
	var xb := x1 + out
	var za := z0 - out
	var zb := z1 + out
	g.box(xa, xb, y0, y1, za, zb, false, false)
	# dessus et dessous limités à la partie saillante (ne recouvrent pas le toit)
	for y in [y1, y0]:
		var up: bool = y == y1
		g.hquad(xa, xb, za, z0, y, up)
		g.hquad(xa, xb, z1, zb, y, up)
		g.hquad(xa, x0, z0, z1, y, up)
		g.hquad(x1, xb, z0, z1, y, up)


## toit-terrasse : gravier à la hauteur y, acrotère de hauteur ph et d'épaisseur t
## (les murs extérieurs doivent monter jusqu'à y + ph)
static func _flat_roof(g: Geo, x0: float, x1: float, z0: float, z1: float, y: float, ph: float, t: float,
		wall_col: Color, wall_var: int) -> void:
	g.mat(S_GRAVEL, Color("#8c8a85"))
	g.hquad(x0 + t, x1 - t, z0 + t, z1 - t, y, true)
	if ph <= 0.0:
		return
	var yt := y + ph
	g.mat(S_WALL, wall_col.darkened(0.08), wall_var)
	g.wall(x0 + t, z0 + t, x1 - t, z0 + t, y, yt)
	g.wall(x1 - t, z1 - t, x0 + t, z1 - t, y, yt)
	g.wall(x0 + t, z1 - t, x0 + t, z0 + t, y, yt)
	g.wall(x1 - t, z0 + t, x1 - t, z1 - t, y, yt)
	g.mat(S_CONCRETE, Color("#b9b6ae"))
	g.hquad(x0, x1, z0, z0 + t, yt)
	g.hquad(x0, x1, z1 - t, z1, yt)
	g.hquad(x0, x0 + t, z0 + t, z1 - t, yt)
	g.hquad(x1 - t, x1, z0 + t, z1 - t, yt)


## volumes techniques en toiture : édicule d'escalier, climatiseurs, parfois château d'eau
static func _rooftop(g: Geo, x0: float, x1: float, z0: float, z1: float, y: float, rng: RandomNumberGenerator,
		n_ac: int, edicule := true) -> void:
	var w := x1 - x0
	var d := z1 - z0
	var used: Array = []
	if edicule and w > 5.0 and d > 5.0:
		var ew := 2.4
		var ed := 2.8
		var ex := rng.randf_range(x0 + 1.2, x1 - 1.2 - ew)
		var ez := rng.randf_range(z0 + 1.5, z1 - 1.2 - ed)
		g.mat(S_CONCRETE, Color("#bdb8ad"))
		g.box(ex, ex + ew, y, y + 2.6, ez, ez + ed, false)
		g.mat(S_CONCRETE, Color("#9d9a94"))
		g.box(ex - 0.1, ex + ew + 0.1, y + 2.6, y + 2.75, ez - 0.1, ez + ed + 0.1)
		g.mat(S_DOOR, Color("#5d6166"), 2, Vector4(0.9, 2.05, y, 0))
		g.wall(ex + ew * 0.5 + 0.45, ez - 0.02, ex + ew * 0.5 - 0.45, ez - 0.02, y, y + 2.05)
		used.append(Rect2(ex - 0.6, ez - 1.2, ew + 1.2, ed + 1.8))
	for k in n_ac:
		var aw := 1.1
		var ad := 0.75
		for attempt in 6:
			var ax := rng.randf_range(x0 + 0.8, x1 - 0.8 - aw)
			var az := rng.randf_range(z0 + 0.8, z1 - 0.8 - ad)
			var rr := Rect2(ax - 0.3, az - 0.3, aw + 0.6, ad + 0.6)
			var ok := true
			for u in used:
				if (u as Rect2).intersects(rr):
					ok = false
					break
			if not ok:
				continue
			used.append(rr)
			g.mat(S_METAL, Color("#c4c6c4"), 2)
			g.box(ax, ax + aw, y, y + 0.85, az, az + ad)
			break
	if rng.randf() < 0.18 and w > 8.0 and d > 8.0:
		var cx := rng.randf_range(x0 + 2.0, x1 - 2.0)
		var cz := rng.randf_range(z0 + 2.0, z1 - 2.0)
		var rr := Rect2(cx - 1.4, cz - 1.4, 2.8, 2.8)
		var ok := true
		for u in used:
			if (u as Rect2).intersects(rr):
				ok = false
		if ok:
			g.mat(S_METAL, Color("#8a8f94"), 0)
			for px in [-0.7, 0.7]:
				for pz in [-0.7, 0.7]:
					g.box(cx + px - 0.06, cx + px + 0.06, y, y + 1.2, cz + pz - 0.06, cz + pz + 0.06, false)
			g.mat(S_WOOD, Color("#6b5640"))
			g.cyl(cx, cz, 1.1, y + 1.2, y + 3.0, 8, false)
			g.mat(S_METAL, Color("#4b4f53"), 0)
			g.cyl(cx, cz, 1.15, y + 3.0, y + 3.15, 8, true)


## cheminée en brique avec chapeau et mitrons
static func _chimney(g: Geo, x: float, z: float, y0: float, y1: float, col: Color, sx := 0.7, sz := 0.5) -> void:
	g.mat(S_BRICK, col)
	g.box(x - sx * 0.5, x + sx * 0.5, y0, y1, z - sz * 0.5, z + sz * 0.5, false)
	g.mat(S_STONE, Color("#b5ada0"))
	g.box(x - sx * 0.5 - 0.06, x + sx * 0.5 + 0.06, y1, y1 + 0.12, z - sz * 0.5 - 0.06, z + sz * 0.5 + 0.06)
	g.mat(S_BRICK, Color("#a65a3a"))
	var npots := maxi(1, int(sx / 0.32))
	for k in npots:
		var px := x - sx * 0.5 + (k + 0.5) * sx / npots
		g.box(px - 0.08, px + 0.08, y1 + 0.12, y1 + 0.4, z - 0.08, z + 0.08)
	# antenne de télévision sur certaines souches
	if fposmod(x * 7.31 + z * 3.17 + y1, 1.0) < 0.3:
		g.mat(S_METAL, Color("#5a5e62"), 0)
		var ax := x + sx * 0.5 - 0.06
		g.box(ax - 0.025, ax + 0.025, y1 + 0.12, y1 + 1.9, z - 0.025, z + 0.025, true)
		for k in 3:
			var yy := y1 + 1.2 + k * 0.25
			var hl := 0.45 - k * 0.1
			g.box(ax - 0.015, ax + 0.015, yy, yy + 0.03, z - hl, z + hl, true, true)


## garde-corps (géométrie ajourée, un seul quad double face) le long de x, en z, de hauteur hh
static func _railing_x(gc: Geo, xa: float, xb: float, z: float, y: float, hh: float, variant: int) -> void:
	gc.mat(S_RAILING, Color("#1d1d20"), variant, Vector4(y, hh, 0, 0))
	gc.wall(xb, z, xa, z, y, y + hh)


static func _railing_z(gc: Geo, x: float, za: float, zb: float, y: float, hh: float, variant: int) -> void:
	gc.mat(S_RAILING, Color("#1d1d20"), variant, Vector4(y, hh, 0, 0))
	gc.wall(x, za, x, zb, y, y + hh)


# ---------------------------------------------------------------------------------------------

## immeuble haussmannien : pierre de taille, balcons filants, corniche, toit mansardé en zinc/ardoise
static func _haussmann(g: Geo, gc: Geo, w: float, d: float, h: float, gf: float, col: Color, rng: RandomNumberGenerator) -> void:
	var x0 := -w * 0.5
	var x1 := w * 0.5
	var z0 := -d * 0.5
	var z1 := d * 0.5
	var mh := 3.3 if h > 14.0 else 2.7
	var wall_h := h - mh
	var fh := rng.randf_range(2.95, 3.2)
	var nf := floori((wall_h - gf - 0.6) / fh)
	if nf < 1:
		_modern(g, gc, w, d, h, gf, col, rng)
		return
	var top := gf + nf * fh
	var stone := col.lerp(Color("#e6d9c0"), 0.6)
	var wv := _wv(W_STONE, 0)
	var bf := _bay(w, rng.randf_range(2.8, 3.3))
	var bs := _bay(d, 3.1)
	_shops(g, x0, x1, z0, gf, stone.darkened(0.04), rng)
	g.mat(S_RESI, stone, wv, Vector4(bf, fh, gf, top))
	g.wall(x1, z0, x0, z0, gf, wall_h)
	g.wall(x0, z1, x1, z1, 0.0, wall_h)
	g.mat(S_RESI, stone, wv, Vector4(bs, fh, gf, top))
	g.wall(x0, z0, x0, z1, _y0(0, gf), wall_h)
	g.wall(x1, z1, x1, z0, _y0(1, gf), wall_h)
	_side_shops(g, w, d, gf, stone.darkened(0.04), rng)
	# bandeau au-dessus des commerces, corniche
	g.mat(S_STONE, stone.lightened(0.06))
	_ring(g, x0, x1, z0, z1, gf - 0.08, gf + 0.22, 0.12)
	_ring(g, x0, x1, z0, z1, wall_h - 0.5, wall_h - 0.2, 0.18)
	_ring(g, x0, x1, z0, z1, wall_h - 0.2, wall_h, 0.38)
	# balcons filants au 2e étage et au dernier étage
	var floors := [1]
	if nf >= 4:
		floors.append(nf - 1)
	for fi: int in floors:
		var yb := gf + fi * fh
		g.mat(S_STONE, stone.lightened(0.04))
		g.box(x0 + 0.1, x1 - 0.1, yb - 0.2, yb + 0.03, z0 - 0.62, z0, true, true)
		_railing_x(gc, x0 + 0.15, x1 - 0.15, z0 - 0.58, yb + 0.03, 1.0, 0)
		_railing_z(gc, x0 + 0.15, z0, z0 - 0.58, yb + 0.03, 1.0, 0)
		_railing_z(gc, x1 - 0.15, z0 - 0.58, z0, yb + 0.03, 1.0, 0)
	# toit mansardé : brisis (avec lucarnes) puis terrasson en zinc
	var zinc_m := rng.randf() < 0.55
	var rcol := _pick(rng, ZINC_COLS) if zinc_m else _pick(rng, SLATE_COLS)
	var e := 0.05
	var ins := 1.15
	var rise := mh * 0.8
	var outer := _cycle(x0 - e, x1 + e, z0 - e, z1 + e)
	var inner := _cycle(x0 + ins, x1 - ins, z0 + ins, z1 - ins)
	var lens := [w, d, w, d]
	var bays := [bf, bs, bf, bs]
	var sl := sqrt(ins * ins + rise * rise)
	for i in 4:
		var a: Vector2 = outer[i]
		var b: Vector2 = outer[(i + 1) % 4]
		var cc: Vector2 = inner[(i + 1) % 4]
		var dd: Vector2 = inner[i]
		var L: float = lens[i]
		g.mat(S_MANSARD, rcol, 1 if zinc_m else 0, Vector4(bays[i], sl, L, ins))
		g.quad(Vector3(a.x, wall_h, a.y), Vector3(b.x, wall_h, b.y), Vector3(cc.x, wall_h + rise, cc.y),
			Vector3(dd.x, wall_h + rise, dd.y), Vector2(-e, 0), Vector2(L + e, 0), Vector2(L - ins, sl), Vector2(ins, sl))
	var ytop := wall_h + rise
	# terrasson : faible pente vers un faîtage central
	var zc := _pick(rng, ZINC_COLS)
	var rise2 := 0.5
	var outer2 := _cycle(x0 + ins, x1 - ins, z0 + ins, z1 - ins)
	var wi := w - 2.0 * ins
	var di := d - 2.0 * ins
	var hr := minf(wi, di) * 0.5
	var inner2 := _cycle(x0 + ins + hr, x1 - ins - hr, z0 + ins + hr, z1 - ins - hr)
	var lens2 := [wi, di, wi, di]
	g.mat(S_ZINC, zc)
	for i in 4:
		var a: Vector2 = outer2[i]
		var b: Vector2 = outer2[(i + 1) % 4]
		var cc: Vector2 = inner2[(i + 1) % 4]
		var dd: Vector2 = inner2[i]
		var L: float = lens2[i]
		g.quad(Vector3(a.x, ytop, a.y), Vector3(b.x, ytop, b.y), Vector3(cc.x, ytop + rise2, cc.y),
			Vector3(dd.x, ytop + rise2, dd.y), Vector2(0, 0), Vector2(L, 0), Vector2(L - hr, hr), Vector2(hr, hr))
	# souches de cheminée sur les murs mitoyens
	var cc_col := Color("#b0654a") if rng.randf() < 0.6 else stone.darkened(0.1)
	var nch := 2 if d < 13.0 else 3
	for side in [-1.0, 1.0]:
		for k in nch:
			if rng.randf() < 0.25:
				continue
			var cz := z0 + ins + 0.5 + (k + 0.5) * (d - 2.0 * ins - 1.0) / nch
			var cx: float = (x0 + ins + 0.5) if side < 0 else (x1 - ins - 0.5)
			_chimney(g, cx, cz, ytop - 0.4, ytop + rng.randf_range(1.0, 1.7), cc_col, 0.6, 1.1)


## immeuble moderne : enduit ou béton, fenêtres modernes, balcons, toit-terrasse avec acrotère
static func _modern(g: Geo, gc: Geo, w: float, d: float, h: float, gf: float, col: Color, rng: RandomNumberGenerator) -> void:
	var x0 := -w * 0.5
	var x1 := w * 0.5
	var z0 := -d * 0.5
	var z1 := d * 0.5
	var fh := rng.randf_range(2.85, 3.05)
	var wm := W_PLASTER if rng.randf() < 0.6 else W_CONCRETE
	var wall_col := col.lerp(Color("#f1eee6"), 0.35)
	var wv := _wv(wm, 1)
	var ph := 0.9
	var nf := maxi(1, floori((h - gf - 0.4) / fh))
	var top := gf + nf * fh
	var bf := _bay(w, rng.randf_range(2.7, 3.4))
	var bs := _bay(d, 3.2)
	# dernier étage en retrait (attique) côté rue, avec terrasse et garde-corps vitré
	var sb := 0.0
	if nf >= 4 and d > 9.0 and rng.randf() < 0.45:
		sb = rng.randf_range(1.6, 2.4)
	var hm := gf + (nf - 1) * fh + 0.3 if sb > 0.0 else h
	var zt := z0 + sb
	_shops(g, x0, x1, z0, gf, wall_col.darkened(0.15), rng)
	g.mat(S_RESI, wall_col, wv, Vector4(bf, fh, gf, top))
	g.wall(x1, z0, x0, z0, gf, hm if sb > 0.0 else h + ph)
	g.wall(x0, z1, x1, z1, 0.0, h + ph)
	g.mat(S_RESI, wall_col, wv, Vector4(bs, fh, gf, top))
	if sb > 0.0:
		g.wall(x0, z0, x0, zt, _y0(0, gf), hm)
		g.wall(x0, zt, x0, z1, _y0(0, gf), h + ph, sb)
		g.wall(x1, z1, x1, zt, _y0(1, gf), h + ph)
		g.wall(x1, zt, x1, z0, _y0(1, gf), hm, d - sb)
		# façade de l'attique (fenêtres du dernier étage) et sol de la terrasse
		g.mat(S_RESI, wall_col.lightened(0.04), wv, Vector4(bf, fh, gf, top))
		g.wall(x1, zt, x0, zt, hm, h + ph)
		g.mat(S_CONCRETE, Color("#bdb9b0"))
		g.hquad(x0, x1, z0, zt, hm)
		g.mat(S_GLASS, Color("#a9bec8"))
		g.box(x0 + 0.05, x1 - 0.05, hm, hm + 1.05, z0 + 0.02, z0 + 0.08, true, false)
		g.box(x0 + 0.05, x0 + 0.11, hm, hm + 1.05, z0 + 0.08, zt, true, false)
		g.box(x1 - 0.11, x1 - 0.05, hm, hm + 1.05, z0 + 0.08, zt, true, false)
		g.mat(S_METAL, Color("#7c8186"), 0)
		g.box(x0 + 0.03, x1 - 0.03, hm + 1.05, hm + 1.1, z0, z0 + 0.1)
	else:
		g.wall(x0, z0, x0, z1, _y0(0, gf), h + ph)
		g.wall(x1, z1, x1, z0, _y0(1, gf), h + ph)
	_side_shops(g, w, d, gf, wall_col.darkened(0.15), rng)
	g.mat(S_CONCRETE, wall_col.darkened(0.25))
	_ring(g, x0, x1, z0, z1, gf - 0.05, gf + 0.3, 0.15)
	_flat_roof(g, x0, x1, zt, z1, h, ph, 0.25, wall_col, _wv(wm, 0))
	# balcons sur la façade avant (une travée sur deux)
	var nbal := nf - (1 if sb > 0.0 else 0)
	if nbal >= 2 and rng.randf() < 0.6:
		var nb := roundi(w / bf)
		var par := rng.randi_range(0, 1)
		var glass := rng.randf() < 0.5
		var slab_col := Color("#d8d5cf")
		var pcol := Color("#9fb4bf") if glass else wall_col.darkened(0.05)
		for fi in range(1, nbal):
			var yb := gf + fi * fh
			for ci in nb:
				if (ci + par) % 2 == 1:
					continue
				var uc := (ci + 0.5) * bf
				var xc := x1 - uc
				var hw := bf * 0.46
				var dep := 1.15
				g.mat(S_CONCRETE, slab_col)
				g.box(xc - hw, xc + hw, yb - 0.18, yb, z0 - dep, z0, true, true)
				if glass:
					g.mat(S_GLASS, pcol)
				else:
					g.mat(S_CONCRETE, pcol)
				g.box(xc - hw, xc + hw, yb, yb + 1.0, z0 - dep, z0 - dep + 0.06, true, false)
				g.box(xc - hw, xc - hw + 0.06, yb, yb + 1.0, z0 - dep + 0.06, z0, true, false)
				g.box(xc + hw - 0.06, xc + hw, yb, yb + 1.0, z0 - dep + 0.06, z0, true, false)
	_rooftop(g, x0 + 0.25, x1 - 0.25, zt + 0.25, z1 - 0.25, h, rng, rng.randi_range(1, 4))


## immeuble en brique : linteaux clairs, corniche, toit-terrasse ou toit à deux pans
static func _brick(g: Geo, gc: Geo, w: float, d: float, h: float, gf: float, col: Color, rng: RandomNumberGenerator) -> void:
	var x0 := -w * 0.5
	var x1 := w * 0.5
	var z0 := -d * 0.5
	var z1 := d * 0.5
	var bc := _pick(rng, BRICK_COLS).lerp(col, 0.15)
	var kind := 0 if rng.randf() < 0.45 else 1
	var wv := _wv(W_BRICK, kind)
	var fh := rng.randf_range(2.95, 3.2)
	var pitched := h < 15.0 and rng.randf() < 0.45
	var ph := 0.0 if pitched else 0.7
	var nf := maxi(1, floori((h - gf - 0.5) / fh))
	var top := gf + nf * fh
	var bf := _bay(w, rng.randf_range(2.6, 3.2))
	var bs := _bay(d, 3.0)
	_shops(g, x0, x1, z0, gf, Color("#cfc6b6"), rng)
	g.mat(S_RESI, bc, wv, Vector4(bf, fh, gf, top))
	g.wall(x1, z0, x0, z0, gf, h + ph)
	g.wall(x0, z1, x1, z1, 0.0, h + ph)
	g.mat(S_RESI, bc, wv, Vector4(bs, fh, gf, top))
	g.wall(x0, z0, x0, z1, _y0(0, gf), h + ph)
	g.wall(x1, z1, x1, z0, _y0(1, gf), h + ph)
	_side_shops(g, w, d, gf, Color("#cfc6b6"), rng)
	g.mat(S_STONE, Color("#cdc4b4"))
	_ring(g, x0, x1, z0, z1, gf - 0.05, gf + 0.25, 0.1)
	if pitched:
		var rs := S_TILES if rng.randf() < 0.6 else S_SLATE
		var rc := _pick(rng, TILE_COLS) if rs == S_TILES else _pick(rng, SLATE_COLS)
		var pitch := deg_to_rad(rng.randf_range(32.0, 42.0))
		var yr := _gable_roof(g, x0, x1, z0, z1, h, pitch, 0.4, 0.1, rs, rc, Color("#5a4636"))
		g.mat(S_RESI, bc, _wv(W_BRICK, 0), Vector4(bs, fh, gf, top))
		_gable_walls(g, x0, x1, z0, z1, h, yr - 0.18)
		_chimney(g, x0 + 0.6, 0.0, yr - 1.0, yr + 0.9, bc.darkened(0.1), 0.7, 0.9)
		if rng.randf() < 0.6:
			_chimney(g, x1 - 0.6, 0.0, yr - 1.0, yr + 0.9, bc.darkened(0.1), 0.7, 0.9)
	else:
		g.mat(S_BRICK, bc.darkened(0.12))
		_ring(g, x0, x1, z0, z1, h - 0.15, h + 0.1, 0.16)
		_flat_roof(g, x0, x1, z0, z1, h, ph, 0.3, bc, _wv(W_BRICK, 0))
		_rooftop(g, x0 + 0.3, x1 - 0.3, z0 + 0.3, z1 - 0.3, h, rng, rng.randi_range(0, 2), rng.randf() < 0.6)


## maison de ville : enduit, volets, toit à deux pans (tuiles ou ardoise), commerce ou porte au RDC
static func _townhouse(g: Geo, gc: Geo, w: float, d: float, h: float, gf: float, col: Color, rng: RandomNumberGenerator) -> void:
	var x0 := -w * 0.5
	var x1 := w * 0.5
	var z0 := -d * 0.5
	var z1 := d * 0.5
	var fh := 2.9
	var wall_h := maxf(h - 2.0, 5.8)
	var nfl := floori(wall_h / fh)
	var top := nfl * fh
	var wc := col.lerp(Color("#efe8da"), 0.25)
	var wv := _wv(W_PLASTER if rng.randf() < 0.7 else W_ROUGH, 2)
	var bf := _bay(w, rng.randf_range(2.9, 3.6))
	var bs := _bay(d, 3.4)
	var shop := rng.randf() < 0.55
	if shop:
		# étages alignés au-dessus du commerce (style immeuble, fenêtres à volets)
		var nf := maxi(1, floori((wall_h - gf - 0.3) / fh))
		var topr := gf + nf * fh
		_shops(g, x0, x1, z0, gf, wc.darkened(0.08), rng, false)
		g.mat(S_RESI, wc, wv, Vector4(bf, fh, gf, topr))
		g.wall(x1, z0, x0, z0, gf, wall_h)
		g.wall(x0, z1, x1, z1, 0.0, wall_h)
		g.mat(S_RESI, wc, wv, Vector4(bs, fh, gf, topr))
		g.wall(x0, z0, x0, z1, _y0(0, gf), wall_h)
		g.wall(x1, z1, x1, z0, _y0(1, gf), wall_h)
		_side_shops(g, w, d, gf, wc.darkened(0.08), rng)
	else:
		var nb := roundi(w / bf)
		g.mat(S_HOUSE, wc, wv, Vector4(bf, fh, floori(nb / 2.0), top))
		g.wall(x1, z0, x0, z0, 0.0, wall_h)
		g.mat(S_HOUSE, wc, wv, Vector4(bf, fh, -9, top))
		g.wall(x0, z1, x1, z1, 0.0, wall_h)
		g.mat(S_HOUSE, wc, wv, Vector4(bs, fh, -9, top))
		g.wall(x0, z0, x0, z1, 0.0, wall_h)
		g.wall(x1, z1, x1, z0, 0.0, wall_h)
	var rs := S_TILES if rng.randf() < 0.55 else S_SLATE
	var rc := _pick(rng, TILE_COLS) if rs == S_TILES else _pick(rng, SLATE_COLS)
	var pitch := deg_to_rad(rng.randf_range(35.0, 45.0))
	var yr := _gable_roof(g, x0, x1, z0, z1, wall_h, pitch, 0.45, 0.15, rs, rc, Color("#efe9dd"))
	g.mat(S_WALL, wc, wv)
	_gable_walls(g, x0, x1, z0, z1, wall_h, yr - 0.18)
	_chimney(g, x1 - 0.8, rng.randf_range(-1.0, 1.0), yr - 1.2, yr + 0.8, Color("#a85c40"))


## tour de bureaux : fenêtres en bandeaux ou mur-rideau, attique en retrait, auvent d'entrée
static func _tower(g: Geo, gc: Geo, w: float, d: float, h: float, col: Color, rng: RandomNumberGenerator) -> void:
	var x0 := -w * 0.5
	var x1 := w * 0.5
	var z0 := -d * 0.5
	var z1 := d * 0.5
	var gf := rng.randf_range(4.4, 5.2)
	var fh := rng.randf_range(3.4, 3.8)
	var curtain := rng.randf() < 0.4
	var style := S_CURTAIN if curtain else S_OFFICE
	var bcol := col.lerp(Color("#d9d9d6"), 0.4) if not curtain else col.lerp(Color("#5d7380"), 0.5)
	var attic := w > 9.0 and d > 9.0 and rng.randf() < 0.75
	var ah := fh + 0.6
	var hm := h - (ah if attic else 0.0)
	var nf := maxi(1, floori((hm - gf - 0.5) / fh))
	var top := gf + nf * fh
	var ph := 0.7
	var mf := _bay(w, 1.5)
	var ms := _bay(d, 1.5)
	g.mat(style, bcol, 0, Vector4(mf, fh, gf, top))
	g.wall(x1, z0, x0, z0, 0.0, hm + ph)
	g.wall(x0, z1, x1, z1, 0.0, hm + ph)
	g.mat(style, bcol, 0, Vector4(ms, fh, gf, top))
	g.wall(x0, z0, x0, z1, 0.0, hm + ph)
	g.wall(x1, z1, x1, z0, 0.0, hm + ph)
	var cap_col := bcol.darkened(0.2) if curtain else bcol
	_flat_roof(g, x0, x1, z0, z1, hm, ph, 0.3, cap_col, _wv(W_CONCRETE, 0))
	# poteaux d'angle saillants (bureaux en bandeaux)
	if not curtain:
		g.mat(S_CONCRETE, bcol.darkened(0.1))
		for cx in [x0, x1]:
			for cz in [z0, z1]:
				g.box(cx - 0.3, cx + 0.3, 0.0, hm + ph + 0.05, cz - 0.3, cz + 0.3)
	# auvent d'entrée sur la rue
	var cw := minf(6.0, w * 0.45)
	g.mat(S_CONCRETE, Color("#d0d0cc"))
	g.box(-cw * 0.5, cw * 0.5, gf - 0.9, gf - 0.6, z0 - 2.4, z0, true, true)
	g.mat(S_METAL, Color("#3c4044"), 0)
	for sx in [-1.0, 1.0]:
		var px: float = sx * (cw * 0.5 - 0.2)
		g.box(px - 0.1, px + 0.1, 0.0, gf - 0.9, z0 - 2.3, z0 - 2.1, false)
	var ry := hm
	var rx0 := x0
	var rx1 := x1
	var rz0 := z0
	var rz1 := z1
	if attic:
		var ins := rng.randf_range(1.6, 2.6)
		rx0 = x0 + ins
		rx1 = x1 - ins
		rz0 = z0 + ins
		rz1 = z1 - ins
		var aw := rx1 - rx0
		var ad := rz1 - rz0
		var p4 := Vector4(_bay(aw, 1.5), fh, hm, hm + fh)
		g.mat(style, bcol.lightened(0.05), 0, p4)
		g.wall(rx1, rz0, rx0, rz0, hm, hm + ah + 0.5)
		g.wall(rx0, rz1, rx1, rz1, hm, hm + ah + 0.5)
		p4.x = _bay(ad, 1.5)
		g.mat(style, bcol.lightened(0.05), 0, p4)
		g.wall(rx0, rz0, rx0, rz1, hm, hm + ah + 0.5)
		g.wall(rx1, rz1, rx1, rz0, hm, hm + ah + 0.5)
		ry = hm + ah
		_flat_roof(g, rx0, rx1, rz0, rz1, ry, 0.5, 0.25, cap_col, _wv(W_CONCRETE, 0))
		# garde-corps de la terrasse
		gc.mat(S_RAILING, Color("#8d9296"), 1, Vector4(hm + ph, 1.0, 0, 0))
		gc.wall(x1 - 0.3, z0 + 0.15, x0 + 0.3, z0 + 0.15, hm + ph, hm + ph + 1.0)
	_rooftop(g, rx0 + 0.3, rx1 - 0.3, rz0 + 0.3, rz1 - 0.3, ry, rng, rng.randi_range(2, 5))
	if h > 30.0 and rng.randf() < 0.6:
		var mx := rng.randf_range(rx0 + 1.0, rx1 - 1.0)
		var mz := rng.randf_range(rz0 + 1.0, rz1 - 1.0)
		g.mat(S_METAL, Color("#9da2a6"), 0)
		g.box(mx - 0.12, mx + 0.12, ry, ry + rng.randf_range(4.0, 8.0), mz - 0.12, mz + 0.12)


# =============================================================================================
# TOITURES (repère local : faîtage selon X, façades avant z0 / arrière z1)

## toit à deux pans ; murs jusqu'à ye ; renvoie la hauteur du faîtage (dessus de couverture)
static func _gable_roof(g: Geo, x0: float, x1: float, z0: float, z1: float, ye: float, pitch: float,
		ov_e: float, ov_g: float, rstyle: int, rcol: Color, soffit_col: Color) -> float:
	var zm := (z0 + z1) * 0.5
	var half := (z1 - z0) * 0.5
	var k := tan(pitch)
	var th := 0.18
	var xa := x0 - ov_g
	var xb := x1 + ov_g
	var ze0 := z0 - ov_e
	var ze1 := z1 + ov_e
	var yt := ye + th - ov_e * k
	var yb := yt - th
	var ytr := ye + th + half * k
	var ybr := ytr - th
	var L := xb - xa
	var sl := (half + ov_e) / cos(pitch)
	g.mat(rstyle, rcol)
	g.quad(Vector3(xb, yt, ze0), Vector3(xa, yt, ze0), Vector3(xa, ytr, zm), Vector3(xb, ytr, zm),
		Vector2(0, 0), Vector2(L, 0), Vector2(L, sl), Vector2(0, sl))
	g.quad(Vector3(xa, yt, ze1), Vector3(xb, yt, ze1), Vector3(xb, ytr, zm), Vector3(xa, ytr, zm),
		Vector2(0, 0), Vector2(L, 0), Vector2(L, sl), Vector2(0, sl))
	# sous-faces (débords) et planches de rive
	g.mat(S_WOOD, soffit_col)
	g.quad(Vector3(xa, yb, ze0), Vector3(xb, yb, ze0), Vector3(xb, ybr, zm), Vector3(xa, ybr, zm),
		Vector2(0, 0), Vector2(L, 0), Vector2(L, sl), Vector2(0, sl))
	g.quad(Vector3(xb, yb, ze1), Vector3(xa, yb, ze1), Vector3(xa, ybr, zm), Vector3(xb, ybr, zm),
		Vector2(0, 0), Vector2(L, 0), Vector2(L, sl), Vector2(0, sl))
	g.mat(S_CONCRETE, soffit_col.darkened(0.15))
	g.wall(xb, ze0, xa, ze0, yb, yt)
	g.wall(xa, ze1, xb, ze1, yb, yt)
	g.quad(Vector3(xa, yb, ze0), Vector3(xa, ybr, zm), Vector3(xa, ytr, zm), Vector3(xa, yt, ze0),
		Vector2(0, 0), Vector2(sl, 0), Vector2(sl, th), Vector2(0, th))
	g.quad(Vector3(xa, ybr, zm), Vector3(xa, yb, ze1), Vector3(xa, yt, ze1), Vector3(xa, ytr, zm),
		Vector2(0, 0), Vector2(sl, 0), Vector2(sl, th), Vector2(0, th))
	g.quad(Vector3(xb, yb, ze1), Vector3(xb, ybr, zm), Vector3(xb, ytr, zm), Vector3(xb, yt, ze1),
		Vector2(0, 0), Vector2(sl, 0), Vector2(sl, th), Vector2(0, th))
	g.quad(Vector3(xb, ybr, zm), Vector3(xb, yb, ze0), Vector3(xb, yt, ze0), Vector3(xb, ytr, zm),
		Vector2(0, 0), Vector2(sl, 0), Vector2(sl, th), Vector2(0, th))
	# faîtière
	var rc := rcol.darkened(0.2)
	g.mat(S_CONCRETE if rstyle != S_CORR else S_CORR, rc)
	var rw := 0.16
	g.quad(Vector3(xb, ytr - rw * k + 0.02, zm - rw), Vector3(xa, ytr - rw * k + 0.02, zm - rw),
		Vector3(xa, ytr + 0.07, zm), Vector3(xb, ytr + 0.07, zm), Vector2(0, 0), Vector2(L, 0), Vector2(L, rw), Vector2(0, rw))
	g.quad(Vector3(xa, ytr - rw * k + 0.02, zm + rw), Vector3(xb, ytr - rw * k + 0.02, zm + rw),
		Vector3(xb, ytr + 0.07, zm), Vector3(xa, ytr + 0.07, zm), Vector2(0, 0), Vector2(L, 0), Vector2(L, rw), Vector2(0, rw))
	return ytr


## pignons triangulaires (sous un toit à deux pans) avec le matériau courant
static func _gable_walls(g: Geo, x0: float, x1: float, z0: float, z1: float, ye: float, yr: float) -> void:
	var zm := (z0 + z1) * 0.5
	var D := z1 - z0
	g.tri(Vector3(x0, ye, z0), Vector3(x0, ye, z1), Vector3(x0, yr, zm), Vector2(0, ye), Vector2(D, ye), Vector2(D * 0.5, yr))
	g.tri(Vector3(x1, ye, z1), Vector3(x1, ye, z0), Vector3(x1, yr, zm), Vector2(0, ye), Vector2(D, ye), Vector2(D * 0.5, yr))


## toit à quatre pans (croupes) ; renvoie la hauteur du faîtage
static func _hip_roof(g: Geo, x0: float, x1: float, z0: float, z1: float, ye: float, pitch: float, ov: float,
		rstyle: int, rcol: Color, soffit_col: Color) -> float:
	var k := tan(pitch)
	var th := 0.15
	var xa := x0 - ov
	var xb := x1 + ov
	var za := z0 - ov
	var zb := z1 + ov
	var yt := ye + th - ov * k
	var W := xb - xa
	var D := zb - za
	var r := minf(W, D) * 0.5
	var ytr := yt + r * k
	var outer := _cycle(xa, xb, za, zb)
	var inner := _cycle(xa + r, xb - r, za + r, zb - r)
	var lens := [W, D, W, D]
	var sl := r / cos(pitch)
	g.mat(rstyle, rcol)
	for i in 4:
		var a: Vector2 = outer[i]
		var b: Vector2 = outer[(i + 1) % 4]
		var cc: Vector2 = inner[(i + 1) % 4]
		var dd: Vector2 = inner[i]
		var L: float = lens[i]
		g.quad(Vector3(a.x, yt, a.y), Vector3(b.x, yt, b.y), Vector3(cc.x, ytr, cc.y), Vector3(dd.x, ytr, dd.y),
			Vector2(0, 0), Vector2(L, 0), Vector2(L - r, sl), Vector2(r, sl))
	g.mat(S_WOOD, soffit_col)
	g.hquad(xa, xb, za, zb, yt - th, false)
	g.mat(S_CONCRETE, soffit_col.darkened(0.15))
	for i in 4:
		var a: Vector2 = outer[i]
		var b: Vector2 = outer[(i + 1) % 4]
		g.wall(a.x, a.y, b.x, b.y, yt - th, yt)
	return ytr


## toit à la Mansart de grange (comble à deux brisis) ; faîtage selon X ; renvoie le faîtage
static func _gambrel_roof(g: Geo, x0: float, x1: float, z0: float, z1: float, ye: float, ov_e: float, ov_g: float,
		rcol: Color, wall_style: int, wall_col: Color, wall_var: int) -> float:
	var zm := (z0 + z1) * 0.5
	var half := (z1 - z0) * 0.5
	var k1 := tan(deg_to_rad(62.0))
	var k2 := tan(deg_to_rad(28.0))
	var kz := half * 0.36
	var th := 0.15
	var yk := ye + kz * k1
	var yr := yk + (half - kz) * k2
	var xa := x0 - ov_g
	var xb := x1 + ov_g
	var L := xb - xa
	# profil (z, y) du dessus de couverture, demi-toit avant ; l'arrière est symétrique
	var pz := [z0 - ov_e, z0 + kz, zm]
	var py := [ye + th - ov_e * k1, yk + th, yr + th]
	g.mat(S_CORR, rcol)
	var v0 := 0.0
	for s in 2:
		var za: float = pz[s]
		var zb: float = pz[s + 1]
		var ya: float = py[s]
		var yb2: float = py[s + 1]
		var sl := Vector2(zb - za, yb2 - ya).length()
		g.quad(Vector3(xb, ya, za), Vector3(xa, ya, za), Vector3(xa, yb2, zb), Vector3(xb, yb2, zb),
			Vector2(0, v0), Vector2(L, v0), Vector2(L, v0 + sl), Vector2(0, v0 + sl))
		var za2 := 2.0 * zm - za
		var zb2 := 2.0 * zm - zb
		g.quad(Vector3(xa, ya, za2), Vector3(xb, ya, za2), Vector3(xb, yb2, zb2), Vector3(xa, yb2, zb2),
			Vector2(0, v0), Vector2(L, v0), Vector2(L, v0 + sl), Vector2(0, v0 + sl))
		# sous-faces
		g.mat(S_WOOD, Color("#4a3a2c"))
		g.quad(Vector3(xa, ya - th, za), Vector3(xb, ya - th, za), Vector3(xb, yb2 - th, zb), Vector3(xa, yb2 - th, zb),
			Vector2(0, 0), Vector2(L, 0), Vector2(L, sl), Vector2(0, sl))
		g.quad(Vector3(xb, ya - th, za2), Vector3(xa, ya - th, za2), Vector3(xa, yb2 - th, zb2), Vector3(xb, yb2 - th, zb2),
			Vector2(0, 0), Vector2(L, 0), Vector2(L, sl), Vector2(0, sl))
		g.mat(S_CORR, rcol)
		v0 += sl
	# rives (épaisseur) sur les pignons
	g.mat(S_WOOD, Color("#3e3128"))
	for s in 2:
		for side in [0, 1]:
			var za: float = pz[s]
			var zb: float = pz[s + 1]
			var ya: float = py[s]
			var yb2: float = py[s + 1]
			if side == 1:
				za = 2.0 * zm - za
				zb = 2.0 * zm - zb
			for gx in [xa, xb]:
				var p0 := Vector3(gx, ya - th, za)
				var p1 := Vector3(gx, yb2 - th, zb)
				var p2 := Vector3(gx, yb2, zb)
				var p3 := Vector3(gx, ya, za)
				# orienter vers l'extérieur du pignon
				var outward := -1.0 if gx == xa else 1.0
				var nrm := (p1 - p0).cross(p3 - p0)
				if nrm.x * outward > 0.0:
					g.quad(p0, p1, p2, p3, Vector2(0, 0), Vector2(1, 0), Vector2(1, th), Vector2(0, th))
				else:
					g.quad(p1, p0, p3, p2, Vector2(0, 0), Vector2(1, 0), Vector2(1, th), Vector2(0, th))
	# pignons pentagonaux
	g.mat(wall_style, wall_col, wall_var)
	var D := z1 - z0
	for side in [0, 1]:
		var x := x0 if side == 0 else x1
		var zl := z0 if side == 0 else z1
		var zr := z1 if side == 0 else z0
		var kl := z0 + kz if side == 0 else z1 - kz
		var kr := z1 - kz if side == 0 else z0 + kz
		var ul := 0.0
		g.quad(Vector3(x, ye, zl), Vector3(x, ye, zr), Vector3(x, yk, kr), Vector3(x, yk, kl),
			Vector2(ul, ye), Vector2(D, ye), Vector2(D - kz, yk), Vector2(kz, yk))
		g.tri(Vector3(x, yk, kl), Vector3(x, yk, kr), Vector3(x, yr, zm), Vector2(kz, yk), Vector2(D - kz, yk), Vector2(D * 0.5, yr))
	return yr + th


# =============================================================================================
# CAMPAGNE

static func _country_building(g: Geo, gc: Geo, w: float, d: float, h: float, col: Color, rng: RandomNumberGenerator,
		c: Vector2, th: float, grid: Dictionary, rects: Array, idx: int) -> void:
	if w * d > 105.0 and rng.randf() < 0.45:
		_barn(g, gc, w, d, h, rng, c, th, grid, rects, idx)
	else:
		_house(g, gc, w, d, h, col, rng, c, th, grid, rects, idx)


## maison : enduit ou pierre, volets, porte, toit en tuiles ou ardoise avec débords, cheminée,
## parfois un garage accolé ; jardin clos par une clôture si la place le permet
static func _house(g: Geo, gc: Geo, w: float, d: float, h: float, col: Color, rng: RandomNumberGenerator,
		c: Vector2, th: float, grid: Dictionary, rects: Array, idx: int) -> void:
	var x0 := -w * 0.5
	var x1 := w * 0.5
	var z0 := -d * 0.5
	var z1 := d * 0.5
	var fh := 2.75
	var floors := 1 if h < 5.3 else 2
	var wall_h := floors * fh + 0.3
	var wc := _pick(rng, HOUSE_COLS).lerp(col, 0.3)
	var stone := rng.randf() < 0.25
	var wm := W_STONE if stone else (W_ROUGH if rng.randf() < 0.5 else W_PLASTER)
	if stone:
		wc = Color("#c9b99a").lerp(col, 0.2)
	var wv := _wv(wm, 2)
	var annex := w > 10.5 and rng.randf() < 0.5
	var xm := x1
	if annex:
		xm = x1 - maxf(3.4, w * 0.3)
	var mw := xm - x0
	# toiture
	var tiles := rng.randf() < 0.65
	var rs := S_TILES if tiles else S_SLATE
	var rc := _pick(rng, TILE_COLS) if tiles else _pick(rng, SLATE_COLS)
	var pitch := deg_to_rad(rng.randf_range(33.0, 40.0) if tiles else rng.randf_range(40.0, 48.0))
	var hip := rng.randf() < 0.3 and mw >= d
	var soffit := Color("#f0ece4") if rng.randf() < 0.5 else Color("#6b5038")
	# façades
	var nb := maxi(2, roundi(mw / 3.3))
	var bf := mw / nb
	var door_bay := floori(nb / 2.0)
	var ns := maxi(1, roundi(d / 3.6))
	var bs := d / ns
	g.mat(S_HOUSE, wc, wv, Vector4(bf, fh, door_bay, wall_h))
	g.wall(xm, z0, x0, z0, 0.0, wall_h)
	g.mat(S_HOUSE, wc, wv, Vector4(bf, fh, -9, wall_h))
	g.wall(x0, z1, xm, z1, 0.0, wall_h)
	g.mat(S_HOUSE, wc, wv, Vector4(bs, fh, -9, wall_h))
	g.wall(x0, z0, x0, z1, 0.0, wall_h)
	if not annex:
		g.wall(xm, z1, xm, z0, 0.0, wall_h)
	else:
		g.mat(S_HOUSE, wc, wv, Vector4(bs, fh, -9, wall_h))
		g.wall(xm, z1, xm, z0, 0.0, wall_h)
	# chaînes d'angle en pierre (maisons enduites)
	if not stone and rng.randf() < 0.55:
		_quoins(gc, _cycle(x0, xm, z0, z1), 0.44, wall_h, wc)
	var yr: float
	if hip:
		yr = _hip_roof(g, x0, xm, z0, z1, wall_h, pitch, 0.5, rs, rc, soffit)
	else:
		yr = _gable_roof(g, x0, xm, z0, z1, wall_h, pitch, 0.5, 0.35, rs, rc, soffit)
		g.mat(S_WALL, wc, wv)
		_gable_walls(g, x0, xm, z0, z1, wall_h, yr - 0.18)
	# fenêtres de toit (combles aménagés) sur un pan
	if not hip and rng.randf() < 0.5:
		var nv := 1 if mw < 9.0 else 2
		var back := rng.randf() < 0.5
		for k in nv:
			var vx := lerpf(x0, xm, (k + 1.0) / (nv + 1.0)) + rng.randf_range(-0.4, 0.4)
			_roof_window(g, vx, z0, z1, wall_h, pitch, back)
	# cheminée près d'un pignon
	var chx := x0 + 1.0 if rng.randf() < 0.5 else xm - 1.0
	if hip:
		chx = clampf(chx, x0 + d * 0.5, xm - d * 0.5)
	var chz := rng.randf_range(-0.6, 0.6)
	_chimney(g, chx, chz, yr - 1.6, yr + 0.7, Color("#a95e42") if not stone else Color("#9d9284"), 0.6, 0.6)
	# auvent au-dessus de la porte + marche
	var dx := xm - (door_bay + 0.5) * bf
	g.mat(rs, rc)
	g.quad(Vector3(dx + 0.85, 2.45, z0 - 0.75), Vector3(dx - 0.85, 2.45, z0 - 0.75), Vector3(dx - 0.85, 2.75, z0),
		Vector3(dx + 0.85, 2.75, z0), Vector2(0, 0), Vector2(1.7, 0), Vector2(1.7, 0.8), Vector2(0, 0.8))
	g.mat(S_WOOD, soffit)
	g.quad(Vector3(dx - 0.85, 2.4, z0 - 0.75), Vector3(dx + 0.85, 2.4, z0 - 0.75), Vector3(dx + 0.85, 2.7, z0),
		Vector3(dx - 0.85, 2.7, z0), Vector2(0, 0), Vector2(1.7, 0), Vector2(1.7, 0.8), Vector2(0, 0.8))
	g.mat(S_CONCRETE, soffit.darkened(0.2))
	g.wall(dx + 0.85, z0 - 0.75, dx - 0.85, z0 - 0.75, 2.4, 2.45)
	g.mat(S_STONE, Color("#a9a398"))
	g.box(dx - 0.75, dx + 0.75, 0.0, 0.17, z0 - 0.55, z0)
	# garage / appentis accolé
	if annex:
		var ah := 2.9
		var ad0 := z0 + 0.6
		var aw := x1 - xm
		g.mat(S_WALL, wc, wv)
		g.wall(x1, ad0, xm, ad0, 0.0, ah)
		g.wall(xm, z1, x1, z1, 0.0, ah)
		g.wall(x1, z1, x1, ad0, 0.0, ah)
		var gw := minf(2.6, aw - 0.6)
		g.mat(S_DOOR, Color("#e8e6e0") if rng.randf() < 0.6 else Color("#6e5a44"), 1, Vector4(gw, 2.2, 0.0, 0))
		var gx := (xm + x1) * 0.5
		g.wall(gx + gw * 0.5, ad0 - 0.02, gx - gw * 0.5, ad0 - 0.02, 0.0, 2.2)
		var ar := _gable_roof(g, xm - 0.05, x1, ad0, z1, ah, deg_to_rad(28.0), 0.3, 0.25, rs, rc, soffit)
		g.mat(S_WALL, wc, wv)
		_gable_walls(g, xm, x1, ad0, z1, ah, ar - 0.18)
	# clôture du jardin et abri de jardin au fond
	if rng.randf() < 0.7:
		var yard := _yard_fence(gc, g, x0, x1, z0, z1, dx, rng, c, th, grid, rects, idx)
		if not yard.is_empty() and rng.randf() < 0.5 and yard[3] - z1 > 3.2:
			var sx: float = yard[0] + 1.6 if rng.randf() < 0.5 else yard[1] - 1.6
			var sz: float = yard[3] - 1.4
			if _free(grid, rects, _l2s(c, th, sx, sz), 1.4, idx):
				_shed(g, sx, sz, rng)


## fenêtre de toit (type Velux) posée sur le pan avant (ou arrière) d'un toit à deux pans
static func _roof_window(g: Geo, xc: float, z0: float, z1: float, ye: float, pitch: float, back: bool) -> void:
	var th := 0.18
	var cp := cos(pitch)
	var spn := sin(pitch)
	var half := (z1 - z0) * 0.5
	var s0 := half / cp * 0.3
	var s1 := s0 + 1.15
	var hw := 0.42
	for layer in 2:
		var e := 0.06 if layer == 0 else 0.0
		var off := 0.03 + 0.03 * layer
		if layer == 0:
			g.mat(S_METAL, Color("#45494d"), 0)
		else:
			g.mat(S_GLASS, Color("#4e6270"))
		var a0 := s0 - e
		var a1 := s1 + e
		if not back:
			var n := Vector3(0, cp, -spn) * off
			var p := func(x: float, sd: float) -> Vector3: return Vector3(x, ye + th + sd * spn, z0 + sd * cp) + n
			g.quad(p.call(xc + hw + e, a0), p.call(xc - hw - e, a0), p.call(xc - hw - e, a1), p.call(xc + hw + e, a1),
				Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1))
		else:
			var n := Vector3(0, cp, spn) * off
			var p := func(x: float, sd: float) -> Vector3: return Vector3(x, ye + th + sd * spn, z1 - sd * cp) + n
			g.quad(p.call(xc - hw - e, a0), p.call(xc + hw + e, a0), p.call(xc + hw + e, a1), p.call(xc - hw - e, a1),
				Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1))


## abri de jardin en bois à une pente
static func _shed(g: Geo, x: float, z: float, rng: RandomNumberGenerator) -> void:
	var w := 2.2
	var d := 1.8
	var hf := 2.25
	var hb := 1.9
	var col := Color(["#5d6b4a", "#6b5038", "#7a7d78", "#8a3a2c"][rng.randi() % 4])
	var x0 := x - w * 0.5
	var x1 := x + w * 0.5
	var z0 := z - d * 0.5
	var z1 := z + d * 0.5
	g.mat(S_WOOD, col)
	g.wall(x1, z0, x0, z0, 0.0, hf)
	g.wall(x0, z1, x1, z1, 0.0, hb)
	g.quad(Vector3(x0, 0, z0), Vector3(x0, 0, z1), Vector3(x0, hb, z1), Vector3(x0, hf, z0),
		Vector2(0, 0), Vector2(d, 0), Vector2(d, hb), Vector2(0, hf))
	g.quad(Vector3(x1, 0, z1), Vector3(x1, 0, z0), Vector3(x1, hf, z0), Vector3(x1, hb, z1),
		Vector2(0, 0), Vector2(d, 0), Vector2(d, hf), Vector2(0, hb))
	g.mat(S_DOOR, col.darkened(0.2), 0, Vector4(0.8, 1.8, 0.0, 0))
	g.wall(x + 0.4, z0 - 0.02, x - 0.4, z0 - 0.02, 0.0, 1.8)
	g.mat(S_CORR, Color("#4b4f52"))
	var ov := 0.2
	var sl := Vector2(d + 2.0 * ov, hf - hb).length()
	g.quad(Vector3(x1 + ov, hf + 0.03, z0 - ov), Vector3(x0 - ov, hf + 0.03, z0 - ov), Vector3(x0 - ov, hb + 0.03, z1 + ov),
		Vector3(x1 + ov, hb + 0.03, z1 + ov), Vector2(0, sl), Vector2(w, sl), Vector2(w, 0), Vector2(0, 0))
	g.quad(Vector3(x0 - ov, hf - 0.02, z0 - ov), Vector3(x1 + ov, hf - 0.02, z0 - ov), Vector3(x1 + ov, hb - 0.02, z1 + ov),
		Vector3(x0 - ov, hb - 0.02, z1 + ov), Vector2(0, 0), Vector2(w, 0), Vector2(w, sl), Vector2(0, sl))


## chaînes d'angle (géométrie ajourée posée 1,5 cm devant les murs) aux 4 coins d'un rectangle
static func _quoins(gc: Geo, cyc: Array, y0: float, y1: float, col: Color) -> void:
	gc.mat(S_STONE, col, 1)
	var w := 0.5
	var off := 0.015
	for i in 4:
		var a: Vector2 = cyc[i]
		var c: Vector2 = cyc[(i + 1) % 4]
		var e: Vector2 = cyc[(i + 2) % 4]
		var d1 := (c - a).normalized()
		var d2 := (e - c).normalized()
		# normale extérieure d'une façade dans le plan (x, z)
		var n1 := Vector2(-d1.y, d1.x) * off
		var n2 := Vector2(-d2.y, d2.x) * off
		var p0 := c - d1 * w + n1
		var p1 := c + n1 + d1 * off
		gc.quad(Vector3(p0.x, y0, p0.y), Vector3(p1.x, y0, p1.y), Vector3(p1.x, y1, p1.y), Vector3(p0.x, y1, p0.y),
			Vector2(w, y0), Vector2(0, y0), Vector2(0, y1), Vector2(w, y1))
		var q0 := c + n2 - d2 * off
		var q1 := c + d2 * w + n2
		gc.quad(Vector3(q0.x, y0, q0.y), Vector3(q1.x, y0, q1.y), Vector3(q1.x, y1, q1.y), Vector3(q0.x, y1, q0.y),
			Vector2(0, y0), Vector2(w, y0), Vector2(w, y1), Vector2(0, y1))


## clôture à lattes autour du jardin, avec un portillon devant la porte ; chaque côté n'est posé
## que s'il reste à distance de la chaussée et des autres bâtiments.
static func _yard_fence(gc: Geo, g_hedge: Geo, x0: float, x1: float, z0: float, z1: float, door_x: float,
		rng: RandomNumberGenerator, c: Vector2, th: float, grid: Dictionary, rects: Array, idx: int) -> Array:
	var fc := _pick(rng, FENCE_COLS)
	var hh := rng.randf_range(0.85, 1.1)
	var hedge := rng.randf() < 0.35
	if hedge:
		hh = rng.randf_range(1.1, 1.5)
	var side := rng.randf_range(2.5, 4.5)
	var back := rng.randf_range(3.0, 7.0)
	var front := 2.5
	# recule la clôture avant jusqu'à ce qu'elle soit hors de la chaussée
	var ok_front := false
	while front >= 1.2:
		if _seg_free(x0 - side, z0 - front, x1 + side, z0 - front, c, th, grid, rects, idx):
			ok_front = true
			break
		front -= 0.5
	if not ok_front:
		return []
	var fx0 := x0 - side
	var fx1 := x1 + side
	var fz0 := z0 - front
	var fz1 := z1 + back
	var segs: Array = []
	# avant (avec portillon de 1,2 m face à la porte)
	segs.append([fx1, fz0, door_x + 0.6, fz0])
	segs.append([door_x - 0.6, fz0, fx0, fz0])
	segs.append([fx0, fz0, fx0, fz1])
	segs.append([fx0, fz1, fx1, fz1])
	segs.append([fx1, fz1, fx1, fz0])
	for s in segs:
		if not _seg_free(s[0], s[1], s[2], s[3], c, th, grid, rects, idx):
			continue
		if hedge:
			_hedge_seg(g_hedge, s[0], s[1], s[2], s[3], hh, rng)
		else:
			gc.mat(S_FENCE, fc, 0, Vector4(0.0, hh, 0, 0))
			gc.wall(s[0], s[1], s[2], s[3], 0.0, hh + 0.06)
	return [fx0, fx1, fz0, fz1]


## haie taillée le long d'un segment parallèle à un axe local
static func _hedge_seg(g: Geo, xa: float, za: float, xb: float, zb: float, hh: float, rng: RandomNumberGenerator) -> void:
	var t := 0.36
	var x0 := minf(xa, xb)
	var x1 := maxf(xa, xb)
	var z0 := minf(za, zb)
	var z1 := maxf(za, zb)
	if x1 - x0 < z1 - z0:
		x0 -= t
		x1 += t
	else:
		z0 -= t
		z1 += t
	g.mat(S_HEDGE, Color("#4f7a3a").lerp(Color("#3f6a35"), rng.randf()))
	g.box(x0, x1, 0.0, hh, z0, z1, true)


static func _seg_free(xa: float, za: float, xb: float, zb: float, c: Vector2, th: float, grid: Dictionary,
		rects: Array, idx: int) -> bool:
	var L := Vector2(xb - xa, zb - za).length()
	var n := maxi(2, ceili(L / 2.0) + 1)
	for k in n:
		var f := float(k) / (n - 1)
		var p := _l2s(c, th, lerpf(xa, xb, f), lerpf(za, zb, f))
		if not _free(grid, rects, p, 0.6, idx):
			return false
	return true


## grange : bardage bois, grande porte, toit en tôle ondulée (deux pans ou comble à brisis),
## pignon sur rue ; parfois un silo et des bottes de foin à côté
static func _barn(g: Geo, gc: Geo, w: float, d: float, h: float, rng: RandomNumberGenerator,
		c: Vector2, th: float, grid: Dictionary, rects: Array, idx: int) -> void:
	var x0 := -w * 0.5
	var x1 := w * 0.5
	var z0 := -d * 0.5
	var z1 := d * 0.5
	var wall_h := rng.randf_range(3.8, 4.8)
	var wcol := _pick(rng, BARN_COLS)
	var rcol := _pick(rng, CORR_COLS)
	# murs (bardage bois avec soubassement béton)
	g.mat(S_WOOD, wcol, 1)
	g.box(x0, x1, 0.0, wall_h, z0, z1, false)
	# toit : faîtage perpendiculaire à la rue (pignon sur rue) -> repère tourné de 90°
	var base_xf := g.xf
	g.xf = base_xf * Transform3D(Basis(Vector3.UP, PI * 0.5), Vector3.ZERO)
	var yr: float
	var gambrel := rng.randf() < 0.55
	if gambrel:
		yr = _gambrel_roof(g, -d * 0.5, d * 0.5, x0, x1, wall_h, 0.4, 0.35, rcol, S_WOOD, wcol, 1)
	else:
		yr = _gable_roof(g, -d * 0.5, d * 0.5, x0, x1, wall_h, deg_to_rad(rng.randf_range(35.0, 45.0)), 0.4, 0.4,
			S_CORR, rcol, Color("#4a3a2c"))
		g.mat(S_WOOD, wcol, 1)
		_gable_walls(g, -d * 0.5, d * 0.5, x0, x1, wall_h, yr - 0.18)
	g.xf = base_xf
	# grande porte sur la façade avant + porte de fenil dans le pignon
	var dcol := wcol.darkened(0.25) if rng.randf() < 0.5 else wcol.lightened(0.1)
	var dw := minf(4.2, w * 0.42)
	var dh := minf(3.6, wall_h - 0.3)
	var dxc := rng.randf_range(-0.15, 0.15) * w
	g.mat(S_BARNDOOR, dcol, 0, Vector4(dw, dh, 0.0, 0))
	g.wall(dxc + dw * 0.5, z0 - 0.06, dxc - dw * 0.5, z0 - 0.06, 0.0, dh)
	g.mat(S_WOOD, wcol.darkened(0.3))
	g.box(dxc - dw * 0.5 - 0.15, dxc + dw * 0.5 + 0.15, dh, dh + 0.18, z0 - 0.2, z0)
	if yr - wall_h > 2.2:
		var lw := 1.3
		var ly0 := wall_h + 0.35
		var lh := minf(1.6, (yr - wall_h) * 0.5)
		g.mat(S_BARNDOOR, dcol, 0, Vector4(lw, lh, ly0, 0))
		g.wall(lw * 0.5, z0 - 0.05, -lw * 0.5, z0 - 0.05, ly0, ly0 + lh)
	# appentis ouvert sur un côté (bois, foin), si la place le permet
	var side := 1.0 if rng.randf() < 0.5 else -1.0
	if rng.randf() < 0.5:
		var lw := 3.6
		var xa := x1 if side > 0 else x0 - lw
		var xb := x1 + lw if side > 0 else x0
		var za := z0 + 0.6
		var zb := z1 - 0.6
		var ok := true
		for q in [Vector2(xa, za), Vector2(xb, za), Vector2(xa, zb), Vector2(xb, zb), Vector2((xa + xb) * 0.5, (za + zb) * 0.5)]:
			if not _free(grid, rects, _l2s(c, th, q.x, q.y), 0.4, idx):
				ok = false
				break
		if ok:
			_lean_to(g, xa, xb, za, zb, wall_h - 0.35, 2.5, side, rcol, wcol, rng)
			rects.append([_l2s(c, th, (xa + xb) * 0.5, (za + zb) * 0.5), th, lw * 0.5, (zb - za) * 0.5])
	# petite porte de service sur un côté
	g.mat(S_DOOR, wcol.darkened(0.35), 0, Vector4(1.0, 2.1, 0.0, 0))
	var sz := rng.randf_range(z0 + 1.0, z1 - 2.0)
	g.wall(x0 - 0.04, sz, x0 - 0.04, sz + 1.0, 0.0, 2.1)
	# silo à côté (derrière ou sur le côté), hors chaussée
	if rng.randf() < 0.6:
		var r := rng.randf_range(1.8, 2.5)
		var cands := [Vector2(x1 + r + 1.0, z1 - r), Vector2(x0 - r - 1.0, z1 - r), Vector2(0.0, z1 + r + 1.2),
				Vector2(x1 + r + 1.0, 0.0), Vector2(x0 - r - 1.0, 0.0)]
		for cand in cands:
			var p := _l2s(c, th, cand.x, cand.y)
			if _free(grid, rects, p, r + 0.5, idx):
				_silo(g, cand.x, cand.y, r, rng.randf_range(8.0, 12.5), rng)
				rects.append([p, th, r, r])
				obstacles.append([p, r + 0.3])
				break
	# bottes de foin rondes
	if rng.randf() < 0.75:
		var n := rng.randi_range(3, 7)
		side = -side
		var bx := (x1 + 2.2) if side > 0 else (x0 - 2.2)
		var bz := rng.randf_range(z0 + 1.0, z1 + 2.0)
		var hay := Color("#c9a85a").lerp(Color("#a98d4d"), rng.randf())
		for k in n:
			var px := bx + side * rng.randf_range(0.0, 3.5)
			var pz := bz + rng.randf_range(-2.5, 2.5)
			var p := _l2s(c, th, px, pz)
			if not _free(grid, rects, p, 0.9, idx):
				continue
			_bale(g, px, pz, 0.7, 1.2, rng.randf() * TAU, hay)
			obstacles.append([p, 0.9])


## appentis à une pente, ouvert : poteaux, toit en tôle, contenu (foin ou bûches)
static func _lean_to(g: Geo, xa: float, xb: float, za: float, zb: float, y_hi: float, y_lo: float, side: float,
		rcol: Color, wcol: Color, rng: RandomNumberGenerator) -> void:
	var xin := xa if side > 0 else xb        # côté accolé à la grange
	var xout := xb if side > 0 else xa
	var L := zb - za
	var run := absf(xout - xin)
	var sl := Vector2(run + 0.3, y_hi - y_lo).length()
	var xo := xout + side * 0.3
	var yo := y_lo - (y_hi - y_lo) * 0.3 / run
	g.mat(S_CORR, rcol)
	if side > 0:
		g.quad(Vector3(xo, yo, za - 0.2), Vector3(xo, yo, zb + 0.2), Vector3(xin, y_hi, zb + 0.2), Vector3(xin, y_hi, za - 0.2),
			Vector2(0, 0), Vector2(L, 0), Vector2(L, sl), Vector2(0, sl))
		g.mat(S_WOOD, Color("#4a3a2c"))
		g.quad(Vector3(xo, yo - 0.1, zb + 0.2), Vector3(xo, yo - 0.1, za - 0.2), Vector3(xin, y_hi - 0.1, za - 0.2),
			Vector3(xin, y_hi - 0.1, zb + 0.2), Vector2(0, 0), Vector2(L, 0), Vector2(L, sl), Vector2(0, sl))
	else:
		g.quad(Vector3(xo, yo, zb + 0.2), Vector3(xo, yo, za - 0.2), Vector3(xin, y_hi, za - 0.2), Vector3(xin, y_hi, zb + 0.2),
			Vector2(0, 0), Vector2(L, 0), Vector2(L, sl), Vector2(0, sl))
		g.mat(S_WOOD, Color("#4a3a2c"))
		g.quad(Vector3(xo, yo - 0.1, za - 0.2), Vector3(xo, yo - 0.1, zb + 0.2), Vector3(xin, y_hi - 0.1, zb + 0.2),
			Vector3(xin, y_hi - 0.1, za - 0.2), Vector2(0, 0), Vector2(L, 0), Vector2(L, sl), Vector2(0, sl))
	# poteaux
	g.mat(S_WOOD, Color("#5b4632"))
	var n := maxi(2, roundi(L / 3.0) + 1)
	for k in n:
		var pz := lerpf(za + 0.1, zb - 0.1, float(k) / (n - 1))
		var px := xout - side * 0.1
		g.box(px - 0.09, px + 0.09, 0.0, y_lo - 0.05, pz - 0.09, pz + 0.09, false)
	# contenu : bûches empilées ou bottes de foin carrées
	if rng.randf() < 0.5:
		g.mat(S_WOOD, Color("#7a5a3c"))
		var x_in2 := xin + side * 0.2
		var x_out2 := xin + side * 1.2
		g.box(minf(x_in2, x_out2), maxf(x_in2, x_out2), 0.0, 1.3, za + 0.4, zb - 0.4)
	else:
		g.mat(S_HAY, Color("#c9a85a"), 0)
		for k in 3:
			var bz := za + 0.6 + k * 1.3
			if bz + 1.1 > zb:
				break
			var bx0 := xin + side * 0.15
			var bx1 := xin + side * 1.15
			g.box(minf(bx0, bx1), maxf(bx0, bx1), 0.0, 0.75, bz, bz + 1.1)


## silo : cylindre en tôle annelée, socle béton, dôme et petite lanterne
static func _silo(g: Geo, cx: float, cz: float, r: float, hgt: float, rng: RandomNumberGenerator) -> void:
	var seg := 12
	g.mat(S_CONCRETE, Color("#9c988f"))
	g.cyl(cx, cz, r + 0.15, 0.0, 0.5, seg, false)
	g.mat(S_METAL, _pick(rng, SILO_COLS), 1)
	g.cyl(cx, cz, r, 0.5, hgt, seg, false)
	# dôme : deux anneaux
	var dc := Color("#8e959b") if rng.randf() < 0.6 else Color("#9a3b2e")
	g.mat(S_METAL, dc, 0)
	var rings := [[r, hgt], [r * 0.78, hgt + r * 0.42], [r * 0.32, hgt + r * 0.68]]
	for k in 2:
		var ra: float = rings[k][0]
		var ya: float = rings[k][1]
		var rb: float = rings[k + 1][0]
		var yb: float = rings[k + 1][1]
		for i in seg:
			var a0 := TAU * i / seg
			var a1 := TAU * (i + 1) / seg
			var p0 := Vector3(cx + cos(a0) * ra, ya, cz - sin(a0) * ra)
			var p1 := Vector3(cx + cos(a1) * ra, ya, cz - sin(a1) * ra)
			var q0 := Vector3(cx + cos(a0) * rb, yb, cz - sin(a0) * rb)
			var q1 := Vector3(cx + cos(a1) * rb, yb, cz - sin(a1) * rb)
			g.quad(p0, p1, q1, q0, Vector2(a0 * ra, 0), Vector2(a1 * ra, 0), Vector2(a1 * ra, 1), Vector2(a0 * ra, 1))
	var top: float = rings[2][1]
	var rt: float = rings[2][0]
	g.cyl(cx, cz, rt, top, top + 0.35, 8, false)
	g.cyl(cx, cz, rt * 1.25, top + 0.35, top + 0.45, 8, true)
	# échelle
	g.mat(S_METAL, Color("#55595c"), 0)
	var lx := cx
	var lz := cz - r - 0.06
	g.box(lx - 0.25, lx - 0.2, 0.5, hgt, lz - 0.05, lz)
	g.box(lx + 0.2, lx + 0.25, 0.5, hgt, lz - 0.05, lz)


## botte de foin ronde couchée (axe horizontal tourné de yaw)
static func _bale(g: Geo, cx: float, cz: float, r: float, L: float, yaw: float, col: Color) -> void:
	var base_xf := g.xf
	g.xf = base_xf * Transform3D(Basis(Vector3.UP, yaw), Vector3(cx, r, cz))
	var seg := 8
	g.mat(S_HAY, col, 0)
	for i in seg:
		var a0 := TAU * i / seg
		var a1 := TAU * (i + 1) / seg
		var p0 := Vector2(cos(a0), sin(a0)) * r
		var p1 := Vector2(cos(a1), sin(a1)) * r
		# axe X : section dans le plan (y, z)
		g.quad(Vector3(-L * 0.5, p0.x, p0.y), Vector3(-L * 0.5, p1.x, p1.y), Vector3(L * 0.5, p1.x, p1.y),
			Vector3(L * 0.5, p0.x, p0.y), Vector2(0, a0 * r), Vector2(0, a1 * r), Vector2(L, a1 * r), Vector2(L, a0 * r))
	g.mat(S_HAY, col.darkened(0.05), 1)
	for i in seg:
		var a0 := TAU * i / seg
		var a1 := TAU * (i + 1) / seg
		var p0 := Vector2(cos(a0), sin(a0)) * r
		var p1 := Vector2(cos(a1), sin(a1)) * r
		g.tri(Vector3(L * 0.5, p0.x, p0.y), Vector3(L * 0.5, p1.x, p1.y), Vector3(L * 0.5, 0, 0), p0, p1, Vector2.ZERO)
		g.tri(Vector3(-L * 0.5, p1.x, p1.y), Vector3(-L * 0.5, p0.x, p0.y), Vector3(-L * 0.5, 0, 0), p1, p0, Vector2.ZERO)
	g.xf = base_xf
