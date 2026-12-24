"""Lidar et radar sur le toit, comme sur un robotaxi : un tour complet, la distance au premier objet dans chaque direction et la
vitesse à laquelle il s'approche ou s'éloigne.

Contrairement au lidar des modèles « lidar » (qui voit le bord de la chaussée), celui-ci ne voit que ce qui dépasse du sol :
voitures, piétons, immeubles, animaux. Les immeubles cachent les voitures. Rien n'est nommé : le réseau reçoit des distances et des
vitesses, à lui de comprendre qu'un groupe d'échos est une voiture qui arrive. Chaque direction regroupe quatre rayons d'un degré.
"""
from __future__ import annotations

import math

import numpy as np
from numba import njit

from .hazards import ACTIVE, PARKED

f32 = np.float32
SECTORS, SUB, REACH = 90, 4, 80.0
SCAN = 3 * SECTORS                      # valeurs données au réseau : proximité, distance, vitesse radiale


@njit(cache=True, fastmath=True)
def _box(ox, oy, dx, dy, cx, cy, ch, sh, hl, hw):
    """Distance d'un rayon à un rectangle orienté (négative : raté)."""
    rx, ry = ox - cx, oy - cy
    px, py = ch * rx + sh * ry, -sh * rx + ch * ry
    vx, vy = ch * dx + sh * dy, -sh * dx + ch * dy
    t0, t1 = -1e9, 1e9
    for p, v, h in ((px, vx, hl), (py, vy, hw)):
        if abs(v) < 1e-7:
            if abs(p) > h:
                return -1.0
            continue
        a, b = (-h - p) / v, (h - p) / v
        if a > b:
            a, b = b, a
        t0, t1 = max(t0, a), min(t1, b)
    return t0 if t0 <= t1 and t0 > 0.0 else -1.0


@njit(cache=True, fastmath=True)
def sweep(out, pose, speed, reach, boxes, discs, maps, buildings, b_off):
    """out (n, SECTORS, 2) : distance et vitesse radiale. pose (n, 3) ; speed (n,) ; boxes (n, m, 8) : x, y, cap, demi-longueur,
    demi-largeur, vx, vy, présent ; discs (n, k, 6) : x, y, rayon, vx, vy, présent ; buildings : x, y, largeur, profondeur, ., cap."""
    rays = SECTORS * SUB
    step = 2 * math.pi / rays
    best, rate = np.empty(rays, np.float32), np.empty(rays, np.float32)
    for e in range(len(pose)):
        x, y, yaw, far = pose[e, 0], pose[e, 1], pose[e, 2], reach[e]
        ux, uy = speed[e] * math.cos(yaw), speed[e] * math.sin(yaw)
        best[:] = far
        rate[:] = 0.0
        m = maps[e]
        nb = b_off[m + 1] - b_off[m]
        for i in range(nb + boxes.shape[1] + discs.shape[1]):
            if i < nb:
                q = buildings[b_off[m] + i]
                cx, cy, h, hl, hw, vx, vy = q[0], q[1], q[5], q[2] / 2, q[3] / 2, 0.0, 0.0
                size = math.hypot(hl, hw)
            elif i < nb + boxes.shape[1]:
                q = boxes[e, i - nb]
                if q[7] <= 0:
                    continue
                cx, cy, h, hl, hw, vx, vy = q[0], q[1], q[2], q[3], q[4], q[5], q[6]
                size = math.hypot(hl, hw)
            else:
                q = discs[e, i - nb - boxes.shape[1]]
                if q[5] <= 0:
                    continue
                cx, cy, h, hl, hw, vx, vy = q[0], q[1], 0.0, 0.0, 0.0, q[3], q[4]
                size = q[2]
            dx, dy = cx - x, cy - y
            d = math.hypot(dx, dy)
            if d - size > far or d < 0.3:
                continue
            mid = (math.atan2(dy, dx) - yaw) / step
            half = rays // 2 if d <= size + 0.2 else int(math.asin(min(size / d, 1.0)) / step) + 1
            ch, sh = math.cos(h), math.sin(h)
            for r in range(int(math.floor(mid)) - half, int(math.floor(mid)) + half + 2):
                a = yaw + r * step
                rx, ry = math.cos(a), math.sin(a)
                if hl > 0:
                    t = _box(x, y, rx, ry, cx, cy, ch, sh, hl, hw)
                else:
                    p = dx * rx + dy * ry
                    o2 = d * d - p * p
                    t = p - math.sqrt(size * size - o2) if p > 0 and o2 < size * size else -1.0
                k = r % rays
                if 0 < t < best[k]:
                    best[k] = t
                    rate[k] = (vx - ux) * rx + (vy - uy) * ry
        for s in range(SECTORS):                                    # l'écho le plus proche de chaque direction
            j = s * SUB
            for k in range(s * SUB + 1, (s + 1) * SUB):
                if best[k] < best[j]:
                    j = k
            out[e, s, 0], out[e, s, 1] = best[j], rate[j]


