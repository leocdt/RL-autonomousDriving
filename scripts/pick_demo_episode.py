"""Cherche un épisode de démonstration riche (arrêt au rouge, piéton qui traverse, trafic) et l'exporte en JSON 3D.

    python scripts/pick_demo_episode.py runs/rl_v5_beta/final_16M.pt city viewer/data/rl_demo_city.json
"""
import json
import sys

import numpy as np
import torch

from autodrive.evaluate import EVAL_OVERRIDES, SCENARIOS
from autodrive.export3d import export_map, record
from autodrive.rl.ppo import Agent
from autodrive.sim.drive_env import DriveConfig, DriveEnv
from autodrive.world.pool import MapPool

torch.set_num_threads(1)
ckpt, kind, out = sys.argv[1], sys.argv[2], sys.argv[3]
pool = MapPool.build(range(100000, 100024), routes_per_map=16, verbose=False)
agent, ck = Agent.load(ckpt)
kw = {k: v for k, v in ck["env_cfg"].items() if k in DriveConfig.__dataclass_fields__ and k != "num_envs"}
kw.update(preview_dists=tuple(kw["preview_dists"]), **EVAL_OVERRIDES, **SCENARIOS["tout"])
best, best_score = None, -1
for seed in range(400):
    env = DriveEnv(pool, DriveConfig(num_envs=1, **kw), seed=seed)
    env.reset()
    k = int(env.route_k[0])
    if pool.nets[pool.route_map[k]].kind != kind or pool.stop_cnt[k] + pool.cw_cnt[k] < 4:
        continue
    env = DriveEnv(pool, DriveConfig(num_envs=1, **kw), seed=seed)
    ep = record(env, agent)
    if ep["reason"] != "goal":
        continue
    fr = ep["frames"]
    red_stop = sum(1 for f in fr if f["e"][4] < 0.3 and 2 in f["l"]) * 0.1
    ped_busy = sum(1 for f in fr if any(p[5] for p in f["p"])) * 0.1
    cars = sum(1 for f in fr if f["c"]) * 0.1
    score = min(red_stop, 15) + min(ped_busy, 10) + min(cars, 30) / 3 - len(fr) * 0.1 / 30
    if score > best_score:
        best_score, best = score, (seed, ep, red_stop, ped_busy, cars)
        print(f"graine {seed}: arrêt au rouge {red_stop:.0f} s, piétons engagés {ped_busy:.0f} s, trafic {cars:.0f} s, durée {len(fr) * 0.1:.0f} s")
    if best_score > 30:
        break
seed, ep, *_ = best
data = {"version": 1, "dt": 0.1, "policy": ckpt + " (RL pur)", "scenario": "tout",
        "map": export_map(pool, ep.pop("map_index")), **ep}
with open(out, "w") as f:
    json.dump(data, f, separators=(",", ":"), ensure_ascii=False)
print("écrit :", out)
