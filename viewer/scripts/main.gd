extends Node3D
## Visualiseur : rejoue un épisode exporté par `python -m autodrive.export3d` (conduite) ou
## `python -m autodrive.export_parking3d` (stationnement, "scene": "parking"). Aucune logique de
## conduite ici : on interpole simplement les états enregistrés.
##
## Touches : Espace pause | ← → ±5 s | + − vitesse | 1 poursuite | 2 dessus | 3 orbite (souris) |
##           4 cinéma | M mini-carte | I itinéraire | L lidar | U interface | R recommencer | H aide |
##           F2 capture | Échap quitter
## Arguments : godot --path viewer -- --episode=/chemin/episode.json [--hour=16.5] [--cam=0..3]
##             [--screenshot=img.png --time=12.5] [--size=1600x900] [--speed=1] [--loop=0|1]
##             [--orbit=lacet,tangage,distance] [--target=x,y[,h]] [--hud=0] [--minimap=0]
##             [--quality=low] [--novsync --bench=10]   (détails dans viewer/README.md)

const WorldBuilder = preload("res://scripts/world_builder.gd")
const ParkingBuilder = preload("res://scripts/parking_builder.gd")
const Props = preload("res://scripts/props.gd")
const CarFactory = preload("res://scripts/car_factory.gd")
const PedFactory = preload("res://scripts/ped_factory.gd")
const SkyRig = preload("res://scripts/sky_rig.gd")
const Hud = preload("res://scripts/hud.gd")
const Minimap = preload("res://scripts/minimap.gd")

const CAR_COLORS := [Color(0.15, 0.32, 0.7), Color(0.92, 0.92, 0.9), Color(0.1, 0.1, 0.11), Color(0.55, 0.57, 0.6),
		Color(0.2, 0.42, 0.3), Color(0.85, 0.55, 0.12), Color(0.45, 0.12, 0.14), Color(0.75, 0.76, 0.78),
		Color(0.32, 0.36, 0.42), Color(0.95, 0.85, 0.55), Color(0.25, 0.55, 0.75), Color(0.35, 0.22, 0.15)]
const EGO_COLOR := Color(0.85, 0.07, 0.1)
const REASONS_FR := {"goal": "Arrivée à destination", "offroad": "Sortie de route",
		"lane_departure": "Voie d'en face", "wrong_way": "Contresens", "stuck": "Bloqué",
		"timeout": "Temps écoulé", "red_light": "Feu rouge grillé", "stop_sign": "Stop non marqué",
		"ped_yield": "Refus de priorité à un piéton", "ped_hit": "Piéton percuté", "car_hit": "Accrochage",
		"parked": "Garé !", "collision": "Collision", "out_of_lot": "Sortie du parking"}
const KIND_FR := {"bataille": "en bataille", "epi": "en épi", "creneau": "en créneau"}
const LIGHT_FR := ["vert", "orange", "rouge"]
const LIGHT_COL := [Color(0.2, 0.95, 0.4), Color(1.0, 0.7, 0.1), Color(1.0, 0.2, 0.15)]

var quit_at_end := false
var start_time := 0.0
var end_time := -1.0
var start_applied := false
var quit_wait := 0.0
var data: Dictionary
var frames: Array
var scene := "drive"
var dt := 0.1
var t := 0.0
var playing := true
var speed := 1.0
var cam_mode := 0
var hour := 16.5
var night := 0.0
var ego: Node3D
var ego_lights: Array = []
var cars := {}
var car_dist := {}
var peds := {}
var ped_phase := {}
var lights := {}
var camera: Camera3D
var hud: Hud
var minimap: Minimap
var minimap_panel: Control
var route_mesh: MeshInstance3D
var orbit_yaw := 0.8
var orbit_pitch := 0.5
var orbit_dist := 35.0
var orbit_center := Vector3.ZERO
var orbit_set := false
var dragging := false
var screenshot_path := ""
var screenshot_time := -1.0
var frames_waited := 0
var show_hud := true
var cam_yaw := 0.0
# pré-calculs
var ego_cum := PackedFloat32Array()       # distance parcourue par image (rotation des roues)
var ego_s := PackedFloat32Array()         # abscisse de l'agent sur l'itinéraire, par image
var events: Array = []                    # [{s, kind, id}] le long de l'itinéraire
var route_pts: Array = []                 # itinéraire (Vector2) et abscisses, pour les clignotants
var route_cum := PackedFloat32Array()
var buildings_rects: Array = []           # pour la caméra cinéma (éviter l'intérieur des bâtiments)
var parking: Dictionary = {}
var spot_mat: ShaderMaterial
var trace_mats: Array = []
var lidar_mesh: MeshInstance3D
var lidar_angles: Array = []
var lidar_range := 15.0
# caméra cinéma
var cine_pos := Vector3.ZERO
var cine_until := -1.0
var cine_k := 0
var fixed_target := Vector3.ZERO
var has_fixed_target := false
var loop := false
var end_wait := 0.0
var bench := -1.0
var bench_frames := 0
var bench_time := 0.0


