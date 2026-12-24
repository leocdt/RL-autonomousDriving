extends RefCounted
## Construit la scène statique (sol, routes, carrefours, trottoirs, marquages, signalisation, décor)
## depuis la carte JSON. Coordonnées : simulation (x, y) -> Godot (x, hauteur, -y).

const Props = preload("res://scripts/props.gd")
const Buildings = preload("res://scripts/buildings.gd")
const Vegetation = preload("res://scripts/vegetation.gd")

const SIDEWALK_W := 2.5
const CURB_H := 0.15
const APRON_W := 3.0

var light_nodes: Dictionary = {}     # id d'approche -> feu (Node3D)
var root: Node3D
var half_w := 4.0
var lane_w := 3.5
var night := 0.0
var site: Dictionary = {}            # places de stationnement le long d'une rue (trottoir interrompu)
var arms: Dictionary = {}            # nœud -> [{p, d, ang, r}] bras de carrefour triés par angle


static func v3(x: float, y: float, h := 0.0) -> Vector3:
	return Vector3(x, h, -y)


static func v2(p: Vector2, h := 0.0) -> Vector3:
	return Vector3(p.x, h, -p.y)


func build(map: Dictionary, night_f := 0.0, parking_site := {}) -> Node3D:
	site = parking_site
	root = Node3D.new()
	root.name = "World"
	night = night_f
	half_w = map["road_half_width"]
	lane_w = map["lane_width"]
	var city: bool = map["kind"] == "city"
	_compute_arms(map)
	if not map.has("no_ground"):
		_ground(map, city)
	_roads(map)
	_markings(map)
	if city:
		_sidewalks(map)
		_street_furniture(map)
	else:
		_shoulders(map)
	_crosswalks(map)
	_signals(map)
	_speed_signs(map)
	var t0 := Time.get_ticks_msec()
	Buildings.build(root, map["decor"]["buildings"], city, map["roads"])
	var t1 := Time.get_ticks_msec()
	Vegetation.build(root, map["decor"]["trees"], city)
	var t2 := Time.get_ticks_msec()
	_lamps(map["decor"]["lamps"])
	print("décor : bâtiments %d ms, végétation %d ms" % [t1 - t0, t2 - t1])
	return root


# ---------------------------------------------------------------------------------------------
# outils de maillage

func _flat_mat(c: Color, rough := 0.95) -> StandardMaterial3D:
	var m := Props.mat(c, rough)
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


func _shader_mat(path: String) -> ShaderMaterial:
	var sm := ShaderMaterial.new()
	sm.shader = load(path)
	return sm


func _add_mesh(st: SurfaceTool, m: Material, cast_shadow := false, name := "") -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if cast_shadow else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if name != "":
		mi.name = name
	root.add_child(mi)
	return mi


func _vert(st: SurfaceTool, p: Vector3, uv := Vector2.ZERO, n := Vector3.UP) -> void:
	st.set_normal(n)
	st.set_uv(uv)
	st.add_vertex(p)


## Triangle orienté pour faire face à la normale n (Godot : faces avant dans le sens horaire).
func _tri(st: SurfaceTool, a: Array, b: Array, c: Array, n := Vector3.UP) -> void:
	var pa: Vector3 = a[0]
	var pb: Vector3 = b[0]
	var pc: Vector3 = c[0]
	if (pb - pa).cross(pc - pa).dot(n) > 0.0:
		var tmp := b
		b = c
		c = tmp
	for q in [a, b, c]:
		_vert(st, q[0], q[1] if q.size() > 1 else Vector2.ZERO, n)


func _quad(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3) -> void:
	_tri(st, [a], [b], [c])
	_tri(st, [a], [c], [d])


