extends CanvasLayer
## Menu de lancement : ce que doit faire la voiture, le décor, la circulation, la foule, le moment de la
## journée et l'affichage des décisions du modèle.

signal launch(opts: Dictionary)
signal demo_requested
signal replay_requested(file: String)

const Lang = preload("res://scripts/lang.gd")
const SAVED := "res://data/courses"
const HIGHWAY_MODEL := "../runs/autoroute/final.pt"
const NEEDS := {1: "../runs/priorites/final.pt", 2: "../runs/yeux/final.pt"}      # choix grisé si le modèle n'est pas là

const INK := Color(0.93, 0.95, 0.97)
const DIM := Color(0.66, 0.71, 0.78)
const PANEL := Color(0.05, 0.065, 0.09, 0.9)
const CELL := Color(1, 1, 1, 0.07)
const CELL_HOVER := Color(1, 1, 1, 0.14)
const ACCENT := Color(0.35, 0.7, 1.0)
const ON_ACCENT := Color(0.03, 0.06, 0.1)
const HOURS := [15.0, 18.4, 22.0]

const ROWS := [
	["mode", "Épreuve", ["Conduire", "Se garer", "Les deux", "Taxi"]],
	["kind", "Décor", ["Ville", "Campagne", "Autoroute"]],
	["traffic", "Circulation", ["Légère", "Dense", "Très dense"]],
	["crowd", "Piétons", ["Foule légère", "Dense", "Très dense"]],
	["surprises", "Imprévus", ["Aucun", "Rares", "Fréquents"]],
	["maneuver", "Stationnement", ["Créneau", "Bataille", "Épi"]],
	["hour", "Moment", ["Jour", "Soir", "Nuit"]],
	["weather", "Météo", ["Dégagé", "Pluie", "Brouillard"]],
	["model", "Modèle", ["Lidar", "Priorités", "Caméra", "Ancien"]],
	["sight", "Décisions du modèle", ["Affichées", "Masquées"]],
]
const VALUES := {"mode": ["route", "parking", "enchaine", "taxi"], "kind": ["city", "countryside", "highway"],
		"maneuver": ["creneau", "bataille", "epi"], "weather": ["clear", "rain", "fog"], "model": ["new", "prio", "eyes", "old"]}

var choice := {"mode": 0, "kind": 0, "traffic": 1, "crowd": 1, "surprises": 1, "maneuver": 0, "hour": 0, "weather": 0, "model": 0, "sight": 0}
var rows := {}                           # clé -> {label, buttons}
var languages := {}                      # code -> bouton
var seed_edit: LineEdit
var go: Button
var note: Label
var status: Label
var saved_row: HBoxContainer
var saved_list: OptionButton


