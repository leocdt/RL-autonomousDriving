extends Control
## Mini-carte 2D (coin bas droit) orientée dans le sens de la marche : routes, itinéraire restant,
## feux (pastilles), autres voitures, piétons et voiture de l'agent (flèche).

const SIZE := 230.0
const SCALE := 0.95                  # pixels par mètre

var extent := Vector2(SIZE, SIZE)    # taille du dessin et échelle : l'écran central de l'habitacle les change
var zoom := SCALE
var roads: Array = []                # PackedVector2Array (coordonnées écran avant transformation)
var route := PackedVector2Array()
var signals: Array = []              # [pos écran, id, kind]
var ego_pos := Vector2.ZERO
var ego_yaw := 0.0
var cars: Array = []
var peds: Array = []
var light_states: Array = []
var route_from := 0
var road_w := 8.0


static func s(x: float, y: float) -> Vector2:
	return Vector2(x, -y)


func setup(map: Dictionary, route_pts: Array) -> void:
	road_w = float(map["road_half_width"]) * 2.0
	for r in map["roads"]:
		var pl := PackedVector2Array()
		for p in r["pts"]:
			pl.append(s(p[0], p[1]))
		roads.append(pl)
	for nd in map["nodes"]:
		for con in nd["connectors"]:
			var pl := PackedVector2Array()
			for p in con:
				pl.append(s(p[0], p[1]))
			roads.append(pl)
	for ax in map.get("highway", {}).get("axes", []):                  # autoroute d'une région, deux sens
		var pl := PackedVector2Array()
		for k in range(0, ax.size(), 4):
			pl.append(s(ax[k][0], ax[k][1]))
		roads.append(pl)
	for p in route_pts:
		route.append(s(p[0], p[1]))
	for sg in map["signals"]:
		signals.append([s(sg["x"], sg["y"]), int(sg["id"]), int(sg["kind"])])
	custom_minimum_size = extent
	size = extent
	clip_contents = true


func update_state(ex: float, ey: float, yaw: float, c: Array, p: Array, l: Array) -> void:
	ego_pos = s(ex, ey)
	ego_yaw = yaw
	cars = c
	peds = p
	light_states = l
	# avancement sur l'itinéraire (fenêtre glissante)
	var best := 1e18
	var lo := maxi(route_from - 20, 0)
	var hi := mini(route_from + 60, route.size())
	for i in range(lo, hi):
		var d := route[i].distance_squared_to(ego_pos)
		if d < best:
			best = d
			route_from = i
	if best > 400.0:
		for i in route.size():
			var d := route[i].distance_squared_to(ego_pos)
			if d < best:
				best = d
				route_from = i
	queue_redraw()


func _draw() -> void:
	var c := size / 2.0
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.08, 0.1, 0.12, 0.78))
	var ang := -PI / 2.0 + ego_yaw
	var xf := Transform2D(ang, Vector2(zoom, zoom), 0.0, c) * Transform2D(0.0, -ego_pos)
	draw_set_transform_matrix(xf)
	var view := maxf(extent.x, extent.y) / zoom * 0.75
	var vis: Array = []
	for pl in roads:
		if pl.size() < 2:
			continue
		var near := false
		for k in range(0, pl.size(), 4):
			if pl[k].distance_squared_to(ego_pos) < (view + 40.0) * (view + 40.0):
				near = true
				break
		if near:
			vis.append(pl)
	for pl in vis:
		draw_polyline(pl, Color(0.45, 0.47, 0.5), road_w + 2.0)
	for pl in vis:
		draw_polyline(pl, Color(0.24, 0.26, 0.29), road_w)
	if route.size() > route_from + 1:
		draw_polyline(route.slice(route_from), Color(0.3, 0.65, 1.0), 3.2)
		draw_circle(route[route.size() - 1], 4.5, Color(0.3, 0.95, 0.45))
	for sg in signals:
		var id: int = sg[1]
		var col := Color(0.85, 0.15, 0.15) if sg[2] == 2 else Color(0.5, 0.5, 0.5)
		if sg[2] == 1 and id < light_states.size():
			var st: int = light_states[id]
			col = [Color(0.2, 1, 0.4), Color(1, 0.7, 0.1), Color(1, 0.2, 0.15)][clampi(st, 0, 2)] if st >= 0 else col
		if (sg[0] as Vector2).distance_to(ego_pos) < view:
			draw_circle(sg[0], 2.6, col)
	for p in peds:
		draw_circle(s(p[1], p[2]), 1.8, Color(1.0, 0.85, 0.3))
	for car in cars:
		var cp := s(car[1], car[2])
		var h: float = -float(car[3])
		var fw := Vector2(cos(h), sin(h))
		draw_line(cp - fw * 2.3, cp + fw * 2.3, Color(0.92, 0.93, 0.95), 2.4)
	# flèche de l'agent
	var fwd := Vector2(cos(-ego_yaw), sin(-ego_yaw))
	var lft := Vector2(fwd.y, -fwd.x)
	var tip := ego_pos + fwd * 6.5
	var pts := PackedVector2Array([tip, ego_pos - fwd * 4.0 + lft * 4.0, ego_pos - fwd * 2.0, ego_pos - fwd * 4.0 - lft * 4.0])
	draw_colored_polygon(pts, Color(1.0, 0.25, 0.25))
	draw_polyline(pts + PackedVector2Array([tip]), Color(1, 1, 1, 0.9), 1.0)
	draw_set_transform_matrix(Transform2D.IDENTITY)
	# cadre et nord
	draw_rect(Rect2(Vector2.ZERO, size), Color(1, 1, 1, 0.25), false, 1.5)
	var np := c + Vector2(0, -1).rotated(ang) * (minf(extent.x, extent.y) / 2.0 - 14.0)
	draw_circle(np, 9.0, Color(0, 0, 0, 0.55))
	draw_string(ThemeDB.fallback_font, np + Vector2(-5, 5), "N", HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color(1, 1, 1, 0.9))