## Bande le long d'une polyligne [[x, y], ...], décalée de `offset` (gauche > 0), demi-largeur `hw`.
## UV : x = décalage latéral depuis la polyligne (m), y = abscisse curviligne (m).
func _ribbon(st: SurfaceTool, pts: Array, hw: float, y: float, offset := 0.0, s0 := 0.0) -> void:
	var n := pts.size()
	if n < 2:
		return
	var left: Array = []
	var right: Array = []
	var ss: Array = []
	var s := s0
	for i in n:
		var a: Array = pts[max(i - 1, 0)]
		var b: Array = pts[min(i + 1, n - 1)]
		var t := Vector2(b[0] - a[0], b[1] - a[1]).normalized()
		var nrm := Vector2(-t.y, t.x)
		var c := Vector2(pts[i][0], pts[i][1]) + nrm * offset
		if i > 0:
			s += Vector2(pts[i][0], pts[i][1]).distance_to(Vector2(pts[i - 1][0], pts[i - 1][1]))
		ss.append(s)
		left.append(c + nrm * hw)
		right.append(c - nrm * hw)
	for i in n - 1:
		var ul := offset + hw
		var ur := offset - hw
		var A := [v2(left[i], y), Vector2(ul, ss[i])]
		var B := [v2(left[i + 1], y), Vector2(ul, ss[i + 1])]
		var C := [v2(right[i + 1], y), Vector2(ur, ss[i + 1])]
		var D := [v2(right[i], y), Vector2(ur, ss[i])]
		_tri(st, A, B, C)
		_tri(st, A, C, D)


## Portion d'une polyligne entre les abscisses s0 et s1.
func _sub(pts: Array, s0: float, s1: float) -> Array:
	var out: Array = []
	var s := 0.0
	for i in pts.size() - 1:
		var a := Vector2(pts[i][0], pts[i][1])
		var b := Vector2(pts[i + 1][0], pts[i + 1][1])
		var L := a.distance_to(b)
		if s + L >= s0 and s <= s1 and L > 1e-6:
			var ta := clampf((s0 - s) / L, 0.0, 1.0)
			var tb := clampf((s1 - s) / L, 0.0, 1.0)
			var pa := a.lerp(b, ta)
			var pb := a.lerp(b, tb)
			if out.is_empty():
				out.append([pa.x, pa.y])
			out.append([pb.x, pb.y])
		s += L
	return out


func _length(pts: Array) -> float:
	var s := 0.0
	for i in pts.size() - 1:
		s += Vector2(pts[i][0], pts[i][1]).distance_to(Vector2(pts[i + 1][0], pts[i + 1][1]))
	return s


## Point et tangente à l'abscisse s d'une polyligne.
func _at(pts: Array, s: float) -> Array:
	var acc := 0.0
	for i in pts.size() - 1:
		var a := Vector2(pts[i][0], pts[i][1])
		var b := Vector2(pts[i + 1][0], pts[i + 1][1])
		var L := a.distance_to(b)
		if acc + L >= s or i == pts.size() - 2:
			var t := clampf((s - acc) / maxf(L, 1e-6), 0.0, 1.0)
			return [a.lerp(b, t), (b - a).normalized()]
		acc += L
	return [Vector2(pts[0][0], pts[0][1]), Vector2.RIGHT]


func _bezier(a: Vector2, k: Vector2, b: Vector2, t: float) -> Vector2:
	return a.lerp(k, t).lerp(k.lerp(b, t), t)


## Intersection des droites (p + t d) et (q + u e) ; null si parallèles.
func _intersect(p: Vector2, d: Vector2, q: Vector2, e: Vector2) -> Variant:
	var den := d.x * e.y - d.y * e.x
	if absf(den) < 1e-4:
		return null
	var w := q - p
	var t := (w.x * e.y - w.y * e.x) / den
	return [p + d * t, t, (w.x * d.y - w.y * d.x) / den]


