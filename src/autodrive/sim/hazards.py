"""Imprévus : un enfant (ville) ou un animal (campagne) surgit sur la chaussée au dernier moment.

Contrairement aux piétons des passages, il ne regarde pas et ne prévient pas : rien ne l'annonce avant
qu'il s'élance du bord de la route. Il part quand l'agent est à la distance

    d = 0,5 s x v + v² / (2 a) + 1 m

où `a` est le freinage qu'il faudra pour s'arrêter à temps (réaction de 0,5 s comprise). `a` est tiré
dans `hazard_brake` : 3 m/s² = freinage appuyé, 6,5 = freinage d'urgence (le maximum du véhicule est 7).
Avec la proba `hazard_hard`, `a` est entre 9 et 13 : un conducteur qui ne fait que piler (décision toutes
les 0,4 s) n'évite plus que 2 obstacles sur 3 environ. Il faut aussi se déporter ou passer derrière.
La distance suit la vitesse : rouler moins vite en permanence ne rend pas l'épreuve plus facile.

Sa vitesse est choisie pour qu'il soit devant la voiture au moment où elle arriverait sans réagir.
Parfois il se fige au milieu de la voie, puis repart ou fait demi-tour. Il ne court pas dans le flanc d'une
voiture déjà devant lui : dans ce cas il s'arrête à côté. Seul un choc par l'avant est donc une faute.

Troisième sorte d'imprévu (`hazard_parked`) : une voiture mal garée qui déborde sur la voie. Elle est visible de
loin et ne bouge pas ; s'arrêter derrière ne mène à rien, il faut se décaler vers la gauche pour passer.
"""
from __future__ import annotations

import numpy as np

from ..world.pool import C_S, E_S
from ..world.routes import ROUTE_STEP, RH, RJUNC, RX, RY

f32 = np.float32
CAR_HALF = 2.3
NONE, ARMED, ACTIVE = 0, 1, 2
CHILD, ANIMAL, PARKED = 0, 1, 2
RIGHT_EDGE, LEFT_EDGE = -2.25, 5.75       # bords de la chaussée, depuis le centre de la voie de l'agent (m)
MARGIN = 1.2                              # il part de cette distance au-delà du bord
CORRIDOR = np.array([1.45, 1.45, 2.02], f32)   # demi-largeur balayée par la voiture et l'obstacle, selon l'espèce
RADIUS = np.array([0.33, 0.42, 0.98], f32)     # rayon d'un disque de collision
SEEN_RADIUS = np.array([0.42, 0.42, 0.98], f32)     # et rayon vu par le lidar
BODY = np.array([0.0, 0.45, 1.55], f32)   # obstacle long : trois disques, à 0 et ± cette distance (en travers de la
                                          # route pour l'animal, dans son sens pour la voiture)
REAR = np.array([0.0, 0.0, 2.45], f32)    # du centre de l'obstacle à son arrière, côté agent
SPEED = np.array([[1.4, 4.0], [1.4, 8.0], [0.0, 0.0]], f32)
PARKED_SEEN = 55.0                        # la voiture mal garée est perçue à cette distance (m)
SEE_RANGE = 60.0


