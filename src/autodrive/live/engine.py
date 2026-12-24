"""Fait conduire les politiques entraînées dans un scénario choisi par l'utilisateur, image par image.

Trois modes : « route » (politique de conduite), « parking » (politique de stationnement) et « enchaine »
(les deux à la suite). Ce sont deux réseaux différents, entraînés séparément : en mode enchaîné, un petit
superviseur scripté demande l'arrêt devant les places (l'agent de conduite le reçoit comme un stop),
attend que la voie soit libre, puis donne la main à l'agent de stationnement.

`Engine.run(opts)` est un générateur de messages : `start` (carte, premières images), `frames`, `end`.
Le premier scénario tiré est joué tel quel, réussi ou non : aucun tri des épisodes.
"""
from __future__ import annotations

import time
from pathlib import Path

import numpy as np

from ..brain import MappedBrain
from ..evaluate import EVAL_OVERRIDES, SCENARIOS
from ..export3d import R2, export_map
from ..export_parking3d import _is_car, _layout, _rect_params, export_episode
from ..sim.drive_env import (CAR_LEN, GOAL, NO_EVENT, REASONS, RUNNING, DriveConfig, DriveEnv)
from ..sim.hazards import ACTIVE, ANIMAL, ARMED, CHILD, PARKED
from ..sim.hazards import SEEN_RADIUS as HZ_SEEN
from ..sim.lidar import lidar_circles, lidar_static
from ..sim.parking_env import CRENEAU, TYPES
from ..sim.pedestrians import CROSSING, PED_RADIUS
from ..sim.vehicle import VehicleParams
from ..world.pool import A_CYCLE, A_G0, A_G1, A_OFFSET, C_H, E_APPR, E_KIND, E_S, MapPool
from ..world.roadnet import ROAD_HALF_WIDTH
from ..world.routes import RS, RVADV, RX, RY
from ..world.rules import LIGHT, STOP_SIGN, TURN, light_state
from .ambient import AmbientTraffic, LiveCross
from .crowd import CrowdPeds, Strollers
from .site import DEPTH, EDGE, STOP_X, STRIP_X, Site, SiteParking, clear_decor, find_sites

ROOT = Path(__file__).resolve().parents[3]
# « new » : entraînés aux imprévus et aux parkings réalistes ; « old » : versions d'avant, pour comparer
# « prio » : a aussi appris à céder aux stops et cédez-le-passage, sur des cartes à routes prioritaires
# « eyes » : ne voit la route que par deux caméras (rl/vision.py) ; même modèle de stationnement que « new »
DRIVE_CKPT = {"new": "runs/lidar/final.pt", "old": "runs/rl_v10_s1/final_40M.pt", "eyes": "runs/yeux/final.pt",
              "prio": "runs/priorites/final.pt"}
PARK_CKPT = {"new": "runs/park_v5_s2/final_30M.pt", "old": "runs/park_v2/latest.pt", "eyes": "runs/park_v5_s2/final_30M.pt",
             "prio": "runs/park_v5_s2/final_30M.pt"}
TEST_SEEDS = range(100000, 100024)                 # cartes jamais vues à l'entraînement

SPOT = 4                                           # arrêt demandé devant les places : ni un feu, ni un stop
MODES = ("route", "parking", "enchaine", "taxi")
LEVELS = ("legere", "dense", "tres_dense")
# voitures simulées autour de l'agent, et rayon de la zone simulée (m)
TRAFFIC = {"city": ((10, 28, 55), 150.0), "countryside": ((5, 13, 26), 330.0)}
# piétons : proba qu'un passage soit fréquenté, nombre par passage, passants sur les trottoirs
CROWD = ((0.5, (1, 2), 10), (0.9, (2, 5), 30), (1.0, (5, 9), 60))
# imprévus (« aucun » = rien au hasard, mais on peut en provoquer) : proba qu'il y en ait, distance entre deux (m), arrêts brusques devant l'agent (par voiture et par s)
SURPRISES = ((1e-9, (60.0, 250.0), 0.0), (0.8, (180.0, 600.0), 0.004), (1.0, (50.0, 170.0), 0.015))
PARKED_SHARE = 0.3                                 # part de voitures mal garées parmi les imprévus
# météo : (adhérence, bruit des capteurs). L'adhérence multiplie le freinage et la tenue de route ; un bruit de 1
# vaut des erreurs typiques de 0,5 m au lidar et sur les piétons, 1 m sur les distances
WEATHER = {"clear": (1.0, 0.0), "rain": (0.7, 0.5), "fog": (1.0, 1.5)}
OCCUPANCY = (0.4, 0.75, 0.95)                      # parking : proba qu'une place voisine soit occupée
# créneau : voitures devant et derrière la place, devant seulement, derrière seulement (sinon aucune)
ROW_ENDS = ((0.25, 0.2, 0.2), (0.55, 0.17, 0.16), (0.9, 0.05, 0.05))
# distance à laquelle chaque modèle s'arrête avant une ligne (mesurée) : la ligne fictive des places est décalée d'autant
STOP_GAP = {"new": 4.1, "old": 5.9, "prio": 2.5, "eyes": 0.8}
DEFAULTS = {"mode": "route", "kind": "city", "traffic": 1, "crowd": 1, "maneuver": "creneau", "surprises": 1,
            "weather": "clear", "hour": 15.0, "model": "new", "seed": None, "silenced": ()}


