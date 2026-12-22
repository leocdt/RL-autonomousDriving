extends Node
## Test de bout en bout du launcher (menu, simulation Python, affichage) :
##   tools/godot --path viewer res://tests/launcher_test.tscn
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


func _running() -> bool:
	return app.viewer != null and not app.viewer.backdrop


func _ready() -> void:
	app = App.new()
	add_child(app)
	_check(app.launcher.visible and app.viewer.backdrop, "le menu s'ouvre sur un décor animé")
	_check(await _wait(func(): return app.link.is_ready, 30.0), "la simulation Python répond")
	for mode in 3:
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
				_check(v.view == "parking", name_ + " : le stationnement suit la conduite")
			if mode == 0 and kind == 0:
				var first := int(v.data["options"]["seed"])
				await _key(KEY_N)
				_check(await _wait(func(): return _running() and app.viewer != v, 15.0), "N : nouvelle course")
				_check(int(app.viewer.data["options"]["seed"]) != first, "N : scénario différent")
			await _key(KEY_ESCAPE)
			_check(L.visible and app.viewer.backdrop, name_ + " : Échap revient au menu")
	print("%d échec(s)" % failures)
	get_tree().quit(1 if failures > 0 else 0)
