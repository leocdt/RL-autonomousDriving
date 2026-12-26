extends Node
## Test de bout en bout du launcher (menu, simulation Python, affichage) :
##   tools/godot --disable-vsync --path viewer res://tests/launcher_test.tscn [-- --direct]      (--direct : course en direct seulement ; --brain : réseau ouvert ; --models : modèles caméra et priorités)
## Joue les trois épreuves, change de caméra, relance, revient au menu. Code de sortie 0 si tout passe.

const App = preload("res://scripts/app.gd")
var app: Node
var failures := 0


func _check(ok: bool, what: String) -> void:
	print(("ok      " if ok else "ÉCHEC   ") + what)
	if not ok:
		failures += 1


func _wait(cond: Callable, seconds: float) -> bool:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < seconds * 1000.0:
		if cond.call():
			return true
		await get_tree().process_frame
	return cond.call()


func _key(code: Key) -> void:
	for pressed in [true, false]:
		var e := InputEventKey.new()
		e.keycode = code
		e.pressed = pressed
		Input.parse_input_event(e)
	await get_tree().process_frame
	await get_tree().process_frame


## Course en direct : le calcul suit l'affichage, et un imprévu provoqué au clavier se produit.
func _live() -> void:
	app.unpaced = false
	var L = app.launcher
	for k in [["mode", 0], ["kind", 1], ["traffic", 0], ["crowd", 0], ["surprises", 0]]:
		L.choice[k[0]] = k[1]
	L._refresh()
	L.seed_edit.text = "5"
	L.go.pressed.emit()
	_check(await _wait(_running, 15.0), "direct : la course démarre")
	var v: Node3D = app.viewer
	await _wait(func(): return v.t > 3.0, 10.0)
	_check(not v.finished and v.end_time_s() - v.t < 2.5, "direct : le calcul garde peu d'avance (%.1f s)" % (v.end_time_s() - v.t))
	v.playing = false
	await get_tree().create_timer(1.0).timeout
	var n: int = v.frames.size()
	await get_tree().create_timer(1.0).timeout
	_check(v.frames.size() == n, "direct : le calcul attend pendant la pause")
	v.playing = true
	var seen := func():
		for f in v.frames.slice(-30):
			if f.has("hz"):
				return true
		return false
	for k in 12:                                                  # la voiture doit rouler, sans feu trop proche
		await _key(KEY_E)
		if await _wait(seen, 2.5):
			break
	_check(seen.call(), "direct : la touche E fait surgir un animal")
	await _key(KEY_P)
	var n0: int = v.frames.size()
	await _key(KEY_ESCAPE)
	_check(L.visible, "direct : Échap interrompt la course")
	_check(L.saved_row.visible and L.saved_list.item_count > 0, "la course gardée (P) est dans le menu")
	var file: String = L.SAVED + "/" + L.saved_list.get_item_metadata(0)
	L.replay_requested.emit(file)
	await get_tree().process_frame
	_check(_running() and app.viewer.finished and absi(app.viewer.frames.size() - n0) < 30, "on peut la revoir")
	await _key(KEY_ESCAPE)
	DirAccess.remove_absolute(file)
	app.unpaced = true
	L.demo_requested.emit()
	_check(await _wait(_running, 15.0) and app.demo, "démonstration : premier scénario")
	var first = app.viewer
	_check(await _wait(func(): return first.finished, 120.0), "démonstration : le premier scénario se termine")
	await get_tree().process_frame
	first.t = first.end_time_s()
	_check(await _wait(func(): return app.viewer != first and _running(), 25.0), "démonstration : le suivant s'enchaîne")
	await _key(KEY_ESCAPE)
	_check(L.visible and not app.demo, "démonstration : Échap l'arrête")


