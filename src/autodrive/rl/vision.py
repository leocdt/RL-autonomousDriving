"""Conduire avec les yeux : PPO où l'agent ne reçoit que ses caméras, sa vitesse, son volant et le GPS.
Option `--scan` : en plus, un lidar et un radar de toit (sim/scan.py), comme sur un robotaxi.

    python -m autodrive.rl.vision --run-name yeux_v1 --max-hours 8

- L'acteur (celui qui conduit) voit deux images de 40 x 80 et ce qu'une voiture sait d'elle-même. Il ne reçoit ni lidar,
  ni état du feu, ni position des piétons ou des voitures, ni sa position dans la voie.
- Le critique (celui qui note, inutile une fois l'entraînement fini) lit l'état exact du simulateur : c'est le critique
  asymétrique de Pinto et al. (2018). Aucune démonstration, aucune copie d'un autre modèle : du RL pur.
- Huit processus simulent chacun leurs voitures et calculent leur part de chaque correction, puis les moyennent.
"""
from __future__ import annotations

import argparse
import csv
import json
import math
import multiprocessing as mp
import os
import signal
import sys
import time
from collections import deque
from dataclasses import asdict, dataclass, field
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn

from ..sim.camera import H, N_CAM, W, Cameras, Scenery
from ..sim.drive_env import DriveConfig, DriveEnv
from ..sim.scan import SCAN, SECTORS, RoofScan
from ..world.pool import MapPool
from .ppo import CURRICULUM, CURRICULUM_PRIORITY, BetaAction, RunningMeanStd, _layer, apply_stage, parse_seeds

f32 = np.float32
HORIZONS = (0.6, 0.9)                 # récompenses à venir : environ 1 s et 4 s
CH = 4                                # par caméra : rouge, vert, bleu, et ce qui a changé depuis la décision précédente
OWN = ("ego", "speed", "preview_xy", "preview_v", "goal")     # ce que la voiture sait sans regarder (compteur, volant, GPS)
MEMORY = 2                            # son propre dernier arrêt : depuis quelle distance, depuis combien de temps


# ------------------------------------------------------------------------------------------- perception
class Eyes:
    """Observation de l'agent à partir d'un `DriveEnv` : images, puis ce que la voiture sait d'elle-même."""

    def __init__(self, env: DriveEnv, scenery: Scenery | None = None, gps_noise: float = 0.0, seed: int = 0, vary: bool = True,
                 night: float = 0.0, fog: float = 0.0, scan: bool = False):
        self.env, self.cam = env, Cameras(env, scenery, vary)
        self.gps_noise, self.rng = gps_noise, np.random.default_rng(seed + 77)
        self.night, self.fog = night, fog
        n = env.n
        self.own_idx = np.concatenate([np.arange(env.obs_slices[k].start, env.obs_slices[k].stop) for k in OWN])
        self.scan = RoofScan(env, self.cam.scene) if scan else None      # placé en tête de `own`
        self.head = SCAN if scan else 0
        self.own_dim = self.head + len(self.own_idx) + MEMORY
        self.pxy = self.head + sum(env.obs_slices[k].stop - env.obs_slices[k].start for k in OWN[:2])
        self.n_prev = len(env.cfg.preview_dists)
        self.prev = np.zeros((n, N_CAM, H, W), np.int16)
        self.since, self.still = np.full(n, 1e3, f32), np.zeros(n, f32)
        self.gps = np.zeros((n, 2), f32)
        self.rgb = np.empty((n, N_CAM, H, W, 3), np.uint8)

    def reset(self, e: np.ndarray):
        self.since[e], self.still[e] = 1e3, 0.0
        self.gps[e] = self.rng.normal(0, self.gps_noise, (len(e), 2)) if self.gps_noise > 0 else 0.0
        if self.night > 0 or self.fog > 0:
            self.cam.weather(e, self.rng, self.night, self.fog)

    def look(self, obs: np.ndarray, img: np.ndarray, own: np.ndarray, fresh: np.ndarray | None = None):
        """Remplit img (n, 2, H, W, 4) et own (n, own_dim). fresh : envs qui commencent un épisode."""
        env = self.env
        if fresh is not None and len(fresh):
            self.reset(fresh)
        self.cam(out=self.rgb)
        grey = (self.rgb[..., 0].astype(np.int16) * 3 + self.rgb[..., 1].astype(np.int16) * 6 + self.rgb[..., 2]) // 10
        if fresh is not None:
            self.prev[fresh] = grey[fresh]
        img[..., :3] = self.rgb
        img[..., 3] = np.clip(128 + grey - self.prev, 0, 255)
        self.prev = grey
        dt = env.cfg.dt * max(1, int(env.cfg.action_repeat))
        stopped = env.v < 0.5
        self.since = np.where(stopped, 0.0, self.since + env.v * dt).astype(f32)
        self.still = np.where(stopped, self.still + dt, 0.0).astype(f32)
        own[:, self.head:-MEMORY] = obs[:, self.own_idx]
        if self.scan is not None:
            own[:, :self.head] = self.scan(self.cam.fog)
        own[:, -2], own[:, -1] = np.exp(-self.since / 6.0), np.minimum(self.still / 5.0, 1.0)
        if self.gps_noise > 0:                         # le GPS est décalé : la position dans la voie se lit sur la route
            self.gps += self.rng.normal(0, 0.05 * self.gps_noise, self.gps.shape).astype(f32) - 0.00125 * self.gps
            c, s = np.cos(env.yaw), np.sin(env.yaw)
            a, k = self.pxy, self.n_prev
            own[:, a:a + k] += ((c * self.gps[:, 0] + s * self.gps[:, 1]) / 50.0)[:, None]
            own[:, a + k:a + 2 * k] += ((-s * self.gps[:, 0] + c * self.gps[:, 1]) / 50.0)[:, None]


