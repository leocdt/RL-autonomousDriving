extends CanvasLayer
## Interface : bandeau titre, compteur de vitesse et panneau de limitation, prochain événement
## (feu avec pastille de couleur, stop, passage piéton) et sa distance, raison de fin, frise de
## progression, aide. Variante stationnement : rapport D/R, distance et écart d'angle à la place.

signal camera_picked(mode: int)
signal perception_toggled
signal brain_toggled
signal zone_clicked(key: String)
signal eyes_toggled
signal menu_pressed
signal sound_toggled
signal event_pressed(what: String)
signal seek_requested(time: float)

const DecisionPanel = preload("res://scripts/decision_panel.gd")
const BrainPanel = preload("res://scripts/brain_panel.gd")
const EyesPanel = preload("res://scripts/eyes_panel.gd")
const CAMERAS := ["Poursuite", "Dessus", "Orbite", "Cinéma", "Conducteur"]
const BG := Color(0.04, 0.05, 0.07, 0.66)
const DIM := Color(0.72, 0.76, 0.82)

var title: Label
var sub: Label
var speed_lbl: Label
var unit_lbl: Label
var limit_ctrl: Control
var limit_val := 50
var limit_kind := "limit"            # "limit" (rond rouge) ou "parking" (carré bleu P)
var gear_lbl: Label
var ev_dot: Control
var ev_color := Color(0, 0, 0, 0)
var ev_lbl: Label
var ev2_lbl: Label
var banner: Label
var banner_panel: PanelContainer
var help: Label
var progress: ColorRect
var progress_bg: ColorRect
var bottom_panel: PanelContainer
var banner_hint: Label
var with_toolbar := false                  # course lancée depuis le menu : boutons cliquables
var cam_buttons: Array = []
var sight_button: Button
var sound_button: Button
var events_bar: VBoxContainer
var timeline: Control                      # frise cliquable avec repères
var marks: Array = []                      # [instant, couleur, nom]
var span := 1.0                            # durée représentée par la frise (s)
var frac := 0.0
var mouse_x := -1.0
var decision: DecisionPanel
var decision_box: PanelContainer
var brain: BrainPanel
var brain_box: PanelContainer              # remplace le panneau de décision quand il est ouvert
var brain_button: Button
var eyes: EyesPanel
var eyes_box: PanelContainer               # ce que voit le modèle caméra (à gauche, sous le titre)
var eyes_button: Button


func _panel(pos_anchor: Vector2, offset := Vector2.ZERO) -> PanelContainer:
	var p := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = BG
	sb.set_corner_radius_all(10)
	sb.content_margin_left = 14
	sb.content_margin_right = 14
	sb.content_margin_top = 8
	sb.content_margin_bottom = 8
	sb.shadow_color = Color(0, 0, 0, 0.25)
	sb.shadow_size = 4
	p.add_theme_stylebox_override("panel", sb)
	p.anchor_left = pos_anchor.x
	p.anchor_right = pos_anchor.x
	p.anchor_top = pos_anchor.y
	p.anchor_bottom = pos_anchor.y
	p.offset_left = offset.x
	p.offset_right = offset.x
	p.offset_top = offset.y
	p.offset_bottom = offset.y
	p.grow_horizontal = Control.GROW_DIRECTION_BEGIN if pos_anchor.x > 0.99 else (Control.GROW_DIRECTION_BOTH if pos_anchor.x > 0.01 else Control.GROW_DIRECTION_END)
	p.grow_vertical = Control.GROW_DIRECTION_BEGIN if pos_anchor.y > 0.99 else Control.GROW_DIRECTION_END
	add_child(p)
	return p


func _label(size: int, col := Color.WHITE) -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", col)
	return l


