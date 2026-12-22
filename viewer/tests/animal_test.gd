extends Node3D
## Les trois animaux, à l'arrêt et au galop : tools/godot --path viewer res://tests/animal_test.tscn -- --screenshot=/tmp/a.png
const AnimalFactory = preload("res://scripts/animal_factory.gd")
var n := 0

func _ready() -> void:
	preload("res://scripts/sky_rig.gd").setup(self, 14.0, true)
	var g := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(60, 60)
	g.mesh = pm
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.35, 0.36, 0.38)
	g.material_override = m
	add_child(g)
	for k in 3:
		for j in 2:
			var a := AnimalFactory.make_animal(k, j)
			a.position = Vector3(-1.9 + 2.0 * k, 0, 0.9 - 1.7 * j)
			a.rotation.y = -0.5
			AnimalFactory.animate(a, 0.9, 5.0 * j)
			add_child(a)
	var c := Camera3D.new()
	c.position = Vector3(0.2, 1.9, 4.6)
	c.fov = 48
	add_child(c)
	c.look_at(Vector3(0.1, 0.55, 0))

func _process(_d: float) -> void:
	n += 1
	for a in OS.get_cmdline_user_args():
		if n == 12 and a.begins_with("--screenshot="):
			get_viewport().get_texture().get_image().save_png(a.substr(13))
			get_tree().quit()
