// Sol procédural : mosaïque de parcelles (champs à la campagne, pelouses et terrains en ville),
// variations de teinte à grande échelle, sillons dans les champs, herbe plus fine près de la caméra.
shader_type spatial;

uniform vec3 color_a : source_color = vec3(0.36, 0.50, 0.20);
uniform vec3 color_b : source_color = vec3(0.66, 0.60, 0.33);
uniform vec3 color_c : source_color = vec3(0.47, 0.38, 0.25);
uniform float patch_size = 90.0;
uniform float rows_strength = 1.0;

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
	vec2 p = wpos.xz / patch_size;
	vec2 warped = p + 0.25 * vec2(sin(p.y * 1.7), cos(p.x * 1.3));
	vec2 cell = floor(warped);
	float h = hash(cell);
	vec3 col = h < 0.5 ? color_a : (h < 0.78 ? color_b : color_c);
	col *= 0.9 + 0.2 * hash(cell + 11.0);
	// bordure de parcelle (haie / chemin) légèrement plus sombre
	vec2 f = fract(warped);
	float edge = 1.0 - smoothstep(0.0, 0.012, min(min(f.x, 1.0 - f.x), min(f.y, 1.0 - f.y)));
	col = mix(col, color_a * 0.8, edge * 0.3 * rows_strength * step(0.5, h));
	// sillons dans les champs
	vec2 dir = normalize(vec2(hash(cell + 3.1) - 0.5, hash(cell + 7.7) - 0.5));
	float rows = 0.5 + 0.5 * sin(dot(wpos.xz, dir) * 2.4);
	col *= 1.0 - 0.07 * rows * rows_strength * step(0.5, h);
	// variations douces + grain
	col *= 0.88 + 0.24 * noise(wpos.xz * 0.05);
	col *= 0.94 + 0.08 * noise(wpos.xz * 0.9);
	col *= 0.96 + 0.06 * hash(floor(wpos.xz * 3.0));
	ALBEDO = col;
	ROUGHNESS = 1.0;
	SPECULAR = 0.2;
}
