"""Évaluation finale complète d'un checkpoint de conduite (pour le rapport).

    python scripts/final_eval.py runs/rl_v8_s1/latest.pt v8_s1

Produit runs/final_eval/<nom>.json et runs/final_eval/<nom>.md :
- 5 scénarios sur les cartes de test (500 épisodes chacun) ;
- même protocole sur des cartes d'entraînement (200 épisodes) : écart de généralisation ;
- scénario « tout » par type de carte (ville / campagne, 300 épisodes) ;
- qualité de conduite et distance d'arrêt au rouge.
"""
import json
import subprocess
import sys
from pathlib import Path

import torch

from autodrive.evaluate import EVAL_OVERRIDES, SCENARIOS, evaluate
from autodrive.rl.ppo import Agent
from autodrive.sim.drive_env import DriveConfig, DriveEnv
from autodrive.world.pool import MapPool

torch.set_num_threads(1)
ckpt, name = sys.argv[1], sys.argv[2]
out_dir = Path("runs/final_eval")
out_dir.mkdir(parents=True, exist_ok=True)
agent, ck = Agent.load(ckpt)
base = {k: v for k, v in ck["env_cfg"].items() if k in DriveConfig.__dataclass_fields__ and k != "num_envs"}
base.update(preview_dists=tuple(base["preview_dists"]), **EVAL_OVERRIDES)


def run(seeds, scenario, episodes, seed=123):
    pool = MapPool.build(seeds, routes_per_map=16, verbose=False)
    env = DriveEnv(pool, DriveConfig(num_envs=episodes, **{**base, **SCENARIOS[scenario]}), seed=seed)
    return evaluate(env, agent)


test = list(range(100000, 100024))
res = {"checkpoint": ckpt, "decisions": int(ck["global_step"]), "test": {}, "train": {}, "by_kind": {}}
for sc in SCENARIOS:
    res["test"][sc] = run(test, sc, 500)
    res["train"][sc] = run(list(range(0, 24)), sc, 200)
res["by_kind"]["city"] = run([s for s in test if s % 2 == 0], "tout", 300)
res["by_kind"]["countryside"] = run([s for s in test if s % 2 == 1], "tout", 300)
q = subprocess.run([sys.executable, "scripts/eval_quality.py", ckpt], capture_output=True, text=True).stdout.strip()
res["quality"] = json.loads(q.splitlines()[-1])
sd = subprocess.run([sys.executable, "scripts/stop_distance.py", ckpt], capture_output=True, text=True).stdout.strip()
res["red_stop_distance"] = sd.splitlines()[-1]
(out_dir / f"{name}.json").write_text(json.dumps(res, indent=2, ensure_ascii=False))

lines = [f"## {name} ({ckpt}, {res['decisions'] / 1e6:.1f} M de décisions)", "",
         "| Scénario | Test : réussite | Test : infractions/100 km | Entraînement : réussite | Échecs (test) |",
         "|---|---|---|---|---|"]
for sc in SCENARIOS:
    t, tr = res["test"][sc], res["train"][sc]
    fails = ", ".join(f"{k} {v:.1%}" for k, v in t["reasons"].items() if k != "goal")
    lines.append(f"| {sc} | {t['success_rate']:.1%} | {t['infractions_per_100km']:.1f} | {tr['success_rate']:.1%} | {fails} |")
lines += ["", f"Tout, par type de carte : ville {res['by_kind']['city']['success_rate']:.1%}, "
          f"campagne {res['by_kind']['countryside']['success_rate']:.1%}.", "",
          f"Qualité : {json.dumps(res['quality'], ensure_ascii=False)}", "", res["red_stop_distance"], ""]
(out_dir / f"{name}.md").write_text("\n".join(lines))
print("\n".join(lines))
