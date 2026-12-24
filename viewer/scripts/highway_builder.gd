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
var axes: Array = []                     # par sens : [[x, y, cap], ...], bord droit de la voie de droite, dans le sens de la marche
var segs: Array = [[], []]               # par sens : voies auxiliaires [début, fin, 0 entrée ou 1 sortie, nom]
var s0 := 0.0
var step := 5.0
var n := 2
var shoulder := 2.75
var night := 0.0
var wb := WorldBuilder.new()
var facing: Array = []                   # circulation de décor : {node, s, y, v, dir}


func at(s: float, y: float, dir := 0) -> Vector2:
	var ax: Array = axes[dir]
	var u := clampf((s - s0) / step, 0.0, ax.size() - 1.001)
	var i := int(u)
	var w := u - i
	var a: Array = ax[i]
	var b: Array = ax[i + 1]
	var h := lerpf(a[2], b[2], w)
	return Vector2(lerpf(a[0], b[0], w) - sin(h) * y, lerpf(a[1], b[1], w) + cos(h) * y)


func heading(s: float, dir := 0) -> float:
	var ax: Array = axes[dir]
	var u := clampf((s - s0) / step, 0.0, ax.size() - 1.001)
	return lerpf(ax[int(u)][2], ax[int(u) + 1][2], u - int(u))


func last_s(dir := 0) -> float:
	return s0 + step * (axes[dir].size() - 1)


## Largeur de la voie auxiliaire à l'abscisse s (accélération ou décélération), biseaux compris.
func aux(s: float, dir := 0) -> float:
	var w := 0.0
	for q in segs[dir]:
		if int(q[2]) == 0 and s > float(q[0]) - 40.0 and s < float(q[1]) + TAPER:
			w = maxf(w, clampf((float(q[1]) + TAPER - s) / TAPER, 0.0, 1.0))
		elif int(q[2]) == 1 and s > float(q[0]) - TAPER and s < float(q[1]) + 25.0:
			w = maxf(w, clampf((s - float(q[0]) + TAPER) / TAPER, 0.0, 1.0))
	return LANE * w


## Autoroute seule : l'autre sens est déduit du nôtre, les bretelles sont dessinées ici.
func build(map: Dictionary, night_f := 0.0) -> Node3D:
	var hw: Dictionary = map["highway"]
	_common(hw, night_f)
	axes = [hw["axis"]]
	var back: Array = []
	for i in range(axes[0].size() - 1, -1, -1):
		var p := at(s0 + i * step, 2 * n * LANE + MEDIAN)
		back.append([p.x, p.y, float(axes[0][i][2]) + PI])
	axes.append(back)
	var name: String = TOWNS[hash(roundi(float(hw["exit"][0]) * 10.0)) % TOWNS.size()]
	segs = [[[0.0, hw["entry"], 0, ""], [hw["exit"][0], hw["exit"][1], 1, name]], []]
	wb._ground(map, false)
	(root.get_child(0) as Node3D).position.y = -0.09
	_everything(int(hw["limit"]))
	var ramps: Array = []
	for q in [[-265.0, 0.0, 0.0], [hw["exit"][1], float(hw["exit"][1]) + 265.0, hw["exit"][1]]]:
		var line: Array = []
		for k in 54:
			var s := lerpf(q[0], q[1], k / 53.0)
			var p := at(s, 0.0 - pow(absf(s - float(q[2])), 2.0) / 900.0)
			line.append([p.x, p.y])
		ramps.append(line)
	_ramps(ramps)
	_overpasses(float(hw["entry"]), float(hw["exit"][0]))
	Buildings.build(root, map["decor"]["buildings"], false, [])
	Vegetation.build(root, map["decor"]["trees"], false)
	_make_traffic([1])
	return root