class LiveEnv(DriveEnv):
    """`DriveEnv` pour une seule voiture, avec trafic complet, foule et itinéraire imposé."""

    def __init__(self, pool, cfg: DriveConfig, seed: int, route: int, traffic: int, crowd: int, grip: float = 1.0):
        super().__init__(pool, cfg, seed, VehicleParams(max_brake=7.0 * grip, max_lat_accel=6.0 * grip, max_accel=3.0 * min(1.0, grip + 0.1)))
        self.route_forced = route
        kind = pool.nets[pool.route_map[route]].kind
        counts, radius = TRAFFIC.get(kind, TRAFFIC["city"])
        self.traffic = AmbientTraffic(counts[traffic], radius)
        self.peds = CrowdPeds(CROWD[crowd][1])
        self.peds.bind(self.cw_tbl)
        self.park_line: float | None = None        # abscisse de l'arrêt demandé devant les places
        self.over = False

    def _pick_routes(self, k):
        return np.full(k, self.route_forced, np.int64)

    def _make_cross(self, cls, n, pool, hidden):
        return LiveCross(n, pool, hidden)                  # les voitures prioritaires sont celles du trafic complet

    def _reset_envs(self, e):
        if not self.over:                          # à la fin de l'épisode, on garde la dernière pose
            super()._reset_envs(e)

    def oncoming_info(self):
        gap, v = self.traffic.oncoming(self)
        return np.array([gap]), np.array([v])

    def hazard_end(self, i: int) -> float:             # rien ne surgit pendant l'arrivée devant les places
        return min(super().hazard_end(i), (self.park_line or 1e9) - 45.0)

    def in_town(self) -> bool:
        return self.pool.nets[self.pool.route_map[self.route_k[0]]].kind == "city"

    def provoke_crossing(self) -> bool:
        """Un enfant ou un animal surgit maintenant, à une distance où un bon freinage suffit."""
        hz, v, rng = self.hazards, float(self.v[0]), self.rng
        if hz.state[0] == ACTIVE or v < 2.0:
            return False
        hz.planned_u[0] = np.nan
        a = float(rng.uniform(4.0, 7.5))
        s = float(self.s[0]) + CAR_LEN / 2 + float(hz.trigger_distance(v, a * self.grip_of(0))) + 0.05
        tr = self.traffic
        if np.any(tr.active[0] & (tr.s[0] > self.s[0]) & (tr.s[0] < s + 7.0)) or s > self.hazard_end(0):
            return False
        hz.place(self, 0, s, a)
        hz.kind[0] = CHILD if self.in_town() else ANIMAL
        return True

    def provoke_parked(self) -> bool:
        """Une voiture mal garée apparaît plus loin sur l'itinéraire, hors carrefour."""
        hz = self.hazards
        if hz.state[0] == ACTIVE or (hz.state[0] == ARMED and hz.kind[0] == PARKED and hz.s[0] - self.s[0] < 130.0):
            return False
        hz.planned_u[0] = np.nan
        hz._arm(self, 0, float(self.s[0]) + 75.0)
        if hz.state[0] != ARMED or hz.s[0] > self.s[0] + 145.0:
            return False
        hz.kind[0] = PARKED
        return True

    def provoke_amber(self) -> bool:
        """Le prochain feu, s'il est vert, passe à l'orange (l'horloge commune des feux avance d'autant)."""
        k = int(self.route_k[0])
        stops = self.pool.stops(k)
        if self.stop_ptr[0] >= len(stops):
            return False
        st = stops[int(self.stop_ptr[0])]
        d = float(st[E_S]) - float(self.s[0]) - CAR_LEN / 2
        cyc, off, g0, g1 = (float(self.appr_tbl[int(st[E_APPR]), c]) for c in (A_CYCLE, A_OFFSET, A_G0, A_G1))
        if int(st[E_KIND]) != LIGHT or not 0 < d < 90 or int(light_state(cyc, off, g0, g1, self.light_clock[0])) != 0:
            return False
        self.light_clock[0] += (g1 - (self.light_clock[0] + off) % cyc) % cyc + 1e-3
        return True

    def parked_ahead(self) -> tuple[float, float] | None:
        """Centre de la prochaine voiture mal garée, dès qu'elle est prévue (bien avant que l'agent la perçoive)."""
        hz = self.hazards
        if hz.kind[0] != PARKED or hz.state[0] not in (ARMED, ACTIVE):
            return None
        if hz.state[0] == ARMED and not np.isfinite(hz.planned_u[0]):
            hz.planned_u[0] = self.rng.uniform(-1.55, -1.0)
        u = float(hz.planned_u[0] if hz.state[0] == ARMED else hz.u[0])
        return float(hz.px[0] - np.sin(hz.h[0]) * u), float(hz.py[0] + np.cos(hz.h[0]) * u)

    def _step_once(self, action):
        reward, reason = super()._step_once(action)
        self.over = bool(reason[0] != RUNNING)
        return reward, reason

    def _cw_info(self, e):
        valid, d, busy, n_busy, s_cw = super()._cw_info(e)
        return valid, d, busy, np.minimum(n_busy, 2), s_cw      # l'agent n'a jamais vu plus de 2 piétons engagés

    def _stop_info(self, e):
        valid, d, kind, light, s_line = super()._stop_info(e)
        if self.park_line is not None and self.park_line < s_line[0]:
            d = np.full_like(d, self.park_line - (self.s[0] + CAR_LEN / 2))
            return np.ones(1, bool), d, np.full(1, STOP_SIGN), np.zeros(1, np.int64), np.full(1, self.park_line)
        return valid, d, kind, light, s_line

    def to_spot(self) -> float:
        """Distance entre l'avant de la voiture et l'arrêt demandé devant les places (inf s'il n'y en a pas)."""
        return np.inf if self.park_line is None else self.park_line - float(self.s[0]) - CAR_LEN / 2

    def slow_for_spot(self, action: np.ndarray) -> np.ndarray:
        """Modèle caméra : il ne peut pas voir où l'on veut se garer. Le superviseur plafonne donc sa vitesse visée pour s'arrêter
        devant les places (freinage doux) ; il reste libre d'aller moins vite, pour un piéton ou une voiture."""
        cfg = self.cfg
        d = self.to_spot() - 0.8 - float(self.v[0]) / cfg.speed_gain       # la vitesse suit la consigne avec un temps de retard
        vref = float(self._route_at(np.arange(1), self.ridx, RVADV)[0])
        frac = np.sqrt(2 * 1.8 * max(d, 0.0)) / (cfg.speed_scale * vref)
        out = action.copy()
        out[0, 1] = min(out[0, 1], frac * (2.0 - cfg.stop_zone) - 1.0 + cfg.stop_zone if frac > 0.02 else -1.0)
        return out

    def tick_world(self, x, y, yaw, v):
        """Le monde continue (feux, trafic, piétons) pendant que l'agent manœuvre ailleurs."""
        dt = self.cfg.dt
        self.x[:], self.y[:], self.yaw[:], self.v[:] = x, y, yaw, abs(v)
        self._track(np.arange(1))
        self.light_clock += dt
        rows = np.where(self.peds.busy, self.peds.cw, -1)
        self.traffic.update(self, dt, self.light_clock, rows)
        tr = self.traffic
        front = np.concatenate([self.s[:, None], tr.s], 1) + CAR_LEN / 2
        self.peds.update(dt, self.cw_tbl, front, np.concatenate([self.v[:, None], tr.v], 1),
                         np.concatenate([np.ones((1, 1), bool), tr.active], 1), self.s, self.rng)
        self.traffic.maybe_respawn(self, self.rng, dt)