func _ready() -> void:
	layer = 10
	# --- titre (haut gauche)
	var tp := _panel(Vector2(0, 0), Vector2(14, 12))
	var tv := VBoxContainer.new()
	tv.add_theme_constant_override("separation", 0)
	tp.add_child(tv)
	title = _label(17)
	sub = _label(14, DIM)
	tv.add_child(title)
	tv.add_child(sub)

	# --- compteur (bas gauche)
	bottom_panel = _panel(Vector2(0, 1), Vector2(14, -14))
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 14)
	bottom_panel.add_child(hb)
	var sv := VBoxContainer.new()
	sv.add_theme_constant_override("separation", -8)
	speed_lbl = _label(46)
	speed_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	speed_lbl.custom_minimum_size = Vector2(84, 0)
	unit_lbl = _label(13, DIM)
	unit_lbl.text = "km/h"
	unit_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	sv.add_child(speed_lbl)
	sv.add_child(unit_lbl)
	hb.add_child(sv)
	limit_ctrl = Control.new()
	limit_ctrl.custom_minimum_size = Vector2(58, 58)
	limit_ctrl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	limit_ctrl.draw.connect(_draw_limit)
	hb.add_child(limit_ctrl)
	gear_lbl = _label(30, Color(0.6, 0.9, 1.0))
	gear_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	gear_lbl.visible = false
	hb.add_child(gear_lbl)
	var sep := ColorRect.new()
	sep.color = Color(1, 1, 1, 0.15)
	sep.custom_minimum_size = Vector2(1, 50)
	sep.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hb.add_child(sep)
	var ev := VBoxContainer.new()
	ev.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	ev.add_theme_constant_override("separation", 2)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	ev_dot = Control.new()
	ev_dot.custom_minimum_size = Vector2(20, 20)
	ev_dot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	ev_dot.draw.connect(_draw_dot)
	row.add_child(ev_dot)
	ev_lbl = _label(19)
	row.add_child(ev_lbl)
	ev.add_child(row)
	ev2_lbl = _label(14, DIM)
	ev.add_child(ev2_lbl)
	hb.add_child(ev)

	# --- bandeau de fin (haut centre)
	banner_panel = _panel(Vector2(0.5, 0.0), Vector2(0, 70))
	var bv := VBoxContainer.new()
	bv.add_theme_constant_override("separation", 2)
	banner_panel.add_child(bv)
	banner = _label(28)
	banner.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	bv.add_child(banner)
	banner_hint = _label(14, DIM)
	banner_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	banner_hint.visible = false
	bv.add_child(banner_hint)
	banner_panel.visible = false

	# --- frise de progression (tout en bas)
	progress_bg = ColorRect.new()
	progress_bg.color = Color(0, 0, 0, 0.35)
	progress_bg.anchor_left = 0
	progress_bg.anchor_right = 1
	progress_bg.anchor_top = 1
	progress_bg.anchor_bottom = 1
	progress_bg.offset_top = -4
	add_child(progress_bg)
	progress = ColorRect.new()
	progress.color = Color(0.35, 0.7, 1.0, 0.9)
	progress.anchor_top = 1
	progress.anchor_bottom = 1
	progress.offset_top = -4
	add_child(progress)

	# --- aide (bas centre)
	help = _label(13, Color(0.9, 0.92, 0.95))
	help.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	help.add_theme_constant_override("outline_size", 5)
	help.anchor_left = 0.5
	help.anchor_right = 0.5
	help.anchor_top = 1
	help.anchor_bottom = 1
	help.grow_horizontal = Control.GROW_DIRECTION_BOTH
	help.grow_vertical = Control.GROW_DIRECTION_BEGIN
	help.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	help.offset_top = -10
	help.offset_bottom = -10
	help.text = "Espace pause · ← → ±5 s · + − vitesse · 1 poursuite · 2 dessus · 3 orbite · 4 cinéma · 5 conducteur · M carte · I itinéraire · L lidar · R début · H aide"
	add_child(help)

	# --- décisions du réseau et boutons (haut droit)
	if with_toolbar:
		_build_toolbar()
	decision_box = _panel(Vector2(1, 0), Vector2(-14, 62 if with_toolbar else 12))
	decision = DecisionPanel.new()
	decision_box.add_child(decision)
	decision_box.visible = false
	brain_box = _panel(Vector2(1, 0), Vector2(-14, 62 if with_toolbar else 12))
	brain = BrainPanel.new()
	brain.zone_clicked.connect(func(key: String): zone_clicked.emit(key))
	(brain_box.get_theme_stylebox("panel") as StyleBoxFlat).bg_color.a = 0.86
	brain_box.add_child(brain)
	brain_box.visible = false
	eyes_box = _panel(Vector2(0, 0), Vector2(14, 82))
	eyes = EyesPanel.new()
	eyes_box.add_child(eyes)
	eyes_box.visible = false
	eyes_box.visibility_changed.connect(_place_events)
	eyes_box.item_rect_changed.connect(_place_events)
	get_viewport().size_changed.connect(_place_events)


