"""Carrefours sans feux : les voitures de la route prioritaire, que l'agent doit laisser passer.

Quand l'agent approche d'un stop ou d'un « cédez le passage », des voitures arrivent de gauche et de droite sur la
route prioritaire, à des intervalles tirés au hasard. Elles ne s'arrêtent pas pour lui. S'il s'engage trop tôt, la
première gênée freine ; si elle doit freiner plus fort que `cross_brake`, c'est un refus de priorité.

Rien ne dit à l'agent quand passer : il voit les voitures (position, vitesse, temps avant le croisement), sauf celles
que cache un bâtiment, et doit juger lui-même si l'intervalle suffit. Il peut s'avancer un peu pour mieux voir.
"""
from __future__ import annotations

import hashlib
import math
import os
import pickle

import numpy as np
from numba import njit

from ..world.pool import DEFAULT_CACHE, E_APPR, E_KIND, E_S, MapPool
from ..world.roadnet import resample
from ..world.routes import RH, RS, RX, RY, connector, lane_polyline
from ..world.rules import STOP_SIGN, TURN, YIELD, main_roads

f32 = np.float32
CAR_LEN, HALF = 4.6, 2.3
STEP = 0.5                          # pas des trajectoires (m)
UP, DOWN = 100.0, 45.0              # longueur de voie simulée avant et après le carrefour (m)
NEAR = 2.3                          # deux trajectoires plus proches que ça se gênent (m)
STREAMS, SLOTS = 6, 8               # trajectoires par carrefour (deux branches prioritaires, trois sorties chacune), voitures simultanées
ACTIVE_AT = 75.0                    # la circulation du carrefour démarre à cette distance de la ligne (m)
SEEN = 3                            # voitures décrites à l'agent
OBS = SEEN * 6 + 5
TABLE_VERSION = 2


def _tail(p: np.ndarray, length: float, head: bool = False) -> np.ndarray:
    n = int(length / 0.5) + 1
    return p[:n] if head else p[-n:]