class Control:
    """Pilotage d'une course en direct : allure du calcul et événements provoqués par l'utilisateur.

    `poll()` renvoie les commandes reçues depuis le dernier appel. Le calcul garde peu d'avance sur
    l'affichage (`lead` secondes), pour qu'un événement demandé arrive presque aussitôt.
    """

    def __init__(self, poll=None):
        self.poll = poll or (lambda: [])
        self.shown = 0.0 if poll else float("inf")      # instant affiché (s) ; infini : pas d'attente
        self.lead = 1.0
        self.batch = 2 if poll else 10                  # images par message
        self.wanted: list[str] = []
        self.silenced: set[str] = set()                 # zones du réseau de conduite éteintes par l'utilisateur

    def sync(self, t: float):
        while True:
            for msg in self.poll():
                if msg.get("cmd") == "clock":
                    self.shown = float(msg["t"])
                    self.lead = max(1.0, 0.6 * float(msg.get("speed", 1.0)))
                elif msg.get("cmd") == "event":
                    self.wanted.append(str(msg.get("what")))
                elif msg.get("cmd") == "silence":
                    self.silenced = {str(z) for z in msg.get("zones", [])}
            if t <= self.shown + self.lead:
                return
            time.sleep(0.004)

    def trigger(self, env: LiveEnv) -> str | None:
        """Exécute la prochaine demande ; renvoie un message si elle est impossible ici."""
        if not self.wanted:
            return None
        what, tr = self.wanted.pop(0), env.traffic
        if what == "crossing":
            return None if env.provoke_crossing() else "Impossible ici : une voiture ou un arrêt gêne"
        if what == "panic":
            ahead = np.where(tr.active[0] & tr.on_path & (tr.s[0] > env.s[0]), tr.s[0], np.inf)
            j = int(ahead.argmin())
            if ahead[j] - env.s[0] > 70.0 or tr.speed(j) < 2.0:
                return "Aucune voiture qui roule juste devant"
            tr.cars[j].panic = 4.0
            return None
        if what == "parked":
            return "Une voiture mal garée t'attend plus loin" if env.provoke_parked() else "Impossible ici : pas de place plus loin"
        if what == "amber":
            return None if env.provoke_amber() else "Aucun feu vert à moins de 90 m"
        return None


