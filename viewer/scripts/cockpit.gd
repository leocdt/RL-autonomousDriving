extends Node3D
## Habitacle de la berline de l'agent, vu depuis le siège du conducteur (caméra 5) : planche de bord,
## compteur et écran central qui affichent l'état réel, volant relié au braquage de la simulation,
## pare-brise, montants, portes, sièges, rétroviseur intérieur avec un vrai reflet.
## Tout est généré par code, dans le repère de la voiture : +X avant, Y haut, +Z droite (volant à gauche).
## La carrosserie extérieure est masquée dans cette vue : on ne garde que ce qui se voit de l'intérieur.

const CarBody = preload("res://scripts/car_body.gd")
const CarFactory = preload("res://scripts/car_factory.gd")
const Props = preload("res://scripts/props.gd")
const Minimap = preload("res://scripts/minimap.gd")
const ClusterPanel = preload("res://scripts/cluster_panel.gd")
const ParkingScreen = preload("res://scripts/parking_screen.gd")

const EYE := Vector3(-0.30, 1.175, -0.38)       # yeux du conducteur
const WHEEL_RATIO := 7.0                        # tours de volant par rapport au braquage des roues
const WHEEL_POS := Vector3(0.27, 0.885, -0.38)
const WHEEL_TILT := 0.40                        # inclinaison du volant (rad)
const MIRROR_POS := Vector3(0.235, 1.232, 0.0)          # sous le pare-brise, qui descend vite vers l'avant
const CLUSTER_POS := Vector3(0.402, 0.958, -0.38)

enum { DARK, SOFT, FABRIC, LINER, METAL, BLACK, PAINT, SEAT, SEAT_IN, N_MAT }

var spec: Dictionary
var body: CarBody
var sts: Array = []
var spin: Node3D                                # partie du volant qui tourne
var cluster: ClusterPanel
var cluster_vp: SubViewport
var nav: Minimap
var nav_vp: SubViewport
var park_screen: ParkingScreen
var mirror_vp: SubViewport
var mirror_cam: Camera3D
var ticks := 0
var wipers: Array = []
var glass_mat: ShaderMaterial


func setup(viewer: Node3D, paint: Color) -> void:
	name = "Cockpit"
	spec = CarFactory._spec(CarFactory.BERLINE)
	body = CarBody.new(spec)
	for k in N_MAT:
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		sts.append(st)
	_outside()
	_greenhouse()
	_dashboard()
	_console()
	for side in [-1.0, 1.0]:
		_door(side)
		_front_seat(side * 0.38)
	_rear_bench()
	_commit(paint)
	_glass()
	_steering_wheel()
	var fill := OmniLight3D.new()                                   # lumière diffuse renvoyée par l'habitacle
	fill.position = Vector3(-0.15, 1.28, 0.0)
	fill.omni_range = 1.7
	fill.light_energy = lerpf(0.5, 0.05, viewer.night)
	fill.light_color = Color(0.92, 0.95, 1.0)
	fill.light_specular = 0.1
	fill.shadow_enabled = false
	add_child(fill)
	_screens(viewer)
	_mirror(viewer)


# ---------------------------------------------------------------------------------------------
# outils

func _mat(c: Color, rough: float, metal := 0.0, spec_ := 0.35) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = rough
	m.metallic = metal
	m.metallic_specular = spec_
	return m


func _commit(paint: Color) -> void:
	var mats := {DARK: _mat(Color(0.15, 0.153, 0.162), 0.85), SOFT: _mat(Color(0.30, 0.295, 0.285), 0.92),
			FABRIC: _mat(Color(0.42, 0.41, 0.39), 1.0, 0.0, 0.1), LINER: _mat(Color(0.72, 0.70, 0.67), 1.0, 0.0, 0.1),
			METAL: _mat(Color(0.66, 0.67, 0.69), 0.35, 0.85), BLACK: _mat(Color(0.022, 0.022, 0.025), 0.35),
			PAINT: CarFactory.paint(paint), SEAT: _mat(Color(0.2, 0.2, 0.208), 0.8), SEAT_IN: _mat(Color(0.34, 0.335, 0.325), 0.95)}
	for k in N_MAT:
		var mi := MeshInstance3D.new()
		mi.mesh = (sts[k] as SurfaceTool).commit()
		mi.material_override = mats[k]
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED
		add_child(mi)


func _quad(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3, na: Vector3, nb: Vector3, nc: Vector3, nd: Vector3) -> void:
	Props.st_tri(st, a, b, c, na, nb, nc)
	Props.st_tri(st, a, c, d, na, nc, nd)


