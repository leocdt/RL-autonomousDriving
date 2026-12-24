"""S'insérer sur l'autoroute, dans les vraies conditions du taxi : bretelles des régions, circulation et imprévus du launcher.

    python scripts/merge_eval.py runs/autoroute/final.pt [insertions] [circulation 0-2] [imprévus 0-2] [exemples à montrer]

L'épreuve « insertion » de highway_eval.py se passe sur une route générée au hasard. Ici, l'agent arrive de la bretelle à 55-70 km/h, comme dans
une course, et on le suit sur 900 m : l'accident arrivait souvent juste après l'insertion, en filant vers la deuxième voie.
Écrit runs/final_eval/bretelles.json.
"""
import json
import sys
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
import torch

from autodrive.live import highway as hw
from autodrive.live.ride import Axis, RegionHighway, load_region
from autodrive.memory import workers
from autodrive.rl.ppo import Agent
from autodrive.sim.highway import LANE_W, REASONS, RUNNING, TRAINING_OFF, HighwayConfig

REGIONS, FOLLOW = (1, 2, 3), 900.0


def scene(env) -> list:
    """Nous, puis les véhicules à moins de 30 m : (distance, position latérale, km/h, voie visée, type)."""
    near = np.nonzero(env.on[0] & (np.abs(env.os[0] - env.s[0]) < 30))[0]
    return [round(float(env.s[0])), round(float(env.y[0]), 1), round(float(env.v[0] * 3.6)),
            [[round(float(env.os[0, j] - env.s[0]), 1), round(float(env.oy[0, j]), 1), round(float(env.ov[0, j] * 3.6)), int(env.olane[0, j]), int(env.okind[0, j])] for j in near]]


def merges(job):
    path, first, n, traffic, surprises = job
    torch.set_num_threads(1)
    agent, ck = Agent.load(path)
    keep = {k: tuple(v) if isinstance(v, list) else v for k, v in ck["env_cfg"].items() if k in HighwayConfig.__dataclass_fields__ and k != "num_envs"}
    cfg = HighwayConfig(**{**keep, **TRAINING_OFF, "num_envs": 1, "action_repeat": 1, "difficulty": 1.0, "density": hw.DENSITY[traffic], "entry": 0.0,
                           "exit": 0.0, "panic": hw.PANIC[surprises], "wet": 0.0, "fog": 0.0, "noise": 0.0, "max_episode_s": 1800.0})
    out = []
    for seed in range(first, first + n):
        rng = np.random.default_rng(seed)
        region, _ = load_region(REGIONS[seed % 3])
        H, way, i = region.highway, int(rng.integers(2)), int(rng.integers(len(region.interchanges) - 1))
        s0, s1 = H.leg(way, i, i + 1) if way == 0 else H.leg(way, i + 1, i)
        env = RegionHighway(cfg, int(rng.integers(1 << 31)), Axis(H, way, s0), abs(s1 - s0), H.lanes)
        v, d = float(rng.uniform(15, 20)), -420.0
        env.drift(d, -60.0, v)
        env.fill()
        while d < 0:                                           # la circulation vit sa vie pendant qu'on arrive
            env.drift(d, -60.0 if d < -120 else -LANE_W / 2, v)
            d += v * 0.1
        env.s[:], env.y[:], env.v[:], env.steer[:], env.t[:], env.psi[:] = 0.0, -LANE_W / 2, v, 0.0, 0, 0.0
        env.cover, env.prev_action[:], env.passed[:] = env._ego_cover(), 0.0, 0
        story, why = [], RUNNING
        while why == RUNNING and env.s[0] < FOLLOW and len(story) < 4000:
            if len(story) % 2 == 0:
                act = np.asarray(agent(env._observe(np.arange(1))), np.float32)
            story.append(scene(env))
            why = int(env._step_once(act)[1][0])
            if len(story) % 2 == 0:
                env.prev_action = act
        out.append(dict(seed=seed, reason="ok" if why == RUNNING or REASONS[why] == "goal" else REASONS[why], at=round(float(env.s[0])),
                        story=story[-40::5] + story[-1:]))
    return out


if __name__ == "__main__":
    n, traffic, surprises, show = ([int(q) for q in sys.argv[2:]] + [600, 1, 1, 0][len(sys.argv) - 2:])[:4]
    for r in REGIONS:
        load_region(r)
    with ProcessPoolExecutor(workers(6, 0.9)) as ex:
        res = sum(ex.map(merges, [(sys.argv[1], k * n // 12, n // 12, traffic, surprises) for k in range(12)]), [])
    c = Counter(r["reason"] for r in res)
    print(f"{sys.argv[1]} | {len(res)} insertions, circulation {traffic}, imprévus {surprises} : {c['ok'] / len(res):.1%} sans faute | "
          + ", ".join(f"{k} {v} ({v / len(res):.1%})" for k, v in c.most_common() if k != "ok"))
    bad = [r for r in res if r["reason"] in ("car_hit", "cut_in")]
    for r in bad[:show]:
        print(f"  graine {r['seed']} : {r['reason']} à {r['at']} m")
        for s, y, v, others in r["story"]:
            print(f"     s {s} y {y} {v} km/h", others)
    Path("runs/final_eval/bretelles.json").write_text(json.dumps(dict(model=sys.argv[1], traffic=traffic, surprises=surprises, n=len(res), reasons=c), indent=1))
