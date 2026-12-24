"""PPO (Proximal Policy Optimization) pour actions continues, sur environnement vectorisé.

Implémentation compacte inspirée de CleanRL, avec :
- normalisation des observations et des récompenses (statistiques glissantes) ;
- GAE (Generalized Advantage Estimation) ;
- bootstrap de la valeur sur les épisodes tronqués (timeout) ;
- sauvegarde/reprise des checkpoints (entraînements de nuit interrompables) ;
- journal CSV par itération.
"""
from __future__ import annotations

import csv
import json
import math
import time
from collections import deque
from dataclasses import asdict, dataclass, field
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn

from ..sim.drive_env import REASONS, DriveConfig, DriveEnv
from ..world.pool import MapPool


# ----------------------------------------------------------------------------------------------
class RunningMeanStd:
    def __init__(self, shape=()):
        self.mean = np.zeros(shape, np.float64)
        self.var = np.ones(shape, np.float64)
        self.count = 1e-4

    def update(self, x: np.ndarray):
        b_mean, b_var, b_count = x.mean(0), x.var(0), x.shape[0]
        delta = b_mean - self.mean
        tot = self.count + b_count
        self.mean = self.mean + delta * b_count / tot
        m2 = self.var * self.count + b_var * b_count + delta ** 2 * self.count * b_count / tot
        self.var = m2 / tot
        self.count = tot

    def state(self):
        return {"mean": self.mean, "var": self.var, "count": self.count}

    def load(self, d):
        self.mean, self.var, self.count = d["mean"], d["var"], d["count"]


def normalize_obs(obs: np.ndarray, rms: RunningMeanStd | None) -> np.ndarray:
    if rms is None:
        return obs
    return np.clip((obs - rms.mean) / np.sqrt(rms.var + 1e-8), -10, 10).astype(np.float32)


# ----------------------------------------------------------------------------------------------
def _layer(i, o, gain=math.sqrt(2)):
    lin = nn.Linear(i, o)
    nn.init.orthogonal_(lin.weight, gain)
    nn.init.zeros_(lin.bias)
    return lin


class BetaAction:
    """Loi Beta ramenée sur [-1, 1] : bornée (pas d'écrêtage) et capable de concentrer sa masse en -1."""

    def __init__(self, alpha, beta):
        self.base = torch.distributions.Beta(alpha, beta)

    def sample(self):
        return self.base.sample() * 2 - 1

    def log_prob(self, a):
        return self.base.log_prob(((a + 1) / 2).clamp(1e-5, 1 - 1e-5))

    def entropy(self):
        return self.base.entropy()

    @property
    def mean(self):
        return self.base.mean * 2 - 1


class ActorCritic(nn.Module):
    """dist : "gaussian" (écart-type global, ou dépendant de l'état si state_std) ou "beta"."""

    def __init__(self, obs_dim: int, act_dim: int, hidden: int = 256, init_logstd: float = -0.5,
                 dist: str = "gaussian", state_std: bool = False):
        super().__init__()
        self.dist_type, self.state_std = dist, state_std
        out = act_dim * (2 if (dist == "beta" or state_std) else 1)
        self.actor = nn.Sequential(_layer(obs_dim, hidden), nn.Tanh(), _layer(hidden, hidden), nn.Tanh(),
                                   _layer(hidden, out, 0.01))
        self.critic = nn.Sequential(_layer(obs_dim, hidden), nn.Tanh(), _layer(hidden, hidden), nn.Tanh(),
                                    _layer(hidden, 1, 1.0))
        self.logstd = nn.Parameter(torch.full((act_dim,), init_logstd))

    def value(self, obs):
        return self.critic(obs).squeeze(-1)

    def dist(self, obs):
        return self.head(self.actor(obs))

    def head(self, out):
        """Loi de l'action à partir de la sortie du dernier étage de l'acteur."""
        if self.dist_type == "beta":
            a, b = out.chunk(2, -1)
            return BetaAction(nn.functional.softplus(a) + 1.0, nn.functional.softplus(b) + 1.0)
        if self.state_std:
            mu, ls = out.chunk(2, -1)
            return torch.distributions.Normal(mu, (ls + self.logstd).clamp(-5.0, 1.0).exp())
        return torch.distributions.Normal(out, self.logstd.exp())

    def action_std(self) -> float:
        return float(self.logstd.detach().exp().mean())