## Boîte aux arêtes arrondies (rayon r).
func _rbox(st: SurfaceTool, c: Vector3, size: Vector3, r: float, basis := Basis()) -> void:
	var h := size / 2.0 - Vector3(r, r, r)
	var q := 3
	var lon: Array = []
	for k in 4:
		var mid := PI / 4 + PI / 2 * k
		for i in q + 1:
			lon.append([PI / 2 * (k + float(i) / q), signf(cos(mid)), signf(sin(mid))])
	var lat: Array = []
	for i in q + 1:
		lat.append([-PI / 2 + PI / 2 * i / q, -1.0])
	for i in q + 1:
		lat.append([PI / 2 * i / q, 1.0])
	var P: Array = []
	var N: Array = []
	for la in lat:
		var rp: Array = []
		var rn: Array = []
		for lo in lon:
			var n := Vector3(cos(la[0]) * cos(lo[0]), sin(la[0]), cos(la[0]) * sin(lo[0]))
			rp.append(c + basis * (Vector3(h.x * lo[1], h.y * la[1], h.z * lo[2]) + n * r))
			rn.append(basis * n)
		P.append(rp)
		N.append(rn)
	for i in lat.size() - 1:
		for j in lon.size():
			var k := (j + 1) % lon.size()
			_quad(st, P[i][j], P[i][k], P[i + 1][k], P[i + 1][j], N[i][j], N[i][k], N[i + 1][k], N[i + 1][j])
	for e in [[0, Vector3.DOWN], [lat.size() - 1, Vector3.UP]]:
		var row: Array = P[e[0]]
		var n: Vector3 = basis * (e[1] as Vector3)
		_quad(st, row[0], row[q + 1], row[2 * (q + 1)], row[3 * (q + 1)], n, n, n, n)


## Profil (x, y) extrudé en largeur de z0 à z1, normales lissées ; `outside` : point du côté visible.
func _extrude(st: SurfaceTool, prof: Array, z0: float, z1: float, outside: Vector2) -> void:
	var ns: Array = []
	for i in prof.size():
		var a: Vector2 = prof[maxi(i - 1, 0)]
		var b: Vector2 = prof[mini(i + 1, prof.size() - 1)]
		var t := (b - a).normalized()
		var n := Vector2(-t.y, t.x)
		if n.dot(outside - (prof[i] as Vector2)) < 0.0:
			n = -n
		ns.append(Vector3(n.x, n.y, 0))
	for i in prof.size() - 1:
		var p: Vector2 = prof[i]
		var q: Vector2 = prof[i + 1]
		_quad(st, Vector3(p.x, p.y, z0), Vector3(p.x, p.y, z1), Vector3(q.x, q.y, z1), Vector3(q.x, q.y, z0), ns[i], ns[i], ns[i + 1], ns[i + 1])


## Repère d'un objet face au conducteur : X vers la droite, Y vers le haut, Z vers lui.
static func _facing(tilt: float, turn := 0.0) -> Basis:
	var z := Vector3(-cos(tilt), sin(tilt), 0)
	var b := Basis(Vector3(0, 0, 1), Vector3(sin(tilt), cos(tilt), 0), z)
	return Basis(Vector3.UP, turn) * b


# ---------------------------------------------------------------------------------------------
# ce qu'on voit dehors depuis l'intérieur : capot, malle, rétroviseurs extérieurs