func _build_toolbar() -> void:
	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 4)
	bar.anchor_left = 1
	bar.anchor_right = 1
	bar.offset_left = -14
	bar.offset_right = -14
	bar.offset_top = 12
	bar.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	add_child(bar)
	for k in CAMERAS.size():
		var b := _tool_button("%d  %s" % [k + 1, tr(CAMERAS[k])])
		b.pressed.connect(func(): camera_picked.emit(k))
		bar.add_child(b)
		cam_buttons.append(b)
	sight_button = _tool_button("L  Décisions")
	sight_button.pressed.connect(func(): perception_toggled.emit())
	bar.add_child(sight_button)
	brain_button = _tool_button("B  Cerveau")
	brain_button.pressed.connect(func(): brain_toggled.emit())
	bar.add_child(brain_button)
	eyes_button = _tool_button("Y  Yeux")
	eyes_button.pressed.connect(func(): eyes_toggled.emit())
	eyes_button.visible = false
	bar.add_child(eyes_button)
	sound_button = _tool_button("S  Son")
	sound_button.pressed.connect(func(): sound_toggled.emit())
	bar.add_child(sound_button)
	var m := _tool_button("Menu")
	m.toggle_mode = false
	m.pressed.connect(func(): menu_pressed.emit())
	bar.add_child(m)


## Boutons pour provoquer un imprévu pendant la course (colonne à gauche, sous le panneau de décision).
func set_events(on: bool, who: String) -> void:
	if events_bar:
		events_bar.queue_free()
		events_bar = null
	if not on:
		return
	events_bar = VBoxContainer.new()
	events_bar.add_theme_constant_override("separation", 4)
	add_child(events_bar)
	var l := _label(14, Color(0.9, 0.92, 0.95))
	l.text = "Provoquer"
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	l.add_theme_constant_override("outline_size", 5)
	events_bar.add_child(l)
	var list := [["E   Un %s surgit" % who, "crossing"], ["F   La voiture devant pile", "panic"], ["V   Voiture mal garée", "parked"], ["O   Feu orange", "amber"]]
	if who == "autoroute":
		list = [["E   Un bolide arrive à gauche", "crossing"], ["F   La voiture devant pile", "panic"], ["V   Un camion déboîte", "parked"]]
	for e in list:
		var b := _tool_button(e[0])
		b.toggle_mode = false
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.pressed.connect(func(): event_pressed.emit(e[1]))
		events_bar.add_child(b)
	_place_events()


## Les boutons « Provoquer » passent sous les images de la caméra, ou à leur droite si la fenêtre est trop basse.
func _place_events() -> void:
	if events_bar == null:
		return
	var at := Vector2(14, 346)
	if eyes_box.visible and eyes_box.anchor_left < 0.5:
		var r := eyes_box.get_rect()
		at = Vector2(14, r.end.y + 12)
		if at.y + events_bar.get_combined_minimum_size().y > bottom_panel.get_rect().position.y - 8:
			at = Vector2(r.end.x + 12, r.position.y)
	events_bar.position = at


func show_events(on: bool) -> void:
	if events_bar:
		events_bar.visible = on


func _tool_button(txt: String) -> Button:
	var b := Button.new()
	b.text = txt
	b.toggle_mode = true
	b.focus_mode = Control.FOCUS_NONE                  # Espace et les flèches restent au visualiseur
	b.add_theme_font_size_override("font_size", 14)
	for st in ["normal", "hover", "pressed", "hover_pressed"]:
		var sb := StyleBoxFlat.new()
		sb.set_corner_radius_all(8)
		sb.content_margin_left = 11
		sb.content_margin_right = 11
		sb.content_margin_top = 7
		sb.content_margin_bottom = 7
		sb.bg_color = Color(0.35, 0.7, 1.0, 0.95) if st.ends_with("pressed") else (Color(0.16, 0.19, 0.24, 0.85) if st == "hover" else BG)
		b.add_theme_stylebox_override(st, sb)
	b.add_theme_color_override("font_color", Color(0.9, 0.92, 0.95))
	for c in ["font_pressed_color", "font_hover_pressed_color"]:
		b.add_theme_color_override(c, Color(0.03, 0.06, 0.1))
	return b


func mark_sound(on: bool) -> void:
	if sound_button:
		sound_button.set_pressed_no_signal(on)


func mark_camera(mode: int) -> void:
	for k in cam_buttons.size():
		(cam_buttons[k] as Button).set_pressed_no_signal(k == mode)


## Le modèle caméra remplace le bouton « Cerveau » (non cartographié) par « Yeux ».
func use_eyes() -> void:
	if eyes_button:
		eyes_button.visible = true
		brain_button.visible = false


func show_eyes(on: bool) -> void:
	eyes_box.visible = on
	if eyes_button:
		eyes_button.set_pressed_no_signal(on)