## Vrai si le point est dans la bande de stationnement (ou à moins de `margin`).
func _in_site(q: Vector2, margin := 0.0) -> bool:
	if site.is_empty():
		return false
	var o: Array = site["origin"]
	var z: Array = site["strip"]
	var l := (q - Vector2(o[0], o[1])).rotated(-float(o[2]))
	return l.x > float(z[0]) - margin and l.x < float(z[1]) + margin and l.y > -float(z[2]) - 1.0 - margin and l.y < float(z[3]) + margin


## Morceaux [s0, s1] d'un trottoir entre s_a et s_b, sans la bande de stationnement.
func _sidewalk_parts(pts: Array, side: float, s_a: float, s_b: float) -> Array:
	if site.is_empty():
		return [[s_a, s_b]]
	var lo := INF
	var hi := -INF
	var s := s_a
	while s <= s_b:
		var pd := _at(pts, s)
		var d: Vector2 = pd[1]
		if _in_site((pd[0] as Vector2) + Vector2(-d.y, d.x) * side * (half_w + 1.0)):
			lo = minf(lo, s)
			hi = maxf(hi, s)
		s += 0.25
	if lo > hi:
		return [[s_a, s_b]]
	return [[s_a, lo], [hi, s_b]]


# ---------------------------------------------------------------------------------------------
# carrefours : bras triés par angle, angles de trottoir arrondis

func _compute_arms(map: Dictionary) -> void:
	arms.clear()
	var nodes: Array = map["nodes"]
	for r in map["roads"]:
		var pts: Array = r["pts"]
		var L := _length(pts)
		for end in [0, 1]:
			var nid: int = int(r["a"]) if end == 0 else int(r["b"])
			var rad: float = r["ra"] if end == 0 else r["rb"]
			rad = minf(rad, L * 0.45)
			var poly := pts if end == 0 else pts.duplicate()
			if end == 1:
				poly.reverse()
			var pd := _at(poly, rad)
			var c := Vector2(nodes[nid]["x"], nodes[nid]["y"])
			var p: Vector2 = pd[0]
			if not arms.has(nid):
				arms[nid] = []
			arms[nid].append({"p": p, "d": pd[1], "ang": (p - c).angle(), "r": rad})
	for nid in arms:
		arms[nid].sort_custom(func(a, b): return a["ang"] < b["ang"])


## Coins d'un carrefour : [[S, K, E, S2, K2, E2], ...] (bordure de trottoir puis bord extérieur).
func _corners(nid: int, c: Vector2) -> Array:
	var out: Array = []
	var A: Array = arms.get(nid, [])
	if A.size() < 2:
		return out
	for i in A.size():
		var ai: Dictionary = A[i]
		var aj: Dictionary = A[(i + 1) % A.size()]
		var di: Vector2 = ai["d"]
		var dj: Vector2 = aj["d"]
		var li := Vector2(-di.y, di.x)
		var rj := Vector2(dj.y, -dj.x)
		var res: Array = []
		for w in [half_w, half_w + SIDEWALK_W]:
			var S: Vector2 = ai["p"] + li * w
			var E: Vector2 = aj["p"] + rj * w
			var K := (S + E) / 2.0
			var it = _intersect(S, di, E, dj)
			if it != null and it[1] < 0.0 and it[2] < 0.0 and (it[0] - c).length() < 3.0 * (ai["r"] + w):
				K = it[0]
			res.append_array([S, K, E])
		out.append(res)
	return out


# ---------------------------------------------------------------------------------------------

func _ground(map: Dictionary, city: bool) -> void:
	var b: Array = map["bounds"]
	var plane := PlaneMesh.new()
	plane.size = Vector2(b[2] - b[0] + 1600, b[3] - b[1] + 1600)
	plane.subdivide_width = 0
	var mi := MeshInstance3D.new()
	mi.mesh = plane
	mi.position = v3((b[0] + b[2]) / 2, (b[1] + b[3]) / 2, -0.01)
	var sm := _shader_mat("res://shaders/ground.gdshader")
	if city:
		sm.set_shader_parameter("color_a", Color(0.36, 0.47, 0.26))
		sm.set_shader_parameter("color_b", Color(0.52, 0.51, 0.48))
		sm.set_shader_parameter("color_c", Color(0.33, 0.43, 0.24))
		sm.set_shader_parameter("patch_size", 36.0)
		sm.set_shader_parameter("rows_strength", 0.0)
	mi.material_override = sm
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(mi)


