extends RefCounted
## Voitures générées par code : carrosserie lissée par « loft » (sections successives le long de la
## voiture), passages de roue découpés, vitrages, montants, optiques, rétroviseurs, jantes.
## Convention : l'avant est l'axe +X local, Y vers le haut, Z vers la droite ; roues au sol (y = 0).
## Les maillages sont générés une fois par modèle puis partagés ; la peinture est un matériau par couleur.
##
## API : make_car(couleur, modèle = -1 (au hasard selon graine), graine = 0, feux_dynamiques = false)
##       set_lights(voiture, frein, recul) ; spin_wheels(voiture, angle) ; steer(voiture, angle)
##       set_night(f) : allume les phares de toutes les voitures (0 jour -> 1 nuit)

const CarBody = preload("res://scripts/car_body.gd")

enum { BERLINE, CITADINE, BREAK, SUV, UTILITAIRE }
const MODEL_NAMES := ["berline", "citadine", "break", "SUV", "utilitaire"]

# surfaces du maillage de carrosserie
enum { S_PAINT, S_GLASS, S_TRIM, S_CHROME, S_HEAD, S_TAIL, S_REVERSE, S_PLATE, S_IND_L, S_IND_R, S_COUNT }

static var _meshes := {}
static var _wheel_meshes := {}
static var _paints := {}
static var _shared := {}


# ---------------------------------------------------------------------------------------------
# paramètres des modèles (mètres). x : avant > 0. Profils (x, hauteur) de l'avant vers l'arrière.

static func _spec(model: int) -> Dictionary:
	match model:
		CITADINE:
			return {"L": 3.95, "W": 1.74, "wb": 2.5, "R": 0.31, "tw": 0.2, "sill": 0.30,
				"top": [[1.975, 0.70], [1.80, 0.82], [1.35, 0.90], [0.95, 0.98], [-1.70, 1.0], [-1.90, 0.99], [-1.975, 0.90]],
				"bot": [[1.975, 0.46], [1.70, 0.30], [-1.70, 0.31], [-1.975, 0.50]],
				"roof": [[0.95, 0.0], [0.22, 1.47], [-0.7, 1.50], [-1.52, 1.46], [-1.86, 0.0]],
				"side_f": 0.88, "side_r": -1.42, "b": -0.32, "c": 99.0, "pf": 3.2, "pr": 4.5,
				"rails": false, "doors": [0.62, -0.32, -1.25]}
		BREAK:
			return {"L": 4.7, "W": 1.84, "wb": 2.78, "R": 0.33, "tw": 0.22, "sill": 0.30,
				"top": [[2.35, 0.68], [2.15, 0.80], [1.5, 0.92], [0.85, 1.0], [-2.1, 1.02], [-2.28, 1.0], [-2.35, 0.92]],
				"bot": [[2.35, 0.42], [2.0, 0.30], [-2.0, 0.31], [-2.35, 0.48]],
				"roof": [[0.85, 0.0], [0.05, 1.45], [-1.0, 1.48], [-2.05, 1.44], [-2.27, 0.0]],
				"side_f": 0.78, "side_r": -2.0, "b": -0.32, "c": -1.38, "pf": 3.8, "pr": 5.5,
				"rails": true, "doors": [0.5, -0.32, -1.3]}
		SUV:
			return {"L": 4.55, "W": 1.88, "wb": 2.7, "R": 0.37, "tw": 0.25, "sill": 0.42,
				"top": [[2.275, 0.86], [2.1, 0.98], [1.5, 1.07], [0.85, 1.14], [-2.05, 1.16], [-2.22, 1.13], [-2.275, 1.02]],
				"bot": [[2.275, 0.55], [1.95, 0.42], [-1.95, 0.43], [-2.275, 0.58]],
				"roof": [[0.85, 0.0], [0.08, 1.66], [-1.0, 1.70], [-1.92, 1.66], [-2.18, 0.0]],
				"side_f": 0.78, "side_r": -1.86, "b": -0.3, "c": -1.32, "pf": 3.6, "pr": 5.5,
				"rails": true, "doors": [0.52, -0.3, -1.25]}
		UTILITAIRE:
			return {"L": 4.4, "W": 1.86, "wb": 2.75, "R": 0.33, "tw": 0.22, "sill": 0.36,
				"top": [[2.2, 0.80], [2.05, 0.94], [1.55, 1.04], [1.2, 1.1], [-2.12, 1.12], [-2.2, 1.0]],
				"bot": [[2.2, 0.45], [1.9, 0.36], [-1.95, 0.37], [-2.2, 0.48]],
				"roof": [[1.2, 0.0], [0.42, 1.80], [-0.8, 1.84], [-2.13, 1.82], [-2.17, 0.0]],
				"side_f": 1.12, "side_r": -0.05, "b": 99.0, "c": 99.0, "pf": 3.4, "pr": 7.0,
				"rails": false, "doors": [0.62, -0.05]}
		_:  # berline
			return {"L": 4.6, "W": 1.82, "wb": 2.7, "R": 0.33, "tw": 0.22, "sill": 0.29,
				"top": [[2.3, 0.66], [2.1, 0.78], [1.45, 0.90], [0.85, 0.98], [-1.2, 1.0], [-1.45, 1.03], [-2.2, 1.0], [-2.3, 0.9]],
				"bot": [[2.3, 0.42], [1.95, 0.29], [-1.9, 0.30], [-2.3, 0.46]],
				"roof": [[0.85, 0.0], [0.0, 1.42], [-0.45, 1.44], [-0.88, 1.41], [-1.48, 0.0]],
				"side_f": 0.78, "side_r": -0.95, "b": -0.25, "c": 99.0, "pf": 3.8, "pr": 4.6,
				"rails": false, "doors": [0.55, -0.25, -1.05]}


# ---------------------------------------------------------------------------------------------
# outils géométriques

# ---------------------------------------------------------------------------------------------
# construction du maillage

static func _tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, na: Vector3, nb: Vector3, nc: Vector3) -> void:
	# Godot : faces avant dans le sens horaire -> (b - a) x (c - a) opposé à la normale extérieure
	var g := (b - a).cross(c - a)
	if g.dot(na + nb + nc) > 0.0:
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


