extends RefCounted
## Ciel, soleil, brouillard et réglages d'image selon l'heure de la journée (--hour=0..24).
## Le soleil se lève vers 6 h à l'est, culmine au sud vers 13 h et se couche vers 20 h 30 à l'ouest.
## Renvoie {"sun": DirectionalLight3D, "env": Environment, "night": 0..1}.

# images clés : heure -> [zénith, horizon, couleur du soleil, énergie du soleil, ambiance, exposition]
const KEYS := [
	[0.0, Color(0.012, 0.018, 0.045), Color(0.05, 0.06, 0.1), Color(0.55, 0.65, 0.95), 0.14, 0.3, 1.6],
	[5.0, Color(0.02, 0.03, 0.07), Color(0.08, 0.08, 0.14), Color(0.55, 0.65, 0.95), 0.14, 0.3, 1.55],
	[6.2, Color(0.18, 0.25, 0.45), Color(0.95, 0.58, 0.38), Color(1.0, 0.55, 0.3), 0.5, 0.3, 1.0],
	[8.0, Color(0.26, 0.45, 0.78), Color(0.78, 0.8, 0.85), Color(1.0, 0.86, 0.68), 1.0, 0.4, 0.92],
	[12.5, Color(0.25, 0.47, 0.85), Color(0.7, 0.8, 0.92), Color(1.0, 0.97, 0.92), 1.15, 0.42, 0.88],
	[17.0, Color(0.27, 0.46, 0.8), Color(0.78, 0.8, 0.84), Color(1.0, 0.9, 0.75), 1.05, 0.4, 0.9],
	[19.6, Color(0.2, 0.28, 0.52), Color(1.0, 0.55, 0.32), Color(1.0, 0.5, 0.25), 0.55, 0.3, 1.0],
	[20.8, Color(0.06, 0.08, 0.2), Color(0.3, 0.2, 0.3), Color(0.6, 0.5, 0.7), 0.16, 0.28, 1.3],
	[22.0, Color(0.015, 0.022, 0.055), Color(0.055, 0.065, 0.11), Color(0.55, 0.65, 0.95), 0.14, 0.3, 1.6],
	[24.0, Color(0.012, 0.018, 0.045), Color(0.05, 0.06, 0.1), Color(0.55, 0.65, 0.95), 0.14, 0.3, 1.6],
]


static func _key(hour: float) -> Array:
	hour = fposmod(hour, 24.0)
	for i in KEYS.size() - 1:
		var a: Array = KEYS[i]
		var b: Array = KEYS[i + 1]
		if hour >= a[0] and hour <= b[0]:
			var t := smoothstep(0.0, 1.0, (hour - a[0]) / (b[0] - a[0]))
			var out: Array = []
			for k in range(1, a.size()):
				if a[k] is Color:
					out.append((a[k] as Color).lerp(b[k], t))
				else:
					out.append(lerpf(a[k], b[k], t))
			return out
	return KEYS[0].slice(1)


## Direction vers le soleil (Godot : nord = -Z, est = +X) et élévation (rad).
static func sun_dir(hour: float) -> Vector3:
	var u := (hour - 6.0) / 14.5                       # 0 au lever, 1 au coucher
	var elev := deg_to_rad(58.0) * sin(PI * u)
	if u < 0.0 or u > 1.0:
		elev = deg_to_rad(-15.0)
	var az := deg_to_rad(lerpf(80.0, 285.0, clampf(u, 0.0, 1.0)))   # depuis le nord, sens horaire
	return Vector3(sin(az) * cos(elev), sin(elev), -cos(az) * cos(elev)).normalized()


static func night_factor(hour: float) -> float:
	var e := rad_to_deg(asin(sun_dir(hour).y))
	if hour < 5.5 or hour > 21.0:
		return 1.0
	return 1.0 - smoothstep(-6.0, 3.0, e)


