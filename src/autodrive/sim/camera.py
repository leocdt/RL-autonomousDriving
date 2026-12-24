"""Les yeux de la voiture : deux caméras avant simplifiées, calculées sans carte graphique.

- Grand-angle (115°) : la rue proche, les piétons, les voitures d'à côté, le feu quand on est arrêté à la ligne.
- Longue portée (33°) : le même axe, agrandi, pour lire un feu ou un panneau de loin.

Le rendu suit la géométrie du monde 3D du launcher (mêmes bâtiments, arbres, mâts de feux, panneaux et passages),
en images de 40 x 80 pixels. Il est écrit en boucles compilées par numba : quelques centaines de microsecondes par
voiture. La politique « caméra » ne reçoit que ces images, sa vitesse, son volant et l'itinéraire GPS.

Repère image : ligne 0 en haut ; la caméra est horizontale, à 1,35 m du sol, derrière le pare-brise.
"""
from __future__ import annotations

import hashlib
import math
import os
import pickle

import numpy as np
from numba import njit

from ..world.decor import generate_decor
from ..world.pool import A_CYCLE, A_G0, A_G1, A_OFFSET, DEFAULT_CACHE, MapPool
from ..world.raster import _distance_to_polylines
from ..world.roadnet import LANE_WIDTH, ROAD_HALF_WIDTH
from ..world.rules import LIGHT, STOP_SIGN, TURN, YIELD
from .hazards import ACTIVE, ANIMAL, CHILD, PARKED
from .pedestrians import CROSSING

f32 = np.float32
H, W = 40, 80                                     # taille de chaque image
N_CAM = 2
CAM_X, CAM_Z = 0.4, 1.35                          # position de la caméra dans la voiture (m)
HORIZON = 21.0                                    # ligne de l'horizon
# Projection cylindrique : une colonne = un angle, une distance = un éloignement (et non une profondeur). Même netteté au centre
# qu'un objectif plat de 90 degrés, mais 115 degrés de champ : arrêtée devant un passage, la voiture doit voir ses deux bouts.
FOCAL = np.array([40.0, 139.5], f32)              # pixels par radian : 115 et 33 degrés de champ
FAR = np.array([70.0, 130.0], f32)                # portée de chaque caméra (m)
GRID_VERSION = 1

# genres d'objets dressés (« panneaux » face à la caméra)
PED, KID, BEAST, TREE = range(4)


# ------------------------------------------------------------------------------------------- monde statique
def _hex(c: str) -> list[int]:
    return [int(c[i:i + 2], 16) for i in (1, 3, 5)]


def _point_from_node(road, node, dist):
    p = road.points_from(node)
    cum = np.r_[0, np.cumsum(np.linalg.norm(np.diff(p, axis=0), axis=1))]
    k = int(np.clip(np.searchsorted(cum, dist), 1, len(p) - 1))
    d = p[k - 1] - p[k]
    return np.interp(dist, cum, p[:, 0]), np.interp(dist, cum, p[:, 1]), math.atan2(d[1], d[0])


def _map_scene(net, rules, sdf, x0, y0, res, seed):
    """Tout ce que la caméra peut voir d'immobile sur une carte."""
    lines = []
    for r in net.roads:
        cum = np.r_[0, np.cumsum(np.linalg.norm(np.diff(r.pts, axis=0), axis=1))]
        keep = (cum > net.junction_radius[r.a]) & (cum < cum[-1] - net.junction_radius[r.b])
        if keep.sum() > 1:
            lines.append(r.pts[keep])
    mid = _distance_to_polylines(lines, sdf.shape, x0, y0, res)
    ground = np.stack([np.clip(np.round(sdf.astype(f32) * 32) + 128, 0, 255),
                       np.clip(np.round(mid * 64), 0, 255)], -1).astype(np.uint8)
    decor = generate_decor(net, sdf, x0, y0, res, seed)
    b = np.array([[q[0], q[1], q[2], q[3], q[4], q[5], *_hex(q[6])] for q in decor["buildings"]], f32).reshape(-1, 9)
    t = np.array([q[:4] for q in decor["trees"]], f32).reshape(-1, 4)
    sig = []
    for a in rules.approaches:
        x, y, h = _point_from_node(net.roads[a.road], a.node, a.stop_dist)
        rx, ry = math.sin(h), -math.cos(h)
        sig.append([x + rx * LANE_WIDTH / 2, y + ry * LANE_WIDTH / 2, h, a.kind,
                    x + rx * (ROAD_HALF_WIDTH + 0.7), y + ry * (ROAD_HALF_WIDTH + 0.7)])
    cw = [[c.x, c.y, c.heading, ROAD_HALF_WIDTH] for c in rules.crosswalks]
    return ground.reshape(-1, 2), b, t, np.array(sig, f32).reshape(-1, 6), np.array(cw, f32).reshape(-1, 4), net.kind == "city"


