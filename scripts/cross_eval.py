"""Carrefours à priorité (stops et cédez-le-passage) sur les cartes de test.

    python scripts/cross_eval.py runs/rl_v15_s1/final.pt [épisodes]
    python scripts/cross_eval.py attend      # conducteur scripté qui attend un intervalle suffisant
    python scripts/cross_eval.py ignore      # le même, qui ne regarde pas

Écrit runs/final_eval/carrefours_<nom>.json : réussite, refus de priorité, et ce que fait le modèle selon qu'une
voiture arrive ou non (s'arrête-t-il pour rien ? passe-t-il sans s'arrêter quand la voie est libre ?).
"""
import json
import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
import torch

from autodrive.baselines import RuleBasedDriver
from autodrive.evaluate import CROSS_SCENARIOS, EVAL_OVERRIDES
from autodrive.rl.ppo import Agent
from autodrive.sim.drive_env import CAR_HIT, GOAL, PRIORITY, REASONS, STOP_VIOLATION, DriveConfig, DriveEnv
from autodrive.world.pool import E_KIND, MapPool
from autodrive.world.rules import STOP_SIGN, TURN, YIELD

TEST = range(100000, 100024)
LAYOUT = dict(obs_cross=True, obs_hazard=True, obs_extra=True, obs_fine_dist=True, yellow_rule=True, max_off_route=4.0)


class Scripted(RuleBasedDriver):
    """Décide toutes les 0,4 s, comme l'agent."""
    k, act, blind = 0, None, False

    def __call__(self, obs):
        if self.k % 4 == 0:
            if self.blind:
                obs = obs.copy()
                obs[:, self.sl["cross"]] = 0.0
            self.act = super().__call__(obs)
        self.k += 1
        return self.act


def drive(job):
    name, sc, n, seed = job
    torch.set_num_threads(1)
    pool = MapPool.build(TEST, routes_per_map=16, verbose=False, priorities=True)
    agent, kw = None, LAYOUT
    if name.endswith(".pt"):
        agent, ck = Agent.load(name)
        kw = {k: v for k, v in ck["env_cfg"].items() if k in DriveConfig.__dataclass_fields__ and k != "num_envs"}
        kw = {**kw, "preview_dists": tuple(kw["preview_dists"]), "obs_cross": "cross" in ck["obs_slices"], "max_off_route": 4.0}
    env = DriveEnv(pool, DriveConfig(num_envs=n, **{**kw, **EVAL_OVERRIDES, "cross_none": 0.25, "cross_flow": (0.04, 0.3),
                                                    "cross_hidden": True, "cross_brake": 3.0, **CROSS_SCENARIOS[sc]}), seed=seed)
    if agent is None:
        agent = Scripted(env)
        agent.blind = name == "ignore"
    obs, T = env.reset(), env.cross.tables
    done, out = np.zeros(n, bool), []
    slow, met, kind, dt = np.full(n, 99.0), np.zeros(n, bool), np.zeros(n, int), 0.1 * int(env.cfg.action_repeat)
    wait = np.zeros(n)
    while not done.all():
        ev = env.cross.ev.copy()
        on = ev >= 0
        near = on & (T.start[ev] - env.s - 2.3 < 14.0) & (env.s + 2.3 < T.start[ev] + 1.0)      # entre la ligne et le croisement
        slow = np.where(near, np.minimum(slow, env.v), slow)
        wait += near * (env.v < 0.5) * dt
        met |= env.cross.met
        kind = np.where(on, pool.stop_tbl[ev, E_KIND], kind)
        obs, _, _, _, info = env.step(agent(obs))
        for i, r in zip(info.get("done_idx", ()), info.get("ep_reason", ())):
            if not done[i]:
                done[i] = True
                out.append((int(r), int(kind[i]), bool(met[i]), float(slow[i]), float(wait[i])))
    return sc, out


def main(name: str, episodes: int = 480):
    MapPool.build(TEST, routes_per_map=16, verbose=False, priorities=True)
    parts = 4
    jobs = [(name, sc, episodes // parts, 700 + k) for sc in CROSS_SCENARIOS for k in range(parts)]
    with ProcessPoolExecutor(4) as ex:
        got = list(ex.map(drive, jobs))
    res = {}
    print(f"== {name}")
    for sc in CROSS_SCENARIOS:
        a = np.array([q for s, out in got if s == sc for q in out], float)
        why = {REASONS[k]: round(float((a[:, 0] == k).mean()), 4) for k in np.unique(a[:, 0]).astype(int)}
        res[sc] = r = dict(success=why.get("goal", 0.0), reasons=why, n=len(a))
        line = f"{sc:18s} réussite {r['success']:6.1%} | " + ", ".join(f"{k} {v:.1%}" for k, v in sorted(why.items(), key=lambda q: -q[1]) if k != "goal")
        if sc != "tout_priorites":
            for label, m in (("cédez", a[:, 1] == YIELD), ("stop", a[:, 1] == STOP_SIGN), ("à gauche", a[:, 1] == TURN)):
                for who, w in (("libre", a[:, 2] < 0.5), ("voiture", a[:, 2] > 0.5)):
                    q = a[m & w & (a[:, 0] == GOAL) & (a[:, 3] < 90)]       # 90 et plus : jamais mesuré (départ après la ligne)
                    if len(q) > 5:
                        r[f"{label}_{who}"] = dict(n=len(q), stopped=round(float((q[:, 3] < 0.5).mean()), 3),
                                                   min_kmh=round(float(np.median(q[:, 3])) * 3.6, 1), wait_s=round(float(q[:, 4].mean()), 1))
            line += "\n" + " " * 19 + " | ".join(f"{k.replace('_', ' ')} : s'arrête {v['stopped']:.0%}, au plus lent {v['min_kmh']} km/h, attend {v['wait_s']} s"
                                                for k, v in r.items() if isinstance(v, dict) and "stopped" in v)
        print(line, flush=True)
    r = res["carrefours"]["reasons"]
    print(f"  refus de priorité ou accrochage : {r.get(REASONS[PRIORITY], 0) + r.get(REASONS[CAR_HIT], 0):.1%} ; stops non marqués {r.get(REASONS[STOP_VIOLATION], 0):.1%}")
    tag = name if not name.endswith(".pt") else f"{Path(name).parent.name}_{Path(name).stem}"
    Path(f"runs/final_eval/carrefours_{tag}.json").write_text(json.dumps(res, indent=1, ensure_ascii=False))


if __name__ == "__main__":
    main(sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 480)