func _outside() -> void:
	for span in [[2.28, 0.80], [-1.46, -2.28]]:
		var rows: Array = []
		var n := 14
		for i in n + 1:
			var x: float = lerpf(span[0], span[1], float(i) / n)
			var r: Array = body.ring_left(x)
			var row: Array = []
			for k in range(3, r.size()):
				row.append(Vector3(x, r[k].y, r[k].x))
			row.append(Vector3(x, body.y_top(x) + 0.025 * body.half_width(x) / (body.W / 2.0), 0.0))
			for k in range(r.size() - 1, 2, -1):
				row.append(Vector3(x, r[k].y, -r[k].x))
			rows.append(row)
		var nrm := func(i: int, j: int) -> Vector3:
			var du: Vector3 = rows[mini(i + 1, n)][j] - rows[maxi(i - 1, 0)][j]
			var dv: Vector3 = rows[i][mini(j + 1, rows[i].size() - 1)] - rows[i][maxi(j - 1, 0)]
			var v := du.cross(dv).normalized()
			return v if v.y >= -0.05 else -v
		for i in n:
			for j in rows[0].size() - 1:
				_quad(sts[PAINT], rows[i][j], rows[i][j + 1], rows[i + 1][j + 1], rows[i + 1][j],
						nrm.call(i, j), nrm.call(i, j + 1), nrm.call(i + 1, j + 1), nrm.call(i + 1, j))
	# grille d'auvent et essuie-glaces au repos, au pied du pare-brise
	_extrude(sts[BLACK], [Vector2(0.93, 0.972), Vector2(0.80, 0.985)], -0.74, 0.74, Vector2(0.85, 2.0))
	_rbox(sts[BLACK], Vector3(0.855, 0.925, 0.0), Vector3(0.17, 0.09, 1.74), 0.02)       # bouche le jour sous l'auvent
	# balais : axe X le long du balai, tournant autour de la normale au pare-brise
	var along := Vector3(0, 0, 1)
	var slope := Vector3(-0.84, 0.43, 0).normalized()
	for z in [-0.62, -0.02]:
		var arm := Node3D.new()
		arm.transform = Transform3D(Basis(along, slope, along.cross(slope)), Vector3(0.885, 1.0, z))
		add_child(arm)
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		Props.st_cyl(st, Vector3(0, 0, -0.014), Vector3(0, 0, 0.02), 0.015, 0.012, 10)
		Props.st_cyl(st, Vector3.ZERO, Vector3(0.40, 0, 0.016), 0.007, 0.005, 6)
		Props.st_box(st, Vector3(0.35, 0, 0.005), Vector3(0.60, 0.012, 0.014))
		var mi := MeshInstance3D.new()
		mi.mesh = st.commit()
		mi.material_override = _mat(Color(0.03, 0.03, 0.033), 0.6)
		arm.add_child(mi)
		wipers.append(mi)
	for s in [-1.0, 1.0]:
		var x: float = float(spec["side_f"]) - 0.1
		var p := Vector3(x, body.belt(x) + 0.075, s * (body.half_width(x) + 0.13))
		var b := Basis(Vector3.UP, -s * 0.15)
		_rbox(sts[PAINT], p, Vector3(0.13, 0.13, 0.2), 0.04, b)
		_rbox(sts[BLACK], p - b * Vector3(0.055, 0, 0), Vector3(0.03, 0.118, 0.186), 0.012, b)
		_rbox(sts[BLACK], p + Vector3(0.02, -0.055, -s * 0.09), Vector3(0.07, 0.035, 0.09), 0.012)
		var glass := MeshInstance3D.new()
		var qm := QuadMesh.new()
		qm.size = Vector2(0.158, 0.094)
		glass.mesh = qm
		var gm := _mat(Color(0.78, 0.82, 0.88), 0.04, 1.0)
		glass.material_override = gm
		glass.transform = Transform3D(b * _facing(0.0), p - b * Vector3(0.0712, 0, 0))
		add_child(glass)


# ---------------------------------------------------------------------------------------------
# pavillon, montants, encadrements de vitres (mêmes sections que la carrosserie, vues de dedans)

func _greenhouse() -> void:
	var r0: Array = spec["roof"]
	var x_ws: float = r0[0][0]
	var x_rw: float = r0[r0.size() - 1][0]
	var x_rf: float = r0[1][0]
	var x_rr: float = r0[r0.size() - 2][0]
	var side_f: float = spec["side_f"]
	var side_r: float = spec["side_r"]
	var xb: float = spec["b"]
	var xs: Array = CarFactory._stations([x_rf, x_rr, side_f, side_r, xb - 0.05, xb + 0.05, x_ws - 0.03, x_rw + 0.03], x_ws, x_rw, 0.06)
	var G: Array = []
	for x in xs:
		var hb: float = body.half_width(x) * 0.965 - 0.02
		var y0: float = body.belt(x) - 0.012
		var yr: float = maxf(body.roof_y(x) - 0.02, y0 + 0.001)
		var H := yr - y0
		var tum := 0.30 * H
		var rr := minf(0.12, maxf(hb - tum - 0.02, 0.0))
		G.append([Vector3(x, y0, hb), Vector3(x, y0 + 0.12 * H, hb - 0.1 * tum), Vector3(x, y0 + 0.80 * H, hb - 0.82 * tum),
				Vector3(x, y0 + 0.94 * H, hb - 0.97 * tum), Vector3(x, yr, hb - tum - rr), Vector3(x, yr + 0.012 * minf(H / 0.4, 1.0), 0.0)])
	var center := Vector3(-0.3, 1.1, 0)
	for i in xs.size() - 1:
		var xm: float = (xs[i] + xs[i + 1]) / 2.0
		for j in 5:
			var glass := false
			if j == 1:
				glass = xm < side_f and xm > side_r and absf(xm - xb) > 0.05
			elif j == 4:
				glass = xm > x_rf or xm < x_rr
			if glass:
				continue
			for s in [1.0, -1.0]:
				var q: Array = []
				for v in [G[i][j], G[i][j + 1], G[i + 1][j + 1], G[i + 1][j]]:
					q.append(Vector3(v.x, v.y, v.z * s))
				var n: Vector3 = ((q[1] - q[0]) as Vector3).cross(q[3] - q[0]).normalized()
				if n == Vector3.ZERO:
					n = ((q[2] - q[1]) as Vector3).cross(q[3] - q[1]).normalized()
				if n.dot(center - (q[0] + q[2]) / 2.0) < 0.0:
					n = -n
				_quad(sts[DARK if j == 0 else LINER], q[0], q[1], q[2], q[3], n, n, n, n)
	# joints noirs autour du pare-brise (bord supérieur) et le long des vitres latérales
	for s in [1.0, -1.0]:
		for i in xs.size() - 1:
			var xm: float = (xs[i] + xs[i + 1]) / 2.0
			if xm > x_rf or xm < x_rr:
				Props.st_cyl(sts[BLACK], G[i][4] * Vector3(1, 1, s), G[i + 1][4] * Vector3(1, 1, s), 0.011, 0.011, 6, false)
			if xm < side_f and xm > side_r:
				Props.st_cyl(sts[BLACK], G[i][2] * Vector3(1, 1, s), G[i + 1][2] * Vector3(1, 1, s), 0.008, 0.008, 6, false)
				Props.st_cyl(sts[BLACK], G[i][1] * Vector3(1, 1, s), G[i + 1][1] * Vector3(1, 1, s), 0.01, 0.01, 6, false)
	for x in [x_rf, x_rr]:
		var y: float = body.roof_y(x) - 0.018
		_rbox(sts[BLACK], Vector3(x, y, 0), Vector3(0.05, 0.02, 1.02), 0.009)
	for z in [-0.38, 0.38]:                                        # pare-soleil rabattus contre le pavillon
		_rbox(sts[LINER], Vector3(-0.05, body.roof_y(-0.05) - 0.045, z), Vector3(0.15, 0.018, 0.40), 0.008, Basis(Vector3(0, 0, 1), -0.12))