## Loft : grille P[i][j] (stations i, points de section j, section fermée ou non).
## surf_of(i, j) -> indice de surface pour la cellule (i, j)-(i+1, j+1). center(i) : point de l'axe.
static func _loft(sts: Array, P: Array, closed: bool, surf: Callable, centers: Array) -> void:
	var ni := P.size()
	var nj: int = P[0].size()
	var nseg := nj if closed else nj - 1
	var N: Array = []
	for i in ni:
		var row: Array = []
		row.resize(nj)
		row.fill(Vector3.ZERO)
		N.append(row)
	for i in ni - 1:
		for j in nseg:
			var j2 := (j + 1) % nj
			var a: Vector3 = P[i][j]
			var b: Vector3 = P[i + 1][j]
			var c: Vector3 = P[i + 1][j2]
			var d: Vector3 = P[i][j2]
			var n := (c - a).cross(d - b)
			var cen: Vector3 = (a + b + c + d) / 4.0
			var ax: Vector3 = (centers[i] + centers[i + 1]) / 2.0
			if n.dot(cen - ax) < 0.0:
				n = -n
			for q in [[i, j], [i + 1, j], [i + 1, j2], [i, j2]]:
				N[q[0]][q[1]] += n
	for i in ni:
		for j in nj:
			var n: Vector3 = N[i][j]
			if n.length() < 1e-9:
				n = (P[i][j] - centers[i])
				if n.length() < 1e-6:
					n = Vector3(signf(P[i][j].x + 1e-6), 0, 0)
			N[i][j] = n.normalized()
	for i in ni - 1:
		for j in nseg:
			var j2 := (j + 1) % nj
			var s: int = surf.call(i, j)
			if s < 0:
				continue
			var st: SurfaceTool = sts[s]
			var a: Vector3 = P[i][j]
			var b: Vector3 = P[i + 1][j]
			var c: Vector3 = P[i + 1][j2]
			var d: Vector3 = P[i][j2]
			if (b - a).cross(c - a).length() > 1e-10:
				_tri(st, a, b, c, N[i][j], N[i + 1][j], N[i + 1][j2])
			if (c - a).cross(d - a).length() > 1e-10:
				_tri(st, a, c, d, N[i][j], N[i + 1][j2], N[i][j2])


static func _box(st: SurfaceTool, c: Vector3, size: Vector3, basis := Basis()) -> void:
	var h := size / 2.0
	var faces := [
		[Vector3(1, 0, 0), Vector3(0, 1, 0), Vector3(0, 0, 1)],
		[Vector3(-1, 0, 0), Vector3(0, 1, 0), Vector3(0, 0, -1)],
		[Vector3(0, 1, 0), Vector3(0, 0, 1), Vector3(1, 0, 0)],
		[Vector3(0, -1, 0), Vector3(0, 0, -1), Vector3(1, 0, 0)],
		[Vector3(0, 0, 1), Vector3(1, 0, 0), Vector3(0, 1, 0)],
		[Vector3(0, 0, -1), Vector3(-1, 0, 0), Vector3(0, 1, 0)],
	]
	for f in faces:
		var n: Vector3 = f[0]
		var u: Vector3 = f[1]
		var v: Vector3 = f[2]
		var o := n * h
		var uu := u * h
		var vv := v * h
		var p := [o - uu - vv, o + uu - vv, o + uu + vv, o - uu + vv]
		var wn := (basis * n).normalized()
		var q: Array = []
		for k in 4:
			q.append(c + basis * p[k])
		_tri(st, q[0], q[1], q[2], wn, wn, wn)
		_tri(st, q[0], q[2], q[3], wn, wn, wn)


## Pièce plaquée sur la face avant/arrière : grille (z, y) projetée sur la carrosserie.
static func _decal_end(st: SurfaceTool, bd: CarBody, z1: float, z2: float, y1: float, y2: float, front: bool, off := 0.012) -> void:
	var nz := 5
	var ny := 2
	var G: Array = []
	for a in nz + 1:
		var col: Array = []
		var z := lerpf(z1, z2, float(a) / nz)
		for b in ny + 1:
			var y := lerpf(y1, y2, float(b) / ny)
			var x := bd.x_surface(z, y, front)
			col.append(Vector3(x, y, z))
		G.append(col)
	var N: Array = []                                   # normales lissées (différences centrées)
	for a in nz + 1:
		var col: Array = []
		for b in ny + 1:
			var pz: Vector3 = G[mini(a + 1, nz)][b] - G[maxi(a - 1, 0)][b]
			var py: Vector3 = G[a][mini(b + 1, ny)] - G[a][maxi(b - 1, 0)]
			var n := pz.cross(py).normalized()
			if (n.x > 0.0) != front:
				n = -n
			col.append(n)
		N.append(col)
	for a in nz:
		for b in ny:
			var q := [G[a][b], G[a + 1][b], G[a + 1][b + 1], G[a][b + 1]]
			var nn := [N[a][b], N[a + 1][b], N[a + 1][b + 1], N[a][b + 1]]
			var o: Array = []
			for k in 4:
				o.append(q[k] + nn[k] * off)
			_tri(st, o[0], o[1], o[2], nn[0], nn[1], nn[2])
			_tri(st, o[0], o[2], o[3], nn[0], nn[2], nn[3])


## Pièce plaquée sur le flanc (côté side = +1 droite / -1 gauche).
static func _decal_side(st: SurfaceTool, bd: CarBody, x1: float, x2: float, y1: float, y2: float, side: float, off := 0.006) -> void:
	var nx := maxi(1, int(absf(x2 - x1) / 0.15))
	for a in nx:
		var xa := lerpf(x1, x2, float(a) / nx)
		var xb := lerpf(x1, x2, float(a + 1) / nx)
		var p0 := Vector3(xa, y1, side * (bd.z_at(xa, y1) + off))
		var p1 := Vector3(xb, y1, side * (bd.z_at(xb, y1) + off))
		var p2 := Vector3(xb, y2, side * (bd.z_at(xb, y2) + off))
		var p3 := Vector3(xa, y2, side * (bd.z_at(xa, y2) + off))
		var n := Vector3(0, 0, side)
		_tri(st, p0, p1, p2, n, n, n)
		_tri(st, p0, p2, p3, n, n, n)


## Premier point de la vraie carrosserie rencontré par un rayon (triangles de sa moitié droite).
static func _hit(tris: Array, o: Vector3, d: Vector3) -> Variant:
	var best: Variant = null
	var near := 1e9
	for t in tris:
		var p = Geometry3D.ray_intersects_triangle(o, d, t[0], t[1], t[2])
		if p != null and o.distance_squared_to(p) < near:
			near = o.distance_squared_to(p)
			best = p
	return best


