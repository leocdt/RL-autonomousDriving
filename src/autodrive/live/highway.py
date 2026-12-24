"""L'autoroute dans le launcher : une insertion, quelques kilomètres de circulation, puis une sortie.

La simulation est celle de l'entraînement (`sim/highway.py`), dans le repère de la route ; ici on la courbe dans le plan,
on explique les décisions du réseau et on exécute ce que l'utilisateur provoque. Même format d'images que la ville, plus :
`c` : [n°, x, y, cap, vitesse, gabarit, clignotant, accélération] ; `hw` : situation sur l'autoroute (voir `_situation`).
"""
from __future__ import annotations

import numpy as np

from ..export3d import R2
from ..sim.highway import (TRAINING_OFF, CAR, EGO_L, FAST, LANE_W, LENGTH, REASONS, RUNNING, SHOULDER, TRUCK, WIDTH, HighwayConfig, HighwayEnv)

HIGHWAY_CKPT = "runs/autoroute/final.pt"
DENSITY = ((0.35, 0.45), (0.65, 0.75), (0.95, 1.0))            # circulation légère, dense, très dense
PANIC = (0.0, 0.002, 0.008)                                    # freinages brusques (par voiture et par seconde)
BEFORE, AFTER, STEP = 700.0, 1100.0, 5.0                       # route dessinée avant et après le trajet (m), un point tous les 5 m


class Axis:
    """Bord droit de la voie de droite, courbé dans le plan : (s, y) sur la route -> (x, y, cap) dans le monde."""

    def __init__(self, env: HighwayEnv, end: float):
        self.s = np.arange(-BEFORE, end + AFTER, STEP)
        k = env.curvature(self.s[None])[0]
        h = np.concatenate([[0.0], np.cumsum(0.5 * (k[1:] + k[:-1]) * STEP)])
        i0 = int(np.searchsorted(self.s, 0.0))
        self.h = h - h[i0]
        mid = 0.5 * (self.h[1:] + self.h[:-1])
        self.x = np.concatenate([[0.0], np.cumsum(np.cos(mid) * STEP)])
        self.y = np.concatenate([[0.0], np.cumsum(np.sin(mid) * STEP)])
        self.x -= self.x[i0]
        self.y -= self.y[i0]

    def world(self, s, y):
        x0, y0, h = (np.interp(s, self.s, q) for q in (self.x, self.y, self.h))
        return x0 - np.sin(h) * y, y0 + np.cos(h) * y, h


def _countryside(axis: Axis, width: float, rng) -> dict:
    """Arbres et quelques bâtiments de part et d'autre, à bonne distance des chaussées et des bretelles."""
    trees, houses = [], []
    lo, hi = axis.s[0], axis.s[-1]
    for side in (-1, 1):
        s = lo
        while s < hi:                                          # bosquets, haies, arbres isolés
            s += rng.exponential(55.0)
            near = 26.0 if side < 0 else width + 14.0
            off = near + rng.gamma(1.6, 22.0)
            for _ in range(int(rng.choice([1, 2, 5, 9, 14], p=[0.3, 0.25, 0.2, 0.15, 0.1]))):
                ds, dy = rng.normal(0, 14), abs(rng.normal(0, 10))
                x, y, _ = axis.world(np.clip(s + ds, lo, hi), side * off + (side * dy if side < 0 else dy))
                trees.append([round(float(x), 1), round(float(y), 1), round(float(rng.uniform(0.8, 1.5)), 2), int(rng.integers(0, 3))])
        for s in np.arange(lo + 200, hi - 200, 420.0):
            if rng.random() < 0.55:
                off = (110.0 if side < 0 else width + 95.0) + rng.uniform(0, 120)
                for q in range(int(rng.integers(1, 4))):
                    x, y, h = axis.world(s + 28.0 * q + rng.uniform(-6, 6), side * off if side < 0 else off)
                    houses.append([round(float(x), 1), round(float(y), 1), round(float(rng.uniform(9, 18)), 1), round(float(rng.uniform(8, 11)), 1),
                                   round(float(rng.uniform(4, 7)), 1), round(float(h + rng.uniform(-0.3, 0.3)), 3), int(rng.integers(0, 6))])
    return {"buildings": houses, "trees": trees, "lamps": []}