func _glass() -> void:
	# pare-brise : très léger voile, plus une bande teintée en haut
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var x0 := 0.84
	var x1 := 0.02
	var n := 14
	for i in n:
		var a := lerpf(x0, x1, float(i) / n)
		var b := lerpf(x0, x1, float(i + 1) / n)
		var pts: Array = []
		for x in [a, b]:
			var y0: float = body.belt(x) - 0.012
			var y: float = maxf(body.roof_y(x) - 0.012, y0)
			var z: float = body.half_width(x) * 0.965 - 0.3 * (y - y0) - 0.12
			var tint := clampf((float(x0 - x) / (x0 - x1) - 0.80) / 0.2, 0.0, 1.0)
			pts.append([Vector3(x, y, -z), Vector3(x, y, z), Color(0.10, 0.17, 0.24, 0.035 + 0.5 * tint)])
		for q in [[0, 0], [0, 1], [1, 1], [0, 0], [1, 1], [1, 0]]:
			st.set_color(pts[q[0]][2])
			st.set_uv(Vector2(q[1], float(i + q[0]) / n))
			st.set_normal(Vector3(-0.5, -0.85, 0))
			st.add_vertex(pts[q[0]][q[1]])
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	glass_mat = ShaderMaterial.new()
	glass_mat.shader = load("res://shaders/windshield.gdshader")
	mi.material_override = glass_mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)


# ---------------------------------------------------------------------------------------------
# planche de bord

