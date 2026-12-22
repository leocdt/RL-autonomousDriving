"""Foule : piétons aux passages (vus par l'agent) et passants sur les trottoirs (décor).

- `CrowdPeds` : comme `Pedestrians` (mêmes états, même règle d'équité des 3 s), mais plus de monde par
  passage, avec des positions réparties sur la largeur de la bande.
- `Strollers` : passants qui marchent sur les trottoirs et tournent au coin des rues. Ils ne traversent
  jamais et l'agent ne les reçoit pas : son lidar s'arrête au bord de la chaussée.
"""
from __future__ import annotations

import numpy as np

from ..sim.pedestrians import CROSSING, WAITING, Pedestrians
from ..world.pool import C_H, C_HALF, C_X, C_Y
from ..world.roadnet import ROAD_HALF_WIDTH

f32 = np.float32


class CrowdPeds(Pedestrians):
    def __init__(self, per_crosswalk: tuple[int, int], m: int = 24):
        super().__init__(1, m)
        self.per_crosswalk = per_crosswalk
        self.side_off = np.zeros((1, m), f32)          # décalage dans la largeur de la bande (m)

    def spawn(self, e: int, row: int, tbl: np.ndarray, rng: np.random.Generator):
        half = float(tbl[row, C_HALF])
        n = int(rng.integers(self.per_crosswalk[0], self.per_crosswalk[1] + 1))
        for j in np.nonzero(~self.active[e])[0][:n]:
            side = 1.0 if rng.random() < 0.5 else -1.0
            self.active[e, j], self.cw[e, j], self.dir[e, j] = True, row, -side
            self.speed[e, j] = rng.uniform(1.0, 1.6)
            # à 0,9 m au plus de l'axe : au-delà, il toucherait une voiture correctement arrêtée au ras de la bande
            self.side_off[e, j] = rng.uniform(-0.9, 0.9)
            back = float(rng.uniform(0.0, 1.0))        # attente un peu en retrait, pas tous alignés
            r = rng.random()
            if r < 0.15:
                self.state[e, j], self.timer[e, j], self.u[e, j] = WAITING, 1e9, side * (half + back)
            elif r < 0.4:
                self.state[e, j], self.u[e, j] = CROSSING, rng.uniform(-half, half) * 0.9
            else:
                self.state[e, j], self.timer[e, j], self.u[e, j] = WAITING, rng.uniform(0, 8), side * (half + back)
        self._positions(np.array([e]))

    def _positions(self, e):
        super()._positions(e)
        h = self._tbl[self.cw[e], C_H]
        act = self.active[e]
        self.x[e] = np.where(act, self.x[e] + self.side_off[e] * np.cos(h), 1e6)
        self.y[e] = np.where(act, self.y[e] + self.side_off[e] * np.sin(h), 1e6)