## Pièce posée sur la carrosserie : `at(u, v)` donne le rayon [origine, direction] de chaque point. Dessinée à droite puis, en miroir, à gauche.
static func _patch(right: SurfaceTool, left: SurfaceTool, tris: Array, nu: int, nv: int, off: float, at: Callable) -> void:
	var G: Array = []
	var last := Vector3.ZERO
	var mean := Vector3.ZERO
	for a in nu + 1:
		var col: Array = []
		for b in nv + 1:
			var r: Array = at.call(float(a) / nu, float(b) / nv)
			var h = _hit(tris, r[0], r[1])
			last = h if h != null else last
			mean -= r[1]
			col.append(last)
		G.append(col)
	var N: Array = []
	for a in nu + 1:
		var col: Array = []
		for b in nv + 1:
			var e: Vector3 = G[mini(a + 1, nu)][b] - G[maxi(a - 1, 0)][b]
			var f: Vector3 = G[a][mini(b + 1, nv)] - G[a][maxi(b - 1, 0)]
			var n := e.cross(f)
			n = n.normalized() if n.length() > 1e-9 else mean.normalized()
			n = n if n.dot(mean) > 0.0 else -n
			if absf((G[a][b] as Vector3).z) < 0.004:             # sur l'axe de la voiture : pas de couture avec le miroir
				n = Vector3(n.x, n.y, 0.0).normalized()
			col.append(n)
		N.append(col)
	for a in nu:
		for b in nv:
			for mirror in [1.0, -1.0]:
				var st := right if mirror > 0.0 else left
				var m := Vector3(1, 1, mirror)
				var q: Array = []
				var nn: Array = []
				for c in [[a, b], [a + 1, b], [a + 1, b + 1], [a, b + 1]]:
					q.append(((G[c[0]][c[1]] as Vector3) + (N[c[0]][c[1]] as Vector3) * off) * m)
					nn.append((N[c[0]][c[1]] as Vector3) * m)
				if (q[1] - q[0]).cross(q[2] - q[0]).length() > 1e-9:
					_tri(st, q[0], q[1], q[2], nn[0], nn[1], nn[2])
				if (q[2] - q[0]).cross(q[3] - q[0]).length() > 1e-9:
					_tri(st, q[0], q[2], q[3], nn[0], nn[2], nn[3])


## Petite coque arrondie (rétroviseur), aplatie du côté du miroir.
static func _pod(st: SurfaceTool, c: Vector3, r: Vector3) -> void:
	var nu := 10
	var nv := 7
	var point := func(a: int, b: int) -> Vector3:
		var th := TAU * a / nu
		var ph := PI * b / nv
		var d := Vector3(sin(ph) * cos(th), sin(ph) * sin(th), cos(ph))
		d = Vector3(maxf(d.x, -0.62), signf(d.y) * pow(absf(d.y), 0.75), signf(d.z) * pow(absf(d.z), 0.75))
		return d
	for a in nu:
		for b in nv:
			var q := [point.call(a, b), point.call(a + 1, b), point.call(a + 1, b + 1), point.call(a, b + 1)]
			var v: Array = q.map(func(d): return c + d * r)
			var n: Array = q.map(func(d): return (d / r).normalized())
			_tri(st, v[0], v[1], v[2], n[0], n[1], n[2])
			_tri(st, v[0], v[2], v[3], n[0], n[2], n[3])


