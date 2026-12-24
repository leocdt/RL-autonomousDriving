"""Cartographie du réseau de conduite : quels neurones portent quelle réaction ? Écrit <modèle>/cerveau.json.

    python scripts/brain_map.py runs/rl_v14_s1/final_14M.pt

1. La voiture roule sur les cartes d'ENTRAÎNEMENT. À chaque instant, on reconstruit ce qu'elle aurait perçu
   sans le feu rouge, sans le stop, sans les piétons, sans les voitures, sans l'imprévu, ou sur une route droite.
2. Pour chaque neurone caché, on mesure sa part de l'écart de décision entre les deux situations
   (gradients intégrés le long du passage de l'une à l'autre).
3. Une zone = les 20 neurones de la 2e couche qui pèsent le plus sur ses réactions et le moins sur les autres.
4. Contrôle sur des décisions isolées : que reste-t-il de chaque réaction une fois la zone éteinte ?
La preuve en conduite réelle, sur les cartes de test, est dans `scripts/brain_eval.py`.
"""
import json
import sys
from concurrent.futures import ProcessPoolExecutor

import numpy as np
import torch

from autodrive.brain import MappedBrain, map_path
from autodrive.evaluate import EVAL_OVERRIDES, SCENARIOS
from autodrive.rl.ppo import Agent
from autodrive.sim.cross import SEEN
from autodrive.sim.drive_env import NO_EVENT, DriveConfig, DriveEnv
from autodrive.sim.hazards import ACTIVE, PARKED
from autodrive.world.pool import MapPool

WORKERS, MAPS, STEPS, KEEP = 8, 8, 900, 1000
SIZE = 20                                       # neurones par zone
# situation -> sortie du réseau qu'elle change (0 volant, 1 vitesse)
SITUATIONS = {"feu": 1, "stop": 1, "pietons": 1, "voiture": 1, "imprevu": 1, "virage": 0, "mal_garee": 0, "priorite": 1}
ZONES = [("regles", "Feux et stops", ("feu", "stop")),
         ("obstacles", "Piétons, voitures, imprévus", ("pietons", "voiture", "imprevu")),
         ("volant", "Volant", ("virage", "mal_garee"))]
# le modèle « priorités », appris de zéro, s'est organisé autrement : les imprévus et les priorités partagent les neurones des feux
ZONES_PRIO = [("regles", "Feux, priorités, imprévus", ("feu", "stop", "priorite", "imprevu")),
              ("obstacles", "Piétons, voitures", ("pietons", "voiture")), ZONES[2]]
MIN_EFFECT = {1: 0.15, 0: 0.15}                 # écart minimal de décision pour retenir un instant


def without(env: DriveEnv, what: str) -> np.ndarray:
    """Ce que les agents percevraient à cet instant sans piétons, sans trafic ou sans imprévu (lidar compris)."""
    every = np.arange(env.n)
    src = {"peds": env.peds, "cars": env.traffic, "hazard": env.hazards}[what]
    flag, off = {"peds": ("busy", False), "cars": ("active", False), "hazard": ("state", 0)}[what]
    names = ("x", "y", flag)
    saved = [getattr(src, k).copy() for k in names]
    src.x[:], src.y[:] = 1e6, 1e6
    getattr(src, flag)[:] = off
    lidar, env.lidar = env.lidar, env._lidar(every)
    out = env._observe(every)
    env.lidar = lidar
    for k, v in zip(names, saved):
        getattr(src, k)[:] = v
    return out