class CrossTables:
    """Pour chaque stop ou cédez-le-passage de chaque itinéraire : les trajectoires prioritaires qui croisent la nôtre."""

    def __init__(self, pool: MapPool, cache: bool = True):
        key = hashlib.sha1(repr((TABLE_VERSION, pool.seeds, pool.res, len(pool.stop_tbl), len(pool.route_flat),
                                 float(pool.stop_tbl.sum()))).encode()).hexdigest()[:16]
        path = DEFAULT_CACHE / f"cross_{key}.pkl"
        if cache and path.exists():
            with open(path, "rb") as f:
                self.__dict__.update(pickle.load(f))
            return
        self._build(pool)
        if cache:
            path.parent.mkdir(parents=True, exist_ok=True)
            tmp = path.with_suffix(f".{os.getpid()}.tmp")
            with open(tmp, "wb") as f:
                pickle.dump(self.__dict__, f, protocol=pickle.HIGHEST_PROTOCOL)
            tmp.rename(path)

    def _build(self, pool: MapPool):
        n_ev = len(pool.stop_tbl)
        self.n = np.zeros(n_ev, np.int64)                             # nombre de trajectoires (0 : pas un carrefour à priorité)
        self.off = np.zeros((n_ev, STREAMS), np.int64)
        self.len = np.zeros((n_ev, STREAMS), np.int64)                # en points
        self.origin = np.zeros((n_ev, STREAMS), np.int64)             # même branche d'arrivée = même file
        self.roads = np.full((n_ev, STREAMS, 2), -1, np.int64)        # rues d'arrivée et de sortie
        self.node = np.full(n_ev, -1, np.int64)
        self.weight = np.zeros((n_ev, STREAMS), f32)
        self.enter = np.zeros((n_ev, STREAMS), f32)                   # abscisse, sur la trajectoire, où commence la gêne
        self.leave = np.zeros((n_ev, STREAMS), f32)
        self.turn = np.zeros((n_ev, STREAMS), f32)                    # fin de la voie d'arrivée
        self.vmax = np.zeros((n_ev, STREAMS), f32)
        self.start = np.zeros(n_ev, f32)                              # abscisse de l'agent : début et fin du croisement
        self.end = np.zeros(n_ev, f32)
        rows, total, cache = [], 0, {}
        for k in range(pool.n_routes):
            m, path = int(pool.route_map[k]), pool.route_paths[k]
            net, rules = pool.nets[m], pool.rules[m]
            for ev in range(pool.stop_off[k], pool.stop_off[k] + pool.stop_cnt[k]):
                if int(pool.stop_tbl[ev, E_KIND]) not in (STOP_SIGN, YIELD, TURN):
                    continue
                a = rules.approaches[int(pool.stop_tbl[ev, E_APPR]) - int(pool.appr_off[m])]
                main = main_roads(net, rules, a.node)
                i = next((j for j in range(1, len(path) - 1) if path[j] == a.node and net.road_between(path[j - 1], path[j]) == a.road), -1)
                if len(main) < 2 or i < 0:
                    continue
                r = pool.route(k)
                s0 = float(pool.stop_tbl[ev, E_S])
                own = r[(r[:, RS] > s0 - 1.0) & (r[:, RS] < s0 + 60.0)]
                key = (m, a.node, a.road, path[i + 1])
                if key not in cache:
                    cache[key] = self._streams(net, a.node, main)
                first, last, q = np.inf, -np.inf, 0
                self.node[ev] = a.node
                for pts, origin, straight, turn, v, roads, left in cache[key]:
                    if a.kind == TURN and (roads[0] == a.road or left):
                        continue                                  # on ne cède qu'à ceux d'en face, sauf s'ils tournent à gauche aussi
                    d = np.hypot(pts[:, None, 0] - own[None, :, RX], pts[:, None, 1] - own[None, :, RY])
                    hit = d < NEAR
                    if q == STREAMS or not hit.any():
                        continue
                    on, at = np.nonzero(hit.any(1))[0], np.nonzero(hit.any(0))[0]
                    h = np.gradient(pts, axis=0)
                    h = np.arctan2(h[:, 1], h[:, 0])
                    j = d.argmin(1)
                    along = np.where((d.min(1) < 1.2) & (np.cos(h - own[j, RH]) > 0.8), own[j, RS], -1.0)
                    merge = (along > 0).sum() > 10                     # elle finit dans notre voie : on s'insère devant elle
                    first = min(first, float(own[at[0], RS]))
                    last = max(last, float(along[along > 0].min()) + 8.0 if merge else float(own[at[-1], RS]))
                    self.off[ev, q], self.len[ev, q], self.origin[ev, q] = total, len(pts), origin
                    self.weight[ev, q] = 0.8 if straight else 0.2
                    self.roads[ev, q] = roads
                    self.enter[ev, q], self.leave[ev, q] = on[0] * STEP, on[-1] * STEP
                    self.turn[ev, q], self.vmax[ev, q] = turn, v
                    rows.append(np.stack([pts[:, 0], pts[:, 1], h, along], 1).astype(f32))
                    total += len(pts)
                    q += 1
                self.n[ev], self.start[ev], self.end[ev] = q, first if q else 0.0, last if q else 0.0
        self.pts = np.concatenate(rows) if rows else np.zeros((1, 4), f32)

    @staticmethod
    def _streams(net, node, main):
        out = []
        for o, ri in enumerate(main):
            try:
                lane = lane_polyline(net, ri, net.roads[ri].other(node))
            except ValueError:
                continue
            for ro in net.incident(node):
                if ro == ri:
                    continue
                try:
                    exit_ = lane_polyline(net, ro, node)
                except ValueError:
                    continue
                up = _tail(lane, UP)
                pts = resample(np.concatenate([up, connector(lane, exit_)[1:-1], _tail(exit_, DOWN, head=True)]), STEP)
                turn = float(np.linalg.norm(np.diff(up, axis=0), axis=1).sum())
                out.append((pts, o, ro in main, turn, float(min(net.roads[ri].speed_limit, 1e3 if ro in main else 7.0)), (ri, ro), _turns_left(lane, exit_)))
        return sorted(out, key=lambda q: not q[2])                    # celles qui vont tout droit d'abord


