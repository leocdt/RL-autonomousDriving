extends GPUParticles3D
## Pluie autour de la caméra : traits fins qui tombent, arrêtés par la voiture de l'agent (rien ne tombe
## dans l'habitacle). Ajouter à la scène, puis appeler follow(caméra) à chaque image.

func _init(night := 0.0) -> void:
	name = "Pluie"
	amount = 3200
	lifetime = 0.95
	preprocess = 1.0
	local_coords = false
	visibility_aabb = AABB(Vector3(-30, -20, -30), Vector3(60, 40, 60))
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	pm.emission_box_extents = Vector3(17, 1.5, 17)
	pm.direction = Vector3(0.06, -1, 0.03)
	pm.spread = 1.5
	pm.initial_velocity_min = 12.0
	pm.initial_velocity_max = 15.0
	pm.gravity = Vector3.ZERO
	pm.collision_mode = ParticleProcessMaterial.COLLISION_HIDE_ON_CONTACT
	process_material = pm
	var q := QuadMesh.new()
	q.size = Vector2(0.012, 0.42)
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.billboard_mode = BaseMaterial3D.BILLBOARD_FIXED_Y
	m.albedo_color = Color(0.78, 0.83, 0.9).darkened(0.55 * night)
	m.albedo_color.a = 0.26 - 0.08 * night
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	q.material = m
	draw_pass_1 = q
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


func follow(cam: Camera3D) -> void:
	var fwd := -cam.global_transform.basis.z
	position = cam.global_position + Vector3(fwd.x, 0, fwd.z) * 7.0 + Vector3(0, 7.5, 0)


## Volume de la voiture : les gouttes s'y arrêtent.
static func shelter() -> GPUParticlesCollisionBox3D:
	var b := GPUParticlesCollisionBox3D.new()
	b.size = Vector3(4.6, 1.45, 1.8)
	b.position = Vector3(0, 0.74, 0)
	return b
