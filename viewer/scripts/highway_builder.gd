extends RefCounted
## Autoroute : deux chaussées séparées, bande d'arrêt d'urgence, voies d'accélération et de décélération, bretelles, marquage,
## glissières, panneaux de sortie, ponts, et la circulation d'en face (décor). La forme vient de `map.highway` : l'axe est le
## bord droit de notre voie de droite, tous les `step` mètres ; un point de la route s'écrit (s, y), y vers la gauche.

const WorldBuilder = preload("res://scripts/world_builder.gd")
const Props = preload("res://scripts/props.gd")
const CarFactory = preload("res://scripts/car_factory.gd")
const TruckFactory = preload("res://scripts/truck_factory.gd")
const Vegetation = preload("res://scripts/vegetation.gd")
const Buildings = preload("res://scripts/buildings.gd")

const LANE := 3.5
const MEDIAN := 4.4                      # entre nos voies de gauche et celles d'en face
const TAPER := 45.0                      # biseau des voies auxiliaires
const TOWNS := ["Bellerive", "Saint-Aubin", "Montclar", "Rochebrune", "Les Essarts", "Vauxelles", "Pontarnaud", "Chantemerle", "Lormont-le-Vieux", "Fontenoy"]
const CITIES := ["LYON", "BORDEAUX", "TOULOUSE", "NANTES", "LIMOGES", "ANGOULÊME", "POITIERS"]

var root: Node3D
var axis: Array
var s0 := 0.0
var step := 5.0
var n := 2
var shoulder := 2.75
var entry := 0.0
var exit_a := 1e9
var exit_b := 1e9
var night := 0.0
var wb := WorldBuilder.new()
var facing: Array = []                   # voitures d'en face : {node, s, y, v}


func at(s: float, y: float) -> Vector2:
	var u := clampf((s - s0) / step, 0.0, axis.size() - 1.001)
	var i := int(u)
	var w := u - i
	var a: Array = axis[i]
	var b: Array = axis[i + 1]
	var h := lerpf(a[2], b[2], w)
	return Vector2(lerpf(a[0], b[0], w) - sin(h) * y, lerpf(a[1], b[1], w) + cos(h) * y)


func heading(s: float) -> float:
	var u := clampf((s - s0) / step, 0.0, axis.size() - 1.001)
	return lerpf(axis[int(u)][2], axis[int(u) + 1][2], u - int(u))


func last_s() -> float:
	return s0 + step * (axis.size() - 1)


## Largeur de la voie auxiliaire à l'abscisse s (accélération, puis décélération), biseaux compris.
func aux(s: float) -> float:
	if s < entry + TAPER and s > -40.0:
		return LANE * clampf((entry + TAPER - s) / TAPER, 0.0, 1.0)
	if s > exit_a - TAPER and s < exit_b + 25.0:
		return LANE * clampf((s - exit_a + TAPER) / TAPER, 0.0, 1.0)
	return 0.0


## Axe des bretelles (y à l'abscisse s), hors de la chaussée.
func ramp_y(s: float) -> float:
	return -LANE / 2.0 - pow(maxf(maxf(-s, 0.0), s - exit_b if s > exit_b else 0.0), 2.0) / 900.0


func build(map: Dictionary, night_f := 0.0) -> Node3D:
	root = Node3D.new()
	root.name = "World"
	wb.root = root
	night = night_f
	var hw: Dictionary = map["highway"]
	axis = hw["axis"]
	s0 = hw["s0"]
	step = hw["step"]
	n = int(hw["lanes"])
	shoulder = hw["shoulder"]
	entry = hw["entry"]
	exit_a = hw["exit"][0]
	exit_b = hw["exit"][1]
	wb._ground(map, false)
	(root.get_child(0) as Node3D).position.y = -0.09
	_pavement()
	_markings()
	_rails()
	_signs(int(hw["limit"]))
	_bridges()
	Buildings.build(root, map["decor"]["buildings"], false, [])
	Vegetation.build(root, map["decor"]["trees"], false)
	_make_facing()
	return root


# ---------------------------------------------------------------------------------------------
# chaussée

