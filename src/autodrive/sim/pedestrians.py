"""Piétons scriptés aux passages piétons, générés le long de l'itinéraire de chaque voiture.

Comportement (règle d'équité : un piéton ne s'engage jamais sous les roues d'une voiture qui ne
peut plus s'arrêter) :
- WAITING  : il attend sur le trottoir (minuterie aléatoire). Certains « flâneurs » ne traversent
  jamais : l'agent ne doit pas s'arrêter pour eux.
- READY    : il manifeste l'intention de traverser. Il ne passe dans cet état que si tous les
  véhicules qui arrivent sont à plus de 3 s du passage (ou s'arrêtent pour lui).
- CROSSING : il traverse à 1,0-1,6 m/s, puis disparaît une fois de l'autre côté.

Le passage est « occupé » (le véhicule doit céder le passage) dès qu'un piéton est READY, ou
CROSSING sans avoir encore dégagé la chaussée.
"""
from __future__ import annotations

import numpy as np

from ..world.pool import C_H, C_HALF, C_S, C_X, C_Y
from ..world.roadnet import ROAD_HALF_WIDTH

f32 = np.float32
WAITING, READY, CROSSING = 0, 1, 2
PED_RADIUS = 0.35
CW_HALF = 1.5            # demi-largeur de la bande piétonne (m)
TTA_MIN = 3.0            # un piéton ne s'engage que si les véhicules sont à plus de 3 s
CAR_LEN = 4.6


