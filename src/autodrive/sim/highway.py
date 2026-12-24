"""Autoroute vectorisée : doubler ou non, au bon moment.

Repère de la route : s le long de la chaussée, y vers la gauche depuis le bord droit de la voie de droite. Deux ou trois
voies dans notre sens, une bande d'arrêt d'urgence, une voie d'accélération à l'entrée et une voie de décélération à la
sortie. Camions (80 à 90 km/h), voitures lentes, normales et rapides : elles suivent (IDM), doublent et se rabattent
(MOBIL, Kesting et al., 2007), et réagissent à l'agent. Tout est calculé en numpy, pour des centaines de voitures à la fois.

L'agent choisit son volant et sa vitesse visée toutes les 0,2 s. Il reçoit, comme un radar, la voiture la plus proche devant
et derrière dans sa voie et dans les deux voisines : distance, écart de vitesse, gabarit. Rien ne lui dit s'il peut doubler.

Fautes : accrochage, sortie de chaussée, queue de poisson (une voiture doit freiner fort parce qu'on s'est mis devant elle),
dépassement par la droite, sortie manquée. Rester à gauche sans raison ou coller coûte un peu, sans arrêter le trajet.
"""
from __future__ import annotations

from dataclasses import dataclass

import numpy as np

f32 = np.float32
LANE_W, SHOULDER = 3.5, 2.75                       # largeur d'une voie, bande d'arrêt d'urgence (m)
EGO_L, EGO_W, WHEELBASE = 4.6, 1.85, 2.7
TRUCK, SLOW, CAR, FAST = 0, 1, 2, 3
KINDS = ["camion", "lente", "voiture", "rapide"]
LENGTH = np.array([16.5, 5.4, 4.6, 4.6], f32)
WIDTH = np.array([2.55, 2.0, 1.85, 1.85], f32)
V0 = np.array([[22.0, 25.0], [24.5, 30.0], [31.0, 36.5], [38.0, 45.0]], f32)    # vitesse souhaitée (m/s)
RUNNING, GOAL, CRASH, OFFROAD, CUT_IN, UNDERTAKE, MISSED_EXIT, TIMEOUT = range(8)
REASONS = ["running", "goal", "car_hit", "offroad", "cut_in", "undertake", "missed_exit", "timeout"]
AHEAD, BEHIND = 400.0, 260.0                       # fenêtre simulée autour de l'agent (m)
BRAKE_LIGHT = -0.8
V_SLOW = 19.0                                      # la récompense compte la vitesse au-dessus de 68 km/h : suivre un camion paie mal


@dataclass
class HighwayConfig:
    num_envs: int = 256
    dt: float = 0.1
    action_repeat: int = 2             # une décision toutes les 0,2 s
    max_episode_s: float = 180.0
    distance: float = 3000.0           # trajet d'un épisode sans sortie (m)
    slots: int = 16                    # autres véhicules, au plus
    density: tuple[float, float] = (0.2, 1.0)   # part des emplacements occupés, tirée à chaque épisode
    difficulty: float = 1.0            # 0 -> 1 (le curriculum l'augmente) : multiplie la densité
    lanes3: float = 0.5                # part d'épisodes à trois voies
    entry: float = 0.3                 # part d'épisodes qui commencent sur la voie d'accélération
    exit: float = 0.3                  # part d'épisodes où il faut prendre une sortie
    mix: tuple[float, float, float, float] = (0.35, 0.2, 0.3, 0.15)     # camions, lentes, normales, rapides
    curve: float = 1.0                 # sinuosité (1 : rayons de 900 m au moins)
    panic: float = 0.0                 # freinages brusques des autres (par voiture et par s)
    wet: float = 0.0                   # part d'épisodes sous la pluie (110 km/h, adhérence réduite)
    fog: float = 0.0                   # part d'épisodes dans le brouillard (90 km/h, on voit à 100 m)
    noise: float = 0.0                 # bruit des distances (1 : 2 % d'erreur)
    drill: float = 0.0                 # entraînement : part de départs derrière un véhicule lent, la moitié déjà en train de déboîter
    squeeze: float = 0.0               # entraînement : part de départs près d'une sortie, une voiture à notre hauteur sur la voie de droite
    abreast: float = 0.0               # entraînement : part d'insertions qui commencent avec un véhicule (souvent un camion) à notre hauteur
    obs_near: bool = False             # distances précises de près : « il me chevauche encore de 3 m » et « il est passé de 3 m » se ressemblaient trop
    flank: float = 0.0                 # entraînement : part de départs avec un véhicule à notre hauteur dans une voie voisine
    obs_far: bool = False              # la deuxième voie à gauche : en s'insérant, on ne la découvrait qu'une fois lancé vers elle
    strict: bool = False               # entraînement : se rabattre ou déboîter sans la place est une faute certaine
    # véhicule
    lat_accel: float = 3.0             # accélération latérale au braquage maximal (m/s²)
    max_brake: float = 8.0
    speed_gain: float = 1.0            # rapidité avec laquelle la voiture rejoint la vitesse visée (1/s)
    # récompense (par décision)
    w_progress: float = 0.1
    w_overspeed: float = 0.04
    w_keep_right: float = 0.03
    w_headway: float = 0.08
    w_center: float = 0.01
    w_change: float = 0.05
    w_lane: float = 0.0                # façonnage par potentiel (Ng et al., 1999) : aller vers une voie où l'on roulera plus vite
    gamma: float = 0.995               # doit être celui de l'apprentissage, pour que ce façonnage ne change pas la meilleure stratégie
    w_comfort: float = 0.01
    w_steer: float = 0.0               # coût des changements de braquage : pas d'à-coups
    r_goal: float = 3.0
    r_crash: float = -10.0
    r_fault: float = -6.0


# réglages réservés à l'entraînement, à couper pour mesurer ou pour jouer
TRAINING_OFF = dict(strict=False, drill=0.0, squeeze=0.0, abreast=0.0, flank=0.0)


def idm(v, v0, gap, dv, headway, a_max=1.4, b=2.0, s0=2.5):
    s_star = np.maximum(s0 + v * headway + v * dv / (2 * np.sqrt(a_max * b)), s0)
    return a_max * (1 - (v / np.maximum(v0, 1.0)) ** 4 - (s_star / np.maximum(gap, 0.3)) ** 2)


