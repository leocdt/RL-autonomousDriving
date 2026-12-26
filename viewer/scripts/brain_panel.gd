extends Control
## Le réseau de conduite ouvert, en direct : ses 512 neurones cachés, les zones repérées par
## `scripts/brain_map.py` et l'effet de chacune sur la décision. Un clic sur une zone l'éteint ou la rallume.
##
## Un point brille quand le neurone s'écarte de son repos. Les traits sont les liaisons qui transportent le
## plus de signal vers chaque neurone des zones.

signal zone_clicked(key: String)

const W := 590.0
const H := 442.0
const DIM := Color(0.72, 0.76, 0.82)
const FAINT := Color(1, 1, 1, 0.13)
const OFF := Color(1.0, 0.42, 0.32)
const COLORS := {"regles": Color(1.0, 0.36, 0.3), "obstacles": Color(1.0, 0.8, 0.25), "volant": Color(0.38, 0.72, 1.0),
		"hasard": Color(0.78, 0.8, 0.86)}
const GREY := Color(0.62, 0.66, 0.72)
const N := 256                           # neurones par couche
const CARD := Rect2(176, 44, 250, 66)    # première zone ; les suivantes dessous
const STEP := 74.0

var groups: Array = []
var links: Array = []                    # [neurone couche 1, position couche 2, couleur, poids]
var col1: PackedColorArray = []          # couleur de chaque neurone de la couche 1
var alive: Array = [{}, {}]
var others: Array = []                   # neurones de la couche 2 hors des zones
var pos1: PackedVector2Array = []
var pos2 := {}                           # neurone de la couche 2 -> position
var level := PackedFloat32Array()        # activité affichée (lissée)
var state: Dictionary = {}
var action: Array = [0.0, 0.0]
var wanted: Array = []                   # zones que l'utilisateur veut éteintes (l'effet suit d'une seconde)
var asleep := false                      # un autre réseau conduit (stationnement, autoroute)
var other := "Le réseau de stationnement conduit : c'est un autre cerveau."
var hover := -1


func _init() -> void:
	custom_minimum_size = Vector2(W, H)
	level.resize(2 * N)


func setup(spec: Dictionary) -> void:
	groups = spec["groups"]
	for k in 2:
		for i in spec["alive"][k]:
			alive[k][int(i)] = true
	var names := groups.map(func(g): return g["key"])
	for i in N:
		var f := int(spec["family"][0][i])
		col1.append(COLORS[names[f]] if f >= 0 else GREY)
		pos1.append(Vector2(6 + (i % 11) * 11.4, 52 + (i / 11) * 13.0))
	var owner := {}
	for g in groups.size():
		var idx: Array = groups[g]["neurons"]
		for j in idx.size():
			pos2[int(idx[j])] = Vector2(CARD.position.x + 18 + j * 11.3, CARD.position.y + STEP * g + 47)
			owner[int(idx[j])] = g
	for i in N:
		if not pos2.has(i):
			var j := others.size()
			others.append(i)
			pos2[i] = Vector2(CARD.position.x + 5 + (j % 44) * 5.6, 364 + (j / 44) * 7.0)
	for l in spec["links"]:
		links.append([int(l[0]), pos2[int(l[1])], COLORS[names[owner[int(l[1])]]], absf(float(l[2])), owner[int(l[1])]])


## br : état envoyé par Python à la dernière décision ; sleeping : c'est le réseau de stationnement qui conduit.
func show_state(br: Dictionary, act: Array, zones_wanted: Array, sleeping: bool) -> void:
	asleep = sleeping
	wanted = zones_wanted
	if not asleep and not br.is_empty():
		state = br
		action = act
	var txt: String = state.get("n", "")
	for i in level.size():
		var v := 0.0 if asleep or txt == "" else (txt.unicode_at(i) - 48) / 9.0
		level[i] = lerpf(level[i], v, 0.25)
	queue_redraw()


func _card(g: int) -> Rect2:
	return Rect2(CARD.position + Vector2(0, STEP * g), CARD.size)


func _card_at(p: Vector2) -> int:
	for g in groups.size():
		if _card(g).has_point(p):
			return g
	return -1


func _gui_input(e: InputEvent) -> void:
	if e is InputEventMouse:
		hover = _card_at(e.position)
		mouse_default_cursor_shape = CURSOR_POINTING_HAND if hover >= 0 else CURSOR_ARROW
	if e is InputEventMouseButton and e.pressed and e.button_index == MOUSE_BUTTON_LEFT and hover >= 0:
		zone_clicked.emit(groups[hover]["key"])
		accept_event()


func _notification(what: int) -> void:
	if what == NOTIFICATION_MOUSE_EXIT:
		hover = -1


func _txt(p: Vector2, s: String, size_px: int, col := Color.WHITE, align := HORIZONTAL_ALIGNMENT_LEFT, w := -1.0) -> void:
	draw_string(ThemeDB.fallback_font, p, tr(s), align, w, size_px, col)


func speed_txt(kmh: float) -> String:
	return tr("l'arrêt") if kmh < 1.0 else "%d km/h" % roundi(kmh)


func turn_txt(u: float) -> String:
	return tr("tout droit") if absf(u) < 0.02 else tr("%d %% à gauche" if u > 0.0 else "%d %% à droite") % roundi(absf(u) * 100.0)