func _ready() -> void:
	layer = 20
	var shade := ColorRect.new()                             # assombrit le décor animé
	shade.color = Color(0.02, 0.03, 0.05, 0.35)
	shade.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(shade)

	var side := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = PANEL
	sb.content_margin_left = 40
	sb.content_margin_right = 40
	sb.content_margin_top = 26
	sb.content_margin_bottom = 20
	side.add_theme_stylebox_override("panel", sb)
	side.anchor_bottom = 1.0
	add_child(side)
	var scroll := ScrollContainer.new()                      # petites fenêtres : tout reste accessible
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var outer := VBoxContainer.new()
	outer.add_theme_constant_override("separation", 12)
	side.add_child(outer)
	outer.add_child(scroll)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 9)
	col.custom_minimum_size.x = 590
	col.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.add_child(col)

	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 6)
	var name_lbl := _label("autodrive", 38, INK)
	name_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(name_lbl)
	_language_buttons(head)
	col.add_child(head)
	var intro := _label("Le modèle conduit en direct, sur une carte qu'il n'a jamais vue.", 16, DIM)
	col.add_child(intro)
	col.add_child(_gap(6))
	for r in ROWS:
		col.add_child(_row(r[0], r[1], r[2]))
	col.add_child(_seed_row())
	note = _label("", 14, DIM)
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.custom_minimum_size = Vector2(590, 42)
	col.add_child(note)

	var foot := HBoxContainer.new()
	foot.add_theme_constant_override("separation", 18)
	outer.add_child(foot)                                    # toujours visible, même dans une petite fenêtre
	go = Button.new()
	go.text = "Lancer"
	go.custom_minimum_size = Vector2(190, 50)
	go.add_theme_font_size_override("font_size", 20)
	_style(go, ACCENT, ACCENT.lightened(0.15), ACCENT, 10)
	for c in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
		go.add_theme_color_override(c, ON_ACCENT)
	go.pressed.connect(_launch)
	foot.add_child(go)
	var demo := _side_button("Démonstration")
	demo.custom_minimum_size = Vector2(160, 50)
	demo.tooltip_text = "Enchaîne des scénarios variés, jusqu'à ce que tu appuies sur Échap"
	demo.pressed.connect(func():
		if not go.disabled:
			demo_requested.emit())
	foot.add_child(demo)
	status = _label("", 15, DIM)
	status.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	foot.add_child(status)
	saved_row = HBoxContainer.new()
	saved_row.add_theme_constant_override("separation", 6)
	var sl := _label("Courses gardées", 16, INK)
	sl.custom_minimum_size.x = 168
	saved_row.add_child(sl)
	saved_list = OptionButton.new()
	saved_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	saved_list.custom_minimum_size.y = 35
	saved_list.fit_to_longest_item = false
	saved_list.clip_text = true
	saved_list.add_theme_font_size_override("font_size", 15)
	_style(saved_list, CELL, CELL_HOVER, CELL, 8)
	saved_row.add_child(saved_list)
	var open := _side_button("Revoir")
	open.pressed.connect(func(): replay_requested.emit(SAVED + "/" + saved_list.get_item_metadata(saved_list.selected)))
	saved_row.add_child(open)
	outer.add_child(saved_row)
	refresh_saved()
	_refresh()
	go.grab_focus()


func _label(txt: String, size_px: int, col: Color) -> Label:
	var l := Label.new()
	l.text = txt
	l.add_theme_font_size_override("font_size", size_px)
	l.add_theme_color_override("font_color", col)
	return l


## Français ou anglais : tout le launcher et les courses changent de langue.
func _language_buttons(head: HBoxContainer) -> void:
	var group := ButtonGroup.new()
	for k in Lang.CODES.size():
		var code: String = Lang.CODES[k]
		var b := _side_button(["Français", "English"][k])
		b.toggle_mode = true
		b.button_group = group
		b.button_pressed = Lang.current() == code
		b.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		for c in ["font_pressed_color", "font_hover_pressed_color"]:
			b.add_theme_color_override(c, ON_ACCENT)
		b.pressed.connect(func(): Lang.choose(code))
		head.add_child(b)
		languages[code] = b


func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSLATION_CHANGED and saved_list:
		refresh_saved()                                      # textes composés : Godot ne les traduit pas seul
		(languages[Lang.current()] as Button).set_pressed_no_signal(true)


func _side_button(txt: String) -> Button:
	var b := Button.new()
	b.text = txt
	b.custom_minimum_size = Vector2(90, 35)
	b.add_theme_font_size_override("font_size", 16)
	_style(b, CELL, CELL_HOVER, ACCENT, 8)
	b.add_theme_color_override("font_color", INK)
	return b


## Courses enregistrées pendant le visionnage (touche P), la plus récente d'abord.
func refresh_saved() -> void:
	var files := Array(DirAccess.get_files_at(SAVED)).filter(func(f): return f.ends_with(".json")) if DirAccess.dir_exists_absolute(SAVED) else []
	files.sort()
	files.reverse()
	saved_list.clear()
	for f in files:
		var parts: PackedStringArray = (f as String).trim_suffix(".json").split("_", true, 2)
		var txt: String = f
		if parts.size() == 3:
			var what := parts[2].replace("_", " ").split(" n° ")
			txt = tr("%s à %s  ·  %s") % [parts[0], parts[1].replace("-", tr(" h ")), tr(what[0])]
			if what.size() > 1:
				txt += " " + tr("n° %s") % what[1]
		saved_list.add_item(txt)
		saved_list.set_item_metadata(saved_list.item_count - 1, f)
	saved_row.visible = not files.is_empty()


func _gap(h: float) -> Control:
	var c := Control.new()
	c.custom_minimum_size.y = h
	return c