func _ready() -> void:
	var path := "res://data/episode.json"
	var cam_arg := -1
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--episode="):
			path = arg.substr(10)
		elif arg.begins_with("--screenshot="):
			screenshot_path = arg.substr(13)
		elif arg.begins_with("--time="):
			screenshot_time = float(arg.substr(7))
		elif arg.begins_with("--cam="):
			cam_arg = int(arg.substr(6))
		elif arg.begins_with("--hour="):
			hour = float(arg.substr(7))
		elif arg.begins_with("--loop="):
			loop = arg.substr(7) != "0"
		elif arg.begins_with("--bench="):
			bench = float(arg.substr(8))
		elif arg.begins_with("--speed="):
			speed = float(arg.substr(8))
		elif arg == "--quit-at-end":
			quit_at_end = true
		elif arg.begins_with("--start="):
			start_time = float(arg.substr(8))
		elif arg.begins_with("--end="):
			end_time = float(arg.substr(6))
		elif arg.begins_with("--hud="):
			show_hud = arg.substr(6) != "0"
		elif arg.begins_with("--size="):
			var wh := arg.substr(7).split("x")
			if wh.size() == 2:
				get_window().size = Vector2i(int(wh[0]), int(wh[1]))
		elif arg.begins_with("--target="):
			var tg := arg.substr(9).split(",")
			if tg.size() >= 2:
				fixed_target = Vector3(float(tg[0]), float(tg[2]) if tg.size() > 2 else 0.0, -float(tg[1]))
				has_fixed_target = true
		elif arg.begins_with("--orbit="):
			var o := arg.substr(8).split(",")
			if o.size() >= 3:
				orbit_yaw = float(o[0])
				orbit_pitch = float(o[1])
				orbit_dist = float(o[2])
				orbit_set = true
	var txt := FileAccess.get_file_as_string(path)
	if txt.is_empty():
		push_error("Épisode introuvable : " + path)
		get_tree().quit(1)
		return
	data = JSON.parse_string(txt)
	frames = data["frames"]
	dt = data["dt"]
	scene = data.get("scene", "drive")
	if scene == "parking" and not "--loop=0" in OS.get_cmdline_user_args():
		loop = true
	var countryside: bool = scene == "drive" and data["map"]["kind"] != "city"
	var sky := SkyRig.setup(self, hour, countryside)
	night = sky["night"]
	for a in OS.get_cmdline_user_args():
		if a == "--quality=low":                 # GPU modeste : ombres simples, sans SSAO ni MSAA
			var sun: DirectionalLight3D = sky["sun"]
			sun.light_angular_distance = 0.0
			sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
			sun.directional_shadow_max_distance = 120.0
			(sky["env"] as Environment).ssao_enabled = false
			get_viewport().msaa_3d = Viewport.MSAA_DISABLED
			get_viewport().screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
		elif a == "--novsync":
			DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	CarFactory.set_night(night)

	if scene == "parking":
		_setup_parking()
	else:
		_setup_drive()
	camera = Camera3D.new()
	camera.far = 5000.0
	camera.fov = 60.0
	add_child(camera)
	camera.current = true
	if cam_arg >= 0:
		cam_mode = cam_arg
	elif scene == "parking":
		cam_mode = 2
	_setup_hud()
	if screenshot_time >= 0.0:
		t = clampf(screenshot_time, 0.0, (frames.size() - 1) * dt)
		playing = false
	_apply(t, 1.0 / 60.0, true)


# ---------------------------------------------------------------------------------------------
# mise en place

func _make_ego() -> void:
	ego = CarFactory.make_car(EGO_COLOR, CarFactory.BERLINE, 0, true)
	ego.name = "Ego"
	add_child(ego)
	if night > 0.3:
		for z in [-0.6, 0.6]:
			var sl := SpotLight3D.new()
			sl.position = Vector3(2.45, 0.72, z)
			sl.rotation = Vector3(0, -PI / 2, 0)
			sl.rotate_object_local(Vector3.RIGHT, -0.12)
			sl.light_color = Color(1.0, 0.95, 0.85)
			sl.light_energy = 4.0
			sl.spot_range = 50.0
			sl.spot_angle = 30.0
			sl.spot_attenuation = 0.7
			sl.shadow_enabled = false
			ego.add_child(sl)
			ego_lights.append(sl)


