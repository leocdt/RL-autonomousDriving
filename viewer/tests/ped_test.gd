extends Node3D
## Scène de test des piétons (ped_factory.gd) : une rangée de piétons variés sur un sol gris.
## Les piétons d'indice pair marchent sur place, les impairs attendent.
## Lancer : tools/godot --path viewer res://tests/ped_test.tscn -- [options]
##   --screenshot=img.png  enregistre l'image après quelques images puis quitte
##   --phase=x             fige la phase de marche (rad) ; sinon animée à 7 rad/s
##   --time=t              temps (s) pour les mouvements au repos (sinon temps réel)
##   --cam=front|side|close|back|three|top|face|heads|hips|hips_side   point de vue (heads : têtes de la rangée)
##   --first=N --count=K   piétons N .. N+K-1 (défaut 0, 10)
##   --focus=i             (cam close) centre sur le i-ème piéton de la rangée
##   --walk=all|none|half  qui marche (défaut half)
##   --sync                même phase pour tous (pas de décalage aléatoire)
##   --move=v              les marcheurs avancent réellement à v m/s (pas fixe de 1/30 s) : vérifie
##                         que les pieds d'appui ne glissent pas (repères au sol tous les 25 cm)
##   --stop_at=t           les marcheurs s'arrêtent à t secondes (teste la transition marche → attente)
##   --seq=N               avec --screenshot=a.png : enregistre N images (a_0.png …) espacées de 3 pas

const PedFactory = preload("res://scripts/ped_factory.gd")

var peds: Array[Node3D] = []
var shot := ""
var fixed_phase := -1.0
var fixed_time := -1.0
var cam_mode := "front"
var first := 0
var count := 10
var focus := -1
var walk_mode := "half"
var sync := false
var sun_main := false
var move_v := -1.0
var seq := 1
var stop_at := -1.0
var frames := 0
var t := 0.0
var spacing := 0.9
var cam: Camera3D


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--screenshot="):
			shot = arg.substr(13)
		elif arg.begins_with("--phase="):
			fixed_phase = float(arg.substr(8))
		elif arg.begins_with("--time="):
			fixed_time = float(arg.substr(7))
		elif arg.begins_with("--cam="):
			cam_mode = arg.substr(6)
		elif arg.begins_with("--first="):
			first = int(arg.substr(8))
		elif arg.begins_with("--count="):
			count = int(arg.substr(8))
		elif arg.begins_with("--focus="):
			focus = int(arg.substr(8))
		elif arg.begins_with("--walk="):
			walk_mode = arg.substr(7)
		elif arg == "--sync":
			sync = true
		elif arg == "--sun=main":
			sun_main = true
		elif arg.begins_with("--move="):
			move_v = float(arg.substr(7))
		elif arg.begins_with("--stop_at="):
			stop_at = float(arg.substr(10))
		elif arg.begins_with("--seq="):
			seq = int(arg.substr(6))
	_setup_environment()
	var side := cam_mode == "side"
	for i in count:
		var p := PedFactory.make_ped(first + i)
		var o := (i - (count - 1) * 0.5) * spacing
		p.position = Vector3(o, 0, 0) if side else Vector3(0, 0, o)
		add_child(p)
		if sync or fixed_phase >= 0.0:
			(p.get_meta("gait") as Dictionary)["phase_off"] = 0.0
		peds.append(p)
	cam = Camera3D.new()
	add_child(cam)
	cam.current = true
	_place_camera()
	_animate(0.0)


func _walking(i: int) -> bool:
	if stop_at >= 0.0 and t >= stop_at:
		return false
	match walk_mode:
		"all":
			return true
		"none":
			return false
	return i % 2 == 0


