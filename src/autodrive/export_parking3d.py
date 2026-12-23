"""Exporter un épisode de stationnement (bataille, épi, créneau) pour le visualiseur 3D (Godot).

    python -m autodrive.export_parking3d --kind creneau
    python -m autodrive.export_parking3d runs/park_v5_s2/final_30M.pt --kind bataille --out viewer/data/parking_bataille.json

La politique entraînée joue un épisode de `ParkingEnv` (difficulté réaliste, départ normal) ; on
enregistre la géométrie exacte du parking (voitures garées, trottoirs, place visée) et la pose de la
voiture à chaque pas (dt = 0,1 s). Le visualiseur ne contient aucune logique : il rejoue ces données.

Format (JSON, "version": 1, "scene": "parking") :
    dt, policy, scenario (type), reason, return, route (trajectoire [x, y] sous-échantillonnée),
    frames[{e: [x, y, cap, braquage, v, v_max], r: récompense cumulée, g: changements de sens,
            a: action de la politique [volant, accélération], lid: distances du lidar (m)}],
    parking{kind, kind_name, bounds [xmin, ymin, xmax, ymax], goal [x, y, cap], spot (4 coins),
            cars [[cx, cy, cap, L, W]] (obstacles de la simulation), walls [[cx, cy, cap, L, W]],
            deco_cars [[cx, cy, cap, L, W]] (décor hors zone simulée, jamais touché par la trajectoire),
            lines [[x1, y1, x2, y2]] (marquage au sol), spots [4 coins] (places dessinées),
            lidar {angles (rad, relatifs au cap), range (m)}}.
Conventions : coordonnées simu (x, y) en mètres, caps en radians (sens trigonométrique).
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path

import numpy as np

from .sim.parking_env import BATAILLE, CAR_L, CAR_W, EPI, TYPES, ParkingConfig, ParkingEnv, _box_corners

R2 = lambda a: np.round(np.asarray(a, float), 3).tolist()  # noqa: E731


def _rect_params(c: np.ndarray) -> list[float]:
    """4 coins (ordre de _box_corners : avant-gauche, avant-droit, arrière-droit, arrière-gauche)
    -> [cx, cy, cap, L, W]."""
    front, back = (c[0] + c[1]) / 2, (c[2] + c[3]) / 2
    d = front - back
    L = float(np.linalg.norm(d))
    W = float(np.linalg.norm(c[0] - c[1]))
    cx, cy = c.mean(0)
    return [float(cx), float(cy), float(np.arctan2(d[1], d[0])), L, W]


def _is_car(p: list[float]) -> bool:
    return abs(p[3] - CAR_L) < 0.3 and abs(p[4] - CAR_W) < 0.3


def _layout(kind: int, spot: np.ndarray, goal, aisle: float | None = 7.0) -> tuple[list, list, list]:
    """Marquage au sol, places dessinées et emplacements de décor, d'après la géométrie de ParkingEnv.

    aisle : largeur de l'allée en bataille, ou None s'il n'y a pas de rangée en face."""
    lines, spots, slots = [], [], []         # slots : (cx, cy, cap, rang |k|) pour les voitures de décor
    if kind == BATAILLE:
        W, D = 2.6, 5.0
        for y0, y1 in ((-D, 0.0),) + (((aisle, aisle + D),) if aisle else ()):
            for j in range(-7, 8):
                x = (j - 0.5) * W
                lines.append([x, y0, x, y1])
            lines.append([6.5 * W, y0, 6.5 * W, y1])
            for k in range(-7, 7 + 1):
                cy = (y0 + y1) / 2
                spots.append(_box_corners(np.array(k * W), np.array(cy), np.array(np.pi / 2), D, W).tolist())
                if abs(k) > 3:
                    slots.append((k * W, cy, np.pi / 2, abs(k)))
    elif kind == EPI:
        ang = np.radians(60)
        W, D = 2.6, 5.0
        pitch = W / np.sin(ang)
        h = -ang
        t = np.array([np.cos(h), np.sin(h)])
        n = np.array([-np.sin(h), np.cos(h)])
        off = t * D / 2
        for j in range(-6, 8):
            c = np.array([j * pitch, 0.0]) + off - n * W / 2
            a, b = c - t * D / 2, c + t * D / 2
            lines.append([a[0], a[1], b[0], b[1]])
        for k in range(-6, 7):
            c = np.array([k * pitch, 0.0]) + off
            spots.append(_box_corners(np.array(c[0]), np.array(c[1]), np.array(h), D, W).tolist())
            if abs(k) > 3:
                slots.append((c[0], c[1], h, abs(k)))
    else:
        gap = float(np.ptp(spot[:, 0]))                             # longueur libre de la place
        lane_y = float(goal[1])
        lines.append([-24.0, 0.0, 24.0, 0.0])                       # limite de la file de stationnement
        for x in (-gap / 2, gap / 2):                                 # repères de la place
            lines.append([x, -2.2, x, 0.0])
        x = -24.0
        while x < 24.0:                                               # axe de la rue (tirets)
            lines.append([x, 3.0, min(x + 3.0, 24.0), 3.0])
            x += 8.0
        spots.append(spot.tolist())
        x_out = gap / 2 + CAR_L * 2 + 1.9                             # au-delà des voitures simulées
        for side in (-1, 1):
            x = x_out + 1.2 + CAR_L / 2
            while x + CAR_L / 2 < 24.5:
                slots.append((side * x, lane_y, 0.0, int(x)))
                x += CAR_L + np.random.default_rng(int(x * 10)).uniform(0.9, 2.0)
    return lines, spots, slots