def situations(env: DriveEnv):
    """(observation réelle, {situation: (observation sans elle, envs concernés)}, envs sur route libre)."""
    every, sl, cfg = np.arange(env.n), env.obs_slices, env.cfg
    env.lidar = env._lidar(every)
    o = env._observe(every)
    stop, cw, lead = o[:, sl["stop"]], o[:, sl["cw"]], o[:, sl["lead"]]
    s0, near = sl["stop"].start, sl["near"].start
    red, sign = (stop[:, 3] > 0.5) | (stop[:, 4] > 0.5), (stop[:, 5] > 0.5) & (stop[:, 6] < 0.5)
    close = stop[:, 0] * NO_EVENT < 45.0
    hz = env.hazards.state == ACTIVE
    out = {}
    c = o.copy()                                                  # le feu passe au vert, rien d'autre ne change
    c[red, s0 + 2], c[red, s0 + 3], c[red, s0 + 4] = 1, 0, 0
    out["feu"] = c, red & close
    c = o.copy()
    c[sign, sl["stop"]] = [1, 0, 0, 0, 0, 0, 0]
    c[sign, near] = 0
    out["stop"] = c, sign & close
    out["pietons"] = without(env, "peds"), (cw[:, 1] > 0.5) & (cw[:, 0] * NO_EVENT < 45.0)
    out["voiture"] = without(env, "cars"), (lead[:, 3] > 0.5) & (lead[:, 0] * NO_EVENT < 35.0)
    c = without(env, "hazard")
    out["imprevu"] = c, hz & (env.hazards.kind != PARKED)
    out["mal_garee"] = c, hz & (env.hazards.kind == PARKED)
    if env.cross is not None:                                     # modèle « priorités » : sans les voitures à laisser passer
        c, k = o.copy(), sl["cross"].start
        c[:, k:k + SEEN * 6] = 0.0
        out["priorite"] = c, (o[:, k] > 0.5) & (env.cross.ev >= 0)
    c = o.copy()
    c[:, sl["preview_xy"]] = np.r_[np.array(cfg.preview_dists), np.zeros(len(cfg.preview_dists))] / 50.0
    out["virage"] = c, ~hz
    free = (~(red | sign) | (stop[:, 0] * NO_EVENT > 70.0)) & (cw[:, 1] < 0.5) & (lead[:, 3] < 0.5) & ~hz
    return o, out, free


def collect(job):
    """Un processus : fait rouler la politique sur ses cartes et garde les instants où chaque situation compte."""
    path, part = job
    torch.set_num_threads(1)
    agent, ck = Agent.load(path)
    kw = {k: v for k, v in ck["env_cfg"].items() if k in DriveConfig.__dataclass_fields__ and k != "num_envs"}
    kw.update(preview_dists=tuple(kw["preview_dists"]))
    kw.update({**EVAL_OVERRIDES, **SCENARIOS["tout"]}, hazard_prob=0.7, hazard_gap=(50.0, 200.0), hazard_brake=(3.0, 7.0),
              hazard_parked=0.3, oncoming=0.6, lead_panic=0.01, max_episode_s=150.0)
    cross = bool(kw.get("obs_cross", False))                      # ce modèle a appris les priorités : il faut lui en montrer
    if cross:
        kw.update(cross=True, cross_none=0.2, cross_flow=(0.05, 0.3))
    env = DriveEnv(MapPool.build(range(part * MAPS, (part + 1) * MAPS), routes_per_map=16, verbose=False, priorities=cross),
                   DriveConfig(num_envs=128, **kw), seed=part)
    obs = env.reset()
    kept, free = {k: [] for k in SITUATIONS}, []
    for t in range(STEPS):
        if t % 5 == 4:
            o, sits, idle = situations(env)
            free.append(o[idle])
            real = agent(o)
            for k, (c, who) in sits.items():
                gap = np.abs(agent(c) - real)[:, SITUATIONS[k]]
                i = np.nonzero(who & (gap > MIN_EFFECT[SITUATIONS[k]]))[0]
                kept[k].append(np.stack([o[i], c[i]], 1))
        obs = env.step(agent(obs))[0]
    rng = np.random.default_rng(part)
    pick = lambda q, n: q[rng.permutation(len(q))[:n]]  # noqa: E731
    return {k: pick(np.concatenate(v), KEEP) for k, v in kept.items() if v}, pick(np.concatenate(free), 3 * KEEP)


# ------------------------------------------------------------------------------------------- attribution
def shares(model, pairs: torch.Tensor, out: int) -> list[np.ndarray]:
    """Part de chaque neurone dans l'écart de décision (somme 1 par couche), par gradients intégrés."""
    net = model.actor
    layer = [lambda x: net[1](net[0](x)), lambda h: net[3](net[2](h))]
    last = lambda h: model.head(net[4](h)).mean[:, out]  # noqa: E731
    rest_of = [lambda h: last(layer[1](h)), last]
    real, alone = pairs[:, 0], pairs[:, 1]
    with torch.no_grad():
        h = [(layer[0](alone), layer[0](real))]
        h.append(tuple(layer[1](q) for q in h[0]))
        sign = torch.sign(last(h[1][1]) - last(h[1][0]))[:, None]
    res = []
    for (a, b), tail in zip(h, rest_of):
        total = torch.zeros(a.shape[1])
        for t in (np.arange(16) + 0.5) / 16:
            x = (a + t * (b - a)).requires_grad_()
            tail(x).sum().backward()
            total += (x.grad * (b - a) * sign).mean(0) / 16
        res.append((total / total.sum()).numpy())
    return res


def remaining(brain, pairs: np.ndarray, out: int) -> float:
    return float(np.abs(brain(pairs[:, 0]) - brain(pairs[:, 1]))[:, out].mean())