func _dashboard() -> void:
	var up := Vector2(-0.4, 1.6)
	var top := [Vector2(0.88, 0.968), Vector2(0.74, 0.972), Vector2(0.60, 0.970), Vector2(0.50, 0.962), Vector2(0.445, 0.948),
			Vector2(0.415, 0.925), Vector2(0.405, 0.895)]
	_extrude(sts[DARK], top, -0.86, 0.86, up)
	_extrude(sts[SOFT], [Vector2(0.405, 0.895), Vector2(0.412, 0.85), Vector2(0.43, 0.80), Vector2(0.45, 0.76)], -0.86, 0.86, up)
	_extrude(sts[DARK], [Vector2(0.45, 0.76), Vector2(0.47, 0.70), Vector2(0.50, 0.60), Vector2(0.56, 0.42), Vector2(0.60, 0.30)], -0.86, 0.86, Vector2(-0.5, 0.6))
	# jonc métallique sur toute la largeur, interrompu par le compteur et l'écran
	for z in [[-0.845, -0.60], [0.17, 0.845]]:
		_rbox(sts[METAL], Vector3(0.402, 0.893, (z[0] + z[1]) / 2.0), Vector3(0.012, 0.012, z[1] - z[0]), 0.005)
	# aérateurs : deux aux extrémités, un double sous l'écran
	for v in [[-0.735, 0.17], [0.735, 0.17], [-0.075, 0.13], [0.085, 0.13]]:
		_vent(Vector3(0.414, 0.838 if absf(v[0]) > 0.5 else 0.805, v[0]), v[1])
	# visière du combiné d'instruments
	var prof: Array = []
	var seg := 16
	for k in seg + 1:
		var a := PI * k / seg
		prof.append(Vector2(-0.38 - 0.200 * cos(a), 0.925 + 0.117 * pow(sin(a), 0.55)))
	for k in seg:
		var p: Vector2 = prof[k]
		var q: Vector2 = prof[k + 1]
		var np := Vector3(0, (p.y - 0.90), (p.x + 0.38) * 0.4).normalized()
		var nq := Vector3(0, (q.y - 0.90), (q.x + 0.38) * 0.4).normalized()
		var dp := Vector3(0, -0.014, -(p.x + 0.38) * 0.07)
		var dq := Vector3(0, -0.014, -(q.x + 0.38) * 0.07)
		var a0 := Vector3(0.372, p.y, p.x)
		var a1 := Vector3(0.372, q.y, q.x)
		var b0 := Vector3(0.68, lerpf(p.y, 0.965, 0.55), p.x)
		var b1 := Vector3(0.68, lerpf(q.y, 0.965, 0.55), q.x)
		_quad(sts[DARK], a0, a1, b1, b0, np, nq, nq, np)            # dessus
		var fr := Vector3(-1, 0.1, 0).normalized()
		_quad(sts[SOFT], a0, a1, a1 + dq, a0 + dp, fr, fr, fr, fr)   # tranche
		_quad(sts[BLACK], a0 + dp, a1 + dq, a1 + dq + Vector3(0.14, 0, 0), a0 + dp + Vector3(0.14, 0, 0), -np, -nq, -nq, -np)
	var fb := _facing(0.30)
	_rbox(sts[BLACK], CLUSTER_POS - fb.z * 0.034, Vector3(0.375, 0.122, 0.06), 0.015, fb)
	# colonne de direction et commodos
	var ax := _facing(WHEEL_TILT).z
	Props.st_cyl(sts[DARK], WHEEL_POS - ax * 0.03, WHEEL_POS - ax * 0.26, 0.052, 0.075, 16)
	for s in [-1.0, 1.0]:
		var base := WHEEL_POS - ax * 0.075
		var tip := base + Vector3(-0.012, 0.035, s * 0.165)
		Props.st_cyl(sts[BLACK], base, tip, 0.012, 0.010, 10)
		_rbox(sts[BLACK], tip, Vector3(0.024, 0.026, 0.05), 0.01)
	_rbox(sts[BLACK], Vector3(0.68, 0.60, 0.0), Vector3(0.05, 0.66, 1.80), 0.01)       # cloison derrière la planche de bord
	# boîte à gants : joint et poignée
	for y in [0.735, 0.56]:
		_rbox(sts[BLACK], Vector3(0.462 if y > 0.7 else 0.512, y, 0.46), Vector3(0.008, 0.005, 0.56), 0.002)
	_rbox(sts[METAL], Vector3(0.468, 0.70, 0.46), Vector3(0.012, 0.016, 0.10), 0.005)


func _vent(c: Vector3, w: float) -> void:
	_rbox(sts[METAL], c, Vector3(0.018, 0.074, w + 0.014), 0.008)
	_rbox(sts[BLACK], c - Vector3(0.004, 0, 0), Vector3(0.02, 0.062, w), 0.007)
	for k in 4:
		_rbox(sts[SOFT], c + Vector3(-0.013, -0.021 + 0.014 * k, 0), Vector3(0.012, 0.004, w - 0.012), 0.0018, Basis(Vector3(0, 0, 1), -0.35))


func _console() -> void:
	# commandes de climatisation : trois molettes sous les aérateurs centraux
	_rbox(sts[BLACK], Vector3(0.452, 0.715, 0.0), Vector3(0.03, 0.07, 0.30), 0.012, Basis(Vector3(0, 0, 1), -0.25))
	for z in [-0.095, 0.0, 0.095]:
		var c := Vector3(0.437, 0.717, z)
		Props.st_cyl(sts[METAL], c, c + Vector3(-0.022, 0.005, 0), 0.023, 0.021, 20)
		Props.st_cyl(sts[DARK], c + Vector3(-0.0215, 0.005, 0), c + Vector3(-0.024, 0.0055, 0), 0.017, 0.016, 20)
	# console centrale, levier, accoudoir
	_rbox(sts[DARK], Vector3(0.12, 0.46, 0.0), Vector3(0.95, 0.24, 0.25), 0.03, Basis(Vector3(0, 0, 1), 0.05))
	_rbox(sts[BLACK], Vector3(0.20, 0.585, 0.0), Vector3(0.40, 0.012, 0.18), 0.005, Basis(Vector3(0, 0, 1), 0.05))
	Props.st_cyl(sts[METAL], Vector3(0.22, 0.58, 0.0), Vector3(0.20, 0.665, 0.0), 0.010, 0.009, 10)
	_rbox(sts[DARK], Vector3(0.197, 0.685, 0.0), Vector3(0.075, 0.055, 0.05), 0.022)
	_rbox(sts[SEAT], Vector3(-0.27, 0.62, 0.0), Vector3(0.34, 0.07, 0.17), 0.028)
	_rbox(sts[SOFT], Vector3(-0.2, 0.30, 0), Vector3(2.4, 0.06, 1.66), 0.02)            # plancher


