extends RefCounted
## Semi-remorque générée par code (16,5 m × 2,55 m) : tracteur à cabine avancée, remorque bâchée, essieux.
## Mêmes conventions et mêmes métadonnées que car_factory.gd : `CarFactory.set_lights`, `spin_wheels` et `set_indicator`
## s'appliquent telles quelles. L'avant est +X, l'origine au milieu du véhicule, au sol.

const CarFactory = preload("res://scripts/car_factory.gd")
const Props = preload("res://scripts/props.gd")

const L := 16.5
const W := 2.55
const R := 0.5
const TARPS := [Color(0.86, 0.87, 0.88), Color(0.12, 0.3, 0.62), Color(0.75, 0.16, 0.14), Color(0.1, 0.42, 0.3), Color(0.92, 0.72, 0.15),
		Color(0.35, 0.37, 0.42), Color(0.9, 0.45, 0.12)]
const CABS := [Color(0.92, 0.93, 0.94), Color(0.65, 0.1, 0.1), Color(0.13, 0.25, 0.5), Color(0.2, 0.22, 0.25), Color(0.93, 0.93, 0.9)]
const FIRMS := ["TRANSROUTE", "Gelin & Fils", "NORDLOG", "Primeurs du Sud", "CARGOLIS", "Fret Océan", "Maison Verdier"]

static var _parts := {}


static func _begin() -> SurfaceTool:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	return st


## Cabine : profil latéral extrudé sur la largeur (pare-brise légèrement incliné, déflecteur de toit).
static func _cab() -> ArrayMesh:
	var st := _begin()
	var prof := [Vector2(8.2, 0.42), Vector2(8.25, 1.35), Vector2(8.05, 1.62), Vector2(7.78, 2.95), Vector2(7.2, 3.25), Vector2(5.95, 3.85),
			Vector2(5.95, 0.95), Vector2(6.1, 0.42)]
	var h := W / 2.0 - 0.02
	var mid := Vector2(7.0, 1.7)
	for i in prof.size():
		var a: Vector2 = prof[i]
		var b: Vector2 = prof[(i + 1) % prof.size()]
		var n := Vector3(a.y - b.y, b.x - a.x, 0).normalized()
		if n.dot(Vector3(a.x - mid.x, a.y - mid.y, 0)) < 0.0:
			n = -n
		var q := [Vector3(a.x, a.y, -h), Vector3(b.x, b.y, -h), Vector3(b.x, b.y, h), Vector3(a.x, a.y, h)]
		Props.st_tri(st, q[0], q[1], q[2], n)
		Props.st_tri(st, q[0], q[2], q[3], n)
		for s in [-1.0, 1.0]:
			Props.st_tri(st, Vector3(mid.x, mid.y, s * h), Vector3(a.x, a.y, s * h), Vector3(b.x, b.y, s * h), Vector3(0, 0, s))
	return st.commit()


static func _build() -> void:
	_parts["cab"] = _cab()
	var glass := _begin()                                    # pare-brise et vitres latérales
	var tilt := Basis(Vector3(0, 0, 1), atan2(8.05 - 7.78, 2.95 - 1.62))
	Props.st_box(glass, Vector3(7.94, 2.28, 0), Vector3(0.04, 1.2, W - 0.24), tilt)
	for s in [-1.0, 1.0]:
		Props.st_box(glass, Vector3(7.1, 2.3, s * (W / 2.0 - 0.01)), Vector3(1.0, 0.85, 0.03))
	_parts["glass"] = glass.commit()
	var dark := _begin()                                     # châssis, calandre, pare-chocs, jupes, garde-boue, barre anti-encastrement
	Props.st_box(dark, Vector3(8.26, 1.08, 0), Vector3(0.05, 0.62, 1.7))
	Props.st_box(dark, Vector3(8.2, 0.48, 0), Vector3(0.16, 0.3, W))
	Props.st_box(dark, Vector3(1.2, 0.95, 0), Vector3(9.6, 0.24, 1.0))
	Props.st_box(dark, Vector3(-5.6, 0.98, 0), Vector3(5.2, 0.22, 1.2))
	Props.st_box(dark, Vector3(-8.1, 0.6, 0), Vector3(0.1, 0.16, W - 0.15))
	for s in [-1.0, 1.0]:
		Props.st_box(dark, Vector3(0.2, 0.78, s * (W / 2.0 - 0.06)), Vector3(4.6, 0.62, 0.05))
		Props.st_box(dark, Vector3(4.6, 0.72, s * 0.95), Vector3(1.1, 0.55, 0.5))       # réservoirs
		Props.st_box(dark, Vector3(7.95, 2.35, s * (W / 2.0 + 0.2)), Vector3(0.12, 0.62, 0.22))      # rétroviseurs
		Props.st_box(dark, Vector3(7.95, 2.72, s * (W / 2.0 + 0.06)), Vector3(0.05, 0.05, 0.3))
	_parts["dark"] = dark.commit()
	var box := _begin()
	Props.st_box(box, Vector3(-1.45, 2.58, 0), Vector3(13.55, 2.78, W - 0.01))
	_parts["box"] = box.commit()
	var trim := _begin()                                     # arêtes et portes arrière
	for s in [-1.0, 1.0]:
		Props.st_box(trim, Vector3(-1.45, 1.22, s * W / 2.0), Vector3(13.6, 0.12, 0.05))
		Props.st_box(trim, Vector3(-1.45, 3.95, s * W / 2.0), Vector3(13.6, 0.07, 0.05))
		Props.st_box(trim, Vector3(-8.24, 2.58, s * (W / 2.0 - 0.04)), Vector3(0.05, 2.8, 0.09))
	Props.st_box(trim, Vector3(-8.24, 2.58, 0), Vector3(0.05, 2.75, 0.05))
	_parts["trim"] = trim.commit()
	var tail := _begin()
	var head := _begin()
	var reflect := _begin()
	for s in [-1.0, 1.0]:
		Props.st_box(tail, Vector3(-8.27, 0.86, s * 0.98), Vector3(0.05, 0.16, 0.42))
		Props.st_box(head, Vector3(8.29, 0.72, s * 0.95), Vector3(0.05, 0.2, 0.42))
		Props.st_box(reflect, Vector3(-8.28, 1.16, s * 0.6), Vector3(0.03, 0.1, 1.0))
	_parts["tail"] = tail.commit()
	_parts["head"] = head.commit()
	_parts["reflect"] = reflect.commit()
	for k in 2:
		var ind := _begin()
		var s := -1.0 if k == 0 else 1.0
		Props.st_box(ind, Vector3(-8.27, 0.86, s * 1.23), Vector3(0.05, 0.16, 0.1))
		Props.st_box(ind, Vector3(8.29, 0.72, s * 1.2), Vector3(0.05, 0.2, 0.1))
		Props.st_box(ind, Vector3(6.4, 1.25, s * (W / 2.0 + 0.005)), Vector3(0.18, 0.08, 0.03))
		_parts["ind%d" % k] = ind.commit()


