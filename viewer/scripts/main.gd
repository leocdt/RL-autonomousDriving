extends Node3D
## Visualiseur : affiche un épisode exporté par `python -m autodrive.export3d` (conduite) ou
## `python -m autodrive.export_parking3d` (stationnement, "scene": "parking"), ou calculé à la demande
## pour le launcher (app.gd) : les images arrivent alors au fil du calcul (push_frames, finish).
## Aucune logique de conduite ici : on interpole simplement les états reçus.
##
## Touches : Espace pause | ← → ±5 s | + − vitesse | 1 poursuite | 2 dessus | 3 orbite (souris) |
##           4 cinéma | M mini-carte | I itinéraire | L perception et décisions | U interface |
##           R recommencer | H aide | F2 capture | N nouvelle course (launcher) | Échap menu ou quitter
## Arguments : godot --path viewer -- --episode=/chemin/episode.json [--hour=16.5] [--cam=0..3]  [--bigmap=1]
##             [--screenshot=img.png --time=12.5] [--size=1600x900] [--speed=1] [--loop=0|1]
##             [--orbit=lacet,tangage,distance] [--target=x,y[,h]] [--hud=0] [--minimap=0]
##             [--quality=low] [--novsync --bench=10]   (détails dans viewer/README.md)

const WorldBuilder = preload("res://scripts/world_builder.gd")
const ParkingBuilder = preload("res://scripts/parking_builder.gd")
const HighwayBuilder = preload("res://scripts/highway_builder.gd")
const TruckFactory = preload("res://scripts/truck_factory.gd")
const RegionBuilder = preload("res://scripts/region_builder.gd")
const Props = preload("res://scripts/props.gd")
const CarFactory = preload("res://scripts/car_factory.gd")
const PedFactory = preload("res://scripts/ped_factory.gd")
const SkyRig = preload("res://scripts/sky_rig.gd")
const Lang = preload("res://scripts/lang.gd")
const Hud = preload("res://scripts/hud.gd")
const Minimap = preload("res://scripts/minimap.gd")
const AnimalFactory = preload("res://scripts/animal_factory.gd")
const Rain = preload("res://scripts/rain.gd")
const Report = preload("res://scripts/report.gd")
const CarAudio = preload("res://scripts/car_audio.gd")

static var sound_on := false             # gardé d'une course à l'autre (touche S)
const Perception = preload("res://scripts/perception.gd")
const Boarding = preload("res://scripts/boarding.gd")
const RideMap = preload("res://scripts/ride_map.gd")
const Cockpit = preload("res://scripts/cockpit.gd")

signal menu_requested                    # Échap, quand la course vient du launcher
signal again_requested                   # N : nouvelle course avec les mêmes réglages
signal event_requested(what: String)     # E, F, O : provoquer un imprévu dans la course en direct
signal silence_requested(zones: Array)   # zones du réseau de conduite à éteindre (toutes les autres rallumées)
signal compare_requested                 # C : la même course, cerveau intact

const CAR_COLORS := [Color(0.15, 0.32, 0.7), Color(0.92, 0.92, 0.9), Color(0.1, 0.1, 0.11), Color(0.55, 0.57, 0.6),
		Color(0.2, 0.42, 0.3), Color(0.85, 0.55, 0.12), Color(0.45, 0.12, 0.14), Color(0.75, 0.76, 0.78),
		Color(0.32, 0.36, 0.42), Color(0.95, 0.85, 0.55), Color(0.25, 0.55, 0.75), Color(0.35, 0.22, 0.15)]
const EGO_COLOR := Color(0.85, 0.07, 0.1)
const REASONS_FR := {"goal": "Arrivée à destination", "offroad": "Sortie de route",
		"lane_departure": "Voie d'en face", "wrong_way": "Contresens", "stuck": "Bloqué",
		"timeout": "Temps écoulé", "red_light": "Feu rouge grillé", "stop_sign": "Stop non marqué",
		"ped_yield": "Refus de priorité à un piéton", "ped_hit": "Piéton percuté", "car_hit": "Accrochage",
		"hazard_hit": "Obstacle percuté", "priority": "Refus de priorité", "yellow_light": "Orange grillé", "cut_in": "Queue de poisson", "undertake": "Dépassement par la droite", "missed_exit": "Sortie manquée", "parked": "Garé !", "arrived": "Arrivé à destination", "collision": "Collision en se garant",
		"out_of_lot": "Sortie du parking"}
const KIND_FR := {"bataille": "Stationnement en bataille", "epi": "Stationnement en épi", "creneau": "Stationnement en créneau"}
const LIGHT_FR := ["Feu vert  ·  %d m", "Feu orange  ·  %d m", "Feu rouge  ·  %d m"]
const LIGHT_COL := [Color(0.2, 0.95, 0.4), Color(1.0, 0.7, 0.1), Color(1.0, 0.2, 0.15)]

# fournis par app.gd avant l'ajout à la scène (sinon : arguments de la ligne de commande)
var preset := {}                         # {data, finished, hour, cam, perception, from_menu, backdrop}
var from_menu := false
var backdrop := false                    # décor animé derrière le menu : ni interface ni touches
var finished := true                     # false tant que des images peuvent encore arriver
var view := "drive"                      # ce que fait la voiture à cet instant : "drive" ou "parking"
var perception: Perception
var cockpit: Cockpit                     # habitacle, construit au premier passage en vue conducteur
var sky_env: Environment
var turn_side := 0                       # clignotant : -1 gauche, +1 droite
var head := Vector2.ZERO                 # regard du conducteur (lacet, tangage), à la souris
var head_rest := Vector2.ZERO            # regard au repos (--look=lacet,tangage)
var show_perception := false
var show_map := true
var show_brain := false                  # réseau ouvert (touche B)
var show_eyes := true                    # images des caméras (touche Y, modèle caméra seulement)
var has_eyes := false
var silenced: Array = []                 # zones que l'utilisateur a éteintes
var marked_off: Array = []               # zones éteintes à la dernière image examinée (repères de la frise)
var show_route := true
var goal_w: Array = []                   # place visée [x, y, cap] dans le repère du monde
var hazard: Node3D                       # enfant ou animal qui surgit
var hazard_key := ""
var hazard_run := 0.0                    # distance parcourue par lui (animation)
var hazard_avoided := 0
var toast := ""                          # message bref (« Évité ! »)
var toast_until := -1.0
var toast_good := true
var audio: CarAudio
var report: Report                       # bilan de fin de course
var marks_done := 0                      # images déjà examinées pour les repères de la frise
var slowmo := true                       # ralenti automatique quand un imprévu surgit (touche G)
var slow_until := -1.0
var weather := "clear"
var rain: Rain
var trace_nodes: Array = []              # trace de la manœuvre, refaite au fil des images reçues
var ped_cw := {}                         # piéton -> passage le plus proche (hauteur du trottoir)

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
var region: RegionBuilder                 # grande région (taxi) : relief des ponts ; null ailleurs
var last_shot := 0
var client: Boarding                      # le passager du taxi, et la portière
var big_map: RideMap                      # toute la région (touche M)
var highway: HighwayBuilder              # autoroute : géométrie de la route et circulation d'en face (null ailleurs)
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
var route_k := 0                          # dernier point d'itinéraire atteint (précalcul)
var buildings_rects: Array = []           # pour la caméra cinéma (éviter l'intérieur des bâtiments)
var parking: Dictionary = {}
var spot_mat: ShaderMaterial
var trace_mats: Array = []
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
	from_menu = preset.get("from_menu", false)
	backdrop = preset.get("backdrop", false)
	var perception_arg := -1
	var args := PackedStringArray() if backdrop else OS.get_cmdline_user_args()
	for arg in args:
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
		elif arg == "--sound":
			sound_on = true
		elif arg.begins_with("--perception="):
			perception_arg = int(arg.substr(13))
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
		elif arg.begins_with("--look="):
			var lk := arg.substr(7).split(",")
			head_rest = Vector2(float(lk[0]), float(lk[1]) if lk.size() > 1 else 0.0)
			head = head_rest
		elif arg.begins_with("--orbit="):
			var o := arg.substr(8).split(",")
			if o.size() >= 3:
				orbit_yaw = float(o[0])
				orbit_pitch = float(o[1])
				orbit_dist = float(o[2])
				orbit_set = true
	if preset.has("data"):
		data = preset["data"]
		finished = preset.get("finished", true)
		hour = preset.get("hour", hour)
		cam_arg = preset.get("cam", cam_arg)
	else:
		var txt := FileAccess.get_file_as_string(preset.get("path", path))
		if txt.is_empty():
			push_error("Épisode introuvable : " + path)
			get_tree().quit(1)
			return
		data = JSON.parse_string(txt)
	if backdrop:
		show_hud = false
		loop = true
		cam_arg = 0
		hour = preset.get("hour", hour)
	frames = data["frames"]
	dt = data["dt"]
	scene = data.get("scene", "drive")
	view = scene
	# perception affichée par défaut au stationnement (comme avant), sinon à la demande (touche L)
	show_perception = scene == "parking" if perception_arg < 0 else perception_arg == 1
	show_perception = preset.get("perception", show_perception) and not backdrop
	silenced = preset.get("silenced", []).duplicate()
	show_brain = preset.get("brain", "--brain=1" in args) and data.has("brain")
	if scene == "parking" and not from_menu and not "--loop=0" in OS.get_cmdline_user_args():
		loop = true
	var countryside: bool = scene == "drive" and data["map"]["kind"] != "city"
	weather = str(data.get("options", {}).get("weather", "clear"))
	for a in args:
		if a.begins_with("--weather="):
			weather = a.substr(10)
	var sky := SkyRig.setup(self, hour, countryside, weather)
	if weather == "rain":
		rain = Rain.new(sky["night"])
		add_child(rain)
	night = sky["night"]
	sky_env = sky["env"]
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
	perception = Perception.new()
	perception.setup(self)
	add_child(perception)
	camera = Camera3D.new()
	camera.far = 5000.0
	camera.fov = 60.0
	add_child(camera)
	camera.current = true
	if backdrop:
		camera.h_offset = -3.8                           # voiture à droite, à côté du menu
	if cam_arg >= 0:
		cam_mode = cam_arg
	elif scene == "parking":
		cam_mode = 2
	_setup_hud()
	if screenshot_time >= 0.0:
		playing = false
		if finished:
			t = clampf(screenshot_time, 0.0, (frames.size() - 1) * dt)
	_apply(t, 1.0 / 60.0, true)


