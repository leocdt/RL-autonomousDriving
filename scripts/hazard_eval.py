"""Réaction aux imprévus : enfant ou animal qui surgit, voiture de devant qui pile (cartes de test).

    python scripts/hazard_eval.py runs/rl_v10_s1/final_40M.pt [épisodes]
    python scripts/hazard_eval.py pile        # conducteur à règles qui pile, à la même cadence de décision (0,4 s)
    python scripts/hazard_eval.py aveugle     # le même, qui ignore les imprévus : part de chance pure

Écrit <checkpoint>_imprevus.json. Un taux par épisode (plusieurs imprévus chacun) et par imprévu.
"""
import json
import os
import sys

import numpy as np
import torch

from autodrive.baselines import RuleBasedDriver
from autodrive.evaluate import EVAL_OVERRIDES, HAZARD_SCENARIOS, SCENARIOS, evaluate
from autodrive.rl.ppo import Agent
from autodrive.sim.drive_env import DriveConfig, DriveEnv
from autodrive.world.pool import MapPool

torch.set_num_threads(1)
name = sys.argv[1]
episodes = int(sys.argv[2]) if len(sys.argv) > 2 else 300
only = sys.argv[3].split(",") if len(sys.argv) > 3 else None        # seulement ces scénarios (résultat fusionné)
pool = MapPool.build(range(100000, 100024), routes_per_map=16, verbose=False)
agent, base = None, dict(obs_hazard=True, obs_extra=True, yellow_rule=True)


class Scripted(RuleBasedDriver):
    """Expert à règles qui ne décide que toutes les 0,4 s, comme l'agent ; « aveugle » ne voit pas l'imprévu."""
    k, act = 0, None

    def __call__(self, obs):
        if self.k % 4 == 0:
            obs = obs.copy()
            if name == "aveugle":
                obs[:, self.sl["hazard"]] = 0.0
            self.act = super().__call__(obs)
        self.k += 1
        return self.act


if name not in ("pile", "aveugle"):
    agent, ck = Agent.load(name)
    base = {k: v for k, v in ck["env_cfg"].items() if k in DriveConfig.__dataclass_fields__ and k != "num_envs"}
    base.update(preview_dists=tuple(base["preview_dists"]))
base.update(EVAL_OVERRIDES)
# conditions d'évaluation fixes, quels que soient les réglages d'entraînement du point de contrôle
base.update(hazard_gap=(60.0, 250.0), hazard_brake=(3.0, 6.5))
out = name.replace(".pt", "_imprevus.json") if name.endswith(".pt") else f"runs/final_eval/imprevus_{name}.json"
res = json.load(open(out)) if only and os.path.exists(out) else {}
for sc, kw in {"tout": SCENARIOS["tout"], **HAZARD_SCENARIOS}.items():
    if only and sc not in only:
        continue
    env = DriveEnv(pool, DriveConfig(num_envs=episodes, **{**base, **kw}), seed=77)
    r = res[sc] = evaluate(env, agent or Scripted(env))
    fails = ", ".join(f"{k} {v:.1%}" for k, v in r["reasons"].items() if k != "goal")
    hz = f"imprévus évités {r['hazards_avoided']:6.1%} sur {r['hazards']}" if r["hazards"] else " " * 32
    print(f"{sc:14s} réussite {r['success_rate']:6.1%} | {hz} | {r['mean_speed_kmh']:4.1f} km/h | {fails}", flush=True)
with open(out, "w") as f:
    json.dump(res, f, indent=1, ensure_ascii=False)
