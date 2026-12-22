extends RefCounted
## Scène de stationnement (bataille, épi, créneau) construite depuis le JSON de export_parking3d.py :
## sol de parking, marquage des places, terre-pleins plantés ou trottoirs (obstacles « murs » de la
## simulation), voitures garées (obstacles exacts), place visée en surbrillance, trace de la manœuvre
## (bleu : marche avant, orange : marche arrière), décor autour (arbres, lampadaires, immeubles).

const Props = preload("res://scripts/props.gd")
const CarFactory = preload("res://scripts/car_factory.gd")
const Buildings = preload("res://scripts/buildings.gd")
const Vegetation = preload("res://scripts/vegetation.gd")

const PARKED_COLORS := [Color(0.92, 0.92, 0.9), Color(0.1, 0.1, 0.11), Color(0.55, 0.57, 0.6), Color(0.15, 0.32, 0.7),
		Color(0.85, 0.83, 0.78), Color(0.75, 0.76, 0.78), Color(0.2, 0.42, 0.3), Color(0.32, 0.36, 0.42),
		Color(0.85, 0.55, 0.12), Color(0.25, 0.55, 0.75)]
const PALETTE := ["#d9c5a0", "#c8b89a", "#b5a48c", "#e0d6c3", "#a99f94", "#c97f5e", "#b86f52", "#8f9aa3", "#d4cfc4"]

var root: Node3D
var night := 0.0
var spot_mat: ShaderMaterial
var trace_mats: Array = []
var dt := 0.1
var rng := RandomNumberGenerator.new()


static func v3(x: float, y: float, h := 0.0) -> Vector3:
	return Vector3(x, h, -y)


func _vert(st: SurfaceTool, p: Vector3, uv := Vector2.ZERO, n := Vector3.UP) -> void:
	st.set_normal(n)
	st.set_uv(uv)
	st.add_vertex(p)


## Triangle orienté vers la normale n (Godot : faces avant dans le sens horaire).
func _tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, ua: Vector2, ub: Vector2, uc: Vector2, n := Vector3.UP) -> void:
	if (b - a).cross(c - a).dot(n) > 0.0:
		_vert(st, a, ua, n)
		_vert(st, c, uc, n)
		_vert(st, b, ub, n)
	else:
		_vert(st, a, ua, n)
		_vert(st, b, ub, n)
		_vert(st, c, uc, n)


## Rectangle orienté au sol (centre, cap, longueur, largeur) à la hauteur h, UV en mètres.
func _rect(st: SurfaceTool, cx: float, cy: float, hd: float, L: float, W: float, h: float) -> void:
	var c := Vector2(cx, cy)
	var t := Vector2(cos(hd), sin(hd))
	var n := Vector2(-t.y, t.x)
	var q := [c - t * L / 2 - n * W / 2, c + t * L / 2 - n * W / 2, c + t * L / 2 + n * W / 2, c - t * L / 2 + n * W / 2]
	var uv := [Vector2(0, 0), Vector2(0, L), Vector2(W, L), Vector2(W, 0)]
	var p: Array = []
	for k in 4:
		p.append(v3(q[k].x, q[k].y, h))
	_tri(st, p[0], p[1], p[2], uv[0], uv[1], uv[2])
	_tri(st, p[0], p[2], p[3], uv[0], uv[2], uv[3])


## Bloc (bordure / terre-plein) : dessus à la hauteur h, faces latérales.
func _block(top: SurfaceTool, side: SurfaceTool, cx: float, cy: float, hd: float, L: float, W: float, h: float) -> void:
	_rect(top, cx, cy, hd, L, W, h)
	var c := Vector2(cx, cy)
	var t := Vector2(cos(hd), sin(hd))
	var n := Vector2(-t.y, t.x)
	var q := [c - t * L / 2 - n * W / 2, c + t * L / 2 - n * W / 2, c + t * L / 2 + n * W / 2, c - t * L / 2 + n * W / 2]
	for k in 4:
		var a: Vector2 = q[k]
		var b: Vector2 = q[(k + 1) % 4]
		var e := b - a
		var mid := (a + b) / 2.0
		var nn := v3(mid.x - c.x, mid.y - c.y, 0.0).normalized()
		var z := Vector2.ZERO
		_tri(side, v3(a.x, a.y, 0.0), v3(b.x, b.y, 0.0), v3(b.x, b.y, h), z, z, z, nn)
		_tri(side, v3(a.x, a.y, 0.0), v3(b.x, b.y, h), v3(a.x, a.y, h), z, z, z, nn)