## Réseau ouvert : le panneau, une zone éteinte au clic puis au clavier, et la même course cerveau intact.
func _brain() -> void:
	app.unpaced = false
	var L = app.launcher
	for k in [["mode", 0], ["kind", 0], ["traffic", 0], ["crowd", 0], ["surprises", 0]]:
		L.choice[k[0]] = k[1]
	L._refresh()
	L.seed_edit.text = "4"
	L.go.pressed.emit()
	_check(await _wait(_running, 15.0), "cerveau : la course démarre")
	var v: Node3D = app.viewer
	await _key(KEY_B)
	var panel: Control = v.hud.brain
	_check(v.hud.brain_box.visible and not v.hud.decision_box.visible, "cerveau : B ouvre le réseau à la place des décisions")
	await _wait(func(): return v.t > 1.5, 10.0)
	var lit := 0
	for a in panel.level:
		lit += int(a > 0.2)
	_check(panel.pos2.size() == 256 and lit > 20, "cerveau : %d neurones actifs affichés" % lit)
	var off_now := func(want: Array): return func(): return panel.state.get("off", []) == want
	var card: Rect2 = panel.get_global_transform_with_canvas() * panel._card(0)
	for pressed in [true, false]:
		var e := InputEventMouseButton.new()
		e.button_index = MOUSE_BUTTON_LEFT
		e.pressed = pressed
		e.position = card.get_center()
		e.global_position = e.position
		Input.parse_input_event(e)
		await get_tree().process_frame
	_check(v.silenced == ["regles"], "cerveau : un clic éteint la zone des feux")
	_check(await _wait(off_now.call(["regles"]), 5.0), "cerveau : la simulation l'applique")
	await _key(KEY_8)
	_check(await _wait(off_now.call(["regles", "volant"]), 5.0), "cerveau : la touche 8 éteint le volant")
	await _key(KEY_6)
	_check(await _wait(off_now.call(["volant"]), 5.0), "cerveau : la touche 6 rallume les feux")
	var before := v.get_instance_id()
	v = null
	await _key(KEY_C)
	_check(await _wait(func(): return _running() and app.viewer.get_instance_id() != before, 15.0), "cerveau : C relance la course")
	_check(int(app.viewer.data["options"]["seed"]) == 4 and app.viewer.show_brain and app.viewer.silenced.is_empty(),
			"cerveau : même scénario, réseau intact, panneau gardé")
	await _key(KEY_B)
	_check(not app.viewer.hud.brain_box.visible, "cerveau : B referme le panneau")
	await _key(KEY_ESCAPE)


## Modèles « priorités » et « caméra », choisis dans le menu.
func _models() -> void:
	app.unpaced = true
	var L = app.launcher
	for k in [["mode", 0], ["kind", 0], ["traffic", 1], ["crowd", 0], ["surprises", 0], ["hour", 2]]:
		L.choice[k[0]] = k[1]
	for m in [1, 2]:
		var name_: String = L.VALUES["model"][m]
		if (L.rows["model"]["buttons"][m] as Button).disabled:
			print("absent  modèle %s : non testé" % name_)
			continue
		L.choice["model"] = m
		L._refresh()
		L.seed_edit.text = "4"
		L.go.pressed.emit()
		_check(await _wait(_running, 40.0), name_ + " : la course démarre")
		var v: Node3D = app.viewer
		_check(v.data["options"]["model"] == name_, name_ + " : c'est bien ce modèle qui conduit")
		await _wait(func(): return v.t > 1.0, 10.0)
		if name_ == "prio":
			var kinds: Array = v.data["map"]["signals"].map(func(q): return int(q["kind"]))
			_check(2 in kinds or 3 in kinds, "prio : la carte a des stops ou des cédez-le-passage")
			_check(not v.hud.eyes_box.visible, "prio : pas d'image de caméra")
		else:
			var tex: Texture2D = v.hud.eyes.views[0].texture
			_check(v.hud.eyes_box.visible and tex != null and tex.get_width() == 80, "caméra : ce que voit la voiture est affiché")
			_check(not v.frames[0].has("lid"), "caméra : aucun lidar")
			for h in [900, 720]:                                 # boutons « Provoquer » jamais sur les images, quelle que soit la vue
				get_window().size = Vector2i(h * 16 / 9, h)
				var clear := true
				for c in [KEY_NONE, KEY_5, KEY_1, KEY_2]:            # d'abord sans rien toucher : le placement de départ
					if c != KEY_NONE:
						await _key(c)
					await _wait(func(): return false, 0.3)
					var bar: Rect2 = v.hud.events_bar.get_global_rect()
					for box: Control in [v.hud.eyes_box, v.hud.bottom_panel, v.hud.decision_box]:
						clear = clear and not (box.visible and bar.intersects(box.get_global_rect()))
				_check(clear, "caméra : aucun panneau ne se chevauche en %d de haut" % h)
			await _key(KEY_Y)
			_check(not v.hud.eyes_box.visible, "caméra : la touche Y masque les images")
			await _key(KEY_B)
			_check(not v.hud.brain_box.visible, "caméra : ce réseau n'est pas cartographié, le panneau reste fermé")
		await _key(KEY_ESCAPE)
	L.choice["model"] = 0
	L.choice["hour"] = 0