def describe(env: HighwayEnv, axis: Axis, rng) -> dict:
    """Carte au format du visualiseur ; `highway` décrit la chaussée, `roads` ne sert qu'à la mini-carte."""
    n, end = int(env.lanes[0]), float(env.exit_end[0])
    width = 2 * n * LANE_W + 12.0
    ours, other = 0.5 * n * LANE_W, 1.5 * n * LANE_W + 4.4
    line = lambda y, a=axis.s[0], b=axis.s[-1]: R2(np.stack(axis.world(np.arange(a, b, 20.0), y)[:2], 1))  # noqa: E731
    ramp_in = [axis.world(s, -LANE_W / 2 - max(0.0, -s) ** 2 / 900.0)[:2] for s in np.arange(-260.0, 41.0, 20.0)]
    ramp_out = [axis.world(s, -LANE_W / 2 - max(0.0, s - end) ** 2 / 900.0)[:2] for s in np.arange(end - 40, end + 261.0, 20.0)]
    pts = np.array([axis.x, axis.y])
    return {"kind": "highway", "bounds": R2([*(pts.min(1) - 500), *(pts.max(1) + 500)]), "road_half_width": n * LANE_W / 2 + 1.5,
            "lane_width": LANE_W, "roads": [{"pts": p} for p in (line(ours), line(other), R2(ramp_in), R2(ramp_out))],
            "nodes": [], "signals": [], "crosswalks": [], "decor": _countryside(axis, width, rng),
            "highway": {"axis": np.round(np.stack([axis.x, axis.y, axis.h], 1), 4).tolist(),
                        "s0": float(axis.s[0]), "step": STEP, "lanes": n, "shoulder": SHOULDER, "entry": round(float(env.entry_end[0]), 1),
                        "exit": [round(float(env.exit_s[0]), 1), round(end, 1)], "limit": int(round(float(env.vlim[0]) * 3.6))}}


class Why:
    """Pourquoi l'agent ralentit : la même question au réseau, sans la voiture de devant, sans celles de gauche, de droite, sans la sortie."""

    GROUPS = ("front", "left", "right", "way")

    def __init__(self, env: HighwayEnv, agent):
        self.env, self.agent = env, agent
        c, r = env.obs_slices["cars"].start, env.obs_slices["route"].start
        gone = np.array([0, 1.8, 0, 0, 0, 0], np.float32)
        self.erase = [[(c + 12, gone)], [(c + 24, gone), (c + 30, gone)], [(c, gone), (c + 6, gone)],
                      [(r, np.array([1, 0, 1, 0], np.float32))]]
        if "near" in env.obs_slices:                               # distances précises : (droite, sa voie, gauche) x (devant, derrière)
            a, one = env.obs_slices["near"].start, np.ones(1, np.float32)
            for k, at in ((0, (2,)), (1, (4, 5)), (2, (0, 1))):
                self.erase[k] += [(a + q, one) for q in at]
        if "far" in env.obs_slices:                                # la deuxième voie fait partie de « à gauche »
            self.erase[1].append((env.obs_slices["far"].start, np.array([0, 1, 1, 0] * 2, np.float32)))

    def kmh(self, a):
        return (a + 1) / 2 * 1.1 * float(self.env.vlim[0]) * 3.6

    def __call__(self, obs):
        o = np.repeat(obs, 5, 0)
        for k, blocks in enumerate(self.erase, 1):
            for at, neutral in blocks:
                o[k, at:at + len(neutral)] = neutral
        a = np.asarray(self.agent(o))
        v = self.kmh(a[:, 1])
        return a[:1], float(v[0]), [round(float(x - v[0]), 1) for x in v[1:]]


def _window(env: HighwayEnv, gaps, there, j, q: int) -> list | None:
    """Fenêtre dans la voie q (0 à droite, 2 à gauche), pour l'affichage : [place devant, place derrière, temps avant que
    celle de derrière arrive, suffisante 0/1]. Le réseau ne reçoit pas ce verdict."""
    v = float(env.v[0])
    front = float(gaps[0, q, 0]) if there[0, q, 0] else 180.0
    back = float(gaps[0, q, 1]) if there[0, q, 1] else 180.0
    dv = max(float(env.ov[0, j[0, q, 1]]) - v, 0.0) if there[0, q, 1] else 0.0
    dvf = max(v - float(env.ov[0, j[0, q, 0]]), 0.0) if there[0, q, 0] else 0.0
    arrives = back / dv if dv > 0.5 else 99.0
    later = back - 2.0 * dv                                    # deux secondes pour se déporter
    ok = later > 0.4 * (v + dv) and dv ** 2 / (2 * max(later - 3.0, 0.1)) < 1.8 and front > 6.0 + 0.5 * v * (dvf > 1) + dvf ** 2 / 6
    return [round(front, 1), round(back, 1), round(min(arrives, 99.0), 1), int(ok)]


