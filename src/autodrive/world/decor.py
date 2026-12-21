"""Décor procédural (purement visuel) : immeubles, arbres, lampadaires, fermes.

Généré en Python pour que tout le monde procédural vienne d'une seule source, déterministe par
graine. La SDF de la chaussée sert à garantir que rien n'empiète sur la route.
"""
from __future__ import annotations

import numpy as np

from .roadnet import ROAD_HALF_WIDTH, RoadNetwork

SIDEWALK_W = 2.5
PALETTE = ["#d9c5a0", "#c8b89a", "#b5a48c", "#e0d6c3", "#a99f94", "#c97f5e", "#b86f52",
           "#8f9aa3", "#d4cfc4", "#9c8a7a", "#e6c79c", "#7d8b8f"]


class _SDF:
    def __init__(self, sdf, x0, y0, res):
        self.sdf, self.x0, self.y0, self.res = sdf, x0, y0, res

    def __call__(self, x, y):
        h, w = self.sdf.shape
        ix = np.clip(((np.asarray(x) - self.x0) / self.res).astype(int), 0, w - 1)
        iy = np.clip(((np.asarray(y) - self.y0) / self.res).astype(int), 0, h - 1)
        return self.sdf[iy, ix].astype(np.float32)


class _Occupancy:
    def __init__(self, bounds, cell=1.0):
        self.x0, self.y0 = bounds[0] - 60, bounds[1] - 60
        self.cell = cell
        self.grid = np.zeros((int((bounds[3] - bounds[1] + 120) / cell) + 1,
                              int((bounds[2] - bounds[0] + 120) / cell) + 1), bool)

    def _cells(self, poly):
        lo, hi = poly.min(0), poly.max(0)
        xs = np.arange(lo[0], hi[0] + self.cell, self.cell)
        ys = np.arange(lo[1], hi[1] + self.cell, self.cell)
        gx, gy = np.meshgrid(xs, ys)
        pts = np.c_[gx.ravel(), gy.ravel()]
        # point dans le rectangle orienté (4 sommets dans l'ordre)
        inside = np.ones(len(pts), bool)
        for k in range(4):
            a, b = poly[k], poly[(k + 1) % 4]
            inside &= (b[0] - a[0]) * (pts[:, 1] - a[1]) - (b[1] - a[1]) * (pts[:, 0] - a[0]) >= -0.5
        pts = pts[inside]
        ix = np.clip(((pts[:, 0] - self.x0) / self.cell).astype(int), 0, self.grid.shape[1] - 1)
        iy = np.clip(((pts[:, 1] - self.y0) / self.cell).astype(int), 0, self.grid.shape[0] - 1)
        return iy, ix

    def free(self, poly) -> bool:
        iy, ix = self._cells(poly)
        return not self.grid[iy, ix].any()

    def mark(self, poly):
        iy, ix = self._cells(poly)
        self.grid[iy, ix] = True


def _rect(cx, cy, w, d, h):
    c, s = np.cos(h), np.sin(h)
    loc = np.array([[-w / 2, -d / 2], [w / 2, -d / 2], [w / 2, d / 2], [-w / 2, d / 2]])
    return np.c_[cx + loc[:, 0] * c - loc[:, 1] * s, cy + loc[:, 0] * s + loc[:, 1] * c]