def _deco_cars(slots, traj: np.ndarray, rng, fill: float = 0.8, mess: float = 1.0) -> list:
    """Voitures garées de décor hors de la zone simulée, seulement là où la trajectoire ne passe jamais."""
    out = []
    ego = _box_corners(traj[:, 0], traj[:, 1], traj[:, 2], CAR_L + 1.0, CAR_W + 1.0) if len(traj) else None
    for cx, cy, h, _ in slots:
        if rng.random() > fill:
            continue
        hh = h + (np.pi if (rng.random() < 0.5 and abs(np.sin(h)) > 0.99) else 0.0)
        c = _box_corners(np.array(cx), np.array(cy), np.array(hh), CAR_L, CAR_W)
        if ego is not None:
            lo, hi = c.min(0), c.max(0)
            near = ((ego[..., 0].max(1) > lo[0]) & (ego[..., 0].min(1) < hi[0]) &
                    (ego[..., 1].max(1) > lo[1]) & (ego[..., 1].min(1) < hi[1]))
            if near.any():
                continue
        out.append(R2([cx + rng.normal(0, 0.06 * mess), cy + rng.normal(0, 0.06 * mess), hh + rng.normal(0, 0.02 * mess),
                       CAR_L, CAR_W]))
    return out


def record(env: ParkingEnv, policy, max_steps: int = 800) -> dict:
    obs = env.reset()
    env._reset_envs = lambda e: None          # garder la pose finale (pas de réinitialisation auto)
    snap0 = env.snapshot(0)
    frames, cum, reason = [], 0.0, "timeout"
    cfg = env.cfg

    def frame(s, a):
        return {"e": R2([s["x"], s["y"], s["yaw"], s["steer"], s["v"], cfg.max_speed]),
                "r": round(cum, 2), "g": int(env.n_gear[0]), "a": R2(a),
                "lid": np.round(np.asarray(s["lidar"], float), 2).tolist()}

    frames.append(frame(snap0, (0.0, 0.0)))
    for _ in range(max_steps):
        action = policy(obs)
        obs, r, term, trunc, info = env.step(action)
        cum += float(r[0])
        frames.append(frame(env.snapshot(0), action[0]))
        if "done_idx" in info and 0 in info["done_idx"]:
            reason = env.reasons[int(info["ep_reason"][list(info["done_idx"]).index(0)])]
            break
    return {"snap0": snap0, "frames": frames, "reason": reason, "return": round(cum, 2)}