# ------------------------------------------------------------------------------------------- réseaux
class Eye(nn.Module):
    """Une caméra : trois convolutions puis une couche dense.

    La deuxième convolution travaille à mi-résolution, sans réduire l'image : un piéton à 10 m ne fait que quelques
    pixels, et une première version qui réduisait à chaque étage les perdait. « Y en a-t-il un quelque part ? » (maximum
    de chaque filtre) complète « où ? » (carte aplatie).
    """

    def __init__(self, ch, out):
        super().__init__()
        a, b, c = ch
        self.look = nn.Sequential(nn.Conv2d(CH, a, 3, 2, 1), nn.ReLU(), nn.Conv2d(a, b, 3, 1, 1), nn.ReLU(), nn.MaxPool2d(2),
                                  nn.Conv2d(b, c, 3, 1, 1), nn.ReLU())
        self.pool, self.out = nn.MaxPool2d(2), nn.Linear(c * (H // 8) * (W // 8) + c, out)
        for m in (*self.look, self.out):
            if isinstance(m, (nn.Conv2d, nn.Linear)):
                nn.init.orthogonal_(m.weight, math.sqrt(2))
                nn.init.zeros_(m.bias)

    def forward(self, x):
        z = self.look(x)
        return self.out(torch.cat([self.pool(z).flatten(1), z.amax((2, 3))], 1))


class VisionActor(nn.Module):
    """Images et état propre -> loi de l'action (volant, vitesse visée), plus sa propre estimation de la valeur."""

    def __init__(self, own_dim: int, act_dim: int = 2, ch=(16, 24, 32), feat: int = 128, hidden: int = 256, scan: bool = False):
        super().__init__()
        self.n_scan, ring = SCAN if scan else 0, 96 if scan else 0
        own_dim -= self.n_scan
        if scan:                                      # tour de lidar : convolutions sur un anneau (la dernière direction touche la première)
            self.ring = nn.Sequential(nn.Conv1d(3, 24, 5, 2, 2, padding_mode="circular"), nn.ReLU(),
                                      nn.Conv1d(24, 32, 3, 1, 1, padding_mode="circular"), nn.ReLU(), nn.Conv1d(32, 16, 1), nn.ReLU())
            self.around = nn.Sequential(_layer(16 * ((SECTORS + 1) // 2), ring), nn.Tanh())
        self.eyes = nn.ModuleList([Eye(ch, feat) for _ in range(N_CAM)])
        self.norm = nn.LayerNorm(feat * N_CAM)
        self.own = nn.Sequential(_layer(own_dim, 64), nn.Tanh())
        self.trunk = nn.Sequential(_layer(feat * N_CAM + 64 + ring, hidden), nn.Tanh(), _layer(hidden, hidden), nn.Tanh())
        self.out = _layer(hidden, 2 * act_dim, 0.01)
        self.guess = _layer(hidden, 1, 1.0)
        # tâches annexes, entraînement seulement : prédire ses propres récompenses des prochaines secondes, et celle qui suit
        # l'action choisie. Un piéton engagé ou un feu rouge change la récompense tout de suite : les yeux l'apprennent plus vite.
        self.soon = _layer(hidden, len(HORIZONS), 1.0)
        self.next = nn.Sequential(_layer(hidden + act_dim, 64), nn.Tanh(), _layer(64, 1, 1.0))
        self.to(memory_format=torch.channels_last)

    def features(self, img, own):
        """img (n, 2, H, W, 4) uint8."""
        z = [eye(img[:, k].permute(0, 3, 1, 2).to(torch.float32, memory_format=torch.channels_last).sub_(110.0).div_(70.0))
             for k, eye in enumerate(self.eyes)]
        parts = [torch.tanh(self.norm(torch.cat(z, 1))), self.own(own[:, self.n_scan:])]
        if self.n_scan:
            parts.append(self.around(self.ring(own[:, :self.n_scan].reshape(-1, 3, SECTORS)).flatten(1)))
        return self.trunk(torch.cat(parts, 1))

    def head(self, h):
        a, b = self.out(h).chunk(2, -1)
        return BetaAction(nn.functional.softplus(a) + 1.0, nn.functional.softplus(b) + 1.0)

    def forward(self, img, own):
        h = self.features(img, own)
        return self.head(h), self.guess(h).squeeze(-1)


class Critic(nn.Module):
    def __init__(self, dim: int, hidden: int = 256):
        super().__init__()
        self.net = nn.Sequential(_layer(dim, hidden), nn.Tanh(), _layer(hidden, hidden), nn.Tanh(), _layer(hidden, 1, 1.0))

    def forward(self, x):
        return self.net(x).squeeze(-1)


class VisionAgent:
    """Politique caméra chargée depuis un checkpoint. `watch(env)` la branche sur une simulation ; elle s'appelle ensuite
    comme un `Agent` (l'observation exacte reçue ne sert qu'à lire compteur, volant et GPS)."""

    def __init__(self, model: VisionActor, ck: dict):
        self.model, self.ck = model.eval(), ck
        self.draws = bool(ck.get("draws", False))
        self.eyes = None

    @classmethod
    def load(cls, path):
        ck = torch.load(path, map_location="cpu", weights_only=False)
        cfg = ck["cfg"]
        model = VisionActor(ck["own_dim"], ck["act_dim"], tuple(cfg["channels"]), cfg["feat"], cfg["hidden"], cfg.get("scan", False))
        model.load_state_dict(ck["model"], strict=False)            # les tâches annexes ne servent pas à conduire
        return cls(model, ck), ck

    def watch(self, env: DriveEnv, scenery: Scenery | None = None, seed: int = 0, gps_noise: float | None = None,
              night: float = 0.0, fog: float = 0.0):
        noise = self.ck.get("gps_noise", 0.0) if gps_noise is None else gps_noise
        self.eyes = Eyes(env, scenery, noise, seed, night=night, fog=fog, scan=self.ck["cfg"].get("scan", False))
        self.img = np.empty((env.n, N_CAM, H, W, CH), np.uint8)
        self.own = np.empty((env.n, self.eyes.own_dim), f32)
        self.last_t = np.full(env.n, 1 << 30)
        torch.manual_seed(seed)
        return self

    @torch.inference_mode()
    def decide(self, img: np.ndarray, own: np.ndarray) -> np.ndarray:
        """Décisions (n, 2). PPO apprend une loi, pas une valeur : si `draws`, la vitesse visée y est tirée au
        hasard, comme à l'entraînement. Avec la moyenne seule, une voiture arrêtée au stop revoit la
        même image, reprend la même décision et ne repart jamais."""
        law = self.model(torch.from_numpy(img), torch.from_numpy(own))[0]
        a = law.mean.clamp(-1, 1).numpy().copy()
        if self.draws:
            a[:, 1] = law.sample()[:, 1].clamp(-1, 1).numpy()
        return a

    @torch.inference_mode()
    def __call__(self, obs: np.ndarray) -> np.ndarray:
        t = self.eyes.env.t
        fresh = np.nonzero(t <= self.last_t)[0]            # le chronomètre est revenu en arrière : nouvel épisode
        fresh = fresh[(t[fresh] < self.last_t[fresh])]
        self.last_t = t.copy()
        self.eyes.look(obs, self.img, self.own, fresh)
        return self.decide(self.img, self.own)


# ------------------------------------------------------------------------------------------- apprentissage
@dataclass
class VisionConfig:
    run_name: str = "yeux"
    max_hours: float = 8.0              # le pas d'apprentissage décroît sur cette durée
    max_steps: int = 0                  # 0 : pas de limite
    num_envs: int = 512
    workers: int = 8
    n_steps: int = 64
    epochs: int = 2
    critic_epochs: int = 4
    minibatch_size: int = 2048
    lr: float = 3e-4
    lr_end: float = 0.1                 # part du pas d'apprentissage à la fin
    gamma: float = 0.99
    gae_lambda: float = 0.95
    clip: float = 0.2
    ent_coef: float = 0.005
    guess_coef: float = 1.0             # l'acteur prédit aussi la note du critique : ses yeux apprennent ce qui compte
                                        # (0,25 sur les retours bruts, trop bruités : bloqué à 70 % devant les piétons)
    soon_coef: float = 0.15             # poids des tâches annexes (récompenses à venir)
    max_grad_norm: float = 0.5
    channels: tuple = (16, 24, 32)
    feat: int = 128
    hidden: int = 256
    gps_noise: float = 0.0              # erreur du GPS (m, écart-type)
    night: float = 0.0                  # part d'épisodes de nuit
    fog: float = 0.0                    # part d'épisodes dans le brouillard
    train_seeds: str = "0:96"
    seed: int = 1
    save_every: int = 20
    runs_dir: str = "runs"
    init_from: str = ""                 # reprendre les poids d'un autre entraînement caméra
    curriculum_start: int = 1
    rehearsal: float = 0.0              # au dernier palier : part de départs devant un passage occupé, un feu ou un stop
    scan: bool = False                  # ajouter le lidar et le radar de toit
    fresh_mind: bool = False            # avec init_from : garder les yeux, repartir d'une décision neuve (elle explore à nouveau)
    critic_warmup: int = 0              # tours où seul le critique apprend (utile quand on change de situations)
    env: dict = field(default_factory=dict)


# mêmes réglages de conduite que v10 et v14 (voir README, « Reproduire »)
BASE_ENV = dict(action_mode="speed", stop_zone=0.4, action_repeat=4, speed_gain=3.0, zone_approach=True, obs_fine_dist=True,
                yellow_rule=True, max_off_route=4.0)


def _shared(shape, dtype=np.float32):
    raw = mp.RawArray("b", int(np.prod(shape)) * np.dtype(dtype).itemsize)
    return np.frombuffer(raw, dtype).reshape(shape)


class Team:
    """Ce que partagent les processus : gradients, statistiques, ordres du premier d'entre eux."""

    def __init__(self, ranks: int, n_params: int):
        self.ranks = ranks
        self.grads = _shared((ranks, n_params))
        self.stats = _shared((ranks, 8), np.float64)
        self.order = _shared((4,), np.float64)              # palier, pas d'apprentissage, arrêt demandé
        self.gate = mp.get_context("fork").Barrier(ranks)

    def mean(self, rank: int, values) -> np.ndarray:
        """Moyenne d'un petit vecteur sur tous les processus."""
        k = len(values)
        self.stats[rank, :k] = values
        self.gate.wait()
        out = self.stats[:, :k].mean(0).copy()
        self.gate.wait()
        return out

    def step(self, rank: int, params, opt, clip: float) -> None:
        """Moyenne des gradients, puis le même pas d'optimisation partout : les copies du réseau restent identiques."""
        flat = torch.cat([p.grad.flatten() for p in params])
        n = len(flat)
        self.grads[rank, :n] = flat.numpy()
        self.gate.wait()
        g = torch.from_numpy(self.grads[:, :n].mean(0))
        self.gate.wait()
        g *= min(1.0, clip / (float(g.norm()) + 1e-6))
        i = 0
        for p in params:
            p.grad.copy_(g[i:i + p.numel()].view_as(p.grad))
            i += p.numel()
        opt.step()


def _models(cfg, own_dim, full_dim):
    torch.manual_seed(cfg.seed)
    return VisionActor(own_dim, 2, tuple(cfg.channels), cfg.feat, cfg.hidden, cfg.scan), Critic(full_dim)


def train(cfg: VisionConfig):
    run = Path(cfg.runs_dir) / cfg.run_name
    run.mkdir(parents=True, exist_ok=True)
    env_kw = {**BASE_ENV, **cfg.env}
    pool = MapPool.build(parse_seeds(cfg.train_seeds), routes_per_map=16, verbose=False, priorities=bool(env_kw.get("cross", False)))
    scenery = Scenery(pool)
    probe = DriveEnv(pool, DriveConfig(num_envs=1, **env_kw), seed=0)
    own_dim, full_dim = Eyes(probe, scenery, scan=cfg.scan).own_dim, probe.obs_dim + MEMORY
    torch.set_num_threads(1)
    n_par = max(sum(p.numel() for p in m.parameters()) for m in _models(cfg, own_dim, full_dim))
    print(f"[yeux] acteur : {n_par / 1e3:.0f} k paramètres, {own_dim} valeurs propres ; critique : {full_dim} valeurs exactes", flush=True)
    (run / "config.json").write_text(json.dumps({"vision": asdict(cfg), "env": asdict(probe.cfg)}, indent=2))
    team, ctx = Team(cfg.workers, n_par), mp.get_context("fork")
    pipes, procs = [], []
    for k in range(1, cfg.workers):                          # avant tout calcul torch dans ce processus
        a, b = ctx.Pipe()
        p = ctx.Process(target=_rank, args=(k, cfg, run, pool, scenery, env_kw, own_dim, full_dim, team, b), daemon=True)
        p.start()
        pipes.append(a)
        procs.append(p)
    _rank(0, cfg, run, pool, scenery, env_kw, own_dim, full_dim, team, pipes)
    for p in procs:
        p.join(10)


def _rank(rank, cfg, run, pool, scenery, env_kw, own_dim, full_dim, team, link):
    """Un processus : simule ses voitures, regarde leurs images, et calcule sa part de chaque correction."""
    torch.set_num_threads(1)
    chief = rank == 0
    asked = {"stop": False}
    if chief:
        for sig in (signal.SIGTERM, signal.SIGINT):
            signal.signal(sig, lambda *_: asked.update(stop=True))
    else:
        signal.signal(signal.SIGINT, signal.SIG_IGN)
    N, T = cfg.num_envs // cfg.workers, cfg.n_steps
    env = DriveEnv(pool, DriveConfig(num_envs=N, **env_kw), seed=cfg.seed * 1000 + rank)
    eyes = Eyes(env, scenery, cfg.gps_noise, cfg.seed * 1000 + rank, night=cfg.night, fog=cfg.fog, scan=cfg.scan)
    plan = CURRICULUM_PRIORITY if env.cfg.cross else CURRICULUM
    actor, critic = _models(cfg, own_dim, full_dim)
    opt = torch.optim.Adam(actor.parameters(), lr=cfg.lr, eps=1e-5, fused=True)
    opt_c = torch.optim.Adam(critic.parameters(), lr=cfg.lr, eps=1e-5, fused=True)
    ret_rms, stage, step0, scale = RunningMeanStd(()), cfg.curriculum_start, 0, 1.0
    if cfg.init_from:
        ck = torch.load(cfg.init_from, map_location="cpu", weights_only=False)
        weights, mine = ck["model"], actor.state_dict()
        if cfg.fresh_mind:
            weights = {k: v for k, v in weights.items() if k.startswith(("eyes.", "norm.", "own.", "ring.", "around."))}
        weights = {k: v for k, v in weights.items() if k in mine and v.shape == mine[k].shape}
        missing = actor.load_state_dict(weights, strict=False).missing_keys
        if not missing:
            opt.load_state_dict(ck["optimizer"])
        elif chief:
            print(f"[yeux] parties neuves de l'acteur : {missing}", flush=True)
        if not cfg.fresh_mind and ck.get("critic") and ck["critic"]["net.0.weight"].shape[1] == full_dim:
            critic.load_state_dict(ck["critic"]), opt_c.load_state_dict(ck["optimizer_c"])
        elif chief:
            print("[yeux] l'état exact a changé de forme : critique neuf", flush=True)
        if not cfg.fresh_mind:
            ret_rms.load(ck["ret_rms"])
            scale = ck.get("ret_scale", 1.0)
            stage, step0 = max(stage, ck["stage"]), ck["global_step"]
        if chief:
            print(f"[yeux] reprise des poids de {cfg.init_from} (palier {stage}, {step0 / 1e6:.1f} M)", flush=True)
    torch.manual_seed(cfg.seed * 7919 + rank)
    apply_stage(env, stage, True, cfg.rehearsal, plan)
    B, mb = N * T, max(1, cfg.minibatch_size // cfg.workers)
    img, own = np.empty((N, N_CAM, H, W, CH), np.uint8), np.empty((N, own_dim), f32)
    full = np.empty((N, full_dim), f32)
    b_img = torch.zeros((T, N, N_CAM, H, W, CH), dtype=torch.uint8)
    b_own, b_full, b_act = torch.zeros((T, N, own_dim)), torch.zeros((T, N, full_dim)), torch.zeros((T, N, 2))
    b_logp, b_rew, b_done = torch.zeros((T, N)), torch.zeros((T, N)), torch.zeros((T, N))
    part = torch.empty((mb, N_CAM, H, W, CH), dtype=torch.uint8)
    t_img, t_own, t_full = torch.from_numpy(img), torch.from_numpy(own), torch.from_numpy(full)
    ret_acc = np.zeros(N)

    def store(obs, fresh):
        eyes.look(obs, img, own, fresh)
        full[:, :env.obs_dim], full[:, env.obs_dim:] = obs, own[:, -MEMORY:]

    store(env.reset(), np.arange(N))
    hist, best, step, it, total = deque(maxlen=10), -np.inf, step0, 0, cfg.workers * B
    a_par, c_par = list(actor.parameters()), list(critic.parameters())
    t_start = time.time()
    hours = lambda: (time.time() - t_start) / 3600  # noqa: E731

    def save(name):
        torch.save({"kind": "vision", "model": actor.state_dict(), "critic": critic.state_dict(), "optimizer": opt.state_dict(),
                    "optimizer_c": opt_c.state_dict(), "ret_rms": ret_rms.state(), "ret_scale": scale, "global_step": step,
                    "stage": stage, "hours": hours(), "cfg": asdict(cfg), "env_cfg": asdict(env.cfg),
                    "gps_noise": cfg.gps_noise, "own_dim": own_dim, "act_dim": 2}, run / (name + ".tmp"))
        (run / (name + ".tmp")).rename(run / name)

    if chief:
        names = ["iter", "step", "hours", "sps", "episodes", "return", "speed_kmh", *[f"r_{r}" for r in env.reasons[1:]],
                 "pg", "v", "guess", "soon", "ent", "kl", "clipfrac", "stage"]
        log = open(run / "log.csv", "a", newline="")
        table = csv.DictWriter(log, fieldnames=names)
        if log.tell() == 0:
            table.writeheader()

    while True:
        if chief:
            over = asked["stop"] or hours() >= cfg.max_hours or (cfg.max_steps and step - step0 >= cfg.max_steps)
            team.order[:3] = stage, cfg.lr * (1 - min(hours() / cfg.max_hours, 1.0) * (1 - cfg.lr_end)), over
        team.gate.wait()
        if team.order[2]:
            break
        if int(team.order[0]) != stage:                               # le chef a changé de palier
            stage = int(team.order[0])
            apply_stage(env, stage, True, cfg.rehearsal, plan)
        for o in (opt, opt_c):
            for g in o.param_groups:
                g["lr"] = float(team.order[1])
        it, t_it = it + 1, time.time()
        ep = {"return": [], "reason": [], "mean_speed": []}
        with torch.inference_mode():                                  # ---- conduire
            for t in range(T):
                b_img[t], b_own[t], b_full[t] = t_img, t_own, t_full
                d, _ = actor(t_img, t_own)
                a = d.sample()
                b_act[t], b_logp[t] = a, d.log_prob(a).sum(-1)
                obs, r, term, trunc, info = env.step(a.numpy())
                done, r = term | trunc, r.astype(np.float64)
                ret_acc = ret_acc * cfg.gamma + r
                ret_rms.update(ret_acc)
                r = r / scale
                ret_acc[done] = 0.0
                idx = info.get("done_idx", np.zeros(0, np.int64))
                if len(idx):
                    for q in ep:
                        ep[q] += info[f"ep_{q}"].tolist()
                    cut = trunc[idx]
                    if cut.any():                                     # épisode coupé par le temps : la suite est estimée
                        last = np.concatenate([info["final_obs"], own[idx, -MEMORY:]], 1)[cut]
                        r[idx[cut]] += cfg.gamma * critic(torch.from_numpy(last)).numpy()
                b_rew[t], b_done[t] = torch.from_numpy(r.astype(f32)), torch.from_numpy(done.astype(f32))
                store(obs, idx)
            b_val = critic(b_full.view(B, -1)).view(T, N)
            adv, gae, nxt = torch.zeros((T, N)), torch.zeros(N), critic(t_full)
            for t in reversed(range(T)):
                live = 1.0 - b_done[t]
                delta = b_rew[t] + cfg.gamma * (nxt if t == T - 1 else b_val[t + 1]) * live - b_val[t]
                gae = delta + cfg.gamma * cfg.gae_lambda * live * gae
                adv[t] = gae
            ret = (adv + b_val).view(-1).clone()
            soon, acc = torch.zeros((T, N, len(HORIZONS) + 1)), torch.zeros((N, len(HORIZONS)))
            decay = torch.tensor(HORIZONS)
            for t in reversed(range(T)):
                acc = b_rew[t][:, None] + decay * acc * (1.0 - b_done[t])[:, None]
                soon[t, :, :-1], soon[t, :, -1] = acc, b_rew[t]
            soon = soon.view(B, -1).clone()
        q1 = team.mean(rank, soon.mean(0).tolist())
        q2 = team.mean(rank, soon.pow(2).mean(0).tolist())
        soon = (soon - torch.tensor(q1, dtype=torch.float32)) / torch.tensor(np.sqrt(np.maximum(q2 - q1 ** 2, 1e-8)), dtype=torch.float32)
        m1, m2, var = team.mean(rank, [float(adv.mean()), float(adv.pow(2).mean()), float(ret_rms.var)])
        f_adv = ((adv.flatten() - m1) / (math.sqrt(max(m2 - m1 * m1, 0.0)) + 1e-8)).clone()
        t_col = time.time() - t_it
        f_img, f_own, f_full = b_img.flatten(0, 1), b_own.flatten(0, 1), b_full.flatten(0, 1)
        f_act, f_logp = b_act.flatten(0, 1), b_logp.flatten()
        st = {k: [] for k in ("pg", "v", "guess", "soon", "ent", "kl", "clipfrac")}
        for _ in range(cfg.critic_epochs):                            # ---- noter
            for idx in torch.randperm(B).split(2 * mb):
                v_loss = 0.5 * (critic(f_full[idx]) - ret[idx]).pow(2).mean()
                opt_c.zero_grad(set_to_none=True)
                v_loss.backward()
                team.step(rank, c_par, opt_c, cfg.max_grad_norm)
                st["v"].append(v_loss.item())
        with torch.inference_mode():
            note = critic(f_full)
        note = note.clone()
        for _ in range(cfg.epochs if it > cfg.critic_warmup else 0):  # ---- s'améliorer
            for idx in torch.randperm(B).split(mb):
                if len(idx) < mb:
                    break
                h = actor.features(torch.index_select(f_img, 0, idx, out=part), f_own[idx])
                d, guess = actor.head(h), actor.guess(h).squeeze(-1)
                ahead = torch.cat([actor.soon(h), actor.next(torch.cat([h, f_act[idx]], 1))], 1)
                s_loss = nn.functional.smooth_l1_loss(ahead, soon[idx])
                lr_ = d.log_prob(f_act[idx]).sum(-1) - f_logp[idx]
                ratio, m = lr_.exp(), f_adv[idx]
                pg = -torch.min(ratio * m, ratio.clamp(1 - cfg.clip, 1 + cfg.clip) * m).mean()
                g_loss, ent = 0.5 * (guess - note[idx]).pow(2).mean(), d.entropy().sum(-1).mean()
                opt.zero_grad(set_to_none=True)
                (pg + cfg.guess_coef * g_loss + cfg.soon_coef * s_loss - cfg.ent_coef * ent).backward()
                team.step(rank, a_par, opt, cfg.max_grad_norm)
                with torch.no_grad():
                    for k, v in (("pg", pg), ("guess", g_loss), ("soon", s_loss), ("ent", ent), ("kl", (ratio - 1 - lr_).mean()),
                                 ("clipfrac", ((ratio - 1).abs() > cfg.clip).float().mean())):
                        st[k].append(v.item())
        scale = math.sqrt(var + 1e-8)                                 # même échelle de récompense partout, dès le tour suivant
        step += total
        if not chief:
            link.send((ep, {k: float(np.mean(v or [0.0])) for k, v in st.items()}))
            continue
        both = [(ep, {k: float(np.mean(v or [0.0])) for k, v in st.items()})] + [q.recv() for q in link]
        ep = {k: sum((q[0][k] for q in both), []) for k in ep}
        n_ep, why = len(ep["return"]), np.array(ep["reason"], int)
        row = {"iter": it, "step": step, "hours": round(hours(), 4), "sps": int(total / (time.time() - t_it)), "episodes": n_ep,
               "return": np.mean(ep["return"]) if n_ep else math.nan,
               "speed_kmh": np.mean(ep["mean_speed"]) * 3.6 if n_ep else math.nan,
               **{f"r_{r}": float((why == k).mean()) if n_ep else math.nan for k, r in enumerate(env.reasons) if k},
               **{k: float(np.mean([q[1][k] for q in both])) for k in st}, "stage": stage}
        table.writerow(row)
        log.flush()
        fails = sorted(((row[f"r_{r}"], r) for r in env.reasons[2:]), reverse=True)[:3] if n_ep else []
        print(f"it {it:4d} | {step / 1e6:6.2f} M | {row['sps']:5d}/s (conduite {t_col:4.1f} s) | palier {stage} | ép {n_ep:4d} | "
              f"réussite {row['r_goal']:4.0%} | " + " ".join(f"{r} {v:.0%}" for v, r in fails)
              + f" | kl {row['kl']:.3f} v {row['v']:.3f} yeux {row['guess']:.3f} suite {row['soon']:.3f}", flush=True)
        if n_ep:
            hist.append(row["r_goal"])
        score = float(np.mean(hist)) if len(hist) == hist.maxlen else -np.inf
        if stage < len(plan) - 1:
            if score >= plan[stage][1]:
                save(f"palier_{stage}.pt")
                stage += 1
                apply_stage(env, stage, True, cfg.rehearsal, plan)
                hist.clear()
                print(f"[yeux] palier {stage} : {plan[stage][0]}", flush=True)
        elif score > best:
            best = score
            save("best.pt")
        if it % cfg.save_every == 0:
            save("latest.pt")
    if chief:
        save("latest.pt")
        log.close()
        print(f"[yeux] fini : {step / 1e6:.1f} M décisions, {hours():.2f} h", flush=True)


def main(argv=None):
    if os.environ.get("MALLOC_MMAP_THRESHOLD_") is None:      # garder la mémoire des images : + 60 % de vitesse
        os.environ.update(MALLOC_TOP_PAD_="268435456", MALLOC_MMAP_THRESHOLD_="4000000000", MALLOC_TRIM_THRESHOLD_="4000000000",
                          OMP_NUM_THREADS="1")
        os.execv(sys.executable, [sys.executable, "-m", "autodrive.rl.vision", *(sys.argv[1:] if argv is None else argv)])
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    for k, v in asdict(VisionConfig()).items():
        if k == "env":
            ap.add_argument("--env", action="append", default=[], metavar="CLE=VALEUR")
        elif isinstance(v, bool):
            ap.add_argument("--" + k.replace("_", "-"), action="store_true", default=v)
        elif k == "channels":
            ap.add_argument("--channels", type=lambda s: tuple(map(int, s.split(","))), default=v)
        else:
            ap.add_argument("--" + k.replace("_", "-"), type=type(v), default=v)
    a = vars(ap.parse_args(argv))
    env = {}
    for item in a.pop("env"):
        k, v = item.split("=", 1)
        env[k] = json.loads(v)
    train(VisionConfig(env=env, **a))


if __name__ == "__main__":
    main()
