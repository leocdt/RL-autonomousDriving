extends RefCounted
## Une région entière : deux villes, la campagne, les routes qui les relient et l'autoroute. Chaque zone est construite par
## `WorldBuilder` avec son propre style ; ce fichier ajoute le sol, les ponts (en relief) et les bretelles.

const WorldBuilder = preload("res://scripts/world_builder.gd")
const HighwayBuilder = preload("res://scripts/highway_builder.gd")
const Props = preload("res://scripts/props.gd")

const CITY_A := 0
const COUNTRY := 1
const CITY_B := 2
const LINK := 3
const RAMPS := 4
const BRIDGE := 5
const DECK := 6.7                        # hauteur de la chaussée au-dessus de l'autoroute (m)
const FOOT := 138.0                      # distance du milieu du pont où la route retrouve le sol

var root: Node3D
var light_nodes: Dictionary = {}
var highway: HighwayBuilder
var bridges: Array = []                  # {pts: PackedVector2Array, cum, mid, clear}
var wb := WorldBuilder.new()


func build(map: Dictionary, night := 0.0) -> Node3D:
	root = Node3D.new()
	root.name = "Region"
	wb.root = root
	wb._ground(map, false)
	(root.get_child(0) as Node3D).position.y = -0.09
	_city_ground(map)
	for z in [["a", [CITY_A], true], ["c", [COUNTRY, LINK], false], ["b", [CITY_B], true]]:
		var w := WorldBuilder.new()
		root.add_child(w.build(_zone(map, z[1], z[2], map["zones"][z[0]]), night))
		light_nodes.merge(w.light_nodes)
	var ramps: Array = []
	for r in map["roads"]:
		if int(r["zone"]) == RAMPS:
			ramps.append(r["pts"])
	highway = HighwayBuilder.new()
	root.add_child(highway.build_in(map, night, ramps))
	for b in map["highway"]["bridges"]:
		_bridge(b)
	return root


## Sous-carte d'une zone. Les routes et carrefours voisins y figurent en « fantômes » : ils donnent leur forme aux carrefours communs.
func _zone(map: Dictionary, zones: Array, city: bool, decor: Dictionary) -> Dictionary:
	var roads: Array = []
	var nodes: Array = []
	var mine := func(z): return int(z) in zones
	for nd in map["nodes"]:
		var q: Dictionary = nd.duplicate()
		if not mine.call(nd["zone"]):
			q["ghost"] = true
		nodes.append(q)
	for r in map["roads"]:
		var own: bool = mine.call(r["zone"])
		if own:
			roads.append(r)
		elif mine.call(map["nodes"][int(r["a"])]["zone"]) or mine.call(map["nodes"][int(r["b"])]["zone"]):
			var g: Dictionary = r.duplicate()
			g["ghost"] = true
			roads.append(g)
	var signals: Array = map["signals"].filter(func(s): return mine.call(map["nodes"][int(s["node"])]["zone"]))
	var walks: Array = []
	for i in map["crosswalks"].size():
		if mine.call(map["roads"][int(map["cw_road"][i])]["zone"]):
			walks.append(map["crosswalks"][i])
	return {"kind": "city" if city else "countryside", "no_ground": true, "bounds": map["bounds"], "road_half_width": map["road_half_width"],
			"lane_width": map["lane_width"], "roads": roads, "nodes": nodes, "signals": signals, "crosswalks": walks, "decor": decor}


## Sol des villes : une dalle plus minérale, aux bords arrondis, sous les immeubles.
func _city_ground(map: Dictionary) -> void:
	for zone in [CITY_A, CITY_B]:
		var lo := Vector2(1e9, 1e9)
		var hi := Vector2(-1e9, -1e9)
		for nd in map["nodes"]:
			if int(nd["zone"]) == zone:
				lo = lo.min(Vector2(nd["x"], nd["y"]))
				hi = hi.max(Vector2(nd["x"], nd["y"]))
		lo -= Vector2(34, 34)
		hi += Vector2(34, 34)
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		var c := (lo + hi) / 2.0
		var rim: Array = []
		for k in 4:
			var corner := Vector2(hi.x if k in [0, 3] else lo.x, hi.y if k < 2 else lo.y)
			var inner := corner + (c - corner).sign() * 40.0
			for j in 9:
				rim.append(inner + Vector2.from_angle(PI / 2.0 * (k + j / 8.0)) * 40.0)
		for k in rim.size():
			wb._tri(st, [WorldBuilder.v2(c, -0.035)], [WorldBuilder.v2(rim[k], -0.035)], [WorldBuilder.v2(rim[(k + 1) % rim.size()], -0.035)])
		var sm := wb._shader_mat("res://shaders/ground.gdshader")
		sm.set_shader_parameter("color_a", Color(0.36, 0.47, 0.26))
		sm.set_shader_parameter("color_b", Color(0.52, 0.51, 0.48))
		sm.set_shader_parameter("color_c", Color(0.33, 0.43, 0.24))
		sm.set_shader_parameter("patch_size", 36.0)
		sm.set_shader_parameter("rows_strength", 0.0)
		wb._add_mesh(st, sm, false, "Sol de ville")