## Dans une région : les deux sens, tous les échangeurs, et les bretelles du réseau routier.
func build_in(map: Dictionary, night_f: float, ramps: Array) -> Node3D:
	var hw: Dictionary = map["highway"]
	_common(hw, night_f)
	axes = hw["axes"]
	for dir in 2:
		for q in hw["aux"][dir]:
			var name := ""
			for hub in hw["hubs"]:
				if absf(float(hub["s"][dir]) - float(q[1])) < 1.0:
					name = hub["name"]
			segs[dir].append([q[0], q[1], q[2], name])
	_everything(int(hw["limit"]))
	_ramps(ramps)
	_make_traffic([0, 1])
	return root


func _common(hw: Dictionary, night_f: float) -> void:
	root = Node3D.new()
	root.name = "World"
	wb.root = root
	night = night_f
	s0 = hw["s0"]
	step = hw["step"]
	n = int(hw["lanes"])
	shoulder = hw["shoulder"]


func _everything(limit: int) -> void:
	_pavement()
	_markings()
	_rails()
	_signs(limit)


# ---------------------------------------------------------------------------------------------
# chaussée

## Bande entre yr(s) et yl(s), de s = a à b. u0 : décalage latéral pour l'usure du bitume (999 : aucune).
func _strip(st: SurfaceTool, dir: int, a: float, b: float, yr: Callable, yl: Callable, h: float, u0 := 999.0, ds := 10.0) -> void:
	var k := maxi(int(ceil((b - a) / ds)), 1)
	var prev: Array = []
	for i in k + 1:
		var s := lerpf(a, b, float(i) / k)
		var r: float = yr.call(s)
		var l: float = yl.call(s)
		var row := [[WorldBuilder.v2(at(s, l, dir), h), Vector2(u0 + l - r if u0 < 500.0 else 999.0, s)], [WorldBuilder.v2(at(s, r, dir), h), Vector2(u0, s)]]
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
	var road := _tool()
	var side := _tool()                                      # bandes d'arrêt d'urgence et de rive : bitume plus clair
	for dir in 2:
		var a := s0
		var b := last_s(dir)
		for i in n:
			_strip(road, dir, a, b, _const(i * LANE), _const((i + 1) * LANE), 0.0, 0.0)
		for q in segs[dir]:
			_strip(road, dir, float(q[0]) - 45.0, float(q[1]) + TAPER, func(s): return -aux(s, dir), _const(0.0), 0.0, 0.0, 5.0)
		_strip(side, dir, a, b, func(s): return -aux(s, dir) - shoulder, func(s): return -aux(s, dir), 0.0, 999.0, 5.0)
		_strip(side, dir, a, b, _const(n * LANE), _const(n * LANE + 1.0), 0.0)
	wb._add_mesh(road, wb._shader_mat("res://shaders/road.gdshader"), false, "Autoroute")
	var sm := wb._shader_mat("res://shaders/road.gdshader")
	sm.set_shader_parameter("base_color", Color(0.245, 0.245, 0.255))
	wb._add_mesh(side, sm, false, "Bandes")
	var mid := _tool()                                       # terre-plein central
	_strip(mid, 0, s0, last_s(), _const(n * LANE + 1.0), _const(n * LANE + MEDIAN - 1.0), 0.02)
	wb._add_mesh(mid, wb._flat_mat(Color(0.42, 0.41, 0.37)), false, "Terre-plein")


## Bretelles : polylignes dont la voie est à droite de l'axe (1,75 m), comme sur les routes du réseau.
func _ramps(lines: Array) -> void:
	if lines.is_empty():
		return
	var side := _tool()
	var road := _tool()
	var paint := _tool()
	for pts in lines:
		wb._ribbon(side, pts, 3.1, 0.004, -1.9)
		wb._ribbon(road, pts, 2.0, 0.008, -1.75)
		wb._ribbon(paint, pts, 0.09, 0.022, 0.2)
		wb._ribbon(paint, pts, 0.09, 0.022, -3.7)
	var sm := wb._shader_mat("res://shaders/road.gdshader")
	sm.set_shader_parameter("base_color", Color(0.245, 0.245, 0.255))
	wb._add_mesh(side, sm, false, "Bretelles, bords")
	wb._add_mesh(road, wb._shader_mat("res://shaders/road.gdshader"), false, "Bretelles")
	wb._add_mesh(paint, wb._flat_mat(Color(0.9, 0.9, 0.88), 0.7), false, "Bretelles, marquage")


