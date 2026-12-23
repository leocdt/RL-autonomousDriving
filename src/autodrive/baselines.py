"""Contrôleur classique de référence (pure pursuit + régulation de vitesse).

Il utilise exactement la même observation que l'agent RL. Deux usages :
- vérifier que l'environnement est solvable (test automatique) ;
- servir de point de comparaison (RL contre contrôle classique).
"""
from __future__ import annotations

import numpy as np

from .sim.vehicle import VehicleParams, max_steer_at


class PurePursuit:
    def __init__(self, env, speed_factor: float = 0.95):
        self.sl = env.obs_slices
        self.K = len(env.cfg.preview_dists)
        self.dists = np.array(env.cfg.preview_dists)
        self.veh: VehicleParams = env.veh
        self.speed_factor = speed_factor

    def __call__(self, obs: np.ndarray) -> np.ndarray:
        sl, K = self.sl, self.K
        v = obs[:, sl["ego"]][:, 0] * 20.0
        pxy = obs[:, sl["preview_xy"]] * 50.0
        ex, ey = pxy[:, :K], pxy[:, K:]
        look = np.clip(3.0 + 0.6 * v, 5.0, 27.0)
        k = np.abs(self.dists[None] - look[:, None]).argmin(1)
        r = np.arange(len(obs))
        lx, ly = ex[r, k], ey[r, k]
        delta = np.arctan2(2 * self.veh.wheelbase * ly, lx ** 2 + ly ** 2)
        a_steer = np.clip(delta / max_steer_at(v, self.veh), -1, 1)
        v_target = obs[:, sl["speed"]][:, 1] * 20.0 * self.speed_factor
        a_long = np.clip(0.6 * (v_target - v), -1, 1)
        return np.stack([a_steer, a_long], 1).astype(np.float32)


class RuleBasedDriver(PurePursuit):
    """Expert à règles : pure pursuit + IDM vers l'obstacle le plus contraignant.

    Obstacles virtuels : véhicule devant, ligne d'arrêt (feu rouge, orange si on peut s'arrêter,
    stop pas encore marqué), passage piéton occupé. Sert de référence « conducteur prudent » et de
    garde-fou : si lui n'y arrive pas, une règle de l'environnement est injouable.
    """

    def __call__(self, obs: np.ndarray) -> np.ndarray:
        from .sim.drive_env import NO_EVENT
        from .sim.traffic import idm_accel

        act = super().__call__(obs)
        sl = self.sl
        v = obs[:, sl["ego"]][:, 0] * 20.0
        v0 = np.maximum(obs[:, sl["speed"]][:, 1] * 20.0 * self.speed_factor, 0.5)
        st = obs[:, sl["stop"]]
        d_stop = st[:, 0] * NO_EVENT
        is_light, yellow, red, is_stop, stop_ok = st[:, 1] > 0.5, st[:, 3] > 0.5, st[:, 4] > 0.5, st[:, 5] > 0.5, st[:, 6] > 0.5
        # orange : on s'arrête si c'est possible à 5 m/s² ; sinon on passe (la ligne est franchie avant le rouge)
        must_stop = (is_light & (red | (yellow & (d_stop > v ** 2 / (2 * 5.0))))) | (is_stop & ~stop_ok)
        cw = obs[:, sl["cw"]]
        busy = cw[:, 1] > 0.5
        d_cw = cw[:, 0] * NO_EVENT
        ld = obs[:, sl["lead"]]
        lead_ok = ld[:, 3] > 0.5

        a = idm_accel(v, v0, np.full_like(v, 1e4), np.zeros_like(v))
        a = np.where(lead_ok, np.minimum(a, idm_accel(v, v0, ld[:, 0] * NO_EVENT, ld[:, 2] * 20.0)), a)
        a = np.where(must_stop, np.minimum(a, idm_accel(v, v0, d_stop + 1.0, v)), a)
        a = np.where(busy, np.minimum(a, idm_accel(v, v0, d_cw + 1.0, v)), a)
        if "hazard" in sl:                                 # enfant ou animal sur le chemin : freinage d'urgence
            hz = obs[:, sl["hazard"]]
            a = np.where((hz[:, 0] > 0.5) & (hz[:, 5] > 0.5), -self.veh.max_brake, a)
        if "cross" in sl:                                  # route prioritaire : n'y aller que si la voie reste libre assez longtemps
            x = obs[:, sl["cross"]]
            to_go = np.minimum(x[:, -1] * 30.0 - 4.6, 20.0)              # distance pour dégager
            need = (-v + np.sqrt(v ** 2 + 2 * 2.5 * np.maximum(to_go, 0.0))) / 2.5 + 1.0
            t = np.where(x[:, [0, 6, 12]] > 0.5, -4.0 * np.log(np.maximum(x[:, [4, 10, 16]], 1e-9)), 1e3).min(1)
            d_zone = -4.0 * np.log(np.maximum(x[:, -3], 1e-9))
            wait = (x[:, -1] > 0) & (x[:, -2] < 0.5) & (t < need)
            a = np.where(wait, np.minimum(a, idm_accel(v, v0, np.maximum(d_zone, 0.05), v)), a)
            unsure = (x[:, -1] > 0) & (x[:, -2] < 0.5) & (d_zone > 2.0) & (v > 3.5) & (d_zone < 14.0)      # avancer au pas pour voir
            a = np.where(unsure, np.minimum(a, -1.5), a)
        act[:, 1] = np.clip(np.where(a >= 0, a / self.veh.max_accel, a / self.veh.max_brake), -1, 1)
        return act
