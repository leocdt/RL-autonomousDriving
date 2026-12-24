"""Arriver derrière une file de voitures à un stop ou à un feu, et avancer au pas avec elle (cartes de test).

    python scripts/queue_eval.py runs/yeux/final.pt [files] [attente maximale de chacune au stop, en s]

Situation absente des scénarios standard, où les voitures se suivent de loin ; fréquente dans le launcher.
"""
import sys
from collections import Counter

import numpy as np
import torch

from autodrive.evaluate import EVAL_OVERRIDES
from autodrive.rl.ppo import Agent
from autodrive.rl.vision import VisionAgent
from autodrive.sim.camera import Scenery
from autodrive.sim.drive_env import REASONS, DriveConfig, DriveEnv
from autodrive.world.pool import MapPool

torch.set_num_threads(2)
path, count = sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 500
hold = float(sys.argv[3]) if len(sys.argv) > 3 else 8.0
pool = MapPool.build(range(100000, 100024), routes_per_map=16, verbose=False)
camera = torch.load(path, map_location="cpu", weights_only=False).get("kind") is not None
agent, ck = (VisionAgent if camera else Agent).load(path)
kw = {k: v for k, v in ck["env_cfg"].items() if k in DriveConfig.__dataclass_fields__ and k != "num_envs"}
kw.update(preview_dists=tuple(kw["preview_dists"]))
kw.update(EVAL_OVERRIDES, event_dist=(2.0, 45.0), event_speed=0.8, oncoming=0.4, traffic_max=5, ped_prob=0.0,
          drill_share=1.0, drill_cw=0.0, drill_queue=1.0, stop_hold=hold)
env = DriveEnv(pool, DriveConfig(num_envs=128, **kw), seed=7)
if camera:
    agent.watch(env, Scenery(pool))
obs, why = env.reset(), Counter()
while sum(why.values()) < count:
    obs, _, _, _, info = env.step(agent(obs))
    why.update(REASONS[int(q)] for q in info.get("ep_reason", ()))
n = sum(why.values())
print(f"{path} : {n} files, " + ", ".join(f"{k} {v / n:.1%}" for k, v in why.most_common()))
