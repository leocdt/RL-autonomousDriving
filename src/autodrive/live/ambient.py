"""Trafic complet autour de l'agent : voitures en face, dans les rues transversales et aux carrefours.

L'entraînement n'utilise que `LeadTraffic` (des véhicules devant l'agent, dans son sens). Ici, chaque
voiture parcourt le réseau de la carte au hasard et respecte feux, stops, piétons et distances (IDM).
`AmbientTraffic` a la même interface que `LeadTraffic` : l'environnement de conduite ne change pas,
l'agent voit ces voitures au lidar et une collision avec elles compte comme un accrochage.

Priorités aux carrefours : une voiture ne s'engage que si aucun véhicule dont la trajectoire croise la
sienne n'y est déjà, et si sa sortie est libre. L'agent n'a jamais appris à céder le passage à une autre
voiture (il n'y en avait pas à l'entraînement) : aux carrefours, ce sont donc les autres qui le laissent
passer, sauf quand son feu est rouge.

Cartes à priorités (`MapPool.build(priorities=True)`) : aux carrefours sans feux, une route est prioritaire. Ses
voitures ne ralentissent pour personne ; les autres, l'agent compris, attendent un intervalle suffisant. `LiveCross`
décrit alors ces voitures à l'agent, comme `CrossTraffic` à l'entraînement.

Pour ne simuler que l'utile, seules les voitures proches de l'agent existent : celles qui s'éloignent
disparaissent et d'autres apparaissent à la même distance.
"""
from __future__ import annotations

from dataclasses import dataclass, field

import numpy as np

from ..sim.hazards import ACTIVE, PARKED
from ..sim.traffic import BRAKE_LIGHT, CAR_LEN, IDM_A, IDM_B, IDM_S0, IDM_T
from ..world.pool import C_GID, MapPool
from ..world.roadnet import curvature
from ..world.routes import A_LAT_COMFORT, RH, ROUTE_STEP, RS, RX, RY, connector, lane_polyline
from ..world.rules import LIGHT, STOP_SIGN, TURN, YIELD, light_state, main_roads

f32 = np.float32
HALF = CAR_LEN / 2
CONFLICT_DIST = 2.5        # deux trajectoires de carrefour plus proches que ça se gênent (m)
BODY = np.array([-1.55, 0.0, 1.55])
STUCK_S = 80.0             # plus long qu'un feu rouge
GAP_S = 5.0                # intervalle qu'attendent les voitures non prioritaires (s)
ON_PATH = 1.95             # un véhicule à moins de cette distance de l'itinéraire est « devant » l'agent (m)


@dataclass
class Piece:
    """Un tronçon à parcourir : voie (entre deux carrefours) ou raccord (dans un carrefour)."""
    pts: np.ndarray
    s: np.ndarray
    h: np.ndarray
    length: float
    v0: float
    node: int                                  # carrefour en bout de voie, ou carrefour traversé
    is_lane: bool
    key: tuple
    nexts: list[int] = field(default_factory=list)
    line_s: float = 0.0                        # voie : où s'arrêter avant le carrefour
    kind: int = 0                              # voie : LIGHT, STOP_SIGN ou 0
    light: tuple = ()                          # (cycle, décalage, début et fin du vert)
    crosswalks: list[tuple[float, int]] = field(default_factory=list)   # (abscisse, passage physique)
    conflicts: set[int] = field(default_factory=set)
    origin: int = -1                           # raccord : voie d'où l'on vient
    main: bool = False                         # raccord : on arrive par la route prioritaire
    crossing: bool = False                     # raccord d'un carrefour à priorité


def _piece(pts, v0, node, is_lane, key) -> Piece:
    seg = np.linalg.norm(np.diff(pts, axis=0), axis=1)
    s = np.r_[0.0, np.cumsum(seg)]
    d = np.gradient(pts, axis=0)
    return Piece(pts, s, np.unwrap(np.arctan2(d[:, 1], d[:, 0])), float(s[-1]), v0, node, is_lane, key)


