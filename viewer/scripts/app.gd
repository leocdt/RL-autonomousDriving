extends Node
## Point d'entrée. Sans argument : menu de lancement, puis conduite calculée à la demande par la
## simulation Python. Avec --episode=... : rejeu d'un fichier, comme avant.
##
## --lancer=mode,decor,circulation,foule,manoeuvre,numero[,imprevus] lance une course sans passer par le menu :
##   godot --path viewer -- --lancer=enchaine,city,1,1,creneau,12        (0 à 2 pour circulation et foule)
## --lang=fr ou --lang=en impose la langue (sinon : la dernière choisie dans le menu).
## --menu-screenshot=img.png enregistre une image du menu puis quitte.

const Lang = preload("res://scripts/lang.gd")
const Launcher = preload("res://scripts/launcher.gd")
const SimLink = preload("res://scripts/sim_link.gd")
const RideMap = preload("res://scripts/ride_map.gd")
const BACKDROP := "res://data/rl_demo_city.json"

var link: SimLink
var launcher: Launcher
var viewer: Node3D
var opts: Dictionary = {}
var run_id := 0
var pending := false                     # course demandée, premières images pas encore reçues
var shot := ""
var unpaced := false                     # calcul au plus vite, sans attendre l'affichage (captures, tests)
var clock_wait := 0.0
var silenced: Array = []                 # zones du réseau éteintes, gardées d'une course à la suivante
var demo := false                        # démonstration : les scénarios s'enchaînent
var demo_wait := 0.0
var demo_count := 0
var chooser: RideMap                     # carte ouverte pour commander le taxi
var parked_at := Vector2.INF             # où le taxi a fini sa dernière course


func _ready() -> void:
	Lang.start()
	var direct := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--episode="):
			add_child(_viewer({}))
			return
		if a.begins_with("--lancer="):
			direct = a.substr(9)
		elif a.begins_with("--menu-screenshot="):
			shot = a.substr(18)
		elif a.begins_with("--size="):
			var wh := a.substr(7).split("x")
			get_window().size = Vector2i(int(wh[0]), int(wh[1]))
	get_window().title = "autodrive"
	if not "--size=" in " ".join(OS.get_cmdline_user_args()):        # fenêtre confortable si l'écran le permet
		var room := DisplayServer.screen_get_usable_rect(get_window().current_screen)
		var want := Vector2i(mini(1600, int(room.size.x * 0.92)), mini(920, int(room.size.y * 0.92)))
		if want.x > 1280 and want.y > 720:
			get_window().size = want
			get_window().position = room.position + (room.size - want) / 2
	link = SimLink.new()
	link.ready_to_run.connect(_on_ready)
	link.message.connect(_on_message)
	link.failed.connect(_on_failed)
	add_child(link)
	launcher = Launcher.new()
	launcher.launch.connect(func(o: Dictionary):
		demo = false
		silenced = o.get("silenced", [])
		if o["mode"] == "taxi":
			parked_at = Vector2.INF
			_open_map(o)
		else:
			_run(o))
	launcher.demo_requested.connect(_start_demo)
	launcher.replay_requested.connect(_replay)
	add_child(launcher)
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--screenshot=") or a.begins_with("--bench="):
			unpaced = true
	if direct != "":
		launcher.visible = false
		_run(_parse(direct))
	else:
		_show_backdrop()
		launcher.set_status("Chargement du modèle…")
	link.start()
	if shot != "":
		await get_tree().create_timer(4.0).timeout
		get_viewport().get_texture().get_image().save_png(shot)
		get_tree().quit()


func _parse(txt: String) -> Dictionary:
	var o := launcher.options()
	var keys := ["mode", "kind", "traffic", "crowd", "maneuver", "seed", "surprises"]
	var parts := txt.split(",")
	for k in mini(parts.size(), keys.size()):
		o[keys[k]] = int(parts[k]) if keys[k] in ["traffic", "crowd", "seed", "surprises"] else parts[k]
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--hour="):
			o["hour"] = float(a.substr(7))
		elif a.begins_with("--perception="):
			o["perception"] = a.substr(13) != "0"
		elif a.begins_with("--model="):
			o["model"] = a.substr(8)
		elif a.begins_with("--weather="):
			o["weather"] = a.substr(10)
		elif a.begins_with("--cam="):
			o["cam"] = int(a.substr(6))
		elif a.begins_with("--silence="):
			silenced = Array(a.substr(10).split(",", false))
		elif a.begins_with("--brain="):
			o["brain"] = a.substr(8) != "0"
	return o


