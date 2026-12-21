"""Distance à la ligne quand l'agent est arrêté au feu rouge (comportement « naturel » : quelques mètres)."""
import sys

import numpy as np
import torch

from autodrive.evaluate import EVAL_OVERRIDES, SCENARIOS
from autodrive.rl.ppo import Agent
from autodrive.sim.drive_env import DriveConfig, DriveEnv
from autodrive.world.pool import MapPool

torch.set_num_threads(1)
pool = MapPool.build(range(100000, 100024), routes_per_map=16, verbose=False)
agent, ck = Agent.load(sys.argv[1])
kw = {k: v for k, v in ck["env_cfg"].items() if k in DriveConfig.__dataclass_fields__ and k != "num_envs"}
kw.update(preview_dists=tuple(kw["preview_dists"]), **EVAL_OVERRIDES, **SCENARIOS["feux_stops"])
env = DriveEnv(pool, DriveConfig(num_envs=128, **kw), seed=3)
obs = env.reset()
D = []
for _ in range(600):
    st = obs[:, env.obs_slices["stop"]]
    m = (st[:, 4] > 0.5) & (env.v < 0.3) & (st[:, 0] * 100 < 45)
    D += list(st[m, 0] * 100)
    obs, *_ = env.step(agent(obs))
D = np.array(D)
print(f"{sys.argv[1]} : arrêté au rouge à {np.percentile(D, 10):.1f} / {np.median(D):.1f} / {np.percentile(D, 90):.1f} m "
      f"de la ligne (quantiles 10/50/90, n = {len(D)})")
