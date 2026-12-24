"""Évaluer une politique sur des cartes JAMAIS vues à l'entraînement (graines de test).

Exemples :
    python -m autodrive.evaluate runs/rl_v14_s1/final_14M.pt                    # batterie de scénarios
    python -m autodrive.evaluate runs/rl_v14_s1/final_14M.pt --scenario tout --gif demo.gif
    python -m autodrive.evaluate --baseline expert                       # expert à règles
    python -m autodrive.evaluate --baseline pursuit                      # pure pursuit (ignore les règles)
"""
from __future__ import annotations

import argparse
import json
from collections import Counter

import numpy as np

from .baselines import PurePursuit, RuleBasedDriver
from .sim.drive_env import REASONS, DriveConfig, DriveEnv
from .world.pool import MapPool

TEST_SEEDS = "100000:100024"

# Conditions normales d'évaluation : on neutralise les réglages propres au curriculum, que le checkpoint
# enregistre dans l'état du palier en cours (départs devant les feux, épisodes courts, rouges raccourcis).
EVAL_OVERRIDES = dict(event_start=0.0, event_cw=0.0, end_after_event=False, red_scale=1.0, obs_noise=0.0,
                      hazard_prob=0.0, hazard_start=0.0, hazard_parked=0.0, wet_prob=0.0, lead_panic=0.0, oncoming=0.0, traffic_max=3,
                      cross=False, cross_start=0.0, drill_share=0.0, traffic_tight=0.0, stop_hold=1.0, stuck_s=20.0, hazard_strict=False, cross_strict=False, stop_vague=False, stop_near=6.0)
SCENARIOS = {
    "routes_vides": dict(lights=False, stop_signs=False, ped_prob=0.0, traffic_prob=0.0),
    "feux_stops": dict(lights=True, stop_signs=True, ped_prob=0.0, traffic_prob=0.0),
    "pietons": dict(lights=False, stop_signs=False, ped_prob=1.0, traffic_prob=0.0),
    "trafic": dict(lights=False, stop_signs=False, ped_prob=0.0, traffic_prob=1.0),
    "tout": dict(lights=True, stop_signs=True, ped_prob=1.0, traffic_prob=1.0),
}
# imprévus : hors de la suite standard, pour que les anciens résultats restent comparables
HAZARD_SCENARIOS = {
    "imprevus": dict(SCENARIOS["tout"], hazard_prob=1.0, hazard_hard=0.0, oncoming=0.7),   # freiner suffit
    "imprevus_durs": dict(SCENARIOS["tout"], hazard_prob=1.0, hazard_hard=1.0, oncoming=0.7),  # freiner ne suffit pas
    "mal_garee": dict(SCENARIOS["tout"], hazard_prob=1.0, hazard_parked=1.0, oncoming=0.7),   # il faut se décaler
    "sol_glissant": dict(SCENARIOS["tout"], hazard_prob=1.0, hazard_hard=0.0, oncoming=0.7, wet_prob=1.0),
    "devant_pile": dict(SCENARIOS["tout"], lead_panic=0.03, oncoming=0.7),
}
# carrefours à priorité (stop, cédez le passage) : demandent des cartes construites avec priorities=True
CROSS_SCENARIOS = {
    "carrefours": dict(SCENARIOS["tout"], ped_prob=0.0, traffic_prob=0.0, cross=True, cross_start=1.0),      # un seul carrefour
    "carrefours_denses": dict(SCENARIOS["tout"], ped_prob=0.0, traffic_prob=0.0, cross=True, cross_start=1.0, cross_none=0.0,
                              cross_flow=(0.25, 0.3)),
    "tout_priorites": dict(SCENARIOS["tout"], cross=True),                                                    # trajets complets
}


def evaluate(env: DriveEnv, policy) -> dict:
    """Un épisode par env (pas de biais vers les épisodes courts), politique déterministe."""
    obs = env.reset()
    n = env.n
    finished = np.zeros(n, bool)
    rec = {k: np.zeros(n) for k in ("return", "length", "progress", "speed", "stops", "dist", "hz", "hz_ok")}
    reason = np.zeros(n, int)
    while not finished.all():
        obs, r, term, trunc, info = env.step(policy(obs))
        if "done_idx" in info:
            for j, i in enumerate(info["done_idx"]):
                if not finished[i]:
                    finished[i] = True
                    rec["return"][i] = info["ep_return"][j]
                    rec["length"][i] = info["ep_length"][j]
                    rec["progress"][i] = info["ep_progress"][j]
                    rec["speed"][i] = info["ep_mean_speed"][j]
                    rec["stops"][i] = info["ep_stops_passed"][j]
                    rec["hz"][i], rec["hz_ok"][i] = info["ep_hazards"][j], info["ep_hazards_avoided"][j]
                    rec["dist"][i] = info["ep_mean_speed"][j] * info["ep_length"][j] * env.cfg.dt
                    reason[i] = info["ep_reason"][j]
    counts = Counter(REASONS[k] for k in reason)
    km = rec["dist"].sum() / 1000.0
    infractions = sum(counts[k] for k in ("red_light", "stop_sign", "ped_yield", "ped_hit", "car_hit", "offroad",
                                          "lane_departure", "wrong_way", "yellow_light", "hazard_hit", "priority"))
    return {
        "km_driven": float(km),
        "infractions_per_100km": float(100.0 * infractions / max(km, 1e-6)),
        "episodes": int(n),
        "success_rate": counts["goal"] / n,
        "reasons": {k: v / n for k, v in counts.most_common()},
        "mean_progress": float(rec["progress"].mean()),
        "mean_return": float(rec["return"].mean()),
        "mean_speed_kmh": float(rec["speed"].mean() * 3.6),
        "stop_lines_per_episode": float(rec["stops"].mean()),
        "hazards": int(rec["hz"].sum()),
        "hazards_avoided": float(rec["hz_ok"].sum() / max(rec["hz"].sum() - counts["timeout"], 1)),
    }


