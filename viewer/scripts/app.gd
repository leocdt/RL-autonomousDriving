extends Node
## Point d'entrée. Sans argument : menu de lancement, puis conduite calculée à la demande par la
## simulation Python. Avec --episode=... : rejeu d'un fichier, comme avant.
##
## --lancer=mode,decor,circulation,foule,manoeuvre,numero lance une course sans passer par le menu :
##   godot --path viewer -- --lancer=enchaine,city,1,1,creneau,12        (0 à 2 pour circulation et foule)
## --menu-screenshot=img.png enregistre une image du menu puis quitte.

const Launcher = preload("res://scripts/launcher.gd")
const SimLink = preload("res://scripts/sim_link.gd")
const BACKDROP := "res://data/rl_demo_city.json"

var link: SimLink
var launcher: Launcher
var viewer: Node3D
var opts: Dictionary = {}
var run_id := 0
var pending := false                     # course demandée, premières images pas encore reçues
var shot := ""


func _ready() -> void:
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
	link = SimLink.new()
	link.ready_to_run.connect(_on_ready)
	link.message.connect(_on_message)
	link.failed.connect(_on_failed)
	add_child(link)
	launcher = Launcher.new()
	launcher.launch.connect(_run)
	add_child(launcher)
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
	var keys := ["mode", "kind", "traffic", "crowd", "maneuver", "seed"]
	var parts := txt.split(",")
	for k in mini(parts.size(), keys.size()):
		o[keys[k]] = int(parts[k]) if keys[k] in ["traffic", "crowd", "seed"] else parts[k]
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--hour="):
			o["hour"] = float(a.substr(7))
		elif a.begins_with("--perception="):
			o["perception"] = a.substr(13) != "0"
		elif a.begins_with("--cam="):
			o["cam"] = int(a.substr(6))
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


func _run(o: Dictionary) -> void:
	opts = o
	run_id += 1
	pending = true
	launcher.set_status("Préparation du scénario…" if link.is_ready else "Chargement du modèle…", true)
	if link.is_ready:
		_send()


func _send() -> void:
	link.send({"cmd": "run", "id": run_id, "mode": opts["mode"], "kind": opts["kind"], "traffic": opts["traffic"],
			"crowd": opts["crowd"], "maneuver": opts["maneuver"], "seed": opts["seed"]})


func _on_ready() -> void:
	if pending:
		_send()
	else:
		launcher.set_status("")


func _on_message(msg: Dictionary) -> void:
	if int(msg.get("id", 0)) != run_id and msg["type"] != "error":
		return                                               # reste d'une course abandonnée
	match msg["type"]:
		"start":
			pending = false
			var cam: int = opts.get("cam", 2 if opts["mode"] == "parking" else 0)
			if viewer and not viewer.backdrop:
				cam = viewer.cam_mode                        # nouvelle course : garder la même caméra
			var v := _viewer({"data": msg["data"], "finished": false, "hour": opts["hour"], "cam": cam,
					"perception": opts["perception"], "from_menu": true})
			_swap(v)
			v.menu_requested.connect(_back_to_menu)
			v.again_requested.connect(_again)
			v.hud.mark_camera(v.cam_mode)
			launcher.visible = false
			launcher.set_status("")
		"frames":
			viewer.push_frames(msg["frames"])
		"end":
			viewer.finish(msg["reason"], float(msg["return"]))
		"error":
			pending = false
			_back_to_menu()
			launcher.set_status("Erreur : " + str(msg["message"]))


## Même réglages, nouveau scénario tiré au hasard.
func _again() -> void:
	if pending:
		return
	opts["perception"] = viewer.show_perception
	var o := opts.duplicate()
	o["seed"] = null
	_run(o)


func _back_to_menu() -> void:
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
