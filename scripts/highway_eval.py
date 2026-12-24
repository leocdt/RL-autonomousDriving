"""Autoroute : le modèle double-t-il quand il faut, et seulement quand il faut ?

    python scripts/highway_eval.py runs/autoroute/final.pt [trajets par scénario]
    python scripts/highway_eval.py suit | prudent | fonceur          # conducteurs programmés, pour comparer

1. Trajets complets : réussite, vitesse, véhicules dépassés (critère physique : une queue de poisson, c'est obliger
   quelqu'un à freiner à plus de 3,5 m/s²).
2. Fenêtre : l'agent est derrière un camion, une voiture plus rapide arrive par la gauche, à une distance choisie.
   On note s'il déboîte avant qu'elle passe, et si elle a dû freiner. Écrit runs/final_eval/autoroute_<nom>.json.
"""
import json
import sys
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
import torch

from autodrive.rl.ppo import Agent
from autodrive.sim.highway import (CAR, GOAL, LANE_W, LENGTH, REASONS, TRUCK, WIDTH, HighwayConfig, HighwayEnv, ScriptedDriver)

BASE = dict(strict=False, panic=0.0, wet=0.0, fog=0.0, noise=0.0, entry=0.0, exit=0.0, difficulty=1.0)
SCENARIOS = {
    "vide": dict(difficulty=0.0),
    "fluide": dict(density=(0.2, 0.5)),
    "dense": dict(density=(0.75, 1.0)),
    "entree": dict(entry=1.0, density=(0.4, 0.9)),
    "sortie": dict(exit=1.0, density=(0.4, 0.9)),
    "pluie": dict(wet=1.0, noise=1.0, density=(0.4, 0.9)),
    "brouillard": dict(fog=1.0, noise=1.5, density=(0.4, 0.9)),
    "freinages": dict(panic=0.01, density=(0.4, 0.9)),
}


def senses(name) -> dict:
    """Ce que perçoit ce modèle : à redonner tel quel à la simulation."""
    return {} if name in ("suit", "prudent", "fonceur") else dict(obs_near="near" in Agent.load(name)[1]["obs_slices"], obs_far="far" in Agent.load(name)[1]["obs_slices"])


def driver(name, env):
    return ScriptedDriver(env, name) if name in ("suit", "prudent", "fonceur") else Agent.load(name)[0]