# ---------------------------------------------------------------------------------------------
# ponts

func _profile(d: float, clear: float) -> float:
	var u := clampf((FOOT - absf(d)) / (FOOT - clear), 0.0, 1.0)
	return DECK * u * u * (3.0 - 2.0 * u)


## Hauteur de la route à cet endroit : celle du pont si on est dessus, sinon 0. À n'utiliser que pour ce qui roule sur les routes.
func z_at(p: Vector2) -> float:
	for b in bridges:
		var pts: PackedVector2Array = b["pts"]
		if p.distance_squared_to(b["centre"]) > 26000.0:
			continue
		for i in pts.size() - 1:
			var ab := pts[i + 1] - pts[i]
			var u := (p - pts[i]).dot(ab) / ab.length_squared()
			if u >= 0.0 and u < 1.0 and absf((p - pts[i]).cross(ab.normalized())) < 6.0:
				return _profile(float(b["cum"][i]) + u * ab.length() - float(b["mid"]), b["clear"])
	return 0.0


func _bridge(b: Dictionary) -> void:
	var pts := PackedVector2Array()
	var cum := PackedFloat32Array()
	var acc := 0.0
	for i in b["pts"].size():
		var p := Vector2(b["pts"][i][0], b["pts"][i][1])
		if i > 0:
			acc += p.distance_to(pts[i - 1])
		pts.append(p)
		cum.append(acc)
	var clear: float = float(b["clear"]) + 3.0
	var mid := acc / 2.0
	bridges.append({"pts": pts, "cum": cum, "mid": mid, "clear": clear, "centre": (pts[0] + pts[pts.size() - 1]) / 2.0})
	var road := SurfaceTool.new()
	var paint := SurfaceTool.new()
	var grass := SurfaceTool.new()
	var stone := SurfaceTool.new()
	for st in [road, paint, grass, stone]:
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in pts.size() - 1:
		var t := (pts[i + 1] - pts[i]).normalized()
		var nn := Vector2(-t.y, t.x)
		var d0 := cum[i] - mid
		var d1 := cum[i + 1] - mid
		var z0 := _profile(d0, clear)
		var z1 := _profile(d1, clear)
		var q := func(end: int, off: float, dz: float) -> Vector3:
			return WorldBuilder.v2((pts[i] if end == 0 else pts[i + 1]) + nn * off, (z0 if end == 0 else z1) + dz)
		var band := func(st: SurfaceTool, l: float, r: float, dz: float) -> void:
			wb._tri(st, [q.call(0, l, dz), Vector2(l, cum[i])], [q.call(1, l, dz), Vector2(l, cum[i + 1])], [q.call(1, r, dz), Vector2(r, cum[i + 1])])
			wb._tri(st, [q.call(0, l, dz), Vector2(l, cum[i])], [q.call(1, r, dz), Vector2(r, cum[i + 1])], [q.call(0, r, dz), Vector2(r, cum[i])])
		band.call(road, 4.0, -4.0, 0.022)
		if i % 3 == 0:
			band.call(paint, 0.075, -0.075, 0.036)
		for off in [3.6, -3.6]:
			band.call(paint, off + 0.075, off - 0.075, 0.036)
		var over := maxf(absf(d0), absf(d1)) < clear + 1.0          # partie suspendue : tablier et garde-corps ; ailleurs : remblai
		for side in [1.0, -1.0]:
			var out := WorldBuilder.v2(nn * side)
			if over:
				band.call(stone, side * 5.0 + 0.4, side * 5.0 - 1.1, 0.03)
				for w in [[5.4, 0.95, -1.1], [5.1, 0.95, 0.0]]:
					var A: Vector3 = q.call(0, side * w[0], w[2])
					var B: Vector3 = q.call(1, side * w[0], w[2])
					var up := Vector3.UP * (float(w[1]) - float(w[2]))
					wb._tri(stone, [A], [B], [B + up], out)
					wb._tri(stone, [A], [B + up], [A + up], out)
				var C: Vector3 = q.call(0, side * 5.4, 0.95)
				var D: Vector3 = q.call(1, side * 5.4, 0.95)
				var inw := WorldBuilder.v2(-nn * side) * 0.3
				wb._tri(stone, [C], [D], [D + inw])
				wb._tri(stone, [C], [D + inw], [C + inw])
			else:
				var a0 := WorldBuilder.v2(pts[i] + nn * side * (5.2 + 1.6 * z0), -0.08)
				var a1 := WorldBuilder.v2(pts[i + 1] + nn * side * (5.2 + 1.6 * z1), -0.08)
				band.call(grass, maxf(side * 5.2, side * 4.0), minf(side * 5.2, side * 4.0), 0.005)
				var T0: Vector3 = q.call(0, side * 5.2, 0.005)
				var T1: Vector3 = q.call(1, side * 5.2, 0.005)
				wb._tri(grass, [T0], [T1], [a1], (out * 0.35 + Vector3.UP).normalized())
				wb._tri(grass, [T0], [a1], [a0], (out * 0.35 + Vector3.UP).normalized())
		if over:                                                     # dessous du tablier
			var under := [q.call(0, 5.4, -1.1), q.call(1, 5.4, -1.1), q.call(1, -5.4, -1.1), q.call(0, -5.4, -1.1)]
			wb._tri(stone, [under[0]], [under[1]], [under[2]], Vector3.DOWN)
			wb._tri(stone, [under[0]], [under[2]], [under[3]], Vector3.DOWN)
	wb._add_mesh(road, wb._shader_mat("res://shaders/road.gdshader"), false, "Pont, chaussée")
	wb._add_mesh(paint, wb._flat_mat(Color(0.93, 0.93, 0.9), 0.6), false, "Pont, marquage")
	wb._add_mesh(grass, wb._flat_mat(Color(0.33, 0.42, 0.22)), true, "Remblais")
	wb._add_mesh(stone, wb._flat_mat(Color(0.66, 0.65, 0.62), 0.9), true, "Tablier")
	# culées et piles
	var concrete := Props._cached_mat("concrete", Color(0.66, 0.65, 0.62), 0.9)
	var t2 := (pts[pts.size() - 1] - pts[0]).normalized()
	var centre := (pts[0] + pts[pts.size() - 1]) / 2.0
	var ends := SurfaceTool.new()                                    # murs de tête : ils ferment le remblai de part et d'autre du passage
	ends.begin(Mesh.PRIMITIVE_TRIANGLES)
	var side_dir := Vector2(-t2.y, t2.x)
	for d in [-clear, clear]:
		var c: Vector2 = centre + t2 * (float(d) - signf(d) * 0.15)
		var foot := 5.2 + 1.6 * DECK
		var face := WorldBuilder.v2(-t2 * signf(d))
		var W := [WorldBuilder.v2(c + side_dir * 5.4, DECK), WorldBuilder.v2(c - side_dir * 5.4, DECK), WorldBuilder.v2(c - side_dir * foot, -0.1), WorldBuilder.v2(c + side_dir * foot, -0.1)]
		wb._tri(ends, [W[0]], [W[1]], [W[2]], face)
		wb._tri(ends, [W[0]], [W[2]], [W[3]], face)
	wb._add_mesh(ends, wb._flat_mat(Color(0.62, 0.61, 0.58), 0.9), true, "Culées")
	for off in [-3.4, 0.0, 3.4]:
		root.add_child(Props.cylinder(0.5, 0.5, DECK - 1.0, WorldBuilder.v2(centre + Vector2(-t2.y, t2.x) * off, (DECK - 1.0) / 2.0), concrete, 14))


## Trait bleu de l'itinéraire : il monte sur les ponts, et passe dessous quand on est sur l'autoroute (3e valeur du point = 1).
func route_mesh(pts: Array) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var prev: Array = []
	for i in pts.size():
		var p := Vector2(pts[i][0], pts[i][1])
		var a := Vector2(pts[maxi(i - 1, 0)][0], pts[maxi(i - 1, 0)][1])
		var b := Vector2(pts[mini(i + 1, pts.size() - 1)][0], pts[mini(i + 1, pts.size() - 1)][1])
		var t := (b - a).normalized()
		var nn := Vector2(-t.y, t.x) * 0.09
		var z := 0.055 + (0.0 if pts[i].size() > 2 and int(pts[i][2]) == 1 else z_at(p))
		var row := [WorldBuilder.v2(p + nn, z), WorldBuilder.v2(p - nn, z)]
		if not prev.is_empty():
			wb._tri(st, [prev[0]], [row[0]], [row[1]])
			wb._tri(st, [prev[0]], [row[1]], [prev[1]])
		prev = row
	return st.commit()