def follow(v, v0, gap, dv, headway):
    """IDM, sans sa panique quand quelqu'un se rabat devant : à vitesse égale on relâche doucement jusqu'à retrouver sa
    distance (-1,5 m/s² au plus), et on freine plus fort seulement si l'on se rapproche vraiment."""
    need = np.maximum(dv, 0.0) ** 2 / (2 * np.maximum(gap - 2.0, 0.3))
    soft = -(1.5 + 1.6 * need + 4.0 * np.clip(1 - gap / 4.0, 0.0, 1.0))
    return np.maximum(idm(v, v0, gap, dv, headway), soft)


class HighwayEnv:
    reasons = REASONS
    NEAR = ("right", "own", "left")

    def __init__(self, cfg: HighwayConfig | None = None, seed: int = 0):
        self.cfg = cfg = cfg or HighwayConfig()
        self.n, self.k = n, k = cfg.num_envs, cfg.slots
        self.rng = np.random.default_rng(seed)
        self.max_steps = int(cfg.max_episode_s / cfg.dt)
        z = lambda dt=f32: np.zeros(n, dt)  # noqa: E731
        # agent : abscisse, écart latéral, cap par rapport à la route, vitesse, braquage
        self.s, self.y, self.psi, self.v, self.steer, self.acc = z(np.float64), z(), z(), z(), z(), z()
        self.prev_action = np.zeros((n, 2), f32)
        self.lanes = z(np.int64)
        self.vlim, self.grip, self.sight = z(), np.ones(n, f32), np.full(n, 180.0, f32)
        self.bend = np.zeros((n, 2, 3), f32)            # courbure : somme de deux sinus (amplitude, pulsation, phase)
        self.entry_end, self.exit_s, self.exit_end = z(np.float64), z(np.float64), z(np.float64)
        self.goal_s = z(np.float64)
        self.target = z(np.int64)                       # nombre de véhicules voulu autour de l'agent
        # autres véhicules
        w = lambda dt=f32: np.zeros((n, k), dt)  # noqa: E731
        self.on, self.os, self.oy, self.ov, self.oa = w(bool), w(np.float64), w(), w(), w()
        self.okind, self.olane, self.ov0, self.oT = w(np.int64), w(np.int64), w(), w()
        self.oL, self.oW = w(), w()
        self.opanic, self.owait = w(), w()
        self.serial = w(np.int64)                       # numéro unique de chaque véhicule (affichage)
        self.next_id = 1
        self.t = z(np.int64)
        self.cover = np.zeros((n, 4), bool)             # voies que l'agent occupe (voie auxiliaire, droite, milieu, gauche)
        self.cut_t = z()                                # temps écoulé depuis le dernier changement de voie
        self.passed = z(np.int64)                       # véhicules dépassés
        self.ep_return, self.ep_v = z(np.float64), z(np.float64)
        sizes = [("ego", 9), ("lane", 5), ("route", 5), ("bend", 4), ("cars", 6 * 6)] + [("near", 6)] * cfg.obs_near + [("far", 8)] * cfg.obs_far
        self.obs_slices, o = {}, 0
        for name, size in sizes:
            self.obs_slices[name] = slice(o, o + size)
            o += size
        self.obs_dim, self.action_dim = o, 2

    # ------------------------------------------------------------------------------------------ route
    def curvature(self, s, e=slice(None)):
        """Courbure de la route (1/m, positive vers la gauche) à l'abscisse s (même première dimension que e)."""
        b = self.bend[e]
        s = np.asarray(s, np.float64)
        shape = (-1,) + (1,) * (s.ndim - 1)
        return sum(b[:, q, 0].reshape(shape) * np.sin(b[:, q, 1].reshape(shape) * s + b[:, q, 2].reshape(shape)) for q in range(2))

    def aux(self, s, e=slice(None)):
        """Y a-t-il une voie de plus à droite (accélération ou décélération) à l'abscisse s ?"""
        s = np.asarray(s)
        shape = (-1,) + (1,) * (s.ndim - 1)
        a, b, c = (q[e].reshape(shape) for q in (self.entry_end, self.exit_s, self.exit_end))
        return (s < a) | ((s > b) & (s < c))

    def lane_of(self, y):
        return np.floor(np.asarray(y) / LANE_W).astype(np.int64)

    # ------------------------------------------------------------------------------------------ épisodes
    def _reset_envs(self, e: np.ndarray):
        cfg, rng, k = self.cfg, self.rng, len(e)
        self.lanes[e] = np.where(rng.random(k) < cfg.lanes3, 3, 2)
        wet, fog = rng.random(k) < cfg.wet, rng.random(k) < cfg.fog
        self.vlim[e] = np.where(fog, 25.0, np.where(wet, 110 / 3.6, 130 / 3.6))
        self.grip[e] = np.where(wet, rng.uniform(0.6, 0.9, k), 1.0)
        self.sight[e] = np.where(fog, rng.uniform(80.0, 140.0, k), 180.0)
        self.bend[e, :, 0] = rng.uniform(0.0, 1 / 1800.0, (k, 2)) * cfg.curve
        self.bend[e, :, 1] = 2 * np.pi / rng.uniform([700.0, 1500.0], [1500.0, 4000.0], (k, 2))
        self.bend[e, :, 2] = rng.uniform(0, 2 * np.pi, (k, 2))
        enter, leave = rng.random(k) < cfg.entry, rng.random(k) < cfg.exit
        self.s[e] = 0.0
        self.entry_end[e] = np.where(enter, rng.uniform(200.0, 300.0, k), -1e6)
        self.exit_s[e] = np.where(leave, rng.uniform(350.0, cfg.distance * 0.7, k), 1e9)
        self.exit_end[e] = np.where(leave, self.exit_s[e] + rng.uniform(150.0, 220.0, k), 1e9 + 1)
        self.goal_s[e] = np.where(leave, 1e9, cfg.distance)
        lane = np.where(enter, -1, np.floor(rng.random(k) * self.lanes[e]).astype(np.int64))
        self.y[e] = (lane + 0.5) * LANE_W + rng.normal(0, 0.15, k)
        self.v[e] = np.where(enter, rng.uniform(15.0, 25.0, k), rng.uniform(0.62, 1.0, k) * self.vlim[e])
        self.psi[e] = self.steer[e] = self.acc[e] = 0.0
        self.prev_action[e] = 0.0
        self.t[e] = 0
        self.passed[e] = 0
        self.ep_return[e] = self.ep_v[e] = 0.0
        self.cut_t[e] = 99.0
        self.on[e] = False
        dens = rng.uniform(*cfg.density, k) * cfg.difficulty
        self.target[e] = np.round(dens * self.k).astype(np.int64)
        if cfg.drill > 0:
            self._drills(e[(rng.random(k) < cfg.drill) & ~enter])
        if cfg.squeeze > 0:
            self._squeezes(e[(rng.random(k) < cfg.squeeze) & ~enter])
        if cfg.abreast > 0:
            self._abreasts(e[(rng.random(k) < cfg.abreast) & enter])
        if cfg.flank > 0:
            self._flanks(e[(rng.random(k) < cfg.flank) & ~enter])
        for _ in range(self.k):
            self._spawn(e, first=True)
        self.cover[e] = self._ego_cover()[e]

    def reset(self) -> np.ndarray:
        e = np.arange(self.n)
        self._reset_envs(e)
        return self._observe(e)

    def _drills(self, e: np.ndarray):
        """Départ derrière un véhicule lent ; une fois sur deux, le déport vers la gauche est déjà commencé."""
        rng, k = self.rng, len(e)
        if not k:
            return
        lane = np.where(self.lanes[e] == 3, rng.integers(0, 2, k), 0)
        kind = np.where((lane == 0) & (rng.random(k) < 0.7), TRUCK, SLOW)
        going = rng.random(k) < 0.5
        side = np.where(going, rng.uniform(0.2, 3.3, k), rng.normal(0, 0.1, k))
        self.y[e] = (lane + 0.5) * LANE_W + side
        v = rng.uniform(V0[kind, 0], V0[kind, 1]) * np.minimum(1.0, 0.25 + 0.75 * self.vlim[e] / 36.1)
        self.v[e] = v + rng.uniform(0.0, 9.0, k)
        self.psi[e] = np.where(going, rng.uniform(0.3, 1.1, k) / self.v[e], 0.0)
        self.on[e, 0], self.os[e, 0], self.oy[e, 0], self.ov[e, 0] = True, rng.uniform(18.0, 75.0, k), (lane + 0.5) * LANE_W, v
        self.oa[e, 0], self.okind[e, 0], self.olane[e, 0], self.ov0[e, 0] = 0.0, kind, lane, v
        self.oT[e, 0], self.oL[e, 0], self.oW[e, 0] = 1.6, LENGTH[kind], WIDTH[kind]
        self.opanic[e, 0], self.owait[e, 0] = 0.0, rng.uniform(4.0, 10.0, k)
        self.serial[e, 0] = self.next_id + np.arange(k)
        self.next_id += k

    def _squeezes(self, e: np.ndarray):
        """Départ sur la voie de gauche, sortie toute proche, une voiture à notre hauteur à droite et souvent un camion devant elle :
        il faut ralentir pour passer derrière, ou accélérer pour passer devant, mais pas rester à côté."""
        rng, k = self.rng, len(e)
        if not k:
            return
        self.on[e] = False
        self.exit_s[e] = rng.uniform(150.0, 900.0, k)
        self.exit_end[e] = self.exit_s[e] + rng.uniform(170.0, 220.0, k)
        self.goal_s[e] = 1e9
        self.y[e], self.psi[e] = 1.5 * LANE_W + rng.normal(0, 0.15, k), 0.0
        self.v[e] = rng.uniform(22.5, 31.0, k)
        v = self.v[e] + rng.normal(0, 0.8, k)
        beside = rng.uniform(-11.0, 11.0, k)
        self._put(e, v, ((CAR, beside, 0, np.ones(k, bool)), (TRUCK, beside + rng.uniform(30.0, 60.0, k), 0, rng.random(k) < 0.7),
                         (TRUCK, rng.uniform(35.0, 70.0, k), 1, rng.random(k) < 0.4), (CAR, beside - rng.uniform(22.0, 55.0, k), 0, rng.random(k) < 0.5)))

    def _abreasts(self, e: np.ndarray):
        """Voie d'accélération, un véhicule à notre hauteur sur la voie de droite : le laisser passer ou le devancer, mais ne pas se rabattre
        dessus. Souvent un autre le suit de près, et il faut alors choisir le bon trou."""
        rng, k = self.rng, len(e)
        if not k:
            return
        self.on[e] = False
        self.entry_end[e] = rng.uniform(110.0, 280.0, k)
        self.v[e] = rng.uniform(14.0, 26.0, k)
        truck, beside, second = rng.random(k) < 0.65, rng.uniform(-14.0, 14.0, k), rng.random(k) < 0.45
        v = np.clip(self.v[e] + rng.normal(0, 1.5, k), 18.0, np.where(truck, 25.0, 30.0))
        behind = beside - rng.uniform(18.0, 55.0, k)
        behind = np.where(second, np.minimum(behind, -24.0), behind)
        self._put(e, v, ((TRUCK, beside, 0, truck & ~second), (CAR, beside, 0, ~truck & ~second), (TRUCK, behind, 0, rng.random(k) < 0.25), (CAR, behind - 22.0, 0, rng.random(k) < 0.5),
                         (CAR, beside + rng.uniform(25.0, 60.0, k), 0, rng.random(k) < 0.5), (CAR, rng.uniform(-30.0, 30.0, k), 1, (rng.random(k) < 0.5) & ~second),
                         # la première voie est libre, la seconde occupée à notre hauteur : s'insérer, et s'arrêter là
                         (TRUCK, beside, 1, truck & second), (CAR, beside, 1, ~truck & second)))
        going = second & (rng.random(k) < 0.5)                         # une fois sur deux, déjà en train de s'insérer
        self.y[e] = np.where(going, rng.uniform(-1.5, 1.2, k), self.y[e])
        self.psi[e] = np.where(going, rng.uniform(0.4, 1.2, k) / self.v[e], 0.0)

    def _flanks(self, e: np.ndarray):
        """Un véhicule à notre hauteur dans une voie voisine, sans autre raison de rester là : changer de voie maintenant serait une faute."""
        rng, k = self.rng, len(e)
        if not k:
            return
        self.on[e] = False
        lane = rng.integers(0, 2, k)
        left = (lane == 0) | ((self.lanes[e] == 3) & (rng.random(k) < 0.5))
        self.y[e], self.psi[e] = (lane + 0.5) * LANE_W + rng.normal(0, 0.2, k), 0.0
        self.v[e] = rng.uniform(21.0, 31.0, k)
        going = rng.random(k) < 0.4                                    # déjà un peu déporté vers lui
        self.y[e] += np.where(going, rng.uniform(0.2, 1.0, k) * np.where(left, 1, -1), 0.0)
        self.psi[e] = np.where(going, rng.uniform(0.1, 0.8, k) * np.where(left, 1, -1) / self.v[e], 0.0)
        side, beside, truck = lane + np.where(left, 1, -1), rng.uniform(-11.0, 11.0, k), rng.random(k) < 0.4
        v = np.clip(self.v[e] + rng.normal(0, 1.0, k), 19.0, np.where(truck, 25.0, 36.0))
        rows = [(kind, beside, q, there & (side == q)) for q in range(3) for kind, there in ((TRUCK, truck & (side < 2)), (CAR, ~truck | (side == 2)))]
        self._put(e, v, rows + [(SLOW, rng.uniform(35.0, 70.0, k), q, (lane == q) & (rng.random(k) < 0.6)) for q in range(2)])

    def _put(self, e, v, rows):
        """Place des véhicules autour de l'agent : (type, distance devant lui, voie, présent)."""
        rng = self.rng
        for j, (kind, ds, lane, there) in enumerate(rows):
            i, d = e[there], ds[there]
            m = len(i)
            self.on[i, j], self.os[i, j], self.oy[i, j], self.ov[i, j] = True, self.s[i] + d, (lane + 0.5) * LANE_W, v[there]
            self.ov0[i, j] = v[there] + (0.0 if kind == TRUCK else rng.uniform(0.0, 5.0, m))
            self.oa[i, j], self.okind[i, j], self.olane[i, j], self.oT[i, j] = 0.0, kind, lane, rng.uniform(1.0, 1.8, m)
            self.oL[i, j], self.oW[i, j], self.opanic[i, j], self.owait[i, j] = LENGTH[kind], WIDTH[kind], 0.0, rng.uniform(5.0, 15.0, m)
            self.serial[i, j] = self.next_id + np.arange(m)
            self.next_id += m

    def _promise(self) -> np.ndarray:
        """Vitesse que permet l'endroit où l'on est (0 à 1) : celle du véhicule qu'on rattraperait bientôt dans chaque voie, pondérée
        par la position entre les voies. Sert de potentiel : seul le progrès vers une voie plus rapide compte, pas d'y rester."""
        e, r = np.arange(self.n), np.arange(self.n)
        j, d, there = self.neighbours(e)
        lim, vo = self.limit(), self.ov[r[:, None], j[:, :, 0]]
        gap = np.where(there[:, :, 0], np.maximum(d[:, :, 0], 0.0), 1e3)
        soon = np.clip(1.4 - gap / np.maximum(12.0 * (lim[:, None] - vo), 1.0), 0.0, 1.0)            # 1 : on y est coincé, 0 : loin devant
        speed = lim[:, None] - soon * np.maximum(lim[:, None] - vo, 0.0)
        lane = self.lane_of(self.y)
        exists = np.stack([lane > 0, np.ones(self.n, bool), lane + 1 < self.lanes], 1)
        speed = np.where(exists, speed, speed[:, 1:2])
        u = (self.y - (lane + 0.5) * LANE_W) / LANE_W                                                # -0,5 à 0,5
        mix = speed[:, 1] * (1 - np.abs(u)) + np.where(u > 0, speed[:, 2], speed[:, 0]) * np.abs(u)
        fast = np.where(lane < 0, 0.0, np.clip((mix - V_SLOW) / (36.1 - V_SLOW), 0.0, 1.0))
        # à l'approche de la sortie, la voie rapide n'intéresse plus : il faut être à droite, puis sur la voie de décélération
        ahead = self.exit_s - self.s
        away = np.maximum(self.y - LANE_W / 2, 0.0) / LANE_W                                         # voies à redescendre
        out = np.where(ahead > 0, 1.0 - 0.4 * away, 1.0 - 0.4 * away - 0.5 * np.clip((self.y + LANE_W / 2) / LANE_W, 0.0, 1.0))
        near = np.clip((1700.0 - ahead) / 800.0, 0.0, 1.0)                                          # pleinement à 900 m
        return fast * (1 - near) + np.clip(out, 0.0, 1.0) * near

    def _spawn(self, e: np.ndarray, first: bool):
        """Essaie d'ajouter un véhicule à chacun des envs e : n'importe où au départ, puis aux bords de la fenêtre."""
        rng = self.rng
        e = e[self.on[e].sum(1) < self.target[e]]
        if not len(e):
            return
        k = len(e)
        j = np.argmin(self.on[e], 1)
        kind = (rng.random(k)[:, None] > np.cumsum(self.cfg.mix)[None]).sum(1).clip(0, 3)
        v0 = rng.uniform(V0[kind, 0], V0[kind, 1]) * np.minimum(1.0, 0.25 + 0.75 * self.vlim[e] / 36.1)
        n = self.lanes[e]
        lane = np.where(kind == TRUCK, 0, np.where(kind == SLOW, rng.integers(0, 2, k) * (rng.random(k) < 0.3),
                        np.where(kind == CAR, rng.integers(0, 2, k), rng.integers(1, 3, k)))).clip(0, n - 1)
        if first:
            ds = rng.uniform(-BEHIND + 60, AHEAD - 50, k)
        else:
            slower = v0 + rng.normal(0, 1.5, k) < self.v[e]
            ds = np.where(slower, rng.uniform(AHEAD - 60, AHEAD - 5, k), rng.uniform(-BEHIND + 5, -BEHIND + 60, k))
        s = self.s[e] + ds
        L = LENGTH[kind]
        same = self.on[e] & (np.abs(self.oy[e] - ((lane + 0.5) * LANE_W)[:, None]) < 3.0)
        gap = np.where(same, np.abs(self.os[e] - s[:, None]) - (self.oL[e] + L[:, None]) / 2, 1e9).min(1)
        ok = gap > 25.0
        ego_lane = np.abs(self.y[e] - (lane + 0.5) * LANE_W) < 3.0
        ok &= ~ego_lane | (ds > 45.0 + L / 2) | (ds < -45.0 - L / 2)
        # à notre hauteur : seulement si nos voies sont bien séparées (un camion qui longe la voie d'insertion, par exemple)
        ok &= (np.abs(ds) > 12.0 + L / 2) | (first & (np.abs(self.y[e] - (lane + 0.5) * LANE_W) > 3.2))
        # pas de voiture qui apparaît déjà trop vite derrière une autre
        front = np.where(same & (self.os[e] > s[:, None]), self.os[e] - s[:, None], 1e9)
        q = front.argmin(1)
        r = np.arange(k)
        v = np.where(front[r, q] < 80, np.minimum(v0, self.ov[e, q] + 2.0), v0)
        e, j, kind, lane, s, v, v0 = (a[ok] for a in (e, j, kind, lane, s, v, v0))
        m = len(e)
        self.on[e, j], self.os[e, j], self.oy[e, j], self.ov[e, j] = True, s, (lane + 0.5) * LANE_W, v
        self.oa[e, j], self.okind[e, j], self.olane[e, j], self.ov0[e, j] = 0.0, kind, lane, v0
        self.oT[e, j] = np.where(kind == TRUCK, rng.uniform(1.3, 2.2, m), rng.uniform(0.9, 1.8, m))
        self.oL[e, j], self.oW[e, j] = LENGTH[kind], WIDTH[kind]
        self.opanic[e, j], self.owait[e, j] = 0.0, rng.uniform(0.0, 3.0, m)
        self.serial[e, j] = self.next_id + np.arange(m)
        self.next_id += m

    # ------------------------------------------------------------------------------------------ occupation des voies
    def _ego_cover(self) -> np.ndarray:
        """Voies où la carrosserie de l'agent dépasse de plus de 25 cm : [auxiliaire, droite, milieu, gauche]."""
        c = (np.arange(-1, 3) + 0.5) * LANE_W
        return np.abs(self.y[:, None] - c) < (LANE_W + EGO_W) / 2 - 0.25

    def _others_cover(self) -> np.ndarray:
        c = (np.arange(-1, 3) + 0.5) * LANE_W
        body = np.abs(self.oy[..., None] - c) < ((LANE_W + self.oW) / 2 - 0.3)[..., None]
        return (body | (self.olane[..., None] == np.arange(-1, 3))) & self.on[..., None]

    # ------------------------------------------------------------------------------------------ circulation
    def _traffic(self, dt: float):
        n, k = self.n, self.k
        cov = np.concatenate([self._others_cover(), self._ego_cover()[:, None]], 1)              # agent : dernier
        s = np.concatenate([self.os, self.s[:, None]], 1)
        v = np.concatenate([self.ov, self.v[:, None]], 1)
        L = np.concatenate([self.oL, np.full((n, 1), EGO_L, f32)], 1)
        ds = (s[:, None, :] - s[:, :k, None]).astype(f32)                                       # j devant i si > 0
        gap = ds - (L[:, None, :] + L[:, :k, None]) / 2
        share = (cov[:, :k, None, :] & cov[:, None, :, :]).any(-1)
        r, c = np.arange(n)[:, None], np.arange(k)[None]

        def ahead_in(mask):
            g = np.where(mask & (ds > 0), gap, 1e6)
            j = g.argmin(-1)
            return j, g[r, c, j], v[r, j]

        def behind_in(mask):
            g = np.where(mask & (ds <= 0), -ds - (L[:, None, :] + L[:, :k, None]) / 2, 1e6)
            g[r, c, c] = 1e6
            j = g.argmin(-1)
            return j, g[r, c, j], v[r, j]

        jl, g, vl = ahead_in(share)
        a = follow(self.ov, self.ov0, g, self.ov - vl, self.oT)
        self.forced = (jl == k) & (g < 200) & self.on                                          # freine à cause de l'agent
        self.forced_acc = np.where(self.forced, a, 0.0)
        # ne pas doubler par la droite : on cale sa vitesse sur la voiture plus lente de la voie de gauche
        left = np.take_along_axis(cov[:, None, :, :].repeat(k, 1), np.minimum(self.olane + 2, 3)[..., None, None], -1)[..., 0]
        left &= (self.olane + 1 < self.lanes[:, None])[..., None]
        _, gl, vll = ahead_in(left)
        slow_left = (vll < self.ov - 0.5) & (vll > 16.0) & (gl > 0)
        a = np.where(slow_left & (gl < 80), np.minimum(a, np.maximum(idm(self.ov, self.ov0, gl + 6.0, self.ov - vll, 0.6), -1.5)), a)
        # freinage brusque
        if self.cfg.panic > 0:
            start = self.on & (self.opanic <= 0) & (self.rng.random((n, k)) < self.cfg.panic * dt)
            self.opanic = np.where(start, self.rng.uniform(1.0, 3.0, (n, k)), np.maximum(self.opanic - dt, 0.0)).astype(f32)
        a = np.where(self.opanic > 0, np.minimum(a, -5.0), a)
        a = np.clip(a, -8.0, 1.6)

        # changements de voie (MOBIL) : une décision par seconde et par véhicule, hors manœuvre
        self.owait -= dt
        settled = np.abs(self.oy - (self.olane + 0.5) * LANE_W) < 0.2
        think = self.on & settled & (self.owait <= 0)
        if think.any():
            self.owait = np.where(think, self.rng.uniform(0.7, 1.6, (n, k)), self.owait).astype(f32)
            _, g0, v_front = ahead_in(share)
            best = follow(self.ov, self.ov0, g0, self.ov - v_front, self.oT)
            move = np.zeros((n, k), np.int64)
            # quelqu'un s'insère depuis la voie d'accélération : on se décale à gauche si on peut
            d_ego = self.s[:, None] - self.os
            best = best - 1.5 * ((self.y[:, None] < 0) & (self.olane == 0) & (d_ego > -15) & (d_ego < 90))
            for side in (1, -1):
                to = self.olane + side
                top = np.where(self.okind == TRUCK, 2, self.lanes[:, None])      # les camions restent sur les deux voies de droite
                legal = (to >= 0) & (to < np.minimum(top, self.lanes[:, None]))
                lane = np.take_along_axis(cov[:, None, :, :].repeat(k, 1), np.clip(to + 1, 0, 3)[..., None, None], -1)[..., 0]
                _, gf, vf = ahead_in(lane)
                _, gb, vb = behind_in(lane)
                a_new = follow(self.ov, self.ov0, gf, self.ov - vf, self.oT)
                a_back = follow(vb, np.maximum(vb, 30.0), gb, vb - self.ov, 1.0)
                safe = legal & (gf > 6.0) & (gb > 6.0) & (a_back > -2.0) & (a_new > -2.0)
                want = a_new > best + 0.25 if side == 1 else a_new > best - 0.25       # se rabattre dès que rien ne l'empêche
                move = np.where(think & safe & want & (move == 0), side, move)
            self.olane += move

        self.oa = np.where(self.on, a, 0.0).astype(f32)
        v_new = np.maximum(self.ov + self.oa * dt, 0.0)
        self.os += np.where(self.on, 0.5 * (self.ov + v_new) * dt, 0.0)
        self.ov = np.where(self.on, v_new, 0.0).astype(f32)
        aim = (self.olane + 0.5) * LANE_W
        self.oy = (self.oy + np.clip(aim - self.oy, -1.0 * dt, 1.0 * dt)).astype(f32)

    # ------------------------------------------------------------------------------------------ perception
    def neighbours(self, e):
        """Plus proche véhicule devant et derrière, dans la voie de droite, la sienne et celle de gauche.
        Retourne (indice, distance pare-chocs à pare-chocs, présent), chacun de forme (len(e), 3 voies, 2 sens)."""
        cov = self._others_cover()[e]
        lane = self.lane_of(self.y[e])
        ds = (self.os[e] - self.s[e][:, None]).astype(f32)
        gap = np.abs(ds) - (self.oL[e] + EGO_L) / 2
        r = np.arange(len(e))
        idx, dist, there = (np.zeros((len(e), 3, 2), t) for t in (np.int64, f32, bool))
        for q in range(3):
            l = lane + q - 1
            here = cov[r, :, np.clip(l + 1, 0, 3)] & ((l >= -1) & (l <= 2))[:, None]
            for d in range(2):
                g = np.where(here & ((ds > 0) if d == 0 else (ds <= 0)), gap, 1e6)
                j = g.argmin(1)
                idx[:, q, d], dist[:, q, d] = j, g[r, j]
                there[:, q, d] = g[r, j] < self.sight[e]
        return idx, dist, there

    def _second_left(self, e):
        """Plus proche véhicule devant et derrière dans la deuxième voie à notre gauche : (indice, distance, présent), (len(e), 2)."""
        lane, r = self.lane_of(self.y[e]) + 2, np.arange(len(e))
        here = self._others_cover()[e][r, :, np.clip(lane + 1, 0, 3)] & (lane < self.lanes[e])[:, None]
        ds = (self.os[e] - self.s[e][:, None]).astype(f32)
        gap = np.abs(ds) - (self.oL[e] + EGO_L) / 2
        idx, dist = np.zeros((len(e), 2), np.int64), np.zeros((len(e), 2), f32)
        for q, way in enumerate((ds > 0, ds <= 0)):
            g = np.where(here & way, gap, 1e6)
            idx[:, q] = g.argmin(1)
            dist[:, q] = g[r, idx[:, q]]
        return idx, dist, dist < self.sight[e][:, None]

    def _observe(self, e) -> np.ndarray:
        cfg, k = self.cfg, len(e)
        out = np.zeros((k, self.obs_dim), f32)
        sl, s, v = self.obs_slices, self.s[e], self.v[e]
        lane = self.lane_of(self.y[e])
        off = self.y[e] - (lane + 0.5) * LANE_W
        lim = self.limit(e)
        out[:, sl["ego"]] = np.stack([v / 40.0, (v - lim) / 10.0, off / 1.75, np.clip(self.psi[e] * v / 3.0, -2, 2),
                                      self.steer[e] / np.arctan(WHEELBASE * cfg.lat_accel / np.maximum(v * v, 25.0)),
                                      self.acc[e] / 5.0, self.prev_action[e, 0], self.prev_action[e, 1], self.grip[e]], 1)
        aux = self.aux(s, e)
        out[:, sl["lane"]] = np.stack([lane == -1, lane == 0, lane + 1 < self.lanes[e], (lane > 0) | ((lane == 0) & aux),
                                       (lane + 1) / 3.0], 1)
        to_end = np.where(s < self.entry_end[e], self.entry_end[e] - s, np.where(aux, self.exit_end[e] - s, 400.0))
        to_exit = self.exit_s[e] - s
        leave = to_exit < 2000.0
        out[:, sl["route"]] = np.stack([np.clip(to_end, 0, 400) / 400.0, leave, np.where(leave, np.clip(to_exit, -300, 2000) / 2000.0, 1.0),
                                        np.where(leave, np.exp(-np.clip(to_exit, 0, 2000) / 300.0), 0.0), self.sight[e] / 180.0], 1)
        ahead = s[:, None] + v[:, None] * np.array([0.1, 0.8, 2.0, 4.0])
        out[:, sl["bend"]] = self.curvature(ahead, e) * v[:, None] ** 2 / cfg.lat_accel
        j, d, there = self.neighbours(e)
        r = np.arange(k)[:, None, None]
        dv = self.ov[e][r, j] - v[:, None, None]
        if cfg.noise > 0:
            d = d * (1 + self.rng.normal(0, 0.02 * cfg.noise, d.shape))
            dv = dv + self.rng.normal(0, 0.3 * cfg.noise, dv.shape)
        close = np.stack([-dv[..., 0], dv[..., 1]], -1)                                       # vitesse de rapprochement
        ttc = np.where(close > 0.1, np.maximum(d, 0.0) / np.maximum(close, 0.1), 20.0)
        drift = (self.olane[e][r, j] + 0.5) * LANE_W - self.oy[e][r, j]
        feats = np.stack([there, np.where(there, np.clip(d, -20, 180) / 100.0, 1.8), np.where(there, dv / 15.0, 0.0),
                          np.where(there, np.exp(-np.clip(ttc, 0, 20) / 4.0), 0.0), there & (self.okind[e][r, j] == TRUCK),
                          np.where(there, np.clip(drift, -3.5, 3.5) / 3.5, 0.0)], -1)
        out[:, sl["cars"]] = feats.reshape(k, -1)
        if cfg.obs_near:
            out[:, sl["near"]] = np.where(there, np.clip(d / 8.0, -2, 2) / 2.0, 1.0).reshape(k, -1)
        if cfg.obs_far:
            j, d, there = self._second_left(e)
            dv = self.ov[e][np.arange(k)[:, None], j] - v[:, None]
            out[:, sl["far"]] = np.stack([there, np.where(there, np.clip(d / 8.0, -2, 2) / 2.0, 1.0), np.where(there, np.clip(d, 0, 60) / 60.0, 1.0),
                                          np.where(there, np.clip(dv / 15.0, -2, 2), 0.0)], -1).reshape(k, -1)
        return out

    def limit(self, e=slice(None)):
        """Vitesse limite : celle de l'autoroute, puis 90 km/h sur la voie de décélération."""
        return np.where((self.s[e] > self.exit_s[e]) & (self.y[e] < 0.0), np.minimum(self.vlim[e], 25.0), self.vlim[e])

    # ------------------------------------------------------------------------------------------ simulation
    def step(self, action: np.ndarray):
        cfg, n = self.cfg, self.n
        action = np.clip(np.asarray(action, f32), -1, 1)
        reward, reason = np.zeros(n, np.float64), np.full(n, RUNNING, np.int8)
        promise = self._promise() if cfg.w_lane > 0 else None
        for _ in range(cfg.action_repeat):
            live = reason == RUNNING
            r, why = self._step_once(action)
            reward += r * live / cfg.action_repeat
            reward += np.where(live & (why != RUNNING), self._final(why), 0.0)
            reason = np.where(live, why, reason)
        if promise is not None:
            reward += cfg.w_lane * (np.where((reason == RUNNING) | (reason == TIMEOUT) | ((reason == GOAL) & (self.goal_s < 1e8)), cfg.gamma * self._promise(), 0.0)
                                    - promise)              # une faute reprend tout ce que le potentiel avait donné
        change = (action - self.prev_action) ** 2
        reward -= cfg.w_comfort * change.sum(1) + cfg.w_steer * change[:, 0]
        self.prev_action = action
        self.ep_return += reward
        done = reason != RUNNING
        terminated = done & (reason != TIMEOUT) & ~((reason == GOAL) & (self.goal_s < 1e8))
        truncated = done & ~terminated
        obs = self._observe(np.arange(n))
        info: dict = {}
        idx = np.nonzero(done)[0]
        if len(idx):
            info.update(done_idx=idx, final_obs=obs[idx].copy(), ep_return=self.ep_return[idx].copy(), ep_length=self.t[idx].copy(),
                        ep_reason=reason[idx].copy(), ep_progress=np.clip(self.s[idx] / cfg.distance, 0, 1).astype(f32),
                        ep_mean_speed=(self.ep_v[idx] / np.maximum(self.t[idx], 1)).astype(f32), ep_passed=self.passed[idx].copy())
            self._reset_envs(idx)
            obs[idx] = self._observe(idx)
        return obs, reward.astype(f32), terminated, truncated, info

    def _final(self, why):
        cfg = self.cfg
        return np.where(why == GOAL, np.where(self.goal_s < 1e8, 0.0, cfg.r_goal), np.where(why == CRASH, cfg.r_crash,
                        np.where(why == TIMEOUT, 0.0, cfg.r_fault)))

    def _move(self, action, dt):
        """Vélo cinématique dans le repère de la route."""
        cfg = self.cfg
        v = self.v
        top = np.arctan(WHEELBASE * cfg.lat_accel * np.minimum(self.grip * 1.2, 1.0) / np.maximum(v * v, 1.0))
        aim = action[:, 0] * np.minimum(top, 0.5)
        self.steer = (self.steer + np.clip(aim - self.steer, -0.5 * dt, 0.5 * dt)).astype(f32)
        want = (action[:, 1] + 1) / 2 * 1.1 * self.vlim
        engine = 3.0 * np.clip(1.25 - v / 55.0, 0.2, 1.0)                                     # moins de reprise à haute vitesse
        acc = np.clip(cfg.speed_gain * (want - v), -cfg.max_brake * self.grip, engine)
        v_new = np.maximum(v + acc * dt, 0.0)
        vm = 0.5 * (v + v_new)
        beta = np.arctan(0.5 * np.tan(self.steer))
        ds = vm * np.cos(self.psi + beta) / (1 - self.curvature(self.s) * self.y) * dt
        self.y = (self.y + vm * np.sin(self.psi + beta) * dt).astype(f32)
        self.psi = (self.psi + vm / (0.5 * WHEELBASE) * np.sin(beta) * dt - self.curvature(self.s) * ds).astype(f32)
        self.s = self.s + ds
        self.v, self.acc = v_new.astype(f32), acc.astype(f32)

    def _step_once(self, action):
        cfg, n, dt = self.cfg, self.n, self.cfg.dt
        e = np.arange(n)
        ds_old = self.os - self.s[:, None]
        self._traffic(dt)
        self._move(action, dt)
        self.t += 1
        self.ep_v += self.v
        ds = self.os - self.s[:, None]
        dy = self.oy - self.y[:, None]
        self.on &= (ds < AHEAD) & (ds > -BEHIND)                       # véhicules sortis de la fenêtre
        crash = (self.on & (np.abs(ds) < (self.oL + EGO_L) / 2) & (np.abs(dy) < (self.oW + EGO_W) / 2)).any(1)
        right_edge = np.where(self.aux(self.s), -LANE_W, 0.0)
        off = (self.y - EGO_W / 2 < right_edge - 0.5) | (self.y + EGO_W / 2 > self.lanes * LANE_W + 0.4) | (np.abs(self.psi) > 0.8)

        # queue de poisson : on vient de se mettre devant quelqu'un, qui doit freiner fort
        cover = self._ego_cover()
        fresh = cover & ~self.cover
        fresh[:, 0] = False
        self.cover = cover
        self.cut_t = np.where(fresh.any(1), 0.0, self.cut_t + dt).astype(f32)
        cut = ((self.forced_acc < -3.5) & self.forced).any(1) & (self.cut_t < 3.0)
        rear = np.where(self.on & (ds <= 0) & (self._others_cover() & cover[:, None, :]).any(-1), -ds - (self.oL + EGO_L) / 2, 1e6).min(1)
        cut |= fresh.any(1) & (rear < 0.2 * self.v)                    # rabattu au ras du pare-chocs
        if cfg.strict and fresh.any():
            oc = self._others_cover()
            behind = self.on & (ds <= 0) & (oc & fresh[:, None, :]).any(-1)
            gap = np.where(behind, -ds - (self.oL + EGO_L) / 2, 1e6)
            dv = np.maximum(self.ov - self.v[:, None], 0.0)
            need = dv ** 2 / (2 * np.maximum(gap - 2.0 - 0.3 * self.ov, 0.1))
            cut |= (behind & ((need > 2.0) | (gap < 0.35 * self.ov))).any(1)

        # dépassement par la droite d'une voiture qui roule normalement
        crossed = self.on & (ds_old > 0) & (ds <= 0)
        lefty = crossed & (dy > 2.0) & (self.v[:, None] - self.ov > 2.5) & (self.ov > 16.7) & (self.oa > -1.5)
        under = lefty.any(1) & (self.y > 0.0)
        self.passed += (crossed & (dy < -2.0)).sum(1) - (self.on & (ds_old <= 0) & (ds > 0) & (dy < -2.0)).sum(1)

        past = self.s > self.exit_end
        left_road = past & (self.y < -EGO_W / 2 + 0.3)
        goal = (self.s >= self.goal_s) | left_road
        off &= ~left_road
        missed = past & ~goal

        # récompense de conduite
        lim = self.limit()
        j, d, there = self.neighbours(e)
        r = np.arange(n)
        head = np.where(there[:, 1, 0], np.maximum(d[:, 1, 0], 0.0) / np.maximum(self.v, 5.0), 9.0)
        lane = self.lane_of(self.y)
        centre = np.abs(self.y - (lane + 0.5) * LANE_W) / 1.75
        vr = self.ov[r, j[:, 0, 0]]
        far = np.where(there[:, 0, 0], np.maximum(d[:, 0, 0], 0.0) / np.maximum(self.v - vr, 0.5), 60.0)      # avant de rattraper celle de droite
        room = (lane > 0) & (far > 10.0) & (~there[:, 0, 0] | (d[:, 0, 0] > 40.0)) & (~there[:, 0, 1] | (d[:, 0, 1] > 20.0))
        reward = (cfg.w_progress * np.clip((np.minimum(self.v, lim) - V_SLOW) / (36.1 - V_SLOW), 0.0, 1.0) - cfg.w_overspeed * np.maximum(self.v - lim - 0.5, 0.0)
                  - cfg.w_keep_right * room - cfg.w_headway * np.maximum(1 - head / 2.0, 0.0) ** 2
                  - cfg.w_center * np.minimum(centre, 1.0) ** 2 - cfg.w_change * cfg.action_repeat * fresh.any(1))

        reason = np.full(n, RUNNING, np.int8)
        for flag, code in ((self.t >= self.max_steps, TIMEOUT), (goal, GOAL), (missed, MISSED_EXIT), (under, UNDERTAKE), (cut, CUT_IN),
                           (off, OFFROAD), (crash, CRASH)):
            reason[flag] = code
        born = np.nonzero(self.rng.random(n) < 1.5 * dt)[0]            # nouveaux véhicules, aux bords de la fenêtre
        if len(born):
            self._spawn(born, first=False)
        return reward, reason