## Face avant et face arrière : optiques effilées qui suivent l'angle de la caisse, calandre, prises d'air, plaques.
static func _face(sts: Array, bd: CarBody, sp: Dictionary, model: int, P: Array) -> void:
	var L: float = sp["L"]
	var hw: float = bd.W / 2.0
	var ends := [[], []]                              # triangles de la moitié droite : avant, arrière
	for i in P.size() - 1:
		var x: float = (P[i][0] as Vector3).x
		var e := 0 if x > L / 2.0 - 1.6 else (1 if x < -L / 2.0 + 1.1 else -1)
		if e < 0:
			continue
		for j in P[0].size():
			var j2: int = (j + 1) % P[0].size()
			if (P[i][j] as Vector3).z < -0.02 or (P[i][j2] as Vector3).z < -0.02:
				continue
			ends[e].append([P[i][j], P[i + 1][j], P[i + 1][j2]])
			ends[e].append([P[i][j], P[i + 1][j2], P[i][j2]])
	var arch: float = float(sp["wb"]) / 2.0 + float(sp["R"]) + 0.07       # bord du passage de roue
	for e in 2:
		var sgn := 1.0 if e == 0 else -1.0
		var tris: Array = ends[e]
		var axis := Vector3(sgn * (L / 2.0 - 0.62), 0.0, hw - 0.55)
		var top: float = bd.y_top(sgn * (L / 2.0 - 0.25))
		var low: float = bd.y_bot(sgn * (L / 2.0 - 0.25))
		var h := func(k: float) -> float: return lerpf(low, top, k)
		# angle le plus loin que l'optique peut tourner sans toucher la roue
		var reach := deg_to_rad(64.0)
		while reach > 0.6 and absf(axis.x) + cos(reach) * 0.6 < arch + 0.09:
			reach -= 0.03
		var corner := func(a1: float, a2: float, y1: Callable, y2: Callable) -> Callable:
			return func(u: float, v: float) -> Array:
				var phi := lerpf(a1, a2, u)
				var d := Vector3(sgn * cos(phi), 0.0, sin(phi))
				return [Vector3(axis.x, lerpf(y1.call(u), y2.call(u), v), axis.z) + d * 1.7, -d]
		var flat := func(z1: float, z2: float, y1: float, y2: float) -> Callable:
			return func(u: float, v: float) -> Array:
				return [Vector3(sgn * (L / 2.0 + 0.5), lerpf(y1, y2, v), lerpf(z1, z2, u)), Vector3(-sgn, 0, 0)]
		var line := func(a: float, b: float) -> Callable: return func(u: float) -> float: return h.call(lerpf(a, b, u))
		var disc := func(phi0: float, k: float, r: float) -> Callable:
			return func(u: float, v: float) -> Array:
				var phi := phi0 + cos(TAU * u) * r * v / 0.62
				var d := Vector3(sgn * cos(phi), 0.0, sin(phi))
				return [Vector3(axis.x, h.call(k) + sin(TAU * u) * r * v, axis.z) + d * 1.7, -d]
		var both := func(k: int, nu: int, nv: int, off: float, at: Callable) -> void: _patch(sts[k], sts[k], tris, nu, nv, off, at)
		if e == 0:
			# phare : boîtier sombre effilé, feu de jour en trait de lumière, deux lentilles, clignotant fin tout au bout
			both.call(S_GLASS, 12, 3, 0.008, corner.call(-0.10, reach, line.call(0.645, 0.69), line.call(0.815, 0.925)))
			both.call(S_HEAD, 12, 1, 0.013, corner.call(-0.06, reach - 0.05, line.call(0.792, 0.888), line.call(0.806, 0.910)))
			for q in [[0.12, 0.715], [0.34, 0.73], [0.56, 0.75]]:
				both.call(S_CHROME, 16, 1, 0.011, disc.call(q[0], q[1], 0.029))
				both.call(S_TRIM, 16, 1, 0.0135, disc.call(q[0], q[1], 0.0255))
				both.call(S_HEAD, 14, 1, 0.016, disc.call(q[0], q[1], 0.0155))
			_patch(sts[S_IND_R], sts[S_IND_L], tris, 5, 1, 0.014, corner.call(reach - 0.30, reach - 0.06, line.call(0.735, 0.752), line.call(0.762, 0.782)))
			# bandeau entre les phares, emblème, prise d'air basse et ses lames, ouïes latérales
			both.call(S_TRIM, 6, 1, 0.007, flat.call(0.0, axis.z - 0.03, h.call(0.70), h.call(0.775)))
			both.call(S_CHROME, 12, 1, 0.016, func(u: float, v: float) -> Array: return [Vector3(L / 2.0 + 0.5, h.call(0.738) + sin(PI * (u - 0.5)) * 0.033 * v, cos(PI * (u - 0.5)) * 0.045 * v), Vector3.LEFT])
			both.call(S_TRIM, 10, 1, 0.019, func(u: float, v: float) -> Array: return [Vector3(L / 2.0 + 0.5, h.call(0.738) + sin(PI * (u - 0.5)) * 0.022 * v, cos(PI * (u - 0.5)) * 0.032 * v), Vector3.LEFT])
			# joints du capot, vus de dessus
			var xw: float = sp["roof"][0][0] + 0.03
			both.call(S_TRIM, 14, 1, 0.003, func(u: float, v: float) -> Array: return [Vector3(lerpf(L / 2.0 - 0.30, xw, u), 3.0, hw * lerpf(0.70, 0.80, u) + 0.009 * v), Vector3.DOWN])
			both.call(S_TRIM, 8, 2, 0.007, flat.call(0.0, hw * 0.60, h.call(0.10), h.call(0.40)))
			for k in 3:
				both.call(S_CHROME if k == 2 else S_GLASS, 8, 1, 0.014, flat.call(0.0, hw * 0.57, h.call(0.145 + 0.085 * k), h.call(0.162 + 0.085 * k)))
			both.call(S_TRIM, 6, 1, 0.008, corner.call(0.28, minf(0.86, reach), line.call(0.16, 0.20), line.call(0.38, 0.33)))
			both.call(S_CHROME, 6, 1, 0.013, corner.call(0.28, minf(0.86, reach), line.call(0.365, 0.315), line.call(0.38, 0.33)))
			both.call(S_TRIM, 4, 1, 0.017, flat.call(0.0, 0.275, h.call(0.42), h.call(0.42) + 0.125))
			both.call(S_PLATE, 4, 1, 0.021, flat.call(0.0, 0.26, h.call(0.42) + 0.0075, h.call(0.42) + 0.1175))
			continue
		var tall := model == UTILITAIRE or model == SUV or model == BREAK
		var y := 0.80 if tall else 0.735
		# feu arrière : boîtier sombre d'un bout à l'autre, trait rouge continu, clignotant et recul fins dessous
		both.call(S_GLASS, 12, 3, 0.008, corner.call(-0.08, reach, line.call(y - 0.115, y - 0.105), line.call(y + 0.115, y + 0.14)))
		both.call(S_GLASS, 6, 1, 0.007, flat.call(0.0, axis.z - 0.02, h.call(y - 0.055), h.call(y + 0.075)))
		both.call(S_TAIL, 12, 1, 0.013, corner.call(-0.05, reach - 0.05, line.call(y + 0.005, y + 0.015), line.call(y + 0.065, y + 0.082)))
		both.call(S_TAIL, 6, 1, 0.012, flat.call(0.0, axis.z + 0.0, h.call(y + 0.008), h.call(y + 0.028)))
		both.call(S_TAIL, 5, 1, 0.013, corner.call(reach - 0.42, reach - 0.06, line.call(y - 0.06, y - 0.052), line.call(y - 0.03, y - 0.02)))
		_patch(sts[S_IND_R], sts[S_IND_L], tris, 5, 1, 0.014, corner.call(0.27, reach - 0.47, line.call(y - 0.06, y - 0.055), line.call(y - 0.025, y - 0.02)))
		both.call(S_REVERSE, 3, 1, 0.014, corner.call(0.04, 0.22, line.call(y - 0.06, y - 0.06), line.call(y - 0.025, y - 0.025)))
		# plaque dans son logement, catadioptres
		var yp: float = h.call(y - 0.36)
		both.call(S_TRIM, 5, 1, 0.007, flat.call(0.0, 0.33, yp - 0.025, yp + 0.145))
		both.call(S_PLATE, 4, 1, 0.013, flat.call(0.0, 0.26, yp, yp + 0.11))
		both.call(S_TAIL, 4, 1, 0.009, corner.call(0.30, minf(0.66, reach), line.call(0.115, 0.115), line.call(0.15, 0.15)))
	# troisième feu stop, en haut de la lunette
	var r0: Array = sp["roof"]
	var xr: float = r0[r0.size() - 2][0]
	_box(sts[S_TAIL], Vector3(xr - 0.05, bd.roof_y(xr - 0.05) + 0.006, 0.0), Vector3(0.03, 0.014, 0.34))


static func _stations(xs: Array, x0: float, x1: float, step: float) -> Array:
	var out: Array = []
	var x := x0
	while x > x1:
		out.append(x)
		x -= step
	out.append(x1)
	for v in xs:
		if v < x0 and v > x1:
			out.append(v)
	out.sort()
	out.reverse()
	var res: Array = [out[0]]
	for v in out:
		if absf(v - res[res.size() - 1]) > 0.012:
			res.append(v)
	if absf(res[res.size() - 1] - x1) < 0.012:      # garder l'extrémité exacte (fermeture du loft)
		res[res.size() - 1] = x1
	else:
		res.append(x1)
	return res