func _viewer(preset: Dictionary) -> Node3D:
	var v: Node3D = (load("res://main.tscn") as PackedScene).instantiate()
	v.preset = preset
	return v


func _swap(v: Node3D) -> void:
	if viewer:
		viewer.queue_free()
		remove_child(viewer)
	viewer = v
	if v:
		add_child(v)
		move_child(v, 0)


## Un épisode enregistré tourne derrière le menu.
func _show_backdrop() -> void:
	if FileAccess.file_exists(BACKDROP):
		_swap(_viewer({"path": BACKDROP, "backdrop": true, "hour": 16.5}))
	else:
		_swap(null)


## Taxi : on choisit d'abord le passager et sa destination sur la carte de la région.
func _open_map(o: Dictionary) -> void:
	if not link.is_ready:
		launcher.set_status("Chargement du modèle…")
		return
	opts = o
	run_id += 1
	pending = false
	_close_map()
	chooser = RideMap.new()
	chooser.chosen.connect(func(client: Vector2, dest: Vector2):
		var r := opts.duplicate()
		r["client"] = [client.x, client.y]
		r["dest"] = [dest.x, dest.y]
		r["start"] = [parked_at.x, parked_at.y] if parked_at != Vector2.INF else null
		_run(r)
		chooser.title.text = "La voiture se prépare…"
		chooser.hint.text = "Itinéraire, circulation et décor de toute la région."
		chooser.go.visible = false
		chooser.redo.visible = false)
	chooser.cancelled.connect(func():
		_close_map()
		_back_to_menu())
	add_child(chooser)
	link.send({"cmd": "region", "id": run_id, "n": o.get("region", 1)})


func _close_map() -> void:
	if chooser:
		chooser.queue_free()
		chooser = null


func _run(o: Dictionary) -> void:
	opts = o
	run_id += 1
	pending = true
	launcher.set_status("Préparation du scénario…" if link.is_ready else "Chargement du modèle…", true)
	if link.is_ready:
		_send()


func _send() -> void:
	link.send({"cmd": "run", "id": run_id, "mode": opts["mode"], "kind": opts["kind"], "traffic": opts["traffic"],
			"crowd": opts["crowd"], "maneuver": opts["maneuver"], "surprises": opts["surprises"], "weather": opts["weather"], "hour": opts["hour"], "model": opts["model"], "seed": opts["seed"], "silenced": silenced, "unpaced": unpaced,
			"region": opts.get("region"), "start": opts.get("start"), "client": opts.get("client"), "dest": opts.get("dest")})


## Le calcul garde une seconde d'avance sur ce qui est affiché : on lui envoie l'heure dix fois par seconde.
func _process(delta: float) -> void:
	if demo and viewer and not viewer.backdrop and not pending and viewer.finished and not viewer.playing:
		demo_wait += delta
		if demo_wait > 6.0:
			_run(_demo_options())
	if unpaced or viewer == null or viewer.backdrop or viewer.finished:
		return
	clock_wait -= delta
	if clock_wait <= 0.0:
		clock_wait = 0.1
		link.send({"cmd": "clock", "t": viewer.t, "speed": viewer.speed})


func _start_demo() -> void:
	demo = true
	silenced = []
	demo_count = 0
	_run(_demo_options())


## Scénario suivant de la démonstration : on fait le tour des décors, météos, manœuvres et caméras.
func _demo_options() -> Dictionary:
	demo_wait = 0.0
	var k := demo_count
	demo_count += 1
	var o := launcher.options()
	o["mode"] = ["route", "enchaine", "route", "parking"][k % 4]
	o["kind"] = ["city", "city", "countryside"][k % 3]
	o["traffic"] = 1 + k % 2
	o["crowd"] = 1 + (k / 2) % 2
	o["surprises"] = 2 if o["mode"] == "route" else 1
	o["maneuver"] = ["creneau", "bataille", "epi"][(k / 2) % 3]
	o["hour"] = [15.0, 18.4, 22.0, 10.0][(k / 2) % 4]
	o["weather"] = ["clear", "clear", "rain", "clear", "fog"][k % 5]
	o["cam"] = 2 if o["mode"] == "parking" else [0, 4, 3][k % 3]
	o["model"] = "new"
	o["seed"] = null
	return o


