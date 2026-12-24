extends RefCounted
## Le passager du taxi : il attend, fait signe, marche jusqu'à la portière, s'assoit ; à l'arrivée, l'inverse.
## Tout se déduit de l'instant (état, temps passé dans cet état) : on peut donc revenir en arrière ou ralentir.
##
## Repère de la voiture : x vers l'avant, y vers le haut, z vers la droite, au sol.

const PedFactory = preload("res://scripts/ped_factory.gd")
const CarFactory = preload("res://scripts/car_factory.gd")
const WorldBuilder = preload("res://scripts/world_builder.gd")

enum { WAIT, BOARD, INSIDE, LEAVE }
const BY_DOOR := Vector3(-1.0, 0.0, 1.32)              # où l'on se tient pour monter
const AROUND := Vector3(-1.65, 0.0, 2.0)               # on contourne la portière ouverte
const SEAT := Vector3(-0.74, 0.0, 0.36)
const SEAT_Y := 0.54                                   # hauteur du bassin une fois assis
const FLOOR_Y := 0.37
const START_S := 0.3                                   # les mêmes durées sont dans live/ride.py
const ENTER_S := 1.9
const DOOR_S := 0.8
const EXIT_AT := 0.9

var client: Node3D
var phase := 0.0
var door := 0.0


func setup(parent: Node3D, seed_: int) -> void:
	var id := 7000 + seed_ % 900
	while true:                                          # un adulte en pantalon : assis, une jupe longue traverserait le siège
		var d := PedFactory._design(id)
		if d["kind"] != "child" and d["bottom"] == "pants" and d["top"] != "coat" and not d["phone"]:
			break
		id += 1
	client = PedFactory.make_ped(id)
	parent.add_child(client)


## p : [x, y, cap, état, temps dans l'état, durée de marche] ; near : distance de la voiture au passager.
func update(ego: Node3D, yaw: float, p: Array, moving_dt: float, time: float, near: float, curb_z: float, curb_h: float) -> void:
	var base := Transform3D(Basis(Vector3.UP, yaw), ego.position)
	var home := base.affine_inverse() * WorldBuilder.v2(Vector2(p[0], p[1]), ego.position.y)
	home.y = 0.0
	var state := int(p[3])
	var u := float(p[4])
	var walk := float(p[5])
	door = 0.0
	client.visible = state != INSIDE
	if state == WAIT:
		client.position = WorldBuilder.v2(Vector2(p[0], p[1]), curb_h)
		client.rotation.y = float(p[2]) + PI / 2.0           # il regarde la rue
		PedFactory.animate_ped(client, phase, false, time)
		if near < 45.0 and near > 6.0:
			_wave(time, clampf((45.0 - near) / 6.0, 0.0, 1.0) * clampf((near - 6.0) / 4.0, 0.0, 1.0))
	elif state == BOARD:
		var there := START_S + walk
		door = _ease((u - there + DOOR_S + 0.1) / DOOR_S) * (1.0 - _ease((u - there - ENTER_S - 0.1) / DOOR_S))
		if u < there:
			_walk(base, [home, AROUND, BY_DOOR], clampf((u - START_S) / walk, 0.0, 1.0), moving_dt, time, curb_z, curb_h)
		else:
			_enter(base, clampf((u - there) / ENTER_S, 0.0, 1.0), time)
	elif state == LEAVE:
		door = _ease((u - START_S) / DOOR_S) * (1.0 - _ease((u - EXIT_AT - ENTER_S - 0.5) / DOOR_S))
		var out := EXIT_AT + ENTER_S
		if u < out:
			_enter(base, 1.0 - clampf((u - EXIT_AT) / ENTER_S, 0.0, 1.0), time)
		elif u < out + walk:
			_walk(base, [BY_DOOR, AROUND, home], (u - out) / walk, moving_dt, time, curb_z, curb_h)
		else:                                                # il se retourne et remercie d'un geste
			var turn := _ease((u - out - walk) / 0.5)
			client.position = base * (home + Vector3(0, curb_h, 0))
			client.rotation.y = lerp_angle(yaw + _heading(home - AROUND), yaw + _heading(-home), turn)
			PedFactory.animate_ped(client, phase, false, time)
			_wave(time, turn)
	CarFactory.set_rear_door(ego, door)


static func _ease(x: float) -> float:
	var q := clampf(x, 0.0, 1.0)
	return q * q * (3.0 - 2.0 * q)


static func _heading(d: Vector3) -> float:
	return atan2(-d.z, d.x)