def export_episode(policy, kind: int, seed: int, difficulty: float, name: str, occupancy: float = 0.75,
                   messy: float = 0.0, row_ends=ParkingConfig.row_ends) -> dict:
    env = ParkingEnv(ParkingConfig(num_envs=1, difficulty=difficulty, near_start=0.0, types=(kind,),
                                   occupancy=occupancy, messy=messy, row_ends=row_ends,
                                   from_behind=0.0), seed=seed)      # arrivée normale : à hauteur de la voiture de devant
    ep = record(env, policy)
    s0 = ep.pop("snap0")
    obstacles = [_rect_params(c) for c in s0["obstacles"]]
    cars = [R2(p) for p in obstacles if _is_car(p)]
    walls = [R2(p) for p in obstacles if not _is_car(p)]
    row = any(c[1] > 5.0 for c in cars)                       # bataille : une rangée de voitures en face ?
    aisle = (float(env.bounds[0, 3]) - 6.0 if row else None) if messy else 7.0
    lines, spots, slots = _layout(kind, s0["spot"], s0["goal"], aisle)
    traj = np.array([f["e"][:3] for f in ep["frames"]], float)
    rng = np.random.default_rng(seed + 101)
    return {
        "version": 1, "scene": "parking", "dt": env.cfg.dt, "policy": name, "scenario": TYPES[kind],
        "reason": ep["reason"], "return": ep["return"],
        "route": R2(traj[::3, :2]),
        "parking": {
            "kind": kind, "kind_name": TYPES[kind], "bounds": R2(env.bounds[0]),
            "goal": R2(s0["goal"]), "spot": R2(s0["spot"]),
            "cars": cars, "walls": walls, "deco_cars": _deco_cars(slots, traj, rng, min(occupancy + 0.05, 1.0), 3.0 if messy else 1.0),
            "lines": R2(lines), "spots": R2(spots),
            "tol": {"long": env.cfg.tol_long, "lat": env.cfg.tol_lat, "yaw": env.cfg.tol_yaw},
            # lidar de l'agent : rayons depuis le centre de la voiture, angles relatifs au cap
            "lidar": {"angles": R2(env.ray_angles), "range": env.cfg.ray_range},
        },
        "frames": ep["frames"],
    }


def main(argv=None):
    os.environ.setdefault("OMP_NUM_THREADS", "1")
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("checkpoint", nargs="?", default="runs/park_v5_s2/final_30M.pt")
    ap.add_argument("--kind", choices=TYPES, default="creneau")
    ap.add_argument("--difficulty", type=float, default=1.0)
    ap.add_argument("--seed", type=int, default=0, help="première graine essayée")
    ap.add_argument("--tries", type=int, default=30, help="graines essayées pour trouver une réussite")
    ap.add_argument("--any", action="store_true", help="garder le premier épisode, réussi ou non")
    ap.add_argument("--out", default="")
    args = ap.parse_args(argv)

    import torch
    torch.set_num_threads(1)
    from .rl.ppo import Agent
    ckpt = Path(args.checkpoint)
    if not ckpt.exists() and ckpt.name == "best.pt" and (ckpt.parent / "latest.pt").exists():
        ckpt = ckpt.parent / "latest.pt"
    agent, _ = Agent.load(ckpt)
    kind = TYPES.index(args.kind)
    data = None
    for seed in range(args.seed, args.seed + args.tries):
        data = export_episode(agent, kind, seed, args.difficulty, str(ckpt))
        print(f"graine {seed} : {data['reason']}, {len(data['frames'])} images, R = {data['return']}")
        if args.any or data["reason"] == "parked":
            break
    out = Path(args.out or f"viewer/data/parking_{args.kind}.json")
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(data, separators=(",", ":"), ensure_ascii=False))
    print(f"{out} : {data['scenario']}, fin = {data['reason']}, {len(data['frames'])} images "
          f"({len(data['frames']) * data['dt']:.1f} s), {len(data['parking']['cars'])} voitures garées, "
          f"{out.stat().st_size / 1e3:.0f} ko")


if __name__ == "__main__":
    main()