func _roads(map: Dictionary) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for r in map["roads"]:
		if r.has("ghost"):
			continue
		_ribbon(st, r["pts"], half_w, 0.02)
	for nid in map["nodes"].size():
		var nd: Dictionary = map["nodes"][nid]
		if nd.has("ghost"):
			continue
		var c := Vector2(nd["x"], nd["y"])
		var corners := _corners(nid, c)
		if corners.is_empty():
			# extrémité de route : demi-disque
			for k in 24:
				var a0 := TAU * k / 24.0
				var a1 := TAU * (k + 1) / 24.0
				var u := Vector2(999, 0)
				_tri(st, [v2(c, 0.019), u], [v2(c + Vector2(cos(a0), sin(a0)) * half_w, 0.019), u],
						[v2(c + Vector2(cos(a1), sin(a1)) * half_w, 0.019), u])
			continue
		for cr in corners:
			var prev: Vector2 = cr[0]
			for k in range(1, 13):
				var p := _bezier(cr[0], cr[1], cr[2], k / 12.0)
				var u := Vector2(999, 0)
				_tri(st, [v2(c, 0.019), u], [v2(prev, 0.019), u], [v2(p, 0.019), u])
				prev = p
	var sm := _shader_mat("res://shaders/road.gdshader")
	sm.set_shader_parameter("lane_width", lane_w)
	_add_mesh(st, sm, false, "Roads")


func _markings(map: Dictionary) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for r in map["roads"]:
		if r.has("ghost"):
			continue
		var pts: Array = r["pts"]
		var L := _length(pts)
		var s0: float = r["ra"]
		var s1: float = L - r["rb"]
		if s1 - s0 < 2.0:
			continue
		var s := s0 + 1.0
		while s < s1 - 1.0:                             # axe : tirets de 3 m tous les 10 m
			_ribbon(st, _sub(pts, s, min(s + 3.0, s1 - 1.0)), 0.075, 0.035)
			s += 10.0
		var core := _sub(pts, s0, s1)
		_ribbon(st, core, 0.075, 0.035, lane_w + 0.1)   # lignes de rive continues
		_ribbon(st, core, 0.075, 0.035, -lane_w - 0.1)
	var m := _flat_mat(Color(0.93, 0.93, 0.9), 0.6)
	_add_mesh(st, m, false, "Markings")