static func _add(parent: Node3D, key: String, m: Material) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = _parts[key]
	mi.material_override = m
	parent.add_child(mi)


static func make(seed: int) -> Node3D:
	if _parts.is_empty():
		_build()
	var h := hash(seed)
	var tarp: Color = TARPS[h % TARPS.size()]
	var sm := CarFactory._shared_mats()
	var truck := Node3D.new()
	truck.name = "Camion"
	_add(truck, "cab", CarFactory.paint(CABS[(h >> 4) % CABS.size()]))
	_add(truck, "glass", sm["glass"])
	_add(truck, "dark", Props._cached_mat("truck_dark", Color(0.075, 0.08, 0.085), 0.75))
	_add(truck, "box", Props._cached_mat("tarp%d" % (h % TARPS.size()), tarp, 0.72))
	_add(truck, "trim", Props._cached_mat("truck_trim", Color(0.7, 0.71, 0.73), 0.45, 0.5))
	_add(truck, "head", sm["head"])
	_add(truck, "reflect", Props._cached_mat("truck_reflect", Color(0.85, 0.2, 0.1), 0.4))
	var tail := CarFactory._tail_mat(false)
	_add(truck, "tail", tail)
	truck.set_meta("tail_mat", tail)
	truck.set_meta("rev_mat", CarFactory._reverse_mat(false))
	var inds: Array = []
	for k in 2:
		var im := CarFactory._indicator_mat()
		_add(truck, "ind%d" % k, im)
		inds.append(im)
	truck.set_meta("ind_mats", inds)
	var pale := tarp.get_luminance() > 0.45
	for s in [-1.0, 1.0]:                                    # nom de l'entreprise sur la bâche
		var lbl := Label3D.new()
		lbl.text = FIRMS[(h >> 8) % FIRMS.size()]
		lbl.font_size = 128
		lbl.pixel_size = 0.0085
		lbl.outline_size = 0
		lbl.modulate = Color(0.12, 0.2, 0.42) if pale else Color(0.95, 0.95, 0.95)
		lbl.position = Vector3(-1.4, 2.7, s * (W / 2.0 + 0.012))
		lbl.rotation.y = 0.0 if s > 0.0 else PI
		lbl.double_sided = false
		lbl.visibility_range_end = 140.0
		truck.add_child(lbl)
	var spins: Array = []
	var front: Array = []
	var wm := CarFactory.wheel_mesh(R, 0.32)
	for x in [6.95, 3.3, -4.35, -5.65, -6.95]:
		for s in [-1.0, 1.0]:
			var pivot := Node3D.new()
			pivot.position = Vector3(x, R, s * (W / 2.0 - 0.2))
			var spin := Node3D.new()
			pivot.add_child(spin)
			var w := MeshInstance3D.new()
			w.mesh = wm
			w.set_surface_override_material(0, sm["tire"])
			w.set_surface_override_material(1, sm["rim"])
			w.set_surface_override_material(2, sm["rim_dark"])
			w.scale = Vector3(1, 1, s)
			spin.add_child(w)
			truck.add_child(pivot)
			spins.append(spin)
			if x > 6.0:
				front.append(pivot)
	truck.set_meta("front_wheels", front)
	truck.set_meta("spins", spins)
	truck.set_meta("wheel_radius", R)
	truck.set_meta("length", L)
	return truck
