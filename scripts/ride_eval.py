"""Courses de taxi complètes, tirées au hasard dans les régions : combien arrivent, et pourquoi les autres échouent.

    python scripts/ride_eval.py [courses] [circulation 0-2] [foule 0-2] [imprévus 0-2] [processus] [première graine]

Écrit runs/final_eval/taxi.json (scénarios enchaînés sans tri).
"""
import json
import sys
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
import torch

from autodrive.live.ride import load_region
from autodrive.memory import workers

REGIONS = (1, 2, 3)
_engine = None


def drive(job):
    global _engine
    torch.set_num_threads(1)
    from autodrive.live.engine import Engine
    _engine = _engine or Engine()
    seed, traffic, crowd, surprises = job
    frames, head = [], None
    for m in _engine.run(dict(mode="taxi", region=REGIONS[seed % len(REGIONS)], traffic=traffic, crowd=crowd, surprises=surprises, weather="clear", model="prio", seed=seed)):
        if m["type"] == "start":
            head = m["data"]
        for f in m.get("frames") or m.get("data", {}).get("frames", []) if m["type"] in ("start", "frames") else []:
            frames.append((f["e"][0], f["e"][1], f["e"][4], f["go"][0], "hw" in f, (f.get("hw") or {}).get("passed", 0)))
    a = np.array(frames, float)
    fast = a[:, 4] > 0
    return dict(seed=seed, region=REGIONS[seed % len(REGIONS)], reason=m["reason"], minutes=round(len(a) / 600, 1), km=round(head["ride"]["length"] / 1000, 2),
                left_m=int(frames and head["ride"]["length"] - np.hypot(*np.diff(a[:, :2], axis=0).T).sum()), highway=bool(head["ride"]["highway"]),
                highway_km=round(float(np.hypot(*np.diff(a[fast][:, :2], axis=0).T).sum()) / 1000, 2) if fast.any() else 0.0, passed=int(a[:, 5].max()),
                on="autoroute" if fast[-1] else "route", picked_up=bool((a[:, 3] >= 2).any()))


if __name__ == "__main__":
    arg = [int(x) for x in sys.argv[1:]] + [24, 1, 1, 0, 6, 0][len(sys.argv) - 1:]
    n, traffic, crowd, surprises, jobs, first = arg
    for r in REGIONS:                                # une seule fois, avant de lancer les processus
        load_region(r)
    with ProcessPoolExecutor(workers(jobs, 1.8)) as ex:
        res = list(ex.map(drive, [(first + s, traffic, crowd, surprises) for s in range(n)]))
    ok = [r for r in res if r["reason"] == "arrived"]
    fast = [r for r in res if r["highway"]]
    print(f"taxi, circulation {traffic}, foule {crowd}, imprévus {surprises} : {len(ok)}/{n} courses réussies | {sum(r['km'] for r in res):.0f} km dont "
          f"{sum(r['highway_km'] for r in res):.0f} sur autoroute | par l'autoroute {sum(r['reason'] == 'arrived' for r in fast)}/{len(fast)} | "
          f"{np.mean([r['minutes'] for r in ok]):.1f} min en moyenne")
    print("  échecs :", Counter((r["reason"], r["on"]) for r in res if r["reason"] != "arrived"), [(r["seed"], r["reason"], r["on"]) for r in res if r["reason"] != "arrived"])
    Path("runs/final_eval/taxi.json").write_text(json.dumps(dict(options=arg, rides=res), indent=1, ensure_ascii=False))