# ---------------------------------------------------------------------------------------------
# images reçues au fil du calcul (launcher)

func push_frames(more: Array) -> void:
	frames.append_array(more)
	_extend_path()
	if scene == "drive" and not parking.is_empty() and int(frames[frames.size() - 1].get("ph", 0)) == 2:
		_rebuild_trace()


## Trace de la manœuvre de stationnement, dans le repère du monde.
func _rebuild_trace() -> void:
	var i := frames.size() - 1
	while i > 0 and int(frames[i - 1].get("ph", 0)) == 2:
		i -= 1
	for n in trace_nodes:
		n.queue_free()
	var before := get_child_count()
	trace_mats = ParkingBuilder.new().add_trace(self, frames, i, dt)
	trace_nodes = get_children().slice(before)


## Repères de la frise : imprévus, arrêts, freinages d'urgence, début du stationnement.
func _scan_marks() -> void:
	for i in range(marks_done, frames.size()):
		var a: Dictionary = frames[i]
		var b: Dictionary = frames[maxi(i - 1, 0)]
		if a.has("br") and a["br"]["off"] != marked_off:
			var gone: Array = a["br"]["off"].filter(func(k): return not k in marked_off)
			if not gone.is_empty():
				hud.add_mark(i * dt, Color(1.0, 0.42, 0.32), tr("Zone éteinte : %s") % _zone_names(gone))
			else:
				hud.add_mark(i * dt, Color(0.45, 1.0, 0.55), tr("Zone rallumée : %s") % _zone_names(marked_off.filter(func(k): return not k in a["br"]["off"])))
			marked_off = a["br"]["off"]
		if a.has("hz") and (not b.has("hz") or int(b["hz"][5]) != int(a["hz"][5])):
			hud.add_mark(i * dt, Color(1.0, 0.25, 0.7), _hazard_name(a["hz"]))
		if int(a.get("ph", 0)) > 0 and int(b.get("ph", 0)) == 0 and i > 0:
			hud.add_mark(i * dt, Color(0.3, 0.55, 1.0), tr("Stationnement"))
		if i > 4 and float(a["e"][4]) < 0.3 and float(b["e"][4]) >= 0.3 and a.get("see", {}).has("stop") and int(a.get("ph", 0)) == 0 \
				and float(a["see"]["stop"][0]) < 9.0 and int(a["see"]["stop"][1]) in [1, 2, 3]:
			var what := int(a["see"]["stop"][1])
			hud.add_mark(i * dt, Color(1.0, 0.35, 0.3) if what == 1 else Color(0.85, 0.5, 0.3), tr(["Feu", "Stop", "Cédez le passage"][what - 1]))
	marks_done = frames.size()


func _seek(time: float) -> void:
	t = clampf(time, 0.0, end_time_s())
	cine_until = -1.0
	if finished:
		playing = true


func show_toast(text: String, good := true) -> void:
	toast = text
	toast_good = good
	toast_until = t + 2.0 * maxf(speed, 1.0)


func _provoke(what: String) -> void:
	if not from_menu or scene != "drive":
		return
	if finished:
		show_toast("La course est terminée", false)
	elif view == "parking":
		show_toast("Pas pendant le stationnement", false)
	else:
		event_requested.emit(what)


func finish(reason: String, total: float) -> void:
	data["reason"] = reason
	data["return"] = total
	finished = true
	if screenshot_time >= 0.0:
		t = clampf(screenshot_time, 0.0, (frames.size() - 1) * dt)
		_apply(t, 1.0 / 60.0, true)


## Ralenti pendant les deux premières secondes d'un imprévu (vitesse de lecture normale seulement).
func _slow_factor() -> float:
	if not slowmo or not from_menu or speed != 1.0 or scene != "drive" or screenshot_path != "":
		return 1.0
	var i := clampi(int(t / dt), 0, frames.size() - 1)
	if frames[i].has("hz") and int(frames[i]["hz"][0]) != 2:
		var j := i
		while j > 0 and i - j < 20 and frames[j - 1].has("hz"):
			j -= 1
		if i - j < 20:
			return 0.4
	return 1.0


func end_time_s() -> float:
	return (frames.size() - 1) * dt


func _parking_at(i: int) -> bool:
	return scene == "parking" or int(frames[i].get("ph", 0)) > 0


# ---------------------------------------------------------------------------------------------
# mise en place

func _make_ego() -> void:
	ego = CarFactory.make_car(EGO_COLOR, CarFactory.BERLINE, 0, true)
	ego.name = "Ego"
	add_child(ego)
	if rain:
		ego.add_child(Rain.shelter())
	if night > 0.3 or weather != "clear":                        # feux de croisement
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
	parking = data.get("parking", {})                    # places le long de la rue (conduite puis stationnement)
	if data["map"]["kind"] == "region":
		region = RegionBuilder.new()
		add_child(region.build(data["map"], night))
		highway = region.highway
		lights = region.light_nodes
	elif data["map"].has("highway"):
		highway = HighwayBuilder.new()
		add_child(highway.build(data["map"], night))
	else:
		var wb := WorldBuilder.new()
		add_child(wb.build(data["map"], night, parking))
		lights = wb.light_nodes
	if not parking.is_empty():
		var pb := ParkingBuilder.new()
		var site := pb.build(parking, night, [], dt, true)
		var o: Array = parking["origin"]
		site.position = WorldBuilder.v3(o[0], o[1], 0.02)
		site.rotation.y = float(o[2])
		add_child(site)
		spot_mat = pb.spot_mat
		goal_w = parking["goal_world"]
		orbit_center = WorldBuilder.v3(goal_w[0], goal_w[1], 0.5)
	for b in data["map"]["decor"]["buildings"]:
		buildings_rects.append(b)
	_add_route_line()
	_make_ego()
	_prepare_route()
	_extend_path()