func _setup_drive() -> void:
	var wb := WorldBuilder.new()
	add_child(wb.build(data["map"], night))
	lights = wb.light_nodes
	for b in data["map"]["decor"]["buildings"]:
		buildings_rects.append(b)
	_add_route_line()
	_make_ego()
	_precompute_drive()


func _setup_parking() -> void:
	parking = data["parking"]
	var pb := ParkingBuilder.new()
	add_child(pb.build(parking, night, frames, dt))
	spot_mat = pb.spot_mat
	trace_mats = pb.trace_mats
	_make_ego()
	ego_cum.resize(frames.size())
	var acc := 0.0
	for i in frames.size():
		if i > 0:
			acc += Vector2(frames[i]["e"][0] - frames[i - 1]["e"][0], frames[i]["e"][1] - frames[i - 1]["e"][1]).length() \
					* signf(float(frames[i]["e"][4]) + 1e-6)
		ego_cum[i] = acc
	if parking.has("lidar") and frames[0].has("lid"):
		lidar_angles = parking["lidar"]["angles"]
		lidar_range = parking["lidar"]["range"]
		lidar_mesh = MeshInstance3D.new()
		lidar_mesh.mesh = ImmediateMesh.new()
		var lm := StandardMaterial3D.new()
		lm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		lm.vertex_color_use_as_albedo = true
		lm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		lidar_mesh.material_override = lm
		lidar_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		lidar_mesh.name = "Lidar"
		add_child(lidar_mesh)
	var g: Array = parking["goal"]
	var s0: Array = frames[0]["e"]
	var mid := Vector2((float(g[0]) * 2.0 + float(s0[0])) / 3.0, (float(g[1]) * 2.0 + float(s0[1])) / 3.0)
	orbit_center = WorldBuilder.v3(mid.x, mid.y, 0.5)
	if not orbit_set:
		match str(parking.get("kind_name", "")):
			"creneau":
				orbit_yaw = -0.16
				orbit_pitch = 0.6
				orbit_dist = 19.0
			"epi":
				orbit_yaw = 1.35
				orbit_pitch = 0.78
				orbit_dist = 22.0
			_:
				orbit_yaw = 1.3
				orbit_pitch = 0.8
				orbit_dist = 23.0


func _add_route_line() -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var pts: Array = data["route"]
	var wb := WorldBuilder.new()
	wb._ribbon(st, pts, 0.08, 0.05)
	route_mesh = MeshInstance3D.new()
	route_mesh.mesh = st.commit()
	var m := Props.emissive(Color(0.25, 0.6, 1.0), 0.6)
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_color.a = 0.42
	route_mesh.material_override = m
	route_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	route_mesh.name = "Route"
	add_child(route_mesh)


## Distances cumulées, abscisse de l'agent sur l'itinéraire et événements (feux, stops, passages).
func _precompute_drive() -> void:
	var n := frames.size()
	ego_cum.resize(n)
	var acc := 0.0
	for i in n:
		if i > 0:
			acc += Vector2(frames[i]["e"][0] - frames[i - 1]["e"][0], frames[i]["e"][1] - frames[i - 1]["e"][1]).length()
		ego_cum[i] = acc
	var route: Array = data["route"]
	var rs := PackedFloat32Array()
	rs.resize(route.size())
	var s := 0.0
	for i in route.size():
		if i > 0:
			s += Vector2(route[i][0] - route[i - 1][0], route[i][1] - route[i - 1][1]).length()
		rs[i] = s
	route_cum = rs
	for q in route:
		route_pts.append(Vector2(q[0], q[1]))
	# projection de l'agent (recherche locale croissante)
	ego_s.resize(n)
	var k := 0
	for i in n:
		var e: Array = frames[i]["e"]
		var p := Vector2(e[0], e[1])
		var best := 1e18
		var lo := maxi(k - 5, 0)
		for j in range(lo, mini(k + 40, route.size())):
			var d := p.distance_squared_to(Vector2(route[j][0], route[j][1]))
			if d < best:
				best = d
				k = j
		ego_s[i] = rs[k]
	# événements sur l'itinéraire
	var map: Dictionary = data["map"]
	for sg in map["signals"]:
		var r := _project(route, rs, Vector2(sg["x"], sg["y"]), float(sg["h"]), 2.2)
		if r >= 0.0:
			events.append({"s": r, "kind": "light" if int(sg["kind"]) == 1 else "stop", "id": int(sg["id"])})
	for i in map["crosswalks"].size():
		var cw: Array = map["crosswalks"][i]
		var r := _project(route, rs, Vector2(cw[0], cw[1]), INF, 3.2)
		if r >= 0.0:
			events.append({"s": r, "kind": "crosswalk", "id": i})
	events.sort_custom(func(a, b): return a["s"] < b["s"])