static func _build_body(model: int) -> ArrayMesh:
	var sp := _spec(model)
	var bd := CarBody.new(sp)
	var sts: Array = []
	for s in S_COUNT:
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		sts.append(st)
	var L: float = sp["L"]
	var R: float = sp["R"]

	# --- caisse basse ---
	var crit: Array = []
	for xw in bd.wheels:
		var ra: float = R + 0.07
		for k in 9:
			crit.append(xw + ra * cos(PI * k / 8.0))
		crit.append(xw + ra + 0.01)
		crit.append(xw - ra - 0.01)
	for d in [0.015, 0.04, 0.075, 0.12, 0.18, 0.26]:     # stations serrées aux extrémités
		crit.append(L / 2.0 - d)
		crit.append(-L / 2.0 + d)
	var xs := _stations(crit, L / 2.0, -L / 2.0, 0.14)
	var P: Array = []
	var C: Array = []
	for x in xs:
		var r: Array = bd.ring_left(x)
		var row: Array = []
		for p in r:
			row.append(Vector3(x, p.y, p.x))
		row.append(Vector3(x, bd.y_top(x) + 0.025 * bd.half_width(x) / (bd.W / 2.0), 0.0))
		for k in range(r.size() - 1, -1, -1):
			row.append(Vector3(x, r[k].y, -r[k].x))
		P.append(row)
		C.append(Vector3(x, (bd.y_bot(x) + bd.y_top(x)) / 2.0, 0.0))
	var nj: int = P[0].size()
	var lower_surf := func(_i: int, j: int) -> int:
		if j <= 1 or j >= nj - 3 or j == nj - 1:
			return S_TRIM
		return S_PAINT
	_loft(sts, P, true, lower_surf, C)

	# --- habitacle (vitrages et montants) ---
	var r0: Array = sp["roof"]
	var x_ws: float = r0[0][0]
	var x_rw: float = r0[r0.size() - 1][0]
	var x_rf: float = r0[1][0]
	var x_rr: float = r0[r0.size() - 2][0]
	var side_f: float = sp["side_f"]
	var side_r: float = sp["side_r"]
	var xb: float = sp["b"]
	var xc: float = sp["c"]
	var gcrit: Array = [x_rf, x_rr, side_f, side_r, xb - 0.06, xb + 0.06, xc - 0.07, xc + 0.07,
			x_ws - 0.03, x_rw + 0.03]
	var gx := _stations(gcrit, x_ws, x_rw, 0.1)
	var G: Array = []
	var GC: Array = []
	for x in gx:
		var hb: float = bd.half_width(x) * 0.965
		var y0: float = bd.belt(x) - 0.012
		var yr: float = maxf(bd.roof_y(x), y0 + 0.001)
		var H := yr - y0
		var tumble := 0.30 * H
		var rr := minf(0.12, maxf(hb - tumble - 0.02, 0.0))
		var left: Array = [
			Vector2(-hb, y0),
			Vector2(-hb + 0.1 * tumble, y0 + 0.12 * H),
			Vector2(-hb + 0.82 * tumble, y0 + 0.80 * H),
			Vector2(-hb + 0.97 * tumble, y0 + 0.94 * H),
			Vector2(-hb + tumble + rr, yr),
		]
		var row: Array = []
		for p in left:
			row.append(Vector3(x, p.y, p.x))
		row.append(Vector3(x, yr + 0.012 * minf(H / 0.4, 1.0), 0.0))
		for k in range(left.size() - 1, -1, -1):
			row.append(Vector3(x, left[k].y, -left[k].x))
		G.append(row)
		GC.append(Vector3(x, y0, 0.0))
	var gn: int = G[0].size()
	var green_surf := func(i: int, j: int) -> int:
		var xm: float = (gx[i] + gx[i + 1]) / 2.0
		var jj := j if j < gn / 2 else gn - 2 - j      # indice symétrique (0 = ceinture)
		var windshield := xm > x_rf
		var rear := xm < x_rr
		if jj == 0:
			return S_PAINT
		if jj == 1:                                # vitres latérales
			if xm > side_f or xm < side_r:
				return S_PAINT
			if absf(xm - xb) < 0.06:
				return S_TRIM
			if absf(xm - xc) < 0.07:
				return S_PAINT
			return S_GLASS
		if jj == 2 or jj == 3:                     # montants / gouttières
			return S_PAINT
		return S_GLASS if (windshield or rear) else S_PAINT
	_loft(sts, G, false, green_surf, GC)

	# --- bas de caisse, châssis visible sous la voiture ---
	var wb2: float = float(sp["wb"]) / 2.0 + R + 0.12
	var ych: float = bd.y_bot(0.0) + 0.06
	_box(sts[S_TRIM], Vector3(0, (0.16 + ych) / 2.0, 0), Vector3(2.0 * wb2, ych - 0.16, bd.W - 0.62))

	_face(sts, bd, sp, model, P)

	# --- portes (joints), poignées, rétroviseurs ---
	var doors: Array = sp["doors"]
	var y_d0: float = bd.y_bot(0.0) + 0.15
	for s in [-1.0, 1.0]:
		for xd in doors:
			var y_d1: float = bd.belt(xd) - 0.03
			_decal_side(sts[S_TRIM], bd, xd - 0.006, xd + 0.006, y_d0, y_d1, s)
		for k in doors.size() - 1:
			var xh: float = doors[k] - 0.18
			var yh: float = bd.belt(xh) - 0.12
			_decal_side(sts[S_TRIM], bd, xh - 0.14, xh, yh, yh + 0.035, s, 0.012)
		var xm: float = side_f - 0.02
		var ym: float = bd.belt(xm) + 0.075
		var zb: float = bd.half_width(xm) * 0.95
		_box(sts[S_TRIM], Vector3(xm + 0.01, ym - 0.055, s * (zb + 0.035)), Vector3(0.07, 0.025, 0.13), Basis(Vector3.RIGHT, -s * 0.35))
		_pod(sts[S_PAINT], Vector3(xm, ym, s * (zb + 0.15)), Vector3(0.075, 0.062, 0.105))
		_box(sts[S_GLASS], Vector3(xm - 0.052, ym, s * (zb + 0.15)), Vector3(0.012, 0.082, 0.150))
	for s in [-1.0, 1.0]:                            # joint noir au bas des vitres, d'un montant à l'autre
		var n := 14
		for k in n:
			var xa: float = lerpf(x_ws - 0.04, x_rw + 0.05, float(k) / n)
			var xz: float = lerpf(x_ws - 0.04, x_rw + 0.05, float(k + 1) / n)
			var a3 := Vector3(xa, bd.belt(xa) + 0.004, s * (bd.half_width(xa) * 0.965 + 0.002))
			var b3 := Vector3(xz, bd.belt(xz) + 0.004, s * (bd.half_width(xz) * 0.965 + 0.002))
			var way := (a3 - b3).normalized()
			_box(sts[S_TRIM], (a3 + b3) / 2.0, Vector3(a3.distance_to(b3) + 0.006, 0.024, 0.016), Basis(way, Vector3.UP, way.cross(Vector3.UP)))
	if sp["rails"]:                               # barres de toit qui suivent le pavillon
		var xa: float = x_rf - 0.12
		var xz: float = x_rr + 0.08
		var nseg := 6
		for s in [-1.0, 1.0]:
			for k in nseg:
				var x0: float = lerpf(xa, xz, float(k) / nseg)
				var x1: float = lerpf(xa, xz, float(k + 1) / nseg)
				var xm2 := (x0 + x1) / 2.0
				var y0r: float = bd.roof_y(x0)
				var y1r: float = bd.roof_y(x1)
				var hbr: float = bd.half_width(xm2) * 0.965
				var Hh: float = bd.roof_y(xm2) - bd.belt(xm2)
				var zr: float = hbr - 0.3 * Hh - 0.05
				var ang := atan2(y0r - y1r, x0 - x1)
				_box(sts[S_TRIM], Vector3(xm2, (y0r + y1r) / 2.0 + 0.055, s * zr),
						Vector3(Vector2(x0 - x1, y0r - y1r).length() + 0.01, 0.03, 0.045), Basis(Vector3(0, 0, 1), ang))
				if k == 0 or k == nseg - 1:
					var xl := x0 + 0.06 if k == 0 else x1 - 0.06
					_box(sts[S_TRIM], Vector3(xl, bd.roof_y(xl) + 0.03, s * zr), Vector3(0.09, 0.06, 0.05))

	var mesh := ArrayMesh.new()
	for s in S_COUNT:
		var st: SurfaceTool = sts[s]
		st.commit(mesh)
	return mesh