class Strollers:
    """Passants : chacun suit le trottoir de droite d'une rue, puis tourne au coin du pâté de maisons."""

    OFFSET = ROAD_HALF_WIDTH + 1.35

    def __init__(self, net, count: int, rng, avoid=None, radius: float = 95.0):
        self.net, self.count, self.rng, self.radius = net, count if net.kind == "city" else 0, rng, radius
        self.avoid = avoid                              # avoid(x, y) -> True si la zone n'est plus un trottoir
        self.paths: dict[tuple[int, int], tuple[np.ndarray, np.ndarray]] = {}
        self.w: list[list | None] = [None] * self.count  # [clé, abscisse, vitesse, décalage latéral]
        self.next: dict[tuple[int, int], tuple[int, int]] = {}
        if self.count:
            self._build()

    def _build(self):
        net = self.net
        core = {}
        for ri, road in enumerate(net.roads):
            for u in (road.a, road.b):
                v = road.other(u)
                pts = road.points_from(u)
                s = np.r_[0.0, np.cumsum(np.linalg.norm(np.diff(pts, axis=0), axis=1))]
                s0, s1 = net.junction_radius[u], s[-1] - net.junction_radius[v]
                if s1 - s0 < 8:
                    continue
                ss = np.linspace(s0, s1, max(int((s1 - s0) / 2), 2))
                p = np.c_[np.interp(ss, s, pts[:, 0]), np.interp(ss, s, pts[:, 1])]
                d = np.gradient(p, axis=0)
                d /= np.linalg.norm(d, axis=1, keepdims=True)
                core[(ri, u)] = (p + np.c_[d[:, 1], -d[:, 0]] * self.OFFSET, d)
        for (ri, u), (p, d) in core.items():
            v = net.roads[ri].other(u)
            best, turn = None, -10.0                    # rue suivante : la première à droite
            for ro in net.incident(v):
                if ro == ri or (ro, v) not in core:
                    continue
                a = np.arctan2(*core[(ro, v)][1][0][::-1]) - np.arctan2(*d[-1][::-1])
                a = (a + np.pi) % (2 * np.pi) - np.pi
                if best is None or a < turn:
                    best, turn = ro, a
            if best is None:
                continue
            q, dq = core[(best, v)]
            e0, e1 = p[-1], q[0]                        # coin arrondi (Bézier) entre les deux trottoirs
            den = d[-1][0] * dq[0][1] - d[-1][1] * dq[0][0]
            k = (e0 + e1) / 2
            if abs(den) > 0.2:
                t = ((e1 - e0)[0] * dq[0][1] - (e1 - e0)[1] * dq[0][0]) / den
                if 0 < t < 25:
                    k = e0 + d[-1] * t
            w = np.linspace(0, 1, 10)[1:, None]
            arc = (1 - w) ** 2 * e0 + 2 * (1 - w) * w * k + w ** 2 * e1
            full = np.vstack([p, arc])
            s = np.r_[0.0, np.cumsum(np.linalg.norm(np.diff(full, axis=0), axis=1))]
            self.paths[(ri, u)] = (full, s)
            self.next[(ri, u)] = (best, v)
        self.keys = [k for k in self.paths if self.next[k] in self.paths]
        self.mid = np.array([self.paths[k][0][len(self.paths[k][0]) // 2] for k in self.keys])

    def _pos(self, w):
        pts, s = self.paths[w[0]]
        i = int(np.clip(np.searchsorted(s, w[1]), 1, len(s) - 1))
        t = (w[1] - s[i - 1]) / max(s[i] - s[i - 1], 1e-6)
        d = pts[i] - pts[i - 1]
        L = float(np.hypot(*d)) or 1.0
        p = pts[i - 1] + d * t
        return p[0] + d[1] / L * w[3], p[1] - d[0] / L * w[3], float(np.arctan2(d[1], d[0]))

    def step(self, ex: float, ey: float, dt: float, r_min: float = 45.0) -> list:
        """Avance d'un pas ; renvoie [[id, x, y, cap, 1, 0], ...] (même format que les piétons)."""
        out, rng = [], self.rng
        for i in range(self.count):
            w = self.w[i]
            if w is None:
                if not len(self.keys):
                    break
                near = np.nonzero(np.hypot(self.mid[:, 0] - ex, self.mid[:, 1] - ey) < self.radius)[0]
                if not len(near):
                    continue
                k = self.keys[int(rng.choice(near))]
                w = [k, float(rng.uniform(0, self.paths[k][1][-1])), float(rng.uniform(0.9, 1.5)),
                     float(rng.uniform(-0.55, 0.75))]
                x, y, _ = self._pos(w)
                if np.hypot(x - ex, y - ey) < r_min or (self.avoid and self.avoid(x, y)):
                    continue
                self.w[i] = w
            w[1] += w[2] * dt
            if w[1] > self.paths[w[0]][1][-1]:
                w[1] -= self.paths[w[0]][1][-1]
                w[0] = self.next[w[0]]
                if w[0] not in self.paths:
                    self.w[i] = None
                    continue
            x, y, h = self._pos(w)
            if np.hypot(x - ex, y - ey) > self.radius * 1.2 or (self.avoid and self.avoid(x, y)):
                self.w[i] = None
                continue
            out.append([1000 + i, round(x, 2), round(y, 2), round(h, 2), 1, 0])
        return out