def trips(job):
    name, sc, n, seed = job
    torch.set_num_threads(1)
    env = HighwayEnv(HighwayConfig(num_envs=64, **{**BASE, **SCENARIOS[sc], **senses(name)}), seed=seed)
    act, obs, why, v, passed = driver(name, env), env.reset(), Counter(), [], []
    left = np.full(env.n, -(-n // env.n))                       # même nombre de trajets par voiture : pas de biais vers les courts
    while left.any():
        obs, _, _, _, info = env.step(act(obs))
        for q, i in enumerate(info.get("done_idx", ())):
            if left[i] > 0:
                left[i] -= 1
                why[REASONS[int(info["ep_reason"][q])]] += 1
                v.append(info["ep_mean_speed"][q] * 3.6)
                passed.append(info["ep_passed"][q])
    m = sum(why.values())
    return sc, dict(success=why["goal"] / m, reasons={k: round(c / m, 4) for k, c in why.items()}, n=m, kmh=round(float(np.mean(v)), 1),
                    passed=round(float(np.mean(passed)), 1))


def windows(job):
    """Une voiture à `far` mètres derrière, sur la voie de gauche, roule `dv` m/s plus vite que nous."""
    name, far, dv = job
    torch.set_num_threads(1)
    env = HighwayEnv(HighwayConfig(num_envs=96, **{**BASE, "difficulty": 0.0, "lanes3": 0.0, "curve": 0.5, **senses(name)}), seed=int(far) + 7)
    env.reset()
    n, rng = env.n, np.random.default_rng(1)
    env.y[:], env.v[:] = LANE_W / 2, rng.uniform(23.5, 26.0, n)
    for j, (kind, ds, lane, v) in enumerate(((TRUCK, rng.uniform(45, 65, n), 0, 23.0), (CAR, None, 1, None))):
        if kind == CAR and far <= 0:
            continue
        env.on[:, j], env.okind[:, j], env.olane[:, j], env.oy[:, j] = True, kind, lane, (lane + 0.5) * LANE_W
        env.oL[:, j], env.oW[:, j], env.oT[:, j], env.serial[:, j] = LENGTH[kind], WIDTH[kind], 1.3, j + 1
        env.ov[:, j] = env.v + dv if v is None else v
        env.ov0[:, j] = env.ov[:, j]
        env.os[:, j] = env.s + (-far - 4.6 if ds is None else ds)
        env.owait[:, j] = 1e9                                   # elle reste sur sa voie
    env.target[:] = 0
    env.cover = env._ego_cover()
    act, obs = driver(name, env), env._observe(np.arange(n))
    before, out_t, brake, bad, alive = np.zeros(n, bool), np.full(n, np.nan), np.zeros(n), np.zeros(n, bool), np.ones(n, bool)
    for k in range(125):                                        # 25 s
        obs, _, _, _, info = env.step(act(obs))
        d = info.get("done_idx", np.zeros(0, int))
        bad[d] |= alive[d] & (info.get("ep_reason", np.zeros(0)) != GOAL)
        alive[d] = False
        on_left = alive & env._ego_cover()[:, 2]
        new = on_left & np.isnan(out_t)
        out_t[new] = 0.2 * (k + 1)
        if far > 0:
            behind = env.os[:, 1] < env.s
            before |= new & behind
            brake = np.where(alive & on_left & behind, np.minimum(brake, env.oa[:, 1]), brake)
    return far, dict(pulls_out_before=round(float(before.mean()), 3), overtakes=round(float((~np.isnan(out_t)).mean()), 3),
                     hard_brake=round(float((brake < -3.0).mean()), 3), worst_brake=round(float(brake.min()), 1), faults=round(float(bad.mean()), 3),
                     time_to_pull_out=None if np.isnan(out_t).all() else round(float(np.nanmedian(out_t)), 1))


def main(name, n=192):
    res = {"trajets": {}, "fenetres": {}}
    gaps, dv = (0, 10, 20, 35, 50, 70, 90, 120, 160), 10.0
    with ProcessPoolExecutor(6) as ex:
        a = ex.map(trips, [(name, sc, n, 11) for sc in SCENARIOS])
        b = ex.map(windows, [(name, g, dv) for g in gaps])
        print(f"== {name}")
        for sc, r in a:
            res["trajets"][sc] = r
            print(f"{sc:11s} réussite {r['success']:6.1%} | {r['kmh']:5.1f} km/h | {r['passed']:4.1f} dépassés | "
                  + ", ".join(f"{k} {v:.1%}" for k, v in sorted(r["reasons"].items(), key=lambda t: -t[1]) if k != "goal"), flush=True)
        print(f"derrière un camion, une voiture arrive à gauche {dv * 3.6:.0f} km/h plus vite que nous :")
        for g, r in b:
            res["fenetres"][str(g)] = r
            what = "personne à gauche    " if g == 0 else f"à {g:3d} m ({g / dv:4.1f} s)     "
            print(f"  {what} déboîte avant elle {r['pulls_out_before']:4.0%} | double dans les 25 s {r['overtakes']:4.0%}"
                  + (f" (au bout de {r['time_to_pull_out']} s)" if r["time_to_pull_out"] else "") + f" | l'a fait piler {r['hard_brake']:3.0%} | fautes {r['faults']:3.0%}")
    tag = name if "/" not in name else Path(name).parent.name + "_" + Path(name).stem
    Path(f"runs/final_eval/autoroute_{tag}.json").write_text(json.dumps(res, indent=1, ensure_ascii=False))


if __name__ == "__main__":
    main(sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 192)