func _mesh(st: SurfaceTool, m: Material, shadow := false) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if shadow else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(mi)
	return mi


func _st() -> SurfaceTool:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	return st


## Places posées le long d'une rue de la carte : la bande d'asphalte à droite de la chaussée, un trottoir
## (créneau) ou une haie au fond. Repère local : bord droit de la chaussée, axe x dans le sens de la marche.
func _street_strip(P: Dictionary, kind: String) -> void:
	var z: Array = P["strip"]
	var x0: float = z[0]
	var x1: float = z[1]
	var depth: float = z[2]
	var edge: float = z[3]
	var asphalt := _st()
	_rect(asphalt, (x0 + x1) / 2, (edge - depth) / 2, 0.0, x1 - x0, depth + edge, 0.0)
	var rsm := ShaderMaterial.new()
	rsm.shader = load("res://shaders/road.gdshader")
	rsm.set_shader_parameter("base_color", Color(0.25, 0.25, 0.27))
	_mesh(asphalt, rsm)
	var curb_top := _st()
	var curb_side := _st()
	var top := _st()
	for x in [x0, x1]:                                            # bordures aux deux bouts
		_block(curb_top, curb_side, x, (edge - depth) / 2 - 0.1, PI / 2, depth + edge - 0.2, 0.25, 0.14)
	var w := 2.5 if kind == "creneau" else 1.0
	_block(curb_top, curb_side, (x0 + x1) / 2, -depth - w / 2, 0.0, x1 - x0 + 0.25, w, 0.14)
	_rect(top, (x0 + x1) / 2, -depth - w / 2 - 0.1, 0.0, x1 - x0 - 0.1, w - 0.35, 0.144)
	var cm := Props.mat(Color(0.78, 0.77, 0.74), 0.85)
	_mesh(curb_top, cm)
	_mesh(curb_side, cm)
	if kind == "creneau":
		var swm := ShaderMaterial.new()
		swm.shader = load("res://shaders/sidewalk.gdshader")
		_mesh(top, swm)
		return
	_mesh(top, Props.mat(Color(0.3, 0.45, 0.2), 0.95))
	var hs := _st()
	var n := int((x1 - x0) / 2.4)
	for k in n:
		var hh := rng.randf_range(0.8, 1.0)
		Props.st_box(hs, v3(x0 + (k + 0.5) * (x1 - x0) / n, -depth - 0.55, 0.14 + hh / 2.0), Vector3((x1 - x0) / n - 0.12, hh, 0.6))
	_mesh(hs, Props.mat(Color(0.18, 0.36, 0.15), 0.95), true)


## Trace de la manœuvre à partir de l'image i0 (avant / arrière), révélée au fil du temps (shader trace).
func add_trace(parent: Node3D, frames: Array, i0: int, dt_s: float) -> Array:
	dt = dt_s
	root = parent
	var fwd := _st()
	var rev := _st()
	for i in range(i0, frames.size() - 1):
		var e0: Array = frames[i]["e"]
		var e1: Array = frames[i + 1]["e"]
		var p0 := Vector2(e0[0], e0[1])
		var p1 := Vector2(e1[0], e1[1])
		if p0.distance_to(p1) < 0.005:
			continue
		var st := rev if float(e1[4]) < 0.0 else fwd
		var d := (p1 - p0).normalized()
		var n := Vector2(-d.y, d.x) * 0.05
		var t0 := Vector2(i * dt, 0)
		var t1 := Vector2((i + 1) * dt, 0)
		var a0 := v3(p0.x + n.x, p0.y + n.y, 0.05)
		var a1 := v3(p1.x + n.x, p1.y + n.y, 0.05)
		var b1 := v3(p1.x - n.x, p1.y - n.y, 0.05)
		var b0 := v3(p0.x - n.x, p0.y - n.y, 0.05)
		_tri(st, a0, a1, b1, t0, t1, t1)
		_tri(st, a0, b1, b0, t0, t1, t0)
	var mats: Array = []
	for pair in [[fwd, Color(0.3, 0.65, 1.0), "TraceFwd"], [rev, Color(1.0, 0.6, 0.15), "TraceRev"]]:
		var m := ShaderMaterial.new()
		m.shader = load("res://shaders/trace.gdshader")
		m.set_shader_parameter("col", pair[1])
		mats.append(m)
		var mi := _mesh(pair[0], m)
		mi.name = pair[2]
	return mats