## Abscisse sur l'itinéraire du point p (si à moins de `tol` m et de même sens), sinon -1.
func _project(route: Array, rs: PackedFloat32Array, p: Vector2, h: float, tol: float) -> float:
	var best := tol * tol
	var res := -1.0
	for j in route.size() - 1:
		var a := Vector2(route[j][0], route[j][1])
		var b := Vector2(route[j + 1][0], route[j + 1][1])
		var ab := b - a
		var L2 := ab.length_squared()
		if L2 < 1e-6:
			continue
		var u := clampf((p - a).dot(ab) / L2, 0.0, 1.0)
		var d := p.distance_squared_to(a + ab * u)
		if d < best:
			if h != INF and absf(wrapf(ab.angle() - h, -PI, PI)) > 0.6:
				continue
			best = d
			res = rs[j] + sqrt(L2) * u
	return res


func _setup_hud() -> void:
	hud = Hud.new()
	add_child(hud)
	hud.visible = show_hud
	if screenshot_path != "":
		hud.help.visible = false
	if scene == "drive":
		minimap_panel = PanelContainer.new()
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(0.04, 0.05, 0.07, 0.66)
		sb.set_corner_radius_all(10)
		sb.set_content_margin_all(5)
		minimap_panel.add_theme_stylebox_override("panel", sb)
		minimap_panel.anchor_left = 1
		minimap_panel.anchor_right = 1
		minimap_panel.anchor_top = 1
		minimap_panel.anchor_bottom = 1
		minimap_panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
		minimap_panel.grow_vertical = Control.GROW_DIRECTION_BEGIN
		minimap_panel.position = Vector2(-14, -14)
		minimap = Minimap.new()
		minimap.setup(data["map"], data["route"])
		minimap_panel.add_child(minimap)
		hud.add_child(minimap_panel)
		for a in OS.get_cmdline_user_args():
			if a == "--minimap=0":
				minimap_panel.visible = false
	else:
		hud.set_parking_mode(true)


# ---------------------------------------------------------------------------------------------
# entrées

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_SPACE:
				playing = not playing
				if playing and t >= (frames.size() - 1) * dt:
					t = 0.0
			KEY_LEFT:
				t = max(t - 5.0, 0.0)
				cine_until = -1.0
			KEY_RIGHT:
				t = min(t + 5.0, (frames.size() - 1) * dt)
				cine_until = -1.0
			KEY_EQUAL, KEY_KP_ADD, KEY_PLUS:
				speed = min(speed * 2.0, 16.0)
			KEY_MINUS, KEY_KP_SUBTRACT:
				speed = max(speed / 2.0, 0.125)
			KEY_1:
				cam_mode = 0
			KEY_2:
				cam_mode = 1
			KEY_3:
				cam_mode = 2
			KEY_4:
				cam_mode = 3
				cine_until = -1.0
			KEY_5:
				cam_mode = 4
			KEY_M:
				if minimap_panel:
					minimap_panel.visible = not minimap_panel.visible
			KEY_I:
				if route_mesh:
					route_mesh.visible = not route_mesh.visible
			KEY_L:
				if lidar_mesh:
					lidar_mesh.visible = not lidar_mesh.visible
			KEY_R:
				t = 0.0
				playing = true
				cine_until = -1.0
			KEY_H:
				hud.help.visible = not hud.help.visible
			KEY_U:
				hud.visible = not hud.visible
			KEY_F2:
				var p := "user://capture_%d.png" % Time.get_ticks_msec()
				get_viewport().get_texture().get_image().save_png(p)
				print("capture : ", ProjectSettings.globalize_path(p))
			KEY_ESCAPE:
				get_tree().quit()
	elif event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_LEFT or event.button_index == MOUSE_BUTTON_RIGHT:
			dragging = event.pressed
			if event.pressed:
				cam_mode = 2
		elif event.button_index == MOUSE_BUTTON_WHEEL_UP:
			orbit_dist = max(orbit_dist * 0.9, 5.0)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			orbit_dist = min(orbit_dist * 1.1, 500.0)
	elif event is InputEventMouseMotion and dragging:
		orbit_yaw -= event.relative.x * 0.006
		orbit_pitch = clampf(orbit_pitch + event.relative.y * 0.006, 0.05, 1.5)


