"""Environnement de conduite vectorisé : N voitures indépendantes, chacune sur sa carte et son itinéraire.

L'agent doit suivre l'itinéraire dans sa voie, respecter les limitations, s'arrêter aux feux rouges
et aux stops, céder le passage aux piétons et suivre le trafic sans le percuter.

API proche de Gymnasium (vectorisé, reset automatique) :
    obs = env.reset()
    obs, reward, terminated, truncated, info = env.step(actions)   # actions : (N, 2) dans [-1, 1]
Quand un env se termine, il est réinitialisé dans le même appel ; l'observation finale est dans
info["final_obs"] (lignes info["done_idx"]), pour le bootstrap des épisodes tronqués.
"""
from __future__ import annotations

from dataclasses import dataclass, replace

import numpy as np

from ..world.pool import A_CYCLE, A_G0, A_G1, A_OFFSET, C_S, E_APPR, E_KIND, E_S, MapPool
from ..world.routes import ROUTE_STEP, RH, RS, RVADV, RVLIM, RX, RY
from ..world.rules import LIGHT, STOP_SIGN, TURN, YIELD, light_state
from .hazards import PARKED as HZ_PARKED
from .hazards import RADIUS as HZ_RADIUS
from .hazards import SEEN_RADIUS as HZ_SEEN
from .hazards import Hazards
from .lidar import MapView, lidar_circles, lidar_static
from .pedestrians import CW_HALF, PED_RADIUS, Pedestrians
from .traffic import CAR_LEN, LeadTraffic, Oncoming
from .vehicle import VehicleParams, step_vehicle

f32 = np.float32

# raisons de fin d'épisode
(RUNNING, GOAL, OFFROAD, LANE_DEPARTURE, WRONG_WAY, STUCK, TIMEOUT,
 RED_LIGHT, STOP_VIOLATION, PED_YIELD, PED_HIT, CAR_HIT, YELLOW_LIGHT, HAZARD_HIT, PRIORITY) = range(15)
REASONS = ["running", "goal", "offroad", "lane_departure", "wrong_way", "stuck", "timeout",
           "red_light", "stop_sign", "ped_yield", "ped_hit", "car_hit", "yellow_light", "hazard_hit", "priority"]
NO_EVENT = 100.0      # distance affichée quand il n'y a pas d'événement devant (m)


@dataclass
class DriveConfig:
    num_envs: int = 256
    dt: float = 0.1
    max_episode_s: float = 400.0
    n_rays: int = 32
    ray_range: float = 50.0
    preview_dists: tuple[float, ...] = (2.0, 5.0, 9.0, 14.0, 20.0, 27.0, 35.0, 45.0, 60.0)
    max_lat_dev: float = 2.5          # au-delà (vers la gauche) : on est sur la voie d'en face
    max_off_route: float = 0.0        # m : trop loin de l'itinéraire (mauvaise rue prise à un carrefour) = sortie de route,
                                      # et pénalité d'écart plafonnée. 0 = pas de limite, comme jusqu'à v14 (une politique
                                      # débutante peut alors accumuler des pénalités énormes et dérégler l'apprentissage)
    max_heading_err: float = 1.75     # rad (~100°) : contresens
    stuck_s: float = 20.0             # bloqué si moins de `stuck_min_progress` m gagnés en `stuck_s` s
    stuck_min_progress: float = 5.0   # (attendre à un feu rouge, un piéton ou derrière un véhicule ne compte pas)
    stop_still: float = 0.0           # > 0 : stop marqué seulement après ce temps d'immobilité (s, < 0,5 km/h) à moins de...
    stop_near: float = 6.0            # ... cette distance. Plus courte à l'entraînement : une marge, sinon il apprend à s'arrêter pile à la limite,
                                      # et la rate de 10 cm (il attend alors indéfiniment)
    stop_vague: bool = False          # entraînement, règle progressive : à chaque stop, durée exigée tirée entre 0 et stop_still et distance
                                      # maximale entre 5 et 12 m, inconnues de l'agent ; mieux il s'arrête, plus souvent ça passe
    stop_window: float = 12.0         # stop « marqué » : arrêt complet (< 0,5 m/s) à moins de stop_window m de la ligne.
                                      # L'attente n'est tolérée QUE dans cette même fenêtre : sinon l'agent s'arrête
                                      # juste hors de la fenêtre et attend indéfiniment (constaté deux fois).
    random_start_speed: float = 0.5   # proba de démarrer lancé (exploration)
    # commande longitudinale : "accel" = accélérateur/frein direct ; "speed" = vitesse visée
    # (0 à speed_scale x vitesse conseillée), suivie par un régulateur proportionnel. Avec "speed",
    # s'arrêter au feu rouge est UNE décision (viser 0) au lieu d'un freinage précis de plusieurs secondes.
    action_mode: str = "accel"
    action_repeat: int = 1            # l'agent décide tous les action_repeat pas (0,1 s chacun) ; les
                                      # récompenses sont additionnées. Une décision a ainsi un effet visible.
    speed_scale: float = 1.2
    speed_gain: float = 1.5           # 1/s
    stop_zone: float = 0.0            # part de l'intervalle [-1, 1] qui signifie « vitesse visée = 0 »
                                      # (0,4 : toute action <= -0,6 demande l'arrêt -> arrêt facile à explorer)
    # scénarios
    lights: bool = True
    # Code de la route (R412-31) : l'orange impose l'arrêt, sauf si l'on ne peut plus s'arrêter en sécurité.
    # Si, au passage à l'orange, l'arrêt était possible (freinage <= yellow_b m/s²), franchir la ligne à
    # l'orange ou au rouge est une infraction (sinon l'agent « tente sa chance » et finit au rouge).
    yellow_rule: bool = False
    yellow_b: float = 5.0
    # départs « devant un événement » (curriculum inversé) : avec la proba event_start, l'épisode
    # démarre à une distance tirée dans event_dist avant une ligne d'arrêt de l'itinéraire, à une vitesse
    # <= event_speed x vitesse conseillée ; le feu est rouge avec la proba event_red.
    event_start: float = 0.0
    event_dist: tuple[float, float] = (2.0, 25.0)
    event_speed: float = 0.3
    event_red: float = 0.8
    end_after_event: bool = False     # épisodes courts : réussite dès le premier événement franchi légalement
    event_cw: float = 0.0             # part des départs « devant un événement » placés devant un passage piéton occupé
    drill_share: float = 0.0          # part des voitures qui ne font que des situations courtes (départ devant un passage occupé, un
    drill_cw: float = 0.75            # feu ou un stop ; fin une fois franchi), pendant que les autres font des trajets complets
    drill_idle: float = 0.0           # parmi ces passages, part où le piéton est immobile au bord : flâneur, ou hésitant qui finit par traverser
    drill_queue: float = 0.0          # parmi les feux et stops de ces exercices, part où l'on arrive derrière une file de voitures au pas
    red_scale: float = 1.0            # < 1 : l'horloge des feux accélère quand le feu de l'agent est rouge
                                      # (rouges plus courts, pour le curriculum ; 1 = durées réelles)
    stop_signs: bool = True
    ped_prob: float = 0.5             # proba qu'un passage piéton de l'itinéraire ait des piétons
    traffic_prob: float = 0.5         # proba qu'un épisode ait du trafic devant
    stop_hold: float = 1.0            # attente maximale des autres voitures à la ligne d'un stop (s ; 1 = elles repartent aussitôt)
    traffic_tight: float = 0.0        # parmi ces épisodes, part où les voitures se suivent de près : des files se forment aux stops
    traffic_max: int = 3
    # imprévus (sim/hazards.py) : enfant ou animal qui surgit, voiture de devant qui pile
    hazard_prob: float = 0.0          # proba qu'un épisode comporte des imprévus (0 : comme avant)
    hazard_gap: tuple[float, float] = (60.0, 250.0)   # distance entre deux imprévus (m)
    hazard_brake: tuple[float, float] = (3.0, 6.5)    # freinage nécessaire pour s'arrêter à temps (m/s²)
    hazard_hard: float = 0.15         # part de cas où freiner ne suffit pas : il faut aussi contourner
    hazard_parked: float = 0.0        # part des imprévus qui sont une voiture mal garée débordant sur la voie
    wet_prob: float = 0.0             # proba d'un sol glissant : adhérence de l'épisode tirée entre 0,6 et 1
    obs_extra: bool = False           # 2 entrées de plus : l'imprévu est une voiture mal garée ; adhérence du sol
    hazard_start: float = 0.0         # proba d'un épisode court : départ lancé juste avant l'imprévu, fin une fois évité
    lead_panic: float = 0.0           # fréquence (par véhicule et par seconde) des arrêts brusques devant l'agent
    oncoming: float = 0.0             # proba qu'un épisode ait des voitures en face (se déporter a un risque)
    obs_hazard: bool = False          # 8 entrées de plus : l'obstacle imprévu (présent, distance, écart, vitesse,
                                      # sur le chemin) et la prochaine voiture en face (proximité, vitesse)
    # priorités (sim/cross.py) : voitures de la route prioritaire aux stops et aux « cédez le passage »
    cross: bool = False               # demande des cartes construites avec priorities=True
    cross_none: float = 0.25          # part des carrefours où personne n'arrive
    cross_flow: tuple[float, float] = (0.04, 0.3)     # voitures par seconde et par sens
    cross_hidden: bool = True         # les bâtiments cachent les voitures
    cross_brake: float = 3.0          # m/s² : au-delà, avoir fait freiner une voiture prioritaire est une infraction
    cross_start: float = 0.0          # proba d'un épisode court qui commence devant un tel carrefour
    cross_close: float = 0.0          # parmi eux, part de départs à l'arrêt tout près de la ligne (la décision, tout de suite)
    cross_strict: bool = False        # s'engager alors qu'une voiture va arriver est déjà un refus de priorité, même si elle peut
                                      # freiner : sanction immédiate et certaine (entraînement ; l'évaluation juge le freinage)
    cross_zone: bool = False          # récompense : tant que partir gênerait quelqu'un, avancer ne rapporte rien (comme au rouge)
    obs_cross: bool = False           # 23 entrées de plus : les trois prochaines voitures visibles, et le carrefour
    hazard_strict: bool = False       # passer devant un enfant ou un animal encore sur notre chemin sans avoir nettement ralenti compte
                                      # comme un choc (entraînement ; sinon, accélérer pour passer avant lui paie souvent)
    r_hazard_hit: float = -5.0        # percuter l'enfant ou l'animal, moins 0,5 par m/s à l'impact
    # récompense
    w_progress: float = 0.1           # par mètre parcouru le long de l'itinéraire
    w_overspeed: float = 0.2          # par m/s au-dessus de la limite, par pas
    w_lat: float = 0.1                # écart au centre de voie (normalisé), par pas
    w_comfort: float = 0.05           # variations brusques des commandes
    w_steer: float = 0.0              # en plus, pour le volant seul : sans ce coût, la voiture corrige sans arrêt de gauche à droite
    r_goal: float = 5.0
    r_crash: float = -3.0             # sortie de route, voie d'en face, contresens, accrochage
    r_violation: float = -3.0         # feu rouge grillé, stop non marqué, refus de priorité piéton
    r_ped_hit: float = -10.0
    r_stuck: float = -5.0             # plus pénalisant que l'accident : rester immobile n'est pas une solution
    r_rule_ok: float = 2.0            # règle respectée : ligne d'arrêt franchie légalement alors qu'il fallait
                                      # s'arrêter (feu rouge/orange, stop), ou passage piéton occupé laissé libre
    # « vitesse sûre » : la limite est abaissée pour pouvoir s'arrêter (à b_shaping m/s²) avant un feu
    # rouge, un stop, un passage occupé ou derrière le véhicule de devant. Dépassement pénalisé à chaque pas.
    # La pénalité est BORNÉE (w_safe * safe_cap par pas, < récompense de progression) : sinon, abandonner
    # l'épisode (sortie de route volontaire) devient plus rentable que de continuer (constaté sur urban_v3).
    safe_speed_shaping: bool = True
    b_shaping: float = 3.0
    w_safe: float = 0.03              # par m/s au-dessus de la vitesse sûre, par pas
    # zone d'arrêt : à moins de stop_zone_m d'un feu rouge (ou orange franchissable), d'un stop non marqué
    # ou d'un passage occupé, la progression ne rapporte RIEN et la vitesse est pénalisée. Sinon, avancer
    # vers un feu rouge rapporte immédiatement et l'emporte sur la sanction différée (constaté sur rl_evstart).
    stop_zone_rule: bool = True
    stop_zone_m: float = 40.0
    w_zone_speed: float = 0.0         # pénalité de vitesse dans la zone : PIÈGE si > 0 (ralentir sans s'arrêter
                                      # coûte alors plus cher que foncer au rouge ; constaté sur rl_zone*)
    obs_fine_dist: bool = False       # 3 entrées de plus : exp(-d/10) pour la ligne d'arrêt, le passage piéton et le
                                      # véhicule devant (résolution fine à courte distance ; d/100 varie trop peu)
    obs_noise: float = 0.0            # bruit de perception à l'entraînement (randomisation de domaine), x écarts-types :
                                      # lidar 0,5 m, distances aux événements 1 m, positions des piétons 0,5 m
    obs_light_timer: bool = False     # 1 entrée de plus : temps écoulé depuis le dernier changement d'état du feu
                                      # (un conducteur voit le feu changer ; utile pour le dilemme à l'orange)
    zone_approach: bool = False       # dans une zone d'arrêt, la progression rapporte encore, plafonnée à la vitesse
    zone_b: float = 1.5               # permettant de s'arrêter (zone_b m/s²) à zone_margin m de la ligne : l'agent
    zone_margin: float = 2.0          # s'approche alors jusqu'à la ligne au lieu de s'arrêter 30 m avant
    lead_zone: bool = False           # véhicule devant arrêté/lent et proche = zone d'arrêt (file qui redémarre)
    lead_zone_gap: float = 25.0
    lead_zone_speed: float = 2.0      # m/s
    w_zone_decel: float = 0.1         # bonus par m/s perdu dans la zone (malus si on accélère) : la somme sur
                                      # un trajet ne dépend que des vitesses d'entrée/sortie -> pas d'exploitation
    safe_cap: float = 4.0             # m/s : au-delà, la pénalité n'augmente plus