def _turns_left(lane, exit_) -> bool:
    """Au carrefour même : la route peut être courbe avant, cela ne compte pas."""
    a, b = lane[-1] - lane[-2], exit_[1] - exit_[0]
    return float(np.arctan2(a[0] * b[1] - a[1] * b[0], a @ b)) > 0.6


@njit(cache=True)
def _idm(v, v0, gap, dv):
    s = max(2.0 + v * 1.2 + v * dv / 3.4641016, 1.0)
    return 1.5 * (1 - (v / max(v0, 0.5)) ** 4 - (s / max(gap, 0.1)) ** 2)


@njit(cache=True)
def _advance(ev, flow, timer, active, st, s, v, v0, x, y, h, on_s, need, eta, dt, ego, T_n, T_off, T_len, T_orig, T_w, T_enter,
             T_leave, T_turn, T_vmax, pts, u):
    """Un pas de 0,1 s. need : freinage que l'agent impose (m/s²). eta : temps avant la prochaine voiture qui nous croise."""
    for e in range(len(ev)):
        need[e], eta[e], row = 0.0, 1e3, ev[e]
        if row < 0:
            continue
        for o in range(2):                                            # arrivées
            timer[e, o] -= dt
            if timer[e, o] > 0 or flow[e] <= 0:
                continue
            total = 0.0
            for q in range(T_n[row]):
                total += T_w[row, q] if T_orig[row, q] == o else 0.0
            free, clear = -1, True
            for j in range(SLOTS):
                if not active[e, j]:
                    free = j
                elif T_orig[row, st[e, j]] == o and s[e, j] < 13.0:
                    clear = False
            if total <= 0 or free < 0 or not clear:
                timer[e, o] = 0.5
                continue
            pick, r = 0, u[e, o, 0] * total
            for q in range(T_n[row]):
                if T_orig[row, q] == o:
                    pick = q
                    r -= T_w[row, q]
                    if r <= 0:
                        break
            active[e, free], st[e, free], s[e, free] = True, pick, 2.0
            v0[e, free] = T_vmax[row, pick] * (0.75 + 0.3 * u[e, o, 1]) if T_w[row, pick] > 0.5 else 10.0 * (0.7 + 0.3 * u[e, o, 1])
            v[e, free] = v0[e, free]
            timer[e, o] = 1.8 - math.log(max(u[e, o, 2], 1e-6)) / flow[e]
        for j in range(SLOTS):
            if not active[e, j]:
                continue
            q = st[e, j]
            o, n, off = T_orig[row, q], T_len[row, q], T_off[row, q]
            goal_v = v0[e, j]
            if T_w[row, q] < 0.5:                                     # elle tourne : ralentir avant le carrefour
                left = max(T_turn[row, q] - s[e, j], 0.0)
                goal_v = min(goal_v, math.sqrt(36.0 + 4.0 * left)) if s[e, j] < T_turn[row, q] + 15 else goal_v
            gap, vl = 1e3, 0.0
            for i in range(SLOTS):
                if i != j and active[e, i] and T_orig[row, st[e, i]] == o and s[e, i] > s[e, j]:
                    if st[e, i] != q and s[e, i] > T_turn[row, q] + 7.0:
                        continue
                    if s[e, i] - s[e, j] - CAR_LEN < gap:
                        gap, vl = s[e, i] - s[e, j] - CAR_LEN, v[e, i]
            a = _idm(v[e, j], goal_v, gap, v[e, j] - vl)
            i0 = int(s[e, j] / STEP)                                  # l'agent est-il sur son chemin ?
            for i in range(i0, min(n, i0 + 140)):
                p = pts[off + i]
                hit = False
                for b in range(-1, 2):
                    dx = ego[e, 0] + b * 1.55 * ego[e, 3] - p[0]
                    dy = ego[e, 1] + b * 1.55 * ego[e, 4] - p[1]
                    if dx * dx + dy * dy < 3.6:
                        hit = True
                if hit:
                    g = i * STEP - s[e, j] - HALF
                    if g > -HALF:
                        dv = v[e, j] - max(ego[e, 2] * (ego[e, 3] * math.cos(p[2]) + ego[e, 4] * math.sin(p[2])), 0.0)
                        if dv > 0:
                            need[e] = max(need[e], dv * dv / (2 * max(g, 0.3)))
                        a = min(a, _idm(v[e, j], goal_v, max(g, 0.1), dv))
                    break
            v[e, j] = max(v[e, j] + max(a, -8.0) * dt, 0.0)
            s[e, j] += v[e, j] * dt
            i = int(s[e, j] / STEP)
            if i >= n - 1:
                active[e, j], x[e, j], y[e, j], on_s[e, j] = False, 1e6, 1e6, -1.0
                continue
            w = s[e, j] / STEP - i
            p, p2 = pts[off + i], pts[off + i + 1]
            x[e, j], y[e, j], h[e, j] = p[0] + w * (p2[0] - p[0]), p[1] + w * (p2[1] - p[1]), p[2]
            on_s[e, j] = p[3]
            if s[e, j] - HALF < T_leave[row, q]:
                eta[e] = min(eta[e], max(T_enter[row, q] - s[e, j] - HALF, 0.0) / max(v[e, j], 0.5))