func _highway() -> void:
	app.unpaced = true
	var L = app.launcher
	if (L.rows["kind"]["buttons"][2] as Button).disabled:
		print("absent  modèle de l'autoroute : non testé")
		return
	for k in [["mode", 0], ["kind", 2], ["traffic", 2], ["surprises", 0], ["hour", 0], ["model", 0]]:
		L.choice[k[0]] = k[1]
	L._refresh()
	_check((L.rows["model"]["buttons"][0] as Button).disabled and (L.rows["crowd"]["buttons"][0] as Button).disabled, "autoroute : modèle et piétons sans objet, grisés")
	L.seed_edit.text = "2"
	L.go.pressed.emit()
	_check(await _wait(_running, 30.0), "autoroute : la course démarre")
	var v: Node3D = app.viewer
	_check(v.highway != null and v.data["map"]["kind"] == "highway", "autoroute : la route est construite")
	await _wait(func(): return v.t > 6.0, 15.0)
	_check(v.cars.size() > 3 and v.highway.facing.size() > 10, "autoroute : %d véhicules autour, %d en face" % [v.cars.size(), v.highway.facing.size()])
	_check(v.hud.events_bar.get_child_count() == 4, "autoroute : ses propres imprévus à provoquer")
	_check("hauteur" in v._window_txt([50.1, -1.6, -0.1, 0], "doubler") and "hauteur" in v._window_txt([-2.8, 60.0, 99.0, 0], "doubler")
			and "6.2 s" in v._window_txt([30.0, 77.6, 6.2, 0], "doubler") and "bonne" in v._window_txt([30.0, 70.0, 9.0, 1], "doubler"), "autoroute : la fenêtre est bien décrite")
	for c in [KEY_5, KEY_2, KEY_4, KEY_1]:
		await _key(c)
		await _wait(func(): return false, 0.2)
	_check(app.viewer == v and v.t > 6.0, "autoroute : toutes les caméras")
	await _key(KEY_ESCAPE)
	L.choice["kind"] = 0
	L._refresh()
	_check(not (L.rows["model"]["buttons"][0] as Button).disabled, "autoroute : en revenant en ville, le choix du modèle revient")