func _sidewalks(map: Dictionary) -> void:
	var top := SurfaceTool.new()
	top.begin(Mesh.PRIMITIVE_TRIANGLES)
	var curb := SurfaceTool.new()
	curb.begin(Mesh.PRIMITIVE_TRIANGLES)
	var curb_w := 0.22
	for r in map["roads"]:
		if r.has("ghost"):
			continue
		var pts: Array = r["pts"]
		var L := _length(pts)
		var ra: float = minf(r["ra"], L * 0.45)
		var rb: float = minf(r["rb"], L * 0.45)
		var core := _sub(pts, ra, L - rb)
		if core.size() < 2:
			continue
		# parvis : le dallage continue jusqu'aux façades (bande de 3 m, un peu sous le trottoir pour
		# que trottoirs et angles arrondis priment là où ils se recouvrent)
		for side in [-1.0, 1.0]:
			for part in _sidewalk_parts(pts, side, maxf(ra - 3.0, 0.0), minf(L - rb + 3.0, L)):
				var wide := _sub(pts, part[0], part[1])
				_ribbon(top, wide, APRON_W / 2.0, CURB_H - 0.003, side * (half_w + SIDEWALK_W + APRON_W / 2.0))
				_curb_face(curb, wide, side * (half_w + SIDEWALK_W + APRON_W), -side)
			for part in _sidewalk_parts(pts, side, ra, L - rb):
				var walk := _sub(pts, part[0], part[1])
				_ribbon(top, walk, (SIDEWALK_W - curb_w) / 2.0, CURB_H, side * (half_w + curb_w + (SIDEWALK_W - curb_w) / 2.0))
				_ribbon(curb, walk, curb_w / 2.0, CURB_H + 0.004, side * (half_w + curb_w / 2.0))
				_curb_face(curb, walk, side * half_w, side)
	# angles de carrefour arrondis
	for nid in map["nodes"].size():
		var nd: Dictionary = map["nodes"][nid]
		if nd.has("ghost"):
			continue
		var c := Vector2(nd["x"], nd["y"])
		for cr in _corners(nid, c):
			var inner: Array = []
			var mid: Array = []
			var outer: Array = []
			for k in 13:
				var t := k / 12.0
				var a := _bezier(cr[0], cr[1], cr[2], t)
				var b := _bezier(cr[3], cr[4], cr[5], t)
				inner.append(a)
				mid.append(a + (b - a).normalized() * curb_w)
				outer.append(b)
			for k in 12:
				var u0 := float(k) * 0.6
				var A := [v2(mid[k], CURB_H), Vector2(0, u0)]
				var B := [v2(mid[k + 1], CURB_H), Vector2(0, u0 + 0.6)]
				var C := [v2(outer[k + 1], CURB_H), Vector2(2.3, u0 + 0.6)]
				var D := [v2(outer[k], CURB_H), Vector2(2.3, u0)]
				_tri(top, A, B, C)
				_tri(top, A, C, D)
				_quad(curb, v2(inner[k], CURB_H + 0.004), v2(inner[k + 1], CURB_H + 0.004),
						v2(mid[k + 1], CURB_H + 0.004), v2(mid[k], CURB_H + 0.004))
				var e: Vector2 = inner[k + 1] - inner[k]
				var nrm := v2((c - (inner[k] + inner[k + 1]) / 2.0).normalized())
				var a0 := v2(inner[k], 0.0)
				var a1 := v2(inner[k + 1], 0.0)
				var h := Vector3(0, CURB_H + 0.004, 0)
				_tri(curb, [a0], [a1], [a1 + h], nrm)
				_tri(curb, [a0], [a1 + h], [a0 + h], nrm)
	var sm := _shader_mat("res://shaders/sidewalk.gdshader")
	_add_mesh(top, sm, false, "Sidewalks")
	_add_mesh(curb, _flat_mat(Color(0.78, 0.77, 0.74), 0.85), false, "Curbs")