# ----------------------------------------------------------------------------------------------
@dataclass
class PPOConfig:
    run_name: str = "lane_v1"
    env_name: str = "drive"             # "drive" (conduite), "parking" (stationnement) ou "highway" (autoroute)
    total_steps: int = 20_000_000
    max_hours: float = 0.0              # 0 = pas de limite ; sinon arrêt propre après N heures
    num_envs: int = 256
    n_steps: int = 128
    epochs: int = 5
    minibatch_size: int = 4096
    lr: float = 3e-4
    anneal_lr: bool = True
    gamma: float = 0.99
    gae_lambda: float = 0.95
    clip: float = 0.2
    ent_coef: float = 0.0
    vf_coef: float = 0.5
    max_grad_norm: float = 0.5
    hidden: int = 256
    init_logstd: float = -0.5
    dist: str = "gaussian"              # "gaussian" ou "beta"
    state_std: bool = False             # écart-type gaussien dépendant de l'état
    norm_obs: bool = True
    norm_reward: bool = True
    train_seeds: str = "0:96"           # graines des cartes d'entraînement (début:fin)
    routes_per_map: int = 16
    seed: int = 1
    threads: int = 8
    save_every: int = 25                # itérations
    runs_dir: str = "runs"
    resume: str = ""
    curriculum: bool = False            # paliers : routes vides -> feux/stops -> piétons -> trafic
    curriculum_events: bool = True      # paliers avec départs devant les lignes d'arrêt (curriculum inversé)
    curriculum_start: int = 0           # palier de départ (1 = feux dès le début, sans routes vides)
    final_rehearsal: float = 0.0        # au dernier palier : part des épisodes qui démarrent devant un événement
                                        # (révision des situations rares : passages occupés, feux)
    init_from: str = ""                 # initialiser la politique (ex. clonage de l'expert, rl/bc.py)
    critic_warmup: int = 0              # itérations où seul le critique apprend (acteur gelé)
    env: dict = field(default_factory=dict)   # surcharges de DriveConfig


def parse_seeds(spec: str) -> list[int]:
    a, b = spec.split(":")
    return list(range(int(a), int(b)))


# paliers du curriculum : (réglages de l'environnement, taux de réussite pour passer au suivant)
_L = dict(lights=True, stop_signs=False, ped_prob=0.0, traffic_prob=0.0)
_LS = dict(lights=True, stop_signs=True, ped_prob=0.0, traffic_prob=0.0)
CURRICULUM = [
    (dict(lights=False, stop_signs=False, ped_prob=0.0, traffic_prob=0.0, event_start=0.0,
          end_after_event=False), 0.85),
    # feux : épisodes courts qui démarrent devant un feu (souvent rouge) et s'arrêtent après la ligne,
    # d'abord tout près et lentement, puis de plus loin et lancé ; ensuite itinéraires complets
    (dict(**_L, event_start=1.0, end_after_event=True, event_dist=(2.0, 25.0), event_speed=0.3), 0.85),
    (dict(**_L, event_start=1.0, end_after_event=True, event_dist=(2.0, 80.0), event_speed=1.0), 0.85),
    (dict(**_L, event_start=0.3, end_after_event=False, event_dist=(2.0, 80.0), event_speed=1.0), 0.80),
    # stops : même schéma
    (dict(**_LS, event_start=1.0, end_after_event=True, event_dist=(2.0, 60.0), event_speed=1.0), 0.85),
    (dict(**_LS, event_start=0.2, end_after_event=False, event_dist=(2.0, 80.0), event_speed=1.0), 0.75),
    # piétons : épisodes courts devant un passage occupé, puis itinéraires complets
    (dict(lights=True, stop_signs=True, ped_prob=1.0, traffic_prob=0.0, event_start=1.0, event_cw=1.0,
          end_after_event=True, event_dist=(2.0, 60.0), event_speed=1.0), 0.85),
    (dict(lights=True, stop_signs=True, ped_prob=0.5, traffic_prob=0.0, event_start=0.2, event_cw=0.5,
          end_after_event=False, event_dist=(2.0, 80.0), event_speed=1.0), 0.75),
    # trafic
    (dict(lights=True, stop_signs=True, ped_prob=0.5, traffic_prob=0.5, event_start=0.1, event_cw=0.5,
          end_after_event=False), 0.70),
    (dict(lights=True, stop_signs=True, ped_prob=0.5, traffic_prob=0.5, event_start=0.0, event_cw=0.0,
          end_after_event=False), 1.01),
]