## Revoit une course enregistrée.
func _replay(file: String) -> void:
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(file))
	if not d is Dictionary or not d.has("frames"):
		launcher.set_status("Course illisible.")
		return
	demo = false
	run_id += 1
	pending = false
	opts = launcher.options()
	for key in d.get("options", {}):
		opts[key] = d["options"][key]
	for key in ["traffic", "crowd", "surprises"]:
		opts[key] = int(opts[key])
	_show({"data": d, "finished": true, "hour": float(d.get("hour", 15.0)), "cam": 2 if d.get("scene", "drive") == "parking" else 0,
			"perception": launcher.options()["perception"], "from_menu": true})


func _show(preset: Dictionary) -> void:
	var v := _viewer(preset)
	_swap(v)
	v.menu_requested.connect(_back_to_menu)
	v.again_requested.connect(_again)
	v.event_requested.connect(_provoke)
	v.silence_requested.connect(_silence)
	v.compare_requested.connect(_compare)
	v.hud.mark_camera(v.cam_mode)
	launcher.visible = false
	launcher.set_status("")


func _provoke(what: String) -> void:
	if not viewer.finished:
		link.send({"cmd": "event", "what": what})


func _silence(zones: Array) -> void:
	silenced = zones.duplicate()
	link.send({"cmd": "silence", "zones": silenced})


## Le même scénario, toutes zones rallumées.
func _compare() -> void:
	if pending or not viewer.data.has("options"):
		return
	silenced = []
	_keep_view()
	var o := opts.duplicate()
	o["seed"] = int(viewer.data["options"]["seed"])
	_run(o)


func _keep_view() -> void:
	opts["perception"] = viewer.show_perception
	opts["brain"] = viewer.show_brain
	opts["eyes"] = viewer.show_eyes


func _on_ready() -> void:
	if pending:
		_send()
	else:
		launcher.set_status("")


func _on_message(msg: Dictionary) -> void:
	if int(msg.get("id", 0)) != run_id and msg["type"] != "error":
		return                                               # reste d'une course abandonnée
	match msg["type"]:
		"region":
			if chooser:
				chooser.setup(msg["data"], parked_at)
		"start":
			pending = false
			_close_map()
			var cam: int = opts.get("cam", 2 if opts["mode"] == "parking" else 0)
			if viewer and not viewer.backdrop and not demo:
				cam = viewer.cam_mode                        # nouvelle course : garder la même caméra
			_show({"data": msg["data"], "finished": false, "hour": opts["hour"], "cam": cam,
					"perception": opts["perception"], "brain": opts.get("brain", false), "eyes": opts.get("eyes", true), "silenced": silenced, "from_menu": true})
		"frames":
			viewer.push_frames(msg["frames"])
		"notice":
			viewer.show_toast(tr(str(msg["text"])), "t'attend" in str(msg["text"]))
		"end":
			viewer.finish(msg["reason"], float(msg["return"]))
		"error":
			pending = false
			_close_map()
			_back_to_menu()
			launcher.set_status(tr("Erreur : %s") % _error_txt(str(msg["message"])))


## « Type : ce qui ne va pas : détail », chaque morceau connu étant traduit.
func _error_txt(message: String) -> String:
	return (": " if Lang.current() == "en" else " : ").join(Array(message.split(" : ")).map(func(part): return tr(part)))


## Même réglages, nouveau scénario tiré au hasard.
func _again() -> void:
	if pending:
		return
	_keep_view()
	var o := opts.duplicate()
	o["seed"] = null
	if o["mode"] == "taxi":                                  # course suivante : le taxi repart d'où il est
		var last: Array = viewer.frames[viewer.frames.size() - 1]["e"]
		parked_at = Vector2(last[0], last[1])
		_open_map(o)
		return
	_run(o)


func _back_to_menu() -> void:
	demo = false
	launcher.refresh_saved()
	run_id += 1                                              # ignore la suite de la course en cours
	pending = false
	link.send({"cmd": "stop"})
	launcher.visible = true
	launcher.set_status("")
	launcher.go.grab_focus()
	_show_backdrop()


func _on_failed(why: String) -> void:
	pending = false
	launcher.visible = true
	launcher.set_status(why, true)
	if viewer == null:
		_show_backdrop()
