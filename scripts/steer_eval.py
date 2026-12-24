"""À-coups du volant : combien de fois la voiture corrige-t-elle dans un sens puis dans l'autre ?

    python scripts/steer_eval.py runs/priorites/final.pt [autres modèles...]

Un à-coup : entre deux instants espacés de 0,2 s, les roues changent de côté et l'accélération latérale varie de plus de 1 m/s².
Compté par kilomètre, sur routes vides (lignes droites seulement) et en circulation complète. « 1 degré » : les mêmes changements de
côté, comptés quand l'angle des roues varie de plus de 1°. L'écart à l'axe de la voie est mesuré sur les lignes droites.
"""
import json
import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
import torch

WHEELBASE = 2.7


def measure(job):
    path, scenario = job
    torch.set_num_threads(1)
    ck = torch.load(path, map_location="cpu", weights_only=False)
    fast = "distance" in ck["env_cfg"] and "lanes3" in ck["env_cfg"]
    steer, bend, lat, speed = [], [], [], []
    if fast:
        from autodrive.rl.ppo import Agent
        from autodrive.sim.highway import LANE_W, TRAINING_OFF, HighwayConfig, HighwayEnv
        kw = {k: tuple(v) if isinstance(v, list) else v for k, v in ck["env_cfg"].items() if k in HighwayConfig.__dataclass_fields__}
        kw.update(TRAINING_OFF, num_envs=64, entry=0.0, exit=0.0, wet=0.0, fog=0.0, noise=0.0, panic=0.0, difficulty=0.0 if scenario == "vide" else 1.0)
        env, agent = HighwayEnv(HighwayConfig(**kw), seed=3), Agent.load(path)[0]
        now = lambda: (np.abs(env.curvature(env.s)), env.y - (env.lane_of(env.y) + 0.5) * LANE_W)  # noqa: E731
        steps, every = 300, 2
    else:
        from autodrive.evaluate import EVAL_OVERRIDES, SCENARIOS
        from autodrive.sim.drive_env import DriveConfig, DriveEnv
        from autodrive.world.pool import MapPool
        from autodrive.world.routes import RK
        eyes = ck.get("kind") == "vision"
        pool = MapPool.build(range(100000, 100024), routes_per_map=16, verbose=False)
        kw = {k: v for k, v in ck["env_cfg"].items() if k in DriveConfig.__dataclass_fields__}
        kw.update(EVAL_OVERRIDES, **SCENARIOS["routes_vides" if scenario == "vide" else "tout"], num_envs=64, preview_dists=tuple(kw["preview_dists"]))
        env = DriveEnv(pool, DriveConfig(**kw), seed=3)
        if eyes:
            from autodrive.rl.vision import VisionAgent
            from autodrive.sim.camera import Scenery
            agent = VisionAgent.load(path)[0].watch(env, Scenery(pool))
        else:
            from autodrive.rl.ppo import Agent
            agent = Agent.load(path)[0]
        now = lambda: (np.abs(pool.route_flat[env.roff + env.ridx, RK]), env.lat)  # noqa: E731
        steps, every = 200 if scenario == "vide" else 300, 2
    inner, count = env._step_once, [0]

    def one(action):
        out = inner(action)
        count[0] += 1
        if count[0] % every == 0:
            k, y = now()
            steer.append(env.steer.copy()), bend.append(np.array(k)), lat.append(np.array(y)), speed.append(env.v.copy())
        return out
    env._step_once, obs = one, env.reset()
    for _ in range(steps):
        obs, *_ = env.step(agent(obs))
    s, k, y, v = (np.array(q, float) for q in (steer, bend, lat, speed))
    pull = v ** 2 * np.tan(s) / WHEELBASE
    flip = np.sign(s[1:]) * np.sign(s[:-1]) < 0
    jolt, degree = flip & (np.abs(np.diff(pull, axis=0)) > 1.0), flip & (np.abs(np.degrees(np.diff(s, axis=0))) > 1.0)
    keep = (k[1:] < 1 / 800) if scenario == "vide" and not fast else np.ones_like(flip)
    km = float((v[1:] * keep).sum()) * 0.2 / 1000
    still = keep & (v[1:] > 3)
    return path, scenario, dict(jolts_per_km=round(float((jolt & keep).sum()) / km, 2), one_degree_per_km=round(float((degree & keep).sum()) / km, 2),
                                pull_change=round(float(np.sqrt((np.diff(pull, axis=0)[still] ** 2).mean())), 3),
                                off_centre_cm=round(100 * float(np.median(np.abs(y[1:][still])))), km=round(km))


if __name__ == "__main__":
    paths, res = sys.argv[1:], {}
    with ProcessPoolExecutor(4) as ex:
        for path, sc, r in ex.map(measure, [(p, s) for p in paths for s in ("vide", "complet")]):
            res.setdefault(path, {})[sc] = r
            print(f"{path:36s} {sc:8s} à-coups {r['jolts_per_km']:6.2f}/km | plus de 1° {r['one_degree_per_km']:6.2f}/km | variation latérale {r['pull_change']:.2f} m/s² "
                  f"par 0,2 s | {r['off_centre_cm']} cm de l'axe ({r['km']} km)", flush=True)
    Path("runs/final_eval/volant.json").write_text(json.dumps(res, indent=1))