class Explainer:
    """Pourquoi l'agent ralentit : on lui repose la question sans le feu, sans les piétons, sans les voitures.

    L'écart entre les vitesses visées avec et sans un élément mesure son effet réel sur la décision.
    """

    def __init__(self, env: LiveEnv, agent):
        self.env, self.agent, self.sl = env, agent, env.obs_slices

    def target_kmh(self, a_long: np.ndarray) -> np.ndarray:
        cfg = self.env.cfg
        frac = np.clip((a_long + 1.0 - cfg.stop_zone) / (2.0 - cfg.stop_zone), 0.0, 1.0)
        vref = float(self.env._route_at(np.arange(1), self.env.ridx, RVADV)[0])
        return frac * cfg.speed_scale * vref * 3.6

    def __call__(self, obs: np.ndarray):
        env, sl = self.env, self.sl
        o = np.repeat(obs, 5, 0)
        near = sl["near"].start if "near" in sl else None
        o[1, sl["stop"]] = [1, 0, 0, 0, 0, 0, 0]                          # sans feu ni stop
        o[2, sl["cw"].start + 1:sl["cw"].stop] = 0                        # sans piétons (le passage reste)
        o[2, sl["peds"]] = 0
        o[2, sl["lidar"]] = self._lidar(cars=True, peds=False)
        o[3, sl["lead"]] = [1, 0, 0, 0]                                   # sans autres voitures
        o[3, sl["lidar"]] = self._lidar(cars=False, peds=True)
        if "cross" in sl:                                                 # ni celles de la route prioritaire
            o[3, sl["cross"].start:sl["cross"].stop - 5] = 0
        if near is not None:
            o[1, near], o[3, near + 2] = 0, 0
        if env.hazards.state[0] == ACTIVE:                                # sans l'enfant ou l'animal qui surgit
            o[4] = self._without_hazard(o[0])
        a = self.agent(o)
        v = self.target_kmh(a[:, 1])
        return a[:1], float(v[0]), [round(float(x - v[0]), 1) for x in v[1:]]

    def _without_hazard(self, o: np.ndarray) -> np.ndarray:
        env, hz = self.env, self.env.hazards
        state, x, y = hz.state.copy(), hz.x.copy(), hz.y.copy()
        hz.state[:], hz.x[:], hz.y[:] = 0, 1e6, 1e6
        lidar = env.lidar.copy()
        env.lidar = env._lidar(np.arange(1))
        out = env._observe(np.arange(1))[0]
        hz.state[:], hz.x[:], hz.y[:], env.lidar = state, x, y, lidar
        return out

    def _lidar(self, cars: bool, peds: bool) -> np.ndarray:
        env, rng = self.env, self.env.cfg.ray_range
        d = lidar_static(env.view, env.x, env.y, env.yaw, env.ray_angles, rng)
        cx, cy, rad = [], [], []
        if peds:
            cx, cy, rad = [env.peds.x], [env.peds.y], [np.full(env.peds.m, PED_RADIUS)]
        if cars:
            tr = env.traffic
            for q in env.veh.body_offsets:
                cx.append(tr.x + q * np.cos(tr.h))
                cy.append(tr.y + q * np.sin(tr.h))
                rad.append(np.full(tr.k, env.veh.body_radius))
        if env.hazards.state[0] == ACTIVE:
            cx.append(env.hazards.x), cy.append(env.hazards.y), rad.append(np.full(3, HZ_SEEN[env.hazards.kind[0]]))
        c = lidar_circles(env.x, env.y, env.yaw, env.ray_angles, np.concatenate(cx, 1), np.concatenate(cy, 1),
                          np.concatenate(rad), rng)
        return np.minimum(d, c)[0] / rng


class Scope:
    """Ce qui se passe dans le réseau à chaque décision, au format attendu par le visualiseur."""

    def __init__(self, env: LiveEnv, brain: MappedBrain, explain: Explainer):
        self.env, self.brain, self.explain = env, brain, explain
        self.last: dict | None = None

    def header(self) -> dict:
        b = self.brain
        return {"groups": [{"key": g["key"], "label": g["label"], "neurons": g["neurons"][1]} for g in b.spec["groups"]],
                "links": b.spec["links"], "family": b.spec["family"], "alive": b.spec["alive_idx"]}

    def update(self, obs: np.ndarray) -> None:
        r = self.brain.inspect(obs)
        keys = list(r["zones"])
        a = np.stack([r["intact"]] + [q for k in keys for q in r["zones"][k]])
        v = self.explain.target_kmh(a[:, 1])
        level = np.clip(np.round(np.abs(r["act"]) * 9), 0, 9).astype(int)      # 0 au repos, 9 = écart de 1 ou plus
        self.last = {"n": "".join(map(str, level)),
                     "full": [round(float(a[0, 0]), 2), round(float(v[0]), 1)],
                     # effet de chaque zone sur la décision : [volant, vitesse visée], zone allumée moins zone éteinte
                     "z": {k: [round(float(a[1 + 2 * i, 0] - a[2 + 2 * i, 0]), 2), round(float(v[1 + 2 * i] - v[2 + 2 * i]), 1)]
                           for i, k in enumerate(keys)},
                     "off": sorted(self.brain.silenced)}