def _padded(tbl: np.ndarray, ncol: int) -> np.ndarray:
    return tbl if len(tbl) else np.zeros((1, ncol), f32)


class DriveEnv:
    reasons = REASONS

    def __init__(self, pool: MapPool, cfg: DriveConfig | None = None, seed: int = 0,
                 vehicle: VehicleParams | None = None):
        self.pool = pool
        self.cfg = cfg = cfg or DriveConfig()
        self.veh = vehicle or VehicleParams()
        self.grip = np.full(cfg.num_envs, float(np.min(self.veh.max_brake)) / VehicleParams.max_brake, f32)
        if cfg.wet_prob > 0:                               # freinage et tenue de route propres à chaque épisode
            self.veh = replace(self.veh, max_brake=7.0 * self.grip, max_lat_accel=6.0 * self.grip)
        self.n = n = cfg.num_envs
        self.rng = np.random.default_rng(seed)
        self.view = MapView(pool, n)
        self.ray_angles = np.linspace(-np.pi, np.pi, cfg.n_rays, endpoint=False).astype(f32)
        self.preview_steps = np.round(np.array(cfg.preview_dists) / ROUTE_STEP).astype(np.int64)
        self.window = np.arange(-4, 25)
        self.max_steps = int(cfg.max_episode_s / cfg.dt)
        self.stuck_steps = int(cfg.stuck_s / cfg.dt)
        self.stop_tbl = _padded(pool.stop_tbl, 6)
        self.cw_tbl = _padded(pool.cw_tbl, 6)
        appr = _padded(pool.appr_tbl, 5)
        # les stops n'ont pas de cycle : on leur donne un cycle factice (toujours « vert »)
        self.appr_tbl = np.where(appr[:, [A_CYCLE]] > 0, appr, np.array([[0, 1, 0, 0, 1]], f32)).astype(f32)

        z = lambda dt=f32: np.zeros(n, dt)  # noqa: E731
        self.x, self.y, self.yaw, self.v, self.steer = z(), z(), z(), z(), z()
        self.prev_action = np.zeros((n, 2), f32)
        self.route_k, self.roff, self.rlen = z(np.int64), z(np.int64), z(np.int64)
        self.rtotal = z()
        self.ridx = z(np.int64)
        self.s, self.lat, self.herr = z(), z(), z()
        self.best_s, self.last_prog, self.s_start = z(), z(np.int64), z()
        self.t = z(np.int64)
        self.ep_return = z(np.float64)
        self.lidar = np.zeros((n, cfg.n_rays), f32)
        # événements le long de l'itinéraire (pointeur vers le prochain événement)
        self.stop_off_e, self.stop_cnt_e, self.stop_ptr = z(np.int64), z(np.int64), z(np.int64)
        self.stop_ok = z(bool)
        self.still_t = z(np.float64)
        self.still_min, self.still_win = np.full(n, cfg.stop_still - 1e-6), np.full(n, cfg.stop_near)
        self.had_stop, self.had_busy = z(bool), z(bool)   # un arrêt a été exigé pour l'événement en cours
        self.prev_light = z(np.int64)
        self.yellow_must = z(bool)                         # arrêt exigé à l'orange pour le feu en cours
        self.cw_off_e, self.cw_cnt_e = z(np.int64), z(np.int64)
        self.cw_ptr, self.cw_spawn_ptr = z(np.int64), z(np.int64)
        self.light_clock = z(np.float64)   # horloge des feux, propre à chaque env
        self.red_now = z(bool)
        self.n_stops_passed = z(np.int64)
        self.peds = Pedestrians(n)
        self.peds.bind(self.cw_tbl)
        self.traffic = LeadTraffic(n, max(3, cfg.traffic_max))   # un emplacement par véhicule simultané

        self.hazards = Hazards(n)
        self.oncoming = Oncoming(n)
        self.cross = None
        if cfg.cross:
            from .cross import CrossTraffic                # numba : chargé seulement si nécessaire
            self.cross = self._make_cross(CrossTraffic, n, pool, cfg.cross_hidden)
        self.micro = z(bool)                               # épisode court centré sur un imprévu
        self.drill = z(bool)
        self._queued: dict[int, np.ndarray] = {}         # files à poser devant une voiture qui commence un exercice
        self.at_cross = z(bool)                            # épisode court devant un carrefour à priorité
        self.lidar_due = True
        self.swerve = z()                                  # temps restant (s) où quitter sa voie est toléré

        K = len(cfg.preview_dists)
        sizes = [("ego", 4), ("speed", 3), ("track", 3), ("preview_xy", 2 * K), ("preview_v", K),
                 ("lidar", cfg.n_rays), ("goal", 1), ("stop", 7), ("cw", 3), ("peds", 15), ("lead", 4)]
        if cfg.obs_fine_dist:
            sizes.append(("near", 3))
        if cfg.obs_light_timer:
            sizes.append(("light_t", 1))
        if cfg.obs_hazard:
            sizes.append(("hazard", 8))
        if cfg.obs_extra:
            sizes.append(("extra", 2))
        if cfg.obs_cross:
            sizes.append(("cross", 23))
        self.obs_slices, o = {}, 0
        for name, size in sizes:
            self.obs_slices[name] = slice(o, o + size)
            o += size
        self.obs_dim = o
        self.action_dim = 2

    def _make_cross(self, cls, n, pool, hidden):
        return cls(n, pool, hidden)

    # ------------------------------------------------------------------------------------------
    def reset(self) -> np.ndarray:
        all_idx = np.arange(self.n)
        self._reset_envs(all_idx)
        return self._observe(all_idx)

    def _pick_routes(self, k: int) -> np.ndarray:
        return self.rng.integers(0, self.pool.n_routes, k)

    def _reset_envs(self, e: np.ndarray):
        k = len(e)
        p, rng = self.pool, self.rng
        routes = self._pick_routes(k)
        self.route_k[e] = routes
        self.roff[e] = p.route_off[routes]
        self.rlen[e] = p.route_len[routes]
        self.rtotal[e] = p.route_flat[p.route_off[routes] + p.route_len[routes] - 1, RS]
        self.view.assign(e, p.route_map[routes])
        self.stop_off_e[e], self.stop_cnt_e[e] = p.stop_off[routes], p.stop_cnt[routes]
        self.cw_off_e[e], self.cw_cnt_e[e] = p.cw_off[routes], p.cw_cnt[routes]

        start = rng.integers(0, 10, k)
        pt = p.route_flat[self.roff[e] + start]
        lat0 = rng.uniform(-0.3, 0.3, k).astype(f32)
        h = pt[:, RH]
        self.x[e] = pt[:, RX] - lat0 * np.sin(h)
        self.y[e] = pt[:, RY] + lat0 * np.cos(h)
        self.yaw[e] = h + rng.uniform(-0.1, 0.1, k)
        launched = rng.random(k) < self.cfg.random_start_speed
        self.v[e] = np.where(launched, rng.uniform(0.2, 0.8, k) * pt[:, RVADV], 0.0)
        self.steer[e] = 0.0
        self.prev_action[e] = 0.0
        self.ridx[e] = start
        self.stop_ptr[e] = 0
        self.cw_ptr[e] = 0
        self.cw_spawn_ptr[e] = 0
        self.light_clock[e] = rng.uniform(0, 1000, k)
        if self.cfg.event_start > 0 or self.cfg.drill_share > 0:
            self._event_starts(e, routes)
        self.micro[e] = False
        if self.cross is not None:
            self.cross.reset(e)
        if self.cfg.hazard_start > 0:
            self._hazard_starts(e, routes)
        if self.cfg.cross_start > 0:
            self._cross_starts(e, routes)
        self._track(e)
        self.best_s[e] = self.s[e]
        self.s_start[e] = self.s[e]
        self.last_prog[e] = 0
        self.t[e] = 0
        self.ep_return[e] = 0.0
        self.stop_ok[e] = False
        self.still_t[e] = 0.0
        if self.cfg.stop_vague:
            self.still_min[e] = rng.uniform(0.0, self.cfg.stop_still, k)
            self.still_win[e] = rng.uniform(5.0, 12.0, k)
        self.red_now[e] = False
        self.had_stop[e] = False
        self.had_busy[e] = False
        self.prev_light[e] = 0
        self.yellow_must[e] = False
        self.n_stops_passed[e] = 0
        keep = getattr(self, "_cw_started", set())
        self.peds.clear(np.array([i for i in e if i not in keep], dtype=np.int64))
        self._cw_started = set()
        self.traffic.spawn_initial(self, e, rng)
        if self.cfg.drill_queue > 0:
            self._queue_starts()
        self._spawn_peds(e)
        if self.cfg.wet_prob > 0:
            wet = rng.random(k) < self.cfg.wet_prob
            self.grip[e] = np.where(wet, rng.uniform(0.6, 1.0, k), 1.0)
            self.veh.max_brake[e], self.veh.max_lat_accel[e] = 7.0 * self.grip[e], 6.0 * self.grip[e]
        self.hazards.reset(self, e)
        for i in e[self.micro[e] & ~self.at_cross[e]]:     # imprévu immédiat, sans voiture devant pour le masquer
            self.traffic.clear(i)
            self.traffic.target[i] = 0
            self.hazards.arm_now(self, int(i))
        self.oncoming.reset(self, e)
        self.swerve[e] = 0.0
        self.lidar[e] = self._lidar(e)

    def _cw_start(self, i: int, k: int) -> bool:
        """Place la voiture i avant un passage piéton de son itinéraire, avec un piéton engagé."""
        cfg, p, rng = self.cfg, self.pool, self.rng
        cws = p.crosswalk_events(k)
        cand = [q for q in range(len(cws)) if cws[q, C_S] > 25.0]
        if not cand:
            return False
        q = int(rng.choice(cand))
        dist = rng.uniform(*cfg.event_dist)
        s0 = max(float(cws[q, C_S]) - CW_HALF - CAR_LEN / 2 - dist, 1.0)
        idx = min(int(s0 / ROUTE_STEP), int(p.route_len[k]) - 1)
        pt = p.route_flat[p.route_off[k] + idx]
        self.x[i], self.y[i] = pt[RX], pt[RY]
        self.yaw[i] = pt[RH] + rng.uniform(-0.05, 0.05)
        # vitesse de départ toujours arrêtable avant l'événement (freinage confortable à 3 m/s²)
        self.v[i] = min(rng.uniform(0, cfg.event_speed) * pt[RVADV], np.sqrt(2 * 3.0 * max(dist - 1.0, 0.0)))
        self.ridx[i] = idx
        self.cw_ptr[i], self.cw_spawn_ptr[i] = q, q + 1
        stops = p.stops(k)
        self.stop_ptr[i] = int(np.searchsorted(stops[:, E_S], s0 + CAR_LEN / 2)) if len(stops) else 0
        self.peds.clear(np.array([i]))
        if self.drill[i] and rng.random() < cfg.drill_idle:
            self.peds.spawn_idle(i, int(p.cw_off[k] + q), self.cw_tbl, rng)
            if rng.random() < 0.5:                         # déjà arrêtée devant lui : il faut décider de repartir
                self.v[i] = 0.0
        else:
            self.peds.spawn_busy(i, int(p.cw_off[k] + q), self.cw_tbl, rng)
        return True

    def _hazard_starts(self, e, routes):
        """Départ lancé, n'importe où sur l'itinéraire : l'imprévu surgit dans la demi-seconde."""
        p, rng = self.pool, self.rng
        for j in np.nonzero((rng.random(len(e)) < self.cfg.hazard_start) & ~self.drill[e])[0]:
            i, k = int(e[j]), int(routes[j])
            r = p.route(k)
            s0 = rng.uniform(3.0, max(float(r[-1, RS]) - 110.0, 4.0))
            idx = min(int(s0 / ROUTE_STEP), len(r) - 1)
            pt = r[idx]
            self.x[i], self.y[i], self.yaw[i] = pt[RX], pt[RY], pt[RH]
            self.v[i] = rng.uniform(0.6, 1.05) * pt[RVADV]
            self.ridx[i] = idx
            stops, cws = p.stops(k), p.crosswalk_events(k)
            self.stop_ptr[i] = int(np.searchsorted(stops[:, E_S], s0 + CAR_LEN / 2)) if len(stops) else 0
            self.cw_ptr[i] = self.cw_spawn_ptr[i] = int(np.searchsorted(cws[:, C_S], s0 + CAR_LEN / 2)) if len(cws) else 0
            self.micro[i] = True

    def _cross_starts(self, e, routes):
        """Épisode court : départ lancé ou à l'arrêt, avant un carrefour à priorité ; fin une fois dégagé."""
        cfg, p, rng, T = self.cfg, self.pool, self.rng, self.cross.tables
        self.at_cross[e] = False
        for j in np.nonzero((rng.random(len(e)) < cfg.cross_start) & ~self.drill[e])[0]:
            i, k = int(e[j]), int(routes[j])
            ok = [q for q in range(int(p.stop_cnt[k])) if T.n[int(p.stop_off[k]) + q] > 0]
            for _ in range(8):                             # cet itinéraire n'en a pas : en prendre un autre
                if ok:
                    break
                k = int(self._pick_routes(1)[0])
                ok = [q for q in range(int(p.stop_cnt[k])) if T.n[int(p.stop_off[k]) + q] > 0]
            if not ok:
                continue
            if k != routes[j]:
                self._assign_route(i, k)
            q = int(rng.choice(ok))
            close = rng.random() < cfg.cross_close
            dist = rng.uniform(0.5, 4.0) if close else rng.uniform(3.0, 65.0)
            s0 = max(float(p.stops(k)[q, E_S]) - CAR_LEN / 2 - dist, 1.0)
            idx = min(int(s0 / ROUTE_STEP), int(p.route_len[k]) - 1)
            pt = p.route_flat[p.route_off[k] + idx]
            self.x[i], self.y[i], self.yaw[i] = pt[RX], pt[RY], pt[RH] + rng.uniform(-0.05, 0.05)
            self.v[i] = 0.0 if close else min(rng.uniform(0.0, 1.0) * pt[RVADV], np.sqrt(2 * 3.0 * max(dist - 1.0, 0.0)))
            self.ridx[i], self.stop_ptr[i] = idx, q
            cws = p.crosswalk_events(k)
            self.cw_ptr[i] = self.cw_spawn_ptr[i] = int(np.searchsorted(cws[:, C_S], s0 + CAR_LEN / 2)) if len(cws) else 0
            self.micro[i] = self.at_cross[i] = True

    def _assign_route(self, i: int, k: int):
        p, one = self.pool, np.array([i])
        self.route_k[i], self.roff[i], self.rlen[i] = k, p.route_off[k], p.route_len[k]
        self.rtotal[i] = p.route_flat[p.route_off[k] + p.route_len[k] - 1, RS]
        self.view.assign(one, p.route_map[np.array([k])])
        self.stop_off_e[i], self.stop_cnt_e[i] = p.stop_off[k], p.stop_cnt[k]
        self.cw_off_e[i], self.cw_cnt_e[i] = p.cw_off[k], p.cw_cnt[k]

    def _event_starts(self, e, routes):
        """Place une partie des voitures juste avant une ligne d'arrêt (feu souvent rouge, ou stop)
        ou, avec la proba event_cw, avant un passage piéton occupé."""
        cfg, p, rng = self.cfg, self.pool, self.rng
        self._cw_started = set()
        self._queued = {}
        drill = e < cfg.drill_share * self.n
        self.drill[e] = drill
        for j in np.nonzero(drill | (rng.random(len(e)) < cfg.event_start))[0]:
            i, k = int(e[j]), int(routes[j])
            p_cw = cfg.drill_cw if drill[j] else cfg.event_cw
            if p_cw > 0 and rng.random() < p_cw and self._cw_start(i, k):
                self._cw_started.add(i)
                continue
            evs = p.stops(k)
            ok = [q for q in range(len(evs)) if (evs[q, E_KIND] == LIGHT and cfg.lights)
                  or (evs[q, E_KIND] == STOP_SIGN and cfg.stop_signs)]
            if not ok:
                continue
            q = int(rng.choice(ok))
            dist = rng.uniform(*cfg.event_dist)
            if drill[j] and cfg.drill_queue > 0 and rng.random() < cfg.drill_queue:
                # file de 1 à 4 voitures, du pare-chocs avant de la première jusqu'à nous
                gaps = np.r_[rng.uniform(0.5, 6.0), CAR_LEN + rng.uniform(1.0, 4.0, int(rng.integers(0, 4)))]
                tail = float(evs[q, E_S]) - CAR_LEN / 2 - np.cumsum(gaps)
                behind = rng.uniform(1.5, 14.0)
                if tail[-1] - CAR_LEN - behind > 2.0:
                    self._queued[i] = tail
                    dist = float(evs[q, E_S] - tail[-1]) + CAR_LEN / 2 + behind
            s0 = max(float(evs[q, E_S]) - CAR_LEN / 2 - dist, 1.0)
            idx = min(int(s0 / ROUTE_STEP), int(p.route_len[k]) - 1)
            pt = p.route_flat[p.route_off[k] + idx]
            self.x[i], self.y[i] = pt[RX], pt[RY]
            self.yaw[i] = pt[RH] + rng.uniform(-0.05, 0.05)
            free = behind - 1.5 if i in self._queued else dist - 1.0
            self.v[i] = min(rng.uniform(0, cfg.event_speed) * pt[RVADV], np.sqrt(2 * 3.0 * max(free, 0.0)))
            self.ridx[i] = idx
            self.stop_ptr[i] = q
            cws = p.crosswalk_events(k)
            self.cw_ptr[i] = self.cw_spawn_ptr[i] = int(np.searchsorted(cws[:, C_S], s0 + CAR_LEN / 2)) if len(cws) else 0
            if evs[q, E_KIND] == LIGHT and rng.random() < cfg.event_red:
                a = self.appr_tbl[int(evs[q, E_APPR])]
                cyc, off, g0, g1 = float(a[A_CYCLE]), float(a[A_OFFSET]), float(a[A_G0]), float(a[A_G1])
                tc = rng.uniform(g1 + 3.0, g0 + cyc) % cyc          # instant du cycle où le feu est rouge
                self.light_clock[i] = tc - off + 10 * cyc

    def _queue_starts(self):
        """Pose les files préparées par `_event_starts` devant les voitures concernées."""
        tr = self.traffic
        for i, places in self._queued.items():
            tr.clear(i)
            for s in places:
                tr.spawn(self, i, float(s), self.rng)
            tr.v[i] = self.rng.uniform(0.0, 1.5, tr.k)
            tr.slowing[i] = True
            tr.target[i] = len(places)
        if self._queued:
            tr._positions(self)

    # ------------------------------------------------------------------------------------------
    def _route_at(self, e, idx, col):
        return self.pool.route_flat[self.roff[e] + np.clip(idx, 0, self.rlen[e] - 1), col]

    def _track(self, e):
        """Met à jour le point d'itinéraire le plus proche, l'abscisse, l'écart latéral et l'erreur de cap."""
        cand = np.clip(self.ridx[e][:, None] + self.window[None], 0, self.rlen[e][:, None] - 1)
        flat = self.roff[e][:, None] + cand
        rf = self.pool.route_flat
        d2 = (rf[flat, RX] - self.x[e][:, None]) ** 2 + (rf[flat, RY] - self.y[e][:, None]) ** 2
        j = np.argmin(d2, axis=1)
        i = cand[np.arange(len(j)), j]
        self.ridx[e] = i
        pt = rf[self.roff[e] + i]
        dx, dy = self.x[e] - pt[:, RX], self.y[e] - pt[:, RY]
        c, s = np.cos(pt[:, RH]), np.sin(pt[:, RH])
        self.s[e] = pt[:, RS] + dx * c + dy * s
        self.lat[e] = -dx * s + dy * c
        self.herr[e] = (self.yaw[e] - pt[:, RH] + np.pi) % (2 * np.pi) - np.pi

    def _lidar(self, e):
        d = lidar_static(self.view, self.x[e], self.y[e], self.yaw[e], self.ray_angles, self.cfg.ray_range, e=e)
        tr, pd = self.traffic, self.peds
        offs = self.veh.body_offsets
        cx = np.concatenate([pd.x[e]] + [tr.x[e] + o * np.cos(tr.h[e]) for o in offs], 1)
        cy = np.concatenate([pd.y[e]] + [tr.y[e] + o * np.sin(tr.h[e]) for o in offs], 1)
        rad = np.r_[np.full(pd.m, PED_RADIUS), np.full(3 * tr.k, self.veh.body_radius)].astype(f32)
        if self.cfg.hazard_prob > 0:
            hz = self.hazards
            cx, cy = np.concatenate([cx, hz.x[e]], 1), np.concatenate([cy, hz.y[e]], 1)
            seen = np.repeat(HZ_SEEN[hz.kind[e]][:, None], 3, 1)
            rad = np.concatenate([np.broadcast_to(rad, (len(seen), len(rad))), seen], 1)
        if self.cfg.oncoming > 0:
            on = self.oncoming
            cx = np.concatenate([cx] + [on.x[e] + o * np.cos(on.h[e]) for o in offs], 1)
            cy = np.concatenate([cy] + [on.y[e] + o * np.sin(on.h[e]) for o in offs], 1)
            more = np.full(3 * on.k, self.veh.body_radius, f32)
            rad = np.r_[rad, more] if rad.ndim == 1 else np.concatenate([rad, np.broadcast_to(more, (len(rad), len(more)))], 1)
        if self.cross is not None:
            cr = self.cross
            cx = np.concatenate([cx] + [cr.x[e] + o * np.cos(cr.h[e]) for o in offs], 1)
            cy = np.concatenate([cy] + [cr.y[e] + o * np.sin(cr.h[e]) for o in offs], 1)
            more = np.full(3 * cr.k, self.veh.body_radius, f32)
            rad = np.r_[rad, more] if rad.ndim == 1 else np.concatenate([rad, np.broadcast_to(more, (len(rad), len(more)))], 1)
        return np.minimum(d, lidar_circles(self.x[e], self.y[e], self.yaw[e], self.ray_angles, cx, cy, rad,
                                           self.cfg.ray_range))

    def _stop_info(self, e):
        """Prochaine ligne d'arrêt : (valide, distance pare-chocs -> ligne, type, état du feu 0/1/2, abscisse)."""
        cnt = self.stop_cnt_e[e]
        has = self.stop_ptr[e] < cnt
        row = np.minimum(self.stop_off_e[e] + np.minimum(self.stop_ptr[e], np.maximum(cnt - 1, 0)), len(self.stop_tbl) - 1)
        st = self.stop_tbl[row]
        kind = np.where(has, st[:, E_KIND], 0).astype(np.int64)
        if not self.cfg.stop_signs:
            kind = np.where((kind == STOP_SIGN) | (kind == YIELD) | (kind == TURN), 0, kind)
        if not self.cfg.lights:
            kind = np.where(kind == LIGHT, 0, kind)
        appr = self.appr_tbl[st[:, E_APPR].astype(np.int64)]
        t_light = self.light_clock[e]
        light = light_state(appr[:, A_CYCLE], appr[:, A_OFFSET], appr[:, A_G0], appr[:, A_G1], t_light)
        light = np.where(kind == LIGHT, light, 0)
        d = st[:, E_S] - (self.s[e] + CAR_LEN / 2)
        return kind > 0, d, kind, light, np.where(has, st[:, E_S], np.inf)

    def _light_elapsed(self, e):
        """Temps (s, /10, plafonné à 3) depuis le dernier changement d'état du prochain feu ; 0 sans feu."""
        cnt = self.stop_cnt_e[e]
        has = self.stop_ptr[e] < cnt
        row = np.minimum(self.stop_off_e[e] + np.minimum(self.stop_ptr[e], np.maximum(cnt - 1, 0)), len(self.stop_tbl) - 1)
        st = self.stop_tbl[row]
        a = self.appr_tbl[st[:, E_APPR].astype(np.int64)]
        cyc, off, g0, g1 = a[:, A_CYCLE], a[:, A_OFFSET], a[:, A_G0], a[:, A_G1]
        tc = np.mod(self.light_clock[e] + off, cyc)
        green = (tc >= g0) & (tc < g1)
        yellow = (tc >= g1) & (tc < g1 + 3.0)
        el = np.where(green, tc - g0, np.where(yellow, tc - g1, np.mod(tc - (g1 + 3.0), cyc)))
        is_light = has & (st[:, E_KIND] == LIGHT) & self.cfg.lights
        return np.where(is_light, np.minimum(el / 10.0, 3.0), 0.0).astype(f32)

    def _cw_info(self, e):
        """Prochain passage piéton : (valide, distance pare-chocs -> bande, occupé, nb piétons, abscisse)."""
        cnt = self.cw_cnt_e[e]
        valid = self.cw_ptr[e] < cnt
        row = np.minimum(self.cw_off_e[e] + np.minimum(self.cw_ptr[e], np.maximum(cnt - 1, 0)), len(self.cw_tbl) - 1)
        s_cw = self.cw_tbl[row, C_S]
        busy_rows = np.where(self.peds.busy[e], self.peds.cw[e], -1)
        n_busy = (busy_rows == row[:, None]).sum(1)
        busy = valid & (n_busy > 0)
        d = s_cw - CW_HALF - (self.s[e] + CAR_LEN / 2)
        return valid, d, busy, np.where(valid, n_busy, 0), np.where(valid, s_cw, np.inf)

    def _lead_info(self, e):
        tr = self.traffic
        ahead = tr.active[e] & (tr.s[e] > self.s[e][:, None])
        gap = np.where(ahead, tr.s[e] - self.s[e][:, None] - CAR_LEN, np.inf)
        j = gap.argmin(1)
        r = np.arange(len(j))
        gap, v = gap[r, j], tr.v[e][r, j]
        if self.cross is not None:                         # une voiture prioritaire déjà dans notre voie est devant nous
            cr = self.cross
            g = np.where(cr.active[e] & (cr.on_s[e] > self.s[e][:, None]), cr.on_s[e] - self.s[e][:, None] - CAR_LEN, np.inf)
            q = g.argmin(1)
            v = np.where(g[r, q] < gap, cr.v[e][r, q], v)
            gap = np.minimum(gap, g[r, q])
        valid = np.isfinite(gap)
        return valid, np.where(valid, gap, NO_EVENT), np.where(valid, v, 0.0)

    def _spawn_peds(self, e):
        """Pour chaque passage piéton qui arrive à moins de 100 m : tirage de piétons (une seule fois)."""
        for _ in range(3):
            cnt = self.cw_cnt_e[e]
            ok = self.cw_spawn_ptr[e] < cnt
            row = np.minimum(self.cw_off_e[e] + np.minimum(self.cw_spawn_ptr[e], np.maximum(cnt - 1, 0)), len(self.cw_tbl) - 1)
            due = ok & (self.cw_tbl[row, C_S] - self.s[e] < 100.0)
            if not due.any():
                break
            for i in np.nonzero(due)[0]:
                if self.rng.random() < self.cfg.ped_prob:
                    self.peds.spawn(int(e[i]), int(row[i]), self.cw_tbl, self.rng)
            self.cw_spawn_ptr[e[due]] += 1

    def _observe(self, e) -> np.ndarray:
        cfg, sl = self.cfg, self.obs_slices
        k = len(e)
        obs = np.empty((k, self.obs_dim), f32)
        v = self.v[e]
        i = self.ridx[e]
        off = self.roff[e]
        rf = self.pool.route_flat
        pt = rf[off + i]
        obs[:, sl["ego"]] = np.stack([v / 20.0, self.steer[e] / self.veh.max_steer,
                                      self.prev_action[e, 0], self.prev_action[e, 1]], 1)
        obs[:, sl["speed"]] = np.stack([pt[:, RVLIM] / 20.0, pt[:, RVADV] / 20.0, (v - pt[:, RVADV]) / 10.0], 1)
        obs[:, sl["track"]] = np.stack([self.lat[e] / 2.0, np.sin(self.herr[e]), np.cos(self.herr[e])], 1)

        j = np.minimum(i[:, None] + self.preview_steps[None], self.rlen[e][:, None] - 1)
        pp = rf[off[:, None] + j]
        dx = pp[..., RX] - self.x[e][:, None]
        dy = pp[..., RY] - self.y[e][:, None]
        c, s = np.cos(self.yaw[e])[:, None], np.sin(self.yaw[e])[:, None]
        ex, ey = c * dx + s * dy, -s * dx + c * dy
        obs[:, sl["preview_xy"]] = np.concatenate([ex, ey], 1) / 50.0
        obs[:, sl["preview_v"]] = pp[..., RVLIM] / 20.0
        obs[:, sl["lidar"]] = self.lidar[e] / cfg.ray_range
        obs[:, sl["goal"]] = (np.minimum(self.rtotal[e] - self.s[e], 200.0) / 200.0)[:, None]

        valid, d, kind, light, _ = self._stop_info(e)
        valid = valid & (kind != YIELD) & (kind != TURN)   # le cédez-le-passage est décrit dans le bloc « cross »
        d = np.where(valid, np.clip(d, -5.0, NO_EVENT), NO_EVENT)
        is_light = valid & (kind == LIGHT)
        is_stop = valid & (kind == STOP_SIGN)
        obs[:, sl["stop"]] = np.stack([d / NO_EVENT, is_light, is_light & (light == 0), is_light & (light == 1),
                                       is_light & (light == 2), is_stop, is_stop & self.stop_ok[e]], 1)
        cvalid, cd, busy, n_busy, _ = self._cw_info(e)
        cd = np.where(cvalid, np.clip(cd, -5.0, NO_EVENT), NO_EVENT)
        obs[:, sl["cw"]] = np.stack([cd / NO_EVENT, busy, n_busy / 2.0], 1)

        pd, hz = self.peds, self.hazards
        px, py, pvx_, pvy_, pact = pd.x[e], pd.y[e], pd.vx[e], pd.vy[e], pd.active[e]
        if cfg.hazard_prob > 0:                            # l'imprévu est perçu comme un piéton de plus
            hx, hy = hz.x[e].mean(1, keepdims=True), hz.y[e].mean(1, keepdims=True)
            hx = np.where(hz.kind[e][:, None] == HZ_PARKED, 1e6, hx)       # une voiture garée n'est pas un piéton
            px, py = np.concatenate([px, hx], 1), np.concatenate([py, hy], 1)
            pvx_, pvy_ = np.concatenate([pvx_, hz.vx[e][:, None]], 1), np.concatenate([pvy_, hz.vy[e][:, None]], 1)
            pact = np.concatenate([pact, hx < 1e5], 1)
        pdx, pdy = px - self.x[e][:, None], py - self.y[e][:, None]
        dist = np.where(pact, np.hypot(pdx, pdy), np.inf)
        order = np.argsort(dist, 1)[:, :3]
        r = np.arange(k)[:, None]
        pex, pey = (c * pdx + s * pdy)[r, order], (-s * pdx + c * pdy)[r, order]
        pvx, pvy = pvx_[r, order], pvy_[r, order]
        pv_ex, pv_ey = c * pvx + s * pvy, -s * pvx + c * pvy
        pvalid = dist[r, order] < 40.0
        ped_feat = np.stack([pex / 40.0, pey / 40.0, pv_ex / 2.0, pv_ey / 2.0, pvalid], -1)
        obs[:, sl["peds"]] = np.where(pvalid[..., None], ped_feat, 0.0).reshape(k, 15)

        lvalid, gap, vl = self._lead_info(e)
        obs[:, sl["lead"]] = np.stack([np.minimum(gap, NO_EVENT) / NO_EVENT, vl / 20.0,
                                       np.where(lvalid, (v - vl) / 20.0, 0.0), lvalid], 1)
        if cfg.obs_light_timer:
            obs[:, sl["light_t"]] = self._light_elapsed(e)[:, None]
        if cfg.obs_fine_dist:
            obs[:, sl["near"]] = np.stack([np.where(valid, np.exp(-np.maximum(d, 0.0) / 10.0), 0.0),
                                           np.where(cvalid, np.exp(-np.maximum(cd, 0.0) / 10.0), 0.0),
                                           np.where(lvalid, np.exp(-np.maximum(gap, 0.0) / 10.0), 0.0)], 1)
        if cfg.obs_hazard:
            act, hd, rel, du, on_path = (q[e] for q in hz.info(self))
            near = np.where(act, np.exp(-np.maximum(hd, 0.0) / 10.0), 0.0)
            og, ov = (q[e] for q in self.oncoming_info())
            obs[:, sl["hazard"]] = np.stack([act, near, np.where(act, hd / 60.0, 1.0), rel / 4.0, du / 5.0, on_path,
                                             np.exp(-np.maximum(og, 0.0) / 20.0) * (og < 60.0), ov / 20.0 * (og < 60.0)], 1)
        if cfg.obs_extra:
            hz = self.hazards
            obs[:, sl["extra"]] = np.stack([(hz.state[e] == 2) & (hz.kind[e] == HZ_PARKED), self.grip[e]], 1)
        if cfg.obs_cross and self.cross is not None:
            obs[:, sl["cross"]] = self.cross.observe(self, e)
        elif cfg.obs_cross:
            obs[:, sl["cross"]] = 0.0
        if cfg.obs_noise > 0:
            self._add_noise(obs, cfg.obs_noise)
        return obs

    def grip_of(self, i: int) -> float:
        return float(self.grip[i])

    def hazard_end(self, i: int) -> float:
        """Plus d'imprévu au-delà de cette abscisse de l'itinéraire."""
        return float(self.rtotal[i]) - 12.0

    def oncoming_info(self):
        return self.oncoming.nearest(self)

    def _add_noise(self, obs, z):
        """Bruit de perception cohérent : même erreur sur les distances brutes et sur le bloc exp(-d/10)."""
        sl, rng, n = self.obs_slices, self.rng, len(obs)
        li = sl["lidar"]
        obs[:, li] = np.clip(obs[:, li] + rng.normal(0, z * 0.5 / self.cfg.ray_range, (n, li.stop - li.start)), 0, 1)
        for k, blk in enumerate(("stop", "cw", "lead")):
            j = sl[blk].start
            eps = rng.normal(0, z * 1.0, n).astype(f32)
            obs[:, j] = np.clip(obs[:, j] + eps / NO_EVENT, -0.05, 1.0)
            if "near" in sl:
                q = sl["near"].start + k
                dd = -10.0 * np.log(np.maximum(obs[:, q], 1e-6))
                obs[:, q] = np.where(obs[:, q] > 0, np.exp(-np.maximum(dd + eps, 0.0) / 10.0), 0.0)
        if "hazard" in sl:                                 # même principe pour l'imprévu et la voiture d'en face
            h = sl["hazard"].start
            on = obs[:, h] > 0.5
            d = obs[:, h + 2] * 60.0 + rng.normal(0, z * 1.0, n)
            obs[:, h + 1] = np.where(on, np.exp(-np.maximum(d, 0.0) / 10.0), 0.0)
            obs[:, h + 2] = np.where(on, d / 60.0, obs[:, h + 2])
            obs[:, h + 3] += np.where(on, rng.normal(0, z * 0.5 / 4.0, n), 0.0)
        pe = sl["peds"]
        peds = obs[:, pe].reshape(n, 3, 5)
        peds[:, :, :2] += rng.normal(0, z * 0.5 / 40.0, (n, 3, 2)) * peds[:, :, 4:5]
        obs[:, pe] = peds.reshape(n, 15)

    # ------------------------------------------------------------------------------------------
    def _step_once(self, action):
        """Un pas physique de 0,1 s (sans reset). Renvoie (récompense, raison de fin)."""
        cfg, veh, n, rng = self.cfg, self.veh, self.n, self.rng
        all_idx = np.arange(n)
        s_old = self.s.copy()
        v_old = self.v.copy()
        front_old = s_old + CAR_LEN / 2

        self.x, self.y, self.yaw, self.v, self.steer, _ = step_vehicle(
            self.x, self.y, self.yaw, self.v, self.steer, self._command(action), veh, cfg.dt)
        self.t += 1
        self._track(all_idx)
        front = self.s + CAR_LEN / 2

        # --- monde dynamique : trafic puis piétons ---
        self.light_clock += cfg.dt * np.where(self.red_now, 1.0 / cfg.red_scale, 1.0)
        t_light = self.light_clock
        busy_rows = np.where(self.peds.busy, self.peds.cw, -1)
        self.traffic.update(self, cfg.dt, t_light, busy_rows)
        tr = self.traffic
        veh_front = np.concatenate([front[:, None], tr.s + CAR_LEN / 2], 1)
        veh_v = np.concatenate([self.v[:, None], tr.v], 1)
        veh_act = np.concatenate([np.ones((n, 1), bool), tr.active], 1)
        self.peds.update(cfg.dt, self.cw_tbl, veh_front, veh_v, veh_act, self.s, rng)
        hz_cleared = self.hazards.update(self, cfg.dt)
        self.oncoming.update(self, cfg.dt)
        cleared = refused = yield_now = np.zeros(n, bool)
        d_cross = np.full(n, 1e3)
        if self.cross is not None:
            cleared = self.cross.update(self, cfg.dt)
            refused = self.cross.need > cfg.cross_brake
            if cfg.cross_zone or cfg.cross_strict:
                yield_now, d_cross = self.cross.must_wait(self)
            if cfg.cross_strict:
                zone = self.cross.tables.start[self.cross.ev]
                refused |= yield_now & (front_old <= zone) & (front > zone)
            if self.lidar_due:
                self.cross.look(self)
        if self.lidar_due:
            self.lidar = self._lidar(all_idx)

        # --- collisions ---
        offs = veh.body_offsets
        bx = self.x[:, None] + np.cos(self.yaw)[:, None] * offs[None]
        by = self.y[:, None] + np.sin(self.yaw)[:, None] * offs[None]
        offroad = (self.view.sdf(bx, by) < veh.body_radius).any(1)
        dpx = bx[:, :, None] - self.peds.x[:, None, :]
        dpy = by[:, :, None] - self.peds.y[:, None, :]
        ped_hit = ((dpx ** 2 + dpy ** 2) < (veh.body_radius + PED_RADIUS) ** 2).any((1, 2))
        nx = (tr.x[:, :, None] + np.cos(tr.h)[:, :, None] * offs).reshape(n, -1)
        ny = (tr.y[:, :, None] + np.sin(tr.h)[:, :, None] * offs).reshape(n, -1)
        if cfg.oncoming > 0:
            on = self.oncoming
            nx = np.concatenate([nx, (on.x[:, :, None] + np.cos(on.h)[:, :, None] * offs).reshape(n, -1)], 1)
            ny = np.concatenate([ny, (on.y[:, :, None] + np.sin(on.h)[:, :, None] * offs).reshape(n, -1)], 1)
        if self.cross is not None:
            cr = self.cross
            nx = np.concatenate([nx, (cr.x[:, :, None] + np.cos(cr.h)[:, :, None] * offs).reshape(n, -1)], 1)
            ny = np.concatenate([ny, (cr.y[:, :, None] + np.sin(cr.h)[:, :, None] * offs).reshape(n, -1)], 1)
        dcx = bx[:, :, None] - nx[:, None, :]
        dcy = by[:, :, None] - ny[:, None, :]
        car_hit = ((dcx ** 2 + dcy ** 2) < (2 * veh.body_radius) ** 2).any((1, 2))
        hz_hit = np.zeros(n, bool)
        hz_act = hz_path = hz_hit
        d_hz = np.full(n, 1e3)
        if cfg.hazard_prob > 0:
            hz = self.hazards
            hr = veh.body_radius + HZ_RADIUS[hz.kind]
            hz_hit = (((bx[:, :, None] - hz.x[:, None, :]) ** 2 + (by[:, :, None] - hz.y[:, None, :]) ** 2)
                      < (hr ** 2)[:, None, None]).any((1, 2))
            hz_act, d_hz, _, _, hz_path = hz.info(self)
            car_hit |= hz_hit & (hz.kind == HZ_PARKED)
            hz_hit = hz_hit & (hz.kind != HZ_PARKED)
            if cfg.hazard_strict:
                hz_hit = hz_hit | (hz.was_on_path & hz_act & (hz.kind != HZ_PARKED) & (d_hz <= 0.0)
                                   & (self.v > np.maximum(0.6 * hz.v0, 2.5)))
                hz.was_on_path = hz_path
            self.swerve = np.where(hz_act, 3.0, np.maximum(self.swerve - cfg.dt, 0.0)).astype(f32)

        # --- règles : ligne d'arrêt (feu / stop) ---
        valid, d_stop, kind, light, s_line = self._stop_info(all_idx)
        if cfg.stop_still > 0:
            still = valid & (kind == STOP_SIGN) & (d_stop > -1.0) & (d_stop < self.still_win) & (self.v < (0.5 if cfg.stop_vague else 0.14))
            self.still_t = np.where(still, self.still_t + cfg.dt, 0.0)
            self.stop_ok |= self.still_t > np.maximum(self.still_min, 0.05)
        else:
            self.stop_ok |= valid & (kind == STOP_SIGN) & (d_stop > -1.0) & (d_stop < cfg.stop_window) & (self.v < 0.5)
        crossing_line = valid & (front_old <= s_line) & (front > s_line)
        red_run = crossing_line & (kind == LIGHT) & (light == 2)
        yellow_run = np.zeros(n, bool)
        if cfg.yellow_rule:
            onset = valid & (kind == LIGHT) & (light == 1) & (self.prev_light != 1)
            self.yellow_must = np.where(onset, d_stop > self.v ** 2 / (2 * cfg.yellow_b) + 0.5, self.yellow_must)
            self.yellow_must &= valid & (kind == LIGHT) & (light >= 1)
            yellow_run = crossing_line & (kind == LIGHT) & (light == 1) & self.yellow_must
            self.prev_light = np.where(valid & (kind == LIGHT), light, 0)
        self.red_now = valid & (kind == LIGHT) & (light == 2)
        stop_run = crossing_line & (kind == STOP_SIGN) & ~self.stop_ok
        adv = (self.stop_ptr < self.stop_cnt_e) & (front > s_line)
        if cfg.yellow_rule:
            self.yellow_must &= ~adv
            self.prev_light = np.where(adv, 0, self.prev_light)
        self.n_stops_passed += adv & valid
        self.stop_ptr += adv
        self.stop_ok &= ~adv
        if cfg.stop_vague and adv.any():
            self.still_min[adv] = self.rng.uniform(0.0, cfg.stop_still, int(adv.sum()))
            self.still_win[adv] = self.rng.uniform(5.0, 12.0, int(adv.sum()))

        # --- règles : passage piéton ---
        cvalid, d_cw, busy, _, s_cw = self._cw_info(all_idx)
        entering = cvalid & (front_old < s_cw - CW_HALF) & (front >= s_cw - CW_HALF)
        ped_yield = entering & busy
        cw_adv = (self.cw_ptr < self.cw_cnt_e) & (front > s_cw + CW_HALF)
        self.cw_ptr += cw_adv

        # --- fin d'épisode ---
        # face à un imprévu, on peut se déporter sur la voie d'en face (puis on a 3 s pour se rabattre)
        lane = self.lat > np.where(self.swerve > 0, 4.6, cfg.max_lat_dev)
        if cfg.max_off_route > 0:
            offroad = offroad | (self.lat < -cfg.max_off_route)
        wrong = np.abs(self.herr) > cfg.max_heading_err
        lvalid, gap, vl = self._lead_info(all_idx)
        waiting_ok = ((valid & (kind == LIGHT) & (light > 0) & (d_stop < 40.0)) |
                      (valid & (kind == STOP_SIGN) & ~self.stop_ok & (d_stop < (self.still_win if cfg.stop_still > 0 else cfg.stop_window))) |
                      (cvalid & busy & (d_cw < 30.0)) | (hz_path & (self.hazards.kind != HZ_PARKED)) |
                      (lvalid & (gap < 20.0) & (vl < 3.0)))
        if self.cross is not None:                         # attendre qu'une voiture prioritaire passe n'est pas être bloqué
            cr = self.cross
            to_cross = cr.tables.start[cr.ev] - front
            waiting_ok |= (cr.ev >= 0) & (cr.eta < 8.0) & (to_cross > -1.0) & (to_cross < 18.0)
        improved = (self.s > self.best_s + cfg.stuck_min_progress) | waiting_ok
        self.best_s = np.where(improved, self.s, self.best_s)
        self.last_prog = np.where(improved, self.t, self.last_prog)
        stuck = (self.t - self.last_prog) > self.stuck_steps
        goal = self.s >= self.rtotal - 3.0
        if cfg.end_after_event:
            here = np.zeros(n, bool) if self.cross is None else self.cross.ev >= 0
            goal |= (adv & valid & ~red_run & ~stop_run & ~yellow_run & ~here) | (cw_adv & cvalid & ~ped_yield) | cleared
        if cfg.drill_share > 0:
            goal |= self.drill & ((adv & valid & ~red_run & ~stop_run & ~yellow_run) | (cw_adv & cvalid & ~ped_yield))
        goal |= self.micro & (cleared | (hz_cleared & ~self.at_cross))
        timeout = self.t >= self.max_steps

        reason = np.full(n, RUNNING, np.int8)
        for flag, code in ((timeout, TIMEOUT), (goal, GOAL), (stuck, STUCK), (wrong, WRONG_WAY),
                           (lane, LANE_DEPARTURE), (offroad, OFFROAD), (stop_run, STOP_VIOLATION),
                           (yellow_run, YELLOW_LIGHT), (red_run, RED_LIGHT), (ped_yield, PED_YIELD), (refused, PRIORITY),
                           (car_hit, CAR_HIT),
                           (ped_hit, PED_HIT), (hz_hit, HAZARD_HIT)):
            reason[flag] = code   # ordre croissant de priorité : la dernière affectation gagne

        # --- récompense ---
        vlim = self._route_at(all_idx, self.ridx, RVLIM)
        v_eff = self.safe_speed(vlim, valid, d_stop, kind, light, cvalid, d_cw, busy, lvalid, gap, vl)
        if cfg.hazard_prob > 0:
            v_eff = np.where(hz_path, np.minimum(v_eff, np.sqrt(2 * cfg.b_shaping * np.maximum(d_hz - 0.5, 0.0))), v_eff)
        yield_now = yield_now & (d_cross < cfg.stop_zone_m) & cfg.cross_zone
        if self.cross is not None and cfg.cross_zone:
            v_eff = np.where(yield_now, np.minimum(v_eff, np.sqrt(2 * cfg.b_shaping * np.maximum(d_cross - 0.5, 0.0))), v_eff)
        ds = self.s - s_old
        progress = np.minimum(ds, v_eff * cfg.dt * 1.1)
        in_zone = np.zeros(n, bool)
        if cfg.stop_zone_rule:
            must_stop = valid & (((kind == LIGHT) & ((light == 2) | ((light == 1) & (d_stop > self.v ** 2 / 10.0))))
                                 | ((kind == STOP_SIGN) & ~self.stop_ok))
            zone_line = must_stop & (d_stop < cfg.stop_zone_m)
            zone_cw = cvalid & busy & (d_cw < cfg.stop_zone_m)
            in_zone = zone_line | zone_cw | hz_path | yield_now
            if cfg.lead_zone:
                in_zone |= lvalid & (vl < cfg.lead_zone_speed) & (gap < cfg.lead_zone_gap)
            if cfg.zone_approach:
                d_obst = np.minimum(np.where(zone_line, d_stop, np.inf), np.where(zone_cw, d_cw, np.inf))
                d_obst = np.minimum(d_obst, np.where(hz_path, d_hz, np.inf))
                d_obst = np.minimum(d_obst, np.where(yield_now, d_cross + cfg.zone_margin - 0.8, np.inf))    # on peut s'avancer pour voir
                d_obst = np.where(np.isfinite(d_obst), d_obst, 0.0)
                v_app = np.sqrt(2 * cfg.zone_b * np.maximum(d_obst - cfg.zone_margin, 0.0))
                progress = np.where(in_zone, np.minimum(progress, v_app * cfg.dt), progress)
            else:
                progress = np.where(in_zone, np.minimum(progress, 0.0), progress)
        dact = action - self.prev_action
        reward = (cfg.w_progress * progress
                  - cfg.w_overspeed * np.maximum(self.v - vlim, 0.0)
                  - cfg.w_safe * np.minimum(np.maximum(self.v - v_eff, 0.0), cfg.safe_cap)
                  - cfg.w_lat * np.minimum((self.lat / 1.75) ** 2, 4.0 if cfg.max_off_route > 0 else np.inf) * (self.swerve <= 0)
                  - cfg.w_comfort * (dact ** 2).sum(1) - cfg.w_steer * dact[:, 0] ** 2
                  - in_zone * np.minimum(cfg.w_zone_speed * self.v, 0.15)
                  + in_zone * (reason == RUNNING) * cfg.w_zone_decel * (v_old - self.v))
        # règle respectée (bonus) : l'événement exigeait un arrêt et il est franchi sans infraction
        must_line = valid & (((kind == LIGHT) & ((light == 2) | ((light == 1) & (d_stop > self.v ** 2 / 10.0))))
                             | ((kind == STOP_SIGN) & ~self.stop_ok)) & (d_stop < cfg.stop_zone_m)
        busy_zone = cvalid & busy & (d_cw < cfg.stop_zone_m)
        ok_line = adv & valid & ~red_run & ~stop_run & ~yellow_run & (self.had_stop | must_line | (kind == STOP_SIGN))
        ok_cw = cw_adv & cvalid & ~ped_yield & (self.had_busy | busy_zone)
        self.had_stop = (self.had_stop | must_line) & ~adv
        self.had_busy = (self.had_busy | busy_zone) & ~cw_adv
        alive = (reason == RUNNING) | (reason == GOAL) | (reason == TIMEOUT)
        ok_cross = cleared & (self.cross.met if self.cross is not None else False)      # quelqu'un arrivait, et on l'a laissé passer
        reward = reward + cfg.r_rule_ok * (ok_line | ok_cw | hz_cleared | ok_cross) * alive
        crash = np.isin(reason, (OFFROAD, LANE_DEPARTURE, WRONG_WAY, CAR_HIT))
        violation = np.isin(reason, (RED_LIGHT, STOP_VIOLATION, PED_YIELD, YELLOW_LIGHT, PRIORITY))
        reward = (reward + cfg.r_goal * (reason == GOAL) + cfg.r_crash * crash + cfg.r_violation * violation
                  + cfg.r_ped_hit * (reason == PED_HIT) + cfg.r_stuck * (reason == STUCK)
                  + (cfg.r_hazard_hit - 0.5 * v_old) * (reason == HAZARD_HIT)).astype(f32)
        self.prev_action = action

        # --- apparitions (piétons aux passages à venir, trafic) ---
        self._spawn_peds(all_idx)
        self.traffic.maybe_respawn(self, rng, cfg.dt)
        return reward, reason

    def step(self, action: np.ndarray):
        cfg, n = self.cfg, self.n
        action = np.clip(np.asarray(action, f32), -1.0, 1.0)
        all_idx = np.arange(n)
        reward = np.zeros(n, f32)
        reason = np.full(n, RUNNING, np.int8)
        repeat = max(1, int(cfg.action_repeat))
        for q in range(repeat):
            self.lidar_due = q == repeat - 1       # l'agent ne lit le lidar qu'au moment de décider
            r, rs = self._step_once(action)
            live = reason == RUNNING
            reward += np.where(live, r, 0.0).astype(f32)
            reason = np.where(live, rs, reason).astype(np.int8)
            if q < repeat - 1 and not (reason == RUNNING).any():
                self.lidar = self._lidar(all_idx)
                break
        self.ep_return += reward

        terminated = (reason != RUNNING) & (reason != TIMEOUT)
        truncated = reason == TIMEOUT
        obs = self._observe(all_idx)
        info: dict = {}
        done_idx = np.nonzero(reason != RUNNING)[0]
        if len(done_idx):
            info["done_idx"] = done_idx
            info["final_obs"] = obs[done_idx].copy()
            info["ep_return"] = self.ep_return[done_idx].copy()
            info["ep_length"] = self.t[done_idx].copy()
            info["ep_reason"] = reason[done_idx].copy()
            info["ep_progress"] = (np.clip(self.s[done_idx], 0, None) / self.rtotal[done_idx]).astype(f32)
            info["ep_mean_speed"] = (np.maximum(self.s[done_idx] - self.s_start[done_idx], 0)
                                     / np.maximum(self.t[done_idx] * cfg.dt, 1e-3)).astype(f32)
            info["ep_stops_passed"] = self.n_stops_passed[done_idx].copy()
            info["ep_hazards"] = self.hazards.count[done_idx].copy()
            info["ep_hazards_avoided"] = self.hazards.avoided[done_idx].copy()
            self._reset_envs(done_idx)
            obs[done_idx] = self._observe(done_idx)
        return obs, reward, terminated, truncated, info

    def _command(self, action):
        """Traduit l'action de l'agent en commandes volant / accélérateur-frein."""
        if self.cfg.action_mode != "speed":
            return action
        veh = self.veh
        vref = self._route_at(np.arange(self.n), self.ridx, RVADV)
        z = self.cfg.stop_zone
        frac = np.clip((action[:, 1] + 1.0 - z) / (2.0 - z), 0.0, 1.0)
        v_target = frac * self.cfg.speed_scale * vref
        acc = np.clip(self.cfg.speed_gain * (v_target - self.v), -veh.max_brake, veh.max_accel)
        a_long = np.where(acc >= 0, acc / veh.max_accel, acc / veh.max_brake)
        return np.stack([action[:, 0], a_long], 1).astype(f32)

    def safe_speed(self, vlim, valid, d_stop, kind, light, cvalid, d_cw, busy, lvalid, gap, vl):
        """Vitesse sûre : vitesse max permettant de s'arrêter (décélération b) avant le prochain obstacle."""
        if not self.cfg.safe_speed_shaping:
            return vlim
        b, v = self.cfg.b_shaping, self.v
        must_stop = valid & (((kind == LIGHT) & ((light == 2) | ((light == 1) & (d_stop > v ** 2 / (2 * 5.0))))) |
                             ((kind == STOP_SIGN) & ~self.stop_ok))
        v_eff = np.where(must_stop, np.minimum(vlim, np.sqrt(2 * b * np.maximum(d_stop - 0.5, 0.0))), vlim)
        v_eff = np.where(cvalid & busy, np.minimum(v_eff, np.sqrt(2 * b * np.maximum(d_cw - 0.5, 0.0))), v_eff)
        v_follow = np.sqrt(vl ** 2 + 2 * b * np.maximum(gap - 2.0 - v, 0.0))      # ~1 s d'écart
        return np.where(lvalid, np.minimum(v_eff, v_follow), v_eff).astype(f32)

    # ------------------------------------------------------------------------------------------
    def snapshot(self, i: int) -> dict:
        """État d'un env, pour l'affichage (vue de dessus, export 3D)."""
        e = np.array([i])
        k = int(self.route_k[i])
        stops = self.pool.stops(k)
        t_light = self.light_clock[i]
        lights = []
        for st in stops:
            if int(st[E_KIND]) == LIGHT:
                a = self.appr_tbl[int(st[E_APPR])]
                lights.append(int(light_state(a[A_CYCLE], a[A_OFFSET], a[A_G0], a[A_G1], t_light))
                              if self.cfg.lights else 0)
            else:
                lights.append(-1)   # stop
        pd, tr = self.peds, self.traffic
        return dict(x=float(self.x[i]), y=float(self.y[i]), yaw=float(self.yaw[i]), v=float(self.v[i]),
                    steer=float(self.steer[i]), lidar=self.lidar[i].copy(), route_k=k,
                    ridx=int(self.ridx[i]), t=int(self.t[i]),
                    vlim=float(self._route_at(e, self.ridx[e], RVLIM)[0]),
                    stops=stops.copy(), lights=lights,
                    peds=np.c_[pd.x[i][pd.active[i]], pd.y[i][pd.active[i]], pd.busy[i][pd.active[i]]],
                    cars=np.c_[tr.x[i][tr.active[i]], tr.y[i][tr.active[i]], tr.h[i][tr.active[i]]])