## Bancs et corbeilles en bord extérieur de trottoir (loin des passages piétons).
func _street_furniture(map: Dictionary) -> void:
	var benches: Array = []
	var bins: Array = []
	var cws: Array = []
	for cw in map["crosswalks"]:
		cws.append(Vector2(cw[0], cw[1]))
	var k := 0
	for r in map["roads"]:
		if r.has("ghost"):
			continue
		var pts: Array = r["pts"]
		var L := _length(pts)
		var ra: float = r["ra"]
		var rb: float = r["rb"]
		for side in [-1.0, 1.0]:
			var s := ra + 9.0 + (17.0 if side > 0 else 0.0)
			while s < L - rb - 9.0:
				var pd := _at(pts, s)
				var p: Vector2 = pd[0]
				var d: Vector2 = pd[1]
				var n := Vector2(-d.y, d.x) * float(side)
				var q: Vector2 = p + n * (half_w + SIDEWALK_W - 0.45)
				var ok := not _in_site(q, 1.0)
				for c in cws:
					if (c as Vector2).distance_to(q) < 9.0:
						ok = false
						break
				if ok:
					var face := v2(-n)                      # l'avant (-Z) regarde la chaussée
					var xf := Transform3D(Basis.looking_at(face, Vector3.UP), v2(q, CURB_H))
					if k % 3 == 2:
						bins.append(xf)
					else:
						benches.append(xf)
					k += 1
				s += 34.0
	var wood := SurfaceTool.new()
	wood.begin(Mesh.PRIMITIVE_TRIANGLES)
	Props.st_box(wood, Vector3(0, 0.45, 0.0), Vector3(1.7, 0.05, 0.42))
	Props.st_box(wood, Vector3(0, 0.75, 0.2), Vector3(1.7, 0.3, 0.04), Basis(Vector3.RIGHT, -0.18))
	var metal := SurfaceTool.new()
	metal.begin(Mesh.PRIMITIVE_TRIANGLES)
	for x in [-0.7, 0.7]:
		Props.st_box(metal, Vector3(x, 0.22, 0.02), Vector3(0.06, 0.44, 0.4))
		Props.st_box(metal, Vector3(x, 0.62, 0.2), Vector3(0.05, 0.4, 0.05))
	var bench := ArrayMesh.new()
	wood.commit(bench)
	metal.commit(bench)
	bench.surface_set_material(0, Props.mat(Color(0.5, 0.33, 0.2), 0.8))
	bench.surface_set_material(1, Props.mat(Color(0.12, 0.2, 0.15), 0.5, 0.5))
	var bst := SurfaceTool.new()
	bst.begin(Mesh.PRIMITIVE_TRIANGLES)
	Props.st_cyl(bst, Vector3(0, 0, 0), Vector3(0, 0.85, 0), 0.2, 0.23, 10)
	Props.st_cyl(bst, Vector3(0, 0.85, 0), Vector3(0, 0.9, 0), 0.25, 0.22, 10)
	var bin := bst.commit()
	bin.surface_set_material(0, Props.mat(Color(0.12, 0.28, 0.18), 0.55, 0.3))
	for pair in [[bench, benches], [bin, bins]]:
		var xs: Array = pair[1]
		if xs.is_empty():
			continue
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = pair[0]
		mm.instance_count = xs.size()
		for i in xs.size():
			mm.set_instance_transform(i, xs[i])
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		root.add_child(mmi)


## Face verticale de bordure le long d'une polyligne décalée de `off`.
func _curb_face(st: SurfaceTool, core: Array, off: float, side: float) -> void:
	for i in core.size() - 1:
		var a := Vector2(core[i][0], core[i][1])
		var b := Vector2(core[i + 1][0], core[i + 1][1])
		var t := (b - a).normalized()
		var nrm := Vector2(-t.y, t.x)
		var pa := a + nrm * off
		var pb := b + nrm * off
		var n3 := v2(-nrm * side)
		var h := Vector3(0, CURB_H + 0.004, 0)
		_tri(st, [v2(pa)], [v2(pb)], [v2(pb) + h], n3)
		_tri(st, [v2(pa)], [v2(pb) + h], [v2(pa) + h], n3)


