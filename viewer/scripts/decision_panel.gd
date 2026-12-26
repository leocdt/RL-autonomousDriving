extends Control
## Ce que décide le réseau, et pourquoi. En conduite : vitesse visée, volant, et l'effet de chaque élément
## perçu sur la vitesse visée (mesuré côté Python en reposant la question au réseau sans cet élément).
## Au stationnement : volant et accélérateur.

const DIM := Color(0.72, 0.76, 0.82)
const TRACK := Color(1, 1, 1, 0.13)
const GO := Color(0.3, 0.95, 0.5)
const BRAKE := Color(1.0, 0.42, 0.32)
const WHEEL := Color(0.35, 0.7, 1.0)
const CAUSES := ["Feu ou stop", "Piétons", "Voitures", "Imprévu"]
const HIGHWAY_CAUSES := ["Devant", "À gauche", "À droite", "La sortie"]
const CAUSE_COL := [Color(1.0, 0.35, 0.3), Color(1.0, 0.82, 0.25), Color(0.45, 0.7, 1.0), Color(1.0, 0.25, 0.7)]
const W := 296.0

var fr: Dictionary = {}
var speed := 0.0
var view := "drive"
var shown := [0.0, 0.0, 0.0, 0.0]       # effets affichés (lissés)


func _init() -> void:
	custom_minimum_size = Vector2(W, 234)
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func show_state(frame: Dictionary, v: float, what: String) -> void:
	fr = frame
	speed = v
	if what != view:
		view = what
		custom_minimum_size.y = 234.0 if view == "drive" else 112.0
		(get_parent() as Control).reset_size()
	var fx: Array = fr.get("fx", [0.0, 0.0, 0.0])
	for k in mini(fx.size(), 4):
		shown[k] = lerpf(shown[k], maxf(float(fx[k]), 0.0), 0.2 if k < 3 else 0.5)
	queue_redraw()


func _txt(pos: Vector2, s: String, size_px: int, col := Color.WHITE, align := HORIZONTAL_ALIGNMENT_LEFT, w := -1.0) -> void:
	draw_string(ThemeDB.fallback_font, pos, tr(s), align, w, size_px, col)


## Jauge centrée sur zéro, valeur entre -1 et 1.
func _gauge(y: float, u: float, col: Color) -> void:
	draw_rect(Rect2(0, y, W, 8), TRACK)
	var c := W / 2.0
	var x := c + clampf(u, -1.0, 1.0) * c
	draw_rect(Rect2(minf(c, x), y, absf(x - c), 8), col)
	draw_rect(Rect2(c - 1, y - 3, 2, 14), Color(1, 1, 1, 0.55))


func _draw() -> void:
	if fr.is_empty():
		return
	var a: Array = fr["a"]
	if view == "parking":
		_txt(Vector2(0, 14), "Volant", 14, DIM)
		_txt(Vector2(0, 14), "gauche" if float(a[0]) > 0.1 else ("droite" if float(a[0]) < -0.1 else "droit"), 14, Color.WHITE, HORIZONTAL_ALIGNMENT_RIGHT, W)
		_gauge(24, -float(a[0]), WHEEL)
		_txt(Vector2(0, 66), "Accélérateur", 14, DIM)
		var u := float(a[1])
		_txt(Vector2(0, 66), "vers l'avant" if u > 0.1 else ("vers l'arrière" if u < -0.1 else "neutre"), 14, Color.WHITE, HORIZONTAL_ALIGNMENT_RIGHT, W)
		_gauge(76, u, GO if u > 0.0 else Color(1.0, 0.7, 0.25))
		return
	var target := float(a[1])
	var now := absf(speed) * 3.6
	var col := GO if target > now + 1.5 else (BRAKE if target < now - 1.5 else Color.WHITE)
	var head := "Vise l'arrêt" if target < 1.0 else tr("Vise %d km/h") % roundi(target)
	_txt(Vector2(0, 20), head, 21, col)
	_txt(Vector2(0, 19), "accélère" if target > now + 1.5 else ("freine" if target < now - 1.5 else ("à l'arrêt" if now < 1.0 else "maintient")), 14, DIM, HORIZONTAL_ALIGNMENT_RIGHT, W)
	var top := maxf(roundf(float(fr["e"][5]) * 3.6) * 1.2, 20.0)
	draw_rect(Rect2(0, 32, W, 8), TRACK)                       # vitesse actuelle (barre) et visée (repère)
	draw_rect(Rect2(0, 32, W * clampf(now / top, 0.0, 1.0), 8), Color(1, 1, 1, 0.6))
	draw_rect(Rect2(clampf(target / top, 0.0, 1.0) * (W - 4), 27, 4, 18), col)
	_txt(Vector2(0, 68), "Volant", 14, DIM)
	_gauge(76, -float(a[0]), WHEEL)
	_txt(Vector2(0, 112), "Ce qui le fait ralentir", 14, DIM)
	for k in 4:
		var y := 124.0 + 28.0 * k
		var v: float = shown[k]
		var on := v >= 1.0
		_txt(Vector2(0, y + 13), HIGHWAY_CAUSES[k] if fr.has("hw") else CAUSES[k], 14, Color.WHITE if on else Color(1, 1, 1, 0.45))
		draw_rect(Rect2(98, y + 4, 118, 9), TRACK)
		if on:
			draw_rect(Rect2(98, y + 4, 118.0 * clampf(v / 50.0, 0.0, 1.0), 9), CAUSE_COL[k])
		_txt(Vector2(216, y + 13), "−%d km/h" % roundi(v) if on else "0", 14, Color.WHITE if on else Color(1, 1, 1, 0.45), HORIZONTAL_ALIGNMENT_RIGHT, W - 216)
