"""Le modèle de stationnement tient-il quand la géométrie change un peu ? (difficulté 1)

    python scripts/parking_generalization.py runs/park_v2/latest.pt

- largeur de la rue : distance entre la ligne des places et le bord opposé (toujours 6 m en créneau et 7 m
  d'allée en bataille à l'entraînement) ;
- distance latérale de départ aux places.
"""
import json
import sys
from multiprocessing import get_context

import numpy as np

from autodrive.sim.parking_env import BATAILLE, CRENEAU, EPI, PARKED, TYPES, ParkingConfig, ParkingEnv

CKPT = sys.argv[1] if len(sys.argv) > 1 else "runs/park_v2/latest.pt"
N = int(sys.argv[2]) if len(sys.argv) > 2 else 1000


class Variant(ParkingEnv):
    far = start_y = None

    def _scenario(self, i):
        kind, boxes, goal, spot, start, bounds = super()._scenario(i)
        if self.far is not None:
            boxes = [b for b in boxes if b[1] < 4.0] + [(0.0, self.far + 0.5, 0.0, 50.0, 1.0)]
            bounds = (*bounds[:3], self.far)
        if self.start_y is not None:
            start = (start[0], self.start_y + self.rng.uniform(-0.05, 0.05), self.rng.normal(0, 0.02))
        return kind, boxes, goal, spot, start, bounds


def run(case):
    import torch
    torch.set_num_threads(1)
    from autodrive.rl.ppo import Agent
    kind, far, y = case
    agent = Agent.load(CKPT)[0]
    env = Variant(ParkingConfig(num_envs=N, difficulty=1.0, near_start=0.0, types=(kind,)), seed=7)
    env.far, env.start_y = far, y
    obs, done, ok = env.reset(), np.zeros(N, bool), 0
    while not done.all():
        obs, _, _, _, info = env.step(agent(obs))
        for i, r in zip(info.get("done_idx", []), info.get("ep_reason", [])):
            ok += (not done[i]) and r == PARKED
            done[i] = True
    return dict(type=TYPES[kind], bord_oppose=far, depart_y=y, reussite=ok / N)


if __name__ == "__main__":
    cases = [(CRENEAU, f, None) for f in (None, 5.5, 6.0, 6.5, 7.0, 7.5, 8.0)]
    cases += [(BATAILLE, f, None) for f in (None, 7.0, 8.0, 9.0)] + [(EPI, f, None) for f in (None, 8.0, 9.0)]
    cases += [(BATAILLE, None, y) for y in (2.5, 2.75, 3.0, 3.5, 4.0)]
    with get_context("spawn").Pool(6) as pool:
        res = pool.map(run, cases, chunksize=1)
    for r in res:
        print(f"{r['type']:9s} bord opposé {r['bord_oppose'] or 'entraînement'!s:13s} départ y {r['depart_y'] or 'tiré'!s:5s} {r['reussite']:6.1%}")
    json.dump(res, open("runs/final_eval/parking_generalisation.json", "w"), indent=1, ensure_ascii=False)
