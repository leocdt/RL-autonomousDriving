extends Control
## Combiné d'instruments : compteur à aiguille, vitesse en chiffres, limitation, rapport, clignotants.

const MAX_KMH := 130.0
const A0 := 2.45                         # angle de l'aiguille à 0 km/h (rad, sens horaire à l'écran)
const A1 := 6.98                         # et à MAX_KMH
const INK := Color(0.93, 0.96, 1.0)
const DIM := Color(0.55, 0.62, 0.70)
const BLUE := Color(0.35, 0.7, 1.0)

var st: Dictionary = {}
var needle := 0.0


func show_state(state: Dictionary) -> void:
	st = state
	needle = lerpf(needle, clampf(float(st["speed"]), 0.0, MAX_KMH), 0.35)
	queue_redraw()


func _text(pos: Vector2, s: String, px: int, col: Color, w := 200.0) -> void:
	draw_string(ThemeDB.fallback_font, pos - Vector2(w / 2.0, 0), s, HORIZONTAL_ALIGNMENT_CENTER, w, px, col)


func _arrow(c: Vector2, dir: float, col: Color) -> void:
	draw_colored_polygon(PackedVector2Array([c + Vector2(dir * 24, 0), c + Vector2(-dir * 2, -19), c + Vector2(-dir * 2, -8),
			c + Vector2(-dir * 22, -8), c + Vector2(-dir * 22, 8), c + Vector2(-dir * 2, 8), c + Vector2(-dir * 2, 19)]), col)


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.015, 0.018, 0.024))
	if st.is_empty():
		return
	var c := Vector2(size.x / 2.0, 146)
	var r := 124.0
	draw_arc(c, r, A0, A1, 64, Color(0.25, 0.29, 0.35), 5.0, true)
	draw_arc(c, r, A0, lerpf(A0, A1, needle / MAX_KMH), 48, BLUE, 7.0, true)
	for k in range(0, 14):
		var d := Vector2.from_angle(lerpf(A0, A1, k / 13.0))
		draw_line(c + d * (r - 6), c + d * (r - (22 if k % 2 == 0 else 14)), INK if k % 2 == 0 else DIM, 3.0, true)
		if k % 2 == 0:
			_text(c + d * (r - 39) + Vector2(0, 7), str(k * 10), 18, DIM, 60)
	var nd := Vector2.from_angle(lerpf(A0, A1, needle / MAX_KMH))
	draw_line(c + nd * 54, c + nd * (r - 4), Color(1.0, 0.3, 0.25), 5.0, true)
	_text(c + Vector2(0, 16), str(roundi(float(st["speed"]))), 58, INK)
	_text(c + Vector2(0, 42), "km/h", 18, DIM)
	# à gauche : rapport engagé ; à droite : limitation, ou « P » en stationnement
	var gear := "R" if st["reverse"] else ("N" if st["stopped"] and st["parking"] else "D")
	_text(Vector2(112, 132), gear, 70, Color(1.0, 0.72, 0.3) if gear == "R" else INK)
	_text(Vector2(112, 166), tr("autonome"), 20, BLUE)
	var q := Vector2(size.x - 112, 118)
	if st["parking"]:
		draw_rect(Rect2(q - Vector2(40, 40), Vector2(80, 80)), Color(0.1, 0.35, 0.8))
		_text(q + Vector2(0, 24), "P", 66, Color.WHITE)
	else:
		draw_circle(q, 44, Color(0.86, 0.08, 0.08), true, -1.0, true)
		draw_circle(q, 34, Color(0.96, 0.96, 0.96), true, -1.0, true)
		_text(q + Vector2(0, 13), str(int(st["limit"])), 36, Color(0.05, 0.05, 0.05))
	for s in [-1, 1]:
		var on: bool = st["blink"] and int(st["turn"]) == s
		_arrow(Vector2(size.x / 2.0 + s * 248, 212), s, Color(0.2, 1.0, 0.4) if on else Color(0.1, 0.16, 0.13))