class Recorder:
    def __init__(self, env: HighwayEnv, axis: Axis):
        self.env, self.axis, self.cum = env, axis, 0.0

    def cars(self) -> list:
        env, ax = self.env, self.axis
        on = np.nonzero(env.on[0])[0]
        aim = (env.olane[0] + 0.5) * LANE_W - env.oy[0]
        side = np.where(aim > 0.1, 1, np.where(aim < -0.1, -1, 0))                       # change de voie : clignotant
        ox, oy, oh = ax.world(env.os[0, on], env.oy[0, on])
        oh = oh + np.arctan2(side[on] * 1.0, np.maximum(env.ov[0, on], 5.0))
        return [[int(env.serial[0, i]) + 1000, *R2([ox[q], oy[q]]), round(float(oh[q]), 3), round(float(env.ov[0, i]), 2), int(env.okind[0, i]),
                 int(side[i]), round(float(env.oa[0, i]), 1)] for q, i in enumerate(on)]

    def frame(self, decision) -> dict:
        env, ax = self.env, self.axis
        a, kmh, fx = decision
        x, y, h = ax.world(env.s[0], env.y[0])
        return {"e": [*R2([x, y]), round(float(h + env.psi[0]), 4), round(float(env.steer[0]), 4), round(float(env.v[0]), 2),
                      round(float(env.limit()[0]), 2)],
                "c": self.cars(), "p": [], "l": [], "r": round(self.cum, 2), "a": [round(float(a[0, 0]), 2), round(kmh, 1), round(float(env.limit()[0]) * 3.6)],
                "fx": fx, "hw": self._situation(ax)}

    def _situation(self, ax) -> dict:
        env, e = self.env, np.arange(1)
        j, d, there = env.neighbours(e)
        lane, n = int(env.lane_of(env.y)[0]), int(env.lanes[0])
        drift = float(env.v[0] * np.sin(env.psi[0]))
        out = {"lane": lane, "n": n, "s": round(float(env.s[0]), 1), "passed": int(env.passed[0]),
               "entry": round(float(env.entry_end[0] - env.s[0]), 1), "exit": round(float(env.exit_s[0] - env.s[0]), 1),
               "blink": 1 if drift > 0.35 else (-1 if drift < -0.35 else 0),
               "near": [int(env.serial[0, j[0, q, s]]) + 1000 if there[0, q, s] else 0 for q in range(3) for s in range(2)]}      # droite, sa voie, gauche ; devant, derrière
        if there[0, 1, 0]:
            q = j[0, 1, 0]
            out["front"] = [round(float(d[0, 1, 0]), 1), round(float(env.ov[0, q]) * 3.6), int(env.okind[0, q])]
        for q, name, ok in ((2, "left", lane + 1 < n), (0, "right", lane > 0)):
            if ok:
                out[name] = _window(env, d, there, j, q)
        return out


def provoke(env: HighwayEnv, what: str) -> str | None:
    """Imprévus demandés par l'utilisateur ; renvoie un message si c'est impossible ici."""
    e = np.arange(1)
    j, d, there = env.neighbours(e)
    if what == "panic":
        if not there[0, 1, 0] or d[0, 1, 0] > 90:
            return "Aucune voiture assez proche devant"
        env.opanic[0, j[0, 1, 0]] = 2.5
        return None
    if what == "crossing":                                     # un bolide arrive par la gauche
        lane = min(max(int(env.lane_of(env.y)[0]), 0) + 1, int(env.lanes[0]) - 1)
        free = np.nonzero(~env.on[0])[0]
        i = int(free[0]) if len(free) else int(np.argmax(np.abs(env.os[0] - env.s[0])))
        s = float(env.s[0]) - 110.0
        near = env.on[0] & (np.arange(env.k) != i) & (np.abs(env.oy[0] - (lane + 0.5) * LANE_W) < 3.0) & (np.abs(env.os[0] - s) < 25)
        if near.any():
            return "Impossible maintenant : la voie de gauche est occupée derrière"
        v = min(max(float(env.v[0]) + 11.0, 36.0), 46.0)
        env.on[0, i], env.os[0, i], env.oy[0, i], env.olane[0, i], env.ov[0, i], env.ov0[0, i] = True, s, (lane + 0.5) * LANE_W, lane, v, v + 1
        env.okind[0, i], env.oL[0, i], env.oW[0, i], env.oT[0, i] = FAST, LENGTH[CAR], WIDTH[CAR], 1.0
        env.opanic[0, i], env.owait[0, i], env.serial[0, i] = 0.0, 4.0, env.next_id
        env.next_id += 1
        return None
    if what == "parked":                                       # le camion de droite déboîte devant nous
        lane = int(env.lane_of(env.y)[0])
        ds = env.os[0] - env.s[0]
        ok = env.on[0] & (env.olane[0] == lane - 1) & (ds > 25.0 + 0.6 * float(env.v[0])) & (ds < 130.0) & (env.ov[0] < float(env.v[0]) + 1)
        if lane < 1 or not ok.any():
            return "Il faut être à gauche, avec quelqu'un à dépasser devant"
        i = int(np.argmin(np.where(ok, ds, 1e9)))
        env.olane[0, i] = lane
        env.owait[0, i] = 6.0
        return None
    return None


