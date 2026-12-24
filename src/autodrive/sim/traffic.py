"""Trafic scripté (modèle IDM) : des véhicules qui roulent devant la voiture, sur son itinéraire.

Chaque véhicule respecte les feux, les stops et les piétons. Il suit son prédécesseur avec l'IDM
(Intelligent Driver Model, Treiber et al. 2000), le modèle de référence en simulation de trafic,
puis quitte l'itinéraire à un carrefour (il tourne ailleurs).
"""
from __future__ import annotations

import numpy as np

from ..world.pool import C_S, E_APPR, E_KIND, E_S, A_CYCLE, A_G0, A_G1, A_OFFSET
from ..world.routes import ROUTE_STEP, RH, RJUNC, RS, RVADV, RX, RY
from ..world.rules import LIGHT, STOP_SIGN, light_state

f32 = np.float32
CAR_LEN = 4.6
IDM_A, IDM_B, IDM_S0, IDM_T = 1.5, 2.0, 2.0, 1.2
BRAKE_LIGHT = -0.8                  # feux stop allumés sous cette accélération (m/s²), ou à l'arrêt


def idm_accel(v, v0, gap, dv):
    """Accélération IDM ; gap = distance libre au prochain obstacle, dv = v - v_obstacle."""
    s_star = IDM_S0 + v * IDM_T + v * dv / (2 * np.sqrt(IDM_A * IDM_B))
    s_star = np.maximum(s_star, IDM_S0 * 0.5)
    return IDM_A * (1 - (v / np.maximum(v0, 0.5)) ** 4 - (s_star / np.maximum(gap, 0.1)) ** 2)


