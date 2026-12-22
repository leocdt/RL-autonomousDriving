"""Stationnement dans des conditions réalistes : voisins mal garés, places serrées, voisinage et rue variables.

    python scripts/parking_realism_eval.py runs/park_v2/latest.pt [épisodes par type]

Compare les places idéales de l'entraînement d'origine et les parkings « réalistes » (messy = 1), puis détaille
selon le voisinage (créneau), la place disponible et la largeur de la rue. Écrit <checkpoint>_realisme.json.
"""
import json
import sys

import numpy as np
import torch

from autodrive.rl.ppo import Agent
from autodrive.sim.parking_env import (BATAILLE, CAR_W, COLLISION, CRENEAU, PARKED, TYPES, ParkingConfig, ParkingEnv)

torch.set_num_threads(1)
ckpt = sys.argv[1]
N = int(sys.argv[2]) if len(sys.argv) > 2 else 1000
agent = Agent.load(ckpt)[0]


def run(kind, messy, seed=500):
    env = ParkingEnv(ParkingConfig(num_envs=N, difficulty=1.0, near_start=0.0, types=(kind,), messy=messy), seed=seed + kind)
    obs = env.reset()
    c = np.where(env.obs_on[..., None], env.obs_c.mean(2), 1e4)                      # centres des obstacles
    ctr = env.spot.mean(1)
    if kind == CRENEAU:
        near = (np.abs(c[..., 0]) < 6.4) & (np.abs(c[..., 1] + 1.1) < 0.7)
        front, rear = (near & (c[..., 0] > 0)).any(1), (near & (c[..., 0] < 0)).any(1)
        room = np.ptp(env.spot[:, :, 0], axis=1)                                      # longueur de la place
    else:                                                                              # largeur libre entre voisines
        t = env.spot[:, 1] - env.spot[:, 0]
        nrm = t / np.linalg.norm(t, axis=1, keepdims=True)
        lat = np.einsum("nmkd,nd->nmk", env.obs_c - ctr[:, None, None], nrm)
        side = env.obs_on & (np.linalg.norm(c - ctr[:, None], axis=-1) < 4.2)
        r = np.where(side & (lat.mean(2) > 0), lat.min(2), 9.0).min(1)
        q = np.where(side & (lat.mean(2) < 0), lat.max(2), -9.0).max(1)
        front, rear = r < 9.0, q > -9.0
        room = r - q
    far = env.bounds[:, 3].copy()
    out, gears, done = np.zeros(N, int), np.zeros(N), np.zeros(N, bool)
    while not done.all():
        obs, _, _, _, info = env.step(agent(obs))
        for j, i in enumerate(info.get("done_idx", [])):
            if not done[i]:
                done[i], out[i], gears[i] = True, info["ep_reason"][j], info["ep_gear_changes"][j]
    ok = out == PARKED
    d = {"reussite": ok.mean(), "collision": (out == COLLISION).mean(), "changements_de_sens": gears[ok].mean() if ok.any() else 0}
    if messy:
        both = front & rear
        d["voisinage"] = {k: [float(ok[m].mean()), int(m.sum())] for k, m in
                          (("deux", both), ("une seule", front ^ rear), ("aucune", ~front & ~rear)) if m.any()}
        if kind == CRENEAU:
            d["voisinage"].update(devant=[float(ok[front & ~rear].mean()), int((front & ~rear).sum())],
                                  derriere=[float(ok[rear & ~front].mean()), int((rear & ~front).sum())])
        cuts = (5.4, 6.0, 6.8, 8.0) if kind == CRENEAU else (CAR_W + 0.5, 2.8, 3.2, 3.6, 4.6)
        d["place"] = {f"{a:.1f}-{b:.1f} m": [float(ok[m].mean()), int(m.sum())] for a, b in zip(cuts[:-1], cuts[1:])
                      if (m := both & (room >= a) & (room < b)).sum() > 20}
        if kind != BATAILLE:
            d["rue"] = {f"{a:g}-{b:g} m": [float(ok[m].mean()), int(m.sum())] for a, b in ((5.6, 6.5), (6.5, 7.5), (7.5, 8.5), (8.5, 10.6))
                        if (m := (far >= a) & (far < b)).sum() > 20}
    return d


res = {}
for kind, name in enumerate(TYPES):
    for messy in (0.0, 1.0):
        r = res[f"{name}_{'realiste' if messy else 'ideal'}"] = run(kind, messy)
        extra = "" if not messy else " | " + " | ".join(
            k + " " + ", ".join(f"{q} {v[0]:.0%}" for q, v in r[k].items()) for k in ("voisinage", "place", "rue") if k in r)
        print(f"{name:9s} {'réaliste' if messy else 'idéal   '} {r['reussite']:6.1%} (collisions {r['collision']:.1%}, "
              f"changements de sens {r['changements_de_sens']:.1f}){extra}", flush=True)
json.dump(res, open(ckpt.replace(".pt", "_realisme.json"), "w"), indent=1, ensure_ascii=False, default=float)