func _place_camera() -> void:
	var w := count * spacing
	var center := Vector3(0, 0.9, 0)
	if focus >= 0 and focus < peds.size():
		center = peds[focus].position + Vector3(0, 0.95, 0)
	match cam_mode:
		"side":
			cam.fov = 30.0
			cam.position = center + Vector3(0, 0.25, maxf(w * 1.05, 4.0))
		"back":
			cam.fov = 30.0
			cam.position = center + Vector3(-maxf(w * 1.05, 4.0), 0.4, 0)
		"three":
			cam.fov = 30.0
			cam.position = center + Vector3(1.0, 0.35, 0.75).normalized() * maxf(w * 1.15, 4.0)
		"close":
			cam.fov = 30.0
			cam.position = center + Vector3(3.2, 0.15, 1.3)
		"face":
			cam.fov = 25.0
			center = center + Vector3(0, 0.62, 0)
			cam.position = center + Vector3(1.1, 0.05, 0.35)
		"hips":
			cam.fov = 18.0
			center = center + Vector3(0, 0.05, 0)
			cam.position = center + Vector3(1.2, 0.1, 0.5)
		"hips_side":
			cam.fov = 18.0
			center = center + Vector3(0, 0.0, 0)
			cam.position = center + Vector3(0.25, -0.05, 1.4)
		"heads":
			cam.fov = 22.0
			center = Vector3(0, 1.45, 0)
			cam.position = center + Vector3(maxf(w * 1.25, 2.5), 0.1, w * 0.12)
		"top":
			cam.fov = 40.0
			cam.position = center + Vector3(0.01, maxf(w * 1.2, 5.0), 0)
		_:
			cam.fov = 30.0
			cam.position = center + Vector3(maxf(w * 1.05, 4.0), 0.25, 0)
	cam.look_at(center, Vector3.UP)


func _setup_environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	var sm := ProceduralSkyMaterial.new()
	sm.sky_top_color = Color(0.32, 0.5, 0.8)
	sm.sky_horizon_color = Color(0.72, 0.8, 0.88)
	sm.ground_horizon_color = Color(0.72, 0.8, 0.88)
	sky.sky_material = sm
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = 0.35
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 0.85
	env.ssao_enabled = true
	env.adjustment_enabled = true
	env.adjustment_saturation = 1.3
	env.adjustment_contrast = 1.12
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)
	var sun := DirectionalLight3D.new()
	# soleil du côté de la caméra (pour juger les volumes) ; --sun=main : même orientation que main.gd
	sun.rotation_degrees = Vector3(-52, -35, 0)
	if not sun_main:
		sun.look_at_from_position(Vector3(4, 7, 3.5), Vector3.ZERO, Vector3.UP)
	sun.light_energy = 1.05
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 40.0
	add_child(sun)
	var ground := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(80, 80)
	ground.mesh = pm
	var gm := StandardMaterial3D.new()
	gm.albedo_color = Color(0.42, 0.42, 0.43)
	gm.roughness = 0.95
	ground.material_override = gm
	add_child(ground)
	if move_v >= 0.0:
		var lm := StandardMaterial3D.new()
		lm.albedo_color = Color(0.85, 0.85, 0.8)
		for k in 60:
			var stripe := MeshInstance3D.new()
			var bm := BoxMesh.new()
			bm.size = Vector3(0.012, 0.002, 12.0)
			stripe.mesh = bm
			stripe.material_override = lm
			stripe.position = Vector3(-5.0 + k * 0.25, 0.001, 0)
			add_child(stripe)


func _animate(time: float) -> void:
	for i in peds.size():
		var ph := fixed_phase if fixed_phase >= 0.0 else time * 7.0
		PedFactory.animate_ped(peds[i], ph, _walking(i), fixed_time if fixed_time >= 0.0 else time)


func _process(delta: float) -> void:
	if move_v >= 0.0:
		delta = 1.0 / 30.0
		for i in peds.size():
			if _walking(i):
				peds[i].position.x += move_v * delta * clampf((stop_at - t) / 0.4, 0.0, 1.0) if stop_at >= 0.0 else move_v * delta
	t += delta
	_animate(t)
	if shot != "":
		frames += 1
		if seq <= 1:
			if frames == 8:
				get_viewport().get_texture().get_image().save_png(shot)
				get_tree().quit()
		elif frames >= 8 and (frames - 8) % 3 == 0:
			var k := (frames - 8) / 3
			get_viewport().get_texture().get_image().save_png(shot.get_basename() + "_%d.png" % k)
			if k == seq - 1:
				get_tree().quit()