def run(agent, env_cfg: dict, o: dict, ctl, policy: str):
    """Une course complète, image par image (mêmes messages que `Engine.run`)."""
    rng = np.random.default_rng(o["seed"])
    keep = {k: v for k, v in env_cfg.items() if k in HighwayConfig.__dataclass_fields__ and k != "num_envs"}
    keep = {k: tuple(v) if isinstance(v, list) else v for k, v in keep.items()}
    rain, fog = o["weather"] == "rain", o["weather"] == "fog"
    cfg = HighwayConfig(**{**keep, **TRAINING_OFF, "num_envs": 1, "action_repeat": 1, "difficulty": 1.0, "density": DENSITY[o["traffic"]],
                           "entry": 1.0, "exit": 1.0, "panic": PANIC[o["surprises"]], "wet": float(rain), "fog": float(fog),
                           "noise": 1.0 if rain else (1.5 if fog else 0.0), "max_episode_s": 600.0})
    env = HighwayEnv(cfg, seed=int(rng.integers(1 << 31)))
    env.reset()
    env.exit_s[0] = rng.uniform(3600.0, 5200.0)
    env.exit_end[0] = env.exit_s[0] + rng.uniform(170.0, 220.0)
    obs = env._observe(np.arange(1))
    axis = Axis(env, float(env.exit_end[0]))
    why, rec, dt, repeat = Why(env, agent), Recorder(env, axis), cfg.dt, int(keep.get("action_repeat", 2))
    end = float(env.exit_end[0])
    s_line = np.concatenate([np.arange(0.0, env.entry_end[0] * 0.8, 10.0), np.arange(env.entry_end[0] * 0.8 + 40, env.exit_s[0], 10.0),
                             np.arange(env.exit_s[0] + 30, end + 40, 10.0)])
    y_line = np.where(s_line < env.entry_end[0] * 0.8, -LANE_W / 2, np.where(s_line < env.exit_s[0], LANE_W / 2, -LANE_W / 2))
    header = {"version": 2, "dt": dt, "policy": policy, "scenario": "autoroute", "options": o, "map": describe(env, axis, rng),
              "route": R2(np.stack(axis.world(s_line, y_line)[:2], 1))}
    batch, first, t, decision, reason = [], True, 0, None, "timeout"
    while True:
        if t % repeat == 0:
            decision = why(obs)
        batch.append(rec.frame(decision))
        if len(batch) >= (1 if first else ctl.batch):
            yield {"type": "start", "data": {**header, "frames": batch}} if first else {"type": "frames", "frames": batch}
            first, batch = False, []
        ctl.sync(t * dt)
        if ctl.wanted and (refused := provoke(env, ctl.wanted.pop(0))):
            yield {"type": "notice", "text": refused}
        # un seul env : à la fin, on garde la dernière pose au lieu de recommencer
        r, code = env._step_once(np.asarray(decision[0], np.float32))
        rec.cum += float(r[0]) / repeat
        t += 1
        if t % repeat == 0:
            env.prev_action = np.asarray(decision[0], np.float32)
        if code[0] != RUNNING:
            reason = REASONS[int(code[0])]
            rec.cum += float(env._final(code)[0])
            batch.append(rec.frame(decision))
            break
        obs = env._observe(np.arange(1))
    if batch:
        yield {"type": "frames", "frames": batch}
    yield {"type": "end", "reason": reason, "return": round(rec.cum, 2)}
