// Place visée : cadre lumineux pulsé et remplissage translucide (UV.y = 1 cadre/flèche, 0 remplissage).
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, shadows_disabled;

uniform vec3 col : source_color = vec3(1.0, 0.78, 0.15);
uniform float done = 0.0;

void fragment() {
	float pulse = 0.75 + 0.25 * sin(TIME * 4.0);
	float frame = UV.y;
	vec3 c = mix(col, vec3(0.3, 1.0, 0.45), done);
	ALBEDO = c * (1.0 + 0.6 * pulse * frame);
	ALPHA = mix(0.16, 0.95 * mix(pulse, 1.0, done), frame);
}