class LeadTraffic:
    def __init__(self, n: int, k: int = 3):
        self.n, self.k = n, k
        self.active = np.zeros((n, k), bool)
        self.s = np.zeros((n, k), f32)
        self.v = np.zeros((n, k), f32)
        self.vfac = np.ones((n, k), f32)
        self.exit_s = np.zeros((n, k), f32)
        self.stop_ptr = np.zeros((n, k), np.int64)
        self.stop_ok = np.zeros((n, k), bool)
        self.stop_wait = np.zeros((n, k), f32)
        self.stop_hold = np.ones((n, k), f32)       # temps d'arrêt à la ligne d'un stop avant de repartir (s)
        self.cw_ptr = np.zeros((n, k), np.int64)
        self.target = np.zeros(n, np.int64)
        self.x = np.full((n, k), 1e6, f32)
        self.y = np.full((n, k), 1e6, f32)
        self.h = np.zeros((n, k), f32)
        self.slowing = np.zeros((n, k), bool)       # feux stop allumés
        self.panic = np.zeros((n, k), f32)          # arrêt brusque en cours : temps restant (s)

    def clear(self, e):
        self.active[e] = False
        self.x[e] = 1e6
        self.y[e] = 1e6

    # ------------------------------------------------------------------------------------------
    def spawn(self, env, e: int, s_new: float, rng) -> bool:
        free = np.nonzero(~self.active[e])[0]
        if not len(free):
            return False
        j = free[0]
        route = env.pool.route(int(env.route_k[e]))
        i = min(int(s_new / ROUTE_STEP), len(route) - 1)
        self.active[e, j] = True
        self.s[e, j] = s_new
        self.vfac[e, j] = rng.uniform(0.8, 1.05)
        self.v[e, j] = route[i, RVADV] * rng.uniform(0.5, 1.0)
        # sortie de l'itinéraire : au milieu d'un des prochains carrefours, sinon fin d'itinéraire
        target = min(i + int(rng.uniform(60, 400) / ROUTE_STEP), len(route) - 1)
        junc = np.nonzero(route[target:, RJUNC] > 0.5)[0]
        self.exit_s[e, j] = route[target + junc[min(8, len(junc) - 1)], RS] if len(junc) else route[-1, RS] + 50
        stops = env.pool.stops(int(env.route_k[e]))
        self.stop_ptr[e, j] = int(np.searchsorted(stops[:, E_S], s_new + CAR_LEN / 2)) if len(stops) else 0
        cws = env.pool.crosswalk_events(int(env.route_k[e]))
        self.cw_ptr[e, j] = int(np.searchsorted(cws[:, C_S], s_new + CAR_LEN / 2)) if len(cws) else 0
        self.stop_ok[e, j] = False
        self.stop_wait[e, j] = 0.0
        self.panic[e, j] = 0.0
        if env.cfg.stop_hold > 1.0:                 # elle aussi attend que la voie se libère
            self.stop_hold[e, j] = rng.uniform(1.0, env.cfg.stop_hold)
        return True

    def spawn_initial(self, env, e_idx: np.ndarray, rng):
        cfg = env.cfg
        for e in e_idx:
            self.clear(e)
            if rng.random() >= cfg.traffic_prob:
                self.target[e] = 0
                continue
            self.target[e] = int(rng.integers(1, cfg.traffic_max + 1))
            tight = cfg.traffic_tight > 0 and rng.random() < cfg.traffic_tight
            s = float(env.s[e]) + (rng.uniform(9, 30) if tight else rng.uniform(12, 50))
            for _ in range(self.target[e]):
                if s > float(env.rtotal[e]) - 30:
                    break
                self.spawn(env, e, s, rng)
                s += rng.uniform(7, 16) if tight else rng.uniform(20, 70)

    def maybe_respawn(self, env, rng, dt):
        need = (self.active.sum(1) < self.target) & (rng.random(self.n) < 0.2 * dt)
        for e in np.nonzero(need)[0]:
            s_new = float(env.s[e]) + rng.uniform(70, 150)
            if s_new > float(env.rtotal[e]) - 40:
                continue
            if np.any(self.active[e] & (np.abs(self.s[e] - s_new) < 25)):
                continue
            self.spawn(env, e, s_new, rng)

    # ------------------------------------------------------------------------------------------
    def update(self, env, dt: float, t_light: np.ndarray, ped_busy_rows: np.ndarray):
        """ped_busy_rows : (n, m_peds) lignes cw_tbl occupées (-1 sinon)."""
        act = self.active
        if not act.any():
            return
        n, k = self.n, self.k
        pool = env.pool
        roff, rlen = env.roff[:, None], env.rlen[:, None]
        idx = np.clip((self.s / ROUTE_STEP).astype(np.int64), 0, rlen - 1)
        v0 = pool.route_flat[roff + idx, RVADV] * self.vfac
        front = self.s + CAR_LEN / 2

        # 1) prédécesseur (autre véhicule du trafic, devant sur l'itinéraire)
        ds = self.s[:, None, :] - self.s[:, :, None]                        # (n, i, j) = s_j - s_i
        ahead = act[:, None, :] & (ds > 0)
        ds = np.where(ahead, ds, np.inf)
        jlead = ds.argmin(-1)
        gap_lead = np.take_along_axis(ds, jlead[..., None], -1)[..., 0] - CAR_LEN
        v_lead = np.take_along_axis(self.v, jlead, 1)
        a = idm_accel(self.v, v0, np.where(np.isfinite(gap_lead), gap_lead, 1e4),
                      np.where(np.isfinite(gap_lead), self.v - v_lead, 0.0))

        # 2) ligne d'arrêt (feu rouge / orange si on peut s'arrêter / stop non marqué)
        scnt = env.stop_cnt_e[:, None]
        valid = self.stop_ptr < scnt
        row = np.minimum(env.stop_off_e[:, None] + np.minimum(self.stop_ptr, np.maximum(scnt - 1, 0)), len(env.stop_tbl) - 1)
        st = env.stop_tbl[row]
        gap_stop = st[..., E_S] - front - 0.5
        kind = st[..., E_KIND].astype(np.int64)
        appr = env.appr_tbl[st[..., E_APPR].astype(np.int64)]
        light = light_state(appr[..., A_CYCLE], appr[..., A_OFFSET], appr[..., A_G0], appr[..., A_G1],
                            t_light[:, None])
        if not env.cfg.lights:
            light = np.zeros_like(light)
        can_stop = gap_stop > self.v ** 2 / (2 * 5.0)
        must_stop = valid & (((kind == LIGHT) & ((light == 2) | ((light == 1) & can_stop))) |
                             ((kind == STOP_SIGN) & env.cfg.stop_signs & ~self.stop_ok))
        a = np.where(must_stop, np.minimum(a, idm_accel(self.v, v0, gap_stop, self.v)), a)
        at_line = valid & (kind == STOP_SIGN) & (gap_stop < 3.0) & (self.v < 0.3)
        self.stop_wait = np.where(at_line, self.stop_wait + dt, self.stop_wait)
        self.stop_ok |= self.stop_wait > self.stop_hold

        # 3) passage piéton occupé
        ccnt = env.cw_cnt_e[:, None]
        cvalid = self.cw_ptr < ccnt
        crow = np.minimum(env.cw_off_e[:, None] + np.minimum(self.cw_ptr, np.maximum(ccnt - 1, 0)), len(env.cw_tbl) - 1)
        busy = cvalid & (crow[:, :, None] == ped_busy_rows[:, None, :]).any(-1)
        gap_cw = env.cw_tbl[crow, C_S] - 1.5 - front - 1.0
        a = np.where(busy & (gap_cw > -1.0), np.minimum(a, idm_accel(self.v, v0, gap_cw, self.v)), a)

        # 4) arrêt brusque (la voiture de devant pile, puis reste arrêtée un moment)
        if env.cfg.lead_panic > 0:
            start = act & (self.panic <= 0) & (env.rng.random((n, k)) < env.cfg.lead_panic * dt)
            hold = env.rng.uniform(2.0, 14.0, (n, k))
            self.panic = np.where(start, hold, np.maximum(self.panic - dt, 0.0)).astype(f32)
            a = np.where(self.panic > 0, -6.5, a)
        a = np.clip(a, -9.0, IDM_A)
        self.slowing = act & ((a < BRAKE_LIGHT) | (self.v < 0.3))
        self.v = np.where(act, np.maximum(self.v + a * dt, 0.0), 0.0).astype(f32)
        self.s = np.where(act, self.s + self.v * dt, self.s).astype(f32)

        front = self.s + CAR_LEN / 2
        passed = valid & (front > st[..., E_S] + 0.5)
        self.stop_ptr += passed
        self.stop_ok &= ~passed
        self.stop_wait = np.where(passed, 0.0, self.stop_wait)
        self.cw_ptr += cvalid & (front > env.cw_tbl[crow, C_S] + 1.5)

        self.active &= (self.s < self.exit_s) & (self.s < env.rtotal[:, None] - 3.0)
        self._positions(env)

    def _positions(self, env):
        idx = np.clip((self.s / ROUTE_STEP).astype(np.int64), 0, env.rlen[:, None] - 1)
        p = env.pool.route_flat[env.roff[:, None] + idx]
        self.x = np.where(self.active, p[..., RX], 1e6).astype(f32)
        self.y = np.where(self.active, p[..., RY], 1e6).astype(f32)
        self.h = p[..., RH].astype(f32)


