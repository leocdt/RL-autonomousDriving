extends Node3D
## Scène de test des voitures : tools/godot --path viewer res://tests/car_test.tscn -- --screenshot=x.png --cam=front|side|rear|top|close

const CarFactory = preload("res://scripts/car_factory.gd")
const SkyRig = preload("res://scripts/sky_rig.gd")

var shot := ""
var frames := 0


func _ready() -> void:
	var cam_mode := "front"
	var night := 0.0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--screenshot="):
			shot = a.substr(13)
		elif a.begins_with("--cam="):
			cam_mode = a.substr(6)
		elif a.begins_with("--night="):
			night = float(a.substr(8))
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--size="):
			var wh := a.substr(7).split("x")
			get_window().size = Vector2i(int(wh[0]), int(wh[1]))
	SkyRig.setup(self, 15.5 if night < 0.5 else 22.0)
	var ground := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(120, 120)
	ground.mesh = pm
	var gm := ShaderMaterial.new()
	gm.shader = load("res://shaders/road.gdshader")
	ground.material_override = gm
	add_child(ground)
	CarFactory.set_night(night)
	if "--debugtrim" in OS.get_cmdline_user_args():
		(CarFactory._shared_mats()["trim"] as StandardMaterial3D).albedo_color = Color(1, 0, 1)
		(CarFactory._shared_mats()["glass"] as StandardMaterial3D).albedo_color = Color(0, 1, 0)
	var cols := [Color(0.75, 0.1, 0.1), Color(0.15, 0.35, 0.75), Color(0.9, 0.9, 0.88), Color(0.12, 0.12, 0.13), Color(0.55, 0.57, 0.6)]
	for m in 5:
		var car := CarFactory.make_car(cols[m], m, 0, true)
		car.position = Vector3(0, 0, -6.0 + m * 3.0)
		car.rotation.y = 0.0
		add_child(car)
		CarFactory.steer(car, 0.3 if m == 0 else 0.0)
		CarFactory.spin_wheels(car, m * 0.4)
		CarFactory.set_lights(car, m == 1, m == 2)
		CarFactory.set_indicator(car, -1 if m % 2 == 0 else 1, true)
	var cam := Camera3D.new()
	add_child(cam)
	cam.fov = 40
	match cam_mode:
		"side":
			cam.position = Vector3(0, 1.2, 16)
			cam.look_at(Vector3(0, 0.8, 0))
		"rear":
			cam.position = Vector3(-11, 3.0, 9)
			cam.look_at(Vector3(0, 0.8, 0))
		"top":
			cam.position = Vector3(0, 22, 0.01)
			cam.look_at(Vector3(0, 0, 0))
		"close":
			cam.position = Vector3(4.2, 1.6, -9.5)
			cam.look_at(Vector3(0, 0.8, -6))
		"back":
			cam.position = Vector3(-9, 1.3, -6)
			cam.look_at(Vector3(0, 0.8, -6))
		"closerear":
			cam.position = Vector3(-4.5, 1.6, -9.0)
			cam.look_at(Vector3(0, 0.8, -6))
		_:
			cam.position = Vector3(12.5, 2.5, 7.5)
			cam.look_at(Vector3(0, 0.55, 0.3))
			cam.fov = 46


func _process(_d: float) -> void:
	if shot != "":
		frames += 1
		if frames == 6:
			get_viewport().get_texture().get_image().save_png(shot)
			get_tree().quit()