static func _build_wheel(R: float, w: float) -> ArrayMesh:
	var tire := SurfaceTool.new()
	tire.begin(Mesh.PRIMITIVE_TRIANGLES)
	var rim := SurfaceTool.new()
	rim.begin(Mesh.PRIMITIVE_TRIANGLES)
	var dark := SurfaceTool.new()
	dark.begin(Mesh.PRIMITIVE_TRIANGLES)
	var seg := 22
	var rr := R * 0.66                                 # rayon de la jante
	# profil du pneu (rayon, z) de l'intérieur vers l'extérieur (+z = face extérieure)
	var prof := [Vector2(rr - 0.01, -w / 2), Vector2(R * 0.93, -w / 2), Vector2(R, -w / 2 + 0.035),
			Vector2(R, w / 2 - 0.035), Vector2(R * 0.93, w / 2), Vector2(rr, w / 2 - 0.01)]
	var zr := w / 2 - 0.012                            # plan du rebord de jante
	for k in seg:
		var a0 := TAU * k / seg
		var a1 := TAU * (k + 1) / seg
		var d0 := Vector3(cos(a0), sin(a0), 0)
		var d1 := Vector3(cos(a1), sin(a1), 0)
		for j in prof.size() - 1:
			var p: Vector2 = prof[j]
			var q: Vector2 = prof[j + 1]
			var A := d0 * p.x + Vector3(0, 0, p.y)
			var B := d1 * p.x + Vector3(0, 0, p.y)
			var Cc := d1 * q.x + Vector3(0, 0, q.y)
			var D := d0 * q.x + Vector3(0, 0, q.y)
			var e := q - p
			var nr := Vector2(e.y, -e.x).normalized()      # normale (radiale, z) vers l'extérieur du tore
			if nr.dot((p + q) / 2.0 - Vector2(R * 0.82, 0.0)) < 0.0:
				nr = -nr
			var n0 := (d0 * nr.x + Vector3(0, 0, nr.y)).normalized()
			var n1 := (d1 * nr.x + Vector3(0, 0, nr.y)).normalized()
			_tri(tire, A, B, Cc, n0, n1, n1)
			_tri(tire, A, Cc, D, n0, n1, n0)
		# rebord de jante (anneau brillant) et fond de jante sombre et creux
		var z := Vector3(0, 0, 1)
		_tri(rim, d0 * rr + Vector3(0, 0, zr), d1 * rr + Vector3(0, 0, zr), d1 * rr * 0.86 + Vector3(0, 0, zr - 0.012), z, z, z)
		_tri(rim, d0 * rr + Vector3(0, 0, zr), d1 * rr * 0.86 + Vector3(0, 0, zr - 0.012), d0 * rr * 0.86 + Vector3(0, 0, zr - 0.012), z, z, z)
		var c0 := Vector3(0, 0, zr - 0.05)
		_tri(dark, c0, d0 * rr * 0.86 + Vector3(0, 0, zr - 0.012), d1 * rr * 0.86 + Vector3(0, 0, zr - 0.012), z, z, z)
		var ci := Vector3(0, 0, -w / 2 + 0.01)
		_tri(dark, ci, d1 * rr + ci, d0 * rr + ci, -z, -z, -z)
	# 5 branches doubles et moyeu, en saillie sur le fond sombre
	for k in 5:
		for off in [-0.13, 0.13]:
			var a: float = TAU * k / 5.0 + float(off)
			var mid := Vector3(cos(a), sin(a), 0) * rr * 0.5 + Vector3(0, 0, zr - 0.022)
			_box(rim, mid, Vector3(rr * 0.78, 0.034, 0.02), Basis(Vector3(0, 0, 1), a))
	for k in 10:
		var a0 := TAU * k / 10.0
		var a1 := TAU * (k + 1) / 10.0
		var hc := Vector3(0, 0, zr - 0.008)
		_tri(rim, hc, Vector3(cos(a0), sin(a0), 0) * 0.07 + hc - Vector3(0, 0, 0.012),
				Vector3(cos(a1), sin(a1), 0) * 0.07 + hc - Vector3(0, 0, 0.012), Vector3(0, 0, 1), Vector3(0, 0, 1), Vector3(0, 0, 1))
	var mesh := ArrayMesh.new()
	tire.commit(mesh)
	rim.commit(mesh)
	dark.commit(mesh)
	return mesh


# ---------------------------------------------------------------------------------------------
# matériaux

