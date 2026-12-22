"""Places de stationnement le long d'une rue de la carte, pour enchaîner conduite puis stationnement.

On cherche sur l'itinéraire un tronçon droit et dégagé, et on y pose la scène de `ParkingEnv` :
repère local d'origine le bord droit de la chaussée, axe x dans le sens de la marche. La place, les
voitures garées et le trottoir du fond sont ceux de l'environnement d'entraînement ; en face, la rangée de
voitures ou le trottoir est remplacé par le bord opposé de la rue (voir FAR pour le créneau).
"""
from __future__ import annotations

from dataclasses import dataclass

import numpy as np

from ..sim.parking_env import BATAILLE, CRENEAU, EPI, ParkingConfig, ParkingEnv
from ..world.pool import C_S, E_S, MapPool
from ..world.roadnet import ROAD_HALF_WIDTH
from ..world.routes import RH, RJUNC, RS, RX, RY

HALF_WINDOW = 17.0         # demi-longueur de rue réservée (m)
STRIP_X = 13.2             # demi-longueur de la bande de stationnement dessinée
# écart entre le bord de chaussée et la première ligne de places. L'agent roule à 2,25 m du bord ; en
# bataille, sa réussite dépend beaucoup de la distance de départ aux places (63 % à 2,5 m, 97 % à 3,5 m)
EDGE = {BATAILLE: 1.25, EPI: 0.75, CRENEAU: 0.0}
# largeur de manœuvre donnée à l'agent, depuis la ligne des places. En créneau, le bord opposé était
# toujours à 6 m à l'entraînement et l'agent s'en sert de repère : 92 % de réussite à 6 m, 0 % à 8 m (la vraie
# largeur ; scripts/parking_generalization.py). On lui impose donc cette limite de 6 m : une ligne virtuelle, à l'intérieur de la chaussée.
FAR = {BATAILLE: 2 * ROAD_HALF_WIDTH + 1.25, EPI: 2 * ROAD_HALF_WIDTH + 0.75, CRENEAU: 6.0}
DEPTH = {BATAILLE: 6.0, EPI: 5.9, CRENEAU: 2.3}
# où s'arrêter (centre de la voiture, repère local) : milieu des départs vus à l'entraînement
STOP_X = {BATAILLE: -7.5, EPI: -8.5, CRENEAU: 7.8}


@dataclass
class Site:
    kind: int
    s: float                 # abscisse de l'origine sur l'itinéraire
    ox: float
    oy: float
    h: float
    road: int
    from_node: int

    def to_world(self, x, y, yaw):
        c, s = np.cos(self.h), np.sin(self.h)
        return self.ox + c * x - s * y, self.oy + s * x + c * y, yaw + self.h

    def to_local(self, x, y, yaw):
        c, s = np.cos(self.h), np.sin(self.h)
        dx, dy = x - self.ox, y - self.oy
        return c * dx + s * dy, -s * dx + c * dy, (yaw - self.h + np.pi) % (2 * np.pi) - np.pi

    def contains(self, x, y, margin=0.0) -> bool:
        lx, ly, _ = self.to_local(x, y, 0.0)
        return abs(lx) < STRIP_X + margin and -DEPTH[self.kind] - 2.5 - margin < ly < EDGE[self.kind] + margin


