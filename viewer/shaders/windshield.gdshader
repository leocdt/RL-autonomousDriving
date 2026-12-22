// Pare-brise : léger voile teinté (couleur du sommet) et, sous la pluie, gouttes qui déforment l'image
// et que les essuie-glaces effacent à chaque passage. UV : x en largeur (0-1), y du bas vers le haut (0-1).
shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled, depth_draw_never;

uniform sampler2D screen : hint_screen_texture, repeat_disable, filter_linear;
uniform float rain = 0.0;
uniform float clock = 0.0;               // instant de l'épisode (s)
uniform float period = 1.5;              // aller-retour des essuie-glaces (s)
uniform float sweep = 1.55;              // angle balayé (rad)
const vec2 GLASS = vec2(1.5, 0.92);      // dimensions du vitrage (m)

float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }

// temps écoulé depuis le dernier passage d'un balai à cet endroit (s)
float since_wipe(vec2 uv) {
	vec2 p = vec2((uv.x - 0.5) * GLASS.x, uv.y * GLASS.y);
	float age = 9.0;
	float t = mod(clock, period);
	for (int k = 0; k < 2; k++) {
		vec2 d = p - vec2(k == 0 ? -0.62 : -0.02, -0.03);
		float a = atan(d.y, d.x) / sweep;
		if (length(d) < 0.66 && a > 0.0 && a < 1.0) {
			float t1 = acos(1.0 - 2.0 * a) / 6.28318 * period;
			age = min(age, min(mod(t - t1, period), mod(t + t1, period)));
		}
	}
	return age;
}

void fragment() {
	vec3 col = COLOR.rgb;
	float alpha = COLOR.a;
	if (rain > 0.0) {
		float age = since_wipe(UV);
		for (int layer = 0; layer < 2; layer++) {
			vec2 g = UV * (layer == 0 ? vec2(44.0, 26.0) : vec2(88.0, 54.0));
			vec2 id = floor(g) + float(layer) * 40.0;
			float cycle = floor(clock / period + hash(id));
			vec2 f = fract(g) - 0.5 - (vec2(hash(id + cycle), hash(id + 2.0 + cycle)) - 0.5) * 0.45;
			float r = mix(0.10, 0.27, hash(id + 5.0 + cycle));
			float on = step(hash(id + 9.0 + cycle) * 1.6 + 0.12, age) * rain;
			float d = length(f * vec2(1.0, 0.85));
			float m = smoothstep(r, r * 0.55, d) * on;
			if (m > alpha) {                 // la goutte agit comme une petite lentille inversée
				vec2 uv = SCREEN_UV - f * 0.10;
				col = textureLod(screen, uv, 1.5).rgb * (0.82 + 0.5 * smoothstep(0.0, r, f.y + r * 0.4));
				alpha = m * 0.9;
			}
		}
	}
	ALBEDO = col;
	ALPHA = alpha;
}
