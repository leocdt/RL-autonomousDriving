"""Robustesse hors distribution du modèle final (scénario « tout », cartes de test).

    python scripts/stress_eval.py runs/rl_v10_s1/final_40M.pt            # toutes les conditions
    python scripts/stress_eval.py runs/rl_v10_s1/final_40M.pt 300 1 trafic  # trafic seulement

- trafic plus dense : jusqu'à 5, puis 8 véhicules simultanés devant l'agent (3 à l'entraînement) ;
- bruit de perception : lidar (écart-type 0,5 m), distances aux lignes d'arrêt, aux passages et au
  véhicule devant (écart-type 1 m), positions des piétons (0,5 m).
"""
import json
import sys

import numpy as np
import torch

from autodrive.evaluate import EVAL_OVERRIDES, SCENARIOS, evaluate
from autodrive.rl.ppo import Agent
from autodrive.sim.drive_env import NO_EVENT, DriveConfig, DriveEnv
from autodrive.world.pool import MapPool

torch.set_num_threads(1)
ckpt = sys.argv[1]
episodes = int(sys.argv[2]) if len(sys.argv) > 2 else 300
NOISE = float(sys.argv[3]) if len(sys.argv) > 3 else 1.0   # multiplicateur des écarts-types du bruit
ONLY = sys.argv[4] if len(sys.argv) > 4 else ""             # ne garder que les conditions qui contiennent ce mot
agent, ck = Agent.load(ckpt)
base = {k: v for k, v in ck["env_cfg"].items() if k in DriveConfig.__dataclass_fields__ and k != "num_envs"}
base.update(preview_dists=tuple(base["preview_dists"]), **EVAL_OVERRIDES, **SCENARIOS["tout"])
pool = MapPool.build(range(100000, 100024), routes_per_map=16, verbose=False)


class Noisy:
    def __init__(self, env, rng):
        self.sl, self.rng, self.range = env.obs_slices, rng, env.cfg.ray_range

    def __call__(self, obs):
        o = obs.copy()
        n = len(o)
        sl, rng = self.sl, self.rng
        o[:, sl["lidar"]] = np.clip(o[:, sl["lidar"]] + rng.normal(0, NOISE * 0.5 / self.range, (n, sl["lidar"].stop - sl["lidar"].start)), 0, 1)
        for k, (blk, col) in enumerate((("stop", 0), ("cw", 0), ("lead", 0))):
            j = sl[blk].start + col
            eps = rng.normal(0, NOISE * 1.0, n)                      # même erreur de distance (m)
            o[:, j] = np.clip(o[:, j] + eps / NO_EVENT, -0.05, 1.0)
            if "near" in sl:                                         # bloc exp(-d/10) cohérent
                q = sl["near"].start + k
                d = -10.0 * np.log(np.maximum(o[:, q], 1e-6))
                o[:, q] = np.where(o[:, q] > 0, np.exp(-np.maximum(d + eps, 0.0) / 10.0), 0.0)
        p = sl["peds"]
        peds = o[:, p].reshape(n, 3, 5)
        peds[:, :, :2] += rng.normal(0, NOISE * 0.5 / 40.0, (n, 3, 2)) * peds[:, :, 4:5]
        o[:, p] = peds.reshape(n, 15)
        return agent(o)


res = {}
for name, kw, noisy in (("nominal", {}, False), ("trafic_dense", {"traffic_max": 5}, False),
                        ("trafic_tres_dense", {"traffic_max": 8}, False), ("perception_bruitee", {}, True)):
    if ONLY and ONLY not in name:
        continue
    env = DriveEnv(pool, DriveConfig(num_envs=episodes, **{**base, **kw}), seed=321)
    r = evaluate(env, Noisy(env, np.random.default_rng(0)) if noisy else agent)
    res[name] = r
    fails = ", ".join(f"{k} {v:.1%}" for k, v in r["reasons"].items() if k != "goal")
    print(f"{name:20s} réussite {r['success_rate']:6.1%} | {r['infractions_per_100km']:5.1f} infr./100 km | {fails}")
out = ckpt.replace(".pt", f"_stress_{ONLY}.json" if ONLY else f"_stress_x{NOISE:g}.json")
with open(out, "w") as f:
    json.dump(res, f, indent=2, ensure_ascii=False)
print("écrit :", out)