def main(path: str):
    with ProcessPoolExecutor(WORKERS) as pool:
        parts = list(pool.map(collect, [(path, k) for k in range(WORKERS)]))
    states = {k: np.concatenate([p[0][k] for p in parts]) for k in SITUATIONS if all(k in p[0] for p in parts)}
    free = np.concatenate([p[1] for p in parts])
    states = {k: v for k, v in states.items() if len(v) >= 200}   # v10 ne réagit pas aux voitures mal garées
    agent, _ = Agent.load(path)
    model = agent.model.requires_grad_(False)
    with torch.no_grad():
        h1 = torch.tanh(model.actor[0](torch.from_numpy(free)))
        h2 = torch.tanh(model.actor[2](h1))
        every = torch.from_numpy(np.concatenate([free] + [v[:, 0] for v in states.values()]))
        spread = [torch.tanh(model.actor[0](every))]
        spread.append(torch.tanh(model.actor[2](spread[0])))
    alive = [(q.std(0) > 0.02).numpy() for q in spread]
    part = {k: shares(model, torch.from_numpy(v), SITUATIONS[k]) for k, v in states.items()}

    # Zones : fort sur ses situations, faible sur toutes les autres
    zones = ZONES_PRIO if "priorite" in states else ZONES
    fam = [np.stack([np.mean([part[s][k] for s in sits if s in part], 0) for _, _, sits in zones]) for k in (0, 1)]
    groups, taken = [], set()
    for z, (key, label, sits) in enumerate(zones):
        inside = np.mean([part[s][1] for s in sits if s in part], 0)
        outside = np.maximum([part[s][1] for s in part if s not in sits], 0).max(0)
        order = [int(i) for i in np.argsort(outside - inside) if int(i) not in taken][:SIZE]
        taken |= set(order)
        groups.append(dict(key=key, label=label, neurons=[[], sorted(order)]))
    others = np.array([i for i in np.nonzero(alive[1])[0] if i not in taken])
    groups.append(dict(key="hasard", label="20 au hasard",
                       neurons=[[], sorted(int(i) for i in np.random.default_rng(0).choice(others, SIZE, replace=False))]))

    # Liaisons à dessiner : pour chaque neurone d'une zone, les 4 entrantes qui transportent le plus de signal
    w = model.actor[2].weight.numpy() * spread[0].std(0).numpy()
    links = [[int(j), i, round(float(model.actor[2].weight[i, j]), 3)] for g in groups for i in g["neurons"][1]
             for j in np.argsort(-np.abs(w[i]))[:4]]
    spec = dict(model=path, rest=[np.round(q.mean(0).numpy(), 4).tolist() for q in (h1, h2)],
                alive=[int(a.sum()) for a in alive], alive_idx=[np.nonzero(a)[0].tolist() for a in alive],
                family=[np.where(alive[k] & (fam[k].max(0) > 0.002), fam[k].argmax(0), -1).tolist() for k in (0, 1)],
                groups=groups, links=links)
    brain = MappedBrain(agent, spec)
    base = {k: remaining(brain, v, SITUATIONS[k]) for k, v in states.items()}
    print(f"== {path}\nneurones actifs : {spec['alive'][0]} + {spec['alive'][1]} sur 256 + 256 ; "
          f"instants retenus : " + ", ".join(f"{k} {len(v)}" for k, v in states.items()))
    names = list(states)
    corr = np.corrcoef([part[k][1] for k in names])
    print("ressemblance des neurones utilisés (corrélation, couche 2)")
    for k, row in zip(names, corr):
        print(f"  {k:10s}" + " ".join(f"{q:6.2f}" for q in row))
    print("part de la réaction qui subsiste, zone éteinte\n" + " " * 12 + " ".join(f"{k[:9]:>9s}" for k in names))
    left = {}
    for g in groups:
        brain.set_groups([g["key"]])
        left[g["key"]] = {k: round(remaining(brain, v, SITUATIONS[k]) / base[k], 3) for k, v in states.items()}
        print(f"  {g['key']:10s}" + " ".join(f"{q:9.2f}" for q in left[g["key"]].values()))
    spec.update(similarity=dict(names=names, corr=np.round(corr, 2).tolist()), left=left)
    out = map_path(path)
    out.write_text(json.dumps(spec, ensure_ascii=False, separators=(",", ":")))
    print("écrit :", out, f"({out.stat().st_size // 1024} ko)")


if __name__ == "__main__":
    for ckpt in sys.argv[1:]:
        main(ckpt)
