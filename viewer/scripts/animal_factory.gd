extends RefCounted
## Animaux générés par code pour les imprévus à la campagne : chevreuil, sanglier, renard.
## Convention : l'avant est l'axe +X local, Y vers le haut, pattes au sol (y = 0).
## API : make_animal(espèce, graine) ; animate(animal, phase, vitesse)

const Props = preload("res://scripts/props.gd")

enum { DEER, BOAR, FOX }
const NAMES := ["chevreuil", "sanglier", "renard"]

static var _mats := {}


static func _mat(c: Color) -> StandardMaterial3D:
	var key := c.to_html()
	if not _mats.has(key):
		var m := StandardMaterial3D.new()
		m.albedo_color = c
		m.roughness = 0.95
		m.metallic_specular = 0.15
		_mats[key] = m
	return _mats[key]


## Volume lissé le long d'une ligne de points : anneaux [centre, demi-hauteur, demi-largeur].
static func _loft(rings: Array, col: Color, seg := 10) -> MeshInstance3D:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var P: Array = []
	var N: Array = []
	for i in rings.size():
		var a: Vector3 = rings[maxi(i - 1, 0)][0]
		var b: Vector3 = rings[mini(i + 1, rings.size() - 1)][0]
		var t := (b - a).normalized()
		var side := Vector3(0, 0, 1)
		var up := side.cross(t).normalized()
		var row: Array = []
		var nr: Array = []
		for k in seg:
			var ang := TAU * k / seg
			var d := up * sin(ang) * float(rings[i][1]) + side * cos(ang) * float(rings[i][2])
			row.append((rings[i][0] as Vector3) + d)
			nr.append((up * sin(ang) + side * cos(ang)).normalized())
		P.append(row)
		N.append(nr)
	for i in rings.size() - 1:
		for k in seg:
			var j := (k + 1) % seg
			Props.st_tri(st, P[i][k], P[i][j], P[i + 1][j], N[i][k], N[i][j], N[i + 1][j])
			Props.st_tri(st, P[i][k], P[i + 1][j], P[i + 1][k], N[i][k], N[i + 1][j], N[i + 1][k])
	for e in [0, rings.size() - 1]:
		var n: Vector3 = ((rings[e][0] as Vector3) - (rings[1 if e == 0 else e - 1][0] as Vector3)).normalized()
		for k in seg:
			Props.st_tri(st, rings[e][0], P[e][k], P[e][(k + 1) % seg], n)
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = _mat(col)
	return mi


## Patte articulée : cuisse puis canon, chacune dans son nœud pour l'animation.
static func _leg(root: Node3D, hip: Vector3, l1: float, l2: float, r: float, col: Color, foot: Color, back: bool) -> Array:
	var up := Node3D.new()
	up.position = hip
	root.add_child(up)
	up.add_child(_loft([[Vector3(0, 0.04, 0), r * 1.9, r * 1.5], [Vector3(0, -l1 * 0.5, 0), r * 1.3, r * 1.1], [Vector3(0, -l1, 0), r * 0.8, r * 0.75]], col, 8))
	var low := Node3D.new()
	low.position = Vector3(0, -l1, 0)
	up.add_child(low)
	low.add_child(_loft([[Vector3(0, 0.01, 0), r * 0.8, r * 0.75], [Vector3(0, -l2 * 0.85, 0), r * 0.5, r * 0.5]], col, 8))
	low.add_child(_loft([[Vector3(0, -l2 * 0.84, 0), r * 0.55, r * 0.55], [Vector3(0.012, -l2, 0), r * 0.8, r * 0.7]], foot, 8))
	return [up, low, back]