class Engine:
    def __init__(self, verbose: bool = False):
        self.verbose = verbose
        self._drive, self._park, self._pool, self._scenery = {}, {}, {}, None
        self._highway = None

    # ------------------------------------------------------------------------------------------ ressources
    @staticmethod
    def _path(table: dict, model: str) -> str:
        """Point de contrôle demandé, ou l'ancien si le nouveau n'est pas sur cette machine."""
        if model in ("eyes", "prio") and not (ROOT / table[model]).exists():
            raise FileNotFoundError(f"modèle absent de cette machine : {table[model]}")
        return table[model] if (ROOT / table[model]).exists() else table["old"]

    def drive(self, model: str = "new"):
        if model not in self._drive:
            from ..rl.ppo import Agent
            if model == "eyes":
                from ..rl.vision import VisionAgent as Agent              # demande numba
            agent, ck = Agent.load(ROOT / self._path(DRIVE_CKPT, model))
            kw = {k: v for k, v in ck["env_cfg"].items() if k in DriveConfig.__dataclass_fields__ and k != "num_envs"}
            kw.update(preview_dists=tuple(kw["preview_dists"]), **EVAL_OVERRIDES)
            kw["cross"] = bool(kw.get("obs_cross", False))               # ce modèle roule sur les cartes à priorités
            kw.update(SCENARIOS["tout"], num_envs=1, max_episode_s=900.0)   # très dense : beaucoup d'attente aux feux
            self._drive[model] = agent, kw
        return self._drive[model]

    def park(self, model: str = "new"):
        if model not in self._park:
            from ..rl.ppo import Agent
            self._park[model] = Agent.load(ROOT / self._path(PARK_CKPT, model))[0]
        return self._park[model]

    def highway(self):
        """Réseau de l'autoroute : un modèle à part, comme pour le stationnement."""
        if self._highway is None:
            from ..rl.ppo import Agent
            from .highway import HIGHWAY_CKPT
            if not (ROOT / HIGHWAY_CKPT).exists():
                raise FileNotFoundError(f"modèle absent de cette machine : {HIGHWAY_CKPT}")
            self._highway = Agent.load(ROOT / HIGHWAY_CKPT)
        return self._highway

    def pool(self, model: str = "new") -> MapPool:
        """Cartes de test ; avec routes prioritaires pour le modèle qui a appris à céder le passage."""
        prio = model == "prio"
        if prio not in self._pool:
            self._pool[prio] = MapPool.build(TEST_SEEDS, routes_per_map=16, verbose=self.verbose, priorities=prio)
        return self._pool[prio]

    def scenery(self):
        """Ce que les caméras peuvent voir d'immobile sur les cartes du launcher."""
        if self._scenery is None:
            from ..sim.camera import Scenery
            self._scenery = Scenery(self.pool())
        return self._scenery

    # ------------------------------------------------------------------------------------------ choix du scénario
    def pick(self, opts: dict, rng) -> tuple[int, Site | None]:
        """Itinéraire (et emplacement de stationnement) : tirage au hasard parmi ceux qui conviennent."""
        pool = self.pool(opts["model"])
        ks = [k for k in range(pool.n_routes) if pool.nets[pool.route_map[k]].kind == opts["kind"]
              and pool.stop_cnt[k] + pool.cw_cnt[k] >= (3 if opts["kind"] == "city" else 1)]
        if opts["model"] == "prio":                                        # au moins un stop ou un cédez-le-passage à négocier
            ks = [k for k in ks if (pool.stops(k)[:, E_KIND] != LIGHT).any()] or ks
        if opts["mode"] != "enchaine":
            return int(rng.choice(ks)), None
        for k in rng.permutation(ks):
            sites = [q for q in find_sites(pool, int(k), TYPES.index(opts["maneuver"])) if q.s < 700]
            if sites:
                return int(k), sites[int(rng.integers(len(sites)))]
        raise RuntimeError("aucun emplacement de stationnement sur ces cartes")

    # ------------------------------------------------------------------------------------------ épisodes
    def run(self, opts: dict, control: Control | None = None):
        o = {**DEFAULTS, **{k: v for k, v in opts.items() if v is not None}}
        if o["mode"] not in MODES or o["kind"] not in (*TRAFFIC, "highway") or o["maneuver"] not in TYPES \
                or o["traffic"] not in (0, 1, 2) or o["crowd"] not in (0, 1, 2) or o["surprises"] not in (0, 1, 2) \
                or o["weather"] not in WEATHER or o["model"] not in DRIVE_CKPT:
            raise ValueError(f"options invalides : {opts}")
        seed = int(o["seed"]) if o["seed"] is not None else int(np.random.default_rng().integers(1, 100_000))
        o["seed"] = seed
        if o["mode"] == "parking":
            data = export_episode(self.park(o["model"]), TYPES.index(o["maneuver"]), seed, 1.0,
                                  self._path(PARK_CKPT, o["model"]),
                                  occupancy=OCCUPANCY[o["traffic"]], messy=1.0, row_ends=ROW_ENDS[o["traffic"]])
            yield {"type": "start", "data": {**data, "options": o}}
            yield {"type": "end", "reason": data["reason"], "return": data["return"]}
            return
        if o["mode"] == "taxi":
            from . import ride
            yield from ride.run(self, o, control or Control(), DRIVE_CKPT["prio"])
            return
        if o["kind"] == "highway":
            from . import highway
            agent, ck = self.highway()
            yield from highway.run(agent, ck["env_cfg"], {**o, "mode": "route"}, control or Control(), highway.HIGHWAY_CKPT)
            return
        yield from self._run_road(o, control or Control())

    def _run_road(self, o: dict, ctl: Control):
        rng = np.random.default_rng(o["seed"])
        pool = self.pool(o["model"])
        agent, kw = self.drive(o["model"])
        k, site = self.pick(o, rng)
        m = int(pool.route_map[k])
        ped_prob, _, n_walk = CROWD[o["crowd"]]
        hz_prob, hz_gap, panic = SURPRISES[o["surprises"]]
        grip, noise = WEATHER[o["weather"]]                              # imprévus aussi difficiles sur sol mouillé
        live = dict(ped_prob=ped_prob, hazard_prob=hz_prob, hazard_gap=hz_gap, hazard_brake=(3.0, 8.0),
                    hazard_hard=0.15, lead_panic=panic, obs_noise=noise,
                    hazard_parked=PARKED_SHARE)
        env = LiveEnv(pool, DriveConfig(**{**kw, **live}), int(rng.integers(1 << 31)), k,
                      o["traffic"], o["crowd"], grip)
        self.env = env                                                     # pour les tests et les mesures
        repeat = int(env.cfg.action_repeat)
        env.cfg.action_repeat = 1                                          # une image par pas physique (0,1 s)
        obs = env.reset()
        park = None
        if site is not None:
            park = SiteParking(site.kind, OCCUPANCY[o["traffic"]], o["seed"], messy=1.0, row_ends=ROW_ENDS[o["traffic"]],
                               far=2 * ROAD_HALF_WIDTH + EDGE[site.kind])            # vraie largeur de la rue
            park.reset()
            x_min, x_stop = self._stop_range(park, site.kind)
            stop_gap = STOP_GAP[o["model"]]
            env.park_line = site.s + x_stop + CAR_LEN / 2 + stop_gap
        walkers = Strollers(pool.nets[m], n_walk, np.random.default_rng(o["seed"] + 1),
                            avoid=(lambda x, y: site.contains(x, y, 0.6)) if site else None)
        eyes = o["model"] == "eyes"
        brain = None if eyes else MappedBrain.load(agent, ROOT / self._path(DRIVE_CKPT, o["model"]))
        ctl.silenced = set(o["silenced"] or ())
        explain = Explainer(env, brain or agent)
        if eyes:
            from .eyes import EyesExplainer
            explain = EyesExplainer(env, agent, self.scenery(), explain.target_kmh)
            explain.set_sky(float(o["hour"]), o["weather"])
        scope = Scope(env, brain, explain) if brain else None
        rec = _Recorder(env, m, walkers)

        world = export_map(pool, m)
        route = pool.route(k)
        if site is not None:
            world["decor"] = clear_decor(world["decor"], site)
            route = route[route[:, RS] <= env.park_line - stop_gap]
        header = {"version": 2, "dt": env.cfg.dt, "policy": self._path(DRIVE_CKPT, o["model"]), "scenario": "tout", "options": o,
                  "map": world, "route": R2(route[::4, [RX, RY]]),
                  "turns": [round(float(q[E_S]), 1) for q in pool.stops(k) if q[E_KIND] == TURN and q[E_S] < route[-1, RS]],
                  "sense": {"angles": R2(env.ray_angles), "range": env.cfg.ray_range,
                            "preview": list(env.cfg.preview_dists)}}
        if scope:
            header["brain"] = scope.header()
        if site is not None:
            header["park_policy"] = self._path(PARK_CKPT, o["model"])
            self.park_agent = self.park(o["model"])
            header["parking"] = _site_json(park, site)

        first, batch, reason, t = True, [], "timeout", 0
        decision = (np.zeros((1, 2), np.float32), 0.0, [0.0] * 4)
        handover, moved = False, 0.0
        while True:
            if t % repeat == 0:
                if scope:
                    brain.set_groups(ctl.silenced)
                    scope.update(obs)
                decision = explain(obs)
            batch.append(rec.frame(decision))
            if scope and t % repeat == 0:
                batch[-1]["br"] = scope.last                               # seulement aux instants où le réseau décide
            if eyes:
                batch[-1].pop("lid", None)                                 # ce modèle n'a pas de lidar
                if t % repeat == 0:
                    batch[-1]["cam"] = explain.picture()
            if len(batch) >= (1 if first else ctl.batch):
                yield {"type": "start", "data": {**header, "frames": batch}} if first else {"type": "frames", "frames": batch}
                first, batch = False, []
            ctl.sync(t * env.cfg.dt)
            if (refused := ctl.trigger(env)):
                yield {"type": "notice", "text": refused}
            act = decision[0]
            if eyes and site is not None:
                act = env.slow_for_spot(act)
                decision = (decision[0], min(decision[1], float(explain.target_kmh(act[:, 1])[0])), decision[2])
            obs, r, _, _, info = env.step(act)
            rec.cum += float(r[0])
            t += 1
            if "done_idx" in info:
                reason = REASONS[int(info["ep_reason"][0])]
                batch.append(rec.frame(decision))
                break
            if site is not None and env.stop_ok[0] and env._stop_info(np.arange(1))[4][0] == env.park_line \
                    and (not eyes or env.to_spot() < 1.6):                     # la caméra peut s'arrêter avant, derrière une voiture
                x = site.to_local(float(env.x[0]), float(env.y[0]), 0.0)[0]
                if x >= x_min or moved > 12.0:
                    handover = True                                        # arrêt marqué devant les places
                    break
                ahead = x_min + 0.8 - x                                    # arrêté trop court : avancer encore un peu
                env.park_line += ahead
                env.stop_ok[0] = False
                moved += ahead
        if handover:
            reason = yield from self._park_phase(env, park, site, rec, batch, ctl, t * env.cfg.dt)
            batch = []
        if batch:
            yield {"type": "frames", "frames": batch}
        yield {"type": "end", "reason": reason, "return": round(rec.cum, 2)}

    @staticmethod
    def _stop_range(park: SiteParking, kind: int) -> tuple[float, float]:
        """(position minimale, position visée) du centre de la voiture au moment du relais, le long de la rue.

        En créneau, il faut être à hauteur de la voiture de devant ou plus loin : d'avant la place, l'agent de
        stationnement ne sait pas partir (0 % de réussite, voir docs/journal.md)."""
        if kind != CRENEAU:
            return -11.5, STOP_X[kind]
        front = float(np.ptp(park.spot[0][:, 0])) / 2 + CAR_LEN / 2
        return front + 0.3, front + 2.2

    def _park_phase(self, env: LiveEnv, park: SiteParking, site: Site, rec: "_Recorder", batch: list,
                    ctl: Control, now: float):
        """Attend que la voie soit libre, puis laisse l'agent de stationnement faire la manœuvre."""
        tr, g = env.traffic, env.traffic.graph
        own = g.lane_id[(site.road, site.from_node)]
        opp = g.lane_id[(site.road, env.pool.nets[rec.m].roads[site.road].other(site.from_node))]
        mid = site.s - dict(tr.route)[own]
        tr.block = {own: mid - 17.0, opp: g.pieces[opp].length - (mid + 15.0)}
        span = (g.pieces[opp].length - (mid + 15.0), g.pieces[opp].length - (mid - 17.0))
        x, y, yaw = float(env.x[0]), float(env.y[0]), float(env.yaw[0])
        obs = park.begin(*site.to_local(x, y, yaw), float(env.steer[0]))
        still = (np.zeros((1, 2), np.float32), 0.0, [0.0] * 4)
        for i in range(250):                                               # au plus 25 s d'attente
            now += env.cfg.dt
            ctl.sync(now)
            env.tick_world(x, y, yaw, 0.0)
            batch.append(rec.frame(still, park, site, phase=1))
            if i >= 8 and tr.lane_clear(opp, *span) and tr.lane_clear(own, mid - 4.0, mid + 15.0):
                break
            if len(batch) >= ctl.batch:
                yield {"type": "frames", "frames": list(batch)}
                batch.clear()
        reason = "timeout"
        base = rec.cum
        for _ in range(park.max_steps + 1):
            now += env.cfg.dt
            ctl.sync(now)
            a = self.park_agent(obs)
            obs, r, _, _, info = park.step(a)
            rec.cum += float(r[0])
            x, y, yaw = site.to_world(float(park.x[0]), float(park.y[0]), float(park.yaw[0]))
            env.tick_world(x, y, yaw, float(park.v[0]))
            batch.append(rec.frame((a, 0.0, [0.0] * 4), park, site, phase=2))
            if "done_idx" in info:
                reason = park.reasons[int(info["ep_reason"][0])]
                break
            if len(batch) >= ctl.batch:
                yield {"type": "frames", "frames": list(batch)}
                batch.clear()
        self.park_return = rec.cum - base
        yield {"type": "frames", "frames": list(batch)}
        batch.clear()
        return reason