static func _mat(c: Color, rough := 0.8, metal := 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = rough
	m.metallic = metal
	return m


static func _shared_mats() -> Dictionary:
	if _shared.is_empty():
		var glass := _mat(Color(0.06, 0.08, 0.11), 0.14, 0.55)
		glass.metallic_specular = 0.6
		_shared["glass"] = glass
		_shared["trim"] = _mat(Color(0.05, 0.05, 0.055), 0.75)
		_shared["chrome"] = _mat(Color(0.75, 0.76, 0.78), 0.2, 0.9)
		var head := _mat(Color(0.92, 0.93, 0.95), 0.15, 0.3)
		head.emission_enabled = true
		head.emission = Color(1.0, 0.95, 0.85)
		head.emission_energy_multiplier = 0.15
		_shared["head"] = head
		_shared["tail"] = _tail_mat(false)
		_shared["tail_off"] = _tail_mat(false)
		var head_off := _mat(Color(0.8, 0.82, 0.85), 0.15, 0.3)
		_shared["head_off"] = head_off
		_shared["reverse"] = _reverse_mat(false)
		_shared["plate"] = _mat(Color(0.92, 0.92, 0.9), 0.5)
		_shared["indicator"] = _indicator_mat()
		_shared["tire"] = _mat(Color(0.06, 0.06, 0.065), 0.92)
		_shared["rim"] = _mat(Color(0.78, 0.79, 0.8), 0.3, 0.8)
		_shared["rim_dark"] = _mat(Color(0.09, 0.09, 0.1), 0.6, 0.3)
	return _shared


static func _tail_mat(on: bool) -> StandardMaterial3D:
	var m := _mat(Color(0.17, 0.0, 0.008), 0.1, 0.15)       # cramoisi sombre : il se détache même d'une voiture rouge
	m.emission_enabled = true
	m.emission = Color(1.0, 0.02, 0.03)
	m.emission_energy_multiplier = 2.6 if on else 0.10
	return m


static func _indicator_mat() -> StandardMaterial3D:
	var m := _mat(Color(0.75, 0.42, 0.08), 0.2)
	m.emission_enabled = true
	m.emission = Color(1.0, 0.55, 0.05)
	m.emission_energy_multiplier = 0.0
	return m


static func _reverse_mat(on: bool) -> StandardMaterial3D:
	var m := _mat(Color(0.85, 0.85, 0.85) if on else Color(0.55, 0.56, 0.58), 0.15, 0.2)
	m.emission_enabled = true
	m.emission = Color(1.0, 1.0, 0.95)
	m.emission_energy_multiplier = 2.5 if on else 0.0
	return m


static func paint(c: Color) -> StandardMaterial3D:
	var key := c.to_html()
	if not _paints.has(key):
		var m := _mat(c, 0.32, 0.25)
		m.clearcoat_enabled = true
		m.clearcoat = 0.6
		m.clearcoat_roughness = 0.15
		_paints[key] = m
	return _paints[key]


## Phares allumés la nuit (toutes les voitures partagent le matériau).
static func set_night(f: float) -> void:
	var sm := _shared_mats()
	(sm["head"] as StandardMaterial3D).emission_energy_multiplier = lerpf(0.15, 4.0, f)
	(sm["tail"] as StandardMaterial3D).emission_energy_multiplier = lerpf(0.10, 1.2, f)


# ---------------------------------------------------------------------------------------------

static func body_mesh(model: int) -> ArrayMesh:
	if not _meshes.has(model):
		_meshes[model] = _build_body(model)
	return _meshes[model]


static func wheel_mesh(R: float, w: float) -> ArrayMesh:
	var key := "%.3f_%.3f" % [R, w]
	if not _wheel_meshes.has(key):
		_wheel_meshes[key] = _build_wheel(R, w)
	return _wheel_meshes[key]


## Modèle tiré selon une graine (berlines et citadines plus fréquentes).
static func pick_model(seed: int) -> int:
	var h := (seed * 2654435761) & 0xffff
	var u := float(h % 100)
	if u < 34:
		return BERLINE
	if u < 60:
		return CITADINE
	if u < 76:
		return SUV
	if u < 90:
		return BREAK
	return UTILITAIRE


## parked : voiture garée, feux éteints même la nuit.
static func make_car(color: Color, model := -1, seed := 0, dynamic_lights := false, parked := false) -> Node3D:
	if model < 0:
		model = pick_model(seed)
	var sp := _spec(model)
	var sm := _shared_mats()
	var car := Node3D.new()
	car.name = "Car_" + MODEL_NAMES[model]
	var body := MeshInstance3D.new()
	body.mesh = body_mesh(model)
	body.set_surface_override_material(S_PAINT, paint(color))
	body.set_surface_override_material(S_GLASS, sm["glass"])
	body.set_surface_override_material(S_TRIM, sm["trim"])
	body.set_surface_override_material(S_CHROME, sm["chrome"])
	body.set_surface_override_material(S_HEAD, sm["head_off"] if parked else sm["head"])
	body.set_surface_override_material(S_PLATE, sm["plate"])
	if dynamic_lights:
		var tail := _tail_mat(false)
		var rev := _reverse_mat(false)
		body.set_surface_override_material(S_TAIL, tail)
		body.set_surface_override_material(S_REVERSE, rev)
		car.set_meta("tail_mat", tail)
		car.set_meta("rev_mat", rev)
		var inds: Array = []
		for k in 2:
			var im := _indicator_mat()
			body.set_surface_override_material(S_IND_L + k, im)
			inds.append(im)
		car.set_meta("ind_mats", inds)
	else:
		body.set_surface_override_material(S_TAIL, sm["tail_off"] if parked else sm["tail"])
		body.set_surface_override_material(S_REVERSE, sm["reverse"])
		body.set_surface_override_material(S_IND_L, sm["indicator"])
		body.set_surface_override_material(S_IND_R, sm["indicator"])
	car.add_child(body)
	var R: float = sp["R"]
	var tw: float = sp["tw"]
	var wm := wheel_mesh(R, tw)
	var front: Array = []
	var spins: Array = []
	var wb: float = sp["wb"]
	for x in [wb / 2.0, -wb / 2.0]:
		for s in [-1.0, 1.0]:
			var pivot := Node3D.new()
			pivot.position = Vector3(x, R, s * (float(sp["W"]) / 2.0 - tw / 2.0 - 0.025))
			var spin := Node3D.new()
			pivot.add_child(spin)
			var w := MeshInstance3D.new()
			w.mesh = wm
			w.set_surface_override_material(0, sm["tire"])
			w.set_surface_override_material(1, sm["rim"])
			w.set_surface_override_material(2, sm["rim_dark"])
			w.scale = Vector3(1, 1, s)              # face extérieure de la jante vers l'extérieur
			spin.add_child(w)
			car.add_child(pivot)
			spins.append(spin)
			if x > 0:
				front.append(pivot)
	car.set_meta("front_wheels", front)
	car.set_meta("spins", spins)
	car.set_meta("wheel_radius", R)
	car.set_meta("model", model)
	car.set_meta("length", sp["L"])
	return car


static func steer(car: Node3D, angle: float) -> void:
	for p in car.get_meta("front_wheels"):
		(p as Node3D).rotation.y = angle


## angle : rotation des roues (rad) = distance parcourue / rayon.
static func spin_wheels(car: Node3D, angle: float) -> void:
	for s in car.get_meta("spins"):
		(s as Node3D).rotation.z = -angle


## Clignotant : side = -1 gauche, +1 droite, 0 éteint ; on = phase allumée du clignotement.
static func set_indicator(car: Node3D, side: int, on: bool) -> void:
	if not car.has_meta("ind_mats"):
		return
	var inds: Array = car.get_meta("ind_mats")
	for k in 2:
		var lit := on and side != 0 and (k == 0) == (side < 0)
		var m: StandardMaterial3D = inds[k]
		m.emission_energy_multiplier = 7.0 if lit else 0.0
		m.albedo_color = Color(1.0, 0.65, 0.15) if lit else Color(0.6, 0.33, 0.06)


## Feux de détresse : les deux côtés ensemble.
static func set_hazards(car: Node3D, on: bool) -> void:
	if car.has_meta("ind_mats"):
		for m in car.get_meta("ind_mats"):
			(m as StandardMaterial3D).emission_energy_multiplier = 7.0 if on else 0.0
			(m as StandardMaterial3D).albedo_color = Color(1.0, 0.65, 0.15) if on else Color(0.6, 0.33, 0.06)


static func set_lights(car: Node3D, brake: bool, reverse: bool) -> void:
	if not car.has_meta("tail_mat"):
		return
	var night: float = (_shared_mats()["tail"] as StandardMaterial3D).emission_energy_multiplier
	(car.get_meta("tail_mat") as StandardMaterial3D).emission_energy_multiplier = 2.6 if brake else night
	var rev: StandardMaterial3D = car.get_meta("rev_mat")
	rev.emission_energy_multiplier = 2.5 if reverse else 0.0
	rev.albedo_color = Color(0.95, 0.95, 0.95) if reverse else Color(0.55, 0.56, 0.58)


# ---------------------------------------------------------------------------------------------
# portière arrière droite, pour le passager du taxi

## Découpe la portière dans la carrosserie, la monte sur une charnière et garnit l'habitacle que l'on voit derrière.
static func fit_rear_door(car: Node3D) -> void:
	if car.has_meta("rear_door"):
		return
	var model: int = car.get_meta("model")
	var sp := _spec(model)
	var bd := CarBody.new(sp)
	var x0: float = sp["doors"][1]
	var x1: float = sp["doors"][2]
	var top := func(x: float) -> float: return lerpf(bd.belt(x), bd.roof_y(x), 0.87)
	var slope: float = (top.call(x0) - top.call(x1)) / (x0 - x1)
	var lid := Vector3(-slope, 1.0, 0.0)
	var planes := [Plane(Vector3.RIGHT, x0), Plane(Vector3.LEFT, -x1), Plane(Vector3.FORWARD, -0.70),
			Plane(Vector3.DOWN, -(bd.y_bot(0.0) + 0.15)), Plane(lid.normalized(), (float(top.call(x0)) - slope * x0) / lid.length())]
	var hinge := Vector3(x0, 0.0, bd.half_width(x0))
	var body: MeshInstance3D = car.get_child(0)
	var shell := ArrayMesh.new()
	var panel := ArrayMesh.new()
	var panel_mats: Array = []
	for k in body.mesh.get_surface_count():
		var cut := _cut(body.mesh.surface_get_arrays(k), planes, hinge)
		shell.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, cut[0])
		if cut[1] != null:
			panel.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, cut[1])
			var m: StandardMaterial3D = body.get_surface_override_material(k).duplicate()
			m.cull_mode = BaseMaterial3D.CULL_DISABLED                 # ouverte, on la voit des deux côtés
			panel_mats.append(m)
	body.mesh = shell
	var door := Node3D.new()
	door.position = hinge
	var skin := MeshInstance3D.new()
	skin.mesh = panel
	for k in panel_mats.size():
		skin.set_surface_override_material(k, panel_mats[k])
	door.add_child(skin)
	var fabric := _mat(Color(0.17, 0.18, 0.2), 0.9)
	fabric.emission_enabled = true                                    # plafonnier : l'habitacle s'éclaire à l'ouverture
	fabric.emission = Color(1.0, 0.93, 0.82)
	fabric.emission_energy_multiplier = 0.0
	_part(door, Vector3(x1 - x0 + 0.12, 0.44, 0.05), Vector3((x1 - x0) / 2.0, 0.70, -0.075), fabric)
	_part(door, Vector3(0.36, 0.05, 0.07), Vector3((x1 - x0) / 2.0 + 0.05, 0.80, -0.125), _shared_mats()["trim"])
	body.add_child(door)
	var room := Node3D.new()
	body.add_child(room)
	var liner := fabric.duplicate()
	liner.albedo_color = Color(0.11, 0.115, 0.125)
	liner.cull_mode = BaseMaterial3D.CULL_FRONT                       # on ne voit que l'intérieur de la boîte
	_part(room, Vector3(1.14, 0.98, 1.40), Vector3(-0.44, 0.81, 0.0), liner)
	_part(room, Vector3(0.52, 0.15, 1.32), Vector3(-0.72, 0.43, 0.0), fabric)
	_part(room, Vector3(0.13, 0.62, 1.32), Vector3(-0.95, 0.78, 0.0), fabric).rotation.z = 0.16
	for z in [-0.36, 0.36]:
		_part(room, Vector3(0.13, 0.62, 0.5), Vector3(-0.08, 0.76, z), fabric).rotation.z = 0.14
	room.visible = false
	car.set_meta("rear_door", door)
	car.set_meta("cabin", [room, [fabric, liner]])


