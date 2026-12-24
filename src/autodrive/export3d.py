"""Exporter une carte et un épisode pour le visualiseur 3D (Godot), au format JSON.

    python -m autodrive.export3d runs/rl_v14_s1/final_14M.pt --kind city --out viewer/data/episode.json
    python -m autodrive.export3d --baseline expert --kind countryside

Le visualiseur ne contient aucune logique : il rejoue exactement ce que la simulation a calculé.
Conventions : coordonnées de la simu (x, y) en mètres, caps en radians (sens trigonométrique).
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path

import numpy as np

from .sim.drive_env import REASONS, DriveConfig, DriveEnv
from .world.decor import generate_decor
from .world.pool import A_CYCLE, A_G0, A_G1, A_OFFSET, C_H, MapPool
from .world.roadnet import LANE_WIDTH, ROAD_HALF_WIDTH, resample
from .world.routes import RX, RY, junction_connectors
from .world.rules import LIGHT, TURN, light_state

R2 = lambda a: np.round(np.asarray(a, float), 2).tolist()  # noqa: E731


def _point_from_node(road, node, dist):
    p = road.points_from(node)
    cum = np.r_[0, np.cumsum(np.linalg.norm(np.diff(p, axis=0), axis=1))]
    x, y = np.interp(dist, cum, p[:, 0]), np.interp(dist, cum, p[:, 1])
    k = int(np.clip(np.searchsorted(cum, dist), 1, len(p) - 1))
    d = p[k - 1] - p[k]                         # sens de circulation : vers le carrefour
    return np.array([x, y]), float(np.arctan2(d[1], d[0]))


def export_map(pool: MapPool, m: int) -> dict:
    net, rules = pool.nets[m], pool.rules[m]
    sdf = pool.sdf(m)
    x0, y0, res = float(pool.map_x0[m]), float(pool.map_y0[m]), pool.res
    roads = [{"pts": R2(resample(r.pts, 2.0)), "a": r.a, "b": r.b,
              "ra": round(float(net.junction_radius[r.a]), 2), "rb": round(float(net.junction_radius[r.b]), 2),
              "limit": int(round(r.speed_limit * 3.6))} for r in net.roads]
    nodes = [{"x": round(float(x), 2), "y": round(float(y), 2), "r": round(float(net.junction_radius[i]), 2),
              "kind": int(rules.junction_kind.get(i, 0)),
              "connectors": [R2(resample(c, 1.0)) for c in junction_connectors(net, i)]}
             for i, (x, y) in enumerate(net.nodes)]
    signals = []
    for i, a in enumerate(rules.approaches):
        if a.kind == TURN:                                         # rien à dessiner
            continue
        p, h = _point_from_node(net.roads[a.road], a.node, a.stop_dist)
        right = np.array([np.sin(h), -np.cos(h)])
        lane = p + right * LANE_WIDTH / 2
        pole = p + right * (ROAD_HALF_WIDTH + 0.7)
        signals.append({"id": i, "kind": a.kind, "x": round(float(lane[0]), 2), "y": round(float(lane[1]), 2),
                        "h": round(h, 3), "px": round(float(pole[0]), 2), "py": round(float(pole[1]), 2)})
    return {
        "kind": net.kind, "seed": int(pool.seeds[m]),
        "bounds": [x0, y0, x0 + sdf.shape[1] * res, y0 + sdf.shape[0] * res],
        "road_half_width": ROAD_HALF_WIDTH, "lane_width": LANE_WIDTH,
        "roads": roads, "nodes": nodes, "signals": signals,
        "crosswalks": [[round(c.x, 2), round(c.y, 2), round(c.heading, 3), round(c.half_len, 2)]
                       for c in rules.crosswalks],
        "decor": generate_decor(net, sdf, x0, y0, res, int(pool.seeds[m])),
    }


def record(env: DriveEnv, policy, max_steps: int = 6000) -> dict:
    """Une image par pas physique (0,1 s), même si l'agent ne décide que tous les action_repeat pas :
    on simule la répétition d'action à la main pour que le visualiseur interpole des pas courts."""
    pool = env.pool
    repeat = max(1, int(env.cfg.action_repeat))
    env.cfg.action_repeat = 1
    obs = env.reset()
    action = None
    k = int(env.route_k[0])
    m = int(pool.route_map[k])
    n_appr = len(pool.rules[m].approaches)
    appr = env.appr_tbl[pool.appr_off[m]:pool.appr_off[m] + n_appr]
    kinds = pool.appr_tbl[pool.appr_off[m]:pool.appr_off[m] + n_appr, 0].astype(int)
    frames, reason, cum = [], "timeout", 0.0
    pd, tr = env.peds, env.traffic
    for _ in range(max_steps):
        t_light = env.light_clock[0]
        states = light_state(appr[:, A_CYCLE], appr[:, A_OFFSET], appr[:, A_G0], appr[:, A_G1], t_light)
        states = np.where(kinds == LIGHT, states if env.cfg.lights else 0, -1)
        h_cw = env.cw_tbl[pd.cw[0], C_H]
        ped_h = np.arctan2(pd.dir[0] * np.cos(h_cw), -pd.dir[0] * np.sin(h_cw))
        snap = env.snapshot(0)
        frames.append({
            "e": R2([snap["x"], snap["y"], snap["yaw"], snap["steer"], snap["v"], snap["vlim"]]),
            "c": [[int(j), *R2([tr.x[0, j], tr.y[0, j], tr.h[0, j], tr.v[0, j]])]
                  for j in np.nonzero(tr.active[0])[0]],
            "p": [[int(j), *R2([pd.x[0, j], pd.y[0, j], ped_h[j]]), int(pd.state[0, j] == 2), int(pd.busy[0, j])]
                  for j in np.nonzero(pd.active[0])[0]],
            "l": states.astype(int).tolist(),
            "r": round(cum, 2),
        })
        if len(frames) % repeat == 1 or repeat == 1 or action is None:
            action = policy(obs)
        obs, r, term, trunc, info = env.step(action)
        cum += float(r[0])
        if "done_idx" in info and 0 in info["done_idx"]:
            reason = REASONS[int(info["ep_reason"][list(info["done_idx"]).index(0)])]
            break
    route = pool.route(k)
    return {"frames": frames, "reason": reason, "return": round(cum, 2),
            "route": R2(route[::4, [RX, RY]]), "map_index": m}