def find_sites(pool: MapPool, k: int, kind: int, min_s: float = 180.0) -> list[Site]:
    """Emplacements possibles sur l'itinéraire k (tronçon droit, sans carrefour ni passage piéton)."""
    route, m = pool.route(k), int(pool.route_map[k])
    path, net = pool.route_paths[k], pool.nets[m]
    lines, cws = pool.stops(k)[:, E_S], pool.crosswalk_events(k)[:, C_S]
    out = []
    s_all = route[:, RS]
    for s0 in np.arange(min_s, float(s_all[-1]) - HALF_WINDOW - 6.0, 4.0):
        w = (s_all > s0 - HALF_WINDOW - 4) & (s_all < s0 + HALF_WINDOW + 2)
        r = route[w]
        if len(r) < 10 or (r[:, RJUNC] > 0.5).any():
            continue
        if any(s0 - HALF_WINDOW - 3 < q < s0 + HALF_WINDOW + 5 for q in lines) or \
           any(s0 - HALF_WINDOW - 6 < q < s0 + HALF_WINDOW + 5 for q in cws):
            continue
        i = int(np.argmin(np.abs(s_all - s0)))
        a, b = r[0, [RX, RY]], r[-1, [RX, RY]]
        t = (b - a) / np.linalg.norm(b - a)
        dev = (r[:, RX] - a[0]) * -t[1] + (r[:, RY] - a[1]) * t[0]
        if np.abs(dev).max() > 0.3:
            continue
        h = float(np.arctan2(t[1], t[0]))
        c = route[i, [RX, RY]].astype(float)
        off = ROAD_HALF_WIDTH / 2 + 0.25 + EDGE[kind]                    # voie (à 1,75 m de l'axe) -> bord droit
        o = c + np.array([t[1], -t[0]]) * off
        site = Site(kind, float(s0), float(o[0]), float(o[1]), h, *_road_of(net, path, c, h))
        gx, gy = np.meshgrid(np.linspace(-STRIP_X, STRIP_X, 14), np.linspace(-DEPTH[kind] - 2.0, -0.9, 6))
        wx, wy, _ = site.to_world(gx.ravel(), gy.ravel(), 0.0)
        sdf = pool.sdf(m)
        ix = ((wx - pool.map_x0[m]) / pool.res).astype(int)
        iy = ((wy - pool.map_y0[m]) / pool.res).astype(int)
        inside = (ix >= 0) & (iy >= 0) & (ix < sdf.shape[1]) & (iy < sdf.shape[0])
        if (sdf[iy[inside], ix[inside]] > 0).any():                       # une autre route passe là
            continue
        out.append(site)
    return out


def _road_of(net, path, c, h) -> tuple[int, int]:
    best = (1e9, -1, -1)
    for u, v in zip(path[:-1], path[1:]):
        r = net.road_between(u, v)
        d = float(np.min(np.linalg.norm(net.roads[r].pts - c, axis=1)))
        if d < best[0]:
            best = (d, r, u)
    return best[1], best[2]


class SiteParking(ParkingEnv):
    """`ParkingEnv` dont la scène est posée le long de la rue et dont le départ est la pose réelle de l'agent."""

    def __init__(self, kind: int, occupancy: float, seed: int, messy: float = 0.0, row_ends=ParkingConfig.row_ends,
                 far: float | None = None):
        super().__init__(ParkingConfig(num_envs=1, difficulty=1.0, near_start=0.0, types=(kind,), occupancy=occupancy,
                                       messy=messy, row_ends=row_ends), seed=seed)
        kind, boxes, goal, spot, start, bounds = super()._scenario(0)
        far = far or FAR[kind]
        boxes = [b for b in boxes if b[1] < 4.0] + [(0.0, far + 0.5, 0.0, 50.0, 1.0)]
        self._fixed = [kind, boxes, goal, spot, start, (bounds[0], bounds[1], bounds[2], far)]
        self.started = False

    def _scenario(self, i: int):
        return tuple(self._fixed)

    def _reset_envs(self, e):
        if not self.started:                                               # garder la pose finale
            super()._reset_envs(e)

    def begin(self, x: float, y: float, yaw: float, steer: float) -> np.ndarray:
        self._fixed[4] = (x, y, yaw)
        obs = self.reset()
        self.steer[:] = np.clip(steer, -self.cfg.max_steer, self.cfg.max_steer)
        self.started = True
        return self._observe(np.arange(1)) if steer else obs


def clear_decor(decor: dict, site: Site) -> dict:
    """Retire les bâtiments, arbres et lampadaires qui empiètent sur la bande de stationnement."""
    def hits(b):
        c, s = np.cos(b[5]), np.sin(b[5])
        u, v = np.meshgrid(np.linspace(-b[2] / 2, b[2] / 2, 9), np.linspace(-b[3] / 2, b[3] / 2, 9))
        lx, ly, _ = site.to_local(b[0] + u * c - v * s, b[1] + u * s + v * c, 0.0)
        return bool(((np.abs(lx) < STRIP_X + 0.5) & (ly > -DEPTH[site.kind] - 2.6) & (ly < 1.0)).any())
    return {"buildings": [b for b in decor["buildings"] if not hits(b)],
            "trees": [t for t in decor["trees"] if not site.contains(t[0], t[1], 2.0)],
            "lamps": [q for q in decor["lamps"] if not site.contains(q[0], q[1], 0.3)]}