class Scenery:
    """Monde immobile de toutes les cartes d'une banque, à plat, prêt pour le rendu."""

    def __init__(self, pool: MapPool, cache: bool = True):
        key = hashlib.sha1(repr((GRID_VERSION, pool.seeds, pool.res, len(pool.appr_tbl), int(pool.map_off[-1]))).encode()).hexdigest()[:16]
        path = DEFAULT_CACHE / f"scene_{key}.pkl"
        if cache and path.exists():
            with open(path, "rb") as f:
                self.__dict__.update(pickle.load(f))
            return
        parts = [_map_scene(pool.nets[m], pool.rules[m], pool.sdf(m), float(pool.map_x0[m]), float(pool.map_y0[m]),
                            pool.res, int(pool.seeds[m])) for m in range(pool.n_maps)]
        for k, name in enumerate(("ground", "buildings", "trees", "signals", "crossings")):
            rows = [p[k] for p in parts]
            setattr(self, name, np.concatenate(rows))
            setattr(self, name + "_off", np.r_[0, np.cumsum([len(r) for r in rows])].astype(np.int64))
        self.city = np.array([p[5] for p in parts])
        if cache:
            path.parent.mkdir(parents=True, exist_ok=True)
            tmp = path.with_suffix(f".{os.getpid()}.tmp")                  # un nom par processus : le hasard est le même après un fork
            with open(tmp, "wb") as f:
                pickle.dump(self.__dict__, f, protocol=pickle.HIGHEST_PROTOCOL)
            tmp.rename(path)


# ------------------------------------------------------------------------------------------- rendu compilé
FOG = 205.0                                       # gris du brouillard


@njit(cache=True, fastmath=True)
def _paint(img, zb, depth, u0, u1, v0, v1, r, g, b, alpha, air):
    """Rectangle plein, bords adoucis selon la part de pixel couverte, caché par ce qui est plus près.
    air = (brouillard, 1 / luminosité) : au loin, tout tire vers le gris."""
    k = 1.0 - math.exp(-depth * air[0])
    r, g, b = r + k * (FOG - r), g + k * (FOG - g), b + k * (FOG - b)
    if u1 <= 0 or u0 >= W or v1 <= 0 or v0 >= H:
        return
    for c in range(max(0, int(u0)), min(W, int(math.ceil(u1)))):
        if zb[c] < depth:
            continue
        cu = min(u1, c + 1.0) - max(u0, c)
        for q in range(max(0, int(v0)), min(H, int(math.ceil(v1)))):
            a = alpha * cu * (min(v1, q + 1.0) - max(v0, q))
            if a > 0:
                img[q, c, 0] += a * (r - img[q, c, 0])
                img[q, c, 1] += a * (g - img[q, c, 1])
                img[q, c, 2] += a * (b - img[q, c, 2])


@njit(cache=True, fastmath=True)
def _slab(ox, oy, dx, dy, cx, cy, ch, sh, hl, hw):
    """Rayon contre rectangle orienté : (distance, face touchée ; 0 avant, 1 arrière, 2 côté) ou distance < 0."""
    rx, ry = ox - cx, oy - cy
    px, py = ch * rx + sh * ry, -sh * rx + ch * ry
    vx, vy = ch * dx + sh * dy, -sh * dx + ch * dy
    t0, t1, face = -1e9, 1e9, 2
    if abs(vx) > 1e-6:
        a, b = (-hl - px) / vx, (hl - px) / vx
        if a > b:
            a, b = b, a
        t0, t1 = a, b
        face = 1 if vx > 0 else 0
    elif abs(px) > hl:
        return -1.0, 0
    if abs(vy) > 1e-6:
        a, b = (-hw - py) / vy, (hw - py) / vy
        if a > b:
            a, b = b, a
        if a > t0:
            t0, face = a, 2
        t1 = min(t1, b)
    elif abs(py) > hw:
        return -1.0, 0
    if t0 > t1 or t0 < 0.05:
        return -1.0, 0
    return t0, face