class RoofScan:
    """Le tour de lidar de chaque voiture d'un `DriveEnv` (ou d'un `LiveEnv`), à l'instant présent."""

    def __init__(self, env, scenery):
        self.env, self.scene = env, scenery
        self.out = np.empty((env.n, SECTORS, 2), f32)

    def objects(self, hide=()):
        """Voitures (rectangles) et silhouettes (disques) ; hide : « cars », « peds » ou « hazard » à effacer, comme pour la caméra."""
        env, n = self.env, self.env.n
        hl, hw = 2.3, 0.925

        def cars(o, there):
            c, s = np.cos(o.h), np.sin(o.h)
            v = o.v if not hasattr(o, "speeds") else o.speeds()
            return np.stack([o.x, o.y, o.h, np.full_like(o.x, hl), np.full_like(o.x, hw), v * c, v * s, there], -1)
        rows = [cars(env.traffic, env.traffic.active)]
        if env.cfg.oncoming > 0:
            rows.append(cars(env.oncoming, env.oncoming.active))
        if getattr(env, "cross", None) is not None and not hasattr(env.cross, "base"):      # dans le launcher, ce sont celles du trafic
            rows.append(cars(env.cross, env.cross.active))
        hz, pd = env.hazards, env.peds
        if "cars" in hide:
            for r in rows:
                r[..., -1] = 0
        act = (hz.state == ACTIVE) & ("hazard" not in hide)
        left = act & (hz.kind == PARKED)
        rows.append(np.stack([hz.x[:, 0], hz.y[:, 0], hz.h, np.full(n, hl), np.full(n, hw), np.zeros(n), np.zeros(n), left], -1)[:, None])
        discs = np.stack([pd.x, pd.y, np.full_like(pd.x, 0.3), pd.vx, pd.vy, pd.active & ("peds" not in hide)], -1)
        beast = np.stack([hz.x.mean(1), hz.y.mean(1), np.full(n, 0.4), hz.vx, hz.vy, act & ~left], -1)[:, None]
        return np.concatenate(rows, 1).astype(f32), np.concatenate([discs, beast], 1).astype(f32)

    def __call__(self, fog=None, hide=()) -> np.ndarray:
        """(n, SCAN) valeurs prêtes pour le réseau. fog : 1 / visibilité (m) ; le lidar porte moins loin dans le brouillard."""
        env, p = self.env, self.env.pool
        reach = np.full(env.n, REACH, f32) if fog is None else np.where(fog > 0, np.minimum(REACH, 0.8 / np.maximum(fog, 1e-6)), REACH).astype(f32)
        boxes, discs = self.objects(hide)
        sweep(self.out, np.stack([env.x, env.y, env.yaw], 1).astype(np.float64), env.v.astype(np.float64), reach, boxes, discs,
              p.route_map[env.route_k], self.scene.buildings, self.scene.buildings_off)
        d, v = self.out[..., 0], self.out[..., 1]
        return np.concatenate([np.exp(-d / 12.0), 1.0 - d / REACH, np.clip(v / 15.0, -2, 2)], 1).astype(f32)
