// Asphalte : grain, taches et raccords, usure plus sombre dans les traces de roues.
// UV.x = décalage latéral (m) depuis l'axe de la route (999 = sans traces), UV.y = abscisse (m).
shader_type spatial;
render_mode cull_disabled;

uniform vec3 base_color : source_color = vec3(0.19, 0.19, 0.205);
uniform float lane_width = 3.5;
global uniform float wetness;
varying vec3 wpos;

float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float noise(vec2 p) {
	vec2 i = floor(p), f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y);
}

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 p = wpos.xz;
	float n = noise(p * 0.08) * 0.55 + noise(p * 0.5) * 0.3 + noise(p * 3.0) * 0.15;
	vec3 col = base_color * (0.86 + 0.26 * n);
	// grain fin
	col *= 0.94 + 0.12 * hash(floor(p * 9.0));
	// traces de roues : 2 bandes par voie
	float u = UV.x;
	if (u < 500.0) {
		float a = abs(abs(u) - lane_width * 0.5);
		float track = smoothstep(0.55, 0.85, a) * (1.0 - smoothstep(0.85, 1.25, a));
		col *= 1.0 - 0.10 * track * (0.6 + 0.4 * noise(p * 0.3));
	}
	// rapiéçages occasionnels
	float patch = step(0.86, noise(floor(p / 3.0) * 0.7 + 4.0));
	col = mix(col, col * 0.82, patch * 0.6);
	// pluie : asphalte plus sombre et lisse, flaques avec des ronds de gouttes
	float puddle = smoothstep(0.52, 0.68, noise(p * 0.22) * 0.7 + noise(p * 0.9) * 0.3) * wetness;
	ALBEDO = col * (1.0 - 0.42 * wetness - 0.18 * puddle);
	ROUGHNESS = mix(0.88 - 0.1 * n, mix(0.34, 0.05, puddle), wetness);
	SPECULAR = mix(0.35, 0.6, wetness);
	if (puddle > 0.05) {
		vec2 c = floor(p * 2.2);
		float t = fract(TIME * 1.4 + hash(c));
		vec2 q = fract(p * 2.2) - vec2(0.3 + 0.4 * hash(c + 7.0), 0.3 + 0.4 * hash(c + 3.0));
		float r = length(q);
		float ring = sin((r - t * 0.45) * 40.0) * smoothstep(0.12, 0.0, abs(r - t * 0.45)) * (1.0 - t) * puddle;
		vec3 w = normalize(vec3(q.x * ring * 1.6, 1.0, q.y * ring * 1.6));
		NORMAL = normalize((VIEW_MATRIX * vec4(w, 0.0)).xyz) * (FRONT_FACING ? 1.0 : 1.0);
	}
}