@njit(cache=True, fastmath=True)
def _ground(img, f, cx, cy, dirs, grid, off, w, h, x0, y0, res, city, cws, n_cw, lns, n_ln, air):
    for q in range(int(HORIZON), H):
        z = f * CAM_Z / (q + 0.5 - HORIZON) if q + 0.5 > HORIZON else 1e9
        if z > 160:
            z = 160.0
        fp = z / f                                                   # largeur d'un pixel au sol (m)
        fz = min(z * z / (f * CAM_Z), 40.0)                          # et sa profondeur
        mist = 1.0 - math.exp(-z * air[0])
        for c in range(W):
            wx, wy = cx + dirs[c, 0] * z, cy + dirs[c, 1] * z
            gx, gy = (wx - x0) / res - 0.5, (wy - y0) / res - 0.5
            ix, iy = int(math.floor(gx)), int(math.floor(gy))
            if ix < 0 or iy < 0 or ix >= w - 1 or iy >= h - 1:
                d, m = -4.0, 4.0
            else:
                ax, ay = gx - ix, gy - iy
                o = off + iy * w + ix
                k00, k10, k01, k11 = (1 - ax) * (1 - ay), ax * (1 - ay), (1 - ax) * ay, ax * ay
                d = (k00 * grid[o, 0] + k10 * grid[o + 1, 0] + k01 * grid[o + w, 0] + k11 * grid[o + w + 1, 0] - 128) / 32
                m = (k00 * grid[o, 1] + k10 * grid[o + 1, 1] + k01 * grid[o + w, 1] + k11 * grid[o + w + 1, 1]) / 64
            if d > 0:
                r = g = b = 78.0
                e = min(max((0.1 + fp / 2 - abs(d - 0.25)) / fp, 0.0), 1.0) * min(1.0, 0.2 / fp)      # ligne de bord
                k = min(max((0.09 + fp / 2 - m) / fp, 0.0), 1.0) * min(1.0, 0.18 / fp)                 # ligne médiane
                e = max(e, k)
                for j in range(n_cw):                                # passages piétons
                    ux, uy = wx - cws[j, 0], wy - cws[j, 1]
                    a = abs(cws[j, 2] * ux + cws[j, 3] * uy)
                    if a < 1.5 + fz / 2:
                        s = -cws[j, 3] * ux + cws[j, 2] * uy
                        if abs(s) < cws[j, 4]:
                            inside = min(1.0, (1.5 + fz / 2 - a) / fz) * min(1.0, 3.0 / fz)
                            stripe = 1.0 if (s + 50.0) % 1.0 < 0.5 else 0.0
                            mix = min(1.0, fp / 0.5)
                            e = max(e, inside * (stripe * (1 - mix) + 0.5 * mix))
                for j in range(n_ln):                                # lignes d'arrêt
                    ux, uy = wx - lns[j, 0], wy - lns[j, 1]
                    a = abs(lns[j, 2] * ux + lns[j, 3] * uy + lns[j, 4] / 2)
                    if a < (lns[j, 4] + fz) / 2 and abs(-lns[j, 3] * ux + lns[j, 2] * uy) < LANE_WIDTH / 2:
                        cov = min(1.0, ((lns[j, 4] + fz) / 2 - a) / min(fz, lns[j, 4])) * min(1.0, lns[j, 4] / fz)
                        e = max(e, cov)
                r += e * (235 - r)
                g += e * (235 - g)
                b += e * (230 - b)
            elif city and d > -2.6:
                r, g, b = 158.0, 156.0, 150.0
            elif city:
                r, g, b = 132.0, 130.0, 112.0
            else:
                r, g, b = 104.0, 126.0, 74.0
            img[q, c, 0], img[q, c, 1], img[q, c, 2] = r + mist * (FOG - r), g + mist * (FOG - g), b + mist * (FOG - b)