func show_brain(on: bool) -> void:
	brain_box.visible = on
	if brain_button:
		brain_button.set_pressed_no_signal(on)


## Milieu de l'espace laissé libre par le réseau ouvert (fraction de la largeur) : bandeau et bilan s'y placent.
func free_center() -> float:
	var w := get_viewport().get_visible_rect().size.x
	if not brain_box.visible or w < 1200.0:
		return 0.5
	var shift := (brain_box.size.x + 14.0) / w / 2.0
	return 0.5 + shift if brain_box.anchor_left < 0.5 else 0.5 - shift


func center_on(box: Control) -> void:
	var c := free_center()
	if box.anchor_left != c:
		box.anchor_left = c
		box.anchor_right = c


func show_decision(on: bool) -> void:
	decision_box.visible = on and not brain_box.visible
	if sight_button:
		sight_button.set_pressed_no_signal(on)


## Vue conducteur : ces panneaux passent à gauche pour ne pas cacher le rétroviseur.
func set_cockpit(on: bool) -> void:
	var x := 0.0 if on else 1.0
	for box: PanelContainer in [decision_box, brain_box]:
		box.anchor_left = x
		box.anchor_right = x
		box.grow_horizontal = Control.GROW_DIRECTION_END if on else Control.GROW_DIRECTION_BEGIN
		box.offset_left = 14 if on else -14
		box.offset_right = box.offset_left
		box.offset_top = 82 if on else (62 if with_toolbar else 12)
		box.offset_bottom = box.offset_top
		box.reset_size()
	eyes_box.anchor_left = 1.0 - x                       # et l'image des caméras prend leur place à droite
	eyes_box.anchor_right = 1.0 - x
	eyes_box.grow_horizontal = Control.GROW_DIRECTION_BEGIN if on else Control.GROW_DIRECTION_END
	eyes_box.grow_vertical = Control.GROW_DIRECTION_BEGIN if on else Control.GROW_DIRECTION_END
	eyes_box.anchor_top = 1.0 if on else 0.0
	eyes_box.anchor_bottom = eyes_box.anchor_top
	eyes_box.offset_left = -14 if on else 14
	eyes_box.offset_right = eyes_box.offset_left
	eyes_box.offset_top = -30 if on else 82
	eyes_box.offset_bottom = eyes_box.offset_top
	eyes_box.reset_size()
	show_eyes(eyes_box.visible)


func set_decision(fr: Dictionary, v: float, view: String) -> void:
	decision_box.visible = fr.has("a") and not brain_box.visible
	if fr.has("a"):
		decision.show_state(fr, v, view)


func set_banner_hint(text: String) -> void:
	if banner_hint.text != text:
		banner_hint.text = text
		banner_hint.visible = text != ""
		banner_panel.reset_size()


func _draw_limit() -> void:
	var c := limit_ctrl.size / 2.0
	var r := minf(c.x, c.y)
	var font := ThemeDB.fallback_font
	if limit_kind == "parking":
		var rect := Rect2(c - Vector2(r, r) * 0.92, Vector2(r, r) * 1.84)
		limit_ctrl.draw_rect(rect, Color(0.95, 0.95, 0.95))
		limit_ctrl.draw_rect(rect.grow(-3), Color(0.1, 0.35, 0.75))
		limit_ctrl.draw_string(font, Vector2(0, c.y + 13), "P", HORIZONTAL_ALIGNMENT_CENTER, limit_ctrl.size.x, 38, Color.WHITE)
		return
	limit_ctrl.draw_circle(c, r, Color(0.86, 0.08, 0.08))
	limit_ctrl.draw_circle(c, r * 0.76, Color(0.97, 0.97, 0.97))
	var txt := str(limit_val)
	var fs := 24 if txt.length() < 3 else 19
	limit_ctrl.draw_string(font, Vector2(0, c.y + fs * 0.36), txt, HORIZONTAL_ALIGNMENT_CENTER, limit_ctrl.size.x, fs, Color(0.05, 0.05, 0.05))


func _draw_dot() -> void:
	if ev_color.a <= 0.0:
		return
	var c := ev_dot.size / 2.0
	ev_dot.draw_circle(c, 9.5, Color(0, 0, 0, 0.8))
	ev_dot.draw_circle(c, 7.5, ev_color)
	ev_dot.draw_circle(c + Vector2(-2.2, -2.2), 2.4, Color(1, 1, 1, 0.45))


func set_title(t: String, s: String) -> void:
	title.text = t
	sub.text = s