func _process(delta: float) -> void:
	if frames.is_empty():
		return
	if start_time > 0.0 and not start_applied:
		t = start_time                           # vidéo : démarrer à un instant donné
		start_applied = true
	if quit_at_end and (t >= (frames.size() - 1) * dt or (end_time > 0.0 and t >= end_time)):
		quit_wait += delta                       # vidéo : quitter 1,5 s après la fin
		if quit_wait > 1.5:
			get_tree().quit()
	if playing:
		t += delta * speed
		if t >= (frames.size() - 1) * dt:
			t = (frames.size() - 1) * dt
			playing = false
			end_wait = 0.0
	elif loop and screenshot_path == "" and t >= (frames.size() - 1) * dt:
		end_wait += delta                       # rejeu en boucle (stationnement) après 3 s
		if end_wait > 3.0:
			t = 0.0
			playing = true
			cine_until = -1.0
	_apply(t, delta, false)
	if bench > 0.0:
		bench_time += delta
		bench_frames += 1
		if bench_time >= bench:
			print("FPS moyen : %.1f sur %.0f s (%d images, %s)" % [bench_frames / bench_time, bench_time, bench_frames,
					RenderingServer.get_video_adapter_name()])
			get_tree().quit()
	if screenshot_path != "":
		frames_waited += 1
		if frames_waited == 10:
			get_viewport().get_texture().get_image().save_png(screenshot_path)
			get_tree().quit()


# ---------------------------------------------------------------------------------------------
# rejeu

func _lerp_angle(a: float, b: float, w: float) -> float:
	return a + wrapf(b - a, -PI, PI) * w


func _apply(time: float, delta: float, snap: bool) -> void:
	var f := clampf(time / dt, 0.0, frames.size() - 1.0)
	var i := mini(int(floor(f + 1e-4)), frames.size() - 1)
	var j := mini(i + 1, frames.size() - 1)
	var w := clampf(f - i, 0.0, 1.0)
	var A: Dictionary = frames[i]
	var B: Dictionary = frames[j]

	# voiture de l'agent
	var ea: Array = A["e"]
	var eb: Array = B["e"]
	var ex: float = lerpf(ea[0], eb[0], w)
	var ey: float = lerpf(ea[1], eb[1], w)
	var yaw := _lerp_angle(ea[2], eb[2], w)
	var v: float = lerpf(ea[4], eb[4], w)
	ego.position = WorldBuilder.v3(ex, ey, 0)
	ego.rotation.y = yaw
	CarFactory.steer(ego, lerpf(ea[3], eb[3], w))
	CarFactory.spin_wheels(ego, lerpf(ego_cum[i], ego_cum[j], w) / float(ego.get_meta("wheel_radius")))
	var k2 := mini(i + 3, frames.size() - 1)
	var v_next: float = frames[k2]["e"][4]
	var braking := (absf(v_next) < absf(float(ea[4])) - 0.12 and absf(float(ea[4])) > 0.05) or absf(v) < 0.05
	CarFactory.set_lights(ego, braking, v < -0.05)

	if scene == "drive":
		CarFactory.set_indicator(ego, _turn_ahead(i), fmod(t, 0.7) < 0.38)
		_apply_traffic(A, B, w, delta)
		var states: Array = A["l"]
		for id in lights:
			if id < states.size() and int(states[id]) >= 0:
				Props.set_light_state(lights[id], int(states[id]))
		if minimap:
			minimap.update_state(ex, ey, yaw, A["c"], A["p"], A["l"])
	elif lidar_mesh and lidar_mesh.visible:
		_draw_lidar(ex, ey, yaw, A.get("lid", []))
	_update_camera(ego.position, yaw, v, delta, snap, i)
	_update_hud(A, i, v)


## Virage à venir sur l'itinéraire (clignotant) : -1 gauche, +1 droite, 0 tout droit.
## On compare le cap de l'itinéraire 4 m et 30 m devant la voiture.
func _turn_ahead(i: int) -> int:
	if i >= ego_s.size() or route_pts.size() < 3:
		return 0
	var s0: float = ego_s[i]
	var h0 := _route_heading(s0 + 2.0)
	var h1 := _route_heading(s0 + 28.0)
	var dh := wrapf(h1 - h0, -PI, PI)
	if absf(dh) < 0.7:
		return 0
	return -1 if dh > 0.0 else 1