@njit(cache=True, fastmath=True)
def _buildings(img, zb, f, cx, cy, ch, sh, dirs, far, bld, air):
    idx = np.empty(256, np.int64)
    n = 0
    for i in range(len(bld)):                                        # ceux qui sont devant et à portée
        dx, dy = bld[i, 0] - cx, bld[i, 1] - cy
        rad = 0.5 * math.hypot(bld[i, 2], bld[i, 3])
        z, lat = ch * dx + sh * dy, -sh * dx + ch * dy
        if -rad < z < far + rad and abs(lat) < math.tan(W / 2 / f) * max(z + rad, 1.0) + 1.9 * rad and n < 256:
            idx[n] = i
            n += 1
    hit_t, hit_i = np.empty(12, np.float64), np.empty(12, np.int64)
    for c in range(W):
        dx, dy = dirs[c, 0], dirs[c, 1]
        m = 0
        for j in range(n):
            q = bld[idx[j]]
            t, face = _slab(cx, cy, dx, dy, q[0], q[1], math.cos(q[5]), math.sin(q[5]), q[2] / 2, q[3] / 2)
            if t > 0 and t < far and m < 12:
                p = m                                                # tri par distance décroissante
                while p > 0 and hit_t[p - 1] < t:
                    hit_t[p], hit_i[p] = hit_t[p - 1], hit_i[p - 1]
                    p -= 1
                hit_t[p], hit_i[p] = t, idx[j] * 4 + face
                m += 1
        for p in range(m):
            t, q, face = hit_t[p], bld[hit_i[p] // 4], hit_i[p] % 4
            sh_ = 0.78 if face == 2 else 0.95
            haze = min(t / far, 1.0) * 0.45
            mist = 1.0 - math.exp(-t * air[0])
            top, bot = HORIZON - f * (q[4] - CAM_Z) / t, HORIZON + f * CAM_Z / t
            for v in range(max(0, int(top)), min(H, int(math.ceil(bot)))):
                a = min(bot, v + 1.0) - max(top, v)
                z = CAM_Z + (HORIZON - v - 0.5) * t / f              # rangées de fenêtres, un étage tous les 3 m
                win = 0.72 if (z % 3.0) > 1.1 and z > 3.2 and f / t > 0.6 else 1.0
                for s in range(3):
                    col = q[6 + s] * sh_ * win
                    col += haze * (190 - col)
                    col += mist * (FOG - col)
                    img[v, c, s] += a * (col - img[v, c, s])
        if m:
            zb[c] = hit_t[m - 1]


@njit(cache=True, fastmath=True)
def _car(img, zb, f, cx, cy, ch, sh, o, air):
    """Voiture : caisse, vitres, feux arrière rouges (vifs au freinage), phares blancs."""
    cc, cs = math.cos(o[2]), math.sin(o[2])
    dx, dy = o[0] - cx, o[1] - cy
    z, lat = ch * dx + sh * dy, -sh * dx + ch * dy
    away = math.hypot(z, lat)
    c0, c1 = 0.0, float(W)
    if away > 2.7:
        u, half = W / 2 - f * math.atan2(lat, z), f * math.asin(2.6 / away)
        c0, c1 = u - half, u + half
    yaw = math.atan2(sh, ch)
    for c in range(max(0, int(c0)), min(W, int(math.ceil(c1)) + 1)):
        for sub in range(2):
            k = yaw - (c + 0.25 + 0.5 * sub - W / 2) / f
            rx, ry = math.cos(k), math.sin(k)
            t, face = _slab(cx, cy, rx, ry, o[0], o[1], cc, cs, 2.3, 0.92)
            if t <= 0 or t > zb[c]:
                continue
            shade = 0.8 if face == 2 else 1.0
            mist = 1.0 - math.exp(-t * air[0])
            hx, hy = cx + rx * t - o[0], cy + ry * t - o[1]
            side = abs(-cs * hx + cc * hy)                           # 0 au milieu de la face, 0,92 au bord
            for v in range(max(0, int(HORIZON - f * (1.5 - CAM_Z) / t)), min(H, int(math.ceil(HORIZON + f * CAM_Z / t)))):
                a0, a1 = CAM_Z + (HORIZON - v - 1) * t / f, CAM_Z + (HORIZON - v) * t / f      # tranche de hauteur
                for layer in range(4):
                    lo, hi = (0.0, 0.28, 0.92, 1.4)[layer], (0.28, 0.92, 1.4, 1.5)[layer]
                    a = (min(a1, hi) - max(a0, lo)) / (a1 - a0)
                    if a <= 0:
                        continue
                    if layer == 0:
                        r, g, b = 25.0, 25.0, 27.0
                    elif layer == 2:
                        r, g, b = 45.0, 55.0, 66.0
                    else:
                        r, g, b = o[3] * shade, o[4] * shade, o[5] * shade
                    r, g, b = r + mist * (FOG - r), g + mist * (FOG - g), b + mist * (FOG - b)
                    img[v, c, 0] += 0.5 * a * (r - img[v, c, 0])
                    img[v, c, 1] += 0.5 * a * (g - img[v, c, 1])
                    img[v, c, 2] += 0.5 * a * (b - img[v, c, 2])
                if face != 2 and side > 0.5:                         # feux arrière ou phares
                    a = (min(a1, 0.85) - max(a0, 0.6)) / (a1 - a0)
                    if a > 0:
                        if face == 1:
                            r, g, b = (255.0, 40.0, 30.0) if o[6] > 0 else (150.0, 20.0, 20.0)
                        else:
                            r, g, b = 250.0, 250.0, 235.0
                        if air[1] > 1.6 or o[6] > 0:                 # la nuit, les feux sont allumés
                            r, g, b = r * air[1], g * air[1], b * air[1]
                        r, g, b = r + mist * (FOG - r), g + mist * (FOG - g), b + mist * (FOG - b)
                        img[v, c, 0] += 0.5 * a * (r - img[v, c, 0])
                        img[v, c, 1] += 0.5 * a * (g - img[v, c, 1])
                        img[v, c, 2] += 0.5 * a * (b - img[v, c, 2])


@njit(cache=True, fastmath=True)
def _blob(img, zb, f, z, u, height, half, r, g, b, alpha, least, air):
    """Pastille lumineuse ou plaque centrée à une hauteur ; jamais plus petite que `least` pixels (éblouissement)."""
    s = max(f * half / z, least / 2)
    v = HORIZON - f * (height - CAM_Z) / z
    _paint(img, zb, z, u - s, u + s, v - s, v + s, r, g, b, alpha, air)


@njit(cache=True, fastmath=True)
def _signal(img, zb, f, cx, cy, ch, sh, sg, state, air):
    """Mât de feu (boîtier sur potence et répétiteur à hauteur des yeux), panneau stop ou « cédez le passage »."""
    dx, dy = sg[4] - cx, sg[5] - cy
    z, lat = ch * dx + sh * dy, -sh * dx + ch * dy
    if z < 0.6:
        return
    u, z = W / 2 - f * math.atan2(lat, z), math.hypot(z, lat)
    sc = f / z
    facing = (ch * math.cos(sg[2]) + sh * math.sin(sg[2])) > 0.35    # face avant tournée vers nous
    top = 6.0 if sg[3] == 1 else 2.55
    hw = max(0.08 * sc, 0.25)
    _paint(img, zb, z, u - hw, u + hw, HORIZON - sc * (top - CAM_Z), HORIZON + sc * CAM_Z, 60, 62, 66, min(1.0, 0.16 * sc / (2 * hw) + 0.35), air)
    if sg[3] == 1:
        ax, ay = sg[4] - math.sin(sg[2]) * 2.9 - cx, sg[5] + math.cos(sg[2]) * 2.9 - cy      # bout de la potence
        zz, ll = ch * ax + sh * ay, -sh * ax + ch * ay
        for hd in range(2):
            if hd == 0 and zz < 0.6:
                continue
            uu, z2, hh, s = (W / 2 - f * math.atan2(ll, zz), math.hypot(zz, ll), 4.95, 1.0) if hd == 0 else (u, z, 2.55, 0.72)
            k = f / z2
            v = HORIZON - k * (hh - CAM_Z)
            _paint(img, zb, z2, uu - 0.3 * s * k, uu + 0.3 * s * k, v - 0.54 * s * k, v + 0.54 * s * k, 18, 18, 20, 1.0, air)
            if facing:
                r, g, b = (40.0, 255.0, 110.0) if state == 0 else ((255.0, 175.0, 20.0) if state == 1 else (255.0, 30.0, 25.0))
                r, g, b = r * air[1], g * air[1], b * air[1]       # une lampe garde son éclat la nuit
                y = hh + (0.27 * s if state == 2 else (0.0 if state == 1 else -0.27 * s))
                _blob(img, zb, f, z2, uu, y, 0.3 * s, r, g, b, 0.35, 1.6, air)      # halo
                _blob(img, zb, f, z2, uu, y, 0.14 * s, r, g, b, 1.0, 1.0, air)
    elif not facing:
        _blob(img, zb, f, z, u, 2.2, 0.4, 150, 152, 155, 1.0, 0.0, air)
    elif sg[3] == 2:
        _blob(img, zb, f, z, u, 2.2, 0.46, 235, 235, 235, 1.0, 0.0, air)
        _blob(img, zb, f, z, u, 2.2, 0.4, 200, 12, 16, 1.0, 0.8, air)
        _paint(img, zb, z, u - 0.3 * sc, u + 0.3 * sc, HORIZON - sc * (2.3 - CAM_Z), HORIZON - sc * (2.1 - CAM_Z), 235, 235, 235, 0.8, air)
    else:                                                            # triangle pointe en bas, bord rouge
        for part in range(2):
            size = 0.5 if part == 0 else 0.32
            col = (200.0, 12.0, 16.0) if part == 0 else (240.0, 240.0, 240.0)
            for j in range(5):
                y1, y0 = 2.2 + size * (0.9 - 0.36 * j) , 2.2 + size * (0.54 - 0.36 * j)
                half = size * (1.0 - 0.2 * j - 0.1)
                _paint(img, zb, z, u - half * sc, u + half * sc, HORIZON - sc * (y1 - CAM_Z), HORIZON - sc * (y0 - CAM_Z),
                       col[0], col[1], col[2], 1.0, air)


@njit(cache=True, fastmath=True)
def _figure(img, zb, f, cx, cy, ch, sh, o, air):
    """Piéton, enfant, animal ou arbre : quelques plaques debout, face à la caméra."""
    dx, dy = o[0] - cx, o[1] - cy
    z, lat = ch * dx + sh * dy, -sh * dx + ch * dy
    if z < 0.6:
        return
    u, z = W / 2 - f * math.atan2(lat, z), math.hypot(z, lat)
    sc, kind = f / z, int(o[2])
    y = lambda h: HORIZON - sc * (h - CAM_Z)  # noqa: E731
    if kind == TREE:
        k = o[3]
        _paint(img, zb, z, u - 0.18 * sc, u + 0.18 * sc, y(2.2 * k), y(0.0), 92, 70, 48, 1.0, air)
        _paint(img, zb, z, u - 1.7 * k * sc, u + 1.7 * k * sc, y(5.0 * k), y(2.0 * k), 62, 104, 52, 0.95, air)
        _paint(img, zb, z, u - 1.0 * k * sc, u + 1.0 * k * sc, y(6.0 * k), y(5.0 * k), 66, 110, 56, 0.95, air)
    elif kind == BEAST:
        _paint(img, zb, z, u - 0.65 * sc, u + 0.65 * sc, y(1.05), y(0.5), 128, 84, 46, 1.0, air)
        _paint(img, zb, z, u - 0.55 * sc, u - 0.35 * sc, y(0.5), y(0.0), 110, 72, 40, 1.0, air)
        _paint(img, zb, z, u + 0.35 * sc, u + 0.55 * sc, y(0.5), y(0.0), 110, 72, 40, 1.0, air)
        _paint(img, zb, z, u + 0.4 * sc, u + 0.8 * sc, y(1.5), y(0.95), 134, 90, 50, 1.0, air)
    else:
        s = 1.0 if kind == PED else 0.68
        _paint(img, zb, z, u - 0.17 * s * sc, u + 0.17 * s * sc, y(0.85 * s), y(0.0), 40, 44, 62, 1.0, air)
        _paint(img, zb, z, u - 0.25 * s * sc, u + 0.25 * s * sc, y(1.45 * s), y(0.85 * s), o[4], o[5], o[6], 1.0, air)
        _paint(img, zb, z, u - 0.12 * s * sc, u + 0.12 * s * sc, y(1.73 * s), y(1.45 * s), 214, 168, 138, 1.0, air)
        if o[3] > 0:                                                 # il veut traverser : bras levé
            _paint(img, zb, z, u + 0.22 * s * sc, u + 0.36 * s * sc, y(2.05 * s), y(1.2 * s), o[4], o[5], o[6], 1.0, air)


@njit(cache=True, fastmath=True, nogil=True)
def render(out, pose, maps, light, fog, buildings, b_off, trees, t_off, signals, s_off, states, a_off, crossings, c_off, ground,
           g_off, g_w, g_h, g_x0, g_y0, res, city, cars, figs):
    """out (n, 2, H, W, 3) uint8. pose (n, 3) ; cars (n, m, 8) : x, y, cap, r, g, b, freine, présent ;
    figs (n, k, 8) : x, y, genre, bras levé ou taille, r, g, b, présent."""
    img, zb = np.empty((H, W, 3), np.float32), np.empty(W, np.float64)
    near_cw, near_ln = np.empty((8, 5), np.float32), np.empty((8, 5), np.float32)
    objs_z, objs_i, dirs = np.empty(160, np.float64), np.empty(160, np.int64), np.empty((W, 2), np.float64)
    for e in range(len(pose)):
        x, y, yaw, m = pose[e, 0], pose[e, 1], pose[e, 2], maps[e]
        ch, sh = math.cos(yaw), math.sin(yaw)
        cx, cy = x + CAM_X * ch, y + CAM_X * sh
        n_cw = n_ln = 0
        air = (float(fog[e]), 1.0 / float(light[e]))
        for i in range(c_off[m], c_off[m + 1]):
            if abs(crossings[i, 0] - x) < 75 and abs(crossings[i, 1] - y) < 75 and n_cw < 8 \
                    and ch * (crossings[i, 0] - x) + sh * (crossings[i, 1] - y) > -4:
                near_cw[n_cw, 0], near_cw[n_cw, 1] = crossings[i, 0], crossings[i, 1]
                near_cw[n_cw, 2], near_cw[n_cw, 3] = math.cos(crossings[i, 2]), math.sin(crossings[i, 2])
                near_cw[n_cw, 4] = crossings[i, 3]
                n_cw += 1
        for i in range(s_off[m], s_off[m + 1]):
            if abs(signals[i, 0] - x) < 75 and abs(signals[i, 1] - y) < 75 and n_ln < 8 \
                    and ch * (signals[i, 0] - x) + sh * (signals[i, 1] - y) > -2:
                near_ln[n_ln, 0], near_ln[n_ln, 1] = signals[i, 0], signals[i, 1]
                near_ln[n_ln, 2], near_ln[n_ln, 3] = math.cos(signals[i, 2]), math.sin(signals[i, 2])
                near_ln[n_ln, 4] = 0.3 if signals[i, 3] == 1 else 0.5
                n_ln += 1
        for cam in range(N_CAM):
            f, far = FOCAL[cam], FAR[cam]
            for c in range(W):                                       # direction de chaque colonne
                k = yaw - (c + 0.5 - W / 2) / f
                dirs[c, 0], dirs[c, 1] = math.cos(k), math.sin(k)
            for q in range(int(HORIZON) + 1):                        # ciel
                k = q / HORIZON
                for c in range(W):
                    img[q, c, 0], img[q, c, 1], img[q, c, 2] = 120 + 70 * k, 160 + 45 * k, 205 + 15 * k
                    if air[0] > 0:
                        for s in range(3):
                            img[q, c, s] += min(1.0, 25 * air[0]) * (FOG - img[q, c, s])
            _ground(img, f, cx, cy, dirs, ground, g_off[m], g_w[m], g_h[m], g_x0[m], g_y0[m], res, city[m],
                    near_cw, n_cw, near_ln, n_ln, air)
            zb[:] = 1e9
            _buildings(img, zb, f, cx, cy, ch, sh, dirs, far, buildings[b_off[m]:b_off[m + 1]], air)
            # tout le reste, du plus loin au plus près
            n = 0
            half = math.tan(W / 2 / f)
            for src in range(4):
                lo, hi = (0, len(cars[e])) if src == 0 else ((0, len(figs[e])) if src == 1 else (
                    (s_off[m], s_off[m + 1]) if src == 2 else (t_off[m], t_off[m + 1])))
                reach = far if src != 3 else min(far, 75.0)
                for i in range(lo, hi):
                    if src == 0:
                        if cars[e, i, 7] <= 0:
                            continue
                        px, py = cars[e, i, 0], cars[e, i, 1]
                    elif src == 1:
                        if figs[e, i, 7] <= 0:
                            continue
                        px, py = figs[e, i, 0], figs[e, i, 1]
                    elif src == 2:
                        px, py = signals[i, 4], signals[i, 5]
                    else:
                        px, py = trees[i, 0], trees[i, 1]
                    dx, dy = px - cx, py - cy
                    if abs(dx) > reach or abs(dy) > reach:
                        continue
                    z, lat = ch * dx + sh * dy, -sh * dx + ch * dy
                    if z < (-2.2 if src == 0 else 0.6) or z > reach or abs(lat) > half * max(z, 1.0) + 4.0 or n >= 160:
                        continue
                    z, p = math.hypot(z, lat), n
                    while p > 0 and objs_z[p - 1] < z:
                        objs_z[p], objs_i[p] = objs_z[p - 1], objs_i[p - 1]
                        p -= 1
                    objs_z[p], objs_i[p] = z, i * 4 + src
                    n += 1
            tree = np.empty(8, np.float32)
            for p in range(n):
                src, i = objs_i[p] % 4, objs_i[p] // 4
                if src == 0:
                    _car(img, zb, f, cx, cy, ch, sh, cars[e, i], air)
                elif src == 1:
                    _figure(img, zb, f, cx, cy, ch, sh, figs[e, i], air)
                elif src == 2:
                    _signal(img, zb, f, cx, cy, ch, sh, signals[i], states[e, i - s_off[m]], air)
                else:
                    tree[0], tree[1], tree[2], tree[3] = trees[i, 0], trees[i, 1], TREE, trees[i, 2]
                    _figure(img, zb, f, cx, cy, ch, sh, tree, air)
            for q in range(H):
                for c in range(W):
                    for s in range(3):
                        out[e, cam, q, c, s] = np.uint8(min(max(img[q, c, s] * light[e], 0.0), 255.0))


# ------------------------------------------------------------------------------------------- lien avec la simulation
PAINT = np.array([[38, 82, 178], [235, 235, 230], [26, 26, 28], [140, 145, 153], [51, 107, 77], [217, 140, 31], [115, 31, 36],
                  [191, 194, 199], [82, 92, 107], [242, 217, 140], [64, 140, 191], [89, 56, 38], [190, 20, 25]], f32)
CLOTHES = np.array([[200, 60, 50], [60, 110, 190], [230, 200, 70], [70, 150, 90], [235, 235, 235], [150, 80, 160], [40, 40, 45],
                    [240, 140, 50]], f32)


class Cameras:
    """Ce que voit chaque voiture d'un `DriveEnv` (ou `LiveEnv`), à l'instant présent."""

    def __init__(self, env, scenery: Scenery | None = None, vary: bool = True):
        self.env, pool = env, env.pool
        self.scene = scenery or Scenery(pool)
        self.pool = pool
        self.vary = vary                             # luminosité différente selon l'itinéraire
        self.light = np.ones(env.n, f32)             # luminosité : 1 en plein jour, 0,25 à 0,5 la nuit
        self.fog = np.zeros(env.n, f32)              # brouillard : 1 / distance de visibilité (m), 0 = air clair
        self.most = int(np.diff(self.scene.signals_off).max()) if len(self.scene.signals) else 0
        self._signs = {}

    def weather(self, e, rng, night: float, fog: float) -> None:
        """Tire l'heure et le temps qu'il fait pour des épisodes qui commencent (probabilités de nuit et de brouillard)."""
        self.light[e] = np.where(rng.random(len(e)) < night, rng.uniform(0.28, 0.6, len(e)), 1.0)
        self.fog[e] = np.where(rng.random(len(e)) < fog, 1.0 / rng.uniform(35.0, 120.0, len(e)), 0.0)

    def signs(self, hide=()) -> np.ndarray:
        """Feux et panneaux du monde ; ceux que le scénario désactive n'existent pas."""
        key = (bool(self.env.cfg.lights) and "signs" not in hide, bool(self.env.cfg.stop_signs) and "signs" not in hide)
        if key not in self._signs:
            s = self.scene.signals.copy()
            s[s[:, 3] == TURN] = 1e6                       # pas de panneau pour « laisser passer en tournant à gauche »
            for kind, on in zip((LIGHT, STOP_SIGN, YIELD), key + key[1:]):
                if not on:
                    s[s[:, 3] == kind] = 1e6
            self._signs[key] = s
        return self._signs[key]

    def shown(self, e, hide=()) -> tuple[np.ndarray, np.ndarray]:
        """Voitures et silhouettes visibles autour de chaque env ; hide : « cars », « peds » ou « hazard » à effacer."""
        env = self.env
        tr, on, hz, pd = env.traffic, env.oncoming, env.hazards, env.peds
        k = len(e)

        def cars(x, y, h, brake, there, shift):
            n = x.shape[1]
            c = PAINT[(np.arange(n)[None] * 5 + np.asarray(env.route_k)[e][:, None] + shift) % len(PAINT)]
            return np.concatenate([np.stack([x, y, h], -1), c, np.stack([brake, there], -1)], -1)

        slow = getattr(tr, "slowing", None)
        rows = [cars(tr.x[e], tr.y[e], tr.h[e], np.zeros_like(tr.x[e]) if slow is None else slow[e], tr.active[e], 0)]
        if env.cfg.oncoming > 0:
            rows.append(cars(on.x[e], on.y[e], on.h[e], np.zeros_like(on.x[e]), on.active[e], 3))
        act = (hz.state[e] == ACTIVE) & ("hazard" not in hide)
        parked = act & (hz.kind[e] == PARKED)
        at_parked = len(rows)
        rows.append(cars(hz.x[e][:, :1], hz.y[e][:, :1], hz.h[e][:, None], np.zeros((k, 1)), parked[:, None], 7))
        look = CLOTHES[(np.arange(pd.m)[None] * 3 + np.asarray(env.route_k)[e][:, None]) % len(CLOTHES)]
        want = pd.busy[e] & (pd.state[e] != CROSSING)
        figs = np.concatenate([np.stack([pd.x[e], pd.y[e], np.full_like(pd.x[e], PED), want], -1), look, pd.active[e][..., None]], -1)
        kind = np.where(hz.kind[e] == ANIMAL, BEAST, KID)
        beast = np.stack([hz.x[e].mean(1), hz.y[e].mean(1), kind, np.zeros(k), np.full(k, 235), np.full(k, 70), np.full(k, 60),
                          act & (hz.kind[e] != PARKED)], -1)
        if "peds" in hide:
            figs[..., 7] = 0
        figs = np.concatenate([figs, beast[:, None]], 1)
        cr = getattr(env, "cross", None)
        if cr is not None:
            rows.append(cars(cr.x[e], cr.y[e], cr.h[e], np.zeros_like(cr.x[e]), cr.active[e], 5))
        if "cars" in hide:                             # tout sauf la voiture mal garée, qui est un imprévu
            for j, q in enumerate(rows):
                if j != at_parked:
                    q[..., 7] = 0
        return np.concatenate(rows, 1).astype(f32), figs.astype(f32)

    def signal_states(self, e, maps) -> np.ndarray:
        """État de chaque feu de la carte de chaque env (0 vert, 1 orange, 2 rouge)."""
        env, off = self.env, self.pool.appr_off
        idx = np.minimum(off[maps][:, None] + np.arange(self.most)[None], len(env.appr_tbl) - 1)
        a = env.appr_tbl[idx]
        tc = np.mod(env.light_clock[e][:, None] + a[..., A_OFFSET], a[..., A_CYCLE])
        g0, g1 = a[..., A_G0], a[..., A_G1]
        return np.where((tc >= g0) & (tc < g1), 0, np.where((tc >= g1) & (tc < g1 + 3.0), 1, 2)).astype(np.int64)

    def __call__(self, e=None, out: np.ndarray | None = None, hide=()) -> np.ndarray:
        env, s, p = self.env, self.scene, self.pool
        e = np.arange(env.n) if e is None else e
        maps = p.route_map[env.route_k[e]]
        if out is None:
            out = np.empty((len(e), N_CAM, H, W, 3), np.uint8)
        cars, figs = self.shown(e, hide)
        gain = 0.8 + 0.35 * ((np.asarray(env.route_k)[e] * 0.618 + env.rtotal[e]) % 1.0) if self.vary else np.ones(len(e))
        gain = gain * self.light[e]
        states = self.signal_states(e, maps)
        render(out, np.stack([env.x[e], env.y[e], env.yaw[e]], 1).astype(np.float64), maps, gain.astype(f32), self.fog[e], s.buildings, s.buildings_off,
               s.trees, s.trees_off, self.signs(hide), s.signals_off, states, p.appr_off, s.crossings, s.crossings_off, s.ground,
               p.map_off, p.map_w, p.map_h, p.map_x0, p.map_y0, p.res, s.city, cars, figs)
        return out