class _Recorder:
    """État du monde à un instant, au format des images de `export3d` (plus perception et décision)."""

    def __init__(self, env: LiveEnv, m: int, walkers: Strollers):
        pool = env.pool
        self.env, self.m, self.walkers, self.cum = env, m, walkers, 0.0
        a0, n = pool.appr_off[m], len(pool.rules[m].approaches)
        self.appr = env.appr_tbl[a0:a0 + n]
        self.is_light = pool.appr_tbl[a0:a0 + n, 0].astype(int) == LIGHT

    def frame(self, decision, park=None, site=None, phase: int = 0) -> dict:
        env, a = self.env, self.appr
        action, target, effect = decision
        st = light_state(a[:, A_CYCLE], a[:, A_OFFSET], a[:, A_G0], a[:, A_G1], env.light_clock[0])
        pd, tr = env.peds, env.traffic
        ped_h = np.arctan2(pd.dir[0] * np.cos(env.cw_tbl[pd.cw[0], C_H]), -pd.dir[0] * np.sin(env.cw_tbl[pd.cw[0], C_H]))
        e = np.arange(1)
        x, y = float(env.x[0]), float(env.y[0])
        out = {
            "c": [[int(j), *R2([tr.x[0, j], tr.y[0, j], tr.h[0, j], tr.speed(j)])] for j in np.nonzero(tr.active[0])[0]],
            "p": [[int(j), *R2([pd.x[0, j], pd.y[0, j], ped_h[j]]), int(pd.state[0, j] == CROSSING), int(pd.busy[0, j])]
                  for j in np.nonzero(pd.active[0])[0]],
            "w": self.walkers.step(x, y, env.cfg.dt, 45.0 if self.cum or env.t[0] else 8.0),
            "l": np.where(self.is_light, st, -1).astype(int).tolist(),
            "r": round(self.cum, 2),
        }
        hz = env.hazards
        if hz.state[0] == ACTIVE and hz.x[0, 0] < 1e5:                     # [espèce, x, y, cap, vitesse, n°]
            hx, hy = float(hz.x[0].mean()), float(hz.y[0].mean())
            speed = float(np.hypot(hz.vx[0], hz.vy[0]))
            cap = float(hz.h[0] + np.sign(hz.du[0]) * np.pi / 2)           # np.sign(0) = 0 : garée dans le sens de la route
            out["hz"] = [int(hz.kind[0]), *R2([hx, hy, (cap + np.pi) % (2 * np.pi) - np.pi, speed]), int(hz.count[0])]
        elif (p := env.parked_ahead()) and hz.s[0] - env.s[0] < 180.0:      # au loin, pas encore perçue
            out["hz"] = [PARKED, *R2([p[0], p[1], (hz.h[0] + np.pi) % (2 * np.pi) - np.pi, 0.0]), int(hz.count[0]) + 1]
        if env.cfg.hazard_prob > 0:
            out["av"] = [int(hz.avoided[0]), int(hz.count[0])]
        if phase == 0:
            vref = float(env._route_at(e, env.ridx, RVADV)[0])
            snap = env.snapshot(0)
            out["e"] = R2([x, y, snap["yaw"], snap["steer"], snap["v"], snap["vlim"]])
            out["a"] = [round(float(action[0, 0]), 2), round(target, 1), round(vref * 3.6, 1)]
            out["fx"] = effect
            out["lid"] = np.round(env.lidar[0].astype(float), 1).tolist()
            out["see"] = self._perceived(e)
        else:
            wx, wy, wh = site.to_world(float(park.x[0]), float(park.y[0]), float(park.yaw[0]))
            out["e"] = R2([wx, wy, wh, park.steer[0], park.v[0], park.cfg.max_speed])
            out["ph"], out["g"] = phase, int(park.n_gear[0])
            out["a"] = [round(float(action[0, 0]), 2), round(float(action[0, 1]), 2)]
            out["lid"] = np.round(park.lidar[0].astype(float), 2).tolist()
        return out

    def _perceived(self, e) -> dict:
        """Éléments que l'agent reçoit en entrée à cet instant (pour les dessiner)."""
        env = self.env
        valid, d, kind, light, _ = env._stop_info(e)
        see = {}
        if valid[0] and d[0] < NO_EVENT:
            at_spot = getattr(env, "park_line", None) is not None and abs(d[0] - env.to_spot()) < 1e-3
            see["stop"] = [round(float(d[0]), 1), SPOT if at_spot else int(kind[0]), int(light[0])]
        cv, cd, busy, _, _ = env._cw_info(e)
        if cv[0] and cd[0] < NO_EVENT:
            see["cw"] = [round(float(cd[0]), 1), int(busy[0])]
        tr, pd = env.traffic, env.peds
        ahead = np.where(tr.active[0] & (tr.s[0] > env.s[0]), tr.s[0], np.inf)
        j = int(ahead.argmin())
        if ahead[j] - env.s[0] - CAR_LEN < NO_EVENT:
            see["lead"] = [j, round(float(ahead[j] - env.s[0] - CAR_LEN), 1)]
        dist = np.where(pd.active[0], np.hypot(pd.x[0] - env.x[0], pd.y[0] - env.y[0]), np.inf)
        if env.cross is not None and env.cross.ev[0] >= 0:               # voitures prioritaires vues, ou cachées par un bâtiment
            cr = env.cross
            see["cross"] = [[round(float(cr.x[0, i]), 1), round(float(cr.y[0, i]), 1), int(cr.seen[0, i])] for i in np.nonzero(cr.active[0])[0]]
        act, hd, _, _, on_path = env.hazards.info(env)
        if act[0]:
            see["hz"] = [round(float(hd[0]), 1), int(on_path[0])]
        see["peds"] = [int(i) for i in np.argsort(dist)[:3] if dist[i] < 40.0]
        return see