func _route_heading(s: float) -> float:
	var k := route_cum.bsearch(s)
	k = clampi(k, 1, route_pts.size() - 1)
	var d: Vector2 = route_pts[k] - route_pts[k - 1]
	return d.angle()


## Rayons du lidar de l'agent (stationnement) : verts au loin, rouges près d'un obstacle.
func _draw_lidar(ex: float, ey: float, yaw: float, lid: Array) -> void:
	var im: ImmediateMesh = lidar_mesh.mesh
	im.clear_surfaces()
	if lid.is_empty():
		return
	im.surface_begin(Mesh.PRIMITIVE_LINES)
	var o := WorldBuilder.v3(ex, ey, 0.55)
	for k in mini(lid.size(), lidar_angles.size()):
		var d: float = lid[k]
		var a: float = yaw + float(lidar_angles[k])
		var hit := d < lidar_range - 0.01
		var u := clampf(d / 4.0, 0.0, 1.0)
		var col := Color(1.0, 0.15, 0.1).lerp(Color(0.2, 1.0, 0.4), u)
		col.a = 0.85 if hit else 0.12
		im.surface_set_color(col)
		im.surface_add_vertex(o)
		im.surface_add_vertex(o + Vector3(cos(a), 0, -sin(a)) * d)
	im.surface_end()


func _apply_traffic(A: Dictionary, B: Dictionary, w: float, delta: float) -> void:
	var seen := {}
	var cb := {}
	for c in B["c"]:
		cb[int(c[0])] = c
	for c in A["c"]:
		var id := int(c[0])
		seen[id] = true
		if not cars.has(id):
			var h := (id * 2654435761) & 0xffffff
			cars[id] = CarFactory.make_car(CAR_COLORS[h % CAR_COLORS.size()], -1, id + 3, true)
			add_child(cars[id])
			car_dist[id] = 0.0
		var x: float = c[1]
		var y: float = c[2]
		var hd: float = c[3]
		var vv: float = c[4]
		var braking := vv < 0.3
		if cb.has(id) and Vector2(cb[id][1] - x, cb[id][2] - y).length() < 5.0:
			x = lerpf(x, cb[id][1], w)
			y = lerpf(y, cb[id][2], w)
			hd = _lerp_angle(hd, cb[id][3], w)
			braking = braking or float(cb[id][4]) < vv - 0.08
		var car: Node3D = cars[id]
		car.visible = true
		car.position = WorldBuilder.v3(x, y, 0)
		car.rotation.y = hd
		if playing:
			car_dist[id] += vv * delta * speed
		CarFactory.spin_wheels(car, car_dist[id] / float(car.get_meta("wheel_radius")))
		CarFactory.set_lights(car, braking, false)
	for id in cars:
		if not seen.has(id):
			cars[id].visible = false

	seen = {}
	var pb := {}
	for p in B["p"]:
		pb[int(p[0])] = p
	for p in A["p"]:
		var id := int(p[0])
		seen[id] = true
		if not peds.has(id):
			peds[id] = PedFactory.make_ped(id)
			add_child(peds[id])
			ped_phase[id] = float(id) * 1.3
		var x: float = p[1]
		var y: float = p[2]
		if pb.has(id) and Vector2(pb[id][1] - x, pb[id][2] - y).length() < 3.0:
			x = lerpf(x, pb[id][1], w)
			y = lerpf(y, pb[id][2], w)
		var walking := int(p[4]) == 1
		peds[id].visible = true
		peds[id].position = WorldBuilder.v3(x, y, 0)
		peds[id].rotation.y = float(p[3])
		if walking and playing:
			ped_phase[id] += delta * speed * 7.0
		PedFactory.animate_ped(peds[id], ped_phase[id], walking, t)
	for id in peds:
		if not seen.has(id):
			peds[id].visible = false


# ---------------------------------------------------------------------------------------------
# caméras