def generate_decor(net: RoadNetwork, sdf, x0, y0, res, seed: int) -> dict:
    rng = np.random.default_rng(seed + 31_337)
    look = _SDF(sdf, x0, y0, res)
    bounds = net.bounds
    occ = _Occupancy(bounds)
    centre = np.array([(bounds[0] + bounds[2]) / 2, (bounds[1] + bounds[3]) / 2])
    buildings, trees, lamps = [], [], []
    city = net.kind == "city"

    for r in net.roads:
        pts = r.pts
        seg = np.linalg.norm(np.diff(pts, axis=0), axis=1)
        cum = np.r_[0, np.cumsum(seg)]
        ra, rb = net.junction_radius[r.a] + 3, cum[-1] - net.junction_radius[r.b] - 3

        def at(s):
            x, y = np.interp(s, cum, pts[:, 0]), np.interp(s, cum, pts[:, 1])
            k = int(np.clip(np.searchsorted(cum, s), 1, len(pts) - 1))
            d = pts[k] - pts[k - 1]
            return x, y, np.arctan2(d[1], d[0])

        for side in (-1, 1):
            # lampadaires (ville) tous les ~30 m, en quinconce
            if city:
                for s in np.arange(ra + (15 if side > 0 else 0), rb, 30.0):
                    x, y, h = at(s)
                    n = np.array([-np.sin(h), np.cos(h)]) * side
                    p = np.array([x, y]) + n * (ROAD_HALF_WIDTH + 0.6)
                    lamps.append([round(float(p[0]), 2), round(float(p[1]), 2), round(float(h + (np.pi if side < 0 else 0)), 3)])
            # bâtiments le long de la rue
            p_build = 0.92 if city else 0.06
            s = ra + rng.uniform(0, 6)
            while s < rb - 6:
                w = rng.uniform(10, 22) if city else rng.uniform(9, 14)
                sc = s + w / 2
                if sc > rb - 3:
                    break
                if rng.random() < p_build:
                    x, y, h = at(sc)
                    n = np.array([-np.sin(h), np.cos(h)]) * side
                    d = rng.uniform(10, 18) if city else rng.uniform(8, 12)
                    off = ROAD_HALF_WIDTH + (SIDEWALK_W if city else 4.0) + rng.uniform(0.5, 3.0) + d / 2
                    c = np.array([x, y]) + n * off
                    poly = _rect(c[0], c[1], w, d, h)
                    test = np.vstack([poly, c, (poly[0] + poly[1]) / 2, (poly[2] + poly[3]) / 2])
                    if (look(test[:, 0], test[:, 1]) < -2.5).all() and occ.free(poly):
                        occ.mark(poly)
                        dist_c = np.linalg.norm(c - centre)
                        if city:
                            hgt = rng.uniform(7, 13) + rng.uniform(0, 1) * 28 * np.exp(-(dist_c / 160) ** 2)
                        else:
                            hgt = rng.uniform(4, 7)
                        buildings.append([round(float(c[0]), 2), round(float(c[1]), 2), round(float(w), 2),
                                          round(float(d), 2), round(float(hgt), 2), round(float(h), 3),
                                          PALETTE[int(rng.integers(len(PALETTE)))]])
                s += w + rng.uniform(0.5, 4.0)

    # arbres : forêts (campagne) ou parcs et alignements (ville), jamais sur la route ni dans un bâtiment
    xmin, ymin, xmax, ymax = bounds
    n_try = 9000 if not city else 2500
    blobs = rng.uniform([xmin, ymin], [xmax, ymax], (10 if not city else 4, 2))
    blob_r = rng.uniform(60, 160, len(blobs))
    pts = rng.uniform([xmin - 40, ymin - 40], [xmax + 40, ymax + 40], (n_try, 2))
    dens = np.zeros(n_try)
    for b, rr in zip(blobs, blob_r):
        dens = np.maximum(dens, np.exp(-np.sum((pts - b) ** 2, 1) / (2 * rr ** 2)))
    keep = rng.random(n_try) < (0.08 + 0.9 * dens if not city else 0.02 + 0.6 * dens)
    pts = pts[keep]
    ok = look(pts[:, 0], pts[:, 1]) < (-5.0 if not city else -6.0)
    for p in pts[ok]:
        poly = _rect(p[0], p[1], 2.5, 2.5, 0.0)
        if occ.free(poly):
            occ.mark(poly)
            trees.append([round(float(p[0]), 2), round(float(p[1]), 2), round(float(rng.uniform(0.7, 1.4)), 2),
                          int(rng.integers(0, 2))])
    return {"buildings": buildings, "trees": trees, "lamps": lamps}