func _setup_parking() -> void:
	parking = data["parking"]
	var pb := ParkingBuilder.new()
	add_child(pb.build(parking, night, frames, dt))
	spot_mat = pb.spot_mat
	trace_mats = pb.trace_mats
	_make_ego()
	_extend_path()
	var g: Array = parking["goal"]
	goal_w = g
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
	route_mesh = MeshInstance3D.new()
	if region:
		route_mesh.mesh = region.route_mesh(pts)
	else:
		wb._ribbon(st, pts, 0.08, 0.05)
		route_mesh.mesh = st.commit()
	var m := Props.emissive(Color(0.25, 0.6, 1.0), 0.6)
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_color.a = 0.42
	route_mesh.material_override = m
	route_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	route_mesh.name = "Route"
	add_child(route_mesh)


## Distance parcourue (rotation des roues) et abscisse sur l'itinéraire, pour les images pas encore traitées.
func _extend_path() -> void:
	var n0 := ego_cum.size()
	var n := frames.size()
	ego_cum.resize(n)
	ego_s.resize(n)
	var acc := ego_cum[n0 - 1] if n0 > 0 else 0.0
	for i in range(n0, n):
		var e: Array = frames[i]["e"]
		var p := Vector2(e[0], e[1])
		if i > 0:
			acc += p.distance_to(Vector2(frames[i - 1]["e"][0], frames[i - 1]["e"][1])) * (-1.0 if float(e[4]) < 0.0 else 1.0)
		ego_cum[i] = acc
		if route_pts.is_empty():
			continue
		var best := 1e18                                 # projection sur l'itinéraire (recherche locale croissante)
		for j in range(maxi(route_k - 5, 0), mini(route_k + 40, route_pts.size())):
			var d := p.distance_squared_to(route_pts[j])
			if d < best:
				best = d
				route_k = j
		ego_s[i] = route_cum[route_k]


## Abscisses de l'itinéraire et événements qui s'y trouvent (feux, stops, passages).
func _prepare_route() -> void:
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
	# événements sur l'itinéraire
	if data.has("events"):                           # région : la simulation donne leur abscisse
		for ev in data["events"]:
			events.append({"s": float(ev[0]), "kind": {1: "light", 2: "stop", 3: "yield", 5: "turn"}.get(int(ev[1]), "crosswalk"), "id": int(ev[2])})
		return
	var map: Dictionary = data["map"]
	for sg in map["signals"]:
		var r := _project(route, rs, Vector2(sg["x"], sg["y"]), float(sg["h"]), 2.2)
		if r >= 0.0:
			events.append({"s": r, "kind": "light" if int(sg["kind"]) == 1 else ("stop" if int(sg["kind"]) == 2 else "yield"), "id": int(sg["id"])})
	for i in map["crosswalks"].size():
		var cw: Array = map["crosswalks"][i]
		var r := _project(route, rs, Vector2(cw[0], cw[1]), INF, 3.2)
		if r >= 0.0:
			events.append({"s": r, "kind": "crosswalk", "id": i})
	for at in data.get("turns", []):
		events.append({"s": float(at), "kind": "turn", "id": -1})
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
	hud.with_toolbar = from_menu
	add_child(hud)
	hud.visible = show_hud
	if data.has("brain"):
		hud.brain.setup(data["brain"])
	hud.show_brain(show_brain)
	hud.show_decision(show_perception)
	hud.brain_toggled.connect(_toggle_brain)
	hud.eyes_toggled.connect(_toggle_eyes)
	has_eyes = str(data.get("options", {}).get("model", "")) == "eyes"
	if has_eyes:
		hud.use_eyes()
		show_eyes = preset.get("eyes", true)
		hud.show_eyes(show_eyes and view == "drive")
	hud.zone_clicked.connect(_toggle_zone)
	hud.camera_picked.connect(_set_camera)
	hud.perception_toggled.connect(_toggle_perception)
	hud.menu_pressed.connect(func(): menu_requested.emit())
	hud.sound_toggled.connect(_toggle_sound)
	hud.mark_sound(sound_on)
	hud.event_pressed.connect(_provoke)
	hud.seek_requested.connect(_seek)
	hud.set_timeline(from_menu)
	hud.set_events(from_menu and scene == "drive", {"city": "enfant", "highway": "autoroute", "region": "enfant ou animal"}.get(data.get("map", {}).get("kind", "city"), "animal"))
	if from_menu:
		hud.help.text = "Espace pause · ← → ±5 s · + − vitesse · I itinéraire · M carte · B cerveau · G ralenti · P garder la course · R revoir · N nouvelle · Échap menu"
	if screenshot_path != "":
		hud.help.visible = false
	if OS.has_feature("movie"):                              # vidéo : pas de rappel des touches à l'image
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
				show_map = false
			elif a == "--bigmap=1" and data.has("sketch"):
				_toggle_big_map.call_deferred()
	else:
		hud.set_parking_mode(true)


# ---------------------------------------------------------------------------------------------
# entrées

func _set_camera(mode: int) -> void:
	cam_mode = mode
	cine_until = -1.0
	hud.mark_camera(mode)


## Garde la course (images déjà reçues) dans viewer/data/courses, pour la revoir depuis le menu.
func _save_run() -> void:
	if not from_menu:
		return
	var dir := "res://data/courses"
	DirAccess.make_dir_recursive_absolute(dir)
	var o: Dictionary = data.get("options", {})
	var now := Time.get_datetime_dict_from_system()
	var what := {"route": "conduite", "parking": "parking", "enchaine": "conduite_puis_parking"}.get(o.get("mode", ""), "course") as String
	var file := "%s/%04d-%02d-%02d_%02d-%02d_%s_n°_%d.json" % [dir, now["year"], now["month"], now["day"], now["hour"], now["minute"], what, int(o.get("seed", 0))]
	data["frames"] = frames
	data["hour"] = hour
	if not finished:
		data["reason"] = "timeout"
		data["return"] = 0.0
	var f := FileAccess.open(file, FileAccess.WRITE)
	if f == null:
		show_toast("Enregistrement impossible", false)
		return
	f.store_string(JSON.stringify(data))
	show_toast("Course gardée : à revoir depuis le menu")


func _toggle_sound() -> void:
	sound_on = not sound_on
	hud.mark_sound(sound_on)


func _toggle_perception() -> void:
	show_perception = not show_perception
	hud.show_decision(show_perception)


## Ouvre ou referme le réseau : ses neurones en direct, et de quoi en éteindre.
func _toggle_brain() -> void:
	if not data.has("brain"):
		show_toast("Ce réseau n'a pas été cartographié", false)
		hud.show_brain(false)
		return
	show_brain = not show_brain
	hud.show_brain(show_brain)
	hud.show_decision(show_perception)


## Taxi : toute la région en plein écran, la course continue derrière.
func _toggle_big_map() -> void:
	if big_map == null:
		big_map = RideMap.new()
		add_child(big_map)
		var r: Dictionary = data["ride"]
		big_map.show_ride(data["sketch"], data["route"], r["client"], r["dest"])
		big_map.cancelled.connect(_toggle_big_map)
		big_map.visible = false
	big_map.visible = not big_map.visible
	if big_map.visible:
		big_map.fit()


func _toggle_eyes() -> void:
	if not has_eyes:
		show_toast("Ce modèle conduit au lidar, sans caméra", false)
		return
	show_eyes = not show_eyes
	hud.show_eyes(show_eyes)


func _toggle_zone(key: String) -> void:
	if not from_menu or not data.has("brain"):
		return
	if finished and preset.get("finished", true):
		show_toast("Course enregistrée : ses neurones ne changent plus", false)
		return
	if key in silenced:
		silenced.erase(key)
	else:
		silenced.append(key)
	if finished:
		show_toast("Ce sera pour la prochaine course (N)")
	silence_requested.emit(silenced)


func _zone_names(keys: Array) -> String:
	var out: Array = []
	for g in data["brain"]["groups"]:
		if g["key"] in keys:
			out.append(tr("« %s »") % tr(g["label"]))
	return ", ".join(out)