func _style(b: Button, normal: Color, hover: Color, pressed: Color, radius: int) -> void:
	for st in [["normal", normal], ["hover", hover], ["pressed", pressed], ["hover_pressed", pressed.lightened(0.1)], ["disabled", normal]]:
		var sb := StyleBoxFlat.new()
		sb.bg_color = st[1]
		sb.set_corner_radius_all(radius)
		sb.content_margin_left = 14
		sb.content_margin_right = 14
		b.add_theme_stylebox_override(st[0], sb)
	var fb := StyleBoxFlat.new()
	fb.draw_center = false
	fb.border_color = Color(1, 1, 1, 0.75)
	fb.set_border_width_all(2)
	fb.set_corner_radius_all(radius)
	b.add_theme_stylebox_override("focus", fb)


func _row(key: String, title: String, options: Array) -> Control:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 6)
	var l := _label(title, 16, INK)
	l.custom_minimum_size.x = 168
	h.add_child(l)
	var group := ButtonGroup.new()
	var buttons: Array = []
	for k in options.size():
		var b := Button.new()
		b.text = options[k]
		b.toggle_mode = true
		b.button_group = group
		b.button_pressed = choice[key] == k
		b.custom_minimum_size = Vector2(0, 35)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.size_flags_stretch_ratio = 1.7 if (options[k] as String).length() > 14 else 1.0
		b.clip_text = true
		b.add_theme_font_size_override("font_size", 15)
		_style(b, CELL, CELL_HOVER, ACCENT, 8)
		b.add_theme_color_override("font_color", INK)
		b.add_theme_color_override("font_disabled_color", INK)
		for c in ["font_pressed_color", "font_hover_pressed_color"]:
			b.add_theme_color_override(c, ON_ACCENT)
		b.pressed.connect(func():
			choice[key] = k
			_refresh())
		h.add_child(b)
		buttons.append(b)
	rows[key] = {"label": l, "buttons": buttons, "names": options}
	return h


func _seed_row() -> Control:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 6)
	var l := _label("Scénario n°", 16, INK)
	l.custom_minimum_size.x = 168
	h.add_child(l)
	seed_edit = LineEdit.new()
	seed_edit.placeholder_text = "au hasard"
	seed_edit.max_length = 6
	seed_edit.custom_minimum_size = Vector2(130, 38)
	seed_edit.add_theme_font_size_override("font_size", 15)
	var sb := StyleBoxFlat.new()
	sb.bg_color = CELL
	sb.set_corner_radius_all(8)
	sb.content_margin_left = 14
	seed_edit.add_theme_stylebox_override("normal", sb)
	seed_edit.text_submitted.connect(func(_t): _launch())
	h.add_child(seed_edit)
	var hint := _label("Même numéro et mêmes réglages : même course.", 14, DIM)
	hint.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	h.add_child(hint)
	return h


static func _missing(path: String) -> bool:
	return not FileAccess.file_exists(ProjectSettings.globalize_path("res://").path_join(path).simplify_path())


## Un modèle qui n'est pas sur cette machine ne peut pas être choisi.
func _grey_missing() -> void:
	var absent: Array = []
	for k in NEEDS:
		if _missing(NEEDS[k]):
			absent.append(rows["model"]["buttons"][k])
	if _missing(HIGHWAY_MODEL):
		absent.append(rows["mode"]["buttons"][3])
		if choice["mode"] != 3:
			absent.append(rows["kind"]["buttons"][2])
	for b: Button in absent:
		b.disabled = true
		b.modulate.a = 0.3
		b.tooltip_text = "Modèle absent de cette machine"


func _enable(key: String, on: bool) -> void:
	for b in rows[key]["buttons"]:
		(b as Button).disabled = not on
		(b as Button).focus_mode = Control.FOCUS_ALL if on else Control.FOCUS_NONE
		(b as Button).modulate.a = 1.0 if on else 0.3
	(rows[key]["label"] as Label).modulate.a = 1.0 if on else 0.4


func _rename(key: String, title: String, names: Array) -> void:
	(rows[key]["label"] as Label).text = title
	for k in names.size():
		(rows[key]["buttons"][k] as Button).text = names[k]