## Bande entre yr(s) et yl(s), de s = a à b. u0 : décalage latéral pour l'usure du bitume (999 : aucune).
func _strip(st: SurfaceTool, a: float, b: float, yr: Callable, yl: Callable, h: float, u0 := 999.0, ds := 10.0) -> void:
	var k := maxi(int(ceil((b - a) / ds)), 1)
	var prev: Array = []
	for i in k + 1:
		var s := lerpf(a, b, float(i) / k)
		var r: float = yr.call(s)
		var l: float = yl.call(s)
		var row := [[WorldBuilder.v2(at(s, l), h), Vector2(u0 + l - r if u0 < 500.0 else 999.0, s)], [WorldBuilder.v2(at(s, r), h), Vector2(u0, s)]]
		if i > 0 and (l - r > 0.01 or absf(prev[0][0].distance_to(prev[1][0])) > 0.01):
			wb._tri(st, prev[0], row[0], row[1])
			wb._tri(st, prev[0], row[1], prev[1])
		prev = row


func _const(v: float) -> Callable:
	return func(_s): return v


func _tool() -> SurfaceTool:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	return st


func _pavement() -> void:
	var a := s0
	var b := last_s()
	var road := _tool()
	for i in n:
		_strip(road, a, b, _const(i * LANE), _const((i + 1) * LANE), 0.0, 0.0)
		_strip(road, a, b, _const(n * LANE + MEDIAN + i * LANE), _const(n * LANE + MEDIAN + (i + 1) * LANE), 0.0, 0.0)
	_strip(road, -45.0, entry + TAPER, func(s): return -aux(s), _const(0.0), 0.0, 0.0, 5.0)
	_strip(road, exit_a - TAPER, exit_b + 25.0, func(s): return -aux(s), _const(0.0), 0.0, 0.0, 5.0)
	for seg in [[-265.0, 0.0], [exit_b, exit_b + 265.0]]:
		_strip(road, seg[0], seg[1], func(s): return ramp_y(s) - 2.0, func(s): return ramp_y(s) + 2.0, 0.006, 0.0, 5.0)
	wb._add_mesh(road, wb._shader_mat("res://shaders/road.gdshader"), false, "Autoroute")
	var side := _tool()                                      # bandes d'arrêt d'urgence et de rive : bitume plus clair
	_strip(side, a, b, func(s): return -aux(s) - shoulder, func(s): return -aux(s), 0.0, 999.0, 5.0)
	_strip(side, a, b, _const(n * LANE), _const(n * LANE + 1.0), 0.0)
	_strip(side, a, b, _const(n * LANE + MEDIAN - 1.0), _const(n * LANE + MEDIAN), 0.0)
	_strip(side, a, b, _const(2 * n * LANE + MEDIAN), _const(2 * n * LANE + MEDIAN + shoulder), 0.0)
	for seg in [[-265.0, -35.0], [exit_b + 30.0, exit_b + 265.0]]:
		_strip(side, seg[0], seg[1], func(s): return ramp_y(s) - 3.6, func(s): return ramp_y(s) + 2.9, 0.003, 999.0, 5.0)
	var sm := wb._shader_mat("res://shaders/road.gdshader")
	sm.set_shader_parameter("base_color", Color(0.245, 0.245, 0.255))
	wb._add_mesh(side, sm, false, "Bandes")
	var mid := _tool()                                       # terre-plein central
	_strip(mid, a, b, _const(n * LANE + 1.0), _const(n * LANE + MEDIAN - 1.0), 0.02)
	wb._add_mesh(mid, wb._flat_mat(Color(0.42, 0.41, 0.37)), false, "Terre-plein")


func _dashes(st: SurfaceTool, a: float, b: float, y: Callable, w: float, on: float, off: float) -> void:
	var s := a
	while s < b:
		var e := minf(s + on, b)
		_strip(st, s, e, func(q): return y.call(q) - w / 2.0, func(q): return y.call(q) + w / 2.0, 0.018, 999.0, 13.0)
		s += on + off


