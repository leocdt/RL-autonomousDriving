extends Control
## Écran central pendant le stationnement : vue de dessus de la place visée, des voitures garées et de la
## voiture, dessinée à partir de la géométrie de la simulation.

const SCALE := 21.0                      # pixels par mètre

var P: Dictionary
var ego := Vector3.ZERO                  # x, y, cap dans le repère du parking


func setup(parking: Dictionary) -> void:
	P = parking
	clip_contents = true


func update_state(x: float, y: float, yaw: float) -> void:
	if P.has("origin"):
		var o: Array = P["origin"]
		var l := Vector2(x - float(o[0]), y - float(o[1])).rotated(-float(o[2]))
		ego = Vector3(l.x, l.y, yaw - float(o[2]))
	else:
		ego = Vector3(x, y, yaw)
	queue_redraw()


static func _box(cx: float, cy: float, h: float, L: float, W: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	for q in [Vector2(L, W), Vector2(L, -W), Vector2(-L, -W), Vector2(-L, W)]:
		out.append(Vector2(cx, cy) + (q / 2.0).rotated(h))
	return out


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.08, 0.1, 0.12))
	var g: Array = P["goal"]
	var c := (Vector2(g[0], g[1]) + Vector2(ego.x, ego.y)) / 2.0       # centré entre la voiture et la place
	draw_set_transform_matrix(Transform2D(0.0, Vector2(SCALE, -SCALE), 0.0, size / 2.0) * Transform2D(0.0, -c))
	for ln in P["lines"]:
		draw_line(Vector2(ln[0], ln[1]), Vector2(ln[2], ln[3]), Color(0.75, 0.78, 0.8), 0.1)
	var spot := PackedVector2Array()
	for q in P["spot"]:
		spot.append(Vector2(q[0], q[1]))
	draw_colored_polygon(spot, Color(0.25, 0.8, 0.45, 0.45))
	for car in P["cars"]:
		draw_colored_polygon(_box(car[0], car[1], car[2], car[3], car[4]), Color(0.5, 0.55, 0.62))
	draw_colored_polygon(_box(ego.x, ego.y, ego.z, 4.6, 1.85), Color(0.95, 0.25, 0.25))
	var f := Vector2.from_angle(ego.z)
	draw_colored_polygon(_box(ego.x + f.x * 0.75, ego.y + f.y * 0.75, ego.z, 0.7, 1.5), Color(0.15, 0.05, 0.06))
	draw_set_transform_matrix(Transform2D.IDENTITY)
