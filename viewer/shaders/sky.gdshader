// Ciel procédural : dégradé selon l'heure, soleil et halo, nuages légers (bruit fbm), étoiles la nuit.
shader_type sky;

uniform vec3 top_color : source_color = vec3(0.30, 0.50, 0.82);
uniform vec3 horizon_color : source_color = vec3(0.72, 0.80, 0.90);
uniform vec3 ground_color : source_color = vec3(0.35, 0.36, 0.34);
uniform vec3 sun_tint : source_color = vec3(1.0, 0.9, 0.7);
uniform float cloud_cover = 0.45;
uniform vec3 cloud_color : source_color = vec3(1.0, 1.0, 1.0);
uniform float night = 0.0;

float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float noise(vec2 p) {
	vec2 i = floor(p), f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y);
}
float fbm(vec2 p) {
	float v = 0.0, a = 0.5;
	for (int k = 0; k < 5; k++) { v += a * noise(p); p = p * 2.03 + vec2(1.7, 9.2); a *= 0.5; }
	return v;
}

void sky() {
	vec3 d = normalize(EYEDIR);
	float h = d.y;
	// dégradé : horizon -> zénith (courbe douce), sol sous l'horizon
	vec3 col = mix(horizon_color, top_color, pow(clamp(h, 0.0, 1.0), 0.55));
	col = mix(col, ground_color, smoothstep(0.0, -0.08, h));
	vec3 sd = LIGHT0_ENABLED ? LIGHT0_DIRECTION : vec3(0.0, 1.0, 0.0);
	float cs = max(dot(d, sd), 0.0);
	float day = clamp(sd.y * 4.0 + 0.3, 0.0, 1.0) * (1.0 - night);
	// halo diffus autour du soleil + lueur à l'horizon côté soleil (lever / coucher)
	col += sun_tint * (pow(cs, 8.0) * 0.35 + pow(cs, 64.0) * 0.6) * day;
	float low = 1.0 - smoothstep(0.0, 0.45, sd.y);
	col += sun_tint * low * pow(max(dot(normalize(vec3(d.x, 0.0, d.z)), normalize(vec3(sd.x, 0.0, sd.z) + 1e-4)), 0.0), 3.0)
			* (1.0 - smoothstep(0.0, 0.35, h)) * 0.35 * (1.0 - night * 0.8);
	// disque solaire
	if (!AT_CUBEMAP_PASS) {
		col += sun_tint * smoothstep(0.9994, 0.9998, cs) * 6.0 * day;
	} else {
		col += sun_tint * smoothstep(0.9990, 0.9998, cs) * 2.0 * day;
	}
	// nuages sur un plan au-dessus de la scène
	if (h > 0.0) {
		vec2 uv = d.xz / (h + 0.12) * 1.6;
		float n = fbm(uv * 0.9 + vec2(3.0, 1.0));
		float c = smoothstep(1.0 - cloud_cover, 1.0 - cloud_cover + 0.28, n);
		c *= smoothstep(0.0, 0.18, h);
		float lit = 0.75 + 0.25 * fbm(uv * 1.7 + vec2(0.3, 0.7));
		vec3 cc = cloud_color * lit + sun_tint * pow(cs, 6.0) * 0.4 * day;
		col = mix(col, cc, c * 0.85);
		// étoiles (cellules sur la sphère)
		vec3 q = floor(d * 260.0);
		float hs = fract(sin(dot(q, vec3(127.1, 311.7, 74.7))) * 43758.5453);
		float st = step(0.9975, hs) * (1.0 - c) * smoothstep(0.05, 0.3, h);
		col += vec3(st) * night * (0.5 + 0.5 * fract(hs * 97.0));
	}
	COLOR = col;
}
