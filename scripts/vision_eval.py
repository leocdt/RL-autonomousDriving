"""Le modèle caméra sur les cartes de test, mêmes scénarios que les modèles lidar.

    python scripts/vision_eval.py runs/yeux/final.pt [épisodes] [suite|imprevus|tout] [bruit GPS en m] [nuit|brouillard]

Écrit runs/final_eval/yeux_<run>_<point>.json. Aucune information exacte n'est donnée à l'agent (voir rl/vision.py).
"""
import json
import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
import torch

from autodrive.evaluate import EVAL_OVERRIDES, HAZARD_SCENARIOS, SCENARIOS, evaluate
from autodrive.rl.vision import VisionAgent
from autodrive.sim.camera import Scenery
from autodrive.sim.drive_env import DriveConfig, DriveEnv
from autodrive.world.pool import MapPool

TEST, PARTS = range(100000, 100024), 4
ALL = {**SCENARIOS, **HAZARD_SCENARIOS}


def drive(job):
    path, sc, n, seed, noise, sky = job
    torch.set_num_threads(1)
    agent, ck = VisionAgent.load(path)
    kw = {k: v for k, v in ck["env_cfg"].items() if k in DriveConfig.__dataclass_fields__ and k != "num_envs"}
    kw.update(preview_dists=tuple(kw["preview_dists"]))
    pool = MapPool.build(TEST, routes_per_map=16, verbose=False)
    env = DriveEnv(pool, DriveConfig(num_envs=n, **{**kw, **EVAL_OVERRIDES, "hazard_gap": (60.0, 250.0), "hazard_brake": (3.0, 6.5),
                                                    **ALL[sc]}), seed=seed)
    return sc, evaluate(env, agent.watch(env, Scenery(pool), seed, noise,
                                         night=float(sky == "nuit"), fog=float(sky == "brouillard")))


def main(path, episodes=200, which="suite", noise=None, sky=""):
    names = {"suite": list(SCENARIOS), "imprevus": list(HAZARD_SCENARIOS), "tout": list(ALL)}.get(which) or which.split(",")
    Scenery(MapPool.build(TEST, routes_per_map=16, verbose=False))
    jobs = [(path, sc, episodes // PARTS, 40 + k, noise, sky) for sc in names for k in range(PARTS)]
    with ProcessPoolExecutor(4) as ex:
        got = list(ex.map(drive, jobs))
    res = {}
    print(f"== {path} ({episodes} trajets par scénario" + (f", GPS à {noise} m près" if noise is not None else "") + (f", {sky}" if sky else "") + ")")
    for sc in names:
        r = [q for s, q in got if s == sc]
        why = {}
        for q in r:
            for k, v in q["reasons"].items():
                why[k] = round(why.get(k, 0.0) + v / len(r), 4)
        res[sc] = dict(success=why.get("goal", 0.0), reasons=why, speed_kmh=round(float(np.mean([q["mean_speed_kmh"] for q in r])), 1),
                       hazards_avoided=round(float(np.mean([q["hazards_avoided"] for q in r])), 4) if r[0]["hazards"] else None)
        print(f"{sc:14s} réussite {res[sc]['success']:6.1%} | {res[sc]['speed_kmh']:4.1f} km/h | "
              + (f"imprévus évités {res[sc]['hazards_avoided']:.0%} | " if res[sc]["hazards_avoided"] is not None else "")
              + ", ".join(f"{k} {v:.1%}" for k, v in sorted(why.items(), key=lambda t: -t[1]) if k != "goal"), flush=True)
    out = Path(f"runs/final_eval/yeux_{Path(path).parent.name}_{Path(path).stem}" + ("" if which == "suite" else f"_{which}")
               + ("" if noise is None else f"_gps{noise:g}") + (f"_{sky}" if sky else "") + ".json")
    out.write_text(json.dumps(res, indent=1, ensure_ascii=False))


if __name__ == "__main__":
    main(sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 200, sys.argv[3] if len(sys.argv) > 3 else "suite",
         float(sys.argv[4]) if len(sys.argv) > 4 else None, sys.argv[5] if len(sys.argv) > 5 else "")