def _site_json(park: SiteParking, site: Site) -> dict:
    """Scène de stationnement (repère local de la rue), au format de `export_parking3d`."""
    snap = park.snapshot(0)
    boxes = [_rect_params(c) for c in snap["obstacles"]]
    lines, spots, _ = _layout(site.kind, snap["spot"], snap["goal"])
    xm = STRIP_X
    keep = [[max(min(a, xm), -xm), b, max(min(c, xm), -xm), d] for a, b, c, d in lines
            if b < 1.0 and d < 1.0 and min(a, c) < xm and max(a, c) > -xm]
    gx, gy, gh = site.to_world(*snap["goal"])
    return {
        "kind": site.kind, "kind_name": TYPES[site.kind], "bounds": R2(park.bounds[0]), "goal": R2(snap["goal"]),
        "goal_world": R2([gx, gy, gh]), "origin": [round(site.ox, 3), round(site.oy, 3), round(site.h, 4)],
        "strip": [-xm, xm, DEPTH[site.kind], EDGE[site.kind]], "spot": R2(snap["spot"]),
        "cars": [R2(b) for b in boxes if _is_car(b)], "walls": [], "deco_cars": [],
        "lines": R2(keep), "spots": [q for q in R2(spots) if abs(q[0][0]) < xm and q[0][1] < 1.0],
        "tol": {"long": park.cfg.tol_long, "lat": park.cfg.tol_lat, "yaw": park.cfg.tol_yaw},
        "lidar": {"angles": R2(park.ray_angles), "range": park.cfg.ray_range},
    }
