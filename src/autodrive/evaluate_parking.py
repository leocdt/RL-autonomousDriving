"""Évaluer une politique de stationnement par type de place et par difficulté.

    python -m autodrive.evaluate_parking runs/park_v5_s2/final_30M.pt --episodes 1000 --json runs/park_v2/eval.json
    python -m autodrive.evaluate_parking runs/park_v5_s2/final_30M.pt --gif docs/images/parking_creneau.gif --kind creneau
"""
from __future__ import annotations

import argparse
import json
from collections import Counter

import numpy as np

from .sim.parking_env import REASONS, TYPES, ParkingConfig, ParkingEnv


def evaluate(policy, kind: int, difficulty: float, episodes: int, seed: int = 0) -> dict:
    env = ParkingEnv(ParkingConfig(num_envs=episodes, difficulty=difficulty, near_start=0.0, types=(kind,)), seed=seed)
    obs = env.reset()
    done = np.zeros(episodes, bool)
    reason, gears, length = np.zeros(episodes, int), np.zeros(episodes), np.zeros(episodes)
    while not done.all():
        obs, r, te, tr, info = env.step(policy(obs))
        for j, i in enumerate(info.get("done_idx", [])):
            if not done[i]:
                done[i] = True
                reason[i], gears[i], length[i] = info["ep_reason"][j], info["ep_gear_changes"][j], info["ep_length"][j]
    c = Counter(REASONS[k] for k in reason)
    ok = reason == 1
    return {"success": c["parked"] / episodes, "collision": c["collision"] / episodes,
            "timeout": c["timeout"] / episodes, "out_of_lot": c["out_of_lot"] / episodes,
            "gear_changes_success": float(gears[ok].mean()) if ok.any() else None,
            "duration_s_success": float(np.median(length[ok]) * 0.1) if ok.any() else None}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("checkpoint")
    ap.add_argument("--episodes", type=int, default=500)
    ap.add_argument("--difficulties", default="0.5,1.0")
    ap.add_argument("--json", default="")
    ap.add_argument("--gif", default="")
    ap.add_argument("--kind", default="creneau", choices=TYPES)
    args = ap.parse_args(argv)
    from .rl.ppo import Agent
    agent, _ = Agent.load(args.checkpoint)
    res = {}
    for d in map(float, args.difficulties.split(",")):
        for k, name in enumerate(TYPES):
            r = evaluate(agent, k, d, args.episodes, seed=100 + k)
            res[f"{name}@{d}"] = r
            print(f"difficulté {d:.1f} {name:9s}: réussite {r['success']:6.1%} | collision {r['collision']:5.1%} | "
                  f"temps écoulé {r['timeout']:5.1%} | changements de sens {r['gear_changes_success'] or 0:.1f} | "
                  f"durée {r['duration_s_success'] or 0:.0f} s")
    if args.json:
        with open(args.json, "w") as f:
            json.dump({"policy": args.checkpoint, "results": res}, f, indent=2, ensure_ascii=False)
    if args.gif:
        from .viz.parking_view import record
        env = ParkingEnv(ParkingConfig(num_envs=1, difficulty=1.0, near_start=0.0, types=(TYPES.index(args.kind),)), seed=7)
        print("GIF :", args.gif, record(env, agent, args.gif, title="PPO"))


if __name__ == "__main__":
    main()