## État du réseau à l'image i : il ne décide que toutes les 0,4 s.
func _brain_at(i: int) -> Dictionary:
	for j in range(i, maxi(i - 6, -1), -1):
		if frames[j].has("br"):
			return frames[j]["br"]
	return {}


func _unhandled_input(event: InputEvent) -> void:
	if backdrop:
		return
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_SPACE:
				playing = not playing
				if playing and finished and t >= end_time_s():
					t = 0.0
			KEY_LEFT:
				t = max(t - 5.0, 0.0)
				cine_until = -1.0
			KEY_RIGHT:
				t = min(t + 5.0, end_time_s())
				cine_until = -1.0
			KEY_EQUAL, KEY_KP_ADD, KEY_PLUS:
				speed = min(speed * 2.0, 16.0)
			KEY_MINUS, KEY_KP_SUBTRACT:
				speed = max(speed / 2.0, 0.125)
			KEY_1, KEY_2, KEY_3, KEY_4, KEY_5:
				_set_camera(event.keycode - KEY_1)
			KEY_KP_1, KEY_KP_2, KEY_KP_3, KEY_KP_4, KEY_KP_5:
				_set_camera(event.keycode - KEY_KP_1)
			KEY_M:
				if data.has("sketch"):
					_toggle_big_map()
				else:
					show_map = not show_map
			KEY_I:
				show_route = not show_route
			KEY_L:
				_toggle_perception()
			KEY_B:
				_toggle_brain()
			KEY_Y:
				_toggle_eyes()
			KEY_6, KEY_7, KEY_8, KEY_9:
				if show_brain and event.keycode - KEY_6 < data["brain"]["groups"].size():
					_toggle_zone(data["brain"]["groups"][event.keycode - KEY_6]["key"])
			KEY_C:
				if from_menu and scene == "drive":
					compare_requested.emit()
			KEY_P:
				_save_run()
			KEY_S:
				_toggle_sound()
			KEY_G:
				slowmo = not slowmo
				show_toast("Ralenti automatique activé" if slowmo else "Ralenti automatique désactivé")
			KEY_E:
				_provoke("crossing")
			KEY_F:
				_provoke("panic")
			KEY_V:
				_provoke("parked")
			KEY_O:
				_provoke("amber")
			KEY_N:
				if from_menu:
					again_requested.emit()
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
				if from_menu:
					menu_requested.emit()
				else:
					get_tree().quit()
	elif event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_LEFT or event.button_index == MOUSE_BUTTON_RIGHT:
			dragging = event.pressed
			if event.pressed and cam_mode != 4:
				_set_camera(2)
		elif event.button_index == MOUSE_BUTTON_WHEEL_UP:
			orbit_dist = max(orbit_dist * 0.9, 5.0)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			orbit_dist = min(orbit_dist * 1.1, 500.0)
	elif event is InputEventMouseMotion and dragging and cam_mode == 4:
		head.x = clampf(head.x - event.relative.x * 0.004, -2.6, 2.6)
		head.y = clampf(head.y - event.relative.y * 0.004, -0.6, 0.6)
	elif event is InputEventMouseMotion and dragging:
		orbit_yaw -= event.relative.x * 0.006
		orbit_pitch = clampf(orbit_pitch + event.relative.y * 0.006, 0.05, 1.5)


func _process(delta: float) -> void:
	if frames.is_empty():
		return
	if start_time > 0.0 and not start_applied:
		t = start_time                           # vidéo : démarrer à un instant donné
		start_applied = true
	if quit_at_end and ((finished and t >= end_time_s()) or (end_time > 0.0 and t >= end_time)):
		quit_wait += delta                       # vidéo : quitter 1,5 s après la fin
		if quit_wait > 1.5:
			get_tree().quit()
	if from_menu and scene == "drive" and marks_done < frames.size():
		_scan_marks()
	if playing:
		t += delta * speed * _slow_factor()
		if t >= end_time_s():
			t = end_time_s()
			if finished:                             # sinon : on attend la suite du calcul
				playing = false
				end_wait = 0.0
	elif loop and screenshot_path == "" and t >= end_time_s():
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
	if screenshot_path != "" and finished:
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
	var ez := 0.0
	var pitch := 0.0
	if region and not A.has("hw"):                   # sur un pont : hauteur et pente de la route
		var here := Vector2(ex, ey)
		var axle := Vector2.from_angle(yaw) * 1.35
		var zf := region.z_at(here + axle)
		var zr := region.z_at(here - axle)
		ez = (zf + zr) / 2.0
		pitch = atan2(zf - zr, 2.7)
	ego.position = WorldBuilder.v3(ex, ey, ez)
	ego.rotation = Vector3(0, yaw, pitch)
	CarFactory.steer(ego, lerpf(ea[3], eb[3], w))
	CarFactory.spin_wheels(ego, lerpf(ego_cum[i], ego_cum[j], w) / float(ego.get_meta("wheel_radius")))
	var k2 := mini(i + 3, frames.size() - 1)
	var v_next: float = frames[k2]["e"][4]
	var braking := (absf(v_next) < absf(float(ea[4])) - 0.12 and absf(float(ea[4])) > 0.05) or absf(v) < 0.05
	CarFactory.set_lights(ego, braking, v < -0.05)

	view = "parking" if _parking_at(i) else "drive"
	turn_side = 0
	if scene == "drive":
		var turn := _turn_ahead(i)
		if view == "parking" or (not goal_w.is_empty() and route_cum[route_cum.size() - 1] - ego_s[i] < 35.0):
			turn = 1                                 # la voiture va se garer à droite
		turn_side = turn
		CarFactory.set_indicator(ego, turn, fmod(t, 0.7) < 0.38)
		_apply_traffic(A, B, w, delta)
		_apply_hazard(A, B, w, delta)
		if A.has("pax"):
			_apply_client(A, B, w, delta)
		var states: Array = A["l"]
		for id in lights:
			if id < states.size() and int(states[id]) >= 0:
				Props.set_light_state(lights[id], int(states[id]))
		if minimap:
			minimap.update_state(ex, ey, yaw, A["c"], A["p"], A["l"])
	if route_mesh:
		route_mesh.visible = show_route and view == "drive"
	perception.visible = show_perception
	perception.position.y = ez
	if show_perception:
		perception.update(A, ex, ey, yaw, v, i, view)
	_update_cockpit(A, ex, ey, yaw, v, lerpf(ea[3], eb[3], w))
	if sound_on and not backdrop:
		if audio == null:
			audio = CarAudio.new()
			add_child(audio)
		var i0 := maxi(i - 2, 0)
		var decel := (absf(float(frames[i0]["e"][4])) - absf(float(eb[4]))) / maxf((j - i0) * dt, dt)
		audio.update(v, decel, cam_mode == 4, rain != null, turn_side != 0 and fmod(t, 0.7) < 0.38, playing, speed, delta)
	elif audio:
		audio.silence()
	_update_camera(ego.position, yaw, v, delta, snap, i)
	if rain:
		rain.follow(camera)
	_update_hud(A, i, v)


## Vue conducteur : l'habitacle remplace la carrosserie, compteur, volant et écrans suivent la simulation.
func _update_cockpit(fr: Dictionary, ex: float, ey: float, yaw: float, v: float, steer: float) -> void:
	var inside := cam_mode == 4
	if inside and cockpit == null:
		cockpit = Cockpit.new()
		cockpit.setup(self, EGO_COLOR)
		ego.add_child(cockpit)
	if cockpit == null:
		return
	if cockpit.visible != inside or ego.get_child(0).visible == inside:
		cockpit.visible = inside
		(ego.get_child(0) as Node3D).visible = not inside        # carrosserie extérieure
		hud.set_cockpit(inside)
		if minimap_panel and not backdrop:
			show_map = not inside                                # le plan est sur l'écran central (touche M : les deux)
	if inside:
		cockpit.update({"speed": absf(v) * 3.6, "limit": roundi(float(fr["e"][5]) * 3.6), "reverse": v < -0.05,
				"stopped": absf(v) < 0.05, "turn": turn_side, "blink": fmod(t, 0.7) < 0.38, "steer": steer,
				"parking": view == "parking", "frame": fr, "pose": [ex, ey, yaw], "rain": rain != null, "time": t})