func _taxi() -> void:
	app.unpaced = false
	var L = app.launcher
	if (L.rows["mode"]["buttons"][3] as Button).disabled:
		print("absent  modèle de l'autoroute : taxi non testé")
		return
	for k in [["mode", 3], ["kind", 0], ["traffic", 0], ["crowd", 0], ["surprises", 0], ["hour", 0], ["model", 0]]:
		L.choice[k[0]] = k[1]
	L._refresh()
	_check((L.rows["kind"]["buttons"][0] as Button).text == "Région 1" and (L.rows["model"]["buttons"][0] as Button).disabled, "taxi : on choisit une région")
	L.go.pressed.emit()
	_check(app.chooser != null, "taxi : la carte s'ouvre")
	_check(await _wait(func(): return app.chooser != null and not app.chooser.data.is_empty(), 60.0), "taxi : la région est affichée")
	var M = app.chooser
	var town: Array = M.data["towns"][0]
	M.pick(Vector2((town[0] + town[2]) / 2.0, -(town[1] + town[3]) / 2.0))
	M.pick(M.picks[0] + Vector2(3, 3))
	_check(M.picks.size() == 1, "taxi : une destination collée au passager est refusée")
	town = M.data["towns"][1]
	M.pick(Vector2((town[0] + town[2]) / 2.0, -(town[1] + town[3]) / 2.0))
	await _wait(func(): return false, 0.3)
	_check(M.picks.size() == 2 and M.go.visible, "taxi : passager et destination choisis")
	_snap("carte")
	M._confirm()
	_check(await _wait(func(): return _running() and app.chooser == null, 60.0), "taxi : la course démarre")
	var v: Node3D = app.viewer
	_check(v.region != null and v.region.bridges.size() == 3 and v.data["ride"]["highway"], "taxi : région construite, l'itinéraire prend l'autoroute")
	await _wait(func(): return v.t > 3.0, 15.0)
	_check(v.client != null and v.client.client.visible and "Taxi" in v.hud.title.text, "taxi : le passager attend")
	# montée puis descente, instant par instant, sans attendre d'y être
	var home := [v.ego.position.x + 1.0, -v.ego.position.z - 4.0, 0.0]
	var widest := 0.0
	var seats: Array = []
	var cards := 0
	var green := 0
	for step in [[1, 6.0], [3, 12.3]]:
		for k in 60:
			v.client.update(v.ego, v.ego.rotation.y, home + [step[0], step[1] * k / 59.0, 2.0], 0.05, k * 0.1, 5.0, 2.2, 0.15)
			widest = maxf(widest, v.client.door)
			cards += int(v.client.card.visible)
			green += int(v.client.amount.text == "OK")
			seats.append(v.client.client.global_position.distance_to(v.ego.global_position))
	_check(widest > 0.95 and v.client.door < 0.01, "taxi : la portière s'ouvre en grand, puis se referme")
	_check(seats.min() < 0.9 and seats[0] > 3.0 and seats[-1] > 3.0, "taxi : le passager va du trottoir au siège, et du siège au trottoir")
	_check(cards > 5 and green > 5 and "€" in v.client.fare, "taxi : il paie %s par carte, l'écran passe au vert" % v.client.fare)
	await _key(KEY_M)
	await _wait(func(): return false, 0.3)
	_check(v.big_map != null and v.big_map.visible and v.big_map.route.size() > 50 and v.big_map.car != Vector2.INF, "taxi : M ouvre la carte de toute la région, avec la voiture")
	_snap("grande_carte")
	await _key(KEY_ESCAPE)
	_check(not v.big_map.visible and app.viewer == v and not app.launcher.visible, "taxi : Échap ferme la carte, pas la course")
	await _key(KEY_B)
	_check(await _wait(func(): return v.hud.brain_box.visible and not v.hud.brain.state.is_empty(), 5.0), "taxi : B ouvre le réseau des routes")
	_snap("taxi")
	await _key(KEY_ESCAPE)
	await _wait(func(): return false, 0.2)
	_check(app.launcher.visible, "taxi : retour au menu")
	L.choice["mode"] = 0
	L._refresh()
	_check((L.rows["kind"]["buttons"][2] as Button).text == "Autoroute", "taxi : le menu normal revient")


## Image gardée si CAP est défini (préfixe du fichier) : pour regarder ce que voit l'utilisateur.
func _snap(name_: String) -> void:
	if OS.has_environment("CAP"):
		get_viewport().get_texture().get_image().save_png(OS.get_environment("CAP") + name_ + ".png")


## Le menu passe en anglais et revient, sans toucher au choix enregistré de l'utilisateur.
func _language() -> void:
	var L = app.launcher
	var go_txt := func(): return L.go.atr(L.go.text)
	TranslationServer.set_locale("en")
	_check(go_txt.call() == "Start" and (L.languages["en"] as Button).button_pressed, "langue : le menu passe en anglais")
	TranslationServer.set_locale("fr")
	_check(go_txt.call() == "Lancer" and (L.languages["fr"] as Button).button_pressed, "langue : et revient en français")


func _running() -> bool:
	return app.viewer != null and not app.viewer.backdrop