func _update_camera(target: Vector3, yaw: float, v: float, delta: float, snap: bool, i: int) -> void:
	var desired: Vector3
	var look: Vector3
	var fov := 60.0
	var k := 1.0 if snap else 1.0 - exp(-5.0 * delta)
	if snap:
		cam_yaw = yaw
	var yaw_rate := 3.0 if scene == "drive" else 2.0
	cam_yaw = _lerp_angle(cam_yaw, yaw, 1.0 if snap else 1.0 - exp(-yaw_rate * delta))
	var fwd := Vector3(cos(cam_yaw), 0, -sin(cam_yaw))
	match cam_mode:
		0:
			if scene == "parking":
				var back := -fwd if v >= -0.05 else fwd
				desired = target + back * 8.5 + Vector3(0, 4.2, 0)
				look = target + Vector3(0, 0.8, 0)
			else:
				desired = target - fwd * 10.5 + Vector3(0, 3.9, 0)
				look = target + fwd * 7.0 + Vector3(0, 1.1, 0)
		1:
			var h := 70.0 if scene == "drive" else 26.0
			var c := target if scene == "drive" else orbit_center.lerp(target, 0.4)
			desired = c + Vector3(0, h, 0) - fwd * 0.01
			look = c
			fov = 55.0
		2:
			var c := target if scene == "drive" else orbit_center
			if has_fixed_target:
				c = fixed_target
			desired = c + Vector3(cos(orbit_yaw) * cos(orbit_pitch), sin(orbit_pitch),
					sin(orbit_yaw) * cos(orbit_pitch)) * orbit_dist
			look = c + Vector3(0, 0.8, 0)
			fov = 50.0
		4:
			# caméra embarquée (place du conducteur)
			var fy := Vector3(cos(yaw), 0, -sin(yaw))
			var left := Vector3(-sin(yaw), 0, -cos(yaw))
			desired = target + fy * 0.15 + left * 0.38 + Vector3(0, 1.22, 0)
			look = desired + fy * 10.0 + Vector3(0, -0.35, 0)
			fov = 70.0
			k = 1.0
		_:
			if cine_until < 0.0 or t >= cine_until or t < cine_until - 30.0 or _cine_lost(target):
				_pick_cine_shot(i)
				k = 1.0
			desired = cine_pos
			look = target + Vector3(0, 0.9, 0)
			var dist := cine_pos.distance_to(look)
			fov = clampf(rad_to_deg(2.0 * atan(5.5 / maxf(dist, 1.0))), 14.0, 60.0)
	camera.position = camera.position.lerp(desired, k) if cam_mode < 3 else desired
	camera.fov = lerpf(camera.fov, fov, k) if cam_mode < 3 else fov
	camera.near = 0.05 if cam_mode == 4 else 0.1
	if camera.position.distance_to(look) > 0.01:
		camera.look_at(look, Vector3.UP)


func _cine_lost(target: Vector3) -> bool:
	return cine_pos.distance_to(target) > (60.0 if scene == "drive" else 30.0)


## Plan fixe au bord de la route : on vise l'endroit où sera la voiture dans ~2-3 s, décalé sur le
## côté, en évitant l'intérieur des bâtiments ; le plan change au bout de quelques secondes.
func _pick_cine_shot(i: int) -> void:
	cine_k += 1
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(cine_k * 7919 + int(t * 10.0))
	if scene == "parking":
		var g: Array = parking["goal"]
		var gc := WorldBuilder.v3(g[0], g[1], 0)
		var ang := rng.randf() * TAU
		var r := rng.randf_range(9.0, 15.0)
		cine_pos = gc + Vector3(cos(ang) * r, rng.randf_range(1.4, 6.0), sin(ang) * r)
		cine_until = t + 4.5
		return
	var ahead := int(rng.randf_range(2.0, 3.5) / dt)
	var a := mini(i + ahead, frames.size() - 1)
	var e: Array = frames[a]["e"]
	var p := Vector2(e[0], e[1])
	var hd: float = e[2]
	var fw := Vector2(cos(hd), sin(hd))
	var lf := Vector2(-fw.y, fw.x)
	for attempt in 12:
		var side := -1.0 if rng.randf() < 0.6 else 1.0          # plutôt côté droit (trottoir)
		var lat := rng.randf_range(6.5, 11.0)
		var lon := rng.randf_range(-4.0, 10.0)
		var hgt := rng.randf_range(1.2, 3.2)
		if rng.randf() < 0.2:
			hgt = rng.randf_range(8.0, 16.0)                     # plan en hauteur
			lat += 6.0
		var q := p + lf * lat * side + fw * lon
		if _inside_building(q, 1.5) and attempt < 11:
			continue
		cine_pos = WorldBuilder.v3(q.x, q.y, hgt)
		break
	cine_until = t + rng.randf_range(5.0, 7.5)


func _inside_building(q: Vector2, margin: float) -> bool:
	for b in buildings_rects:
		var c := Vector2(b[0], b[1])
		if c.distance_squared_to(q) > 900.0:
			continue
		var d := (q - c).rotated(-float(b[5]))
		if absf(d.x) < float(b[2]) / 2.0 + margin and absf(d.y) < float(b[3]) / 2.0 + margin:
			return true
	return false