## Virage à venir sur l'itinéraire (clignotant) : -1 gauche, +1 droite, 0 tout droit.
## On compare le cap de l'itinéraire 4 m et 30 m devant la voiture.
func _turn_ahead(i: int) -> int:
	if frames[i].has("hw"):                          # changement de voie en cours
		return -int(frames[i]["hw"]["blink"])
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


## Point de l'itinéraire à l'abscisse s.
func route_point(s: float) -> Vector2:
	var k := clampi(route_cum.bsearch(s), 1, route_pts.size() - 1)
	var u := clampf((s - route_cum[k - 1]) / maxf(route_cum[k] - route_cum[k - 1], 1e-4), 0.0, 1.0)
	return (route_pts[k - 1] as Vector2).lerp(route_pts[k], u)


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
			var size_kind := int(c[5]) if c.size() > 5 else -1       # autoroute : 0 camion, 1 lente, 2 voiture, 3 rapide
			if size_kind == 0:
				cars[id] = TruckFactory.make(id)
			else:
				var model := CarFactory.UTILITAIRE if size_kind == 1 else (CarFactory.BERLINE if size_kind == 3 else -1)
				cars[id] = CarFactory.make_car(CAR_COLORS[h % CAR_COLORS.size()], model, id + 3, true)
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
		car.position = WorldBuilder.v3(x, y, region.z_at(Vector2(x, y)) if region and c.size() <= 5 else 0.0)
		car.rotation.y = hd
		if playing:
			car_dist[id] += vv * delta * speed
		CarFactory.spin_wheels(car, car_dist[id] / float(car.get_meta("wheel_radius")))
		if c.size() > 7:                                             # autoroute : clignotant et feux stop donnés par la simulation
			braking = float(c[7]) < -0.8
			CarFactory.set_indicator(car, -int(c[6]), fmod(t + id * 0.13, 0.75) < 0.4)
		CarFactory.set_lights(car, braking, false)
	if highway:
		var mine := -1                                               # sens dont la circulation est simulée en ce moment
		if A.has("hw"):
			mine = int(A["hw"].get("dir", 0))
		elif A.has("over"):
			mine = int(A["over"])
		highway.update(t, Vector2(A["e"][0], A["e"][1]), mine)
	for id in cars:
		if not seen.has(id):
			cars[id].visible = false

	seen = {}
	var pb := {}
	for p in B["p"]:
		pb[int(p[0])] = p
	for p in B.get("w", []):
		pb[int(p[0])] = p
	for p in A["p"] + A.get("w", []):
		var id := int(p[0])
		seen[id] = true
		if not peds.has(id):
			peds[id] = PedFactory.make_ped(id)
			if rain:
				_give_umbrella(peds[id], id)
			add_child(peds[id])
			ped_phase[id] = float(id) * 1.3
		var x: float = p[1]
		var y: float = p[2]
		if pb.has(id) and Vector2(pb[id][1] - x, pb[id][2] - y).length() < 3.0:
			x = lerpf(x, pb[id][1], w)
			y = lerpf(y, pb[id][2], w)
		var walking := int(p[4]) == 1
		peds[id].visible = true
		peds[id].position = WorldBuilder.v3(x, y, _ped_height(id, x, y))
		peds[id].rotation.y = float(p[3])
		if walking and playing:
			ped_phase[id] += delta * speed * 7.0
		# au loin, une image sur quatre suffit (foule très dense)
		var far: bool = camera != null and camera.position.distance_squared_to(peds[id].position) > 1600.0
		if not far or (Engine.get_process_frames() + id) % 4 == 0:
			PedFactory.animate_ped(peds[id], ped_phase[id], walking, t)
	for id in peds:
		if not seen.has(id):
			peds[id].visible = false
			ped_cw.erase(id)


## Imprévu : un enfant (kind 0) ou un animal (kind 1) traverse en courant.
func _apply_hazard(A: Dictionary, B: Dictionary, w: float, delta: float) -> void:
	if not A.has("hz"):
		if hazard:
			hazard.visible = false
		return
	var h: Array = A["hz"]
	var key := "%d-%d" % [int(h[0]), int(h[5])]
	if key != hazard_key:                                # nouvel imprévu : nouvelle silhouette
		if hazard:
			hazard.queue_free()
		hazard_key = key
		hazard_run = 0.0
		var n := int(h[5]) * 31 + int(data.get("options", {}).get("seed", 0))
		if int(h[0]) == 2:                               # voiture mal garée, feux de détresse
			hazard = CarFactory.make_car(CAR_COLORS[n % CAR_COLORS.size()], CarFactory.UTILITAIRE if n % 2 == 0 else CarFactory.BERLINE, n, true)
		elif int(h[0]) == 0:
			hazard = PedFactory.make_ped(_child_id(n))
			if n % 5 < 2:                                # il court après son ballon
				hazard.add_child(_make_ball())
		else:
			hazard = AnimalFactory.make_animal(n % 3, n)
		add_child(hazard)
	var x: float = h[1]
	var y: float = h[2]
	if B.has("hz") and int(B["hz"][5]) == int(h[5]):
		x = lerpf(x, B["hz"][1], w)
		y = lerpf(y, B["hz"][2], w)
	hazard.visible = true
	hazard.position = WorldBuilder.v3(x, y, 0.02)
	hazard.rotation.y = float(h[3])
	var v: float = h[4]
	if playing:
		hazard_run += v * delta * speed
	if int(h[0]) == 2:
		for m in hazard.get_meta("ind_mats"):
			(m as StandardMaterial3D).emission_energy_multiplier = 7.0 if fmod(t, 0.8) < 0.4 else 0.0
	elif int(h[0]) == 0:
		PedFactory.animate_ped(hazard, hazard_run * 3.2, v > 0.1, t)
		var ball := hazard.get_node_or_null("Ballon") as Node3D
		if ball:
			ball.position = Vector3(1.5 + 0.25 * sin(hazard_run * 0.9), 0.12 + 0.10 * absf(sin(hazard_run * 2.2)), 0.12)
			ball.rotation.z = -hazard_run / 0.12
	else:
		AnimalFactory.animate(hazard, hazard_run * 1.6, v)


func _make_ball() -> Node3D:
	var b := Node3D.new()
	b.name = "Ballon"
	b.add_child(Props.sphere(0.12, Vector3.ZERO, Props.mat(Color(0.92, 0.92, 0.9), 0.5)))
	for a in [0.0, PI / 2]:
		var band := MeshInstance3D.new()
		var tm := TorusMesh.new()
		tm.inner_radius = 0.092
		tm.outer_radius = 0.124
		band.mesh = tm
		band.rotation = Vector3(a, 0, 0)
		band.material_override = Props.mat(Color(0.85, 0.12, 0.12), 0.5)
		b.add_child(band)
	return b


## Parapluie tenu au-dessus de la tête (deux passants adultes sur trois quand il pleut).
func _give_umbrella(ped: Node3D, id: int) -> void:
	var d := PedFactory._design(id)
	if d["kind"] == "child" or id % 3 == 0:
		return
	var h: float = d["H"]
	var u := Node3D.new()
	u.position = Vector3(0.10, 0, 0.12)
	var cone := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = 0.0
	cm.bottom_radius = 0.52
	cm.height = 0.20
	cm.radial_segments = 8
	cm.rings = 1
	cm.cap_bottom = false
	cone.mesh = cm
	cone.position.y = h + 0.24
	var mat := StandardMaterial3D.new()
	mat.albedo_color = [Color(0.10, 0.11, 0.13), Color(0.62, 0.10, 0.13), Color(0.12, 0.25, 0.45), Color(0.85, 0.68, 0.16), Color(0.16, 0.36, 0.28)][id % 5]
	mat.roughness = 0.75
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	cone.material_override = mat
	u.add_child(cone)
	u.add_child(Props.cylinder(0.008, 0.008, 1.05, Vector3(0, h + 0.34 - 0.52, 0), Props.mat(Color(0.2, 0.2, 0.21), 0.4, 0.6), 6))
	ped.add_child(u)


