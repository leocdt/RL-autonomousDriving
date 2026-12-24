extends Node3D
## Dessine ce que l'agent reçoit en entrée et ce qu'il décide : rayons du lidar, points de l'itinéraire
## qu'il regarde, ligne d'arrêt, passage piéton, piétons et véhicule pris en compte, trajectoire commandée
## par le volant (verte s'il accélère, rouge s'il freine). Plus un élément fait ralentir le réseau, plus
## son trait est marqué. Les données viennent de la simulation (clés lid, see, a, fx de chaque image).

const WorldBuilder = preload("res://scripts/world_builder.gd")
const LIGHT_COL := [Color(0.2, 0.95, 0.4), Color(1.0, 0.7, 0.1), Color(1.0, 0.2, 0.15)]
const PED := Color(1.0, 0.82, 0.25)
const CAR := Color(0.45, 0.7, 1.0)
const HAZARD := Color(1.0, 0.25, 0.7)
const HALF_CAR := 2.3

var main: Node3D
var im := ImmediateMesh.new()
var angles := {"drive": [], "parking": []}
var reach := {"drive": 50.0, "parking": 15.0}
var preview: Array = []
var drawing := false


func setup(viewer: Node3D) -> void:
	main = viewer
	name = "Perception"
	var d: Dictionary = viewer.data
	if d.has("sense"):
		angles["drive"] = d["sense"]["angles"]
		reach["drive"] = d["sense"]["range"]
		preview = d["sense"]["preview"]
	if d.has("parking") and d["parking"].has("lidar"):
		angles["parking"] = d["parking"]["lidar"]["angles"]
		reach["parking"] = d["parking"]["lidar"]["range"]
	var mi := MeshInstance3D.new()
	mi.mesh = im
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.vertex_color_use_as_albedo = true
	m.vertex_color_is_srgb = true
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 200.0
	add_child(mi)


func _quad(a: Vector3, b: Vector3, c: Vector3, d: Vector3, ca: Color, cb: Color) -> void:
	for q in [[a, ca], [b, ca], [c, cb], [a, ca], [c, cb], [d, cb]]:
		im.surface_set_color(q[1])
		im.surface_add_vertex(q[0])


## Trait plat de largeur w entre deux points du plan (couleur ca au départ, cb à l'arrivée).
func _line(p: Vector2, q: Vector2, w: float, h: float, ca: Color, cb: Color) -> void:
	var d := q - p
	if d.length_squared() < 1e-4:
		return
	var n := Vector2(-d.y, d.x).normalized() * w / 2.0
	_quad(WorldBuilder.v2(p + n, h), WorldBuilder.v2(p - n, h), WorldBuilder.v2(q - n, h), WorldBuilder.v2(q + n, h), ca, cb)


func _ring(c: Vector2, r: float, w: float, h: float, col: Color) -> void:
	var prev := c + Vector2(r, 0)
	for k in range(1, 21):
		var p := c + Vector2.from_angle(TAU * k / 20.0) * r
		_line(prev, p, w, h, col, col)
		prev = p


func _disc(c: Vector2, r: float, h: float, col: Color) -> void:
	for k in 8:
		for q in [c, c + Vector2.from_angle(TAU * k / 8.0) * r, c + Vector2.from_angle(TAU * (k + 1) / 8.0) * r]:
			im.surface_set_color(col)
			im.surface_add_vertex(WorldBuilder.v2(q, h))


static func _a(c: Color, alpha: float) -> Color:
	return Color(c.r, c.g, c.b, alpha)


func update(fr: Dictionary, ex: float, ey: float, yaw: float, v: float, i: int, view: String) -> void:
	im.clear_surfaces()
	if not (fr.has("lid") or fr.has("see") or fr.has("hw")):
		return
	im.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	var ego := Vector2(ex, ey)
	_disc(ego, 0.01, 0.0, Color(0, 0, 0, 0))                     # jamais de surface vide
	var lid: Array = fr.get("lid", [])
	var ang: Array = angles[view]
	var far: float = reach[view]
	var park := view == "parking"
	for k in mini(lid.size(), ang.size()):
		var d: float = lid[k]
		var dir := Vector2.from_angle(yaw + float(ang[k]))
		var u := clampf(d / (4.0 if park else 16.0), 0.0, 1.0)
		var col := Color(1.0, 0.25, 0.15).lerp(Color(0.25, 0.95, 0.55), u)
		var hit := d < far - 0.05
		var w := 0.03 if park else 0.05
		_line(ego + dir * minf(0.9, d), ego + dir * d, w, 0.5 if park else 0.35, _a(col, 0.1), _a(col, 0.6 if hit else 0.05))
		if hit:
			_disc(ego + dir * d, 0.07 if park else 0.16, 0.5 if park else 0.35, _a(col, 0.95))
	if not park:
		_draw_road(fr, ego, yaw, v, i)
	im.surface_end()