class Oncoming:
    """Voitures en sens inverse, sur la voie d'en face (entraînement) : rouler à gauche a un risque.

    Elles suivent l'itinéraire de l'agent à l'envers, disparaissent aux carrefours et freinent devant un
    imprévu. L'agent les voit au lidar, plus deux entrées (bloc « hazard ») : proximité et vitesse.
    """

    def __init__(self, n: int, k: int = 3):
        self.n, self.k = n, k
        self.active = np.zeros((n, k), bool)
        self.s = np.zeros((n, k), f32)
        self.v = np.zeros((n, k), f32)
        self.x = np.full((n, k), 1e6, f32)
        self.y = np.full((n, k), 1e6, f32)
        self.h = np.zeros((n, k), f32)
        self.flow = np.zeros(n, f32)              # apparitions par seconde, propre à chaque épisode

    def reset(self, env, e):
        self.active[e] = False
        self.x[e] = self.y[e] = 1e6
        busy = env.rng.random(len(e)) < env.cfg.oncoming
        self.flow[e] = np.where(busy, env.rng.uniform(0.1, 0.6, len(e)), 0.0)

    def update(self, env, dt: float):
        if env.cfg.oncoming <= 0:
            return
        rng, pool = env.rng, env.pool
        for e in np.nonzero(rng.random(self.n) < self.flow * dt)[0]:
            free = np.nonzero(~self.active[e])[0]
            s = float(env.s[e]) + rng.uniform(45.0, 110.0)
            if not len(free) or s > float(env.rtotal[e]) - 5.0 or np.any(self.active[e] & (np.abs(self.s[e] - s) < 15.0)):
                continue
            i = min(int(s / ROUTE_STEP), int(env.rlen[e]) - 1)
            p = pool.route_flat[env.roff[e] + i]
            if p[RJUNC] < 0.5:
                self.active[e, free[0]], self.s[e, free[0]] = True, s
                self.v[e, free[0]] = p[RVADV] * rng.uniform(0.6, 1.0)
        if not self.active.any():
            return
        idx = np.clip((self.s / ROUTE_STEP).astype(np.int64), 0, env.rlen[:, None] - 1)
        p = pool.route_flat[env.roff[:, None] + idx]
        a = np.clip(0.6 * (0.9 * p[..., RVADV] - self.v), -2.0, 1.5)
        hz = env.hazards
        d = self.s - CAR_LEN / 2 - hz.s[:, None]                          # imprévu devant elles
        stop = (hz.state[:, None] == 2) & (d > -1.0) & (d < 45.0)
        a = np.where(stop, -self.v ** 2 / (2 * np.maximum(d - 2.0, 0.5)), a)
        self.v = np.clip(self.v + np.maximum(a, -8.0) * dt, 0.0, 30.0).astype(f32)
        self.s = (self.s - self.v * dt).astype(f32)
        self.active &= (self.s > env.s[:, None] - 20.0) & (self.s > 1.0) & (p[..., RJUNC] < 0.5)
        idx = np.clip((self.s / ROUTE_STEP).astype(np.int64), 0, env.rlen[:, None] - 1)
        p = pool.route_flat[env.roff[:, None] + idx]
        self.x = np.where(self.active, p[..., RX] - np.sin(p[..., RH]) * 3.5, 1e6).astype(f32)
        self.y = np.where(self.active, p[..., RY] + np.cos(p[..., RH]) * 3.5, 1e6).astype(f32)
        self.h = (p[..., RH] + np.pi).astype(f32)

    def nearest(self, env):
        """(distance pare-chocs à pare-chocs, vitesse) de la prochaine voiture d'en face ; 1e3 s'il n'y en a pas."""
        gap = np.where(self.active & (self.s > env.s[:, None] - CAR_LEN), self.s - env.s[:, None] - CAR_LEN, 1e3)
        j = gap.argmin(1)
        r = np.arange(self.n)
        return gap[r, j], np.where(gap[r, j] < 1e3, self.v[r, j], 0.0)