func _door(s: float) -> void:
	# appui de vitre, garnissage, accoudoir, poignée, haut-parleur
	var z0 := s * 0.862
	_rbox(sts[BLACK], Vector3(-0.29, 0.64, s * 0.787), Vector3(0.008, 0.66, 0.02), 0.003)      # joint entre les portes
	for part in [[0.83, -0.29], [-0.29, -1.42]]:                    # porte avant, porte arrière
		var x0: float = part[0]
		var x1: float = part[1]
		var n := 8
		for i in n:
			var xa := lerpf(x0, x1, float(i) / n)
			var xb := lerpf(x0, x1, float(i + 1) / n)
			var ya: float = body.belt(xa) - 0.006
			var yb: float = body.belt(xb) - 0.006
			var o0 := Vector3(xa, ya, z0 + s * 0.02)
			var o1 := Vector3(xb, yb, z0 + s * 0.02)
			var i0 := Vector3(xa, ya - 0.012, s * 0.80)
			var i1 := Vector3(xb, yb - 0.012, s * 0.80)
			var up := Vector3(0, 1, -s * 0.2).normalized()
			var inn := Vector3(0, 0.1, -s).normalized()
			_quad(sts[DARK], o0, o1, i1, i0, up, up, up, up)
			_quad(sts[DARK], i0, i1, Vector3(xb, 0.80, s * 0.775), Vector3(xa, 0.80, s * 0.775), inn, inn, inn, inn)
			_quad(sts[SOFT], Vector3(xa, 0.80, s * 0.775), Vector3(xb, 0.80, s * 0.775), Vector3(xb, 0.30, s * 0.79), Vector3(xa, 0.30, s * 0.79), inn, inn, inn, inn)
	_rbox(sts[METAL], Vector3(0.20, 0.806, s * 0.771), Vector3(0.95, 0.010, 0.010), 0.004)
	_rbox(sts[FABRIC], Vector3(0.10, 0.73, s * 0.775), Vector3(0.66, 0.11, 0.02), 0.008)
	_rbox(sts[SEAT], Vector3(0.02, 0.655, s * 0.735), Vector3(0.56, 0.05, 0.10), 0.022)
	_rbox(sts[BLACK], Vector3(0.20, 0.684, s * 0.735), Vector3(0.16, 0.008, 0.065), 0.003)
	for k in 4:                                                     # commandes de vitres
		_rbox(sts[DARK], Vector3(0.24 - 0.045 * (k / 2), 0.69, s * (0.720 + 0.030 * (k % 2))), Vector3(0.032, 0.010, 0.02), 0.004)
	_rbox(sts[METAL], Vector3(0.44, 0.765, s * 0.762), Vector3(0.11, 0.024, 0.018), 0.008)
	Props.st_cyl(sts[DARK], Vector3(0.50, 0.50, s * 0.785), Vector3(0.50, 0.50, s * 0.768), 0.082, 0.078, 24)
	Props.st_cyl(sts[METAL], Vector3(0.50, 0.50, s * 0.785), Vector3(0.50, 0.50, s * 0.772), 0.088, 0.086, 24, false)


func _front_seat(z: float) -> void:
	var tilt := Basis(Vector3(0, 0, 1), 0.32)
	_rbox(sts[SEAT], Vector3(-0.10, 0.455, z), Vector3(0.52, 0.15, 0.50), 0.055, Basis(Vector3(0, 0, 1), 0.10))
	_rbox(sts[SEAT_IN], Vector3(-0.09, 0.528, z), Vector3(0.44, 0.03, 0.28), 0.014, Basis(Vector3(0, 0, 1), 0.10))
	var c := Vector3(-0.485, 0.745, z)
	_rbox(sts[SEAT], c, Vector3(0.13, 0.60, 0.47), 0.05, tilt)
	_rbox(sts[SEAT_IN], c + tilt * Vector3(0.062, -0.01, 0), Vector3(0.03, 0.50, 0.26), 0.014, tilt)
	for s in [-1.0, 1.0]:
		_rbox(sts[SEAT], c + tilt * Vector3(0.05, -0.04, s * 0.195), Vector3(0.11, 0.46, 0.08), 0.035, tilt)
		Props.st_cyl(sts[METAL], c + tilt * Vector3(-0.01, 0.28, s * 0.06), c + tilt * Vector3(-0.01, 0.37, s * 0.06), 0.007, 0.007, 8)
	_rbox(sts[SEAT], c + tilt * Vector3(0.0, 0.405, 0), Vector3(0.095, 0.16, 0.25), 0.04, tilt)