# Avec routes prioritaires : stops et « cédez le passage » s'apprennent face aux voitures qui arrivent, juste après les feux
# et avant que la politique ne se fige (un modèle qui sait déjà rouler n'apprend pas à attendre : essai de v15, journal).
_X = dict(cross_none=0.2, cross_flow=(0.06, 0.3))
CURRICULUM_PRIORITY = [
    *CURRICULUM[:4],
    (dict(**_LS, **_X, cross_start=1.0, cross_close=0.6, event_start=0.0, end_after_event=False), 0.85),
    (dict(**_LS, **_X, cross_start=1.0, cross_close=0.2, event_start=0.0, end_after_event=False), 0.90),
    (dict(**_LS, **_X, cross_start=0.4, cross_close=0.2, event_start=0.2, end_after_event=False, event_dist=(2.0, 80.0), event_speed=1.0), 0.80),
    (dict(lights=True, stop_signs=True, ped_prob=1.0, traffic_prob=0.0, event_start=1.0, event_cw=1.0, cross_start=0.25,
          end_after_event=True, event_dist=(2.0, 60.0), event_speed=1.0), 0.85),
    (dict(lights=True, stop_signs=True, ped_prob=0.5, traffic_prob=0.0, event_start=0.2, event_cw=0.5, cross_start=0.3,
          end_after_event=False, event_dist=(2.0, 80.0), event_speed=1.0), 0.75),
    (dict(lights=True, stop_signs=True, ped_prob=0.5, traffic_prob=0.5, event_start=0.1, event_cw=0.5, cross_start=0.3,
          end_after_event=False), 0.75),
    (dict(lights=True, stop_signs=True, ped_prob=0.5, traffic_prob=0.5, event_start=0.0, event_cw=0.0, cross_start=0.3,
          cross_none=0.25, cross_flow=(0.04, 0.3), end_after_event=False), 1.01),
]


def apply_stage(env: DriveEnv, stage: int, events: bool = True, rehearsal: float = 0.0, plan: list = CURRICULUM):
    for k, v in plan[stage][0].items():
        if not events and (k.startswith("event_") or k == "end_after_event"):
            v = {"event_start": 0.0, "end_after_event": False}.get(k, v)
        setattr(env.cfg, k, v)
    if rehearsal > 0 and stage == len(plan) - 1:
        env.cfg.event_start, env.cfg.event_cw = rehearsal, 0.6
        env.cfg.event_dist, env.cfg.event_speed = (2.0, 80.0), 1.0


def widen_inputs(state: dict, old: dict, new: dict, old_dim: int, new_dim: int) -> dict:
    """Adapte un réseau à une observation élargie : les entrées connues gardent leurs poids, les nouvelles
    partent de zéro. Au départ, le réseau agit donc exactement comme avant."""
    cols_old, cols_new = [], []
    for name, (a, b) in old.items():
        c = new[name].start
        cols_old += range(a, b)
        cols_new += range(c, c + b - a)
    out = dict(state)
    for key in ("actor.0.weight", "critic.0.weight"):
        w = torch.zeros((state[key].shape[0], new_dim))
        w[:, cols_new] = state[key][:, cols_old]
        out[key] = w
    assert len(cols_old) == old_dim
    return out


