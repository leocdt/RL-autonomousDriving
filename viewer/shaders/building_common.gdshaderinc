// Bâti procédural : un seul shader pour façades, toits, auvents, enseignes, portes, silos, clôtures…
// Attributs fournis par scripts/buildings.gd :
//   UV      = coordonnées de surface en mètres (u horizontal le long de la face, v = hauteur absolue
//             pour les murs, distance le long de la pente pour les toits)
//   UV2     = (style de surface, graine du bâtiment 0..1)
//   COLOR   = couleur de base (sRGB) ; alpha = variante entière / 32 (matériau de mur * 4 + type de fenêtre…)
//   CUSTOM0 = paramètres du style (trame des fenêtres, hauteurs d'étage, dimensions de porte…)
// Nuit : variable globale night_factor (0 jour, 1 nuit) -> fenêtres allumées au hasard, vitrines, enseignes.

global uniform float night_factor;

const int S_WALL = 0;
const int S_RESI = 1;
const int S_OFFICE = 2;
const int S_CURTAIN = 3;
const int S_SHOP = 4;
const int S_GRAVEL = 5;
const int S_TILES = 6;
const int S_SLATE = 7;
const int S_ZINC = 8;
const int S_CORR = 9;
const int S_WOOD = 10;
const int S_AWNING = 11;
const int S_SIGN = 12;
const int S_DOOR = 13;
const int S_HOUSE = 14;
const int S_MANSARD = 15;
const int S_BRICK = 16;
const int S_METAL = 17;
const int S_BARNDOOR = 18;
const int S_HAY = 19;
const int S_CONCRETE = 20;
const int S_RAILING = 21;
const int S_FENCE = 22;
const int S_GLASS = 23;
const int S_STONE = 24;
const int S_HEDGE = 25;

varying flat float v_style;
varying flat float v_seed;
varying flat vec4 v_par;
varying vec3 v_wpos;
varying vec3 v_wnrm;