class LaneGraph:
    """Voies et raccords d'une carte, avec signalisation, passages piétons et croisements."""

    def __init__(self, pool: MapPool, m: int, closed=frozenset()):
        """closed : routes où seul l'agent circule (bretelles d'autoroute d'une région, à sens unique)."""
        net, rules = pool.nets[m], pool.rules[m]
        self.net = net
        self.pieces: list[Piece] = []
        self.lane_id: dict[tuple[int, int], int] = {}
        self.conn_id: dict[tuple[int, int, int], int] = {}
        gid0 = int(pool.cw_map_off[m])
        for ri, road in enumerate(net.roads):
            for u in (road.a, road.b):
                v = road.other(u)
                try:
                    pts = lane_polyline(net, ri, u)
                except ValueError:
                    continue
                p = _piece(pts, road.speed_limit, v, True, (ri, u))
                ru, rv = float(net.junction_radius[u]), float(net.junction_radius[v])
                scale = p.length / max(road.length - ru - rv, 1e-6)
                p.line_s = p.length
                a = rules.approach_at(v, ri)
                if a >= 0 and rules.approaches[a].kind != TURN:
                    ap = rules.approaches[a]
                    p.kind = ap.kind
                    p.line_s = p.length - (ap.stop_dist - rv) * scale
                    p.light = (ap.cycle, ap.offset, ap.g0, ap.g1)
                for c in rules.crosswalks_on(ri):
                    cw = rules.crosswalks[c]
                    s_from_u = cw.s_road if u == road.a else road.length - cw.s_road
                    p.crosswalks.append(((s_from_u - ru) * scale, gid0 + c))
                p.crosswalks.sort()
                self.lane_id[(ri, u)] = len(self.pieces)
                self.pieces.append(p)
        for n in range(len(net.nodes)):
            here = []
            inc = net.incident(n)
            main = main_roads(net, rules, n) if any(a.kind == YIELD for a in rules.approaches) or self._mixed(rules, net, n) else []
            for ri in inc:
                li = self.lane_id.get((ri, net.roads[ri].other(n)))
                if li is None:
                    continue
                for ro in inc:
                    lo = self.lane_id.get((ro, n))
                    if ro == ri or lo is None:
                        continue
                    pts = connector(self.pieces[li].pts, self.pieces[lo].pts)
                    k = float(np.abs(curvature(pts)).max())
                    v0 = min(self.pieces[li].v0, self.pieces[lo].v0, float(np.sqrt(A_LAT_COMFORT / max(k, 1e-3))))
                    c = _piece(pts, v0, n, False, (n, ri, ro))
                    c.nexts, c.origin = [lo], li
                    c.main, c.crossing = ri in main, len(main) == 2
                    cid = len(self.pieces)
                    self.pieces.append(c)
                    self.conn_id[(n, ri, ro)] = cid
                    if ri not in closed and ro not in closed:
                        self.pieces[li].nexts.append(cid)
                    here.append(cid)
            for i, a in enumerate(here):
                for b in here[i + 1:]:
                    pa, pb = self.pieces[a], self.pieces[b]
                    if pa.origin == pb.origin:
                        continue                                    # même voie d'origine : on se suit
                    d = np.linalg.norm(pa.pts[:, None] - pb.pts[None], axis=-1).min()
                    if d < CONFLICT_DIST:
                        pa.conflicts.add(b)
                        pb.conflicts.add(a)
        dead = {i for i, p in enumerate(self.pieces) if p.is_lane and not p.nexts} if closed else set()
        while dead:                                                 # ne pas s'engager dans une voie sans suite
            for p in self.pieces:
                if p.is_lane:
                    p.nexts = [c for c in p.nexts if self.pieces[c].nexts[0] not in dead]
            more = {i for i, p in enumerate(self.pieces) if p.is_lane and not p.nexts} - dead
            dead |= more
            if not more:
                break
        self.lanes = [i for i, p in enumerate(self.pieces) if p.is_lane and p.nexts and p.length > 15 and p.key[0] not in closed]

    @staticmethod
    def _mixed(rules, net, n) -> bool:
        """Carrefour où certaines branches ont un stop et d'autres non."""
        k = sum(a.node == n and a.kind == STOP_SIGN for a in rules.approaches)
        return 0 < k < len(net.incident(n))

    def route_pieces(self, path: list[int]) -> list[tuple[int, float]]:
        """Suite (tronçon, abscisse de début) d'un itinéraire donné par ses carrefours."""
        out, s = [], 0.0
        prev = None
        for u, v in zip(path[:-1], path[1:]):
            r = self.net.road_between(u, v)
            if prev is not None:
                c = self.conn_id[(u, prev, r)]
                out.append((c, s))
                s += self.pieces[c].length
            out.append((self.lane_id[(r, u)], s))
            s += self.pieces[out[-1][0]].length
            prev = r
        return out


def _idm(v, v0, gap, dv):
    s_star = max(IDM_S0 + v * IDM_T + v * dv / (2 * (IDM_A * IDM_B) ** 0.5), IDM_S0 * 0.5)
    return IDM_A * (1 - (v / max(v0, 0.5)) ** 4 - (s_star / max(gap, 0.1)) ** 2)


class _Car:
    __slots__ = ("pc", "s", "v", "vfac", "nxt", "holds", "wait", "stop_ok", "follow", "stall", "full", "still", "panic", "slowing")