def main(argv=None):
    from .evaluate import SCENARIOS, TEST_SEEDS
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("checkpoint", nargs="?")
    ap.add_argument("--baseline", choices=["expert", "pursuit"])
    ap.add_argument("--scenario", choices=list(SCENARIOS), default="tout")
    ap.add_argument("--kind", choices=["city", "countryside", "any"], default="city")
    ap.add_argument("--min-events", type=int, default=3, help="lignes d'arrêt + passages piétons minimum")
    ap.add_argument("--seeds", default=TEST_SEEDS)
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--out", default="viewer/data/episode.json")
    ap.add_argument("--require-goal", action="store_true", help="réessayer d'autres itinéraires jusqu'à une arrivée")
    ap.add_argument("--tries", type=int, default=40)
    args = ap.parse_args(argv)
    if not args.checkpoint and not args.baseline:
        ap.error("donner un checkpoint ou --baseline")

    a, b = map(int, args.seeds.split(":"))
    pool = MapPool.build(range(a, b), routes_per_map=16)
    env_kw = dict(SCENARIOS[args.scenario])
    if args.checkpoint:
        from .rl.ppo import Agent
        agent, ck = Agent.load(args.checkpoint)
        base = {k: v for k, v in ck["env_cfg"].items() if k != "num_envs" and k in DriveConfig.__dataclass_fields__}
        base["preview_dists"] = tuple(base["preview_dists"])
        from .evaluate import EVAL_OVERRIDES
        env_kw = {**base, **EVAL_OVERRIDES, **env_kw}
    # choix d'un itinéraire intéressant (type de carte, nombre d'événements), éventuellement réussi
    seed, tries = args.seed, 0
    while True:
        for seed in range(seed, seed + 500):
            env = DriveEnv(pool, DriveConfig(num_envs=1, **env_kw), seed=seed)
            env.reset()
            k = int(env.route_k[0])
            kind = pool.nets[pool.route_map[k]].kind
            if (args.kind in ("any", kind)) and pool.stop_cnt[k] + pool.cw_cnt[k] >= args.min_events:
                break
        env = DriveEnv(pool, DriveConfig(num_envs=1, **env_kw), seed=seed)
        if args.checkpoint:
            policy, name = agent, args.checkpoint
        else:
            from .baselines import PurePursuit, RuleBasedDriver
            policy = RuleBasedDriver(env) if args.baseline == "expert" else PurePursuit(env)
            name = args.baseline
        ep = record(env, policy)
        tries += 1
        if not args.require_goal or ep["reason"] == "goal" or tries >= args.tries:
            break
        seed += 1
    data = {"version": 1, "dt": env.cfg.dt, "policy": name, "scenario": args.scenario,
            "map": export_map(pool, ep.pop("map_index")), **ep}
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(data, separators=(",", ":"), ensure_ascii=False))
    print(f"{out} : {len(ep['frames'])} images, fin = {ep['reason']}, R = {ep['return']}, "
          f"{len(data['map']['decor']['buildings'])} bâtiments, {len(data['map']['decor']['trees'])} arbres, "
          f"{out.stat().st_size / 1e6:.1f} Mo")


if __name__ == "__main__":
    main()