## embedded : la scène est posée dans une rue de la carte (ni sol, ni décor, ni côté opposé).
func build(P: Dictionary, night_f := 0.0, frames: Array = [], dt_s := 0.1, embedded := false) -> Node3D:
	dt = dt_s
	root = Node3D.new()
	root.name = "Parking"
	night = night_f
	rng.seed = 12345
	var kind: String = P["kind_name"]
	var b: Array = P["bounds"]
	var xmin: float = b[0]
	var ymin: float = b[1]
	var xmax: float = b[2]
	var ymax: float = b[3]

	if embedded:
		_street_strip(P, kind)
	else:
		_surroundings(P, kind, xmin, ymin, xmax, ymax)

	# --- marquage au sol
	var paint := _st()
	for ln in P["lines"]:
		var a := Vector2(ln[0], ln[1])
		var bb := Vector2(ln[2], ln[3])
		var d := bb - a
		if d.length() < 0.01:
			continue
		var mid := (a + bb) / 2.0
		_rect(paint, mid.x, mid.y, d.angle(), d.length(), 0.12, 0.012)
	var pmat := Props.mat(Color(0.93, 0.93, 0.9), 0.6)
	_mesh(paint, pmat)
	# pictogramme « P » peint dans l'allée
	var lbl := Label3D.new()
	lbl.text = "P"
	lbl.font_size = 160
	lbl.pixel_size = 0.01
	lbl.modulate = Color(0.93, 0.93, 0.9, 0.9)
	lbl.shaded = true
	lbl.double_sided = false
	lbl.rotation = Vector3(-PI / 2, -PI / 2, 0)
	if kind == "creneau":
		lbl.position = v3(float(P["goal"][0]), float(P["goal"][1]), 0.014)
		lbl.rotation = Vector3(-PI / 2, 0, 0)
	else:
		lbl.position = v3(-14.0, 3.5, 0.014)
	if kind == "creneau" or not embedded:
		root.add_child(lbl)

	# --- place visée : cadre lumineux pulsé + flèche de sens
	spot_mat = ShaderMaterial.new()
	spot_mat.shader = load("res://shaders/spot.gdshader")
	var spot: Array = P["spot"]
	var sst := _st()
	var pts: Array = []
	for c in spot:
		pts.append(Vector2(c[0], c[1]))
	var ctr: Vector2 = (pts[0] + pts[1] + pts[2] + pts[3]) / 4.0
	for k in 4:
		var a: Vector2 = pts[k]
		var bb: Vector2 = pts[(k + 1) % 4]
		var ai := a.lerp(ctr, 0.14 / maxf(a.distance_to(ctr), 0.01))
		var bi := bb.lerp(ctr, 0.14 / maxf(bb.distance_to(ctr), 0.01))
		var o := Vector2(1.0, 1.0)
		var inn := Vector2(0.0, 1.0)
		_tri(sst, v3(a.x, a.y, 0.02), v3(bb.x, bb.y, 0.02), v3(bi.x, bi.y, 0.02), o, o, inn)
		_tri(sst, v3(a.x, a.y, 0.02), v3(bi.x, bi.y, 0.02), v3(ai.x, ai.y, 0.02), o, inn, inn)
	var f0 := Vector2.ZERO                                        # remplissage translucide
	_tri(sst, v3(pts[0].x, pts[0].y, 0.016), v3(pts[1].x, pts[1].y, 0.016), v3(pts[2].x, pts[2].y, 0.016), f0, f0, f0)
	_tri(sst, v3(pts[0].x, pts[0].y, 0.016), v3(pts[2].x, pts[2].y, 0.016), v3(pts[3].x, pts[3].y, 0.016), f0, f0, f0)
	var spot_mi := _mesh(sst, spot_mat)
	spot_mi.name = "Spot"
	var g: Array = P["goal"]
	var gh: float = g[2]
	var fw := Vector2(cos(gh), sin(gh))
	var lf := Vector2(-fw.y, fw.x)
	var gc := Vector2(g[0], g[1])
	var arrow := _st()
	var one := Vector2(1.0, 1.0)
	var tri := [gc + fw * 1.1, gc + fw * 0.2 + lf * 0.55, gc + fw * 0.2 - lf * 0.55]
	_tri(arrow, v3(tri[0].x, tri[0].y, 0.022), v3(tri[1].x, tri[1].y, 0.022), v3(tri[2].x, tri[2].y, 0.022), one, one, one)
	var sh := [gc + fw * 0.25 + lf * 0.18, gc - fw * 0.9 + lf * 0.18, gc - fw * 0.9 - lf * 0.18, gc + fw * 0.25 - lf * 0.18]
	var shv: Array = []
	for q in sh:
		shv.append(v3(q.x, q.y, 0.022))
	_tri(arrow, shv[0], shv[1], shv[2], one, one, one)
	_tri(arrow, shv[0], shv[2], shv[3], one, one, one)
	_mesh(arrow, spot_mat)

	if frames.size() > 1:
		trace_mats = add_trace(root, frames, 0, dt)

	# --- voitures garées (obstacles de la simulation, puis décor)
	var models_sim := [CarFactory.BERLINE, CarFactory.SUV, CarFactory.UTILITAIRE, CarFactory.BERLINE]
	var all_cars: Array = []
	for c in P["cars"]:
		all_cars.append([c, true])
	for c in P.get("deco_cars", []):
		all_cars.append([c, false])
	for k in all_cars.size():
		var c: Array = all_cars[k][0]
		var sim: bool = all_cars[k][1]
		var model: int = models_sim[rng.randi() % models_sim.size()] if sim else CarFactory.pick_model(rng.randi())
		var car := CarFactory.make_car(PARKED_COLORS[rng.randi() % PARKED_COLORS.size()], model, k, false, true)
		car.position = v3(c[0], c[1], 0)
		car.rotation.y = float(c[2])
		root.add_child(car)

	root.set_meta("spot_mat", spot_mat)
	return root


