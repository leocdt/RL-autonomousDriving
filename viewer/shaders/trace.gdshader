// Trace de la manœuvre : partie déjà parcourue vive, partie à venir estompée (UV.x = instant en s).
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, shadows_disabled;

uniform vec3 col : source_color = vec3(0.3, 0.65, 1.0);
uniform float now = 0.0;

void fragment() {
	float past = step(UV.x, now);
	ALBEDO = col;
	ALPHA = mix(0.22, 0.9, past);
}