class Agent:
    """Politique chargée depuis un checkpoint, pour l'évaluation et l'affichage."""

    def __init__(self, model: ActorCritic, obs_rms: RunningMeanStd | None):
        self.model = model.eval()
        self.obs_rms = obs_rms

    @torch.inference_mode()
    def __call__(self, obs: np.ndarray, deterministic: bool = True) -> np.ndarray:
        o = torch.from_numpy(normalize_obs(obs, self.obs_rms))
        d = self.model.dist(o)
        a = d.mean if deterministic else d.sample()
        return a.clamp(-1, 1).numpy()

    @classmethod
    def load(cls, path: str | Path):
        ck = torch.load(path, map_location="cpu", weights_only=False)
        cfg = ck["cfg"]
        model = ActorCritic(ck["obs_dim"], ck["act_dim"], cfg["hidden"], cfg["init_logstd"],
                            cfg.get("dist", "gaussian"), cfg.get("state_std", False))
        model.load_state_dict(ck["model"])
        rms = None
        if ck.get("obs_rms") is not None:
            rms = RunningMeanStd()
            rms.load(ck["obs_rms"])
        return cls(model, rms), ck


# ----------------------------------------------------------------------------------------------
def _raise_interrupt(signum, frame):
    raise KeyboardInterrupt