## weather : "clear", "rain" ou "fog".
static func setup(parent: Node, hour: float, countryside := false, weather := "clear") -> Dictionary:
	var k := _key(hour)
	var top: Color = k[0]
	var hor: Color = k[1]
	var sun_col: Color = k[2]
	var sun_e: float = k[3]
	var amb: float = k[4]
	var expo: float = k[5]
	var night := night_factor(hour)
	var grey := 0.0 if weather == "clear" else (0.75 if weather == "rain" else 0.9)
	if grey > 0.0:                                       # ciel couvert : couleurs éteintes, soleil voilé
		var lum := (top.get_luminance() + hor.get_luminance()) / 2.0
		top = top.lerp(Color(lum, lum * 1.02, lum * 1.06) * 0.85, grey)
		hor = hor.lerp(Color(lum, lum * 1.01, lum * 1.03) * 1.1, grey)
		sun_col = sun_col.lerp(Color(0.9, 0.94, 1.0), grey)
		sun_e *= 1.0 - 0.8 * grey
		amb *= 1.0 + 0.25 * grey * (1.0 - night)

	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	var sm := ShaderMaterial.new()
	sm.shader = load("res://shaders/sky.gdshader")
	sm.set_shader_parameter("top_color", top)
	sm.set_shader_parameter("horizon_color", hor)
	sm.set_shader_parameter("ground_color", hor.darkened(0.55))
	sm.set_shader_parameter("sun_tint", sun_col)
	sm.set_shader_parameter("night", night)
	sm.set_shader_parameter("cloud_cover", 0.42 if weather == "clear" else 1.0)
	sm.set_shader_parameter("cloud_color", hor.lerp(Color(1, 1, 1), 0.55 * (1.0 - night)).lerp(Color(0.12, 0.13, 0.18), night * 0.8))
	sky.sky_material = sm
	sky.radiance_size = Sky.RADIANCE_SIZE_128
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = amb * 2.2
	env.ambient_light_sky_contribution = 0.85
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.tonemap_exposure = expo * 1.15
	env.tonemap_white = 6.0
	env.fog_enabled = true
	env.fog_mode = Environment.FOG_MODE_EXPONENTIAL
	env.fog_light_color = hor.lerp(top, 0.25)
	env.fog_density = 0.0011 if countryside else 0.0016
	env.fog_aerial_perspective = 0.6
	env.fog_sky_affect = 0.0
	if weather == "fog":
		env.fog_density = 0.017
		env.fog_sky_affect = 1.0
		env.fog_aerial_perspective = 0.15
		env.fog_light_color = hor.lerp(Color(0.8, 0.82, 0.85), 0.4 * (1.0 - night))
	elif weather == "rain":
		env.fog_density = 0.0055
		env.fog_sky_affect = 0.35
		env.ssr_enabled = true                             # reflets des feux et des voitures sur la chaussée mouillée
		env.ssr_max_steps = 28
		env.ssr_fade_in = 0.1
		env.ssr_fade_out = 1.5
	env.ssao_enabled = true
	env.ssao_radius = 1.2
	env.ssao_intensity = 1.6
	env.ssao_power = 1.4
	env.glow_enabled = true
	env.glow_intensity = 0.35 + 0.5 * night
	env.glow_strength = 1.0
	env.glow_bloom = 0.02
	env.glow_hdr_threshold = 1.1 - 0.2 * night
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_SOFTLIGHT if night < 0.5 else Environment.GLOW_BLEND_MODE_ADDITIVE
	env.adjustment_enabled = true
	env.adjustment_saturation = 1.12
	env.adjustment_contrast = 1.05
	var we := WorldEnvironment.new()
	we.environment = env
	parent.add_child(we)

	var sun := DirectionalLight3D.new()
	var d := sun_dir(hour)
	if night > 0.5:
		d = Vector3(-0.35, 0.75, 0.45).normalized()   # clair de lune
	sun.transform = Transform3D(Basis.looking_at(-d, Vector3.UP if absf(d.y) < 0.99 else Vector3.FORWARD), Vector3.ZERO)
	sun.light_color = sun_col
	sun.light_energy = sun_e
	sun.light_angular_distance = 0.8
	sun.shadow_enabled = true
	sun.shadow_blur = 1.2
	sun.shadow_bias = 0.04
	sun.shadow_normal_bias = 1.2
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.directional_shadow_max_distance = 220.0
	sun.directional_shadow_blend_splits = true
	parent.add_child(sun)
	RenderingServer.global_shader_parameter_set("night_factor", night)
	RenderingServer.global_shader_parameter_set("wetness", 1.0 if weather == "rain" else 0.0)
	return {"sun": sun, "env": env, "night": night}
