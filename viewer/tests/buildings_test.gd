extends Node3D
## Scène de test indépendante pour le bâti et la végétation (captures rapprochées).
## tools/godot --path viewer res://tests/buildings_test.tscn -- --episode=/abs/episode.json
##     --screenshot=/abs/img.png --eye=x,y,z --at=x,y,z [--hour=16.5] [--fov=60]
## Coordonnées --eye/--at en simu (x, y, hauteur).

const Buildings = preload("res://scripts/buildings.gd")
const Vegetation = preload("res://scripts/vegetation.gd")

var shot := ""
var frames := 0


func _vec(s: String) -> Vector3:
	var p := s.split(",")
	return Vector3(float(p[0]), float(p[2]), -float(p[1]))


func _ready() -> void:
	var path := ""
	var eye := Vector3(0, 30, 0)
	var at := Vector3(10, 0, -10)
	var hour := 16.5
	var fov := 60.0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--episode="):
			path = a.substr(10)
		elif a.begins_with("--screenshot="):
			shot = a.substr(13)
		elif a.begins_with("--eye="):
			eye = _vec(a.substr(6))
		elif a.begins_with("--at="):
			at = _vec(a.substr(5))
		elif a.begins_with("--hour="):
			hour = float(a.substr(7))
		elif a.begins_with("--fov="):
			fov = float(a.substr(6))
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	var map: Dictionary = data["map"]
	var city: bool = map["kind"] == "city"
	var SkyRig = load("res://scripts/sky_rig.gd")
	SkyRig.setup(self, hour, not city)
	# sol + routes (simplifiés)
	var b: Array = map["bounds"]
	var plane := PlaneMesh.new()
	plane.size = Vector2(b[2] - b[0] + 800, b[3] - b[1] + 800)
	var gmi := MeshInstance3D.new()
	gmi.mesh = plane
	gmi.position = Vector3((b[0] + b[2]) / 2, 0, -(b[1] + b[3]) / 2)
	var gm := StandardMaterial3D.new()
	gm.albedo_color = Color(0.28, 0.4, 0.2) if not city else Color(0.45, 0.45, 0.43)
	gm.roughness = 1.0
	gmi.material_override = gm
	add_child(gmi)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for r in map["roads"]:
		var pts: Array = r["pts"]
		for i in pts.size() - 1:
			var a := Vector2(pts[i][0], pts[i][1])
			var c := Vector2(pts[i + 1][0], pts[i + 1][1])
			var t := (c - a).normalized()
			var nn := Vector2(-t.y, t.x)
			for hw in ([4.0, 6.5] if city else [4.0]):
				var y := 0.02 if hw == 4.0 else 0.01
				var q := [a + nn * hw, c + nn * hw, c - nn * hw, a - nn * hw]
				for k in [0, 1, 2, 0, 2, 3]:
					st.set_normal(Vector3.UP)
					st.set_color(Color(0.18, 0.18, 0.2) if hw == 4.0 else Color(0.62, 0.61, 0.58))
					st.add_vertex(Vector3(q[k].x, y, -q[k].y))
	var rm := StandardMaterial3D.new()
	rm.vertex_color_use_as_albedo = true
	rm.cull_mode = BaseMaterial3D.CULL_DISABLED
	var rmi := MeshInstance3D.new()
	rmi.mesh = st.commit()
	rmi.material_override = rm
	add_child(rmi)
	var t0 := Time.get_ticks_usec()
	var args := OS.get_cmdline_user_args()
	if not args.has("--no-buildings"):
		Buildings.build(self, map["decor"]["buildings"], city, map["roads"])
	var t1 := Time.get_ticks_usec()
	if not args.has("--no-trees"):
		Vegetation.build(self, map["decor"]["trees"], city)
	var t2 := Time.get_ticks_usec()
	if args.has("--tree-noshadow"):
		for ch in get_children():
			if ch.name.begins_with("Vegetation"):
				(ch as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	print("TEMPS bâtiments %.0f ms, végétation %.0f ms" % [(t1 - t0) / 1000.0, (t2 - t1) / 1000.0])
	var cam := Camera3D.new()
	cam.fov = fov
	cam.far = 3000.0
	add_child(cam)
	cam.position = eye
	cam.look_at(at, Vector3.UP)
	cam.current = true
	cam_ref = cam
	center = Vector3((b[0] + b[2]) / 2, 0, -(b[1] + b[3]) / 2)
	bench = OS.get_cmdline_user_args().has("--bench")


var bench := false
var bench_t := 0.0
var bench_frames := 0
var cam_ref: Camera3D
var center := Vector3.ZERO


func _process(d: float) -> void:
	frames += 1
	if bench:
		var rid := get_viewport().get_viewport_rid()
		if bench_frames == 0:
			RenderingServer.viewport_set_measure_render_time(rid, true)
		bench_frames += 1
		var a := bench_frames * 0.05
		cam_ref.position = center + Vector3(cos(a) * 150.0, 25.0, sin(a) * 150.0)
		cam_ref.look_at(center + Vector3(cos(a + 0.8) * 60.0, 0, sin(a + 0.8) * 60.0), Vector3.UP)
		if bench_frames > 10:
			bench_t += RenderingServer.viewport_get_measured_render_time_gpu(rid)
		if bench_frames >= 70:
			printerr("BENCH GPU %.2f ms par image en moyenne (%d images)" % [bench_t / 60.0, 60])
			get_tree().quit()
		return
	if shot != "" and frames == 30:
		get_viewport().get_texture().get_image().save_png(shot)
		get_tree().quit()