def train(cfg: PPOConfig, pool: MapPool | None = None):
    import signal
    # arrêt propre (sauvegarde) aussi sur SIGTERM, et sur SIGINT même lancé en arrière-plan
    signal.signal(signal.SIGTERM, _raise_interrupt)
    signal.signal(signal.SIGINT, _raise_interrupt)
    torch.set_num_threads(cfg.threads)
    run_dir = Path(cfg.runs_dir) / cfg.run_name
    run_dir.mkdir(parents=True, exist_ok=True)

    if cfg.env_name == "parking":
        from ..sim.parking_env import ParkingConfig, ParkingEnv
        env_cfg = ParkingConfig(num_envs=cfg.num_envs, **cfg.env)
        env = ParkingEnv(env_cfg, seed=cfg.seed)
    elif cfg.env_name == "highway":
        from ..sim.highway import HighwayConfig, HighwayEnv
        env_cfg = HighwayConfig(num_envs=cfg.num_envs, **{k: tuple(v) if isinstance(v, list) else v for k, v in cfg.env.items()})
        env = HighwayEnv(env_cfg, seed=cfg.seed)
    else:
        if pool is None:   # avant toute opération torch (génération multi-processus)
            pool = MapPool.build(parse_seeds(cfg.train_seeds), routes_per_map=cfg.routes_per_map,
                                 priorities=bool(cfg.env.get("cross", False)))
        env_cfg = DriveConfig(num_envs=cfg.num_envs, **cfg.env)
        env = DriveEnv(pool, env_cfg, seed=cfg.seed)
    reasons = env.reasons
    plan = CURRICULUM_PRIORITY if cfg.env_name == "drive" and env.cfg.cross else CURRICULUM
    torch.manual_seed(cfg.seed)
    N, T, D, A = cfg.num_envs, cfg.n_steps, env.obs_dim, env.action_dim

    model = ActorCritic(D, A, cfg.hidden, cfg.init_logstd, cfg.dist, cfg.state_std)
    opt = torch.optim.Adam(model.parameters(), lr=cfg.lr, eps=1e-5)
    obs_rms = RunningMeanStd((D,)) if cfg.norm_obs else None
    ret_rms = RunningMeanStd(()) if cfg.norm_reward else None
    global_step, iteration, best_score, hours_offset, stage = 0, 0, -np.inf, 0.0, cfg.curriculum_start

    if cfg.init_from and not cfg.resume:
        ck = torch.load(cfg.init_from, map_location="cpu", weights_only=False)
        weights = ck["model"]
        if ck["obs_dim"] != D:
            assert obs_rms is None, "élargir l'observation suppose --no-norm-obs"
            weights = widen_inputs(weights, ck["obs_slices"], env.obs_slices, ck["obs_dim"], D)
            print(f"[PPO] observation élargie de {ck['obs_dim']} à {D} valeurs")
        model.load_state_dict(weights)
        if obs_rms is not None and ck.get("obs_rms") is not None:
            obs_rms.load(ck["obs_rms"])
        if ret_rms is not None and ck.get("ret_rms") is not None:
            ret_rms.load(ck["ret_rms"])                  # le critique prédit des retours à cette échelle
        print(f"[PPO] politique initialisée depuis {cfg.init_from}")

    if cfg.resume:
        ck = torch.load(cfg.resume, map_location="cpu", weights_only=False)
        model.load_state_dict(ck["model"])
        opt.load_state_dict(ck["optimizer"])
        if obs_rms is not None:
            obs_rms.load(ck["obs_rms"])
        if ret_rms is not None:
            ret_rms.load(ck["ret_rms"])
        global_step, iteration = ck["global_step"], ck["iteration"]
        best_score = ck.get("best_score", -np.inf)
        hours_offset = ck.get("hours", 0.0)
        stage = ck.get("stage", 0)
        print(f"[PPO] reprise depuis {cfg.resume} (pas {global_step:,})")

    (run_dir / "config.json").write_text(json.dumps({"ppo": asdict(cfg), "env": asdict(env_cfg)}, indent=2))

    def save(name: str):
        torch.save({
            "model": model.state_dict(), "optimizer": opt.state_dict(),
            "obs_rms": obs_rms.state() if obs_rms else None, "ret_rms": ret_rms.state() if ret_rms else None,
            "global_step": global_step, "iteration": iteration, "best_score": best_score,
            "hours": hours_offset + (time.time() - t_start) / 3600, "stage": stage,
            "cfg": asdict(cfg), "env_cfg": asdict(env_cfg), "obs_dim": D, "act_dim": A,
            "obs_slices": {k: (v.start, v.stop) for k, v in env.obs_slices.items()},
        }, run_dir / name)

    log_path = run_dir / "log.csv"
    log_fields = ["iter", "step", "hours", "sps", "episodes", "return", "length", "progress", "speed_kmh",
                  *[f"r_{r}" for r in reasons[1:]], "pg_loss", "v_loss", "entropy", "approx_kl", "clipfrac",
                  "lr", "std", "stage"]
    new_log = not log_path.exists() or not cfg.resume
    log_f = open(log_path, "w" if new_log else "a", newline="")
    log_w = csv.DictWriter(log_f, fieldnames=log_fields)
    if new_log:
        log_w.writeheader()

    buf_obs = torch.zeros((T, N, D))
    buf_act = torch.zeros((T, N, A))
    buf_logp = torch.zeros((T, N))
    buf_rew = torch.zeros((T, N))
    buf_done = torch.zeros((T, N))
    buf_val = torch.zeros((T, N))
    ret_acc = np.zeros(N)
    success_hist: deque = deque(maxlen=10)

    if cfg.curriculum and cfg.env_name in ("parking", "highway"):
        env.cfg.difficulty = min(1.0, 0.1 * stage)
    elif cfg.curriculum:
        apply_stage(env, stage, cfg.curriculum_events, cfg.final_rehearsal, plan)
        print(f"[PPO] curriculum : palier {stage} {plan[stage][0]}")
    raw_obs = env.reset()
    if obs_rms is not None:
        obs_rms.update(raw_obs)
    obs = normalize_obs(raw_obs, obs_rms)
    batch = N * T
    n_iters = cfg.total_steps // batch
    t_start = time.time()

    try:
        while iteration < n_iters:
            if cfg.max_hours and (time.time() - t_start) / 3600 >= cfg.max_hours:
                print(f"[PPO] limite de {cfg.max_hours} h atteinte, arrêt propre.")
                break
            iteration += 1
            t_iter = time.time()
            if cfg.anneal_lr:
                lr = cfg.lr * max(1.0 - (iteration - 1) / n_iters, 0.05)
                for g in opt.param_groups:
                    g["lr"] = lr
            ep = {k: [] for k in ("return", "length", "progress", "speed", "reason")}

            # ---------------- collecte ----------------
            model.eval()
            with torch.no_grad():
                for t in range(T):
                    o = torch.from_numpy(obs)
                    d = model.dist(o)
                    a = d.sample()
                    buf_obs[t], buf_act[t] = o, a
                    buf_logp[t] = d.log_prob(a).sum(-1)
                    buf_val[t] = model.value(o)

                    raw_obs, r, term, trunc, info = env.step(a.numpy())
                    if obs_rms is not None:
                        obs_rms.update(raw_obs)
                    obs = normalize_obs(raw_obs, obs_rms)
                    done = term | trunc

                    r = r.astype(np.float64)
                    if ret_rms is not None:
                        ret_acc = ret_acc * cfg.gamma + r
                        ret_rms.update(ret_acc)
                        r = r / math.sqrt(ret_rms.var + 1e-8)
                        ret_acc[done] = 0.0
                    r = torch.from_numpy(r.astype(np.float32))
                    if trunc.any():   # épisode coupé par le temps : on estime la suite par le critique
                        di = info["done_idx"]
                        sel = trunc[di]
                        fo = torch.from_numpy(normalize_obs(info["final_obs"][sel], obs_rms))
                        r[di[sel]] += cfg.gamma * model.value(fo)
                    buf_rew[t] = r
                    buf_done[t] = torch.from_numpy(done.astype(np.float32))
                    if "done_idx" in info:
                        ep["return"] += info["ep_return"].tolist()
                        ep["length"] += info["ep_length"].tolist()
                        ep["progress"] += info["ep_progress"].tolist()
                        ep["speed"] += info["ep_mean_speed"].tolist()
                        ep["reason"] += info["ep_reason"].tolist()

                # ---------------- GAE ----------------
                next_val = model.value(torch.from_numpy(obs))
                adv = torch.zeros((T, N))
                gae = torch.zeros(N)
                for t in reversed(range(T)):
                    nv = next_val if t == T - 1 else buf_val[t + 1]
                    nonterm = 1.0 - buf_done[t]
                    delta = buf_rew[t] + cfg.gamma * nv * nonterm - buf_val[t]
                    gae = delta + cfg.gamma * cfg.gae_lambda * nonterm * gae
                    adv[t] = gae
                ret = adv + buf_val

            # ---------------- optimisation ----------------
            model.train()
            b_obs, b_act = buf_obs.reshape(batch, D), buf_act.reshape(batch, A)
            b_logp, b_adv, b_ret = buf_logp.reshape(-1), adv.reshape(-1), ret.reshape(-1)
            stats = {"pg": [], "v": [], "ent": [], "kl": [], "cf": []}
            for _ in range(cfg.epochs):
                perm = torch.randperm(batch)
                for i in range(0, batch, cfg.minibatch_size):
                    idx = perm[i:i + cfg.minibatch_size]
                    d = model.dist(b_obs[idx])
                    logp = d.log_prob(b_act[idx]).sum(-1)
                    log_ratio = logp - b_logp[idx]
                    ratio = log_ratio.exp()
                    mb_adv = b_adv[idx]
                    mb_adv = (mb_adv - mb_adv.mean()) / (mb_adv.std() + 1e-8)
                    pg = -torch.min(ratio * mb_adv, ratio.clamp(1 - cfg.clip, 1 + cfg.clip) * mb_adv).mean()
                    v_loss = 0.5 * ((model.value(b_obs[idx]) - b_ret[idx]) ** 2).mean()
                    ent = d.entropy().sum(-1).mean()
                    loss = pg + cfg.vf_coef * v_loss - cfg.ent_coef * ent
                    if iteration <= cfg.critic_warmup:      # acteur gelé : on n'apprend que la valeur
                        loss = cfg.vf_coef * v_loss
                    opt.zero_grad(set_to_none=True)
                    loss.backward()
                    nn.utils.clip_grad_norm_(model.parameters(), cfg.max_grad_norm)
                    opt.step()
                    with torch.no_grad():
                        stats["pg"].append(pg.item())
                        stats["v"].append(v_loss.item())
                        stats["ent"].append(ent.item())
                        stats["kl"].append(((ratio - 1) - log_ratio).mean().item())
                        stats["cf"].append(((ratio - 1).abs() > cfg.clip).float().mean().item())

            global_step += batch
            # ---------------- journal ----------------
            n_ep = len(ep["return"])
            ep_reasons = np.array(ep["reason"]) if n_ep else np.array([], int)
            row = {
                "iter": iteration, "step": global_step,
                "hours": round(hours_offset + (time.time() - t_start) / 3600, 4),
                "sps": int(batch / (time.time() - t_iter)), "episodes": n_ep,
                "return": float(np.mean(ep["return"])) if n_ep else float("nan"),
                "length": float(np.mean(ep["length"])) if n_ep else float("nan"),
                "progress": float(np.mean(ep["progress"])) if n_ep else float("nan"),
                "speed_kmh": float(np.mean(ep["speed"]) * 3.6) if n_ep else float("nan"),
                **{f"r_{name}": float((ep_reasons == k).mean()) if n_ep else float("nan")
                   for k, name in enumerate(reasons) if k > 0},
                "pg_loss": np.mean(stats["pg"]), "v_loss": np.mean(stats["v"]), "entropy": np.mean(stats["ent"]),
                "approx_kl": np.mean(stats["kl"]), "clipfrac": np.mean(stats["cf"]),
                "lr": opt.param_groups[0]["lr"], "std": float(buf_act.std(dim=(0, 1)).mean()), "stage": stage,
            }
            log_w.writerow(row)
            log_f.flush()
            succ_key = f"r_{reasons[1]}"
            if n_ep:
                success_hist.append(row[succ_key])
            fails = sorted(((row[f"r_{r}"], r) for r in reasons[2:] if n_ep), reverse=True)[:3]
            print(f"it {iteration:4d} | {global_step/1e6:7.2f}M pas | {row['sps']:6d} pas/s | "
                  f"ép {n_ep:4d} | R {row['return']:7.2f} | {reasons[1]} {row[succ_key]:.0%} | "
                  + " ".join(f"{r} {v:.0%}" for v, r in fails) + f" | std {row['std']:.2f}", flush=True)

            score = float(np.mean(success_hist)) if len(success_hist) == success_hist.maxlen else -np.inf
            if cfg.curriculum and cfg.env_name in ("parking", "highway"):
                if score >= 0.8 and env.cfg.difficulty < 1.0:     # difficulté : +0,1 par palier
                    stage += 1
                    env.cfg.difficulty = min(1.0, 0.1 * stage)
                    success_hist.clear()
                    print(f"[PPO] curriculum : difficulté {env.cfg.difficulty:.1f}", flush=True)
                if env.cfg.difficulty < 1.0:
                    score = -np.inf
            elif cfg.curriculum and stage < len(plan) - 1:
                if score >= plan[stage][1]:
                    stage += 1
                    apply_stage(env, stage, cfg.curriculum_events, cfg.final_rehearsal, plan)
                    success_hist.clear()
                    print(f"[PPO] curriculum : palier {stage} {plan[stage][0]}", flush=True)
                score = -np.inf          # le « meilleur » modèle n'a de sens qu'au dernier palier
            if score > best_score:
                best_score = score
                save("best.pt")
            if iteration % cfg.save_every == 0:
                save("latest.pt")
    except KeyboardInterrupt:
        print("\n[PPO] interrompu : sauvegarde...")
    finally:
        save("latest.pt")
        log_f.close()
    print(f"[PPO] terminé : {global_step:,} pas, checkpoints dans {run_dir}")
    return run_dir