## Numéro de piéton dont l'apparence est celle d'un enfant.
func _child_id(n: int) -> int:
	var id := 5000 + n * 40
	while PedFactory._design(id)["kind"] != "child":
		id += 1
	return id


func _hazard_name(h: Array) -> String:
	if int(h[0]) == 2:
		return tr("Voiture mal garée")
	if int(h[0]) == 0:
		return tr("Enfant")
	return tr((AnimalFactory.NAMES[(int(h[5]) * 31 + int(data.get("options", {}).get("seed", 0))) % 3] as String).capitalize())


## Hauteur du sol sous un piéton : trottoir (ville) ou chaussée.
func _ped_height(id: int, x: float, y: float) -> float:
	if region:
		if id >= 1000:
			return WorldBuilder.CURB_H
		return region.z_at(Vector2(x, y)) + 0.02
	if data["map"]["kind"] != "city":
		return 0.02
	if id >= 1000:                                   # passant : toujours sur un trottoir
		return WorldBuilder.CURB_H
	var p := Vector2(x, y)
	if not ped_cw.has(id):
		var best := 1e18
		for cw in data["map"]["crosswalks"]:
			var d := p.distance_squared_to(Vector2(cw[0], cw[1]))
			if d < best:
				best = d
				ped_cw[id] = cw
	if not ped_cw.has(id):
		return 0.02
	var c: Array = ped_cw[id]
	var lat := absf((p - Vector2(c[0], c[1])).dot(Vector2(-sin(float(c[2])), cos(float(c[2])))))
	return lerpf(0.02, WorldBuilder.CURB_H, clampf((lat - 3.8) / 0.4, 0.0, 1.0))


# ---------------------------------------------------------------------------------------------
# caméras

func _update_camera(target: Vector3, yaw: float, v: float, delta: float, snap: bool, i: int) -> void:
	var desired: Vector3
	var look: Vector3
	var fov := 60.0
	var k := 1.0 if snap else 1.0 - exp(-5.0 * delta)
	if snap:
		cam_yaw = yaw
	var yaw_rate := 3.0 if view == "drive" else 2.0
	cam_yaw = _lerp_angle(cam_yaw, yaw, 1.0 if snap else 1.0 - exp(-yaw_rate * delta))
	var fwd := Vector3(cos(cam_yaw), 0, -sin(cam_yaw))
	if not backdrop:                                         # petite fenêtre : la voiture se décale pour rester visible à côté du réseau
		var room := get_viewport().get_visible_rect().size.x
		camera.h_offset = lerpf(camera.h_offset, 2.2 if show_brain and cam_mode == 0 and room < 1400.0 else 0.0, k)
	match cam_mode:
		0:
			if view == "parking":
				var back := -fwd if v >= -0.05 else fwd
				desired = target + back * 8.5 + Vector3(0, 4.2, 0)
				look = target + Vector3(0, 0.8, 0)
			else:
				desired = target - fwd * 10.5 + Vector3(0, 3.9, 0)
				for id in cars:                                  # une voiture suit de près : passer au-dessus
					if cars[id].visible and Vector2(cars[id].position.x - desired.x, cars[id].position.z - desired.z).length() < 5.0:
						desired += Vector3(0, 1.9, 0)
						break
				look = target + fwd * 7.0 + Vector3(0, 1.1, 0)
				var shot := Boarding.shot(frames[i].get("pax", []))
				if shot > 0:                                     # le passager monte, descend, paie, salue
					var right := Vector3(-fwd.z, 0, fwd.x)
					var from: Array = [[4.6, 2.9, 2.15], [4.6, 2.9, 2.15], [-1.75, 2.35, 1.75], [6.6, 1.3, 2.15]][shot - 1]      # derrière, à droite, haut
					var at: Array = [[0.5, 1.1, 0.8], [0.5, 1.1, 0.8], [0.36, 1.14, 1.16], [0.4, 1.9, 0.8]][shot - 1]
					desired = target - fwd * from[0] + right * from[1] + Vector3(0, from[2], 0)
					look = target - fwd * at[0] + right * at[1] + Vector3(0, at[2], 0)
					fov = 33.0 if shot == 3 else 52.0
					k = 1.0 if snap or (shot != last_shot and shot >= 3) else 1.0 - exp(-2.2 * delta)      # changement de plan franc
				last_shot = shot
		1:
			var h := 70.0 if view == "drive" else 26.0
			var c := target if view == "drive" else orbit_center.lerp(target, 0.4)
			desired = c + Vector3(0, h, 0) - fwd * 0.01
			look = c
			fov = 55.0
		2:
			var c := target if view == "drive" else orbit_center
			if has_fixed_target:
				c = fixed_target
			desired = c + Vector3(cos(orbit_yaw) * cos(orbit_pitch), sin(orbit_pitch),
					sin(orbit_yaw) * cos(orbit_pitch)) * orbit_dist
			look = c + Vector3(0, 0.8, 0)
			fov = 50.0
		4:
			# assis à la place du conducteur ; glisser la souris pour regarder autour, relâcher pour revenir
			if not dragging:
				head = head.lerp(head_rest, 1.0 - exp(-4.0 * delta))
			desired = target + Basis(Vector3.UP, yaw) * Cockpit.EYE
			look = desired + Basis(Vector3.UP, yaw + head.x) * (Basis(Vector3(0, 0, 1), head.y - 0.13) * Vector3.RIGHT)
			fov = 62.0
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
	return cine_pos.distance_to(target) > (60.0 if view == "drive" else 30.0)


## Plan fixe au bord de la route : on vise l'endroit où sera la voiture dans ~2-3 s, décalé sur le
## côté, en évitant l'intérieur des bâtiments ; le plan change au bout de quelques secondes.
func _pick_cine_shot(i: int) -> void:
	cine_k += 1
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(cine_k * 7919 + int(t * 10.0))
	if view == "parking":
		var gc := WorldBuilder.v3(goal_w[0], goal_w[1], 0)
		var ang := rng.randf() * TAU
		if scene == "drive":                             # côté chaussée : derrière les places, il y a des murs
			ang = float(parking["origin"][2]) + rng.randf_range(0.35, 2.8)
			cine_pos = gc + Vector3(cos(ang), 0, -sin(ang)) * rng.randf_range(9.0, 14.0) + Vector3(0, rng.randf_range(1.6, 6.0), 0)
			cine_until = t + 5.5
			return
		var r := rng.randf_range(9.0, 15.0)
		cine_pos = gc + Vector3(cos(ang) * r, rng.randf_range(1.4, 6.0), sin(ang) * r)
		cine_until = t + 4.5
		return
	var lead := rng.randf_range(2.0, 3.5)
	var a := i + int(lead / dt)
	var e: Array = frames[mini(a, frames.size() - 1)]["e"]
	var p := Vector2(e[0], e[1])
	var hd: float = e[2]
	if a >= frames.size() and not finished:                      # en direct : on prolonge le long de l'itinéraire
		var s: float = ego_s[i] + float(frames[i]["e"][4]) * lead
		p = route_point(s)
		hd = _route_heading(s)
	var fw := Vector2(cos(hd), sin(hd))
	var lf := Vector2(-fw.y, fw.x)
	var crowded := cars.size() > 12                              # file d'en face : filmer du trottoir de droite, plus haut
	for attempt in 24:
		var side := -1.0 if rng.randf() < (0.9 if crowded else 0.6) else 1.0      # plutôt côté droit (trottoir)
		var lat := rng.randf_range(6.5, 11.0)
		if frames[i].has("hw"):                                # depuis le bas-côté, derrière la glissière
			side = -1.0
			lat += 3.5 * maxf(float(frames[i]["hw"]["lane"]), 0.0) + 1.0
		var lon := rng.randf_range(-4.0, 10.0)
		var hgt := rng.randf_range(2.6, 5.0) if crowded else rng.randf_range(1.2, 3.2)
		if rng.randf() < 0.2:
			hgt = rng.randf_range(8.0, 16.0)                     # plan en hauteur
			lat += 6.0
		var q := p + lf * lat * side + fw * lon
		if (_inside_building(q, 1.5) or _hidden(q, p)) and attempt < 23:
			continue
		cine_pos = WorldBuilder.v3(q.x, q.y, hgt)
		break
	cine_until = t + rng.randf_range(5.0, 7.5)