def make_policy(args, env):
    if args.checkpoint:
        from .rl.ppo import Agent
        agent, _ = Agent.load(args.checkpoint)
        return agent
    return RuleBasedDriver(env) if args.baseline == "expert" else PurePursuit(env)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("checkpoint", nargs="?", help="fichier .pt (best.pt ou latest.pt)")
    ap.add_argument("--baseline", choices=["expert", "pursuit"], help="évaluer un contrôleur classique")
    ap.add_argument("--scenario", choices=["suite", *SCENARIOS], default="suite")
    ap.add_argument("--episodes", type=int, default=200)
    ap.add_argument("--seeds", default=TEST_SEEDS, help="graines des cartes de test (début:fin)")
    ap.add_argument("--gif", default="", help="enregistrer un épisode en GIF")
    ap.add_argument("--seed", type=int, default=123)
    ap.add_argument("--json", default="", help="écrire les résultats dans ce fichier")
    ap.add_argument("--env", action="append", default=[], metavar="CLE=VALEUR",
                    help="surcharge de l'environnement d'évaluation (ex. yellow_rule=true)")
    ap.add_argument("--kind", choices=["any", "city", "countryside"], default="any",
                    help="ne garder que les cartes de ce type (graines paires = ville, impaires = campagne)")
    args = ap.parse_args(argv)
    if not args.checkpoint and not args.baseline:
        ap.error("donner un checkpoint ou --baseline")

    a, b = map(int, args.seeds.split(":"))
    seeds = [s for s in range(a, b) if args.kind == "any" or (s % 2 == 0) == (args.kind == "city")]
    pool = MapPool.build(seeds, routes_per_map=16)
    env_kw = {}
    if args.checkpoint:
        import torch
        ck = torch.load(args.checkpoint, map_location="cpu", weights_only=False)
        env_kw = {k: v for k, v in ck["env_cfg"].items() if k != "num_envs" and k in DriveConfig.__dataclass_fields__}
        env_kw["preview_dists"] = tuple(env_kw["preview_dists"])
        env_kw.update(EVAL_OVERRIDES)
    for item in args.env:
        k, v = item.split("=", 1)
        env_kw[k] = json.loads(v) if v not in ("speed", "accel") else v
    name = args.checkpoint or args.baseline
    names = list(SCENARIOS) if args.scenario == "suite" else [args.scenario]

    results = {}
    print(f"== {name} — {pool.n_maps} cartes de test, {args.episodes} épisodes par scénario ==")
    print(f"{'scénario':14s} {'réussite':>9s} {'vitesse':>9s}  {'infractions':>17s}  échecs principaux")
    for sc in names:
        env = DriveEnv(pool, DriveConfig(num_envs=args.episodes, **{**env_kw, **SCENARIOS[sc]}), seed=args.seed)
        res = evaluate(env, make_policy(args, env))
        results[sc] = res
        fails = ", ".join(f"{k} {v:.1%}" for k, v in res["reasons"].items() if k != "goal")
        print(f"{sc:14s} {res['success_rate']:9.1%} {res['mean_speed_kmh']:7.1f} km/h  "
              f"{res['infractions_per_100km']:6.1f} infr./100 km  {fails}")
    if args.json:
        with open(args.json, "w") as f:
            json.dump({"policy": name, "results": results}, f, indent=2, ensure_ascii=False)

    if args.gif:
        from .viz.topdown import record_episode
        sc = names[-1]
        genv = DriveEnv(pool, DriveConfig(num_envs=1, **{**env_kw, **SCENARIOS[sc]}), seed=args.seed + 1)
        reason, ret, steps = record_episode(genv, make_policy(args, genv), args.gif, title=f"{name} — {sc}")
        print(f"GIF : {args.gif} ({steps} pas, fin : {reason}, R={ret:.1f})")


if __name__ == "__main__":
    main()