func _markings() -> void:
	var st := _tool()
	var a := s0
	var b := last_s()
	var opp := n * LANE + MEDIAN
	for i in range(1, n):
		_dashes(st, a, b, _const(i * LANE), 0.18, 3.0, 10.0)
		_dashes(st, a, b, _const(opp + i * LANE), 0.18, 3.0, 10.0)
	for q in [n * LANE + 0.12, opp - 0.12]:                  # rives de gauche, continues
		_strip(st, a, b, _const(q - 0.11), _const(q + 0.11), 0.018)
	for seg in [[a, -45.0], [entry + TAPER, exit_a - TAPER], [exit_b + 25.0, b]]:      # rive de droite : tirets de 39 m
		_dashes(st, seg[0], seg[1], _const(-0.16), 0.3, 39.0, 13.0)
	_dashes(st, a, b, _const(opp + n * LANE + 0.16), 0.3, 39.0, 13.0)
	for seg in [[-10.0, entry + TAPER * 0.6], [exit_a - TAPER * 0.6, exit_b]]:         # le long des voies d'insertion et de sortie
		_dashes(st, seg[0], seg[1], _const(-0.1), 0.45, 3.0, 3.5)
		_strip(st, seg[0], seg[1], func(s): return -aux(s) - 0.24, func(s): return -aux(s) - 0.02, 0.018, 999.0, 5.0)
	for seg in [[-265.0, -20.0], [exit_b + 5.0, exit_b + 265.0]]:
		for e in [-2.0, 2.0]:
			_strip(st, seg[0], seg[1], func(s): return ramp_y(s) + e - 0.1, func(s): return ramp_y(s) + e + 0.1, 0.02, 999.0, 5.0)
	var m := wb._flat_mat(Color(0.9, 0.9, 0.88), 0.7)
	wb._add_mesh(st, m, false, "Marquage")


# ---------------------------------------------------------------------------------------------
# glissières, délinéateurs

func _rail(st: SurfaceTool, posts: Array, a: float, b: float, y: Callable, face: float) -> void:
	var prof := [[0.0, 0.43], [0.07, 0.5], [0.0, 0.59], [0.07, 0.68], [0.0, 0.75]]
	var k := maxi(int((b - a) / 10.0), 1)
	for i in k:
		var p := lerpf(a, b, float(i) / k)
		var q := lerpf(a, b, float(i + 1) / k)
		for j in prof.size() - 1:
			var A := WorldBuilder.v2(at(p, y.call(p) + face * prof[j][0]), prof[j][1])
			var B := WorldBuilder.v2(at(q, y.call(q) + face * prof[j][0]), prof[j][1])
			var C := WorldBuilder.v2(at(q, y.call(q) + face * prof[j + 1][0]), prof[j + 1][1])
			var D := WorldBuilder.v2(at(p, y.call(p) + face * prof[j + 1][0]), prof[j + 1][1])
			var nn := (B - A).cross(D - A).normalized()
			var out := WorldBuilder.v2(at(p, y.call(p) + face), 0.0) - WorldBuilder.v2(at(p, y.call(p)), 0.0)
			if nn.dot(out) < 0.0:
				nn = -nn
			wb._tri(st, [A], [B], [C], nn)
			wb._tri(st, [A], [C], [D], nn)
	var s := a
	while s < b:
		posts.append(Transform3D(Basis(Vector3.UP, heading(s)), WorldBuilder.v2(at(s, y.call(s) - face * 0.08), 0.35)))
		s += 4.0


func _rails() -> void:
	var st := _tool()
	var posts: Array = []
	var a := s0
	var b := last_s()
	_rail(st, posts, a, b, _const(n * LANE + 1.5), -1.0)
	_rail(st, posts, a, b, _const(n * LANE + MEDIAN - 1.5), 1.0)
	var edge := func(s): return -aux(s) - shoulder - 0.7
	for seg in [[a, -130.0], [15.0, exit_b - 5.0], [exit_b + 125.0, b]]:
		_rail(st, posts, seg[0], seg[1], edge, 1.0)
	_rail(st, posts, a, b, _const(2 * n * LANE + MEDIAN + shoulder + 0.7), -1.0)
	var m := wb._flat_mat(Color(0.63, 0.65, 0.67), 0.42)
	m.metallic = 0.55
	wb._add_mesh(st, m, true, "Glissières")
	var post := BoxMesh.new()
	post.size = Vector3(0.1, 0.7, 0.06)
	wb._multimesh(post, posts, Props.mat(Color(0.5, 0.52, 0.54), 0.5, 0.5), false)
	var marks: Array = []                                    # délinéateurs blancs tous les 50 m
	var s := a
	while s < b:
		for y in [-aux(s) - shoulder - 1.1, 2 * n * LANE + MEDIAN + shoulder + 1.1]:
			marks.append(Transform3D(Basis(Vector3.UP, heading(s)), WorldBuilder.v2(at(s, y), 0.55)))
		s += 50.0
	var stake := BoxMesh.new()
	stake.size = Vector3(0.05, 1.1, 0.12)
	wb._multimesh(stake, marks, Props.mat(Color(0.93, 0.93, 0.9), 0.6), false)


