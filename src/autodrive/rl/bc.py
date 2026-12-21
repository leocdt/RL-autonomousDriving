"""Clonage comportemental (behavior cloning) de l'expert à règles, pour initialiser PPO.

Collecte façon DART : on exécute l'action de l'expert bruitée, mais on étiquette avec l'action
propre de l'expert. Le réseau apprend ainsi à revenir sur la bonne trajectoire après une erreur,
ce qui limite l'accumulation d'erreurs du clonage pur.

    python -m autodrive.rl.bc --out runs/bc/bc.pt --samples 3000000
    python -m autodrive.train --run-name bc_ppo --init-from runs/bc/bc.pt --critic-warmup 20
"""
from __future__ import annotations

import argparse
import time
from dataclasses import asdict
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn

from ..baselines import RuleBasedDriver
from ..sim.drive_env import DriveConfig, DriveEnv
from ..world.pool import MapPool
from .ppo import ActorCritic, PPOConfig, RunningMeanStd, normalize_obs, parse_seeds


def collect(env: DriveEnv, n_samples: int, noise: float, rng: np.random.Generator):
    expert = RuleBasedDriver(env)
    obs = env.reset()
    O, A = [], []
    n = 0
    while n < n_samples:
        a = expert(obs)
        O.append(obs.copy())
        A.append(a)
        noisy = np.clip(a + rng.normal(0, noise, a.shape), -1, 1).astype(np.float32)
        obs, *_ = env.step(noisy)
        n += env.n
    return np.concatenate(O)[:n_samples], np.concatenate(A)[:n_samples]


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", default="runs/bc/bc.pt")
    ap.add_argument("--samples", type=int, default=3_000_000)
    ap.add_argument("--noise", type=float, default=0.2)
    ap.add_argument("--epochs", type=int, default=8)
    ap.add_argument("--train-seeds", default="0:96")
    ap.add_argument("--threads", type=int, default=8)
    ap.add_argument("--init-logstd", type=float, default=-1.2)
    ap.add_argument("--env", action="append", default=[], metavar="CLE=VALEUR")
    args = ap.parse_args(argv)

    pool = MapPool.build(parse_seeds(args.train_seeds), routes_per_map=16)
    torch.set_num_threads(args.threads)
    env_over = {k: eval(v, {}, {}) for k, v in (e.split("=", 1) for e in args.env)}
    env = DriveEnv(pool, DriveConfig(num_envs=256, **env_over), seed=0)
    t0 = time.time()
    O, A = collect(env, args.samples, args.noise, np.random.default_rng(0))
    print(f"[BC] {len(O):,} exemples collectés en {time.time() - t0:.0f} s")

    rms = RunningMeanStd((env.obs_dim,))
    rms.update(O.astype(np.float64))
    X = torch.from_numpy(normalize_obs(O, rms))
    Y = torch.from_numpy(A)
    cfg = PPOConfig(init_logstd=args.init_logstd, env=env_over)
    model = ActorCritic(env.obs_dim, env.action_dim, cfg.hidden, cfg.init_logstd)
    opt = torch.optim.Adam(model.actor.parameters(), lr=1e-3)
    n = len(X)
    for ep in range(args.epochs):
        perm = torch.randperm(n)
        tot = 0.0
        for i in range(0, n, 4096):
            idx = perm[i:i + 4096]
            loss = ((model.actor(X[idx]) - Y[idx]) ** 2).mean()
            opt.zero_grad(set_to_none=True)
            loss.backward()
            opt.step()
            tot += loss.item() * len(idx)
        for g in opt.param_groups:
            g["lr"] *= 0.7
        print(f"[BC] époque {ep + 1}/{args.epochs} : MSE {tot / n:.4f}")

    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    torch.save({
        "model": model.state_dict(), "optimizer": None, "obs_rms": rms.state(), "ret_rms": None,
        "global_step": 0, "iteration": 0, "best_score": -np.inf, "hours": 0.0, "stage": 0,
        "cfg": asdict(cfg), "env_cfg": asdict(env.cfg), "obs_dim": env.obs_dim, "act_dim": env.action_dim,
        "obs_slices": {k: (v.start, v.stop) for k, v in env.obs_slices.items()},
    }, out)
    print(f"[BC] politique sauvegardée : {out}")


if __name__ == "__main__":
    main()