class ScriptedDriver:
    """Conducteurs programmés, pour vérifier la récompense et servir de repères.

    « suit » : ne double jamais ; « prudent » : double quand la fenêtre est bonne, puis se rabat ;
    « fonceur » : déboîte dès qu'il est gêné, sans regarder derrière.
    """

    def __init__(self, env: HighwayEnv, style: str = "prudent"):
        self.env, self.style = env, style
        self.lane = None

    def __call__(self, obs):
        env, e = self.env, np.arange(self.env.n)
        now = env.lane_of(env.y)
        if self.lane is None:
            self.lane = now.copy()
        fresh = env.t == 0
        self.lane[fresh] = now[fresh]
        j, d, there = env.neighbours(e)
        r = e[:, None, None]
        v, vo = env.v, env.ov[r, j]
        settled = np.abs(env.y - (self.lane + 0.5) * LANE_W) < 0.5
        lim = env.limit()
        blocked = there[:, 1, 0] & (vo[:, 1, 0] < lim - 2.0) & (d[:, 1, 0] < 30 + 2.5 * v)

        def window(q):
            """Place dans la voie q (0 à droite, 2 à gauche) : personne n'arrive trop vite derrière, ni trop près devant."""
            dvb = np.maximum(vo[:, q, 1] - v, 0.0)
            db = d[:, q, 1] - 2.5 * dvb                               # où elle sera quand on franchira la ligne
            back = ~there[:, q, 1] | ((db > 0.5 * vo[:, q, 1]) & (dvb ** 2 / (2 * np.maximum(db - 2 - 0.3 * vo[:, q, 1], 0.1)) < 1.0))
            dvf = np.maximum(v - vo[:, q, 0], 0.0)
            front = ~there[:, q, 0] | (d[:, q, 0] > 12 + 0.6 * v + dvf ** 2 / 4)
            return back & front
        exiting = env.exit_s - env.s < 900.0
        entering = now == -1
        up = settled & (now + 1 < env.lanes) & (entering & (env.s < env.entry_end) | (blocked & (now >= 0) & ~exiting & (self.style != "suit")))
        if self.style != "fonceur":
            up &= window(2) & (entering | ~there[:, 2, 0] | (vo[:, 2, 0] > vo[:, 1, 0] + 1.0) | (d[:, 2, 0] > 120))
        faster_right = ~there[:, 0, 0] | (np.maximum(d[:, 0, 0], 0) / np.maximum(v - vo[:, 0, 0], 0.5) > 14.0)
        down = settled & (now > 0) & window(0) & (faster_right | exiting) & ~up
        down |= settled & (now == 0) & (env.s > env.exit_s + 5) & (env.s < env.exit_end)
        self.lane = np.where(up, now + 1, np.where(down, now - 1, self.lane))
        # volant : rejoindre le centre de la voie voulue, en suivant la courbe
        err = (self.lane + 0.5) * LANE_W - env.y
        lat = np.clip(0.35 * err, -0.9, 0.9) - env.v * env.psi
        a0 = (env.curvature(env.s + 0.1 * v) * v ** 2 + 1.1 * lat) / env.cfg.lat_accel
        # vitesse : IDM derrière la voiture de devant (et celle de la voie visée), sans doubler par la droite
        a = np.where(there[:, 1, 0], follow(v, lim, d[:, 1, 0], v - vo[:, 1, 0], 1.5), 1.4 * (1 - (v / lim) ** 4))
        changing = ~settled & (self.lane > now)
        a = np.where(changing & there[:, 2, 0], np.minimum(a, follow(v, lim, d[:, 2, 0], v - vo[:, 2, 0], 1.0)), a)
        slow_left = there[:, 2, 0] & (vo[:, 2, 0] < v - 0.5) & (vo[:, 2, 0] > 16) & (now >= 0)
        a = np.where(slow_left, np.minimum(a, idm(v, lim, d[:, 2, 0] + 4, v - vo[:, 2, 0], 0.8)), a)
        stuck = entering & (env.s < env.entry_end) & ~settled.__invert__()
        a = np.where(stuck, np.minimum(a, idm(v, lim, env.entry_end - env.s, v, 0.3)), a)
        a1 = 2 * (v + a / env.cfg.speed_gain) / (1.1 * env.vlim) - 1
        return np.clip(np.stack([a0, a1], 1), -1, 1).astype(f32)