# ---------------------------------------------------------------------------------------------
# panneaux et ponts

func _panel(s: float, y: float, size: Vector2, height: float, text: String, col := Color(0.03, 0.2, 0.52), px := 0.0052, poles := true) -> void:
	var node := Node3D.new()
	node.position = WorldBuilder.v2(at(s, y), 0.0)
	node.rotation.y = heading(s) + PI                        # face aux voitures qui arrivent
	var metal := Props._cached_mat("pole", Color(0.55, 0.57, 0.6), 0.5, 0.5)
	node.add_child(Props.box(Vector3(0.05, size.y + 0.12, size.x + 0.12), Vector3(-0.03, height, 0), Props._cached_mat("sign_edge", Color(0.95, 0.95, 0.95), 0.5)))
	node.add_child(Props.box(Vector3(0.05, size.y, size.x), Vector3(0.0, height, 0), Props._cached_mat("sign_%s" % col.to_html(), col, 0.5)))
	if poles:
		for z in [-size.x * 0.32, size.x * 0.32]:
			node.add_child(Props.cylinder(0.06, 0.06, height + size.y / 2.0, Vector3(-0.1, (height + size.y / 2.0) / 2.0, z), metal, 8))
	var lbl := Label3D.new()
	lbl.text = text
	lbl.font_size = 128
	lbl.pixel_size = px
	lbl.outline_size = 0
	lbl.line_spacing = -12.0
	lbl.modulate = Color(1, 1, 1)
	lbl.double_sided = false
	lbl.position = Vector3(0.035, height, 0)
	lbl.rotation.y = PI / 2
	node.add_child(lbl)
	root.add_child(node)


func _signs(limit: int) -> void:
	var h := hash(roundi(exit_a * 10.0))
	var town: String = TOWNS[h % TOWNS.size()]
	var city: String = CITIES[(h >> 6) % CITIES.size()]
	var num := 4 + (h >> 12) % 40
	for s in [entry + 130.0, entry + 1500.0]:
		if s < exit_a - 700.0:
			var sg := Props.make_speed_sign(limit)
			sg.scale = Vector3(1.5, 1.5, 1.5)
			sg.position = WorldBuilder.v2(at(s, -shoulder - 1.6), 0.0)
			sg.rotation.y = heading(s) + PI
			root.add_child(sg)
	for d in [1000.0, 500.0]:
		if exit_a - d > entry + 200.0:
			_panel(exit_a - d, -shoulder - 3.4, Vector2(4.4, 2.5), 3.1, "Sortie %d\n%s\n%d m" % [num, town, int(d)])
	_panel(exit_b + 12.0, -1.6, Vector2(2.6, 1.3), 1.9, "Sortie ↗")
	# portique au-dessus des voies, 250 m avant la sortie
	var sp := exit_a - 250.0
	if sp > entry + 250.0:
		var metal := Props._cached_mat("pole", Color(0.55, 0.57, 0.6), 0.5, 0.5)
		var w := n * LANE + shoulder + 2.4
		var node := Node3D.new()
		node.position = WorldBuilder.v2(at(sp, n * LANE + 0.75 - w / 2.0), 0.0)
		node.rotation.y = heading(sp)
		for z in [-w / 2.0, w / 2.0]:
			node.add_child(Props.box(Vector3(0.35, 7.4, 0.35), Vector3(0.3, 3.7, z), metal))
		node.add_child(Props.box(Vector3(0.45, 0.55, w), Vector3(0.3, 7.2, 0), metal))
		root.add_child(node)
		_panel(sp, LANE * (n - 1), Vector2(4.6, 2.0), 7.2, "%s\n↑" % city, Color(0.03, 0.2, 0.52), 0.0058, false)
		_panel(sp, -LANE * 0.45, Vector2(4.4, 2.0), 7.2, "%s  %d\n↗" % [town, num], Color(0.03, 0.2, 0.52), 0.0052, false)


