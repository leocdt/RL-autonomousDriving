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

	# --- optiques, calandre, plaques ---
	var hw0: float = bd.W / 2.0
	var yt_f: float = bd.y_top(L / 2.0 - 0.25)
	var yb_f: float = bd.y_bot(L / 2.0 - 0.25)
	var hl_y1 := lerpf(yb_f, yt_f, 0.62)
	var hl_y2 := lerpf(yb_f, yt_f, 0.86)
	for s in [-1.0, 1.0]:
		_decal_end(sts[S_HEAD], bd, s * hw0 * 0.50, s * hw0 * 0.86, hl_y1, hl_y2, true)
		_decal_end(sts[S_TRIM], bd, s * hw0 * 0.45, s * hw0 * 0.89, hl_y1 - 0.02, hl_y2 + 0.02, true, 0.008)
	for s in [-1.0, 1.0]:                            # clignotants avant (coins extérieurs)
		_decal_end(sts[S_IND_L if s < 0.0 else S_IND_R], bd, s * hw0 * 0.86, s * hw0 * 0.95, hl_y1, hl_y2, true, 0.014)
	_decal_end(sts[S_TRIM], bd, -hw0 * 0.42, hw0 * 0.42, lerpf(yb_f, yt_f, 0.50), lerpf(yb_f, yt_f, 0.80), true)
	_decal_end(sts[S_CHROME], bd, -hw0 * 0.44, hw0 * 0.44, lerpf(yb_f, yt_f, 0.80), lerpf(yb_f, yt_f, 0.84), true)
	_decal_end(sts[S_TRIM], bd, -hw0 * 0.62, hw0 * 0.62, yb_f + 0.03, lerpf(yb_f, yt_f, 0.28), true)
	_decal_end(sts[S_PLATE], bd, -0.26, 0.26, lerpf(yb_f, yt_f, 0.30), lerpf(yb_f, yt_f, 0.30) + 0.11, true, 0.02)
	var yt_r: float = bd.y_top(-L / 2.0 + 0.2)
	var yb_r: float = bd.y_bot(-L / 2.0 + 0.2)
	var tl_y1 := lerpf(yb_r, yt_r, 0.62)
	var tl_y2 := lerpf(yb_r, yt_r, 0.86)
	if model == UTILITAIRE or model == SUV or model == BREAK:
		tl_y2 = lerpf(yb_r, yt_r, 0.95)
	for s in [-1.0, 1.0]:
		_decal_end(sts[S_TAIL], bd, s * hw0 * 0.58, s * hw0 * 0.9, tl_y1, tl_y2, false)
		_decal_end(sts[S_REVERSE], bd, s * hw0 * 0.42, s * hw0 * 0.58, tl_y1 + 0.01, tl_y2 - 0.02, false)
	for s in [-1.0, 1.0]:                            # clignotants arrière
		_decal_end(sts[S_IND_L if s < 0.0 else S_IND_R], bd, s * hw0 * 0.76, s * hw0 * 0.9, tl_y1, lerpf(tl_y1, tl_y2, 0.55), false, 0.016)
	_decal_end(sts[S_TRIM], bd, -hw0 * 0.8, hw0 * 0.8, yb_r + 0.03, lerpf(yb_r, yt_r, 0.25), false)
	_decal_end(sts[S_PLATE], bd, -0.26, 0.26, lerpf(yb_r, yt_r, 0.36), lerpf(yb_r, yt_r, 0.36) + 0.11, false, 0.02)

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
		var xm: float = side_f - 0.1
		var ym: float = bd.belt(xm) + 0.07
		var zm: float = bd.half_width(xm) + 0.11
		var mb := Basis(Vector3.UP, -s * 0.15)
		_box(sts[S_PAINT], Vector3(xm, ym, s * zm), Vector3(0.11, 0.1, 0.17), mb)
		_box(sts[S_PAINT], Vector3(xm + 0.01, ym + 0.055, s * zm), Vector3(0.08, 0.02, 0.14), mb)
		_box(sts[S_GLASS], Vector3(xm - 0.057, ym, s * zm), Vector3(0.01, 0.08, 0.14), mb)
		_box(sts[S_TRIM], Vector3(xm + 0.02, ym - 0.045, s * (zm - 0.075)), Vector3(0.06, 0.03, 0.07))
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
	var m := _mat(Color(0.55, 0.03, 0.03), 0.2)
	m.emission_enabled = true
	m.emission = Color(1.0, 0.02, 0.02)
	m.emission_energy_multiplier = 1.6 if on else 0.35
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
	(sm["tail"] as StandardMaterial3D).emission_energy_multiplier = lerpf(0.35, 1.2, f)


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
	(car.get_meta("tail_mat") as StandardMaterial3D).emission_energy_multiplier = 1.6 if brake else night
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
