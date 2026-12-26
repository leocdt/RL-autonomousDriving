extends CanvasLayer
## Carte d'une région, pour commander le taxi : un clic pour le passager, un clic pour sa destination.
## Molette : zoom ; glisser : déplacer la carte ; clic droit : reprendre le dernier point.
## Pendant la course (touche M), la même carte montre où en est la voiture : voir `show_ride`.

signal chosen(client: Vector2, dest: Vector2)
signal cancelled

const INK := Color(0.93, 0.95, 0.97)
const DIM := Color(0.66, 0.71, 0.78)
const PANEL := Color(0.05, 0.065, 0.09, 0.92)
const ACCENT := Color(0.35, 0.7, 1.0)
const PINK := Color(0.95, 0.45, 0.85)
const GREEN := Color(0.3, 0.95, 0.5)
const CAR := Color(1.0, 0.3, 0.28)

var data: Dictionary = {}
var board: Control
var title: Label
var hint: Label
var go: Button
var redo: Button
var zoom := 1.0
var middle := Vector2.ZERO                # centre de la vue, en mètres
var roads: Array = []                     # {pts (écran avant zoom), zone, w}
var homes: Array = []
var fast: Array = []
var picks: Array = []                     # Vector2 du monde
var car := Vector2.INF
var hover := Vector2.INF
var press := Vector2.INF
var dragging := false
var row: HBoxContainer
var back: ColorRect
var live := false                         # course en cours : on regarde, on ne choisit plus
var route := PackedVector2Array()
var done := 0                             # points de l'itinéraire déjà parcourus
var heading := 0.0
var others: Array = []
var stage := 0
var low := Vector2.ZERO                   # coins de la région
var high := Vector2.ZERO


func _ready() -> void:
	layer = 30
	back = ColorRect.new()
	back.color = Color(0.075, 0.095, 0.11)
	back.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(back)
	board = Control.new()
	board.set_anchors_preset(Control.PRESET_FULL_RECT)
	board.clip_contents = true
	board.draw.connect(_paint)
	board.gui_input.connect(_input_board)
	board.resized.connect(func(): board.queue_redraw())
	add_child(board)
	var box := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = PANEL
	sb.set_corner_radius_all(12)
	sb.content_margin_left = 22
	sb.content_margin_right = 22
	sb.content_margin_top = 14
	sb.content_margin_bottom = 16
	box.add_theme_stylebox_override("panel", sb)
	box.position = Vector2(22, 20)
	add_child(box)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	box.add_child(col)
	title = _label("Chargement de la région…", 24, INK)
	col.add_child(title)
	hint = _label("La première fois, elle met une quinzaine de secondes à se construire.", 14, DIM)
	col.add_child(hint)
	row = HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	col.add_child(row)
	go = _button("Appeler la voiture", ACCENT)
	go.pressed.connect(_confirm)
	row.add_child(go)
	redo = _button("Recommencer", Color(1, 1, 1, 0.1))
	redo.pressed.connect(func():
		picks.clear()
		_refresh())
	row.add_child(redo)
	var lucky := _button("Au hasard", Color(1, 1, 1, 0.1))
	lucky.pressed.connect(_random)
	row.add_child(lucky)
	var quit := _button("Menu", Color(1, 1, 1, 0.1))
	quit.pressed.connect(func(): cancelled.emit())
	row.add_child(quit)
	go.visible = false
	redo.visible = false


func _label(txt: String, px: int, col: Color) -> Label:
	var l := Label.new()
	l.text = txt
	l.add_theme_font_size_override("font_size", px)
	l.add_theme_color_override("font_color", col)
	return l


func _button(txt: String, col: Color) -> Button:
	var b := Button.new()
	b.text = txt
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size", 16)
	for st in ["normal", "hover", "pressed"]:
		var sb := StyleBoxFlat.new()
		sb.bg_color = col.lightened(0.15) if st == "hover" else col
		sb.set_corner_radius_all(8)
		sb.content_margin_left = 16
		sb.content_margin_right = 16
		sb.content_margin_top = 8
		sb.content_margin_bottom = 8
		b.add_theme_stylebox_override(st, sb)
	for c in ["font_color", "font_hover_color", "font_pressed_color"]:
		b.add_theme_color_override(c, Color(0.03, 0.06, 0.1) if col == ACCENT else INK)
	return b


## start : où attend la voiture (Vector2.INF : elle choisira elle-même son point de départ).
func setup(region: Dictionary, start: Vector2) -> void:
	data = region
	car = start
	var lo := Vector2(1e9, 1e9)
	var hi := Vector2(-1e9, -1e9)
	for r in region["roads"]:
		var pl := PackedVector2Array()
		for p in r["pts"]:
			var q := Vector2(p[0], -p[1])
			pl.append(q)
			lo = lo.min(q)
			hi = hi.max(q)
		roads.append({"pts": pl, "zone": int(r["zone"])})
	for ax in region["axes"]:
		var pl := PackedVector2Array()
		for p in ax:
			pl.append(Vector2(p[0], -p[1]))
		fast.append(pl)
	for b in region["buildings"]:
		var c := Vector2(b[0], -b[1])
		var x := Vector2.from_angle(-float(b[4])) * float(b[2]) / 2.0
		var y := x.orthogonal().normalized() * float(b[3]) / 2.0
		homes.append(PackedVector2Array([c + x + y, c + x - y, c - x - y, c - x + y]))
	low = lo
	high = hi
	fit()
	_refresh()