func set_speed(v_kmh: float, limit_kmh: int, over := false) -> void:
	speed_lbl.text = "%d" % roundi(absf(v_kmh))
	speed_lbl.add_theme_color_override("font_color", Color(1.0, 0.45, 0.35) if over else Color.WHITE)
	if limit_kmh != limit_val or limit_kind != "limit":
		limit_val = limit_kmh
		limit_kind = "limit"
		limit_ctrl.queue_redraw()


func set_parking_mode(on: bool) -> void:
	if (limit_kind == "parking") == on:
		return
	limit_kind = "parking" if on else "limit"
	gear_lbl.visible = on
	limit_ctrl.queue_redraw()


func set_gear(reverse: bool, stopped: bool) -> void:
	gear_lbl.text = "R" if reverse else ("N" if stopped else "D")
	gear_lbl.add_theme_color_override("font_color", Color(1.0, 0.75, 0.3) if reverse else Color(0.6, 0.9, 1.0))


func set_event(text: String, color: Color, text2 := "") -> void:
	ev_lbl.text = text
	ev2_lbl.text = text2
	ev2_lbl.visible = text2 != ""
	if color != ev_color:
		ev_color = color
		ev_dot.queue_redraw()
	ev_dot.visible = color.a > 0.0


func set_banner(text: String, good: bool) -> void:
	banner_panel.visible = text != ""
	banner.text = text
	banner.add_theme_color_override("font_color", Color(0.45, 1.0, 0.55) if good else Color(1.0, 0.45, 0.4))
	banner_panel.reset_size()


func add_mark(time: float, col: Color, label: String) -> void:
	marks.append([time, col, label])


## Frise cliquable : un repère par événement ; survoler pour lire, cliquer pour y aller.
func set_timeline(on: bool) -> void:
	if not on:
		return
	progress.visible = false
	progress_bg.visible = false
	timeline = Control.new()
	timeline.anchor_right = 1
	timeline.anchor_top = 1
	timeline.anchor_bottom = 1
	timeline.offset_top = -16
	timeline.draw.connect(_draw_timeline)
	timeline.gui_input.connect(_timeline_input)
	timeline.mouse_exited.connect(func(): mouse_x = -1.0)
	add_child(timeline)


func _timeline_input(e: InputEvent) -> void:
	if e is InputEventMouse:
		mouse_x = e.position.x
	if e is InputEventMouseButton and e.pressed and e.button_index == MOUSE_BUTTON_LEFT:
		var time: float = mouse_x / timeline.size.x * span
		for m in marks:                                      # près d'un repère : une seconde avant l'événement
			if absf(float(m[0]) / span * timeline.size.x - mouse_x) < 9.0:
				time = float(m[0]) - 1.0
		seek_requested.emit(time)
		timeline.accept_event()


func _draw_timeline() -> void:
	var w := timeline.size.x
	var h := timeline.size.y
	timeline.draw_rect(Rect2(0, h - 5, w, 5), Color(0, 0, 0, 0.45))
	timeline.draw_rect(Rect2(0, h - 5, w * frac, 5), Color(0.35, 0.7, 1.0, 0.95))
	for m in marks:
		var x: float = float(m[0]) / span * w
		if x <= w + 1.0:
			timeline.draw_circle(Vector2(x, h - 6), 5.0, Color(0, 0, 0, 0.7))
			timeline.draw_circle(Vector2(x, h - 6), 3.8, m[1])
			if mouse_x >= 0.0 and absf(x - mouse_x) < 9.0:
				var f := ThemeDB.fallback_font
				var tw := f.get_string_size(m[2], HORIZONTAL_ALIGNMENT_LEFT, -1, 14).x
				var px := clampf(x - tw / 2.0, 6.0, w - tw - 6.0)
				timeline.draw_rect(Rect2(px - 6, -18, tw + 12, 22), Color(0.04, 0.05, 0.07, 0.9))
				timeline.draw_string(f, Vector2(px, -2), m[2], HORIZONTAL_ALIGNMENT_LEFT, -1, 14)


func set_span(seconds: float) -> void:
	span = maxf(seconds, 0.1)


func set_progress(f: float) -> void:
	if timeline:
		frac = clampf(f, 0.0, 1.0)
		timeline.queue_redraw()
		return
	var w := get_viewport().get_visible_rect().size.x
	progress.size = Vector2(w * clampf(f, 0.0, 1.0), 4)
	progress.position = Vector2(0, get_viewport().get_visible_rect().size.y - 4)