## Sol, terre-pleins, trottoirs et décor autour d'un parking isolé.
func _surroundings(P: Dictionary, kind: String, xmin: float, ymin: float, xmax: float, ymax: float) -> void:
	# --- sol : herbe autour, asphalte sur la zone du parking / de la rue
	var ground := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(600, 600)
	ground.mesh = pm
	ground.position = Vector3(0, -0.02, 0)
	var gsm := ShaderMaterial.new()
	gsm.shader = load("res://shaders/ground.gdshader")
	gsm.set_shader_parameter("color_a", Color(0.36, 0.47, 0.26))
	gsm.set_shader_parameter("color_b", Color(0.40, 0.50, 0.28))
	gsm.set_shader_parameter("color_c", Color(0.33, 0.43, 0.24))
	gsm.set_shader_parameter("patch_size", 30.0)
	gsm.set_shader_parameter("rows_strength", 0.0)
	ground.material_override = gsm
	ground.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(ground)
	var asphalt := _st()
	var ext := 60.0 if kind == "creneau" else 6.0
	_rect(asphalt, (xmin + xmax) / 2, (ymin + ymax) / 2, 0.0, xmax - xmin + 2.0 * ext, ymax - ymin + 0.6, 0.0)
	var rsm := ShaderMaterial.new()
	rsm.shader = load("res://shaders/road.gdshader")
	rsm.set_shader_parameter("base_color", Color(0.2, 0.2, 0.215))
	_mesh(asphalt, rsm)

	# --- obstacles « murs » : terre-pleins plantés ou trottoirs
	var curb_top := _st()
	var curb_side := _st()
	var grass_top := _st()
	var walk_top := _st()
	var hedges: Array = []
	var trees: Array = []
	var lamps: Array = []
	var bld: Array = []
	for w in P["walls"]:
		var cx: float = w[0]
		var cy: float = w[1]
		var hd: float = w[2]
		var L: float = w[3] + 2.0 * ext
		var W: float = w[4]
		var below := cy < (ymin + ymax) / 2.0                 # côté bas (y < 0) ou haut du parking
		var out_dir := -1.0 if below else 1.0
		var sidewalk := kind == "creneau" or (kind == "epi" and not below)
		var h := 0.15
		if sidewalk:
			var extra := 2.2                                  # trottoir élargi vers l'extérieur
			var ccy := cy + out_dir * extra / 2.0
			_block(curb_top, curb_side, cx, ccy, hd, L, W + extra, h)
			_rect(walk_top, cx, ccy, hd, L, W + extra - 0.25, h + 0.003)
			var edge := cy + out_dir * (W / 2.0 + extra)
			var x := -L / 2.0 + 6.0
			while x < L / 2.0 - 4.0:
				if x < 9.0 or x > 30.0:                           # dégager la vue de la caméra par défaut
					trees.append([x + rng.randf_range(-1, 1), edge - out_dir * 1.0, rng.randf_range(0.8, 1.05), 1])
				x += rng.randf_range(9.0, 13.0)
			x = -77.0
			while x < L / 2.0:
				if x < 9.0 or x > 30.0:
					lamps.append([x, cy - out_dir * (W / 2.0 - 0.35), PI if below else 0.0])
				x += 22.0
			# immeubles alignés derrière le trottoir
			var bx := -L / 2.0
			while bx < L / 2.0:
				var bw := rng.randf_range(9.0, 15.0)
				var bd := rng.randf_range(10.0, 14.0)
				bld.append([bx + bw / 2.0, edge + out_dir * (bd / 2.0 + 0.3), bw, bd, rng.randf_range(9.0, 17.0), 0.0,
						PALETTE[rng.randi() % PALETTE.size()]])
				bx += bw + rng.randf_range(0.0, 0.6)
		else:
			_block(curb_top, curb_side, cx, cy, hd, L, W, h)
			_rect(grass_top, cx, cy, hd, L - 0.3, W - 0.3, h + 0.004)
			hedges.append([cx, cy, hd, L - 0.6, W - 0.45])
			var x := -L / 2.0 + 4.0
			while x < L / 2.0 - 3.0:
				lamps.append([x, cy, PI if below else 0.0])
				x += 13.0
			# arbres et herbe au-delà
			for k in 26:
				var tx := rng.randf_range(-L / 2.0 - 10.0, L / 2.0 + 10.0)
				var ty := cy + out_dir * rng.randf_range(6.0, 30.0)
				trees.append([tx, ty, rng.randf_range(0.8, 1.3), rng.randi() % 2])
	var gm := ShaderMaterial.new()
	gm.shader = load("res://shaders/ground.gdshader")
	gm.set_shader_parameter("color_a", Color(0.3, 0.45, 0.2))
	gm.set_shader_parameter("color_b", Color(0.33, 0.48, 0.22))
	gm.set_shader_parameter("color_c", Color(0.28, 0.42, 0.19))
	gm.set_shader_parameter("patch_size", 8.0)
	gm.set_shader_parameter("rows_strength", 0.0)
	_mesh(grass_top, gm)
	var swm := ShaderMaterial.new()
	swm.shader = load("res://shaders/sidewalk.gdshader")
	_mesh(walk_top, swm)
	var cm := Props.mat(Color(0.78, 0.77, 0.74), 0.85)
	_mesh(curb_top, cm)
	_mesh(curb_side, cm)
	# haies basses taillées sur les terre-pleins
	if not hedges.is_empty():
		var hs := _st()
		for hg in hedges:
			var c := Vector2(hg[0], hg[1])
			var L2: float = hg[3]
			var n := int(L2 / 2.4)
			for k in n:
				var x: float = c.x - L2 / 2.0 + (k + 0.5) * L2 / n
				var hh := rng.randf_range(0.75, 0.95)
				Props.st_box(hs, v3(x, c.y, 0.15 + hh / 2.0), Vector3(L2 / n - 0.15, hh, hg[4] - rng.randf_range(0.0, 0.15)))
		var hm := Props.mat(Color(0.18, 0.36, 0.15), 0.95)
		_mesh(hs, hm, true)

	# --- décor
	if not bld.is_empty():
		var road := [[-200.0, (ymin + ymax) / 2.0], [200.0, (ymin + ymax) / 2.0]]
		Buildings.build(root, bld, true, [{"pts": road}])
	Vegetation.build(root, trees, true)
	_lamps(lamps)