## Toute la région à l'écran.
func fit() -> void:
	var room := board.size - Vector2(80, 200)
	middle = (low + high) / 2.0
	zoom = clampf(minf(room.x / (high.x - low.x), room.y / (high.y - low.y)), 0.05, 4.0)
	middle.y -= 40.0 / zoom
	board.queue_redraw()


## Pendant la course : itinéraire, passager, destination, et la voiture qui avance (`follow`).
func show_ride(region: Dictionary, line: Array, client: Array, dest: Array) -> void:
	live = true
	row.visible = false
	back.color.a = 0.95
	for p in line:
		route.append(Vector2(p[0], -float(p[1])))
	picks = [Vector2(client[0], -float(client[1])), Vector2(dest[0], -float(dest[1]))]
	setup(region, Vector2.INF)


func follow(at: Vector2, yaw: float, passed: int, traffic: Array, step: int, txt: String) -> void:
	car = at
	heading = -yaw
	done = passed
	others = traffic
	stage = step
	title.text = txt
	board.queue_redraw()


func _refresh() -> void:
	if live:
		hint.text = "M ou Échap : fermer · molette : zoom · glisser : déplacer"
		return
	go.visible = picks.size() == 2
	redo.visible = not picks.is_empty()
	title.text = ["Où est le passager ?", "Où veut-il aller ?", "Prêt"][picks.size()]
	hint.text = ["Clique sur une rue. Molette : zoom, glisser : déplacer la carte.", "Clique sur sa destination, dans une ville, à la campagne, où tu veux.",
			"La voiture choisit seule son itinéraire, par la route ou par l'autoroute."][picks.size()]
	board.queue_redraw()


func to_screen(p: Vector2) -> Vector2:
	return (p - middle) * zoom + board.size / 2.0


func to_world(p: Vector2) -> Vector2:
	return (p - board.size / 2.0) / zoom + middle


## Point de rue accessible le plus proche (pas sur l'autoroute, ni sur ses bretelles).
func nearest(q: Vector2) -> Vector2:
	var best := 1e18
	var out := Vector2.INF
	for r in roads:
		if r["zone"] >= 4:
			continue
		var pl: PackedVector2Array = r["pts"]
		for i in pl.size() - 1:
			var c := Geometry2D.get_closest_point_to_segment(q, pl[i], pl[i + 1])
			var d := c.distance_squared_to(q)
			if d < best:
				best = d
				out = c
	return out


func _input_board(e: InputEvent) -> void:
	if data.is_empty():
		return
	if e is InputEventMouseButton:
		if e.pressed and e.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
			var at := to_world(e.position)
			zoom = clampf(zoom * (1.18 if e.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0 / 1.18), 0.08, 5.0)
			middle += at - to_world(e.position)
		elif e.button_index == MOUSE_BUTTON_LEFT:
			if e.pressed:
				press = e.position
				dragging = false
			elif press != Vector2.INF:
				if not dragging and not live and picks.size() < 2:
					pick(to_world(e.position))
				press = Vector2.INF
		elif e.pressed and e.button_index == MOUSE_BUTTON_RIGHT and not live and not picks.is_empty():
			picks.pop_back()
			_refresh()
	elif e is InputEventMouseMotion:
		if press != Vector2.INF and (dragging or press.distance_to(e.position) > 6.0):
			dragging = true
			middle -= e.relative / zoom
		hover = nearest(to_world(e.position)) if picks.size() < 2 and not dragging else Vector2.INF
	board.queue_redraw()


func pick(q: Vector2) -> void:
	var p := nearest(q)
	if not picks.is_empty() and p.distance_to(picks[0]) < 60.0:
		hint.text = "Trop près du passager : choisis un endroit plus loin."
		return
	picks.append(p)
	hover = Vector2.INF
	# on garde le côté de la rue où l'on a cliqué : la voiture s'arrêtera de ce côté
	picks[picks.size() - 1] += (q - p).limit_length(5.0)
	_refresh()


func _random() -> void:
	if data.is_empty():
		return
	picks.clear()
	var ok := roads.filter(func(r): return r["zone"] < 3 and r["pts"].size() > 8)
	while picks.size() < 2:
		var pl: PackedVector2Array = ok[randi() % ok.size()]["pts"]
		pick(pl[pl.size() / 2])