## Autoroute : les six voisins que reçoit le réseau, et la fenêtre dans la voie d'à côté (verte : personne n'aura à freiner fort).
func _draw_highway(fr: Dictionary, ego: Vector2, yaw: float, v: float) -> void:
	var hw: Dictionary = fr["hw"]
	var way = main.highway
	var s: float = hw["s"]
	var lane := int(hw["lane"])
	var dir := int(hw.get("dir", 0))
	var nose := ego + Vector2.from_angle(yaw) * 2.4
	for side in [["left", 1], ["right", -1]]:
		if not hw.has(side[0]) or (side[0] == "right" and hw.has("left") and hw.has("front") and float(hw["front"][0]) < 90.0):
			continue
		var w: Array = hw[side[0]]
		var good := int(w[3]) == 1
		var col := Color(0.25, 0.95, 0.45) if good else Color(1.0, 0.3, 0.25)
		var y0 := (lane + int(side[1])) * 3.5 + 0.35
		var a := s - 2.3 - minf(float(w[1]), 70.0)
		var b := s + 2.3 + minf(float(w[0]), 70.0)
		if b - a < 1.0:
			continue
		var k := maxi(int((b - a) / 5.0), 1)
		for j in k:
			var p := lerpf(a, b, float(j) / k)
			var q := lerpf(a, b, float(j + 1) / k)
			var al := 0.17 * (1.0 - 0.75 * absf((p + q) / 2.0 - s) / 72.0)
			_quad(WorldBuilder.v2(way.at(p, y0, dir), 0.03), WorldBuilder.v2(way.at(p, y0 + 2.8, dir), 0.03), WorldBuilder.v2(way.at(q, y0 + 2.8, dir), 0.03),
					WorldBuilder.v2(way.at(q, y0, dir), 0.03), _a(col, al), _a(col, al))
	var near: Array = hw["near"]
	for car in fr["c"]:
		var at := near.find(int(car[0]))
		if at < 0:
			continue
		var half := 8.25 if int(car[5]) == 0 else 2.3
		var c := Vector2(car[1], car[2])
		var f := Vector2.from_angle(float(car[3]))
		var n := Vector2(-f.y, f.x)
		var strong := at == 2 or (at == 5 and hw.has("left") and int(hw["left"][3]) == 0)      # celui de devant ; celui qui arrive à gauche
		var tint := CAR if at != 5 else Color(1.0, 0.55, 0.15)
		var al := 0.95 if strong else 0.4
		var cor := [c + f * (half + 0.3) + n * 1.4, c + f * (half + 0.3) - n * 1.4, c - f * (half + 0.3) - n * 1.4, c - f * (half + 0.3) + n * 1.4]
		for q in 4:
			_line(cor[q], cor[(q + 1) % 4], 0.12, 0.1, _a(tint, al), _a(tint, al))
		if at == 2:
			_line(nose, c - f * half, 0.08, 0.3, _a(tint, 0.15), _a(tint, 0.8))