static func make_animal(kind: int, seed_ := 0) -> Node3D:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("animal-%d-%d" % [kind, seed_])
	var root := Node3D.new()
	root.name = NAMES[kind].capitalize()
	var body := Node3D.new()
	root.add_child(body)
	var legs: Array = []
	var dark := Color(0.09, 0.07, 0.06)
	var shade := rng.randf_range(0.9, 1.1)
	match kind:
		DEER:
			var c := Color(0.50, 0.31, 0.17) * shade
			var belly := Color(0.72, 0.60, 0.46)
			body.add_child(_loft([[Vector3(-0.56, 0.86, 0), 0.05, 0.05], [Vector3(-0.50, 0.84, 0), 0.16, 0.13], [Vector3(-0.30, 0.83, 0), 0.20, 0.16],
					[Vector3(0.0, 0.81, 0), 0.19, 0.155], [Vector3(0.28, 0.83, 0), 0.20, 0.15], [Vector3(0.44, 0.88, 0), 0.15, 0.11], [Vector3(0.50, 0.92, 0), 0.08, 0.07]], c, 14))
			body.add_child(_loft([[Vector3(-0.42, 0.70, 0), 0.03, 0.05], [Vector3(-0.1, 0.645, 0), 0.05, 0.10], [Vector3(0.3, 0.665, 0), 0.05, 0.08]], belly, 10))
			body.add_child(_loft([[Vector3(0.38, 0.90, 0), 0.14, 0.09], [Vector3(0.52, 1.08, 0), 0.085, 0.065], [Vector3(0.60, 1.26, 0), 0.065, 0.055]], c, 12))
			body.add_child(_loft([[Vector3(0.53, 1.30, 0), 0.05, 0.045], [Vector3(0.62, 1.31, 0), 0.075, 0.062], [Vector3(0.74, 1.27, 0), 0.05, 0.042], [Vector3(0.84, 1.235, 0), 0.032, 0.03]], c, 12))
			body.add_child(_loft([[Vector3(0.825, 1.238, 0), 0.030, 0.028], [Vector3(0.86, 1.228, 0), 0.018, 0.018]], dark, 8))
			body.add_child(_loft([[Vector3(-0.53, 0.90, 0), 0.055, 0.05], [Vector3(-0.60, 0.84, 0), 0.05, 0.04], [Vector3(-0.62, 0.77, 0), 0.015, 0.015]], Color(0.93, 0.90, 0.84), 8))
			for s in [-1.0, 1.0]:
				var ear := _loft([[Vector3(0, 0, 0), 0.018, 0.02], [Vector3(-0.015, 0.07, 0), 0.035, 0.014], [Vector3(-0.03, 0.15, 0), 0.006, 0.006]], c, 8)
				ear.position = Vector3(0.58, 1.35, s * 0.05)
				ear.rotation.x = s * 0.65
				body.add_child(ear)
				body.add_child(Props.sphere(0.013, Vector3(0.665, 1.325, s * 0.055), _mat(dark)))
				if seed_ % 2 == 0:                               # brocard : petits bois
					var horn := Color(0.36, 0.27, 0.19)
					body.add_child(_loft([[Vector3(0.61, 1.36, s * 0.03), 0.012, 0.012], [Vector3(0.58, 1.50, s * 0.065), 0.009, 0.009], [Vector3(0.62, 1.60, s * 0.075), 0.003, 0.003]], horn, 6))
					body.add_child(_loft([[Vector3(0.585, 1.48, s * 0.06), 0.008, 0.008], [Vector3(0.66, 1.54, s * 0.07), 0.003, 0.003]], horn, 6))
				legs.append(_leg(root, Vector3(0.33, 0.76, s * 0.085), 0.36, 0.40, 0.036, c, dark, false))
				legs.append(_leg(root, Vector3(-0.40, 0.80, s * 0.095), 0.38, 0.42, 0.042, c, dark, true))
		BOAR:
			var c := Color(0.20, 0.165, 0.14) * shade
			body.add_child(_loft([[Vector3(-0.66, 0.60, 0), 0.05, 0.05], [Vector3(-0.58, 0.58, 0), 0.19, 0.15], [Vector3(-0.30, 0.57, 0), 0.25, 0.20], [Vector3(0.05, 0.60, 0), 0.28, 0.21],
					[Vector3(0.32, 0.61, 0), 0.27, 0.19], [Vector3(0.52, 0.57, 0), 0.20, 0.15], [Vector3(0.70, 0.50, 0), 0.12, 0.09], [Vector3(0.88, 0.43, 0), 0.065, 0.055]], c, 14))
			body.add_child(_loft([[Vector3(0.87, 0.43, 0), 0.062, 0.055], [Vector3(0.91, 0.418, 0), 0.055, 0.05]], Color(0.33, 0.24, 0.22), 10))
			body.add_child(_loft([[Vector3(-0.35, 0.80, 0), 0.03, 0.03], [Vector3(0.0, 0.885, 0), 0.05, 0.035], [Vector3(0.32, 0.88, 0), 0.05, 0.035], [Vector3(0.5, 0.76, 0), 0.02, 0.02]], c.darkened(0.35), 8))
			body.add_child(_loft([[Vector3(-0.65, 0.64, 0), 0.015, 0.015], [Vector3(-0.72, 0.50, 0), 0.010, 0.010], [Vector3(-0.72, 0.40, 0), 0.02, 0.02]], c.darkened(0.2), 6))
			for s in [-1.0, 1.0]:
				body.add_child(_loft([[Vector3(0.50, 0.70, s * 0.09), 0.05, 0.02], [Vector3(0.47, 0.82, s * 0.13), 0.008, 0.008]], c.darkened(0.15), 8))
				body.add_child(_loft([[Vector3(0.80, 0.41, s * 0.05), 0.010, 0.010], [Vector3(0.82, 0.49, s * 0.075), 0.004, 0.004]], Color(0.9, 0.87, 0.78), 6))
				body.add_child(Props.sphere(0.013, Vector3(0.66, 0.575, s * 0.085), _mat(Color(0.02, 0.02, 0.02))))
				legs.append(_leg(root, Vector3(0.34, 0.44, s * 0.12), 0.20, 0.24, 0.045, c.darkened(0.1), dark, false))
				legs.append(_leg(root, Vector3(-0.44, 0.46, s * 0.12), 0.21, 0.25, 0.050, c.darkened(0.1), dark, true))
		_:
			var c := Color(0.74, 0.34, 0.12) * shade
			var white := Color(0.92, 0.89, 0.84)
			body.add_child(_loft([[Vector3(-0.30, 0.38, 0), 0.03, 0.03], [Vector3(-0.25, 0.37, 0), 0.08, 0.07], [Vector3(0.0, 0.36, 0), 0.085, 0.075], [Vector3(0.20, 0.38, 0), 0.09, 0.07], [Vector3(0.31, 0.44, 0), 0.055, 0.05]], c, 12))
			body.add_child(_loft([[Vector3(0.27, 0.46, 0), 0.05, 0.05], [Vector3(0.36, 0.50, 0), 0.062, 0.06], [Vector3(0.43, 0.48, 0), 0.036, 0.032], [Vector3(0.52, 0.455, 0), 0.014, 0.014]], c, 12))
			body.add_child(Props.sphere(0.014, Vector3(0.525, 0.457, 0), _mat(dark)))
			body.add_child(_loft([[Vector3(0.24, 0.35, 0), 0.05, 0.045], [Vector3(0.34, 0.45, 0), 0.03, 0.035], [Vector3(0.45, 0.455, 0), 0.015, 0.02]], white, 8))
			body.add_child(_loft([[Vector3(-0.29, 0.39, 0), 0.025, 0.025], [Vector3(-0.45, 0.36, 0), 0.065, 0.06], [Vector3(-0.60, 0.33, 0), 0.055, 0.05]], c, 10))
			body.add_child(_loft([[Vector3(-0.595, 0.331, 0), 0.054, 0.05], [Vector3(-0.72, 0.31, 0), 0.008, 0.008]], white, 10))
			for s in [-1.0, 1.0]:
				body.add_child(_loft([[Vector3(0.34, 0.54, s * 0.035), 0.022, 0.022], [Vector3(0.335, 0.62, s * 0.045), 0.003, 0.003]], dark, 6))
				legs.append(_leg(root, Vector3(0.20, 0.33, s * 0.045), 0.15, 0.18, 0.018, c, dark, false))
				legs.append(_leg(root, Vector3(-0.22, 0.34, s * 0.045), 0.16, 0.18, 0.021, c, dark, true))
	root.set_meta("body", body)
	root.set_meta("legs", legs)
	return root


## Galop : pattes avant et arrière en opposition, le corps s'élève à chaque bond. Immobile si vitesse nulle.
static func animate(a: Node3D, phase: float, speed: float) -> void:
	var g := clampf(speed / 3.0, 0.0, 1.0)
	var body: Node3D = a.get_meta("body")
	body.position.y = 0.05 * g * absf(sin(phase))
	body.rotation.z = 0.06 * g * sin(phase * 2.0)
	var legs: Array = a.get_meta("legs")
	for k in legs.size():
		var back: bool = legs[k][2]
		var p := phase * 2.0 + (PI if back else 0.0) + (0.5 if k >= 2 else 0.0)
		(legs[k][0] as Node3D).rotation.z = g * 0.75 * sin(p)
		(legs[k][1] as Node3D).rotation.z = -g * (0.55 + 0.55 * cos(p)) if not back else g * (0.45 + 0.5 * cos(p)) * -1.0