func _confirm() -> void:
	if picks.size() == 2:
		chosen.emit(Vector2(picks[0].x, -picks[0].y), Vector2(picks[1].x, -picks[1].y))


func _unhandled_input(e: InputEvent) -> void:
	if not visible:
		return
	if e is InputEventKey and e.pressed and not e.echo:
		if e.keycode == KEY_ESCAPE:
			get_viewport().set_input_as_handled()
			cancelled.emit()
		elif not live and e.keycode in [KEY_ENTER, KEY_KP_ENTER]:
			get_viewport().set_input_as_handled()
			_confirm()


func _paint() -> void:
	if data.is_empty():
		return
	board.draw_set_transform(board.size / 2.0 - middle * zoom, 0.0, Vector2(zoom, zoom))
	for z in data["towns"]:
		board.draw_rect(Rect2(z[0], -float(z[3]), float(z[2]) - float(z[0]), float(z[3]) - float(z[1])), Color(0.13, 0.155, 0.175))
	for h in homes:
		board.draw_colored_polygon(h, Color(0.22, 0.25, 0.285))
	var thin := 1.0 / zoom
	for pl in fast:
		board.draw_polyline(pl, Color(0.16, 0.3, 0.55), maxf(11.0, 4.5 * thin))
		board.draw_polyline(pl, Color(0.36, 0.56, 0.9), maxf(8.0, 3.0 * thin))
	for r in roads:
		var col: Color = [Color(0.62, 0.65, 0.7), Color(0.6, 0.58, 0.45), Color(0.62, 0.65, 0.7), Color(0.72, 0.66, 0.42), Color(0.36, 0.56, 0.9), Color(0.72, 0.66, 0.42)][r["zone"]]
		board.draw_polyline(r["pts"], col, maxf(7.0, 1.8 * thin))
	if route.size() > 1:
		var here := clampi(done, 0, route.size() - 1)
		if here > 0:
			board.draw_polyline(route.slice(0, here + 1), Color(0.5, 0.42, 0.5, 0.9), maxf(6.0, 3.0 * thin), true)
		if here < route.size() - 1:
			board.draw_polyline(route.slice(here), Color(0.05, 0.03, 0.06, 0.9), maxf(13.0, 7.5 * thin), true)
			board.draw_polyline(route.slice(here), Color(1.0, 0.62, 0.2), maxf(9.0, 4.5 * thin), true)
	for c in others:
		board.draw_circle(Vector2(c[1], -float(c[2])), maxf(2.2, 1.6 * thin), Color(1, 1, 1, 0.75))
	board.draw_set_transform(Vector2.ZERO)
	var font := ThemeDB.fallback_font
	for t in data["labels"]:
		var at := to_screen(Vector2(t[0], -t[1]))
		var w := font.get_string_size(t[2], HORIZONTAL_ALIGNMENT_LEFT, -1, 20).x
		board.draw_string_outline(font, at - Vector2(w / 2.0, 0), t[2], HORIZONTAL_ALIGNMENT_LEFT, -1, 20, 7, Color(0.03, 0.04, 0.06, 0.9))
		board.draw_string(font, at - Vector2(w / 2.0, 0), t[2], HORIZONTAL_ALIGNMENT_LEFT, -1, 20, INK)
	if live:
		if stage < 2:
			_pin(picks[0], PINK, "Passager")
		_pin(picks[1], GREEN, "Destination")
		if car != Vector2.INF:
			var c := to_screen(car)
			var f := Vector2.from_angle(heading)
			var side := f.orthogonal()
			board.draw_circle(c, 17.0, Color(CAR, 0.25))
			var arrow := PackedVector2Array([c + f * 14.0, c - f * 9.0 + side * 9.0, c - f * 4.0, c - f * 9.0 - side * 9.0])
			board.draw_colored_polygon(arrow, CAR)
			board.draw_polyline(arrow + PackedVector2Array([arrow[0]]), Color.WHITE, 1.5, true)
		return
	if car != Vector2.INF:
		_pin(Vector2(car.x, -car.y), CAR, "Taxi")
	if hover != Vector2.INF:
		board.draw_circle(to_screen(hover), 7.0, PINK if picks.is_empty() else GREEN)
	for k in picks.size():
		_pin(picks[k], [PINK, GREEN][k], ["Passager", "Destination"][k])


func _pin(p: Vector2, col: Color, name_: String) -> void:
	var txt := tr(name_)
	var at := to_screen(p)
	board.draw_colored_polygon(PackedVector2Array([at, at + Vector2(-9, -20), at + Vector2(9, -20)]), col)
	board.draw_circle(at + Vector2(0, -25), 11.5, col)
	board.draw_circle(at + Vector2(0, -25), 4.5, Color(0.05, 0.06, 0.08))
	var font := ThemeDB.fallback_font
	board.draw_string_outline(font, at + Vector2(17, -19), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, 6, Color(0.03, 0.04, 0.06, 0.9))
	board.draw_string(font, at + Vector2(17, -19), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, INK)
