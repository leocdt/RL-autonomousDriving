"""Un utilisateur impatient : toutes les 6 s environ, il provoque un imprévu au hasard (touches E, F, V, O).

    python scripts/eval_provoke.py [courses] [new|old]
"""
import sys
from collections import Counter
from multiprocessing import get_context

import numpy as np

WHAT = ("crossing", "panic", "parked", "amber")


def one(a):
    seed, kind, model = a
    import torch
    torch.set_num_threads(1)
    from autodrive.live.engine import Control, Engine
    global E
    if "E" not in globals():
        E = Engine()
    rng, done, box = np.random.default_rng(seed), Counter(), {"t": 0}

    def poll():
        box["t"] += 1
        out = [{"cmd": "clock", "t": 1e9, "speed": 1}]
        if box["t"] % 60 == 0:
            out.append({"cmd": "event", "what": WHAT[int(rng.integers(4))]})
        return out

    ctl, last = Control(poll), {}
    trigger = ctl.trigger
    def spy(env):
        what = ctl.wanted[0] if ctl.wanted else None
        r = trigger(env)
        if what and r is None:
            done[what] += 1
        return r
    ctl.trigger = spy
    for m in E.run(dict(mode="route", kind=kind, traffic=1, crowd=1, surprises=0, seed=seed, model=model), ctl):
        for f in m.get("frames") or m.get("data", {}).get("frames", []):
            last = f
    return kind, m["reason"], last.get("av", [0, 0]), done


if __name__ == "__main__":
    n, model = int(sys.argv[1]) if len(sys.argv) > 1 else 60, sys.argv[2] if len(sys.argv) > 2 else "new"
    with get_context("spawn").Pool(14) as pool:
        res = pool.map(one, [(600 + i, ("city", "countryside")[i % 2], model) for i in range(n)], chunksize=1)
    for kind in ("city", "countryside"):
        r = [x for x in res if x[0] == kind]
        d = sum((x[3] for x in r), Counter())
        print(f"[{model}] {kind:12s} courses réussies {sum(x[1] == 'goal' for x in r)}/{len(r)} | imprévus évités "
              f"{sum(x[2][0] for x in r)}/{sum(x[2][1] for x in r)} | provoqués {dict(d)} | {dict(Counter(x[1] for x in r))}")