# ---------------------------------------------------------------------------------------------
# interface

func _update_hud(fr: Dictionary, i: int, v: float) -> void:
	var e: Array = fr["e"]
	var total := (frames.size() - 1) * dt
	hud.set_progress(t / maxf(total, 0.001))
	var pol := _policy_name()
	var last := i >= frames.size() - 1
	if scene == "parking":
		var kind: String = parking.get("kind_name", data.get("scenario", ""))
		hud.set_title("Stationnement " + KIND_FR.get(kind, kind) + "  ·  " + pol,
				"t = %4.1f s / %4.1f s   ×%s   manœuvres %d   récompense %5.1f" % [t, total, _speed_txt(), int(fr.get("g", 0)), float(fr["r"])])
		hud.speed_lbl.text = "%.1f" % absf(v * 3.6)
		hud.set_gear(v < -0.05, absf(v) < 0.05)
		var g: Array = parking["goal"]
		var dx := float(g[0]) - float(e[0])
		var dy := float(g[1]) - float(e[1])
		var dyaw := absf(wrapf(float(e[2]) - float(g[2]), -PI, PI))
		if kind == "bataille":
			dyaw = minf(dyaw, PI - dyaw)
		var d := sqrt(dx * dx + dy * dy)
		var ok := d < 0.5 and dyaw < 0.1
		hud.set_event("Place : %.2f m · %d°" % [d, roundi(rad_to_deg(dyaw))],
				Color(0.3, 1.0, 0.45) if ok else Color(1.0, 0.82, 0.2),
				"marche arrière" if v < -0.05 else ("arrêt" if absf(v) < 0.05 else "marche avant"))
	else:
		hud.set_title(pol + "  ·  scénario « %s »" % data.get("scenario", ""),
				"t = %5.1f s / %5.1f s   ×%s   récompense %6.1f" % [t, total, _speed_txt(), float(fr["r"])])
		var lim := roundi(float(e[5]) * 3.6)
		hud.set_speed(v * 3.6, lim, v * 3.6 > lim + 3.0)
		_hud_event(fr, i)
	for m in trace_mats:
		(m as ShaderMaterial).set_shader_parameter("now", t)
	if spot_mat:
		spot_mat.set_shader_parameter("done", 1.0 if (last and data["reason"] == "parked") else 0.0)
	if last:
		var reason: String = data["reason"]
		hud.set_banner(REASONS_FR.get(reason, reason), reason == "goal" or reason == "parked")
	else:
		hud.set_banner("", true)


## « dossier/fichier » du checkpoint (ex. bc_ppo/best.pt), ou le nom de la référence (expert…).
func _policy_name() -> String:
	var p := str(data.get("policy", ""))
	var parts := p.replace("\\", "/").split("/", false)
	if parts.size() >= 2:
		return parts[parts.size() - 2] + "/" + parts[parts.size() - 1]
	return p


func _speed_txt() -> String:
	return ("%d" % int(speed)) if speed >= 1.0 else ("1/%d" % int(1.0 / speed))


func _hud_event(fr: Dictionary, i: int) -> void:
	var s: float = ego_s[i] if i < ego_s.size() else 0.0
	var found: Array = []
	for ev in events:
		var d: float = ev["s"] - s
		if d > -1.0 and d < 250.0:
			found.append([ev, d])
		if found.size() >= 2:
			break
	if found.is_empty():
		hud.set_event("Voie libre", Color(0, 0, 0, 0), "")
		return
	var txt: Array = []
	var col := Color(0, 0, 0, 0)
	for k in found.size():
		var ev: Dictionary = found[k][0]
		var d: float = maxf(found[k][1], 0.0)
		var line := ""
		match ev["kind"]:
			"light":
				var st := -1
				var states: Array = fr["l"]
				if ev["id"] < states.size():
					st = int(states[ev["id"]])
				line = "Feu %s  ·  %d m" % [LIGHT_FR[clampi(st, 0, 2)] if st >= 0 else "", roundi(d)]
				if k == 0:
					col = LIGHT_COL[clampi(st, 0, 2)] if st >= 0 else Color(0.6, 0.6, 0.6)
			"stop":
				line = "Stop  ·  %d m" % roundi(d)
				if k == 0:
					col = Color(0.85, 0.1, 0.1)
			_:
				line = "Passage piéton  ·  %d m" % roundi(d)
				if k == 0:
					col = Color(0.95, 0.95, 0.95)
		txt.append(line)
	hud.set_event(txt[0], col, ("ensuite : " + txt[1]) if txt.size() > 1 else "")