@njit(cache=True)
def pressure(ex, ey, ev, ec, es, pts, i0, s, v):
    """Freinage (m/s²) que l'agent impose à une voiture qui suit pts depuis l'abscisse s, et distance libre devant elle."""
    for i in range(i0, min(len(pts), i0 + 140)):
        for b in range(-1, 2):
            dx, dy = ex + b * 1.55 * ec - pts[i, 0], ey + b * 1.55 * es - pts[i, 1]
            if dx * dx + dy * dy < 3.6:
                g = i * STEP - s - HALF
                if g <= -HALF:
                    return 0.0, 1e3, 0.0
                along = max(ev * (ec * math.cos(pts[i, 2]) + es * math.sin(pts[i, 2])), 0.0)
                dv = v - along
                return (dv * dv / (2 * max(g, 0.3)) if dv > 0 else 0.0), max(g, 0.1), along
    return 0.0, 1e3, 0.0


@njit(cache=True)
def _hidden(ax, ay, bx, by, bld):
    """Un bâtiment coupe-t-il la ligne de vue ?"""
    dx, dy = bx - ax, by - ay
    for i in range(len(bld)):
        mx, my = bld[i, 0] - ax, bld[i, 1] - ay
        rad = 0.5 * math.hypot(bld[i, 2], bld[i, 3])
        if mx * mx + my * my > (math.hypot(dx, dy) + rad) ** 2:
            continue
        c, s = math.cos(bld[i, 5]), math.sin(bld[i, 5])
        px, py, qx, qy = -(c * mx + s * my), s * mx - c * my, c * dx + s * dy, -s * dx + c * dy
        t0, t1 = 0.0, 1.0
        for p, q, half in ((px, qx, bld[i, 2] / 2), (py, qy, bld[i, 3] / 2)):
            if abs(q) < 1e-9:
                if abs(p) > half:
                    t0 = 2.0
                continue
            a, b = (-half - p) / q, (half - p) / q
            t0, t1 = max(t0, min(a, b)), min(t1, max(a, b))
        if t0 < t1:
            return True
    return False


@njit(cache=True)
def _look(seen, ego, x, y, active, maps, bld, b_off):
    for e in range(len(ego)):
        ax, ay = ego[e, 0] + 1.5 * ego[e, 3], ego[e, 1] + 1.5 * ego[e, 4]
        for j in range(SLOTS):
            if active[e, j]:
                seen[e, j] = not _hidden(ax, ay, x[e, j], y[e, j], bld[b_off[maps[e]]:b_off[maps[e] + 1]])


