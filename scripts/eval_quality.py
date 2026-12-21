"""Qualité de conduite dans le scénario « tout » (cartes de test) : au-delà du taux de réussite.

    python scripts/eval_quality.py runs/rl_v5_beta/latest.pt      # ou : expert | pursuit
"""
import json
import sys

import numpy as np
import torch

from autodrive.baselines import PurePursuit, RuleBasedDriver
from autodrive.evaluate import EVAL_OVERRIDES, SCENARIOS
from autodrive.sim.drive_env import DriveConfig, DriveEnv
from autodrive.world.pool import MapPool
from autodrive.world.routes import RVLIM

torch.set_num_threads(1)
who = sys.argv[1]
pool = MapPool.build(range(100000, 100024), routes_per_map=16, verbose=False)
kw = dict(**SCENARIOS["tout"])
if who in ("expert", "pursuit"):
    env = DriveEnv(pool, DriveConfig(num_envs=200, **kw), seed=7)
    pol = RuleBasedDriver(env) if who == "expert" else PurePursuit(env)
else:
    from autodrive.rl.ppo import Agent
    pol, ck = Agent.load(who)
    base = {k: v for k, v in ck["env_cfg"].items() if k in DriveConfig.__dataclass_fields__ and k != "num_envs"}
    base.update(preview_dists=tuple(base["preview_dists"]), **EVAL_OVERRIDES, **kw)
    env = DriveEnv(pool, DriveConfig(num_envs=200, **base), seed=7)
obs = env.reset()
over, lat, steer_rate, jerk, stop_d, speeds = [], [], [], [], [], []
prev_steer, prev_acc, prev_v = env.steer.copy(), np.zeros(env.n), env.v.copy()
rep = max(1, int(env.cfg.action_repeat))
for _ in range(1500 // rep):
    st = obs[:, env.obs_slices["stop"]]
    m = (st[:, 4] > 0.5) & (env.v < 0.3) & (st[:, 0] * 100 < 45)
    stop_d += list(st[m, 0] * 100)
    obs, r, te, tr, info = env.step(pol(obs))
    dt = env.cfg.dt * rep
    vlim = env._route_at(np.arange(env.n), env.ridx, RVLIM)
    moving = env.v > 1.0
    over.append((env.v > vlim + 0.5)[moving])
    lat.append(np.abs(env.lat)[moving])
    acc = (env.v - prev_v) / dt
    steer_rate.append(np.abs(env.steer - prev_steer)[moving] / dt)
    jerk.append(np.abs(acc - prev_acc)[moving] / dt)
    speeds.append(env.v[moving])
    prev_steer, prev_acc, prev_v = env.steer.copy(), acc, env.v.copy()
cat = lambda x: np.concatenate(x)  # noqa: E731
res = {"policy": who, "overspeed_time": float(cat(over).mean()), "lane_dev_mean_m": float(cat(lat).mean()),
       "lane_dev_p99_m": float(np.percentile(cat(lat), 99)), "steer_rate_mean_rad_s": float(cat(steer_rate).mean()),
       "jerk_mean_m_s3": float(cat(jerk).mean()), "speed_moving_kmh": float(cat(speeds).mean() * 3.6),
       "red_stop_dist_median_m": float(np.median(stop_d)) if stop_d else None,
       "red_stop_dist_p10_p90": [float(np.percentile(stop_d, 10)), float(np.percentile(stop_d, 90))] if stop_d else None}
print(json.dumps(res, ensure_ascii=False))