## Vrai si un bâtiment cache le point p à une caméra placée en q.
func _hidden(q: Vector2, p: Vector2) -> bool:
	for k in range(1, 12):
		if _inside_building(q.lerp(p, k / 12.0), 0.3):
			return true
	return false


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
	var total := end_time_s()
	if finished or ego_s.is_empty() or route_cum.is_empty():
		hud.set_span(total)
		hud.set_progress(t / maxf(total, 0.001))
	else:                                                        # en direct : durée totale estimée d'après la distance
		var done := clampf(ego_s[ego_s.size() - 1] / route_cum[route_cum.size() - 1], 0.02, 1.0)
		var guess := maxf(total / done, total + 1.0)
		guess = lerpf(hud.span, guess, 0.02) if hud.span > total else guess
		hud.set_span(guess)
		hud.set_progress(t / guess)
	var pol := _policy_name()
	var last := finished and i >= frames.size() - 1
	var clock := "t = %4.1f s / %4.1f s" % [t, total] if finished else tr("t = %4.1f s   en direct") % t
	if speed != 1.0 or not from_menu:
		clock += "   ×" + _speed_txt()
	if data.has("options"):
		clock = tr("n° %d   ") % int(data["options"]["seed"]) + clock
	if show_perception:
		hud.set_decision(fr, v, view)
	if has_eyes and show_eyes:
		hud.eyes_box.visible = view == "drive"               # au stationnement, c'est l'autre modèle, au lidar
		for j in range(i, maxi(i - 6, -1), -1):
			if frames[j].has("cam"):
				hud.eyes.show_picture(frames[j]["cam"])
				break
	if big_map and big_map.visible:
		big_map.follow(Vector2(e[0], -float(e[1])), float(e[2]), minimap.route_from, fr["c"], int(fr["go"][0]), tr("Taxi  ·  %s") % _ride_txt(fr))
	if minimap_panel:                                        # petite fenêtre : la carte laisse la place au réseau
		minimap_panel.visible = show_map and not (show_brain and get_viewport().get_visible_rect().size.y < 780.0)
	if show_brain:
		var br := _brain_at(i) if view == "drive" else {}
		var elsewhere := view == "parking" or fr.has("hw")
		hud.brain.other = "Le réseau de stationnement conduit : c'est un autre cerveau." if view == "parking" else "Le réseau de l'autoroute conduit : c'est un autre cerveau."
		hud.brain.show_state(br, fr["a"], silenced if from_menu and not preset.get("finished", true) else br.get("off", []), elsewhere)
	hud.set_parking_mode(view == "parking")
	if view == "parking":
		var kind: String = parking.get("kind_name", data.get("scenario", ""))
		hud.set_title(tr(KIND_FR.get(kind, "Stationnement")) + "  ·  " + pol,
				clock + tr("   manœuvres %d   récompense %5.1f") % [int(fr.get("g", 0)), float(fr["r"])])
		hud.speed_lbl.text = "%.1f" % absf(v * 3.6)
		hud.set_gear(v < -0.05, absf(v) < 0.05)
		var g: Array = goal_w
		var dx := float(g[0]) - float(e[0])
		var dy := float(g[1]) - float(e[1])
		var dyaw := absf(wrapf(float(e[2]) - float(g[2]), -PI, PI))
		if kind == "bataille":
			dyaw = minf(dyaw, PI - dyaw)
		var d := sqrt(dx * dx + dy * dy)
		var ok := d < 0.5 and dyaw < 0.1
		hud.set_event(tr("Place : %.2f m · %d°") % [d, roundi(rad_to_deg(dyaw))],
				Color(0.3, 1.0, 0.45) if ok else Color(1.0, 0.82, 0.2),
				"attend que la voie soit libre" if int(fr.get("ph", 0)) == 1 else
				("marche arrière" if v < -0.05 else ("arrêt" if absf(v) < 0.05 else "marche avant")))
	else:
		var head: String = tr("Taxi  ·  %s") % _ride_txt(fr) if fr.has("go") else (tr("%s  ·  scénario « %s »") % [pol, data.get("scenario", "")] if not from_menu else tr("Conduite  ·  %s") % pol)
		if fr.has("go"):
			clock += "   " + tr("autoroute" if fr.has("hw") else "route")
		hud.set_title(head,
				clock + tr("   récompense %6.1f") % float(fr["r"]) + (tr("   imprévus %d/%d") % [int(fr["av"][0]), int(fr["av"][1])] if fr.has("av") and int(fr["av"][1]) > 0 else "")
				+ (tr("   dépassés %d") % int(fr["hw"]["passed"]) if fr.has("hw") else ""))
		var lim := roundi(float(e[5]) * 3.6)
		hud.set_speed(v * 3.6, lim, v * 3.6 > lim + 3.0)
		_hud_event(fr, i)
	for m in trace_mats:
		(m as ShaderMaterial).set_shader_parameter("now", t)
	if spot_mat:
		spot_mat.set_shader_parameter("done", 1.0 if (last and data["reason"] == "parked") else 0.0)
	var av: Array = fr.get("av", [0, 0])
	if int(av[0]) > hazard_avoided and playing:
		show_toast("Évité !")
	hazard_avoided = int(av[0])
	hud.center_on(hud.banner_panel)
	if last:
		var reason: String = data["reason"]
		var what: String = REASONS_FR.get(reason, reason)
		if reason == "hazard_hit" and fr.has("hz"):
			what = tr("%s percuté") % _hazard_name(fr["hz"])
		hud.set_banner(what, reason in ["goal", "parked", "arrived"])
		var hint := tr("R : revoir   ·   N : nouvelle course   ·   Échap : menu") if from_menu else ""
		if from_menu and not marked_off.is_empty():
			hint = tr("Zone éteinte : %s\nC : la même course, cerveau intact   ·   ") % _zone_names(marked_off) + hint
		hud.set_banner_hint(hint)
		if from_menu and scene == "drive" and report == null:
			report = Report.new()
			hud.add_child(report)
			report.fill(frames, dt, data["map"]["kind"] == "city", what, reason in ["goal", "parked", "arrived"])
		if report:
			report.visible = true
			hud.center_on(report)
		hud.show_events(false)
	else:
		if report:
			report.visible = false
		hud.show_events(not finished and view == "drive")
		hud.set_banner(toast if t < toast_until and t > toast_until - 2.1 * maxf(speed, 1.0) else "", toast_good)
		hud.set_banner_hint("")


## Le passager du taxi : il attend sur le trottoir, monte par la portière arrière droite, puis descend à l'arrivée.
func _apply_client(A: Dictionary, B: Dictionary, w: float, delta: float) -> void:
	var p: Array = (A["pax"] as Array).duplicate()
	var q: Array = B["pax"]
	if p.size() < 6:                                     # course enregistrée avant l'animation
		return
	if client == null:
		client = Boarding.new()
		client.setup(self, int(data["options"]["seed"]))
		client.fare = _fare()
		CarFactory.fit_rear_door(ego)
	if int(p[3]) == int(q[3]):
		p[4] = lerpf(p[4], q[4], w)
	var home := WorldBuilder.v2(Vector2(p[0], p[1]))
	var near := Vector2(home.x - ego.position.x, home.z - ego.position.z).length()
	var town: bool = data["ride"].get("curb", [true, true])[1 if int(p[3]) == Boarding.LEAVE else 0]
	var edge := float(data["map"]["road_half_width"]) - float(data["map"]["lane_width"]) / 2.0
	client.update(ego, ego.rotation.y, p, delta * speed if playing else 0.0, t, near, edge, WorldBuilder.CURB_H if town else 0.02)
	if int(A["go"][0]) in [1, 3]:
		CarFactory.set_hazards(ego, fmod(t, 0.8) < 0.42)


## « dossier/fichier » du checkpoint (ex. bc_ppo/best.pt), ou le nom de la référence (expert…).
func _policy_name() -> String:
	var p := str(data.get("park_policy", data.get("policy", "")) if view == "parking" else data.get("policy", ""))
	var parts := p.replace("\\", "/").split("/", false)
	if parts.size() >= 2:
		return parts[parts.size() - 2] + "/" + parts[parts.size() - 1]
	return p