func _dashes(st: SurfaceTool, dir: int, a: float, b: float, y: Callable, w: float, on: float, off: float) -> void:
	var s := a
	while s < b:
		var e := minf(s + on, b)
		_strip(st, dir, s, e, func(q): return y.call(q) - w / 2.0, func(q): return y.call(q) + w / 2.0, 0.018, 999.0, 13.0)
		s += on + off


func _markings() -> void:
	var st := _tool()
	for dir in 2:
		var a := s0
		var b := last_s(dir)
		for i in range(1, n):
			_dashes(st, dir, a, b, _const(i * LANE), 0.18, 3.0, 10.0)
		_strip(st, dir, a, b, _const(n * LANE + 0.01), _const(n * LANE + 0.23), 0.018)          # rive de gauche, continue
		var from := a                                        # rive de droite : tirets de 39 m, sauf le long des voies auxiliaires
		var list: Array = segs[dir].duplicate()
		list.sort_custom(func(p, q): return float(p[0]) < float(q[0]))
		for q in list:
			var lo := float(q[0]) - (45.0 if int(q[2]) == 0 else TAPER)
			var hi := float(q[1]) + (TAPER if int(q[2]) == 0 else 25.0)
			if lo > from:
				_dashes(st, dir, from, lo, _const(-0.16), 0.3, 39.0, 13.0)
			from = maxf(from, hi)
			var p0 := float(q[0]) - (10.0 if int(q[2]) == 0 else TAPER * 0.6)
			var p1 := float(q[1]) + (TAPER * 0.6 if int(q[2]) == 0 else 0.0)
			_dashes(st, dir, p0, p1, _const(-0.1), 0.45, 3.0, 3.5)
			_strip(st, dir, p0, p1, func(s): return -aux(s, dir) - 0.24, func(s): return -aux(s, dir) - 0.02, 0.018, 999.0, 5.0)
		_dashes(st, dir, from, b, _const(-0.16), 0.3, 39.0, 13.0)
	wb._add_mesh(st, wb._flat_mat(Color(0.9, 0.9, 0.88), 0.7), false, "Marquage")


# ---------------------------------------------------------------------------------------------
# glissières, délinéateurs

func _rail(st: SurfaceTool, dir: int, posts: Array, a: float, b: float, y: Callable, face: float) -> void:
	var prof := [[0.0, 0.43], [0.07, 0.5], [0.0, 0.59], [0.07, 0.68], [0.0, 0.75]]
	var k := maxi(int((b - a) / 10.0), 1)
	for i in k:
		var p := lerpf(a, b, float(i) / k)
		var q := lerpf(a, b, float(i + 1) / k)
		for j in prof.size() - 1:
			var A := WorldBuilder.v2(at(p, y.call(p) + face * prof[j][0], dir), prof[j][1])
			var B := WorldBuilder.v2(at(q, y.call(q) + face * prof[j][0], dir), prof[j][1])
			var C := WorldBuilder.v2(at(q, y.call(q) + face * prof[j + 1][0], dir), prof[j + 1][1])
			var D := WorldBuilder.v2(at(p, y.call(p) + face * prof[j + 1][0], dir), prof[j + 1][1])
			var nn := (B - A).cross(D - A).normalized()
			var out := WorldBuilder.v2(at(p, y.call(p) + face, dir), 0.0) - WorldBuilder.v2(at(p, y.call(p), dir), 0.0)
			if nn.dot(out) < 0.0:
				nn = -nn
			wb._tri(st, [A], [B], [C], nn)
			wb._tri(st, [A], [C], [D], nn)
	var s := a
	while s < b:
		posts.append(Transform3D(Basis(Vector3.UP, heading(s, dir)), WorldBuilder.v2(at(s, y.call(s) - face * 0.08, dir), 0.35)))
		s += 4.0