## Effet d'une zone, en clair : [texte, il se passe quelque chose].
func _effect(key: String, z: Array) -> Array:
	if key == "volant":
		var u := float(z[0])
		return [turn_txt(u) if absf(u) >= 0.02 else "aucun effet", absf(u) >= 0.02]
	var v := roundi(float(z[1]))
	return ["%s%d km/h" % ["−" if v < 0 else "+", absi(v)] if v != 0 else "aucun effet", absi(v) >= 2]


func _draw() -> void:
	if groups.is_empty() or (state.is_empty() and not asleep):
		return
	var off: Array = state.get("off", [])
	_txt(Vector2(0, 14), "Ce qu'il perçoit", 14, DIM)
	_txt(Vector2(CARD.position.x, 14), "Ce qu'il en fait", 14, DIM)
	_txt(Vector2(442, 14), "Effet sur la conduite", 14, DIM)
	_txt(Vector2(0, 32), "256 neurones", 13, Color(1, 1, 1, 0.45))
	_txt(Vector2(CARD.position.x, 32), "256 neurones · clic pour éteindre", 13, Color(1, 1, 1, 0.45))

	for g in groups.size():                                       # fonds des zones, sous les liaisons
		var key: String = groups[g]["key"]
		var dead := key in wanted
		var c: Color = COLORS[key]
		draw_style_box(_box(Color(0.3, 0.08, 0.07, 0.75) if dead else Color(c.r, c.g, c.b, 0.16 if hover == g else 0.08),
				Color(OFF, 0.9) if dead else Color(c, 0.75 if hover == g else 0.35)), _card(g))
	for l in links:
		if groups[l[4]]["key"] in off:
			continue
		var flow := clampf(level[l[0]] * l[3] * 1.1, 0.0, 1.0)
		if flow > 0.06:
			draw_line(pos1[l[0]] + Vector2(3, 0), l[1], Color(l[2], 0.5 * flow), 1.0, true)
	for i in N:
		_dot(pos1[i], 3.4, level[i], col1[i], alive[0].has(i))
	for i in others:
		_dot(pos2[i], 1.9, level[N + i], GREY, alive[1].has(i))
	_txt(Vector2(CARD.position.x, 398), tr("les %d autres") % others.size(), 13, Color(1, 1, 1, 0.45))

	for g in groups.size():
		_draw_zone(g, off)

	draw_line(Vector2(0, 408), Vector2(W, 408), FAINT, 1.0)
	if asleep:
		_txt(Vector2(0, 432), other, 15, DIM)
		return
	_txt(Vector2(0, 432), tr("Il vise %s") % speed_txt(float(action[1])), 17)
	if off.is_empty():
		_txt(Vector2(230, 432), tr("volant : %s") % turn_txt(float(action[0])), 15, DIM)
	else:
		var full: Array = state["full"]
		var differs := absf(float(full[1]) - float(action[1])) >= 4.0 or absf(float(full[0]) - float(action[0])) >= 0.1
		_txt(Vector2(230, 432), tr("intact, il viserait %s, %s") % [speed_txt(float(full[1])), turn_txt(float(full[0]))], 15, OFF if differs else DIM)


func _draw_zone(g: int, off: Array) -> void:
	var r := _card(g)
	var key: String = groups[g]["key"]
	var c: Color = COLORS[key]
	var dead: bool = key in off
	_txt(r.position + Vector2(12, 24), groups[g]["label"], 15, Color(1, 1, 1, 0.55) if dead else Color.WHITE)
	_txt(r.position + Vector2(0, 24), str(6 + g), 13, DIM, HORIZONTAL_ALIGNMENT_RIGHT, r.size.x - 10)
	for i in groups[g]["neurons"]:
		var p: Vector2 = pos2[int(i)]
		if dead:
			draw_line(p - Vector2(3, 3), p + Vector2(3, 3), Color(OFF, 0.75), 1.4, true)
			draw_line(p - Vector2(3, -3), p + Vector2(3, -3), Color(OFF, 0.75), 1.4, true)
		else:
			_dot(p, 4.2, level[N + int(i)], c, true)
	var x := r.end.x + 16
	var y := r.position.y
	if asleep:
		_txt(Vector2(x, y + 38), "en sommeil", 15, Color(1, 1, 1, 0.4))
		return
	var fx := _effect(key, state["z"][key])
	if (key in wanted) != dead:
		_txt(Vector2(x, y + 38), "s'éteint…" if not dead else "se rallume…", 15, DIM)
	elif dead:
		_txt(Vector2(x, y + 28), "éteinte", 16, OFF)
		_txt(Vector2(x, y + 48), (tr("ferait %s") % fx[0]) if fx[1] else "ne ferait rien ici", 13, Color.WHITE if fx[1] else Color(1, 1, 1, 0.45))
	else:
		if fx[1]:
			draw_line(Vector2(r.end.x, y + 33), Vector2(x - 4, y + 33), c, 2.5)
		_txt(Vector2(x, y + 38), fx[0], 17 if fx[1] else 14, Color.WHITE if fx[1] else Color(1, 1, 1, 0.4))


func _dot(p: Vector2, r: float, a: float, col: Color, living: bool) -> void:
	if not living:
		draw_circle(p, r * 0.45, Color(1, 1, 1, 0.12))
		return
	if a > 0.3 and r > 3.0:
		draw_circle(p, r * 1.9, Color(col, 0.16 * a))
	draw_circle(p, r * (0.62 + 0.38 * a), Color(1, 1, 1, 0.16).lerp(col.lerp(Color.WHITE, 0.35 * a * a), clampf(a * 1.25, 0.0, 1.0)))


func _box(bg: Color, edge: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = edge
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(9)
	return sb
