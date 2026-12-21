// Trottoir en dalles de béton (joints, légères variations par dalle). Bordures : UV.x < 0 -> uni.
shader_type spatial;
render_mode cull_disabled;

uniform vec3 base_color : source_color = vec3(0.66, 0.65, 0.62);
uniform float tile = 0.6;
varying vec3 wpos;

float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 q = vec2(UV.y, UV.x) / tile;
	vec2 f = fract(q);
	float joint = 1.0 - step(0.04, f.x) * step(f.x, 0.96) * step(0.04, f.y) * step(f.y, 0.96);
	vec3 col = base_color * (0.92 + 0.12 * hash(floor(q)));
	col *= 0.96 + 0.06 * hash(floor(wpos.xz * 6.0));
	col = mix(col, col * 0.72, joint * 0.8);
	ALBEDO = col;
	ROUGHNESS = 0.9;
}