## Campagne : accotements gravillonnés et balises de bord de route (blanches à bande noire).
func _shoulders(map: Dictionary) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var posts: Array = []
	for r in map["roads"]:
		if r.has("ghost"):
			continue
		var pts: Array = r["pts"]
		var L := _length(pts)
		var ra: float = minf(r["ra"], L * 0.45)
		var rb: float = minf(r["rb"], L * 0.45)
		var core := _sub(pts, ra, L - rb)
		if core.size() < 2:
			continue
		for side in [-1.0, 1.0]:
			_ribbon(st, core, 0.45, 0.012, side * (half_w + 0.45))
		var s := ra + 12.0
		while s < L - rb - 12.0:
			var pd := _at(pts, s)
			var p: Vector2 = pd[0]
			var d: Vector2 = pd[1]
			var n := Vector2(-d.y, d.x)
			for side in [-1.0, 1.0]:
				var q: Vector2 = p + n * float(side) * (half_w + 1.15)
				if _in_site(q, 1.0):
					continue
				posts.append(Transform3D(Basis(Vector3.UP, d.angle() + (PI if side < 0 else 0.0)), v2(q)))
			s += 50.0
	var sm := _shader_mat("res://shaders/road.gdshader")
	sm.set_shader_parameter("base_color", Color(0.47, 0.46, 0.43))
	_add_mesh(st, sm, false, "Shoulders")
	if posts.is_empty():
		return
	var white := SurfaceTool.new()
	white.begin(Mesh.PRIMITIVE_TRIANGLES)
	Props.st_box(white, Vector3(0, 0.5, 0), Vector3(0.11, 1.0, 0.14))
	var black := SurfaceTool.new()
	black.begin(Mesh.PRIMITIVE_TRIANGLES)
	Props.st_box(black, Vector3(0, 0.76, 0), Vector3(0.115, 0.22, 0.145))
	var refl := SurfaceTool.new()
	refl.begin(Mesh.PRIMITIVE_TRIANGLES)
	Props.st_box(refl, Vector3(0, 0.76, 0.0), Vector3(0.12, 0.1, 0.05))
	var mesh := ArrayMesh.new()
	white.commit(mesh)
	black.commit(mesh)
	refl.commit(mesh)
	mesh.surface_set_material(0, Props.mat(Color(0.92, 0.92, 0.9), 0.6))
	mesh.surface_set_material(1, Props.mat(Color(0.05, 0.05, 0.05), 0.6))
	var rm := Props.emissive(Color(1.0, 0.6, 0.1), 0.4 + 2.0 * night)
	mesh.surface_set_material(2, rm)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = posts.size()
	for i in posts.size():
		mm.set_instance_transform(i, posts[i])
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.name = "Posts"
	root.add_child(mmi)


func _crosswalks(map: Dictionary) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for cw in map["crosswalks"]:
		var c := Vector2(cw[0], cw[1])
		var t := Vector2(cos(cw[2]), sin(cw[2]))
		var n := Vector2(-t.y, t.x)
		var hl: float = minf(float(cw[3]), half_w)
		var u := -hl + 0.45
		while u < hl - 0.2:
			var q := [c + n * (u - 0.25) - t * 1.4, c + n * (u - 0.25) + t * 1.4,
					c + n * (u + 0.25) + t * 1.4, c + n * (u + 0.25) - t * 1.4]
			_quad(st, v2(q[0], 0.04), v2(q[1], 0.04), v2(q[2], 0.04), v2(q[3], 0.04))
			u += 1.0
	_add_mesh(st, _flat_mat(Color(0.95, 0.95, 0.93), 0.6), false, "Crosswalks")