class CrossTraffic:
    """Voitures prioritaires autour du prochain carrefour sans feux de chaque agent."""

    def __init__(self, n: int, pool: MapPool | None = None, hidden: bool = True):
        self.n, self.k = n, SLOTS
        self.ev = np.full(n, -1, np.int64)                            # ligne de stop_tbl en cours, -1 : aucune
        self.active = np.zeros((n, SLOTS), bool)
        self.st = np.zeros((n, SLOTS), np.int64)
        self.s, self.v, self.v0, self.h = (np.zeros((n, SLOTS), f32) for _ in range(4))
        self.x, self.y = np.full((n, SLOTS), 1e6, f32), np.full((n, SLOTS), 1e6, f32)
        self.on_s = np.full((n, SLOTS), -1.0, f32)                    # abscisse sur notre itinéraire, si elle y roule
        self.seen = np.zeros((n, SLOTS), bool)
        self.flow, self.timer = np.zeros(n, f32), np.zeros((n, 2), f32)
        self.need, self.eta = np.zeros(n, f32), np.full(n, 1e3, f32)
        self.met = np.zeros(n, bool)                                  # il y avait quelqu'un à laisser passer
        self.tables, self.scene = None, None
        if pool is not None:
            self.tables = CrossTables(pool)
            if hidden:
                from .camera import Scenery
                self.scene = Scenery(pool)

    def reset(self, e):
        self.ev[e] = -1
        self.active[e], self.seen[e] = False, False
        self.x[e] = self.y[e] = 1e6
        self.on_s[e] = -1.0
        self.need[e], self.eta[e], self.met[e] = 0.0, 1e3, False

    def _ego(self, env):
        return np.stack([env.x, env.y, env.v, np.cos(env.yaw), np.sin(env.yaw)], 1).astype(f32)

    def update(self, env, dt: float) -> np.ndarray:
        """Fait avancer la circulation. Renvoie les envs dont l'agent vient de dégager le carrefour."""
        T, cfg, rng = self.tables, env.cfg, env.rng
        valid, d, kind, _, _ = env._stop_info(np.arange(self.n))
        row = env.stop_off_e + env.stop_ptr
        come = valid & (kind != 1) & (d < ACTIVE_AT) & (self.ev < 0)
        come[come] = T.n[row[come]] > 0
        new = np.nonzero(come)[0]
        if len(new):
            self.reset(new)
            self.ev[new] = row[new]
            busy = rng.random(len(new)) >= cfg.cross_none
            self.flow[new] = np.where(busy, rng.uniform(*cfg.cross_flow, len(new)), 0.0)
            self.timer[new] = rng.exponential(1.0 / np.maximum(self.flow[new], 1e-3)[:, None], (len(new), 2))
            self._fill(new, rng)
        ego = self._ego(env)
        _advance(self.ev, self.flow, self.timer, self.active, self.st, self.s, self.v, self.v0, self.x, self.y, self.h, self.on_s,
                 self.need, self.eta, dt, ego, T.n, T.off, T.len, T.origin, T.weight, T.enter, T.leave, T.turn, T.vmax, T.pts,
                 rng.random((self.n, 2, 3)))
        on = self.ev >= 0
        self.met |= on & (self.eta < 8.0) & (env.s + HALF > T.start[self.ev] - 25.0)
        gone = on & (env.s - HALF > T.end[self.ev])
        for e in np.nonzero(gone)[0]:                                 # derrière nous, cette circulation ne sert plus
            self.active[e], self.ev[e] = False, -1
            self.on_s[e], self.x[e], self.y[e] = -1.0, 1e6, 1e6
        return gone

    def _fill(self, new, rng):
        """Voitures déjà là quand l'agent arrive : la route prioritaire n'est pas vide au départ."""
        T = self.tables
        for e in new:
            row, j = self.ev[e], 0
            for o in range(2):
                qs = [q for q in range(T.n[row]) if T.origin[row, q] == o]
                if not qs or self.flow[e] <= 0:
                    continue
                w = np.array([T.weight[row, q] for q in qs], float)
                pos = float(T.turn[row, qs[0]]) + 15.0
                while True:
                    q = qs[int(rng.choice(len(qs), p=w / w.sum()))]
                    v0 = float(T.vmax[row, q] if T.weight[row, q] > 0.5 else 10.0) * rng.uniform(0.75, 1.05)
                    pos -= v0 * (1.8 + rng.exponential(1.0 / self.flow[e]))
                    if pos < 14.0 or j >= SLOTS - 2:
                        break
                    self.active[e, j], self.st[e, j], self.s[e, j] = True, q, pos
                    self.v[e, j] = self.v0[e, j] = v0
                    j += 1

    def must_wait(self, env) -> tuple[np.ndarray, np.ndarray]:
        """(partir maintenant gênerait une voiture prioritaire, distance avant le croisement).

        C'est la règle elle-même, anticipée : l'agent accélère franchement tout de suite ; une voiture arrive-t-elle
        au croisement avant qu'il l'ait dégagé ? Sert à la récompense (comme un feu rouge), jamais donné à l'agent.
        """
        T, ev = self.tables, self.ev
        ahead = T.start[ev] - (env.s + HALF)
        on = (ev >= 0) & (ahead > -0.5)
        out = np.zeros(self.n, bool)
        i = np.nonzero(on & self.active.any(1))[0]
        if len(i):
            row, v = ev[i], env.v[i]
            go = lambda d: (-v + np.sqrt(v * v + 2 * 2.0 * np.maximum(d, 0.0))) / 2.0  # noqa: E731
            t_in, t_out = go(ahead[i]), go(T.end[row] - env.s[i] + HALF)
            st, r, vc = self.st[i], row[:, None], np.maximum(self.v[i], 1.0)
            arrive = (T.enter[r, st] - self.s[i] - HALF) / vc
            leave = (T.leave[r, st] - self.s[i] + HALF) / vc
            clash = self.active[i] & (arrive < t_out[:, None] + 0.3) & (leave > t_in[:, None] - 0.3)
            out[i] = clash.any(1)
        return out, np.where(on, ahead, 1e3)

    def look(self, env):
        """Qui l'agent voit-il ? Les bâtiments cachent les voitures ; appelé seulement quand il décide."""
        if self.scene is None:
            self.seen[:] = self.active
            return
        self.seen[:] = False
        e = np.nonzero(self.active.any(1))[0]
        if len(e):
            out = np.zeros((len(e), SLOTS), bool)
            _look(out, self._ego(env)[e].astype(np.float64), self.x[e].astype(np.float64), self.y[e].astype(np.float64), self.active[e],
                  env.pool.route_map[env.route_k[e]], self.scene.buildings, self.scene.buildings_off)
            self.seen[e] = out

    def observe(self, env, e) -> np.ndarray:
        """Bloc « cross » : les trois prochaines voitures visibles qui vont nous croiser, puis le carrefour."""
        T, k = self.tables, len(e)
        out = np.zeros((k, OBS), f32)
        i = np.nonzero(self.ev[e] >= 0)[0]
        if not len(i):
            return out
        q = e[i]
        row = self.ev[q]
        st = self.st[q]
        r = row[:, None]
        left = T.enter[r, st] - self.s[q] - HALF                      # distance avant que nos chemins se croisent
        to_come = self.active[q] & self.seen[q] & (self.s[q] - HALF < T.leave[r, st])
        t = np.where(to_come, np.maximum(left, 0.0) / np.maximum(self.v[q], 0.5), 1e3)
        order = np.argsort(t, 1)[:, :SEEN]
        a = np.arange(len(q))[:, None]
        t, ok = t[a, order], to_come[a, order]
        dx, dy = self.x[q][a, order] - env.x[q][:, None], self.y[q][a, order] - env.y[q][:, None]
        c, s = np.cos(env.yaw[q])[:, None], np.sin(env.yaw[q])[:, None]
        f = np.stack([np.ones_like(t), np.clip((c * dx + s * dy) / 50.0, -3, 3), np.clip((-s * dx + c * dy) / 50.0, -3, 3), self.v[q][a, order] / 20.0,
                      np.exp(-t / 4.0), np.exp(-np.maximum(left[a, order], 0.0) / 15.0)], -1)
        out[i, :SEEN * 6] = np.where(ok[..., None], f, 0.0).reshape(len(q), -1)
        front = env.s[q] + HALF
        line = env.pool.stop_tbl[row, E_S]
        out[i, SEEN * 6:] = np.stack([np.isin(env.pool.stop_tbl[row, E_KIND], (YIELD, TURN)), np.exp(-np.maximum(line - front, 0.0) / 10.0),
                                      np.exp(-np.maximum(T.start[row] - front, 0.0) / 4.0), front > T.start[row],
                                      np.clip((T.end[row] - env.s[q] + HALF) / 30.0, 0.0, 1.5)], 1)
        return out
