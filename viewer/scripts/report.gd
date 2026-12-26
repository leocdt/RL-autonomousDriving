extends PanelContainer
## Bilan de fin de course : distance, durée, vitesse, arrêts, imprévus, freinage le plus fort, et la courbe
## de vitesse avec la limitation. Tout est calculé à partir des images reçues.

const INK := Color(0.93, 0.95, 0.97)
const DIM := Color(0.66, 0.71, 0.78)
const W := 470.0

var speeds := PackedVector2Array()       # (instant, km/h)
var limits := PackedVector2Array()
var spots: Array = []                    # imprévus [instant]
var total := 1.0
var top := 60.0
var chart: Control


func _init() -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.04, 0.05, 0.07, 0.86)
	sb.set_corner_radius_all(12)
	sb.content_margin_left = 24
	sb.content_margin_right = 24
	sb.content_margin_top = 18
	sb.content_margin_bottom = 20
	add_theme_stylebox_override("panel", sb)
	anchor_left = 0.5
	anchor_right = 0.5
	anchor_top = 0.0
	offset_top = 178
	grow_horizontal = Control.GROW_DIRECTION_BOTH
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func _label(txt: String, px: int, col: Color) -> Label:
	var l := Label.new()
	l.text = txt
	l.add_theme_font_size_override("font_size", px)
	l.add_theme_color_override("font_color", col)
	return l


func fill(frames: Array, dt: float, city: bool, result: String, good: bool) -> void:
	var dist := 0.0
	var hardest := 0.0
	var drive_time := 0.0
	var stops := 0
	var waiting := 0.0
	var was_stopped := false
	var closest := 1e9
	for i in frames.size():
		var e: Array = frames[i]["e"]
		if int(frames[i].get("ph", 0)) > 0:
			break
		drive_time = i * dt
		var v: float = e[4]
		if i % 3 == 0:
			speeds.append(Vector2(i * dt, v * 3.6))
			limits.append(Vector2(i * dt, float(e[5]) * 3.6))
		top = maxf(top, maxf(v, float(e[5])) * 3.6 + 8.0)
		if i > 0:
			dist += Vector2(e[0], e[1]).distance_to(Vector2(frames[i - 1]["e"][0], frames[i - 1]["e"][1]))
		if i >= 3:                                        # moyenne sur 0,3 s
			hardest = maxf(hardest, (float(frames[i - 3]["e"][4]) - v) / (3.0 * dt))
		var stopped := v < 0.3
		if stopped:
			waiting += dt
			if not was_stopped and i > 5:
				stops += 1
		was_stopped = stopped
		if frames[i].has("hz") and int(frames[i]["hz"][0]) != 2:
			var hz: Array = frames[i]["hz"]
			var f := Vector2.from_angle(float(e[2]))
			var rel := Vector2(float(hz[1]) - float(e[0]), float(hz[2]) - float(e[1]))
			var ahead := absf(rel.dot(f)) - 2.3               # distance à la carrosserie (rectangle)
			var side := absf(rel.dot(Vector2(-f.y, f.x))) - 0.92
			closest = minf(closest, Vector2(maxf(ahead, 0.0), maxf(side, 0.0)).length())
			if i == 0 or not frames[i - 1].has("hz"):
				spots.append(i * dt)
	total = maxf(drive_time, 0.1)
	var av := [0, 0]                                      # le compteur repart de zéro à chaque étape d'une course de taxi
	var was := [0, 0]
	for fr in frames:
		if not fr.has("av"):                                # autoroute
			continue
		if int(fr["av"][1]) < int(was[1]):
			av = [av[0] + was[0], av[1] + was[1]]
		was = [int(fr["av"][0]), int(fr["av"][1])]
	av = [av[0] + was[0], av[1] + was[1]]
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 10)
	add_child(col)
	var grid := GridContainer.new()
	grid.columns = 3
	grid.add_theme_constant_override("h_separation", 26)
	grid.add_theme_constant_override("v_separation", 10)
	col.add_child(grid)
	var cells := [["%d m" % roundi(dist) if dist < 1000.0 else "%.2f km" % (dist / 1000.0), "parcourus"],
			["%d min %02d" % [int(drive_time) / 60, int(drive_time) % 60], "de conduite"],
			["%d km/h" % roundi(dist / total * 3.6), "de moyenne"],
			[str(stops), tr("arrêt (%d s d'attente)" if stops < 2 else "arrêts (%d s d'attente)") % roundi(waiting)] if not frames[0].has("hw")
			else [str(int(frames[frames.size() - 1]["hw"]["passed"])), "véhicules dépassés"],
			["%.1f m/s²" % hardest, "freinage le plus fort"],
			[tr("%d sur %d") % [int(av[0]), int(av[1])] if int(av[1]) > 0 else "aucun", "imprévus évités" if int(av[1]) > 0 else "imprévu"]]
	for c in cells:
		var v := VBoxContainer.new()
		v.custom_minimum_size.x = (W - 52.0) / 3.0
		v.add_theme_constant_override("separation", -2)
		v.add_child(_label(c[0], 23, INK))
		v.add_child(_label(c[1], 13, DIM))
		grid.add_child(v)
	if closest < 50.0:
		col.add_child(_label(tr("Au plus près d'un imprévu : %s de la carrosserie.") % ("%.1f m" % closest) if closest > 0.05 else "Au plus près d'un imprévu : contact.", 14, DIM))
	chart = Control.new()
	chart.custom_minimum_size = Vector2(W, 96)
	chart.mouse_filter = Control.MOUSE_FILTER_IGNORE
	chart.draw.connect(_draw_chart)
	col.add_child(chart)
	col.add_child(_label("Vitesse (bleu) et vitesse autorisée (gris)" if spots.is_empty() else "Vitesse (bleu) et vitesse autorisée (gris), imprévus en rose", 13, DIM))


func _pt(p: Vector2) -> Vector2:
	return Vector2(p.x / total * W, 92.0 - p.y / top * 88.0)


func _draw_chart() -> void:
	chart.draw_rect(Rect2(0, 0, W, 96), Color(1, 1, 1, 0.05))
	for s in spots:
		var x: float = s / total * W
		chart.draw_rect(Rect2(x - 1.0, 0, 2, 96), Color(1.0, 0.25, 0.7, 0.8))
	for pair in [[limits, Color(1, 1, 1, 0.35), 1.5], [speeds, Color(0.35, 0.7, 1.0), 2.0]]:
		var pts := PackedVector2Array()
		for p in pair[0]:
			pts.append(_pt(p))
		if pts.size() > 1:
			chart.draw_polyline(pts, pair[1], pair[2], true)