func _rails() -> void:
	var st := _tool()
	var posts: Array = []
	var marks: Array = []                                    # délinéateurs blancs tous les 50 m
	for dir in 2:
		var a := s0
		var b := last_s(dir)
		_rail(st, dir, posts, a, b, _const(n * LANE + 1.5), -1.0)
		var edge := func(s): return -aux(s, dir) - shoulder - 0.7
		var gaps: Array = []                                 # la glissière s'ouvre là où passe une bretelle
		for q in segs[dir]:
			gaps.append([float(q[0]) - 140.0, float(q[0]) + 15.0] if int(q[2]) == 0 else [float(q[1]) - 5.0, float(q[1]) + 135.0])
		gaps.sort_custom(func(p, q): return p[0] < q[0])
		var from := a
		for g in gaps:
			if g[0] > from + 5.0:
				_rail(st, dir, posts, from, g[0], edge, 1.0)
			from = maxf(from, g[1])
		_rail(st, dir, posts, from, b, edge, 1.0)
		var s := a
		while s < b:
			marks.append(Transform3D(Basis(Vector3.UP, heading(s, dir)), WorldBuilder.v2(at(s, -aux(s, dir) - shoulder - 1.1, dir), 0.55)))
			s += 50.0
	var m := wb._flat_mat(Color(0.63, 0.65, 0.67), 0.42)
	m.metallic = 0.55
	wb._add_mesh(st, m, true, "Glissières")
	var post := BoxMesh.new()
	post.size = Vector3(0.1, 0.7, 0.06)
	wb._multimesh(post, posts, Props.mat(Color(0.5, 0.52, 0.54), 0.5, 0.5), false)
	var stake := BoxMesh.new()
	stake.size = Vector3(0.05, 1.1, 0.12)
	wb._multimesh(stake, marks, Props.mat(Color(0.93, 0.93, 0.9), 0.6), false)


# ---------------------------------------------------------------------------------------------
# panneaux et ponts

func _panel(dir: int, s: float, y: float, size: Vector2, height: float, text: String, col := Color(0.03, 0.2, 0.52), px := 0.0052, poles := true) -> void:
	var node := Node3D.new()
	node.position = WorldBuilder.v2(at(s, y, dir), 0.0)
	node.rotation.y = heading(s, dir) + PI                        # face aux voitures qui arrivent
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
	for dir in 2:
		var list: Array = segs[dir].duplicate()
		list.sort_custom(func(p, q): return float(p[0]) < float(q[0]))
		var last := s0
		for q in list:
			if int(q[2]) == 0:
				var sg := Props.make_speed_sign(limit)
				sg.scale = Vector3(1.5, 1.5, 1.5)
				sg.position = WorldBuilder.v2(at(float(q[1]) + 130.0, -shoulder - 1.6, dir), 0.0)
				sg.rotation.y = heading(float(q[1]) + 130.0, dir) + PI
				root.add_child(sg)
				last = float(q[1]) + 200.0
				continue
			var ex: float = q[0]
			var h := hash(roundi(ex * 10.0) + dir)
			var num := 4 + (h >> 12) % 40
			var town: String = q[3]
			for d in [1000.0, 500.0]:
				if ex - d > last:
					_panel(dir, ex - d, -shoulder - 3.4, Vector2(4.4, 2.5), 3.1, "Sortie %d\n%s\n%d m" % [num, town, int(d)])
			_panel(dir, float(q[1]) + 12.0, -1.6, Vector2(2.6, 1.3), 1.9, "Sortie ↗")
			var sp := ex - 250.0                              # portique au-dessus des voies, 250 m avant la sortie
			if sp > last:
				_gantry(dir, sp, town, num, CITIES[(h >> 6) % CITIES.size()])