func _speed_txt() -> String:
	return ("%d" % int(speed)) if speed >= 1.0 else ("1/%d" % int(1.0 / speed))


## Taxi : montée, descente, et l'arrêt qui approche. Vrai si le message a été affiché.
func _hud_ride(fr: Dictionary, _i: int) -> bool:
	var stage := int(fr["go"][0])
	var pink := Color(0.95, 0.45, 0.85)
	if stage == 1:
		hud.set_event("Le passager monte", pink, "portière arrière droite")
		return true
	if stage == 3:
		var pay := client.paid if client else -1.0
		if pay >= Boarding.ACCEPTED:
			hud.set_event(tr("Paiement accepté  ·  %s") % _fare(), Color(0.3, 0.95, 0.5), "merci, bonne journée !")
		elif pay >= 0.0:
			hud.set_event(tr("Paiement par carte  ·  %s") % _fare(), pink, "présentez votre carte")
		else:
			var gone := Boarding.shot(fr["pax"]) >= 3
			hud.set_event("Le passager s'en va" if gone else "Le passager descend", pink, "bonne journée !" if gone else "portière arrière droite")
		return true
	var left: float = float(fr["go"][1]) - (float(data["ride"]["length"]) - float(data["ride"]["first"]) if stage == 0 else 0.0)
	if left < 90.0:
		hud.set_event(tr("Passager  ·  %d m" if stage == 0 else "Destination  ·  %d m") % roundi(maxf(left, 0.0)), pink, "arrêt demandé")
		return true
	return false


func _fare() -> String:
	var sum := "%.2f" % float(data["ride"].get("fare", 9.90))
	return "€" + sum if Lang.current() == "en" else sum.replace(".", ",") + " €"


func _ride_txt(fr: Dictionary) -> String:
	var stage := int(fr["go"][0])
	var left: float = float(fr["go"][1]) - (float(data["ride"]["length"]) - float(data["ride"]["first"]) if stage == 0 else 0.0)
	return tr("passager dans %.1f km" if stage == 0 else "arrivée dans %.1f km") % (maxf(left, 0.0) / 1000.0) if stage in [0, 2] else tr("à l'arrêt")


## Autoroute : la sortie, ce qui gêne devant, et la fenêtre pour doubler ou se rabattre.
func _hud_highway(hw: Dictionary) -> void:
	var out: float = hw["exit"]
	if float(hw["entry"]) > 0.0 and int(hw["lane"]) < 0:
		var w: Array = hw.get("left", [0, 0, 99, 1])
		hud.set_event(tr("Voie d'insertion  ·  encore %d m") % roundi(hw["entry"]), Color(0.3, 0.6, 1.0), _window_txt(w, "s'insérer"))
		return
	if out < 0.0:
		hud.set_event("Voie de sortie", Color(0.3, 0.6, 1.0), "90 km/h, puis la bretelle")
		return
	if out < 700.0:
		hud.set_event(tr("Sortie  ·  %d m") % roundi(out), Color(0.3, 0.6, 1.0), "rejoindre la voie de droite" if int(hw["lane"]) > 0 else "rester à droite")
		return
	if hw.has("front") and float(hw["front"][0]) < 130.0:
		var f: Array = hw["front"]
		var who: String = ["Camion devant  ·  %d m  ·  %d km/h", "Utilitaire devant  ·  %d m  ·  %d km/h", "Voiture devant  ·  %d m  ·  %d km/h", "Voiture devant  ·  %d m  ·  %d km/h"][int(f[2])]
		hud.set_event(tr(who) % [roundi(maxf(f[0], 0.0)), int(f[1])], Color(0.45, 0.7, 1.0),
				_window_txt(hw["left"], "doubler") if hw.has("left") else "voie de gauche : pas d'autre voie pour doubler")
		return
	if hw.has("right"):
		hud.set_event("Voie de gauche", Color(0.95, 0.95, 0.95), _window_txt(hw["right"], "se rabattre"))
		return
	hud.set_event("Voie libre", Color(0.3, 0.95, 0.5), tr("sortie dans %.1f km") % (out / 1000.0))


func _window_txt(w: Array, what: String) -> String:
	if int(w[3]) == 1:
		return tr("fenêtre bonne pour %s") % tr(what)
	if float(w[0]) < 1.0 or float(w[1]) < 1.0:                           # ni devant ni derrière : à notre hauteur
		return "une voiture est à notre hauteur"
	if float(w[2]) < 12.0:
		return tr("quelqu'un arrive derrière dans %.1f s") % float(w[2])
	return tr("pas la place pour %s") % tr(what)


func _hud_event(fr: Dictionary, i: int) -> void:
	if fr.has("go") and _hud_ride(fr, i):
		return
	if fr.has("hw"):
		_hud_highway(fr["hw"])
		return
	var v_now := absf(float(fr["e"][4]))
	var s: float = ego_s[i] if i < ego_s.size() else 0.0
	var found: Array = []
	for ev in events:
		var d: float = ev["s"] - s
		if d > -1.0 and d < 250.0:
			found.append([ev, d])
		if found.size() >= 2:
			break
	var cross: Array = fr.get("see", {}).get("cross", [])
	if not cross.is_empty() and v_now < 6.0 and not fr.has("hz"):
		var hidden := cross.filter(func(c): return int(c[2]) == 0).size()
		hud.set_event(tr("Route prioritaire  ·  %d voitures" if cross.size() > 1 else "Route prioritaire  ·  %d voiture") % cross.size(), Color(1.0, 0.55, 0.15),
				tr("%d cachées par un bâtiment" if hidden > 1 else "%d cachée par un bâtiment") % hidden if hidden else ("attend un intervalle suffisant" if v_now < 1.0 else "regarde si la voie est libre"))
		return
	if fr.has("hz"):
		var hd := Vector2(float(fr["hz"][1]) - float(fr["e"][0]), float(fr["hz"][2]) - float(fr["e"][1])).length() - 2.3
		if int(fr["hz"][0]) == 2 and hd < 60.0:
			hud.set_event(tr("Voiture mal garée  ·  %d m") % roundi(maxf(hd - 2.3, 0.0)), Color(1.0, 0.25, 0.7), "se décaler pour passer")
			return
		elif int(fr["hz"][0]) != 2:
			hud.set_event(tr("%s sur la route !  ·  %d m") % [_hazard_name(fr["hz"]), roundi(maxf(hd, 0.0))], Color(1.0, 0.25, 0.7), "freinage d'urgence ou évitement")
			return
	if not goal_w.is_empty():                            # places de stationnement au bout de l'itinéraire
		var dp := route_cum[route_cum.size() - 1] - s
		if dp < 60.0 and (found.is_empty() or float(found[0][1]) > dp):
			hud.set_event(tr("Places à droite  ·  %d m") % roundi(maxf(dp, 0.0)), Color(0.3, 0.55, 1.0), "arrêt demandé, puis stationnement")
			return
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
				line = tr(LIGHT_FR[clampi(st, 0, 2)] if st >= 0 else "Feu   ·  %d m") % roundi(d)
				if k == 0:
					col = LIGHT_COL[clampi(st, 0, 2)] if st >= 0 else Color(0.6, 0.6, 0.6)
			"yield":
				line = tr("Cédez le passage  ·  %d m") % roundi(d)
				if k == 0:
					col = Color(0.95, 0.6, 0.2)
			"turn":
				line = tr("À gauche : laisser passer en face  ·  %d m") % roundi(d)
				if k == 0:
					col = Color(0.95, 0.6, 0.2)
			"stop":
				line = tr("Stop  ·  %d m") % roundi(d)
				if k == 0:
					col = Color(0.85, 0.1, 0.1)
			_:
				line = tr("Passage piéton  ·  %d m") % roundi(d)
				if k == 0:
					col = Color(0.95, 0.95, 0.95)
		txt.append(line)
	hud.set_event(txt[0], col, (tr("ensuite : %s") % txt[1]) if txt.size() > 1 else "")