func _ready() -> void:
	app = App.new()
	app.unpaced = true
	add_child(app)
	TranslationServer.set_locale("fr")                        # les textes vérifiés ici sont en français
	_check(app.launcher.visible and app.viewer.backdrop, "le menu s'ouvre sur un décor animé")
	_check(await _wait(func(): return app.link.is_ready, 30.0), "la simulation Python répond")
	_language()
	if "--models" in OS.get_cmdline_user_args():
		await _models()
		print("%d échec(s)" % failures)
		get_tree().quit(1 if failures > 0 else 0)
		return
	if "--highway" in OS.get_cmdline_user_args():
		await _highway()
		print("%d échec(s)" % failures)
		get_tree().quit(1 if failures else 0)
		return
	if "--taxi" in OS.get_cmdline_user_args():
		await _taxi()
		print("%d échec(s)" % failures)
		get_tree().quit(1 if failures else 0)
		return
	if "--brain" in OS.get_cmdline_user_args():
		await _brain()
		print("%d échec(s)" % failures)
		get_tree().quit(1 if failures > 0 else 0)
		return
	for mode in (0 if "--direct" in OS.get_cmdline_user_args() or "--demo" in OS.get_cmdline_user_args() else 3):
		for kind in 2:
			if mode == 1 and kind == 1:
				continue
			var L = app.launcher
			L.choice["mode"] = mode
			L.choice["kind"] = kind
			L.choice["traffic"] = 2 if mode == 0 else 1
			L.choice["crowd"] = 2 if mode == 0 else 1
			L.choice["maneuver"] = kind
			L.choice["sight"] = kind
			L._refresh()
			L.seed_edit.text = "3"
			L.go.pressed.emit()
			var name_ := "%s, %s" % [L.VALUES["mode"][mode], L.VALUES["kind"][kind]]
			_check(await _wait(_running, 15.0), name_ + " : la course démarre")
			var v: Node3D = app.viewer
			_check(not L.visible, name_ + " : le menu se ferme")
			_check(v.show_perception == (kind == 0), name_ + " : affichage des décisions respecté")
			for k in 5:
				await _key(KEY_1 + k)
				_check(v.cam_mode == k, name_ + " : caméra %d" % (k + 1))
			_check(v.cockpit != null and v.cockpit.visible and not v.ego.get_child(0).visible, name_ + " : habitacle en vue conducteur")
			await _wait(func(): return v.frames.size() > 20, 10.0)
			for f in v.frames.size():
				if absf(float(v.frames[f]["e"][3])) > 0.08:           # le volant suit le braquage de la simulation
					v.playing = false
					v.t = f * v.dt
					await get_tree().process_frame
					await get_tree().process_frame
					_check(absf(v.cockpit.spin.rotation.z - wrapf(float(v.frames[f]["e"][3]) * v.Cockpit.WHEEL_RATIO, -PI, PI)) < 0.02,
							name_ + " : le volant tourne avec les roues")
					break
			await _key(KEY_1)
			_check(not v.cockpit.visible and v.ego.get_child(0).visible, name_ + " : la carrosserie revient en vue extérieure")
			await _key(KEY_L)
			_check(v.show_perception == (kind != 0), name_ + " : la touche L bascule les décisions")
			_check(await _wait(func(): return v.finished, 90.0), name_ + " : le calcul se termine")
			v.t = v.end_time_s() - 0.5
			v.playing = true
			_check(await _wait(func(): return v.hud.banner.text != "", 5.0), name_ + " : résultat affiché (%s)" % v.data.get("reason", "?"))
			if mode == 2:
				var stopped_before: bool = v.data["reason"] in ["red_light", "yellow_light", "stop_sign", "ped_yield", "ped_hit", "car_hit", "hazard_hit"]
				_check(v.view == "parking" or stopped_before, name_ + " : le stationnement suit la conduite")
			if mode == 0 and kind == 0:
				var first := int(v.data["options"]["seed"])
				await _key(KEY_N)
				_check(await _wait(func(): return _running() and app.viewer != v, 15.0), "N : nouvelle course")
				_check(int(app.viewer.data["options"]["seed"]) != first, "N : scénario différent")
			await _key(KEY_ESCAPE)
			_check(L.visible and app.viewer.backdrop, name_ + " : Échap revient au menu")
	await _live()
	await _brain()
	await _models()
	await _highway()
	await _taxi()
	print("%d échec(s)" % failures)
	get_tree().quit(1 if failures > 0 else 0)