func _signals(map: Dictionary) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for sg in map["signals"]:
		var c := Vector2(sg["x"], sg["y"])
		var t := Vector2(cos(sg["h"]), sin(sg["h"]))
		var n := Vector2(-t.y, t.x)
		var hw := lane_w / 2
		var stop := int(sg["kind"]) == 2
		var yields := int(sg["kind"]) == 3
		var thick := 0.5 if stop else 0.3                # ligne d'arrêt (stop : 50 cm, feu : 30 cm)
		var q := [c + n * hw - t * thick, c + n * hw, c - n * hw, c - n * hw - t * thick]
		if yields:                                       # cédez le passage : ligne discontinue
			for d in 4:
				var a := hw - (d + 0.15) * hw / 2.0
				var b := hw - (d + 0.75) * hw / 2.0
				_quad(st, v2(c + n * a - t * 0.5, 0.041), v2(c + n * a, 0.041), v2(c + n * b, 0.041), v2(c + n * b - t * 0.5, 0.041))
		else:
			_quad(st, v2(q[0], 0.041), v2(q[1], 0.041), v2(q[2], 0.041), v2(q[3], 0.041))
		var obj: Node3D = Props.make_yield_sign() if yields else (Props.make_stop_sign() if stop else Props.make_traffic_light())
		obj.position = v3(sg["px"], sg["py"], 0)
		obj.rotation.y = float(sg["h"]) + PI            # face aux voitures qui arrivent
		root.add_child(obj)
		if yields:
			continue
		if not stop:
			light_nodes[int(sg["id"])] = obj
		else:
			# « STOP » peint sur la chaussée, avant la ligne
			var lbl := Label3D.new()
			lbl.text = "STOP"
			lbl.font_size = 128
			lbl.pixel_size = 0.009
			lbl.outline_size = 0
			lbl.modulate = Color(0.93, 0.93, 0.9)
			lbl.shaded = true
			lbl.double_sided = false
			var p := c - t * 3.2
			lbl.position = v2(p, 0.042)
			lbl.rotation = Vector3(-PI / 2, float(sg["h"]) - PI / 2, 0)
			lbl.scale = Vector3(1.0, 2.2, 1.0)
			root.add_child(lbl)
	_add_mesh(st, _flat_mat(Color(0.95, 0.95, 0.93), 0.6), false, "StopLines")


## Panneau de limitation au début de chaque tronçon assez long, dans chaque sens, à droite.
func _speed_signs(map: Dictionary) -> void:
	for r in map["roads"]:
		if r.has("ghost"):
			continue
		var pts: Array = r["pts"]
		var L := _length(pts)
		var ra: float = r["ra"]
		var rb: float = r["rb"]
		if L - ra - rb < 45.0 or not r.has("limit"):
			continue
		for dir in [1, -1]:
			var poly := pts if dir == 1 else pts.duplicate()
			if dir == -1:
				poly.reverse()
			var s0: float = (ra if dir == 1 else rb) + 9.0
			var pd := _at(poly, s0)
			var p: Vector2 = pd[0]
			var d: Vector2 = pd[1]
			var right := Vector2(d.y, -d.x)
			var q: Vector2 = p + right * (half_w + 0.9)
			if _in_site(q, 1.0):
				continue
			var sign := Props.make_speed_sign(int(r["limit"]))
			sign.position = v2(q, CURB_H if map["kind"] == "city" else 0.0)
			sign.rotation.y = d.angle() + PI
			root.add_child(sign)


func _multimesh(mesh: Mesh, xforms: Array, m: Material, shadows := true) -> void:
	if xforms.is_empty():
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = xforms.size()
	for i in xforms.size():
		mm.set_instance_transform(i, xforms[i])
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = m
	if not shadows:
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(mmi)


func _lamps(items: Array) -> void:
	if items.is_empty():
		return
	var parts := Props.lamp_meshes()
	var metal := Props.mat(Color(0.24, 0.25, 0.27), 0.5, 0.5)
	var glass := Props.mat(Color(0.85, 0.85, 0.8), 0.3)
	glass.emission_enabled = true
	glass.emission = Color(1.0, 0.82, 0.55)
	glass.emission_energy_multiplier = lerpf(0.0, 6.0, night)
	var xf: Array = []
	for l in items:
		xf.append(Transform3D(Basis(Vector3.UP, float(l[2])), v3(l[0], l[1], 0)))
	_multimesh(parts[0], xf, metal)
	_multimesh(parts[1], xf, glass, false)
	if night > 0.3:
		var hc: Vector3 = parts[2]
		for x in xf:
			var o := OmniLight3D.new()
			o.position = (x as Transform3D) * (hc + Vector3(0, -0.4, 0))
			o.light_color = Color(1.0, 0.8, 0.55)
			o.light_energy = 2.6 * night
			o.omni_range = 19.0
			o.omni_attenuation = 1.1
			o.distance_fade_enabled = true
			o.distance_fade_begin = 140.0
			o.distance_fade_length = 40.0
			o.light_specular = 0.3
			root.add_child(o)