class Hazards:
    def __init__(self, n: int):
        self.n = n
        z = lambda dt=f32: np.zeros(n, dt)  # noqa: E731
        self.state, self.kind = z(np.int8), z(np.int8)
        self.s, self.u, self.du, self.a = z(), z(), z(), z()          # abscisse, écart latéral (gauche > 0), vitesse, sévérité
        self.freeze_u, self.freeze_t, self.back = z(), z(), z(bool)
        self.px, self.py, self.h = z(), z(), z()                      # point de l'itinéraire et cap de la route
        self.x = np.full((n, 3), 1e6, f32)
        self.y = np.full((n, 3), 1e6, f32)
        self.vx, self.vy = z(), z()
        self.planned_u = np.full(n, np.nan, f32)                      # voiture mal garée déjà visible au loin (launcher)
        self.v0, self.was_on_path = z(), z(bool)                      # vitesse de la voiture quand il surgit ; règle stricte
        self.count, self.avoided, self.hard = z(np.int64), z(np.int64), z(bool)

    def reset(self, env, e):
        self.state[e] = NONE
        self.was_on_path[e] = False
        self.x[e] = self.y[e] = 1e6
        self.vx[e] = self.vy[e] = 0.0
        self.count[e] = self.avoided[e] = 0
        cfg = env.cfg
        if cfg.hazard_prob <= 0:
            return
        for i in e:
            if env.rng.random() < cfg.hazard_prob:
                self._arm(env, int(i), float(env.s[i]) + env.rng.uniform(25.0, cfg.hazard_gap[1]))

    def _arm(self, env, i: int, s: float):
        """Prochain imprévu de l'env i, à partir de l'abscisse s, loin des carrefours, lignes d'arrêt et passages."""
        rng, pool, cfg = env.rng, env.pool, env.cfg
        self.state[i] = NONE
        k = int(env.route_k[i])
        off, n = int(env.roff[i]), int(env.rlen[i])
        lines = pool.stops(k)[:, E_S]
        cws = pool.crosswalk_events(k)[:, C_S]
        for _ in range(12):
            if s > env.hazard_end(i):
                return
            j = min(int(s / ROUTE_STEP), n - 1)
            junction = pool.route_flat[off + max(j - 14, 0):off + min(j + 14, n), RJUNC].max() > 0.5
            if not junction and not np.any(np.abs(lines - s) < 9.0) and not np.any(np.abs(cws - s) < 9.0):
                break
            s += 9.0
        else:
            return
        self.hard[i] = rng.random() < cfg.hazard_hard
        self.place(env, i, s, rng.uniform(9.0, 13.0) if self.hard[i] else rng.uniform(*cfg.hazard_brake))

    def place(self, env, i: int, s: float, a: float):
        """Prépare un imprévu à l'abscisse s ; il surgira quand il faudra freiner à `a` m/s²."""
        pool = env.pool
        j = min(int(s / ROUTE_STEP), int(env.rlen[i]) - 1)
        self.state[i], self.s[i], self.a[i] = ARMED, s, a
        self.kind[i] = ANIMAL if pool.nets[int(pool.route_map[env.route_k[i]])].kind == "countryside" else CHILD
        if env.cfg.hazard_parked > 0 and env.rng.random() < env.cfg.hazard_parked:
            self.kind[i] = PARKED
        self.a[i] = a * env.grip_of(i)                           # sol glissant : il surgit de plus loin, à difficulté égale
        self.px[i], self.py[i], self.h[i] = pool.route_flat[env.roff[i] + j, [RX, RY, RH]]

    def arm_now(self, env, i: int):
        """Épisode court : l'imprévu attend juste au-delà de la distance de déclenchement."""
        self._arm(env, i, float(env.s[i]) + 60.0)
        if self.state[i] == ARMED:
            v = float(env.v[i])
            if self.kind[i] == PARKED:
                return
            self._arm(env, i, float(env.s[i]) + CAR_HALF + self.trigger_distance(v, float(self.a[i])) + env.rng.uniform(0.0, 0.5) * v)

    def trigger_distance(self, v, a):
        return 0.5 * v + v ** 2 / (2 * a) + 1.0

    def _start(self, env, i: int, d: float):
        rng = env.rng
        kind = int(self.kind[i])
        if kind == PARKED:
            u = rng.uniform(-1.55, -1.0)
            self.u[i], self.du[i] = (self.planned_u[i] if np.isfinite(self.planned_u[i]) else u), 0.0
            self.planned_u[i] = np.nan
            self.freeze_u[i], self.freeze_t[i], self.back[i] = 1e3, 0.0, False
            self.state[i] = ACTIVE
            self.count[i] += 1
            return
        v = max(float(env.v[i]), 1.0)
        from_right = rng.random() < 0.6                          # le plus souvent de son côté : on a moins de temps
        u0 = RIGHT_EDGE - MARGIN if from_right else LEFT_EDGE + MARGIN
        side = 1.0 if from_right else -1.0
        aim = rng.uniform(-0.9, 0.9)                             # où il sera quand la voiture arriverait sans freiner
        speed = (aim - u0) * side / max((d + CAR_HALF) / v, 0.2)
        if rng.random() < 0.2:
            speed = rng.uniform(*SPEED[kind])
        self.u[i] = u0
        self.du[i] = side * np.clip(speed, *SPEED[kind])
        freeze = rng.random() < 0.3
        self.freeze_u[i] = rng.uniform(-1.0, 1.0) if freeze else 1e3
        self.freeze_t[i] = rng.uniform(0.8, 3.0) if freeze else 0.0
        self.back[i] = freeze and rng.random() < 0.4
        self.v0[i], self.was_on_path[i] = env.v[i], False
        self.state[i] = ACTIVE
        self.count[i] += 1

    def update(self, env, dt: float) -> np.ndarray:
        """Avance d'un pas. Renvoie les envs dont l'imprévu vient d'être passé sans collision."""
        cleared = np.zeros(self.n, bool)
        if env.cfg.hazard_prob <= 0:
            return cleared
        front = env.s + CAR_HALF
        d = self.s - front
        armed = self.state == ARMED
        due = armed & (d <= np.where(self.kind == PARKED, PARKED_SEEN, self.trigger_distance(env.v, np.maximum(self.a, 0.1))))
        if due.any():
            tr = env.traffic
            for i in np.nonzero(due)[0]:
                lead = tr.active[i] & (tr.s[i] > env.s[i]) & (tr.s[i] < self.s[i] + 9.0)
                slow = env.v[i] < 3.0 and self.kind[i] != PARKED
                seen = np.isfinite(self.planned_u[i])            # déjà visible : elle reste là
                if (slow or d[i] < 2.0 or lead.any()) and not seen:     # à l'arrêt, ou une voiture masque la scène : plus loin
                    self._arm(env, int(i), float(self.s[i]) + env.rng.uniform(15.0, 50.0))
                else:
                    self._start(env, int(i), float(d[i]))

        act = self.state == ACTIVE
        if act.any():
            frozen = act & (np.abs(self.u - self.freeze_u) < 0.45) & (self.freeze_t > 0)
            self.freeze_t = np.where(frozen, self.freeze_t - dt, self.freeze_t).astype(f32)
            turn = frozen & (self.freeze_t <= 0) & self.back
            self.du = np.where(turn, -self.du, self.du).astype(f32)
            self.back &= ~turn
            gap = self.s - (env.s + CAR_HALF)                    # < 0 : l'avant de la voiture a passé sa ligne
            side = (env.lat - self.u) * np.sign(self.du)          # > 0 : la voiture est encore devant lui
            body = 0.95 + RADIUS[self.kind] + BODY[self.kind]
            blocked = act & (self.kind != PARKED) & (gap < 0.3) & (gap > -2 * CAR_HALF - 0.6) & (side > body) & (side < body + 0.7)
            frozen = frozen | blocked
            step = np.where(act & ~frozen, self.du * dt, 0.0)
            self.u = (self.u + step).astype(f32)
            gone = act & (((self.du > 0) & (self.u > LEFT_EDGE + MARGIN)) | ((self.du < 0) & (self.u < RIGHT_EDGE - MARGIN)))
            passed = act & (env.s - CAR_HALF > self.s + 1.0 + REAR[self.kind])
            cleared = gone | passed
            c, s = np.cos(self.h), np.sin(self.h)
            sg = np.sign(self.du)
            car = self.kind == PARKED
            for k, o in enumerate((-1.0, 0.0, 1.0)):
                uu = self.u + np.where(car, 0.0, o * BODY[self.kind] * sg)
                ll = np.where(car, o * BODY[self.kind], 0.0)
                self.x[:, k] = np.where(act, self.px - s * uu + c * ll, 1e6)
                self.y[:, k] = np.where(act, self.py + c * uu + s * ll, 1e6)
            moving = act & ~frozen
            self.vx = np.where(moving, -s * self.du, 0.0).astype(f32)
            self.vy = np.where(moving, c * self.du, 0.0).astype(f32)
            for i in np.nonzero(cleared)[0]:
                self.avoided[i] += 1
                self.x[i] = self.y[i] = 1e6
                self.vx[i] = self.vy[i] = 0.0
                self._arm(env, int(i), float(env.s[i]) + env.rng.uniform(*env.cfg.hazard_gap))
        return cleared

    def info(self, env):
        """(actif et devant, distance pare-chocs -> obstacle, écart latéral à la voiture, vitesse latérale, sur le chemin)."""
        d = self.s - REAR[self.kind] - (env.s + CAR_HALF)
        act = (self.state == ACTIVE) & (d > -2 * CAR_HALF - 1.0 - 2 * REAR[self.kind]) & (d < SEE_RANGE)
        rel = self.u - env.lat
        frozen = act & (self.vx == 0) & (self.vy == 0)
        du = np.where(frozen, 0.0, self.du)
        w = CORRIDOR[self.kind]
        car = self.kind == PARKED
        leaving = ((du > 0) & (rel > w)) | ((du < 0) & (rel < -w)) | (car & (np.abs(rel) > w))      # voie dégagée devant nous
        on_path = act & ~leaving & (d > np.where(car, -2 * REAR[PARKED] - CAR_HALF, -0.5))
        return act, np.where(act, d, 1e3), np.where(act, rel, 0.0), np.where(act, du, 0.0), on_path