## Adapte le menu à l'épreuve : on ne laisse actif que ce qui a un effet.
func _refresh() -> void:
	var lot: bool = choice["mode"] == 1
	var taxi: bool = choice["mode"] == 3
	var fast: bool = choice["kind"] == 2 and not lot and not taxi  # autoroute : conduite seulement, avec son propre modèle
	_enable("kind", not lot)
	_enable("crowd", not lot and not fast)
	_enable("model", not fast and not taxi)
	_rename("kind", "Région" if taxi else "Décor", ["Région 1", "Région 2", "Région 3"] if taxi else ["Ville", "Campagne", "Autoroute"])
	_grey_missing()
	_enable("surprises", not lot)
	_enable("maneuver", choice["mode"] in [1, 2] and not fast)
	if lot:
		_rename("traffic", "Places occupées", ["Peu", "La plupart", "Presque toutes"])
	else:
		_rename("traffic", "Circulation", ["Légère", "Dense", "Très dense"])
	if taxi:
		note.text = "Taxi : tu choisis sur la carte où attend le passager et où il va. La voiture va le chercher, trouve son itinéraire à travers deux villes, la campagne et l'autoroute, et le dépose. Deux modèles se relaient, en roulant."
	elif fast:
		note.text = "Autoroute : la voiture s'insère, double les camions et les voitures lentes quand la fenêtre est bonne, se rabat, puis prend sa sortie. Un modèle à part, entraîné pour ça. Tu peux faire arriver un bolide à gauche au pire moment."
	elif choice["model"] == 1 and not lot:
		note.text = "Carrefours à stop et à cédez-le-passage : les voitures de la route prioritaire ne s'arrêtent plus pour nous. Le modèle regarde, attend un intervalle suffisant et décide quand y aller. Les bâtiments lui cachent la vue."
	elif choice["model"] == 2 and not lot:
		note.text = "Ce modèle n'a ni lidar ni information toute faite : il conduit en regardant deux petites images de caméra, affichées pendant la course. Au stationnement, l'autre modèle prend le relais, au lidar."
	elif choice["model"] == 3:
		note.text = "Ancien modèle, qui n'a jamais appris les imprévus ni les parkings mal rangés. Avec le même numéro de scénario, la comparaison est directe."
	elif lot:
		note.text = "Un second modèle, entraîné séparément, gare la voiture sur un parking."
	elif choice["weather"] == 1:
		note.text = "Pluie : 30 % d'adhérence en moins et capteurs un peu brouillés. Le modèle sait que la route glisse."
	elif choice["weather"] == 2:
		note.text = "Brouillard : les distances perçues par le modèle deviennent imprécises (erreurs de 1 à 2 m)."
	elif choice["mode"] == 2:
		note.text = "Le modèle de conduite roule et s'arrête devant les places, puis passe la main au modèle de stationnement. Plus la rue est chargée, plus il y a de voitures garées."
	elif choice["kind"] == 1:
		note.text = "À la campagne, on croise peu de piétons. Imprévus : un chevreuil, un sanglier ou un renard traverse, une voiture mal garée déborde, ou celle de devant pile."
	elif choice["surprises"] > 0:
		note.text = "Imprévus : un enfant surgit sans regarder, une voiture mal garée déborde, ou la voiture de devant pile. Tu peux aussi les provoquer pendant la course."
	else:
		note.text = ""


func set_status(txt: String, busy := false) -> void:
	status.text = txt
	go.disabled = busy
	go.modulate.a = 0.55 if busy else 1.0


func options() -> Dictionary:
	var o := {"traffic": choice["traffic"], "crowd": choice["crowd"], "surprises": choice["surprises"], "hour": HOURS[choice["hour"]],
			"perception": choice["sight"] == 0, "seed": null}
	for k in VALUES:
		o[k] = VALUES[k][choice[k]]
	if o["mode"] == "taxi":
		o["region"] = choice["kind"] + 1
		o["kind"] = "city"
	var txt := seed_edit.text.strip_edges()
	if txt.is_valid_int() and int(txt) >= 0:
		o["seed"] = int(txt)
	return o


func _launch() -> void:
	var txt := seed_edit.text.strip_edges()
	if txt != "" and not (txt.is_valid_int() and int(txt) >= 0):
		set_status("Le numéro de scénario doit être un nombre entier.")
		return
	if not go.disabled:
		launch.emit(options())


func _unhandled_input(event: InputEvent) -> void:
	if visible and event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
		get_tree().quit()