func _walk(base: Transform3D, path: Array, w: float, moving_dt: float, time: float, curb_z: float, curb_h: float) -> void:
	var total := 0.0
	for k in path.size() - 1:
		total += (path[k + 1] as Vector3).distance_to(path[k])
	var left := w * total
	var at: Vector3 = path[path.size() - 1]
	var dir: Vector3 = at - (path[path.size() - 2] as Vector3)
	for k in path.size() - 1:
		var a: Vector3 = path[k]
		var b: Vector3 = path[k + 1]
		var l := a.distance_to(b)
		if left <= l:
			at = a.lerp(b, left / maxf(l, 1e-4))
			dir = b - a
			if k + 2 < path.size():                            # il arrondit l'angle
				dir = dir.normalized().lerp(((path[k + 2] as Vector3) - b).normalized(), _ease((left - l + 0.5) / 0.5) * 0.5)
			break
		left -= l
	at.y = curb_h * _ease((at.z - curb_z + 0.15) / 0.3)          # il descend du trottoir
	client.position = base * at
	client.rotation.y = lerp_angle(client.rotation.y, base.basis.get_euler().y + _heading(dir), 1.0 if moving_dt <= 0.0 else 1.0 - exp(-9.0 * moving_dt))
	phase += moving_dt * 7.0
	PedFactory.animate_ped(client, phase, w > 0.0 and w < 1.0, time)


## q : 0 debout à côté de la portière, 1 assis, ceinture bouclée. Le pied intérieur entre d'abord, puis le corps, puis l'autre pied.
func _enter(base: Transform3D, q: float, time: float) -> void:
	PedFactory.animate_ped(client, phase, false, time)
	var rig: Dictionary = client.get_meta("rig")
	var g: Dictionary = client.get_meta("gait")
	var ah: float = g["ah"]
	var hh: float = g["hip_half"]
	var stand: float = (rig["pelvis"] as Node3D).position.y
	var slide := _ease((q - 0.24) / 0.56)
	var hip := BY_DOOR.lerp(SEAT, slide)
	hip.y = lerpf(stand, SEAT_Y, _ease((q - 0.06) / 0.52))
	client.position = base * Vector3(hip.x, 0.0, hip.z)
	client.rotation.y = base.basis.get_euler().y + lerpf(_heading(BY_DOOR - AROUND), 0.0, _ease(q / 0.22))
	var pelvis: Node3D = rig["pelvis"]
	pelvis.position = Vector3(0.0, hip.y, 0.0)
	pelvis.rotation = Vector3.ZERO
	for i in 2:                                          # 0 : jambe gauche, vers l'intérieur
		var side := -1.0 if i == 0 else 1.0
		var go := _ease((q - 0.10) / 0.34) if i == 0 else _ease((q - 0.58) / 0.36)
		var from := BY_DOOR + Vector3(0.05 if i == 0 else -0.03, ah, hh * side)
		var to := Vector3(SEAT.x + 0.50, FLOOR_Y + ah, SEAT.z + hh * side)
		var foot := from.lerp(to, go) + Vector3(0.0, 0.26 * sin(PI * go), 0.0)       # par-dessus le bas de caisse
		var d := foot - hip - Vector3(0.0, 0.0, hh * side)
		d = d.rotated(Vector3.UP, base.basis.get_euler().y - client.rotation.y)
		var ik := PedFactory._ik(d.x, -sqrt(d.y * d.y + d.z * d.z), g["l1"], g["l2"])
		var tag := "l" if i == 0 else "r"
		(rig["hip_" + tag] as Node3D).rotation = Vector3(-atan2(d.z, -d.y), 0.0, ik.x)
		(rig["knee_" + tag] as Node3D).rotation = Vector3(0.0, 0.0, -ik.y)
		(rig["ankle_" + tag] as Node3D).rotation = Vector3(0.0, 0.0, ik.y - ik.x)
	var duck := sin(PI * clampf((q - 0.08) / 0.84, 0.0, 1.0))   # il se penche pour passer sous le pavillon
	var sit := _ease((q - 0.55) / 0.45)
	(rig["spine"] as Node3D).rotation = Vector3(-0.30 * duck, 0.0, -0.78 * duck + 0.26 * sit)
	(rig["chest"] as Node3D).rotation = Vector3.ZERO
	(rig["head"] as Node3D).rotation = Vector3(0.12 * duck, 0.0, 0.30 * duck - 0.18 * sit)
	for tag in ["l", "r"]:
		var s := -1.0 if tag == "l" else 1.0
		(rig["sh_" + tag] as Node3D).rotation = Vector3(-s * 0.10, 0.0, 0.62 * duck + 0.42 * sit)
		(rig["el_" + tag] as Node3D).rotation = Vector3(0.0, 0.0, 0.5 * duck + 0.95 * sit)


## Bras droit levé, main qui va et vient.
func _wave(time: float, w: float) -> void:
	var rig: Dictionary = client.get_meta("rig")
	var sh: Node3D = rig["sh_r"]
	var el: Node3D = rig["el_r"]
	sh.rotation = sh.rotation.lerp(Vector3(-2.25, 0.0, 0.25), w)
	el.rotation = el.rotation.lerp(Vector3(-0.35 + 0.38 * sin(time * 9.0), 0.0, 0.15), w)