class AmbientTraffic:
    def __init__(self, count: int, radius: float):
        self.k = max(count, 1)
        self.count, self.radius = count, radius
        self.active = np.zeros((1, self.k), bool)
        self.s = np.full((1, self.k), -1e6, f32)
        self.v = np.zeros((1, self.k), f32)
        self.x = np.full((1, self.k), 1e6, f32)
        self.y = np.full((1, self.k), 1e6, f32)
        self.h = np.zeros((1, self.k), f32)
        self.slowing = np.zeros((1, self.k), bool)                  # feux stop, vus par le modèle caméra
        self.cars: list[_Car | None] = [None] * self.k
        self.graph: LaneGraph | None = None
        self.closed: frozenset = frozenset()
        self.block: dict[int, float] = {}       # voie -> abscisse à ne pas dépasser (l'agent manœuvre)
        self.on_path = np.zeros(self.k, bool)
        self.v_ego = 0.0                        # vitesse de l'agent au pas précédent
        self.soon = -1                          # raccord que l'agent va prendre d'ici quelques secondes
        self.watch: np.ndarray | None = None    # cartes à priorités : freinage que l'agent impose à chaque voiture

    def clear(self, e):
        self.active[:] = False
        self.x[:] = self.y[:] = 1e6
        self.s[:] = -1e6
        self.cars = [None] * self.k

    def reroute(self, env):
        """L'agent change d'itinéraire (même carte) : la circulation continue, seul son trajet est remplacé."""
        self.route = self.graph.route_pieces(env.pool.route_paths[int(env.route_k[0])])
        self.route_at = {pid: i for i, (pid, _) in enumerate(self.route)}

    # ------------------------------------------------------------------------------------------ apparitions
    def spawn_initial(self, env, e_idx, rng):
        self.clear(0)
        k = int(env.route_k[0])
        if self.graph is None:
            self.graph = LaneGraph(env.pool, int(env.pool.route_map[k]), self.closed)
        self.reroute(env)
        self.block = {}
        self.holders: dict[int, dict[int, int]] = {}
        self.paths: dict[tuple, np.ndarray] = {}
        self.turn: dict[int, tuple[int, int]] = {}      # carrefour -> (voiture qui attend depuis longtemps, son raccord)
        g = self.graph
        self.lane_mid = np.array([g.pieces[i].pts[len(g.pieces[i].pts) // 2] for i in g.lanes])
        self.lane_len = np.array([g.pieces[i].length for i in g.lanes])
        for _ in range(self.count * 6):
            if sum(c is not None for c in self.cars) >= self.count:
                break
            self._spawn(env, rng, 0.0)
        self._publish(env)

    def _spawn(self, env, rng, r_min: float) -> bool:
        """Une voiture sur une voie au hasard, entre r_min et radius de l'agent, sans gêner personne."""
        try:
            j = self.cars.index(None)
        except ValueError:
            return False
        g = self.graph
        ego = np.array([env.x[0], env.y[0]], float)
        here = self._ego_index(float(env.s[0]))
        ahead = [pid for pid, _ in self.route[here:here + 5] if g.pieces[pid].is_lane and g.pieces[pid].nexts and g.pieces[pid].key[0] not in self.closed]
        if ahead and rng.random() < 0.3:                            # devant l'agent, sur son itinéraire
            lane, follow = int(rng.choice(ahead)), True
        else:
            near = np.linalg.norm(self.lane_mid - ego, axis=1) < self.radius + 40
            if not near.any():
                return False
            w = np.where(near, self.lane_len, 0.0)
            lane, follow = g.lanes[int(rng.choice(len(w), p=w / w.sum()))], False
        p = g.pieces[lane]
        if p.line_s < 12:
            return False
        s = float(rng.uniform(4.0, p.line_s - 4.0))
        pos = np.array([np.interp(s, p.s, p.pts[:, 0]), np.interp(s, p.s, p.pts[:, 1])])
        dist = float(np.linalg.norm(pos - ego))
        if not max(r_min, 14.0) < dist < self.radius:
            return False
        gap_ahead = p.line_s - s
        for c in self.cars:
            if c is not None and c.pc == lane:
                if abs(c.s - s) < 11.0:
                    return False
                if c.s > s:
                    gap_ahead = min(gap_ahead, c.s - s - CAR_LEN)
                elif (s - c.s - CAR_LEN) < 1.2 * c.v:
                    return False
        if lane in self.block and s > self.block[lane] - 8:
            return False
        ie = self._ego_index(float(env.s[0]))
        if self.route[ie][0] == lane:                               # pas juste derrière ou devant l'agent
            es = float(env.s[0]) - self.route[ie][1]
            if -25.0 < s - es < 14.0 + float(env.v[0]) * 1.5:
                return False
        c = _Car()
        c.pc, c.s, c.follow = lane, s, follow
        c.vfac = float(rng.uniform(0.8, 1.05))
        c.v = min(p.v0 * c.vfac * float(rng.uniform(0.5, 0.9)), (2 * 1.5 * max(gap_ahead - 5.0, 0.0)) ** 0.5)
        c.holds, c.wait, c.stop_ok, c.stall, c.full, c.still, c.panic = -1, 0.0, False, 0.0, 0.0, 0.0, 0.0
        c.slowing = False
        c.nxt = self._choose(c, rng)
        self.cars[j] = c
        return True

    def _choose(self, c: _Car, rng) -> int:
        p = self.graph.pieces[c.pc]
        if not p.is_lane:
            return p.nexts[0]
        i = self.route_at.get(c.pc)
        if c.follow and i is not None and i + 1 < len(self.route) and self.route[i + 1][0] in p.nexts:
            return self.route[i + 1][0]
        return int(rng.choice(p.nexts))

    def maybe_respawn(self, env, rng, dt):
        if sum(c is not None for c in self.cars) < self.count and rng.random() < 6.0 * dt:
            self._spawn(env, rng, 0.62 * self.radius)

    # ------------------------------------------------------------------------------------------ dynamique
    def _ego_index(self, s: float) -> int:
        i = 0
        while i + 1 < len(self.route) and s >= self.route[i + 1][1]:
            i += 1
        return i

    def _ego_claim(self, env, light_t: float) -> tuple[int, int]:
        """Carrefour que l'agent traverse ou va traverser : (noeud, raccord), sinon (-1, -1)."""
        g, s, v = self.graph, float(env.s[0]), float(env.v[0])
        i = self._ego_index(s)
        pid, s0 = self.route[i]
        p = g.pieces[pid]
        if not p.is_lane:
            return p.node, pid
        if i > 0 and s - s0 < HALF + 1.0:                           # l'arrière est encore dans le carrefour
            q = self.route[i - 1][0]
            return g.pieces[q].node, q
        if i + 1 >= len(self.route) or self.block:
            return -1, -1
        d = s0 + p.line_s - (s + HALF)
        if d > 12.0 + 5.0 * v:
            return -1, -1
        if any(c is not None and c.pc == pid and c.s > s - s0 for c in self.cars):
            return -1, -1                                           # pas premier de sa file : sinon, blocage mutuel
        if p.kind == LIGHT and d > 0.0 and int(light_state(*p.light, light_t)) == 2:
            return -1, -1
        c = g.pieces[self.route[i + 1][0]]
        going = v > self.v_ego + 0.02 and d < 2.5 * v               # il démarre : cela se voit
        if c.crossing and not c.main and d > 0.5 * v and not going:  # à lui d'attendre : personne ne le laisse passer
            return -1, -1
        return p.node, self.route[i + 1][0]

    def _ego_soon(self, env, light_t: float) -> int:
        """Raccord où l'agent sera dans moins de GAP_S secondes, même s'il n'est pas premier de sa file (-1 : aucun).
        Une voiture qui tourne à gauche doit laisser passer toute la file d'en face, pas seulement la première."""
        g, s = self.graph, float(env.s[0])
        i = self._ego_index(s)
        p = g.pieces[self.route[i][0]]
        if not p.is_lane or i + 1 >= len(self.route) or self.block or (p.kind == LIGHT and int(light_state(*p.light, light_t)) == 2):
            return -1
        d = self.route[i][1] + p.line_s - (s + HALF)
        return self.route[i + 1][0] if d < GAP_S * max(float(env.v[0]), 3.0) else -1

    def update(self, env, dt: float, t_light: np.ndarray, ped_busy_rows: np.ndarray):
        g = self.graph
        lt = float(t_light[0])
        rng = env.rng
        rows = ped_busy_rows[0]
        busy = {int(env.cw_tbl[r, C_GID]) for r in rows if r >= 0}

        # qui est où : tronçon -> [(abscisse, vitesse, indice)], l'agent compris (indice -1)
        where: dict[int, list] = {}
        for j, c in enumerate(self.cars):
            if c is not None:
                where.setdefault(c.pc, []).append((c.s, c.v, j))
        ie = self._ego_index(float(env.s[0]))
        where.setdefault(self.route[ie][0], []).append((float(env.s[0]) - self.route[ie][1], float(env.v[0]), -1))
        for lst in where.values():
            lst.sort()
        node_e, conn_e = self._ego_claim(env, lt)
        self.soon = self._ego_soon(env, lt)
        self.v_ego = float(env.v[0])
        for n, (j, cid) in list(self.turn.items()):                 # tour de passage perdu ou utilisé
            c = self.cars[j]
            if c is None or c.nxt != cid or c.holds >= 0 or c.stall == 0.0 or \
                    (g.pieces[c.pc].kind == LIGHT and int(light_state(*g.pieces[c.pc].light, lt)) == 2):
                del self.turn[n]

        h = env.hazards
        hz = (float(h.x[0].mean()), float(h.y[0].mean())) if h.state[0] == ACTIVE and h.x[0, 0] < 1e5 else None
        if hz is not None and h.kind[0] == PARKED:
            hz = None                                               # elles se décalent (voir _publish)
        accel = {}
        for j, c in enumerate(self.cars):
            if c is None:
                continue
            p = g.pieces[c.pc]
            v, front = c.v, c.s + HALF
            v0 = p.v0 * c.vfac
            if p.is_lane:                                           # ralentir avant le virage du carrefour
                vc = g.pieces[c.nxt].v0
                v0 = min(v0, (vc * vc + 3.0 * max(p.length - c.s, 0.0)) ** 0.5)
            a = _idm(v, v0, 1e4, 0.0)

            gap, vl = self._leader(c, p, where)
            if gap < 80.0:
                a = min(a, _idm(v, v0, gap, v - vl))

            d_line = p.line_s - front
            if p.is_lane and c.holds == p.node and p.kind == LIGHT and d_line > v * v / 10.0 \
                    and int(light_state(*p.light, lt)) > 0:         # le feu passe à l'orange, on peut encore s'arrêter
                self.holders[c.holds].pop(j, None)
                c.holds = -1
            if p.is_lane and c.holds == p.node and node_e == p.node and d_line > v * v / 8.0:
                way = g.pieces[c.nxt]                               # sans feu, l'agent démarre aussi : elle le laisse passer
                if way.crossing and conn_e in way.conflicts and (not way.main or self._turns_left(way)):
                    self.holders[c.holds].pop(j, None)
                    c.holds = -1
            if p.is_lane and c.holds < 0:                           # entrée du carrefour
                if d_line > -2.0 and d_line < 60.0 and not self._may_enter(c, j, p, d_line, lt, dt, where, busy,
                                                                          node_e, conn_e):
                    a = min(a, _idm(v, v0, max(d_line - 0.4, 0.05), v))

            for q, off in ((p, 0.0), (g.pieces[c.nxt], p.length)):   # passages piétons occupés
                for s_cw, gid in q.crosswalks:
                    d = off + s_cw - 1.5 - front - 0.8
                    if gid in busy and -0.8 < d < 60.0:
                        a = min(a, _idm(v, v0, max(d, 0.05), v))
            if self.watch is not None:                              # l'agent s'est engagé devant elle
                force, free, along = self._agent_ahead(env, c, p, j)
                self.watch[j] = force
                if free < 60.0:
                    a = min(a, _idm(v, v0, free, v - along))
            if c.pc in self.block:
                d = self.block[c.pc] - front
                if d > -1.0:
                    a = min(a, _idm(v, v0, max(d, 0.05), v))
            if hz is not None:                                      # enfant ou animal sur leur chemin : elles pilent
                dx, dy = hz[0] - self.x[0, j], hz[1] - self.y[0, j]
                ch, sh = np.cos(self.h[0, j]), np.sin(self.h[0, j])
                d, lat = ch * dx + sh * dy - HALF, abs(-sh * dx + ch * dy)
                if -0.5 < d < 45.0 and lat < 3.2:
                    a = min(a, -v * v / (2 * max(d - 1.5, 0.4)))
            if env.cfg.lead_panic > 0:                              # arrêt brusque, juste devant l'agent
                if c.panic <= 0 and self.on_path[j] and v > 4.0 and rng.random() < env.cfg.lead_panic * dt:
                    c.panic = float(rng.uniform(2.0, 8.0))
                if c.panic > 0:
                    c.panic -= dt
                    a = -6.5
            accel[j] = max(a, -8.0)

        for j, a in accel.items():
            c = self.cars[j]
            c.v = max(c.v + a * dt, 0.0)
            c.slowing = a < BRAKE_LIGHT or c.v < 0.3
            c.still = c.still + dt if c.v < 0.2 else 0.0
            c.s += c.v * dt
            p = g.pieces[c.pc]
            if c.s > p.length:
                c.s -= p.length
                c.pc = c.nxt
                c.stop_ok, c.wait, c.stall, c.full = False, 0.0, 0.0, 0.0
                c.nxt = self._choose(c, rng)
            if c.holds >= 0 and g.pieces[c.pc].is_lane and g.pieces[c.pc].node != c.holds and c.s > HALF + 1.0:
                self.holders[c.holds].pop(j, None)
                c.holds = -1

        ego = np.array([env.x[0], env.y[0]], float)
        for j, c in enumerate(self.cars):
            if c is None:
                continue
            p = g.pieces[c.pc]
            q = p.pts[min(int(c.s / max(p.length, 1e-6) * (len(p.pts) - 1)), len(p.pts) - 1)]
            dist = np.hypot(*(q - ego))
            # trop loin, ou immobile depuis longtemps hors de vue (embouteillage en boucle) : elle disparaît
            if dist > self.radius * 1.15 or (c.still > STUCK_S and dist > 0.45 * self.radius):
                if c.holds >= 0:
                    self.holders[c.holds].pop(j, None)
                self.cars[j] = None
        self._publish(env)
        self._hold_peds(env)

    def _agent_ahead(self, env, c, p, j) -> tuple[float, float, float]:
        """Seulement pour les voitures prioritaires près d'un carrefour : (freinage imposé, distance libre, vitesse de l'agent)."""
        from ..sim.cross import pressure
        g = self.graph
        conn = g.pieces[c.nxt] if p.is_lane else p
        if not (conn.crossing and conn.main) or abs(self.x[0, j] - env.x[0]) > 70 or abs(self.y[0, j] - env.y[0]) > 70:
            return 0.0, 1e3, 0.0
        if conn.key not in self.paths:
            from ..world.roadnet import resample
            lane, out = g.pieces[conn.origin], g.pieces[conn.nexts[0]]
            pts = resample(np.concatenate([lane.pts, conn.pts[1:-1], out.pts[:90]]), 0.5)
            d = np.gradient(pts, axis=0)
            self.paths[conn.key] = np.stack([pts[:, 0], pts[:, 1], np.arctan2(d[:, 1], d[:, 0])], 1).astype(np.float64)
        s = c.s if p.is_lane else g.pieces[conn.origin].length + c.s
        yaw = float(env.yaw[0])
        return pressure(float(env.x[0]), float(env.y[0]), float(env.v[0]), float(np.cos(yaw)), float(np.sin(yaw)),
                        self.paths[conn.key], int(s / 0.5), float(s), float(c.v))

    def _leader(self, c, p, where):
        """Véhicule qui précède, sur le même tronçon ou les suivants : (distance libre, vitesse)."""
        g = self.graph
        for s, v, _ in where.get(c.pc, ()):
            if s > c.s + 1e-6:
                return s - c.s - CAR_LEN, v
        best = (1e4, 0.0)
        if not p.is_lane:                                           # raccords voisins issus de la même voie
            for cid in g.pieces[p.origin].nexts:
                if cid != c.pc:
                    for s, v, _ in where.get(cid, ()):
                        if c.s < s < 9.0 and s - c.s - CAR_LEN < best[0]:
                            best = (s - c.s - CAR_LEN, v)
        off, pid = p.length - c.s, c.nxt
        for hop in range(3):
            q = g.pieces[pid]
            if hop == 0 and p.is_lane:
                for cid in p.nexts:
                    for s, v, _ in where.get(cid, ()):
                        if (cid == pid or s < 9.0) and off + s - CAR_LEN < best[0]:
                            best = (off + s - CAR_LEN, v)
            else:
                lst = where.get(pid)
                if lst and off + lst[0][0] - CAR_LEN < best[0]:
                    best = (off + lst[0][0] - CAR_LEN, lst[0][1])
            if best[0] < 1e4 or off > 60.0 or q.is_lane:
                break
            off += q.length
            pid = q.nexts[0]
        return best

    def _may_enter(self, c, j, p, d_line, lt, dt, where, busy, node_e, conn_e) -> bool:
        g = self.graph
        need = c.v ** 2 / (2 * 2.5) + 4.0                            # distance d'arrêt confortable
        if p.kind == LIGHT:
            st = int(light_state(*p.light, lt))
            if st == 2 or (st == 1 and d_line > c.v ** 2 / 10.0):
                return False
        elif p.kind == STOP_SIGN and not c.stop_ok:
            if d_line < 2.5 and c.v < 0.3:
                c.wait += dt
                c.stop_ok = c.wait > 1.0
            return False
        if d_line > need:
            return True                                             # encore loin : on décidera plus près
        if where[c.pc][-1][2] != j:
            return False                                            # seule la première de la file réserve le carrefour
        conn = g.pieces[c.nxt]
        if conn.crossing and conn.conflicts and not self._clear_enough(c, conn, where, node_e == p.node and conn_e in conn.conflicts):
            c.stall = 0.0
            return False
        if conn.conflicts and not conn.crossing:
            first = self.turn.get(p.node)
            taken = any(h in conn.conflicts for h in self.holders.get(p.node, {}).values()) \
                or (node_e == p.node and conn_e in conn.conflicts) or (self._turns_left(conn) and self.soon in conn.conflicts
                    and (self.v_ego > 0.5 or first is None or first[0] != j))         # à l'arrêt quand vient son tour : sinon, blocage mutuel
            if taken:                                               # après 5 s d'attente, c'est son tour : les autres
                c.stall += dt                                       # le laissent passer (sinon, tourner à gauche face à
                if c.stall > 5.0 and first is None:                 # un flux continu bloque toute la file)
                    self.turn[p.node] = (j, c.nxt)
                return False
            if first is not None and first[0] != j and first[1] in conn.conflicts:
                return False
        out = conn.nexts[0]
        if self._full(out, where):                                  # sortie bouchée : ne pas bloquer le carrefour
            c.full += dt
            c.stall = 0.0                                           # et rendre son tour aux autres
            if c.full > 4.0 and not c.follow:                       # puis chercher une autre rue
                free = [n for n in p.nexts if not self._full(g.pieces[n].nexts[0], where)]
                if free:
                    c.nxt, c.full = free[j % len(free)], 0.0
            return False
        for s_cw, gid in g.pieces[out].crosswalks:
            if gid in busy and s_cw < 14.0:
                return False
        self.holders.setdefault(p.node, {})[j] = c.nxt
        c.holds = p.node
        return True

    def _clear_enough(self, c, conn, where, agent_first: bool) -> bool:
        """Carrefour à priorité : la voie est-elle libre assez longtemps ? Les prioritaires qui vont tout droit passent."""
        g = self.graph
        if any(h in conn.conflicts for h in self.holders.get(conn.node, {}).values()):
            return False                                            # quelqu'un s'est déjà engagé : il finit de passer
        rivals = [g.pieces[k] for k in conn.conflicts]
        if agent_first and (not conn.main or self._turns_left(conn)):
            return False
        if conn.main and not self._turns_left(conn):
            return True
        if self._turns_left(conn) and self.soon in conn.conflicts and self.v_ego > 0.5:
            return False                                            # l'agent arrive en face : elle coupe sa route, à elle d'attendre
        for q in rivals:
            if not q.main or q.origin == conn.origin:
                continue
            lane = g.pieces[q.origin]
            for s, v, j in where.get(q.origin, ()):
                if v < 0.3 and c.still > 6.0:
                    continue                                        # elle attend aussi : sans cela, deux politesses se bloquent
                if j != -1 and self.cars[j].nxt == g.conn_id.get(q.key) and (lane.length - s) < max(v, 3.0) * GAP_S:
                    return False
        return True

    @staticmethod
    def _turns_left(conn) -> bool:
        return float(conn.h[-1] - conn.h[0]) > 0.6

    @staticmethod
    def _full(lane: int, where) -> bool:
        first = where.get(lane)
        return bool(first) and first[0][0] < CAR_LEN + HALF + 2.0 and first[0][1] < 2.0

    # ------------------------------------------------------------------------------------------ vers l'agent
    def _publish(self, env):
        """Positions, et abscisse sur l'itinéraire de l'agent pour les véhicules sur son chemin."""
        g = self.graph
        self.active[:] = False
        self.x[:] = self.y[:] = 1e6
        self.s[:] = -1e6
        self.on_path[:] = False
        idx = [j for j, c in enumerate(self.cars) if c is not None]
        if not idx:
            return
        around = env.parked_ahead() if hasattr(env, "hazards") else None
        for j in idx:
            c = self.cars[j]
            p = g.pieces[c.pc]
            self.active[0, j] = True
            self.x[0, j] = np.interp(c.s, p.s, p.pts[:, 0])
            self.y[0, j] = np.interp(c.s, p.s, p.pts[:, 1])
            self.h[0, j] = (np.interp(c.s, p.s, p.h) + np.pi) % (2 * np.pi) - np.pi
            if around is not None and p.is_lane:                    # contourner une voiture mal garée sur leur voie
                dx, dy = around[0] - self.x[0, j], around[1] - self.y[0, j]
                ch, sh = np.cos(self.h[0, j]), np.sin(self.h[0, j])
                lon, lat = ch * dx + sh * dy, -sh * dx + ch * dy
                if abs(lon) < 16.0 and -3.0 < lat < 0.0:
                    k = 0.5 + 0.5 * np.cos(np.pi * np.clip((abs(lon) - 5.5) / 10.5, 0.0, 1.0))
                    self.x[0, j] -= sh * 1.35 * k
                    self.y[0, j] += ch * 1.35 * k
            self.v[0, j] = c.v
            self.slowing[0, j] = c.slowing
        x, y, h = self.x[0], self.y[0], self.h[0]
        near = [j for j in idx if abs(x[j] - env.x[0]) < 75 and abs(y[j] - env.y[0]) < 75]
        if not near:
            return
        i0 = int(env.ridx[0])
        route = env.pool.route(int(env.route_k[0]))[i0:i0 + int(75 / ROUTE_STEP)]
        near = np.array(near)
        bx = x[near][:, None] + np.cos(h[near])[:, None] * BODY
        by = y[near][:, None] + np.sin(h[near])[:, None] * BODY
        d2 = (bx[:, :, None] - route[:, RX]) ** 2 + (by[:, :, None] - route[:, RY]) ** 2
        k = d2.argmin(-1)
        hit = np.take_along_axis(d2, k[..., None], -1)[..., 0] < ON_PATH ** 2
        hit &= (k > 0)                                              # derrière l'agent : pas devant
        s_hit = np.where(hit, route[k, RS], np.inf).min(1) - 0.98
        ok = np.isfinite(s_hit)
        rh = np.arctan2(np.gradient(route[:, RY]), np.gradient(route[:, RX])) if len(route) > 1 else np.zeros(1)
        jj = np.where(hit, route[k, RS], np.inf).argmin(1)
        kk = np.take_along_axis(k, jj[:, None], 1)[:, 0]
        self.s[0, near[ok]] = s_hit[ok] + HALF
        self.on_path[near[ok]] = True
        # vitesse perçue : composante dans le sens de l'itinéraire (un véhicule qui traverse « n'avance pas »)
        self.v[0, near[ok]] *= np.maximum(np.cos(h[near[ok]] - rh[kk[ok]]), 0.0).astype(f32)

    def _hold_peds(self, env):
        """Un piéton ne s'engage pas devant une voiture trop proche, y compris celles d'en face."""
        pd, g = env.peds, self.graph
        for m in np.nonzero(pd.active[0] & (pd.state[0] == 0))[0]:
            gid = int(env.cw_tbl[pd.cw[0, m], C_GID])
            for c in self.cars:
                if c is None:
                    continue
                p = g.pieces[c.pc]
                for q, off in ((p, 0.0), (g.pieces[c.nxt], p.length)):
                    for s_cw, gi in q.crosswalks:
                        d = off + s_cw - 1.5 - (c.s + HALF)
                        if gi == gid and -(CAR_LEN + 3.0) < d < 3.0 * c.v and not (d > 0 and c.v < 1.0):
                            pd.timer[0, m] = max(float(pd.timer[0, m]), 0.3)

    def oncoming(self, env) -> tuple[float, float]:
        """(distance pare-chocs à pare-chocs, vitesse) de la prochaine voiture sur la voie d'en face."""
        i0 = int(env.ridx[0])
        route = env.pool.route(int(env.route_k[0]))[i0:i0 + int(75 / ROUTE_STEP)]
        best = (1e3, 0.0)
        for j in np.nonzero(self.active[0])[0]:
            if abs(self.x[0, j] - env.x[0]) > 75 or abs(self.y[0, j] - env.y[0]) > 75 or not len(route):
                continue
            k = int(((route[:, RX] - self.x[0, j]) ** 2 + (route[:, RY] - self.y[0, j]) ** 2).argmin())
            c, s = np.cos(route[k, RH]), np.sin(route[k, RH])
            lat = -s * (self.x[0, j] - route[k, RX]) + c * (self.y[0, j] - route[k, RY])
            gap = float(route[k, RS] - env.s[0]) - CAR_LEN
            if 2.2 < lat < 4.8 and np.cos(self.h[0, j] - route[k, RH]) < -0.7 and -CAR_LEN < gap < best[0]:
                best = (gap, self.speed(j))
        return best

    def speed(self, j: int) -> float:
        """Vitesse réelle (self.v est la vitesse perçue par l'agent, projetée sur son itinéraire)."""
        return self.cars[j].v if self.cars[j] is not None else 0.0

    def lane_clear(self, lane: int, s0: float, s1: float) -> bool:
        return not any(c is not None and c.pc == lane and s0 - HALF < c.s < s1 + HALF for c in self.cars)


class LiveCross:
    """Même rôle que `CrossTraffic`, mais les voitures sont celles d'`AmbientTraffic`."""

    def __init__(self, n: int, pool: MapPool, hidden: bool = True):
        from ..sim.cross import CrossTraffic
        self.base = CrossTraffic(n, pool, hidden)
        self.base.on_s[:] = -1.0
        self.last_need = 0.0

    def __getattr__(self, name):                                    # observe, look, tables, x, y, need, eta, ev...
        return getattr(self.__dict__["base"], name)

    def reset(self, e):
        self.base.reset(e)

    def look(self, env):
        self.base.look(env)

    def observe(self, env, e):
        return self.base.observe(env, e)

    def update(self, env, dt: float) -> np.ndarray:
        b, T, tr = self.base, self.base.tables, env.traffic
        if tr.watch is None:
            tr.watch = np.zeros(tr.k)
        valid, d, kind, _, _ = env._stop_info(np.arange(1))
        row = int(env.stop_off_e[0] + env.stop_ptr[0])
        if b.ev[0] < 0 and valid[0] and kind[0] != LIGHT and env.stop_ptr[0] < env.stop_cnt_e[0] and T.n[row] > 0 and d[0] < 75.0 \
                and getattr(env, "park_line", None) is None:
            b.reset(np.arange(1))
            b.ev[0] = row
        b.active[:] = False
        b.x[:] = b.y[:] = 1e6
        b.need[0], b.eta[0] = float(tr.watch.max()) if b.ev[0] >= 0 else 0.0, 1e3
        if b.ev[0] < 0:
            return np.zeros(1, bool)
        row, g, found = int(b.ev[0]), tr.graph, []
        for j, c in enumerate(tr.cars):
            if c is None:
                continue
            p = g.pieces[c.pc]
            conn = g.pieces[c.nxt] if p.is_lane else p
            if conn.node != T.node[row] or conn.is_lane:
                continue
            for q in range(int(T.n[row])):
                if (T.roads[row, q] == conn.key[1:]).all():
                    s = float(T.turn[row, q]) + (c.s - p.length if p.is_lane else c.s)
                    if s > 0 and s - HALF < T.leave[row, q]:
                        found.append((max(float(T.enter[row, q]) - s - HALF, 0.0) / max(c.v, 0.5), j, q, s, c.v))
        found.sort()
        for i, (t, j, q, s, v) in enumerate(found[:b.k]):
            b.active[0, i], b.st[0, i], b.s[0, i], b.v[0, i] = True, q, s, v
            b.x[0, i], b.y[0, i], b.h[0, i] = tr.x[0, j], tr.y[0, j], tr.h[0, j]
            b.eta[0] = min(b.eta[0], t)
        b.met |= (b.eta < 8.0) & (env.s + HALF > T.start[row] - 25.0)
        gone = env.s - HALF > T.end[row]
        if gone[0]:
            b.ev[0] = -1
        return np.asarray(gone, bool).copy()