func _draw_road(fr: Dictionary, ego: Vector2, yaw: float, v: float, i: int) -> void:
	if fr.has("hw"):
		_draw_highway(fr, ego, yaw, v)
		return
	var see: Dictionary = fr.get("see", {})
	var fx: Array = fr.get("fx", [0.0, 0.0, 0.0])
	var a: Array = fr.get("a", [0.0, 0.0, 0.0])
	var s0: float = main.ego_s[i]
	var fwd := Vector2.from_angle(yaw)
	var nose := ego + fwd * 2.4
	for p in preview:                                             # points de l'itinéraire regardés
		if s0 + float(p) < main.route_cum[main.route_cum.size() - 1]:
			_disc(main.route_point(s0 + float(p)), 0.22, 0.13, Color(1, 1, 1, 0.85))

	# trajectoire commandée : arc de braquage sur 1,6 s
	var delta := float(a[0]) * minf(0.6, atan(2.7 * 6.0 / maxf(v * v, 1e-3)))
	var now := absf(v) * 3.6
	var target := float(a[1])
	var col := Color(0.3, 0.95, 0.5) if target > now + 1.5 else (Color(1.0, 0.4, 0.3) if target < now - 1.5 else Color(0.85, 0.9, 1.0))
	var q := ego
	var h := yaw
	var step := maxf(v * 1.6, 3.0) / 12.0
	var beta := atan(0.5 * tan(delta))
	for k in 16:
		var q2 := q + Vector2.from_angle(h + beta) * step
		h += step / 1.35 * sin(beta)
		if k >= 4:
			var side := Vector2.from_angle(h + PI / 2) * 0.85
			var al := 0.85 * (1.0 - k / 17.0)
			_line(q + side, q2 + side, 0.12, 0.12, _a(col, al), _a(col, al))
			_line(q - side, q2 - side, 0.12, 0.12, _a(col, al), _a(col, al))
		q = q2

	if see.has("stop") and int(see["stop"][1]) != 4:              # ligne d'arrêt : couleur du feu (4 : arrêt devant les places)
		var st: Array = see["stop"]
		var c: Color = LIGHT_COL[clampi(int(st[2]), 0, 2)] if int(st[1]) == 1 else LIGHT_COL[2]
		_across(s0 + HALF_CAR + float(st[0]), 1.7, c, nose, float(fx[0]))
	if see.has("cw"):                                             # passage piéton : jaune s'il est occupé
		var cw: Array = see["cw"]
		_across(s0 + HALF_CAR + float(cw[0]), 3.6, PED if int(cw[1]) == 1 else Color(1, 1, 1), nose, 0.0, 0.9 if int(cw[1]) == 1 else 0.35)
	var where := {}
	for p in fr["p"]:
		where[int(p[0])] = Vector2(p[1], p[2])
	for id in see.get("peds", []):
		if where.has(int(id)):
			var pos: Vector2 = where[int(id)]
			_ring(pos, 0.62, 0.1, 0.2, _a(PED, 0.95))
			_line(nose, pos, 0.05 + 0.1 * clampf(float(fx[1]) / 40.0, 0.0, 1.0), 0.3, _a(PED, 0.15), _a(PED, 0.9 if float(fx[1]) >= 1.0 else 0.45))
	if fr.has("hz") and see.has("hz"):                            # enfant ou animal qui surgit
		var hp := Vector2(fr["hz"][1], fr["hz"][2])
		var hx: float = fx[3] if fx.size() > 3 else 0.0
		_ring(hp, 0.95 if int(fr["hz"][0]) != 2 else 2.9, 0.16, 0.2, _a(HAZARD, 0.95))
		_line(nose, hp, 0.10 + 0.16 * clampf(hx / 40.0, 0.0, 1.0), 0.3, _a(HAZARD, 0.25), _a(HAZARD, 0.95))
	for c in see.get("cross", []):                                # route prioritaire : voitures vues, ou cachées (gris)
		var p := Vector2(c[0], c[1])
		var seen := int(c[2]) == 1
		var tint := Color(1.0, 0.55, 0.15) if seen else Color(0.75, 0.78, 0.82)
		_ring(p, 2.9, 0.18, 0.2, _a(tint, 0.95 if seen else 0.5))
		if seen:
			_line(nose, p, 0.06 + 0.14 * clampf(float(fx[2]) / 40.0, 0.0, 1.0), 0.3, _a(tint, 0.2), _a(tint, 0.9))
	if see.has("lead"):
		for car in fr["c"]:
			if int(car[0]) == int(see["lead"][0]):
				var c := Vector2(car[1], car[2])
				var f := Vector2.from_angle(float(car[3]))
				var n := Vector2(-f.y, f.x)
				var on := float(fx[2]) >= 1.0
				var al := 0.95 if on else 0.4
				var cor := [c + f * 2.55 + n * 1.15, c + f * 2.55 - n * 1.15, c - f * 2.55 - n * 1.15, c - f * 2.55 + n * 1.15]
				for k in 4:
					_line(cor[k], cor[(k + 1) % 4], 0.12, 0.1, _a(CAR, al), _a(CAR, al))
				_line(nose, c - f * 2.55, 0.06 + 0.12 * clampf(float(fx[2]) / 40.0, 0.0, 1.0), 0.3, _a(CAR, 0.15), _a(CAR, al))


## Barre en travers de la voie à l'abscisse s, reliée à la voiture si elle influence la décision.
func _across(s: float, half: float, col: Color, nose: Vector2, effect: float, alpha := 0.9) -> void:
	if s < 0.0 or s > main.route_cum[main.route_cum.size() - 1] + 1.0:    # au-delà du trait bleu (places), sa position est inconnue
		return
	var p: Vector2 = main.route_point(s)
	var h: float = main._route_heading(s)
	var n := Vector2.from_angle(h + PI / 2)
	_line(p - n * half, p + n * half, 0.28, 0.14, _a(col, alpha), _a(col, alpha))
	if effect >= 1.0:
		_line(nose, p, 0.08 + 0.2 * clampf(effect / 50.0, 0.0, 1.0), 0.16, _a(col, 0.15), _a(col, 0.85))