func _rear_bench() -> void:
	_rbox(sts[SEAT], Vector3(-0.92, 0.45, 0), Vector3(0.48, 0.16, 1.40), 0.05)
	var tilt := Basis(Vector3(0, 0, 1), 0.38)
	_rbox(sts[SEAT], Vector3(-1.22, 0.70, 0), Vector3(0.14, 0.56, 1.42), 0.05, tilt)
	for z in [-0.40, 0.40]:
		_rbox(sts[SEAT_IN], Vector3(-1.155, 0.71, z), Vector3(0.03, 0.44, 0.44), 0.014, tilt)
		_rbox(sts[SEAT], Vector3(-1.33, 1.03, z), Vector3(0.08, 0.10, 0.22), 0.035, tilt)
	_extrude(sts[DARK], [Vector2(-1.30, 0.965), Vector2(-1.50, 1.01)], -0.80, 0.80, Vector2(-1.3, 2.0))   # tablette arrière


# ---------------------------------------------------------------------------------------------
# volant : l'anneau, les branches et le moyeu tournent ensemble

func _steering_wheel() -> void:
	var node := Node3D.new()
	node.transform = Transform3D(_facing(WHEEL_TILT), WHEEL_POS)
	add_child(node)
	spin = Node3D.new()
	node.add_child(spin)
	var leather := _mat(Color(0.055, 0.056, 0.06), 0.62)
	var rim := MeshInstance3D.new()
	var tm := TorusMesh.new()
	tm.inner_radius = 0.158
	tm.outer_radius = 0.190
	tm.rings = 56
	tm.ring_segments = 14
	rim.mesh = tm
	rim.rotation.x = PI / 2
	rim.material_override = leather
	spin.add_child(rim)
	var st := [SurfaceTool.new(), SurfaceTool.new(), SurfaceTool.new(), SurfaceTool.new()]
	for q in st:
		q.begin(Mesh.PRIMITIVE_TRIANGLES)
	for a in [0.10, PI - 0.10, -PI / 2]:                            # deux branches latérales, une en bas
		var d := Vector3(cos(a), sin(a), 0)
		var b := Basis(Vector3(0, 0, 1), a)
		var bottom: bool = a < -1.0
		_rbox(st[0], d * 0.112 - Vector3(0, 0, 0.008), Vector3(0.115, 0.036 if bottom else 0.046, 0.018), 0.008, b)
		if bottom:
			_rbox(st[1], d * 0.118 + Vector3(0, 0, 0.002), Vector3(0.075, 0.018, 0.004), 0.0018, b)
		else:                                                       # touches au volant
			_rbox(st[2], d * 0.108 + Vector3(0, 0, 0.0015), Vector3(0.056, 0.034, 0.006), 0.0028, b)
			for k in 2:
				_rbox(st[1], d * (0.094 + 0.028 * k) + Vector3(0, 0, 0.0045), Vector3(0.016, 0.018, 0.003), 0.0014, b)
	_rbox(st[0], Vector3(0, -0.004, 0.004), Vector3(0.138, 0.112, 0.044), 0.021)
	Props.st_cyl(st[1], Vector3(0, 0, 0.024), Vector3(0, 0, 0.0275), 0.019, 0.018, 24)
	Props.st_cyl(st[2], Vector3(0, 0, 0.0272), Vector3(0, 0, 0.0282), 0.0145, 0.0145, 24)
	for k in 5:                                                     # repère à midi : on voit le volant tourner
		var a := PI / 2 + (k - 2.5) * 0.026
		Props.st_cyl(st[3], Vector3(cos(a), sin(a), 0) * 0.174, Vector3(cos(a + 0.027), sin(a + 0.027), 0) * 0.174, 0.0165, 0.0165, 18)
	var mats := [leather, _mat(Color(0.7, 0.71, 0.73), 0.3, 0.85), _mat(Color(0.02, 0.02, 0.023), 0.4), _mat(Color(0.85, 0.12, 0.12), 0.7)]
	for k in 4:
		var mi := MeshInstance3D.new()
		mi.mesh = st[k].commit()
		mi.material_override = mats[k]
		spin.add_child(mi)


# ---------------------------------------------------------------------------------------------
# écrans : images 2D dessinées dans des SubViewport

func _screen(vp: SubViewport, size: Vector2, xf: Transform3D, gain := 1.0) -> void:
	var mi := MeshInstance3D.new()
	var qm := QuadMesh.new()
	qm.size = size
	mi.mesh = qm
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_texture = vp.get_texture()
	m.albedo_color = Color(gain, gain, gain)
	mi.material_override = m
	mi.transform = xf
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)


func _viewport(size: Vector2i, content: Control) -> SubViewport:
	var vp := SubViewport.new()
	vp.size = size
	vp.disable_3d = true
	vp.msaa_2d = Viewport.MSAA_4X
	vp.render_target_update_mode = SubViewport.UPDATE_WHEN_VISIBLE
	add_child(vp)
	content.size = size
	vp.add_child(content)
	return vp