func _lamps(items: Array) -> void:
	if items.is_empty():
		return
	var parts := Props.lamp_meshes()
	var metal := Props.mat(Color(0.24, 0.25, 0.27), 0.5, 0.5)
	var glass := Props.mat(Color(0.85, 0.85, 0.8), 0.3)
	glass.emission_enabled = true
	glass.emission = Color(1.0, 0.85, 0.6)
	glass.emission_energy_multiplier = lerpf(0.0, 6.0, night)
	for part in [[parts[0], metal], [parts[1], glass]]:
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = part[0]
		mm.instance_count = items.size()
		for i in items.size():
			var l: Array = items[i]
			mm.set_instance_transform(i, Transform3D(Basis(Vector3.UP, float(l[2])), v3(l[0], l[1], 0.15)))
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		mmi.material_override = part[1]
		root.add_child(mmi)
	if night > 0.3:
		var hc: Vector3 = parts[2]
		for l in items:
			var o := OmniLight3D.new()
			o.position = Transform3D(Basis(Vector3.UP, float(l[2])), v3(l[0], l[1], 0.15)) * (hc + Vector3(0, -0.4, 0))
			o.light_color = Color(1.0, 0.82, 0.6)
			o.light_energy = 4.0 * night
			o.omni_range = 22.0
			o.omni_attenuation = 0.9
			o.shadow_enabled = false
			root.add_child(o)
