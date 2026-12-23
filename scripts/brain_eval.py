"""La preuve par la conduite : le modèle roule sur les cartes de TEST avec une zone de son réseau éteinte.

    python scripts/brain_eval.py runs/rl_v14_s1/final_14M.pt [trajets]

Les zones viennent de `scripts/brain_map.py`, qui n'utilise que les cartes d'entraînement. Témoin : autant de
neurones actifs tirés au hasard hors des zones, cinq tirages différents. Écrit runs/final_eval/cerveau_<run>.json.
"""
import json
import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
import torch

from autodrive.brain import MappedBrain
from autodrive.evaluate import EVAL_OVERRIDES, HAZARD_SCENARIOS, SCENARIOS, evaluate
from autodrive.rl.ppo import Agent
from autodrive.sim.drive_env import DriveConfig, DriveEnv
from autodrive.world.pool import MapPool

NAMES = ["routes_vides", "feux_stops", "pietons", "trafic", "imprevus", "mal_garee"]
DRAWS = 5
TEST = range(100000, 100024)


def drive(job):
    path, zone, sc, episodes, draw = job
    torch.set_num_threads(1)
    agent, ck = Agent.load(path)
    brain = MappedBrain.load(agent, path)
    if zone == "hasard":
        zones = [i for g in brain.spec["groups"] if g["key"] != "hasard" for i in g["neurons"][1]]
        free = np.setdiff1d(brain.spec["alive_idx"][1], zones)
        brain.silence([[], np.random.default_rng(100 + draw).choice(free, 20, replace=False)])
    elif zone != "intact":
        brain.set_groups([zone])
    kw = {k: v for k, v in ck["env_cfg"].items() if k in DriveConfig.__dataclass_fields__ and k != "num_envs"}
    kw.update(preview_dists=tuple(kw["preview_dists"]))
    kw.update({**EVAL_OVERRIDES, "hazard_gap": (60.0, 250.0), "hazard_brake": (3.0, 6.5), **{**SCENARIOS, **HAZARD_SCENARIOS}[sc]})
    env = DriveEnv(MapPool.build(TEST, routes_per_map=16, verbose=False), DriveConfig(num_envs=episodes, **kw), seed=900 + draw)
    return evaluate(env, brain)


def main(path: str, episodes: int = 200):
    MapPool.build(TEST, routes_per_map=16, verbose=False)              # cache prêt avant les processus
    zones = ["intact", "regles", "obstacles", "volant"]
    jobs = [(path, z, sc, episodes, 0) for sc in NAMES[::-1] for z in zones]
    jobs += [(path, "hasard", sc, episodes // DRAWS, d) for sc in NAMES[::-1] for d in range(DRAWS)]
    with ProcessPoolExecutor(14) as ex:
        res = list(ex.map(drive, jobs))
    table = {}
    for z in zones + ["hasard"]:
        row = table[z] = {}
        for sc in NAMES:
            r = [q for j, q in zip(jobs, res) if j[1] == z and j[2] == sc]
            why = {}
            for q in r:
                for k, v in q["reasons"].items():
                    why[k] = round(why.get(k, 0) + v / len(r), 4)
            row[sc] = dict(success=round(float(np.mean([q["success_rate"] for q in r])), 4), reasons=why,
                           worst=round(min(q["success_rate"] for q in r), 4),
                           hazards_avoided=round(float(np.mean([q["hazards_avoided"] for q in r])), 4) if r[0]["hazards"] else None)
    out = Path("runs/final_eval") / f"cerveau_{Path(path).parent.name}.json"
    out.write_text(json.dumps(dict(model=path, episodes=episodes, draws=DRAWS, results=table), indent=1, ensure_ascii=False))
    print(f"== {path} : réussite sur {len(TEST)} cartes de test, {episodes} trajets par case")
    print(" " * 11 + " ".join(f"{k:>12s}" for k in NAMES) + "   imprévus évités")
    for z, row in table.items():
        print(f"{z:11s}" + " ".join(f"{row[k]['success']:12.1%}" for k in NAMES) + f"   {row['imprevus']['hazards_avoided']:.0%}")
    for z in ("regles", "obstacles", "volant"):
        print(f"  {z:10s} échecs :", {k: {a: b for a, b in row["reasons"].items() if a != "goal" and b >= 0.05}
                                      for k, row in table[z].items() if row["success"] < 0.95})


if __name__ == "__main__":
    main(sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 200)