## Pont qui enjambe l'autoroute, avec ses remblais.
func _bridges() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(roundi(exit_a))
	var concrete := Props._cached_mat("concrete", Color(0.66, 0.65, 0.62), 0.9)
	var grass := wb._flat_mat(Color(0.33, 0.42, 0.22))
	var road := wb._flat_mat(Color(0.2, 0.2, 0.215))
	var wide := 2 * n * LANE + MEDIAN + 2 * shoulder + 8.0
	var mid_y := n * LANE + MEDIAN / 2.0
	var s := entry + rng.randf_range(500.0, 900.0)
	while s < exit_a - 420.0 or s < exit_a - 420.0:
		var node := Node3D.new()
		node.position = WorldBuilder.v2(at(s, mid_y), 0.0)
		node.rotation.y = heading(s) + rng.randf_range(-0.12, 0.12)
		node.add_child(Props.box(Vector3(8.6, 1.0, wide + 5.0), Vector3(0, 6.1, 0), concrete))
		for x in [-4.1, 4.1]:
			node.add_child(Props.box(Vector3(0.3, 0.95, wide + 5.0), Vector3(x, 7.05, 0), concrete))
		for x in [-2.6, 0.0, 2.6]:
			node.add_child(Props.cylinder(0.42, 0.42, 5.7, Vector3(x, 2.85, 0), concrete, 12))
		var st := _tool()
		var top := _tool()
		for z in [-1.0, 1.0]:                                # remblais : du tablier au sol sur 85 m, culée en talus
			var z0: float = z * wide / 2.0
			var z1: float = z * (wide / 2.0 + 85.0)
			var toe: float = z * (wide / 2.0 - 1.0)
			var A := [Vector3(-4.3, 6.6, z0), Vector3(4.3, 6.6, z0), Vector3(4.3, 0.0, z1), Vector3(-4.3, 0.0, z1)]
			var B := [Vector3(-13.0, -0.1, z0), Vector3(13.0, -0.1, z0)]
			for tri in [[A[0], A[3], B[0]], [A[1], A[2], B[1]], [A[0], A[1], Vector3(13.0, -0.1, toe)], [A[0], Vector3(13.0, -0.1, toe), Vector3(-13.0, -0.1, toe)],
					[A[0], B[0], Vector3(-13.0, -0.1, toe)], [A[1], B[1], Vector3(13.0, -0.1, toe)]]:
				var nn: Vector3 = (tri[1] - tri[0]).cross(tri[2] - tri[0]).normalized()
				if nn.y < 0.0:
					nn = -nn
				wb._tri(st, [tri[0]], [tri[1]], [tri[2]], nn)
			wb._tri(top, [A[0] + Vector3.UP * 0.02], [A[1] + Vector3.UP * 0.02], [A[2] + Vector3.UP * 0.05])
			wb._tri(top, [A[0] + Vector3.UP * 0.02], [A[2] + Vector3.UP * 0.05], [A[3] + Vector3.UP * 0.05])
		for pair in [[st, grass], [top, road]]:
			var mi := MeshInstance3D.new()
			mi.mesh = (pair[0] as SurfaceTool).commit()
			mi.material_override = pair[1]
			node.add_child(mi)
		root.add_child(node)
		s += rng.randf_range(1100.0, 1900.0)


# ---------------------------------------------------------------------------------------------
# circulation d'en face (décor, sans interaction)

func _make_facing() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 77 + roundi(exit_a)
	var total := last_s() - s0
	var paints := [Color(0.85, 0.86, 0.88), Color(0.12, 0.13, 0.15), Color(0.5, 0.53, 0.57), Color(0.15, 0.27, 0.5), Color(0.6, 0.12, 0.12), Color(0.9, 0.9, 0.86)]
	for lane in n:                                           # 0 : leur voie de droite, la plus à gauche pour nous
		var y := 2 * n * LANE + MEDIAN - (lane + 0.5) * LANE
		var v: float = [24.5, 33.0, 38.0][lane]
		var s := rng.randf_range(0.0, 60.0)
		while s < total - 40.0:
			var truck := lane == 0 and rng.randf() < 0.6
			var node := TruckFactory.make(rng.randi()) if truck else CarFactory.make_car(paints[rng.randi() % paints.size()], -1, rng.randi() % 1000)
			root.add_child(node)
			facing.append({"node": node, "s": s, "y": y, "v": v, "total": total})
			s += rng.randf_range(70.0, 260.0) + (30.0 if truck else 0.0)


func update(t: float, ego_s: float) -> void:
	for c in facing:
		var s: float = s0 + fposmod(c["s"] - c["v"] * t, c["total"])
		var node: Node3D = c["node"]
		node.visible = absf(s - ego_s) < 700.0
		if node.visible:
			node.position = WorldBuilder.v2(at(s, c["y"]), 0.0)
			node.rotation.y = heading(s) + PI
			CarFactory.spin_wheels(node, float(c["v"]) * t / float(node.get_meta("wheel_radius")))
