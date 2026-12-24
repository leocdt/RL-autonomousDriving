extends Node3D
## Une voiture de près : tools/godot --path viewer res://tests/car_view.tscn -- --screenshot=x.png [--model=0..4] [--night=1] [--blink=1] [--brake=1] [--door=1]
## Quatre vues dans une image : avant, trois quarts avant, trois quarts arrière, arrière.

const CarFactory = preload("res://scripts/car_factory.gd")
const SkyRig = preload("res://scripts/sky_rig.gd")

var shot := ""
var frames := 0


func _arg(key: String, other: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--" + key + "="):
			return a.substr(key.length() + 3)
	return other


func _ready() -> void:
	shot = _arg("screenshot", "")
	var night := float(_arg("night", "0"))
	get_window().size = Vector2i(1600, 1000)
	SkyRig.setup(self, 15.5 if night < 0.5 else 22.0)
	var ground := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(200, 200)
	ground.mesh = pm
	var gm := ShaderMaterial.new()
	gm.shader = load("res://shaders/road.gdshader")
	ground.material_override = gm
	add_child(ground)
	CarFactory.set_night(night)
	var t0 := Time.get_ticks_msec()
	for m in 5:
		CarFactory.body_mesh(m)
	print("5 carrosseries en %d ms" % (Time.get_ticks_msec() - t0))
	var car := CarFactory.make_car(Color(0.85, 0.07, 0.1), int(_arg("model", "0")), 0, true)
	add_child(car)
	CarFactory.set_lights(car, _arg("brake", "0") == "1", false)
	CarFactory.set_indicator(car, 1, _arg("blink", "0") == "1")
	if _arg("door", "0") == "1":
		CarFactory.fit_rear_door(car)
		CarFactory.set_rear_door(car, 1.0)
	var grid := GridContainer.new()
	grid.columns = 2
	add_child(grid)
	for from in [Vector3(5.6, 1.25, 0.0), Vector3(4.6, 1.5, 3.6), Vector3(-4.6, 1.5, 3.6), Vector3(-5.6, 1.35, 0.0)]:
		var box := SubViewportContainer.new()
		var vp := SubViewport.new()
		vp.size = Vector2i(798, 498)
		vp.world_3d = get_world_3d()
		vp.msaa_3d = Viewport.MSAA_4X
		box.add_child(vp)
		grid.add_child(box)
		var cam := Camera3D.new()
		cam.fov = 32
		vp.add_child(cam)
		cam.position = from
		cam.look_at(Vector3(0, 0.68, 0))


func _process(_d: float) -> void:
	frames += 1
	if frames == 12 and shot != "":
		get_viewport().get_texture().get_image().save_png(shot)
		get_tree().quit()
