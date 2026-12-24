"""Taux de réussite des scénarios du launcher (trafic complet, foule, conduite puis stationnement).

    python scripts/eval_live.py route --traffic 2 --crowd 2 --episodes 100
    python scripts/eval_live.py enchaine --maneuver bataille --episodes 60

Graines 0, 1, 2... : aucun tri, chaque scénario est joué une fois. Calcul réparti sur --jobs processus.
"""
import argparse
import json
from collections import Counter
from multiprocessing import get_context
from pathlib import Path

import numpy as np

from autodrive.memory import workers


def use(model, ckpt):
    """Un autre point de contrôle à la place de celui du launcher, pour comparer deux versions sur les mêmes trajets."""
    if ckpt:
        from autodrive.live.engine import DRIVE_CKPT
        DRIVE_CKPT[model] = ckpt


def one(o):
    import torch
    torch.set_num_threads(1)
    global E
    if "E" not in globals():
        from autodrive.live.engine import Engine
        E = Engine()
    n, phase, first_park = 0, 0, None
    last = {}
    for msg in E.run(o):
        for f in msg.get("frames") or msg.get("data", {}).get("frames", []):
            n += 1
            last = f
            if f.get("ph") == 2 and first_park is None:
                first_park = f
    return {**o, "reason": msg["reason"], "time": round(n * 0.1, 1), "handover": first_park is not None,
            "gears": last.get("g", 0),
            "hazards": last.get("av", [0, 0])}


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("mode", choices=["route", "enchaine", "parking"])
    ap.add_argument("--kind", default="city")
    ap.add_argument("--traffic", type=int, default=1)
    ap.add_argument("--crowd", type=int, default=1)
    ap.add_argument("--maneuver", default="creneau")
    ap.add_argument("--surprises", type=int, default=0)
    ap.add_argument("--weather", default="clear")
    ap.add_argument("--model", default="new")
    ap.add_argument("--ckpt", default="", help="autre modèle de conduite à essayer à la place de --model")
    ap.add_argument("--silence", default="", help="zones du réseau de conduite éteintes : regles,obstacles,volant,hasard")
    ap.add_argument("--episodes", type=int, default=60)
    ap.add_argument("--jobs", type=int, default=6)
    ap.add_argument("--first", type=int, default=0)
    ap.add_argument("--out", default="")
    a = ap.parse_args()
    todo = [dict(mode=a.mode, kind=a.kind, traffic=a.traffic, crowd=a.crowd, maneuver=a.maneuver, surprises=a.surprises, weather=a.weather, model=a.model, seed=s,
                 silenced=[z for z in a.silence.split(",") if z])
            for s in range(a.first, a.first + a.episodes)]
    with get_context("spawn").Pool(workers(a.jobs, 0.9), use, (a.model, a.ckpt)) as pool:
        res = pool.map(one, todo, chunksize=2)
    c = Counter(r["reason"] for r in res)
    ok = c["goal"] if a.mode == "route" else c["parked"]
    print(f"[{a.ckpt or a.model}] {a.mode} {a.kind} trafic {a.traffic} foule {a.crowd} imprévus {a.surprises} {a.weather} {a.maneuver if a.mode != 'route' else ''}{' sans ' + a.silence if a.silence else ''} : "
          f"{ok}/{len(res)} = {ok / len(res):.1%} | " + ", ".join(f"{k} {v}" for k, v in c.most_common())
          + (f" | relais {sum(r['handover'] for r in res)}/{len(res)}" if a.mode == "enchaine" else "")
          + (f" | imprévus évités {sum(r['hazards'][0] for r in res)}/{sum(r['hazards'][1] for r in res)}" if a.surprises else "")
          + f" | durée médiane {np.median([r['time'] for r in res]):.0f} s")
    print("  échecs (graines) :", {r["seed"]: r["reason"] for r in res if r["reason"] not in ("goal", "parked")})
    if a.out:
        Path(a.out).write_text(json.dumps(res, indent=1))