void vertex() {
	v_style = UV2.x;
	v_seed = UV2.y;
	v_par = CUSTOM0;
	v_wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_wnrm = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

// ---------------------------------------------------------------------------------------------
// outils

float h21(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float h31(vec3 p) {
	p = fract(p * 0.1031);
	p += dot(p, p.zyx + 31.32);
	return fract((p.x + p.y) * p.z);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(h21(i), h21(i + vec2(1.0, 0.0)), f.x),
			mix(h21(i + vec2(0.0, 1.0)), h21(i + vec2(1.0, 1.0)), f.x), f.y);
}

float fbm(vec2 p) {
	return 0.5 * vnoise(p) + 0.3 * vnoise(p * 2.13 + 7.3) + 0.2 * vnoise(p * 4.37 + 1.7);
}

vec3 to_lin(vec3 c) {
	return pow(max(c, vec3(0.0)), vec3(2.2));
}

// masque anti-crénelé d'un rectangle [lo, hi]
float rect(vec2 p, vec2 lo, vec2 hi, vec2 fw) {
	vec2 e = fw * 0.75 + 1e-5;
	vec2 a = smoothstep(lo - e, lo + e, p) - smoothstep(hi - e, hi + e, p);
	return clamp(a.x, 0.0, 1.0) * clamp(a.y, 0.0, 1.0);
}

// lignes périodiques (joints) de largeur w tous les `period` ; se fond en valeur moyenne au loin
float lines(float x, float period, float w, float fwx) {
	float d = abs(fract(x / period + 0.5) - 0.5) * period;
	float e = fwx * 0.75 + 1e-5;
	float m = 1.0 - smoothstep(w * 0.5 - e, w * 0.5 + e, d);
	float fade = smoothstep(0.2, 0.55, fwx / period);
	return mix(m, min(w / period + fwx / period * 0.3, 1.0), fade);
}

// atténuation des motifs fins au loin (0 = net, 1 = complètement fondu)
float far_fade(vec2 fw, float scale) {
	return smoothstep(0.25, 0.8, max(fw.x, fw.y) / scale);
}

// ---------------------------------------------------------------------------------------------
// matériaux de mur

vec3 brick(vec2 uv, vec2 fw, vec3 base) {
	float rh = 0.075;
	float bw = 0.24;
	float row = floor(uv.y / rh);
	float x = uv.x / bw + 0.5 * mod(row, 2.0);
	float b = h21(vec2(floor(x), row));
	vec3 c = base * (0.8 + 0.35 * b);
	c = mix(c, base * vec3(0.75, 0.7, 0.68), step(0.93, b) * 0.6);
	float m = max(lines(uv.y, rh, 0.012, fw.y), lines(x * bw, bw, 0.012, fw.x));
	vec3 mortar = vec3(0.55, 0.53, 0.5);
	vec3 res = mix(c, mortar, m);
	return mix(res, mix(base, mortar, 0.18), far_fade(fw, 0.08) * 0.8);
}

// wc : 0 enduit, 1 pierre de taille, 2 brique, 3 béton (panneaux), 4 crépi rustique
vec3 wall_tex(vec2 uv, vec2 fw, vec3 base, int wc, float seed) {
	float n = fbm(uv * vec2(0.7, 1.1) + seed * 31.0);
	vec3 c = base * (0.93 + 0.12 * n);
	if (wc == 1) {
		float rowh = 0.5;
		float row = floor(uv.y / rowh);
		float off = mod(row, 2.0) * 0.6;
		float j = max(lines(uv.y, rowh, 0.02, fw.y), lines(uv.x + off, 1.2, 0.02, fw.x));
		c *= 0.95 + 0.09 * h21(vec2(floor((uv.x + off) / 1.2), row));
		c *= 1.0 - 0.16 * j;
	} else if (wc == 2) {
		c = brick(uv, fw, base);
	} else if (wc == 3) {
		float j = max(lines(uv.x, 3.0, 0.03, fw.x), lines(uv.y - 0.3, 1.5, 0.025, fw.y));
		c *= 0.95 + 0.07 * h21(vec2(floor(uv.x / 3.0), floor((uv.y - 0.3) / 1.5)));
		c *= 1.0 - 0.18 * j;
	} else if (wc == 4) {
		c *= 0.9 + 0.2 * mix(vnoise(uv * 9.0), 0.5, far_fade(fw, 0.1));
	}
	// coulures et salissures
	c *= 1.0 - 0.07 * vnoise(vec2(uv.x * 1.7 + seed * 9.0, uv.y * 0.12));
	return c;
}

// ---------------------------------------------------------------------------------------------
// vitrage : intérieur sombre + reflet du ciel (le reflet réel de l'environnement s'ajoute via ROUGHNESS)

vec3 glass_interior(float t, float r) {
	vec3 lo = mix(vec3(0.03, 0.035, 0.045), vec3(0.05, 0.045, 0.04), r);
	vec3 hi = vec3(0.10, 0.13, 0.17);
	return mix(lo, hi, t * t);
}

vec3 lamp_color(float r) {
	vec3 c = mix(vec3(1.0, 0.55, 0.24), vec3(1.0, 0.74, 0.45), fract(r * 13.17));
	if (fract(r * 29.3) < 0.08) {
		c = vec3(0.45, 0.6, 1.0);
	}
	return c;
}

// Fenêtre dans une cellule de façade. p = (x centré sur la travée, y depuis le plancher) en mètres.
// kind : 0 porte-fenêtre à la française (2 vantaux, imposte, garde-corps), 1 moderne,
//        2 fenêtre de maison (petits bois, volets), 3 lucarne
void window(vec2 p, vec2 fw, float ww, float y0, float y1, int kind, float r, float lit_r, float lit_frac,
		vec3 frame_col, bool shutters, vec3 shutter_col, bool lintel, vec3 trim,
		inout vec3 alb, inout float rough, inout vec3 emis) {
	float hw = ww * 0.5;
	bool closed = shutters && r > 0.84;
	// linteau / encadrement clair
	if (lintel) {
		float lt = rect(p, vec2(-hw - 0.1, y1), vec2(hw + 0.1, y1 + 0.18), fw);
		float sides = rect(p, vec2(-hw - 0.1, y0), vec2(hw + 0.1, y1), fw);
		alb = mix(alb, trim, max(lt, sides * 0.85));
	}
	// volets ouverts de part et d'autre
	if (shutters && !closed) {
		float sh = rect(p, vec2(-hw - hw * 0.98, y0), vec2(-hw - 0.03, y1), fw)
				+ rect(p, vec2(hw + 0.03, y0), vec2(hw + hw * 0.98, y1), fw);
		float slat = 1.0 - 0.25 * lines(p.y, 0.09, 0.025, fw.y);
		alb = mix(alb, shutter_col * slat, sh);
		rough = mix(rough, 0.7, sh);
	}
	// appui de fenêtre + son ombre portée
	float sill = rect(p, vec2(-hw - 0.08, y0 - 0.08), vec2(hw + 0.08, y0), fw);
	float sill_sh = rect(p, vec2(-hw - 0.06, y0 - 0.2), vec2(hw + 0.06, y0 - 0.08), fw);
	alb *= 1.0 - 0.3 * sill_sh;
	alb = mix(alb, trim * 1.05, sill);
	float open = rect(p, vec2(-hw, y0), vec2(hw, y1), fw);
	if (open < 0.002) {
		return;
	}
	if (closed) {
		float slat = 1.0 - 0.25 * lines(p.y, 0.09, 0.025, fw.y);
		float split = 1.0 - 0.6 * (1.0 - smoothstep(0.01, 0.01 + fw.x * 1.5, abs(p.x)));
		alb = mix(alb, shutter_col * slat * split, open);
		rough = mix(rough, 0.7, open);
		return;
	}
	float f = (kind == 1) ? 0.05 : 0.065;
	float gl = rect(p, vec2(-hw + f, y0 + f), vec2(hw - f, y1 - f), fw);
	float bw = 0.022;
	float bars = 0.0;
	if (kind == 0 || kind == 2) {
		bars = max(bars, 1.0 - smoothstep(bw, bw + fw.x * 1.5, abs(p.x)));
		float ty = mix(y0, y1, 0.78);
		if (kind == 0) {
			bars = max(bars, 1.0 - smoothstep(bw, bw + fw.y * 1.5, abs(p.y - ty)));
		} else {
			float yy = (p.y - y0) / (y1 - y0);
			bars = max(bars, (1.0 - smoothstep(0.014, 0.014 + fw.y * 1.5, abs(fract(yy * 3.0 + 0.5) - 0.5) * (y1 - y0) / 3.0)) * step(0.05, yy) * step(yy, 0.95));
		}
	} else if (kind == 1) {
		bars = max(bars, 1.0 - smoothstep(bw, bw + fw.x * 1.5, abs(p.x - hw * 0.3)));
	} else {
		bars = max(bars, 1.0 - smoothstep(bw, bw + fw.x * 1.5, abs(p.x)));
	}
	bars *= gl;
	float t = clamp((p.y - y0) / max(y1 - y0, 0.01), 0.0, 1.0);
	vec3 inside = glass_interior(t, fract(r * 5.3));
	// rideaux, stores, voilages
	float cr = fract(r * 7.13);
	vec3 cur = mix(vec3(0.72, 0.66, 0.55), vec3(0.86, 0.85, 0.82), fract(r * 3.71));
	float cm = 0.0;
	if (cr < 0.3) {
		cm = smoothstep(0.55, 0.6, abs(p.x) / hw);
	} else if (cr < 0.5) {
		cm = step(1.0 - fract(r * 11.3) * 0.7, t);
	} else if (cr < 0.6) {
		cm = 0.6;
	}
	inside = mix(inside, cur * 0.32, cm);
	// ombre de l'embrasure en haut et sur un côté
	inside *= 1.0 - 0.55 * smoothstep(y1 - f - 0.22, y1 - f, p.y);
	inside *= 1.0 - 0.3 * smoothstep(-hw + f + 0.12, -hw + f, p.x);
	vec3 c = mix(frame_col, inside, gl * (1.0 - bars));
	alb = mix(alb, c, open);
	rough = mix(rough, mix(0.55, 0.06, gl * (1.0 - bars)), open);
	// éclairage de nuit
	float lit = step(lit_r, lit_frac) * night_factor;
	float k = (0.3 + 0.4 * fract(lit_r * 5.71)) * mix(1.0, 0.75, cm);
	vec3 lamp = lamp_color(lit_r);
	// gradient : plafond éclairé, bas plus sombre
	emis += lamp * k * lit * gl * (1.0 - bars) * (0.65 + 0.35 * t) * mix(vec3(1.0), cur * 1.2, cm * 0.6);
	// garde-corps en fer forgé devant les portes-fenêtres
	if (kind == 0) {
		float gh = 0.95;
		float top = rect(p, vec2(-hw, y0 + gh - 0.05), vec2(hw, y0 + gh), fw);
		float bars_v = lines(p.x + hw, 0.11, 0.022, fw.x) * rect(p, vec2(-hw, y0), vec2(hw, y0 + gh), fw);
		float ring = 1.0 - smoothstep(0.012, 0.012 + fw.y * 1.5, abs(length(vec2(fract((p.x + hw) / 0.22) - 0.5, (p.y - y0 - gh * 0.55) / 0.22)) - 0.32) * 0.22);
		ring *= rect(p, vec2(-hw, y0 + gh * 0.35), vec2(hw, y0 + gh * 0.75), fw);
		float iron = max(max(top, bars_v), ring);
		alb = mix(alb, vec3(0.025, 0.025, 0.028), iron * 0.9);
		rough = mix(rough, 0.5, iron);
	}
}

// porte en bois à panneaux (p.x centré, p.y depuis le seuil)
void wood_door(vec2 p, vec2 fw, float dw, float dh, vec3 wood, bool glazed, inout vec3 alb, inout float rough, inout vec3 emis) {
	float hw = dw * 0.5;
	float m = rect(p, vec2(-hw, 0.0), vec2(hw, dh), fw);
	if (m < 0.002) {
		return;
	}
	vec3 c = wood * (0.9 + 0.1 * vnoise(vec2(p.x * 3.0, p.y * 25.0)));
	// panneaux en creux
	float leaf = (dw > 1.3) ? hw : dw;
	float lx = (dw > 1.3) ? abs(p.x) : p.x + hw;
	float pan = rect(vec2(lx, p.y), vec2(0.12, 0.15), vec2(leaf - 0.12, dh * 0.45), fw)
			+ rect(vec2(lx, p.y), vec2(0.12, dh * 0.52), vec2(leaf - 0.12, dh - 0.15), fw);
	float edge = pan - rect(vec2(lx, p.y), vec2(0.16, 0.19), vec2(leaf - 0.16, dh * 0.45 - 0.04), fw)
			- rect(vec2(lx, p.y), vec2(0.16, dh * 0.52 + 0.04), vec2(leaf - 0.16, dh - 0.19), fw);
	c *= 1.0 - 0.35 * clamp(edge, 0.0, 1.0);
	if (glazed) {
		float g = rect(vec2(lx, p.y), vec2(0.18, dh * 0.56), vec2(leaf - 0.18, dh - 0.2), fw);
		c = mix(c, glass_interior(0.6, 0.3), g);
		rough = mix(rough, 0.1, g * m);
		emis += vec3(1.0, 0.65, 0.35) * 0.4 * g * m * night_factor;
	}
	// séparation des vantaux + poignée
	if (dw > 1.3) {
		c *= 1.0 - 0.5 * (1.0 - smoothstep(0.012, 0.012 + fw.x * 1.5, abs(p.x)));
	}
	float knob = 1.0 - smoothstep(0.03, 0.03 + fw.x * 1.5, length(vec2(abs(p.x) - (dw > 1.3 ? 0.09 : hw - 0.12), p.y - 1.0)));
	c = mix(c, vec3(0.75, 0.62, 0.3), knob);
	// cadre
	float fr = m - rect(p, vec2(-hw + 0.05, 0.0), vec2(hw - 0.05, dh - 0.05), fw);
	c = mix(c, wood * 0.6, clamp(fr, 0.0, 1.0));
	alb = mix(alb, c, m);
	rough = mix(rough, 0.6, m * 0.5);
}

// ---------------------------------------------------------------------------------------------
// rez-de-chaussée commercial : vitrines, portes, rideaux métalliques, entrée d'immeuble

void shopfront(vec2 uv, vec2 fw, vec3 base, float seed, vec4 par, inout vec3 alb, inout float rough, inout float metal, inout vec3 emis) {
	float uw = par.x;
	float door_i = par.z;
	float ui = floor(uv.x / uw);
	float x = uv.x - ui * uw;
	float r = h21(vec2(ui + 3.0, seed * 97.0));
	float r2 = h21(vec2(ui * 1.7, seed * 53.0 + 4.0));
	alb = wall_tex(uv, fw, base, 1, seed);
	// soubassement en pierre plus sombre
	alb *= 1.0 - 0.15 * (1.0 - smoothstep(0.32, 0.34, uv.y));
	if (abs(ui - door_i) < 0.5) {
		// entrée d'immeuble : porte cochère en bois, encadrement en pierre, imposte vitrée
		vec2 p = vec2(x - uw * 0.5, uv.y);
		float dw = min(1.8, uw - 1.0);
		float dh = 2.75;
		float frame = rect(p, vec2(-dw * 0.5 - 0.3, 0.0), vec2(dw * 0.5 + 0.3, dh + 0.35), fw);
		alb = mix(alb, base * 1.15, frame);
		vec3 woods[4] = vec3[4](vec3(0.10, 0.16, 0.12), vec3(0.22, 0.12, 0.07), vec3(0.08, 0.09, 0.14), vec3(0.30, 0.08, 0.07));
		vec3 wood = woods[int(r2 * 3.99)];
		wood_door(p, fw, dw, dh - 0.6, wood, false, alb, rough, emis);
		float tr = rect(p, vec2(-dw * 0.5, dh - 0.55), vec2(dw * 0.5, dh), fw);
		float trb = lines(p.x, 0.3, 0.025, fw.x);
		alb = mix(alb, mix(glass_interior(0.7, 0.2), wood, trb), tr);
		rough = mix(rough, 0.1, tr);
		emis += vec3(1.0, 0.7, 0.4) * 0.5 * tr * (1.0 - trb) * night_factor;
		return;
	}
	vec3 paints[6] = vec3[6](vec3(0.06, 0.12, 0.09), vec3(0.03, 0.04, 0.06), vec3(0.25, 0.04, 0.04), vec3(0.06, 0.09, 0.2), vec3(0.33, 0.31, 0.28), vec3(0.18, 0.1, 0.05));
	vec3 paint = paints[int(r2 * 5.99)];
	float x0 = 0.3;
	float x1 = uw - 0.3;
	if (r < 0.13) {
		// commerce fermé : rideau métallique baissé
		float m = rect(vec2(x, uv.y), vec2(x0, 0.0), vec2(x1, 2.8), fw);
		float rib = 0.82 + 0.18 * (1.0 - lines(uv.y, 0.11, 0.03, fw.y));
		vec3 steel = vec3(0.36, 0.37, 0.38) * rib * (0.9 + 0.2 * vnoise(uv * vec2(0.8, 3.0)));
		alb = mix(alb, steel, m);
		rough = mix(rough, 0.45, m);
		metal = mix(metal, 0.6, m);
		float box = rect(vec2(x, uv.y), vec2(x0, 2.8), vec2(x1, 3.05), fw);
		alb = mix(alb, steel * 0.7, box);
		return;
	}
	// vitrine : soubassement peint, châssis, porte de la boutique d'un côté
	float frame = rect(vec2(x, uv.y), vec2(x0, 0.0), vec2(x1, 2.75), fw);
	alb = mix(alb, paint, frame);
	rough = mix(rough, 0.5, frame);
	float door_left = step(0.5, fract(r * 9.1));
	float dx0 = door_left > 0.5 ? x0 + 0.1 : x1 - 1.15;
	float dx1 = dx0 + 1.05;
	float door_g = rect(vec2(x, uv.y), vec2(dx0 + 0.08, 0.05), vec2(dx1 - 0.08, 2.3), fw);
	float win_l = door_left > 0.5 ? dx1 + 0.1 : x0 + 0.1;
	float win_r = door_left > 0.5 ? x1 - 0.1 : dx0 - 0.1;
	float win_g = rect(vec2(x, uv.y), vec2(win_l, 0.5), vec2(win_r, 2.62), fw);
	// meneaux de la vitrine
	float nmul = max(1.0, floor((win_r - win_l) / 1.6 + 0.5));
	float mw = (win_r - win_l) / nmul;
	float mul = (1.0 - smoothstep(0.025, 0.025 + fw.x * 1.5, abs(fract((x - win_l) / mw + 0.5) - 0.5) * mw)) * step(win_l + 0.1, x) * step(x, win_r - 0.1);
	float glass = max(door_g, win_g) * (1.0 - mul * win_g);
	// intérieur selon le type de commerce : épicerie/librairie, café, boutique
	float kr = fract(r * 5.3);
	vec3 back = mix(vec3(0.2, 0.15, 0.11), vec3(0.16, 0.16, 0.155), step(0.5, fract(r * 2.9)));
	vec3 interior = back;
	if (kr < 0.4) {
		float shelf_y = fract(uv.y / 0.5);
		vec2 item = vec2(floor(uv.x / 0.21), floor(uv.y / 0.5));
		float ir = h21(item + seed * 11.0);
		vec3 prod = mix(vec3(0.42, 0.36, 0.3), vec3(fract(ir * 3.1), fract(ir * 5.7), fract(ir * 7.3)), 0.35);
		float shelves = step(uv.y, 2.1) * step(0.45, uv.y);
		interior = mix(back, prod * 0.32, step(0.2, shelf_y) * step(ir, 0.8) * shelves);
		interior = mix(interior, back * 0.45, (1.0 - step(0.2, shelf_y)) * shelves);
	} else if (kr < 0.7) {
		float tx = fract(uv.x / 1.6);
		vec2 fs = vec2(fw.x / 1.6, fw.y);
		float table = rect(vec2(tx, uv.y), vec2(0.25, 0.72), vec2(0.75, 0.79), fs)
				+ rect(vec2(tx, uv.y), vec2(0.47, 0.0), vec2(0.53, 0.75), fs)
				+ rect(vec2(tx, uv.y), vec2(0.06, 0.0), vec2(0.12, 0.95), fs)
				+ rect(vec2(tx, uv.y), vec2(0.88, 0.0), vec2(0.94, 0.95), fs);
		interior = mix(back * 1.15, back * 0.3, clamp(table, 0.0, 1.0));
		float lamp = 1.0 - smoothstep(0.06, 0.1, length(vec2((tx - 0.5) * 1.6, uv.y - 2.3)));
		interior += vec3(1.0, 0.75, 0.45) * lamp * 0.6;
	} else {
		interior = back * 1.5;
		float mx = fract(uv.x / 1.3);
		vec2 fs = vec2(fw.x / 1.3, fw.y);
		float man = rect(vec2(mx, uv.y), vec2(0.42, 0.35), vec2(0.58, 1.55), fs)
				+ (1.0 - smoothstep(0.07, 0.09, length(vec2((mx - 0.5) * 1.3, uv.y - 1.68))));
		interior = mix(interior, back * 0.35, clamp(man, 0.0, 1.0) * step(0.45, h21(vec2(floor(uv.x / 1.3), seed))));
	}
	interior *= mix(0.55, 1.0, smoothstep(0.4, 2.0, uv.y));
	interior = mix(interior, vec3(0.05, 0.05, 0.05), door_g * 0.5);
	// reflet diagonal sur la vitre
	float streak = 1.0 - smoothstep(0.05, 0.2, abs(fract((x + uv.y * 0.8) / 2.6 + r) - 0.5));
	interior += vec3(0.05, 0.06, 0.07) * streak;
	float tsky = smoothstep(0.5, 2.6, uv.y);
	vec3 gcol = interior + vec3(0.05, 0.07, 0.09) * tsky;
	alb = mix(alb, gcol, glass);
	rough = mix(rough, 0.05, glass);
	metal = mix(metal, 0.0, glass);
	float lit = step(0.18, fract(r * 3.3));
	vec3 light = mix(vec3(1.0, 0.82, 0.6), vec3(0.95, 0.97, 1.0), step(0.7, fract(r * 17.0)));
	emis += (interior * 1.8 + light * 0.18) * glass * lit * (0.04 + 0.9 * night_factor);
}

// enseigne : bandeau coloré avec un faux lettrage (allumé la nuit)
void sign_band(vec2 uv, vec2 fw, vec3 base, float seed, int variant, vec4 par, inout vec3 alb, inout float rough, inout vec3 emis) {
	float len = par.x;
	float y0 = par.y;
	float y1 = par.z;
	float v = (uv.y - y0) / max(y1 - y0, 0.01);
	alb = base;
	rough = 0.35;
	// liseré
	float border = 1.0 - rect(vec2(uv.x, uv.y), vec2(0.04, y0 + 0.04), vec2(len - 0.04, y1 - 0.04), fw);
	alb = mix(alb, base * 0.55, border);
	// lettres : grille 3x5 aléatoire, mots séparés par des espaces
	float lh = (y1 - y0) * 0.52;
	float lw = lh * 0.62;
	float pitch = lw * 1.3;
	float tlen = min(len * 0.75, floor(len * 0.75 / pitch) * pitch);
	float x0 = (len - tlen) * 0.5;
	float lx = uv.x - x0;
	float li = floor(lx / pitch);
	float fx = (lx - li * pitch) / lw;
	float fy = (uv.y - (y0 + (y1 - y0 - lh) * 0.5)) / lh;
	float rs = h21(vec2(li, seed * 71.0 + float(variant)));
	float space = step(0.86, rs);
	vec3 ink = (dot(base, vec3(0.33)) > 0.35) ? vec3(0.05, 0.05, 0.06) : mix(vec3(0.96, 0.95, 0.9), vec3(1.0, 0.82, 0.35), step(0.6, fract(seed * 13.0)));
	float letter = 0.0;
	if (lx >= 0.0 && lx <= tlen && fx < 1.0 && fy > 0.0 && fy < 1.0 && space < 0.5) {
		vec2 cell = floor(vec2(fx * 3.0, fy * 5.0));
		float bit = step(0.38, h21(cell + vec2(li * 7.0, seed * 19.0)));
		// lettres pleines sur les bords pour une silhouette lisible
		if (cell.x == 0.0 || cell.y == 0.0 || cell.y == 4.0) {
			bit = max(bit, step(0.25, h21(cell + vec2(li * 3.0, 5.0))));
		}
		letter = bit;
	}
	float fade = far_fade(fw, lw * 0.5);
	letter = mix(letter, 0.35 * step(0.0, lx) * step(lx, tlen) * step(0.0, fy) * step(fy, 1.0), fade);
	alb = mix(alb, ink, letter);
	emis += (ink * 1.3 * letter + base * 0.1) * night_factor;
}

// ---------------------------------------------------------------------------------------------
// toitures

vec3 tiles(vec2 uv, vec2 fw, vec3 base, float seed) {
	float rowh = 0.3;
	float tw = 0.22;
	float row = floor(uv.y / rowh);
	float fy = fract(uv.y / rowh);
	float ux = uv.x / tw + 0.5 * mod(row, 2.0);
	float fx = fract(ux);
	float var = h21(vec2(floor(ux), row) + seed);
	vec3 c = base * (0.82 + 0.32 * var);
	float curve = 0.72 + 0.28 * sin(fx * 3.14159);
	float sh = 1.0 - 0.4 * smoothstep(0.7, 1.0, fy);
	float detail = mix(curve * sh, 0.8, far_fade(fw, 0.12));
	c = mix(c, base, far_fade(fw, 0.12) * 0.7);
	// mousse et salissures
	c = mix(c, c * vec3(0.7, 0.75, 0.55), smoothstep(0.55, 0.85, fbm(uv * 0.45 + seed * 7.0)) * 0.6);
	return c * detail;
}

vec3 slate(vec2 uv, vec2 fw, vec3 base, float seed) {
	float rowh = 0.2;
	float tw = 0.3;
	float row = floor(uv.y / rowh);
	float ux = uv.x / tw + 0.5 * mod(row, 2.0);
	float var = h21(vec2(floor(ux), row) + seed);
	vec3 c = base * (0.86 + 0.24 * var);
	float j = max(lines(uv.y, rowh, 0.02, fw.y), lines(ux * tw, tw, 0.015, fw.x) * 0.7);
	float sh = 1.0 - 0.25 * smoothstep(0.75, 1.0, fract(uv.y / rowh));
	c = mix(c * sh, base * 0.9, far_fade(fw, 0.1) * 0.8);
	return c * (1.0 - 0.3 * j);
}

vec3 zinc(vec2 uv, vec2 fw, vec3 base) {
	float s = lines(uv.x, 0.5, 0.04, fw.x);
	float s2 = lines(uv.x + 0.035, 0.5, 0.03, fw.x);
	vec3 c = base * (0.94 + 0.1 * vnoise(vec2(uv.x * 2.0, uv.y * 0.3)));
	return c * (1.0 + 0.25 * s - 0.25 * s2);
}

// ---------------------------------------------------------------------------------------------

void fragment() {
	vec2 uv = UV;
	vec2 fw = fwidth(uv);
	int style = int(v_style + 0.5);
	float seed = v_seed;
	int variant = int(floor(COLOR.a * 32.0));
	vec3 base = to_lin(COLOR.rgb);
	vec3 alb = base;
	float rough = 0.88;
	float metal = 0.0;
	float spec = 0.5;
	vec3 emis = vec3(0.0);
	float face = dot(v_wnrm, vec3(1.0, 3.0, 7.0));
	float alpha = 1.0;

	switch (style) {
	case S_WALL: {
		alb = wall_tex(uv, fw, base, variant / 4, seed);
		break;
	}
	case S_RESI: {
		// façade d'immeuble : travées de largeur bay, étages de hauteur fh au-dessus de gf, rien au-dessus de top
		float bay = v_par.x;
		float fh = v_par.y;
		float gf = v_par.z;
		float top = v_par.w;
		int wc = variant / 4;
		int kind = variant - wc * 4;
		alb = wall_tex(uv, fw, base, wc, seed);
		if (uv.y < gf) {
			// rez-de-chaussée sur les faces secondaires : refends horizontaux + soupiraux
			float g = lines(uv.y, 0.55, 0.05, fw.y) * step(0.3, uv.y);
			alb *= 1.0 - 0.25 * g;
			float ci = floor(uv.x / bay);
			vec2 p = vec2(uv.x - (ci + 0.5) * bay, uv.y);
			float rr = h31(vec3(ci, 0.0, seed * 91.0 + face));
			if (rr < 0.6 && gf > 2.5) {
				window(p, fw, bay * 0.4, gf - 2.0, gf - 0.7, 1, rr, rr, 0.25, vec3(0.2), false, vec3(0.0), false, base * 1.1, alb, rough, emis);
			}
		} else if (uv.y < top) {
			float ci = floor(uv.x / bay);
			float fi = floor((uv.y - gf) / fh);
			vec2 p = vec2(uv.x - (ci + 0.5) * bay, uv.y - gf - fi * fh);
			float rr = h31(vec3(ci, fi, seed * 91.0 + face));
			float lr = h31(vec3(ci * 1.3, fi * 2.1, seed * 37.0 + face * 1.7));
			float ww = bay * mix(0.42, 0.55, fract(seed * 7.7));
			float y0 = (kind == 0) ? 0.12 : 0.88;
			float y1 = fh - ((kind == 0) ? 0.42 : 0.5);
			vec3 frame = (fract(seed * 5.3) < 0.7) ? vec3(0.85, 0.84, 0.8) : vec3(0.12, 0.12, 0.13);
			if (kind == 0) {
				frame = vec3(0.82, 0.8, 0.75);
			}
			bool lintel = (wc == 2) || (wc == 0 && fract(seed * 3.9) < 0.4);
			vec3 trim = (wc == 2) ? vec3(0.62, 0.6, 0.56) : base * 1.12;
			bool shut = false;
			vec3 sc = vec3(0.0);
			if (kind == 2) {
				vec3 shc[5] = vec3[5](vec3(0.20, 0.35, 0.25), vec3(0.25, 0.38, 0.55), vec3(0.85, 0.84, 0.8), vec3(0.55, 0.6, 0.6), vec3(0.42, 0.25, 0.14));
				sc = to_lin(shc[int(fract(seed * 4.1) * 4.99)]);
				shut = true;
				ww = min(ww, 1.1);
				y0 = 0.8;
				y1 = min(fh - 0.45, 2.3);
			}
			window(p, fw, ww, y0, y1, kind, rr, lr, 0.38 * (0.45 + 1.1 * fract(seed * 13.7)), frame, shut, sc, lintel, trim, alb, rough, emis);
			// bandeau d'étage discret
			float band = rect(vec2(0.0, uv.y - gf - fi * fh), vec2(-1.0, -0.06), vec2(1.0, 0.06), fw);
			if (wc == 1 || wc == 3) {
				alb = mix(alb, base * 1.08, band * 0.8);
			}
		}
		break;
	}
	case S_HOUSE: {
		// façade de maison : fenêtres à petits bois, volets, porte (travée door_bay au rez-de-chaussée)
		float bay = v_par.x;
		float fh = v_par.y;
		float door_bay = v_par.z;
		float top = v_par.w;
		int wc = variant / 4;
		alb = wall_tex(uv, fw, base, wc, seed);
		// soubassement
		float plinth = 1.0 - smoothstep(0.42, 0.44, uv.y);
		alb = mix(alb, base * vec3(0.62, 0.6, 0.58), plinth);
		float ci = floor(uv.x / bay);
		float fi = floor(uv.y / fh);
		float nfl = floor((top + 0.05) / fh);
		vec2 p = vec2(uv.x - (ci + 0.5) * bay, uv.y - fi * fh);
		float rr = h31(vec3(ci, fi, seed * 91.0 + face));
		float lr = h31(vec3(ci * 1.3, fi * 2.1, seed * 37.0 + face * 1.7));
		vec3 shut[6] = vec3[6](vec3(0.20, 0.35, 0.25), vec3(0.25, 0.38, 0.55), vec3(0.85, 0.84, 0.8), vec3(0.42, 0.25, 0.14), vec3(0.55, 0.6, 0.6), vec3(0.55, 0.2, 0.15));
		vec3 sc = to_lin(shut[int(fract(seed * 4.1) * 5.99)]);
		bool shutters = fract(seed * 2.3) < 0.8;
		if (fi < nfl) {
			if (fi == 0.0 && abs(ci - door_bay) < 0.5) {
				vec3 woods[4] = vec3[4](vec3(0.3, 0.15, 0.07), vec3(0.12, 0.2, 0.14), vec3(0.15, 0.2, 0.32), vec3(0.42, 0.1, 0.08));
				vec3 wd = to_lin(woods[int(fract(seed * 6.7) * 3.99)] * 1.6);
				float frame = rect(p, vec2(-0.62, 0.0), vec2(0.62, 2.32), fw);
				alb = mix(alb, base * 1.15, frame * 0.8);
				wood_door(p, fw, 1.0, 2.2, wd, fract(seed * 8.3) < 0.5, alb, rough, emis);
			} else {
				float ww = min(bay * 0.42, 1.05);
				float y0 = (fi == 0.0) ? 0.9 : 0.75;
				window(p, fw, ww, y0, y0 + 1.3, 2, rr, lr, 0.45 * (0.5 + fract(seed * 13.7)), vec3(0.86, 0.85, 0.82), shutters, sc, fract(seed * 9.1) < 0.5, base * 1.15, alb, rough, emis);
				// jardinière fleurie sous certaines fenêtres
				if (fract(rr * 17.3) < 0.4 && fract(seed * 5.9) < 0.7) {
					float hw = ww * 0.5;
					float box = rect(p, vec2(-hw, y0 - 0.34), vec2(hw, y0 - 0.1), fw);
					vec3 pot = (fract(seed * 7.7) < 0.5) ? vec3(0.45, 0.17, 0.08) : vec3(0.28, 0.18, 0.1);
					alb = mix(alb, pot, box);
					vec2 q = vec2(p.x, p.y - (y0 - 0.1));
					float bush = rect(q, vec2(-hw + 0.03, 0.0), vec2(hw - 0.03, 0.12 + 0.08 * vnoise(vec2(q.x * 9.0, rr * 7.0))), fw);
					float dots = step(0.62, vnoise(q * 28.0 + rr * 31.0));
					vec3 fl[4] = vec3[4](vec3(0.75, 0.05, 0.06), vec3(0.85, 0.3, 0.55), vec3(0.9, 0.88, 0.85), vec3(0.85, 0.45, 0.05));
					vec3 fc = fl[int(fract(rr * 23.1) * 3.99)];
					vec3 leaves = vec3(0.06, 0.16, 0.04) * (0.7 + 0.6 * vnoise(q * 20.0));
					alb = mix(alb, mix(leaves, fc, dots * (1.0 - far_fade(fw, 0.06) * 0.5)), bush);
					rough = mix(rough, 0.9, max(box, bush));
				}
			}
		}
		break;
	}
	case S_OFFICE: {
		// bureaux : fenêtres en bandeaux continus, allèges pleines, meneaux réguliers
		float mul = v_par.x;
		float fh = v_par.y;
		float gf = v_par.z;
		float top = v_par.w;
		vec3 tints[4] = vec3[4](vec3(0.30, 0.42, 0.52), vec3(0.26, 0.40, 0.36), vec3(0.42, 0.36, 0.28), vec3(0.34, 0.37, 0.42));
		vec3 tint = tints[int(fract(seed * 3.7) * 3.99)];
		alb = base * (0.95 + 0.08 * vnoise(uv * 0.5));
		rough = 0.6;
		if (uv.y < gf) {
			// hall vitré
			float g = rect(vec2(0.0, uv.y), vec2(-1.0, 0.35), vec2(1.0, gf - 0.45), fw);
			float m = lines(uv.x, mul, 0.08, fw.x);
			float gg = g * (1.0 - m);
			alb = mix(alb, tint * 0.35, gg);
			alb = mix(alb, vec3(0.12), g * m);
			rough = mix(rough, 0.05, gg);
			metal = mix(metal, 0.4, gg);
			emis += vec3(1.0, 0.85, 0.65) * gg * (0.03 + 0.55 * night_factor);
		} else if (uv.y < top) {
			float fi = floor((uv.y - gf) / fh);
			float y = uv.y - gf - fi * fh;
			float g = rect(vec2(0.0, y), vec2(-1.0, 0.95), vec2(1.0, fh - 0.32), fw);
			float m = lines(uv.x, mul, 0.07, fw.x);
			float gg = g * (1.0 - m);
			float ci = floor(uv.x / (mul * 3.0));
			float lr = h31(vec3(ci, fi, seed * 13.0 + face));
			// étages entiers allumés ou éteints, puis quelques zones par étage
			float floor_on = step(h21(vec2(fi, seed * 29.0 + face)), 0.55);
			lr = mix(1.0, lr, floor_on);
			float t = (y - 0.95) / (fh - 1.27);
			float pane = h31(vec3(floor(uv.x / mul), fi, seed));
			alb = mix(alb, tint * (0.75 + 0.3 * t) * (0.85 + 0.25 * pane), gg);
			alb = mix(alb, base * 0.5, g * m);
			rough = mix(rough, 0.06 + 0.06 * pane, gg);
			metal = mix(metal, 0.85, gg);
			float lit = step(lr, 0.7) * night_factor;
			vec3 lc = mix(vec3(0.85, 0.9, 1.0), vec3(1.0, 0.82, 0.6), step(0.6, fract(lr * 3.3)));
			emis += lc * (0.12 + 0.12 * fract(lr * 7.0)) * lit * gg * (0.55 + 0.45 * t);
			// ligne de dalle sous l'allège
			alb *= 1.0 - 0.2 * rect(vec2(0.0, y), vec2(-1.0, 0.0), vec2(1.0, 0.06), fw);
		}
		break;
	}
	case S_CURTAIN: {
		// mur-rideau : vitrage toute hauteur, nez de dalle et meneaux
		float mul = v_par.x;
		float fh = v_par.y;
		float gf = v_par.z;
		float top = v_par.w;
		vec3 tint = mix(base, vec3(0.32, 0.45, 0.55), 0.6);
		float fi = floor((uv.y - gf) / fh);
		float y = uv.y - gf - fi * fh;
		float slab = 1.0 - rect(vec2(0.0, y), vec2(-1.0, 0.18), vec2(1.0, fh - 0.12), fw);
		if (uv.y < gf) {
			slab = 1.0 - rect(vec2(0.0, uv.y), vec2(-1.0, 0.3), vec2(1.0, gf - 0.3), fw);
			y = uv.y;
			fi = -1.0;
		}
		if (uv.y > top) {
			slab = 1.0;
		}
		float m = max(lines(uv.x, mul, 0.07, fw.x), lines(uv.x, mul * 2.0, 0.12, fw.x));
		float gg = (1.0 - slab) * (1.0 - m);
		float ci = floor(uv.x / (mul * 3.0));
		float lr = h31(vec3(ci, fi, seed * 17.0 + face));
		lr = mix(1.0, lr, step(h21(vec2(fi, seed * 31.0 + face)), 0.55));
		float t = clamp(y / fh, 0.0, 1.0);
		float pane = h31(vec3(floor(uv.x / mul), fi, seed));
		// nez de dalle et meneaux en aluminium clair ; vitrage teinté, quelques stores intérieurs
		vec3 alu = mix(base, vec3(0.62, 0.64, 0.66), 0.6);
		alb = mix(alu * 0.75, alu, slab);
		float blind = step(0.78, pane) * step(1.0 - fract(pane * 7.3) * 0.6, t);
		vec3 gl = tint * (0.7 + 0.45 * pane) * (0.85 + 0.25 * t);
		gl = mix(gl, vec3(0.55, 0.55, 0.52), blind * 0.6);
		alb = mix(alb, gl, gg);
		rough = mix(0.45, 0.05 + 0.08 * pane, gg);
		metal = mix(0.6, 0.75, gg);
		float lit = step(lr, 0.7) * night_factor;
		vec3 lc = mix(vec3(0.85, 0.9, 1.0), vec3(1.0, 0.82, 0.6), step(0.6, fract(lr * 3.3)));
		emis += lc * (0.12 + 0.12 * fract(lr * 7.0)) * lit * gg * (1.0 - blind * 0.4);
		break;
	}
	case S_SHOP: {
		shopfront(uv, fw, base, seed, v_par, alb, rough, metal, emis);
		break;
	}
	case S_SIGN: {
		sign_band(uv, fw, base, seed, variant, v_par, alb, rough, emis);
		break;
	}
	case S_AWNING: {
		// store en toile à rayures (variante 1 : uni) ; dessous plus sombre (toile éclairée par transparence)
		float w = 0.27;
		float s = smoothstep(-fw.x, fw.x, abs(fract(uv.x / (2.0 * w)) - 0.5) - 0.25);
		s = mix(s, 0.5, far_fade(fw, w));
		vec3 cream = vec3(0.86, 0.83, 0.74);
		alb = (variant == 1) ? base : mix(base, cream, s);
		alb *= 0.92 + 0.08 * vnoise(uv * vec2(1.0, 6.0));
		if (v_wnrm.y < -0.2) {
			alb *= 0.6;
		}
		rough = 0.95;
		break;
	}
	case S_GRAVEL: {
		float n = mix(h21(floor(uv * 18.0)), 0.5, far_fade(fw, 0.06));
		alb = base * (0.82 + 0.3 * n) * (0.85 + 0.25 * fbm(uv * 0.25 + seed * 5.0));
		// joints d'étanchéité / dalles
		alb *= 1.0 - 0.1 * max(lines(uv.x, 4.0, 0.06, fw.x), lines(uv.y, 4.0, 0.06, fw.y));
		rough = 0.95;
		break;
	}
	case S_TILES: {
		alb = tiles(uv, fw, base, seed);
		rough = 0.8;
		break;
	}
	case S_SLATE: {
		alb = slate(uv, fw, base, seed);
		rough = 0.55;
		break;
	}
	case S_ZINC: {
		alb = zinc(uv, fw, base);
		rough = 0.5;
		metal = 0.25;
		break;
	}
	case S_MANSARD: {
		// brisis du toit mansardé (ardoise / zinc) avec lucarnes alignées sur les travées
		float bay = v_par.x;
		float slen = v_par.y;
		float flen = v_par.z;
		float ins = v_par.w;
		alb = (variant == 1) ? zinc(uv, fw, base) : slate(uv, fw, base, seed);
		rough = (variant == 1) ? 0.5 : 0.55;
		metal = (variant == 1) ? 0.25 : 0.0;
		float ci = floor(uv.x / bay);
		float cx = (ci + 0.5) * bay;
		if (cx > ins + 0.8 && cx < flen - ins - 0.8 && slen > 2.0) {
			vec2 p = vec2(uv.x - cx, uv.y);
			float ww = min(bay * 0.42, 1.0);
			float y0 = 0.45;
			float y1 = min(slen - 0.7, 1.85);
			// jouées de la lucarne + fronton
			float body = rect(p, vec2(-ww * 0.5 - 0.18, y0 - 0.12), vec2(ww * 0.5 + 0.18, y1 + 0.1), fw);
			float ped = (1.0 - smoothstep(0.0, fw.y * 1.5 + 0.001, p.y - (y1 + 0.1) - (ww * 0.5 + 0.3 - abs(p.x)) * 0.55)) * step(y1 + 0.1, p.y) * step(abs(p.x), ww * 0.5 + 0.3);
			vec3 stone = vec3(0.78, 0.74, 0.66);
			alb = mix(alb, stone, max(body, ped));
			metal *= 1.0 - max(body, ped);
			float rr = h31(vec3(ci, 9.0, seed * 91.0 + face));
			float lr = h31(vec3(ci * 1.3, 9.0, seed * 37.0 + face));
			window(p, fw, ww, y0, y1, 3, rr, lr, 0.35, vec3(0.85, 0.84, 0.8), false, vec3(0.0), false, stone, alb, rough, emis);
		}
		break;
	}
	case S_CORR: {
		// tôle ondulée (ondes dans le sens de la pente), coulures de rouille
		float s = sin(uv.x * 6.2832 / 0.13);
		float sh = mix(0.86 + 0.16 * s, 0.86, far_fade(fw, 0.13));
		alb = base * sh;
		float rust = smoothstep(0.55, 0.85, fbm(uv * vec2(0.6, 0.35) + seed * 17.0)) * ((variant == 1 || fract(seed * 3.3) < 0.5) ? 1.0 : 0.0);
		alb = mix(alb, vec3(0.2, 0.08, 0.03), rust * 0.6);
		alb *= 1.0 - 0.12 * vnoise(vec2(uv.x * 2.5, uv.y * 0.4));
		rough = mix(0.45, 0.85, rust);
		metal = mix(0.55, 0.1, rust);
		break;
	}
	case S_WOOD: {
		// bardage vertical en planches + couvre-joints ; variante 1 : soubassement béton
		float bw = 0.2;
		float bi = floor(uv.x / bw);
		float r = h21(vec2(bi, seed * 7.0));
		float grain = mix(vnoise(vec2(uv.x * 30.0, uv.y * 1.2 + bi * 3.0)), 0.5, far_fade(fw, 0.05));
		alb = base * (0.8 + 0.3 * r) * (0.88 + 0.2 * grain);
		float gap = lines(uv.x, bw, 0.03, fw.x);
		alb *= 1.0 - 0.45 * gap;
		alb *= 1.0 - 0.12 * vnoise(vec2(uv.x * 0.5, uv.y * 0.3 + seed * 5.0));
		if (variant == 1) {
			float pl = 1.0 - smoothstep(0.48, 0.5, uv.y);
			alb = mix(alb, vec3(0.32, 0.31, 0.29) * (0.9 + 0.15 * fbm(uv * 2.0)), pl);
		}
		rough = 0.9;
		break;
	}
	case S_BRICK: {
		alb = brick(uv, fw, base);
		rough = 0.9;
		break;
	}
	case S_STONE: {
		if (variant == 1) {
			// chaîne d'angle : harpes alternées longues / courtes (u = distance à l'arête)
			float rowh = 0.32;
			float row = floor(uv.y / rowh);
			float len = (mod(row, 2.0) < 0.5) ? 0.46 : 0.27;
			float m = 1.0 - smoothstep(len - fw.x, len + fw.x, uv.x);
			vec3 st = vec3(0.62, 0.58, 0.52) * (0.92 + 0.12 * h21(vec2(row, seed * 9.0)));
			st *= 1.0 - 0.3 * lines(uv.y, rowh, 0.025, fw.y);
			alb = st * (0.94 + 0.1 * fbm(uv * 2.0));
			alpha = m;
			rough = 0.85;
		} else {
			float rowh = 0.35;
			float row = floor(uv.y / rowh);
			float off = mod(row, 2.0) * 0.35;
			float j = max(lines(uv.y, rowh, 0.02, fw.y), lines(uv.x + off, 0.7, 0.02, fw.x));
			alb = base * (0.93 + 0.1 * h21(vec2(floor((uv.x + off) / 0.7), row))) * (1.0 - 0.15 * j);
			alb *= 0.94 + 0.1 * fbm(uv * 1.5);
			rough = 0.8;
		}
		break;
	}
	case S_CONCRETE: {
		alb = base * (0.9 + 0.12 * fbm(uv * 0.9 + seed * 3.0));
		alb *= 1.0 - 0.08 * max(lines(uv.x, 1.2, 0.02, fw.x), lines(uv.y, 0.6, 0.02, fw.y));
		rough = 0.85;
		break;
	}
	case S_METAL: {
		// variante 0 : nervures verticales ; 1 : anneaux (silo) ; 2 : grille de climatiseur
		if (variant == 1) {
			float s = sin(uv.y * 6.2832 / 0.6);
			alb = base * mix(0.9 + 0.1 * s, 0.9, far_fade(fw, 0.6));
			alb *= 1.0 - 0.15 * vnoise(vec2(uv.x * 0.8, uv.y * 0.15 + seed * 4.0));
			alb *= 1.0 - 0.3 * lines(uv.y, 2.4, 0.05, fw.y);
		} else if (variant == 2) {
			float g = lines(uv.y, 0.04, 0.015, fw.y);
			alb = base * (1.0 - 0.3 * g);
			float c = length(fract(uv * vec2(1.0 / 0.8, 1.0)) - 0.5);
			alb *= 1.0 - 0.35 * (1.0 - smoothstep(0.32, 0.34, c)) * step(0.25, c);
		} else {
			alb = base * (1.0 - 0.18 * lines(uv.x, 0.3, 0.05, fw.x));
		}
		rough = 0.45;
		metal = 0.6;
		break;
	}
	case S_DOOR: {
		// porte posée en applique : variante 0 bois, 1 porte de garage sectionnelle, 2 porte de service métallique
		float dw = v_par.x;
		float dh = v_par.y;
		float y0 = v_par.z;
		vec2 p = vec2(uv.x - dw * 0.5, uv.y - y0);
		if (variant == 1) {
			float panels = lines(p.y, dh / 4.0, 0.03, fw.y);
			alb = base * (1.0 - 0.3 * panels) * (0.95 + 0.05 * lines(p.x, 0.12, 0.01, fw.x));
			rough = 0.5;
		} else if (variant == 2) {
			alb = base * (1.0 - 0.25 * (1.0 - rect(p, vec2(-dw * 0.5 + 0.05, 0.0), vec2(dw * 0.5 - 0.05, dh - 0.05), fw)));
			rough = 0.45;
			metal = 0.5;
		} else {
			alb = base;
			wood_door(p, fw, dw, dh, base, true, alb, rough, emis);
		}
		break;
	}
	case S_BARNDOOR: {
		// grande porte de grange : planches, encadrement et croix de Saint-André
		float dw = v_par.x;
		float dh = v_par.y;
		float y0 = v_par.z;
		vec2 p = vec2(uv.x, uv.y - y0);
		float bi = floor(p.x / 0.18);
		alb = base * (0.85 + 0.25 * h21(vec2(bi, seed))) * (1.0 - 0.4 * lines(p.x, 0.18, 0.025, fw.x));
		vec3 trim = (fract(seed * 5.1) < 0.6) ? vec3(0.85, 0.84, 0.8) : base * 0.55;
		float t = 0.13;
		float fr = 1.0 - rect(p, vec2(t, t), vec2(dw - t, dh - t), fw);
		float mid = 1.0 - smoothstep(t * 0.5, t * 0.5 + fw.x * 1.5, abs(p.x - dw * 0.5));
		vec2 q = vec2((p.x - t) / (dw - 2.0 * t), (p.y - t) / (dh - 2.0 * t));
		float sx = (dw - 2.0 * t);
		float sy = (dh - 2.0 * t);
		float nrm = 1.0 / sqrt(1.0 / (sx * sx) + 1.0 / (sy * sy));
		float lx = fract(q.x * 2.0);
		float d1 = abs(lx - q.y) * nrm * 0.5;
		float d2 = abs(1.0 - lx - q.y) * nrm * 0.5;
		float cross_m = (1.0 - smoothstep(t * 0.45, t * 0.45 + fw.x * 1.5, min(d1, d2))) * step(0.0, q.y) * step(q.y, 1.0);
		alb = mix(alb, trim, clamp(max(max(fr, mid), cross_m), 0.0, 1.0));
		rough = 0.85;
		break;
	}
	case S_HAY: {
		// botte de foin : stries le long du rouleau, spirale sur les faces (variante 1)
		vec3 hay = base;
		if (variant == 1) {
			float rr = length(uv);
			float s = sin(rr * 48.0 + atan(uv.y, uv.x) * 1.0);
			alb = hay * mix(0.85 + 0.15 * s, 0.85, far_fade(fw, 0.12));
		} else {
			float s = vnoise(vec2(uv.x * 2.0, uv.y * 30.0));
			alb = hay * (0.78 + 0.3 * mix(s, 0.5, far_fade(fw, 0.06)));
		}
		alb *= 0.9 + 0.15 * vnoise(uv * 3.0 + seed * 9.0);
		rough = 1.0;
		break;
	}
	case S_HEDGE: {
		// haie taillée : feuillage dense, touffes plus claires, base sombre
		float n1 = vnoise(uv * 7.0 + seed * 13.0);
		float n2 = vnoise(uv * 2.3 + 5.1);
		float leaf = mix(n1, 0.5, far_fade(fw, 0.12));
		alb = base * (0.7 + 0.45 * leaf) * (0.85 + 0.3 * n2);
		if (v_wnrm.y > 0.5) {
			alb *= 1.15;
		}
		rough = 0.95;
		break;
	}
	case S_GLASS: {
		alb = base * 0.5;
		rough = 0.05;
		metal = 0.5;
		break;
	}
#ifdef CUTOUT
	case S_RAILING: {
		// garde-corps en fer forgé (variante 0, avec frise d'anneaux) ou moderne (variante 1)
		float y0 = v_par.x;
		float hh = v_par.y;
		float y = uv.y - y0;
		float eb = max(variant == 0 ? 0.022 : 0.016, min(fw.x * 0.8, 0.045));
		float m = 0.0;
		m = max(m, step(hh - 0.05, y));
		m = max(m, step(y, 0.04));
		float d = abs(fract(uv.x / 0.11 + 0.5) - 0.5) * 0.11;
		m = max(m, step(d, eb * 0.5));
		if (variant == 0) {
			vec2 c = vec2(fract(uv.x / 0.22) - 0.5, (y - hh * 0.55) / 0.22);
			float ring = abs(length(c) - 0.3) * 0.22;
			m = max(m, step(ring, max(0.012, fw.y)) * step(abs(y - hh * 0.55), 0.12));
			m = max(m, step(abs(y - hh * 0.28), 0.015));
		} else {
			m = max(m, step(abs(y - hh * 0.5), 0.015));
		}
		alpha = m;
		alb = base;
		rough = 0.45;
		metal = 0.6;
		break;
	}
	case S_FENCE: {
		// clôture à lattes (piquets pointus, deux lisses, poteaux tous les 2,4 m)
		float y0 = v_par.x;
		float hh = v_par.y;
		float y = uv.y - y0;
		float pitch = 0.15;
		float pw = max(0.085, fw.x * 1.2);
		float d = abs(fract(uv.x / pitch + 0.5) - 0.5) * pitch;
		float tip = hh - 0.1 + 0.1 * (1.0 - d / (pw * 0.5));
		float m = step(d, pw * 0.5) * step(y, tip) * step(0.04, y);
		float rails = max(step(abs(y - hh * 0.28), 0.04), step(abs(y - hh * 0.72), 0.04));
		float post_d = abs(fract(uv.x / 2.4 + 0.5) - 0.5) * 2.4;
		float post = step(post_d, 0.07) * step(y, hh + 0.05);
		m = max(max(m, rails * step(y, hh)), post);
		alpha = m;
		alb = base * (0.88 + 0.15 * h21(vec2(floor(uv.x / pitch), seed))) * (1.0 - 0.15 * rails * (1.0 - step(d, pw * 0.5)));
		rough = 0.85;
		break;
	}
#endif
	default: {
		alb = base;
		break;
	}
	}

	// salissure / occlusion au pied des murs
	if (abs(v_wnrm.y) < 0.5) {
		alb *= mix(0.72, 1.0, smoothstep(0.0, 0.7, v_wpos.y));
	}
#ifdef CUTOUT
	if (alpha < 0.5) {
		discard;
	}
#endif
	ALBEDO = alb;
	ROUGHNESS = rough;
	METALLIC = metal;
	SPECULAR = spec;
	EMISSION = emis;
}