class Pedestrians:
    def __init__(self, n: int, m: int = 4):
        self.n, self.m = n, m
        self.active = np.zeros((n, m), bool)
        self.cw = np.zeros((n, m), np.int64)          # ligne de la table des passages (cw_tbl)
        self.u = np.zeros((n, m), f32)                # position le long du passage (m), 0 = axe de la route
        self.dir = np.ones((n, m), f32)
        self.speed = np.ones((n, m), f32)
        self.state = np.zeros((n, m), np.int8)
        self.timer = np.zeros((n, m), f32)
        self.x = np.full((n, m), 1e6, f32)
        self.y = np.full((n, m), 1e6, f32)
        self.vx = np.zeros((n, m), f32)
        self.vy = np.zeros((n, m), f32)
        self.busy = np.zeros((n, m), bool)

    def clear(self, e):
        self.active[e] = False
        self.busy[e] = False
        self.x[e] = 1e6
        self.y[e] = 1e6

    def spawn(self, e: int, row: int, tbl: np.ndarray, rng: np.random.Generator):
        half = float(tbl[row, C_HALF])
        k = 1 if rng.random() < 0.7 else 2
        for j in np.nonzero(~self.active[e])[0][:k]:
            side = 1.0 if rng.random() < 0.5 else -1.0
            self.active[e, j] = True
            self.cw[e, j] = row
            self.dir[e, j] = -side
            self.speed[e, j] = rng.uniform(1.0, 1.6)
            r = rng.random()
            if r < 0.2:                    # flâneur : reste sur le trottoir
                self.state[e, j], self.timer[e, j], self.u[e, j] = WAITING, 1e9, side * half
            elif r < 0.45:                 # déjà engagé (la voiture est encore loin : ~100 m)
                self.state[e, j], self.u[e, j] = CROSSING, rng.uniform(-half, half) * 0.9
            else:
                self.state[e, j], self.timer[e, j], self.u[e, j] = WAITING, rng.uniform(0, 8), side * half
        self._positions(np.array([e]))

    def spawn_busy(self, e: int, row: int, tbl: np.ndarray, rng: np.random.Generator):
        """Curriculum : un piéton déjà engagé sur le passage (ou sur le point de l'être)."""
        half = float(tbl[row, C_HALF])
        free = np.nonzero(~self.active[e])[0]
        if not len(free):
            return
        j = free[0]
        side = 1.0 if rng.random() < 0.5 else -1.0
        self.active[e, j], self.cw[e, j], self.dir[e, j] = True, row, -side
        self.speed[e, j] = rng.uniform(1.0, 1.6)
        if rng.random() < 0.6:
            self.state[e, j], self.u[e, j] = CROSSING, side * rng.uniform(-0.6, 1.0) * half
        else:
            self.state[e, j], self.timer[e, j], self.u[e, j] = READY, rng.uniform(0.3, 1.0), side * half
        self._positions(np.array([e]))
        self.busy[e] = self.active[e] & ((self.state[e] == READY) |
                                         ((self.state[e] == CROSSING) & (self.dir[e] * self.u[e] < ROAD_HALF_WIDTH + 0.5)))

    def spawn_idle(self, e: int, row: int, tbl: np.ndarray, rng: np.random.Generator):
        """Entraînement : des gens immobiles au bord du passage (un seul la moitié du temps, sinon un petit groupe). Deux fois
        sur trois personne ne traversera jamais, sinon l'un d'eux hésite puis y va."""
        half = float(tbl[row, C_HALF])
        never = rng.random() < 0.67
        for q, j in enumerate(np.nonzero(~self.active[e])[0][:1 if rng.random() < 0.5 else int(rng.integers(2, 5))]):
            side = 1.0 if rng.random() < 0.5 else -1.0
            self.active[e, j], self.cw[e, j], self.dir[e, j] = True, row, -side
            self.speed[e, j] = rng.uniform(1.0, 1.6)
            self.state[e, j], self.u[e, j] = WAITING, side * (half + rng.uniform(0.0, 1.0))
            self.timer[e, j] = 1e9 if never or q else rng.uniform(0.0, 4.0)
        self._positions(np.array([e]))

    def update(self, dt: float, tbl: np.ndarray, veh_front: np.ndarray, veh_v: np.ndarray,
               veh_active: np.ndarray, ego_s: np.ndarray, rng: np.random.Generator):
        """veh_* : (n, V) véhicules qui suivent l'itinéraire (ego en colonne 0, puis le trafic)."""
        act = self.active
        if not act.any():
            self.busy[:] = False
            return
        s_cw = tbl[self.cw, C_S]                                             # (n, m)
        half = tbl[self.cw, C_HALF]
        d = s_cw[:, :, None] - CW_HALF - veh_front[:, None, :]               # (n, m, V)
        v = veh_v[:, None, :]
        va = veh_active[:, None, :]
        occupying = (d < 0) & (d > -(CAR_LEN + 2 * CW_HALF))
        yielding = (d >= 0) & (d < 25.0) & (v < 1.0)
        tta = np.where(d >= 0, d / np.maximum(v, 0.1), np.inf)
        tta = np.where(occupying, 0.0, tta)
        tta = np.where(yielding | ~va, np.inf, tta)
        safe = tta.min(-1) > TTA_MIN

        self.timer -= dt
        go_ready = act & (self.state == WAITING) & (self.timer <= 0) & safe
        self.state[go_ready] = READY
        self.timer[go_ready] = rng.uniform(0.5, 1.2, int(go_ready.sum()))
        go_cross = act & (self.state == READY) & (self.timer <= 0)
        self.state[go_cross] = CROSSING
        crossing = act & (self.state == CROSSING)
        self.u = np.where(crossing, self.u + self.dir * self.speed * dt, self.u).astype(f32)

        done = crossing & (self.dir * self.u > half)
        behind = act & (ego_s[:, None] - s_cw > 40.0)
        self.active &= ~(done | behind)
        self.busy = self.active & ((self.state == READY) |
                                   ((self.state == CROSSING) & (self.dir * self.u < ROAD_HALF_WIDTH + 0.5)))
        self._positions(slice(None))

    def _positions(self, e):
        row = self.cw[e]
        tbl = self._tbl
        h = tbl[row, C_H]
        nx, ny = -np.sin(h), np.cos(h)
        act = self.active[e]
        self.x[e] = np.where(act, tbl[row, C_X] + self.u[e] * nx, 1e6)
        self.y[e] = np.where(act, tbl[row, C_Y] + self.u[e] * ny, 1e6)
        moving = act & (self.state[e] == CROSSING)
        self.vx[e] = np.where(moving, self.dir[e] * self.speed[e] * nx, 0.0)
        self.vy[e] = np.where(moving, self.dir[e] * self.speed[e] * ny, 0.0)

    def bind(self, tbl: np.ndarray):
        self._tbl = tbl
