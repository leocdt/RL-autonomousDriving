// Végétation low-poly : couleur de sommet (sRGB) x teinte d'instance, balancement au vent discret.
// UV.x = poids de balancement (0 au pied, 1 en cime), UV.y = 1 pour le feuillage, 0 pour le bois.
shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

uniform float wind_strength = 1.0;

varying float v_leaf;

void vertex() {
	vec3 o = MODEL_MATRIX[3].xyz;
	float ph = dot(o.xz, vec2(0.071, 0.113));
	float t = TIME;
	float gust = 0.65 + 0.35 * sin(t * 0.31 + o.x * 0.013 + o.z * 0.007);
	vec2 sway = vec2(sin(t * 1.21 + ph * 6.2831), sin(t * 0.93 + ph * 4.1 + 1.3)) * 0.6;
	vec2 flutter = vec2(sin(t * 3.3 + VERTEX.y * 2.1 + VERTEX.x * 1.7 + ph * 9.0),
			cos(t * 2.9 + VERTEX.z * 2.3 + ph * 7.0)) * 0.12 * UV.y;
	VERTEX.xz += (sway + flutter) * UV.x * 0.11 * gust * wind_strength;
	v_leaf = UV.y;
}

void fragment() {
	vec3 c = pow(max(COLOR.rgb, vec3(0.0)), vec3(2.2));
	ALBEDO = c;
	ROUGHNESS = mix(0.9, 0.8, v_leaf);
	SPECULAR = 0.3;
	BACKLIGHT = c * 0.45 * v_leaf;
}