func _screens(viewer: Node3D) -> void:
	var gain := lerpf(1.25, 0.7, viewer.night)
	cluster = ClusterPanel.new()
	cluster_vp = _viewport(Vector2i(720, 270), cluster)
	_screen(cluster_vp, Vector2(0.288, 0.108), Transform3D(_facing(0.30), CLUSTER_POS), gain)

	var root := Control.new()
	nav_vp = _viewport(Vector2i(512, 320), root)
	if viewer.scene == "drive":
		nav = Minimap.new()
		nav.extent = Vector2(512, 320)
		nav.zoom = 1.9
		nav.setup(viewer.data["map"], viewer.data["route"])
		root.add_child(nav)
	if not viewer.parking.is_empty():
		park_screen = ParkingScreen.new()
		park_screen.size = Vector2(512, 320)
		park_screen.setup(viewer.parking)
		root.add_child(park_screen)
	var b := _facing(0.16, 0.13)
	var c := Vector3(0.392, 0.945, 0.0)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	_rbox(st, c - b.z * 0.011, Vector3(0.262, 0.170, 0.018), 0.008, b)
	var frame := MeshInstance3D.new()
	frame.mesh = st.commit()
	frame.material_override = _mat(Color(0.02, 0.02, 0.023), 0.25)
	add_child(frame)
	_screen(nav_vp, Vector2(0.246, 0.154), Transform3D(b, c), gain)


# ---------------------------------------------------------------------------------------------
# rétroviseur intérieur : une seconde caméra regarde vers l'arrière, son image est inversée

func _mirror(viewer: Node3D) -> void:
	var to_eye := (EYE - MIRROR_POS).normalized()
	var n := (to_eye + Vector3(-1.0, -0.03, 0.0).normalized()).normalized()
	var right := Vector3.UP.cross(n).normalized()
	var b := Basis(right, n.cross(right), n)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	_rbox(st, MIRROR_POS - n * 0.016, Vector3(0.250, 0.076, 0.03), 0.013, b)
	var foot := Vector3(0.295, body.roof_y(0.295) - 0.012, 0.0)
	Props.st_cyl(st, MIRROR_POS - n * 0.025, foot, 0.009, 0.016, 12)
	var frame := MeshInstance3D.new()
	frame.mesh = st.commit()
	frame.material_override = _mat(Color(0.03, 0.03, 0.034), 0.5)
	add_child(frame)
	mirror_vp = SubViewport.new()
	mirror_vp.size = Vector2i(560, 160)
	mirror_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	mirror_vp.positional_shadow_atlas_size = 0
	add_child(mirror_vp)
	mirror_cam = Camera3D.new()
	mirror_cam.fov = 12.5
	mirror_cam.near = 0.05
	mirror_cam.far = 400.0
	var env: Environment = viewer.sky_env.duplicate()                # reflet : sans les effets coûteux
	env.ssao_enabled = false
	env.glow_enabled = false
	mirror_cam.environment = env
	mirror_vp.add_child(mirror_cam)
	var mi := MeshInstance3D.new()
	var qm := QuadMesh.new()
	qm.size = Vector2(0.236, 0.0665)
	mi.mesh = qm
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_texture = mirror_vp.get_texture()
	m.uv1_scale = Vector3(-1, 1, 1)                                  # un miroir inverse la gauche et la droite
	m.uv1_offset = Vector3(1, 0, 0)
	mi.material_override = m
	mi.transform = Transform3D(b, MIRROR_POS)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)


# ---------------------------------------------------------------------------------------------
# mise à jour à chaque image affichée

## st : {speed, limit, reverse, stopped, turn, blink, steer, parking, frame, pose, rain, time}
func update(st: Dictionary) -> void:
	var raining: bool = st["rain"]
	glass_mat.set_shader_parameter("rain", 1.0 if raining else 0.0)
	glass_mat.set_shader_parameter("clock", float(st["time"]))
	var a := 1.55 * (0.5 - 0.5 * cos(TAU * fmod(float(st["time"]), 1.5) / 1.5)) if raining else 0.0
	for w in wipers:
		(w as Node3D).rotation.z = 0.03 + a
	spin.rotation.z = float(st["steer"]) * WHEEL_RATIO
	cluster.show_state(st)
	var e: Array = st["pose"]
	var fr: Dictionary = st["frame"]
	if nav:
		nav.visible = not (st["parking"] and park_screen)
		if nav.visible:
			nav.update_state(e[0], e[1], e[2], fr["c"], fr["p"], fr["l"])
	if park_screen:
		park_screen.visible = st["parking"]
		if park_screen.visible:
			park_screen.update_state(e[0], e[1], e[2])
	mirror_cam.global_transform = global_transform * Transform3D(Basis.looking_at(Vector3(-1.0, -0.045, 0.0), Vector3.UP),
			MIRROR_POS + Vector3(-0.03, 0, 0))
	ticks += 1
	if ticks % 2 == 1:                                               # le reflet se redessine une image sur deux
		mirror_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