func _gantry(dir: int, sp: float, town: String, num: int, city: String) -> void:
	var metal := Props._cached_mat("pole", Color(0.55, 0.57, 0.6), 0.5, 0.5)
	var w := n * LANE + shoulder + 2.4
	var node := Node3D.new()
	node.position = WorldBuilder.v2(at(sp, n * LANE + 0.75 - w / 2.0, dir), 0.0)
	node.rotation.y = heading(sp, dir)
	for z in [-w / 2.0, w / 2.0]:
		node.add_child(Props.box(Vector3(0.35, 7.4, 0.35), Vector3(0.3, 3.7, z), metal))
	node.add_child(Props.box(Vector3(0.45, 0.55, w), Vector3(0.3, 7.2, 0), metal))
	root.add_child(node)
	_panel(dir, sp, LANE * (n - 1), Vector2(4.6, 2.0), 7.2, "%s\n↑" % city, Color(0.03, 0.2, 0.52), 0.0058, false)
	_panel(dir, sp, -LANE * 0.45, Vector2(4.4, 2.0), 7.2, "%s  %d\n↗" % [town, num], Color(0.03, 0.2, 0.52), 0.0052, false)


## Pont qui enjambe l'autoroute, avec ses remblais.
func _overpasses(entry: float, exit_a: float) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(roundi(exit_a))
	var concrete := Props._cached_mat("concrete", Color(0.66, 0.65, 0.62), 0.9)
	var grass := wb._flat_mat(Color(0.33, 0.42, 0.22))
	var road := wb._flat_mat(Color(0.2, 0.2, 0.215))
	var wide := 2 * n * LANE + MEDIAN + 2 * shoulder + 8.0
	var mid_y := n * LANE + MEDIAN / 2.0
	var s := entry + rng.randf_range(500.0, 900.0)
	while s < exit_a - 420.0:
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

func _make_traffic(dirs: Array) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 77 + axes[0].size()
	var paints := [Color(0.85, 0.86, 0.88), Color(0.12, 0.13, 0.15), Color(0.5, 0.53, 0.57), Color(0.15, 0.27, 0.5), Color(0.6, 0.12, 0.12), Color(0.9, 0.9, 0.86)]
	for dir in dirs:
		var total := last_s(dir) - s0
		for lane in n:
			var v: float = [24.5, 33.0, 38.0][lane]
			var s := rng.randf_range(0.0, 60.0)
			while s < total - 40.0:
				var truck := lane == 0 and rng.randf() < 0.6
				var node := TruckFactory.make(rng.randi()) if truck else CarFactory.make_car(paints[rng.randi() % paints.size()], -1, rng.randi() % 1000)
				node.visible = false
				root.add_child(node)
				facing.append({"node": node, "s": s, "y": (lane + 0.5) * LANE, "v": v, "total": total, "dir": dir})
				s += rng.randf_range(90.0, 300.0) + (30.0 if truck else 0.0)


## Fait avancer la circulation de décor. mine : sens où roule notre voiture (sa circulation est simulée, pas décorative), ou -1.
func update(t: float, ego: Vector2, mine: int) -> void:
	for c in facing:
		var node: Node3D = c["node"]
		var dir: int = c["dir"]
		if dir == mine:
			node.visible = false
			continue
		var s: float = s0 + fposmod(float(c["s"]) + float(c["v"]) * t, c["total"])
		var p := at(s, c["y"], dir)
		node.visible = p.distance_squared_to(ego) < 640000.0
		if node.visible:
			node.position = WorldBuilder.v2(p, 0.0)
			node.rotation.y = heading(s, dir)
			CarFactory.spin_wheels(node, float(c["v"]) * t / float(node.get_meta("wheel_radius")))