static func _part(parent: Node3D, dims: Vector3, at: Vector3, mat: Material) -> MeshInstance3D:
	var m := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = dims
	m.mesh = box
	m.material_override = mat
	m.position = at
	parent.add_child(m)
	return m


## open : 0 fermée, 1 grande ouverte.
static func set_rear_door(car: Node3D, open: float) -> void:
	if not car.has_meta("rear_door"):
		return
	(car.get_meta("rear_door") as Node3D).rotation.y = open * deg_to_rad(66.0)
	var cabin: Array = car.get_meta("cabin")
	(cabin[0] as Node3D).visible = open > 0.0
	for m in cabin[1]:
		(m as StandardMaterial3D).emission_energy_multiplier = 0.22 * open


## Partage un maillage entre ce qui est dans le volume convexe (la portière, déplacée à l'origine de sa charnière) et le reste.
static func _cut(arr: Array, planes: Array, origin: Vector3) -> Array:
	var P: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var N: PackedVector3Array = arr[Mesh.ARRAY_NORMAL]
	var idx = arr[Mesh.ARRAY_INDEX]
	var count: int = P.size() if idx == null else idx.size()
	var out := [[PackedVector3Array(), PackedVector3Array()], [PackedVector3Array(), PackedVector3Array()]]
	for t in range(0, count, 3):
		var poly: Array = []
		for c in 3:
			var i: int = t + c if idx == null else idx[t + c]
			poly.append([P[i], N[i]])
		var rest: Array = []
		for pl in planes:
			var both := _split(poly, pl)
			if both[1].size() >= 3:
				rest.append(both[1])
			poly = both[0]
			if poly.size() < 3:
				break
		for q in rest:
			_fan(q, out[0], Vector3.ZERO)
		if poly.size() >= 3:
			_fan(poly, out[1], origin)
	var res: Array = []
	for q in out:
		if q[0].is_empty():
			res.append(null)
			continue
		var a := []
		a.resize(Mesh.ARRAY_MAX)
		a[Mesh.ARRAY_VERTEX] = q[0]
		a[Mesh.ARRAY_NORMAL] = q[1]
		res.append(a)
	return res


## Coupe un polygone [[point, normale]...] par un plan : [côté intérieur, côté extérieur].
static func _split(poly: Array, pl: Plane) -> Array:
	var a: Array = []
	var b: Array = []
	for i in poly.size():
		var p: Array = poly[i]
		var q: Array = poly[(i + 1) % poly.size()]
		var dp := pl.distance_to(p[0])
		var dq := pl.distance_to(q[0])
		if dp <= 0.0:
			a.append(p)
		else:
			b.append(p)
		if (dp <= 0.0) != (dq <= 0.0):
			var w := dp / (dp - dq)
			var m := [(p[0] as Vector3).lerp(q[0], w), (p[1] as Vector3).lerp(q[1], w).normalized()]
			a.append(m)
			b.append(m)
	return [a, b]


static func _fan(poly: Array, to: Array, origin: Vector3) -> void:
	for k in range(1, poly.size() - 1):
		for v in [poly[0], poly[k], poly[k + 1]]:
			to[0].append((v[0] as Vector3) - origin)
			to[1].append(v[1])
