"""Une région : deux villes, une campagne et les routes qui les relient, bordées par une autoroute à trois échangeurs.

Tout le réseau de surface est un seul `RoadNetwork` : les modèles de conduite y roulent comme sur leurs cartes habituelles.
L'autoroute est décrite à part (`Highway`), dans le repère de `sim/highway.py`. Les bretelles sont des routes à sens unique du
réseau, qui se terminent exactement là où commence la voie d'accélération, ou là où finit la voie de décélération.

    nord        ville A ------- campagne ------------- ville B
                   |               |                      |          routes d'accès
    =====< ouest ==N===============N======================N=====     chaussée vers l'ouest
    =====> est  ===S===============S======================S=====     chaussée vers l'est ; un pont relie chaque N à son S
"""
from __future__ import annotations

import heapq
from dataclasses import dataclass, field

import numpy as np
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import connected_components

from .raster import rasterize
from .roadnet import (KMH, SAMPLE_STEP, Road, RoadNetwork, _compute_junction_radii, _curvy_road, _segments_intersect, curvature,
                      generate_city, generate_countryside, resample)
from .rules import LIGHT, STOP_SIGN, MapRules, place_rules, with_priorities

LANE, MEDIAN = 3.5, 4.4                 # autoroute : largeur d'une voie, terre-plein entre les deux chaussées (bandes de gauche comprises)
NODE_AWAY, RAMP = 150.0, 330.0          # distance d'un échangeur à l'axe ; longueur d'une bretelle le long de l'autoroute
ACCEL, DECEL = 260.0, 190.0             # voies d'accélération et de décélération
CITY_A, COUNTRY, CITY_B, LINK, RAMPS, BRIDGE = range(6)
EAST, WEST = 0, 1
NAMES = ["Bellerive", "Saint-Aubin", "Montclar", "Rochebrune", "Vauxelles", "Pontarnaud", "Chantemerle", "Fontenoy", "Les Essarts", "Lormont"]


@dataclass
class Interchange:
    name: str
    north: int                          # noeuds du réseau de part et d'autre du pont
    south: int
    s: float                            # abscisse sur l'axe central
    on: dict = field(default_factory=dict)       # sens -> (noeud d'où part la bretelle, noeud où elle rejoint l'autoroute)
    off: dict = field(default_factory=dict)      # sens -> (noeud où elle quitte l'autoroute, noeud où elle arrive)


@dataclass
class Highway:
    lanes: int
    axis: list                          # par sens : (k, 3) bord droit de la voie de droite [x, y, cap], un point par mètre
    merge: list                         # par sens : {échangeur: abscisse où la bretelle d'entrée arrive}
    leave: list                         # par sens : {échangeur: abscisse où la voie de décélération finit}
    centre: np.ndarray = None

    def leg(self, way: int, i: int, j: int) -> tuple[float, float]:
        """(début, fin) sur l'axe du sens `way`, de l'entrée i à la sortie j."""
        return self.merge[way][i], self.leave[way][j]


@dataclass
class Region:
    seed: int
    net: RoadNetwork
    rules: MapRules
    zone: np.ndarray                    # par route : CITY_A, COUNTRY, CITY_B, LINK, RAMPS ou BRIDGE
    node_zone: np.ndarray
    highway: Highway
    interchanges: list[Interchange]
    names: dict
    sdf: np.ndarray = None
    x0: float = 0.0
    y0: float = 0.0
    res: float = 0.5
    open: frozenset = frozenset()       # (route, noeud de départ) : sens de circulation d'où l'on peut aller partout, et revenir

    def oneway(self, r: int, u: int) -> bool:
        """Peut-on prendre la route r depuis le noeud u ? (les bretelles sont à sens unique, de a vers b)"""
        return self.zone[r] != RAMPS or self.net.roads[r].a == u

    def shortcuts(self) -> dict:
        """Trajets par l'autoroute : noeud d'entrée -> [(noeud de sortie, longueur, sens, i, j)]."""
        out: dict = {}
        for i, a in enumerate(self.interchanges):
            for j, b in enumerate(self.interchanges):
                way = EAST if j > i else WEST
                if i != j:
                    s0, s1 = self.highway.leg(way, i, j)
                    out.setdefault(a.on[way][1], []).append((b.off[way][0], s1 - s0, way, i, j))
        return out


def _offset(centre: np.ndarray, d: float) -> np.ndarray:
    """Ligne parallèle à d mètres à gauche de `centre`."""
    t = np.gradient(centre, axis=0)
    t /= np.linalg.norm(t, axis=1, keepdims=True)
    return centre + d * np.stack([-t[:, 1], t[:, 0]], 1)


def _with_heading(p: np.ndarray) -> np.ndarray:
    d = np.gradient(p, axis=0)
    return np.c_[p, np.unwrap(np.arctan2(d[:, 1], d[:, 0]))]


def _place(net: RoadNetwork, dx: float, dy: float):
    for r in net.roads:
        r.pts = r.pts + np.array([dx, dy])
    net.nodes = net.nodes + np.array([dx, dy])


class _Builder:
    def __init__(self):
        self.nodes, self.roads, self.zone, self.node_zone = [], [], [], []

    def add_net(self, net: RoadNetwork, zone: int):
        base = len(self.nodes)
        self.nodes += [np.asarray(n, float) for n in net.nodes]
        self.node_zone += [zone] * len(net.nodes)
        for r in net.roads:
            self.add(r.a + base, r.b + base, r.pts, r.speed_limit, zone)
        return np.arange(base, base + len(net.nodes))

    def node(self, p, zone: int) -> int:
        self.nodes.append(np.asarray(p, float))
        self.node_zone.append(zone)
        return len(self.nodes) - 1

    def add(self, a, b, pts, limit, zone):
        self.roads.append(Road(int(a), int(b), np.asarray(pts, float), float(limit)))
        self.zone.append(zone)

    def fits(self, a: int, b: int, pts: np.ndarray, sharp: float = 60.0) -> bool:
        """La route proposée ne croise rien et n'arrive pas trop en biais aux carrefours existants."""
        for r in self.roads:
            shared = {a, b} & {r.a, r.b}
            q = pts[12:-12] if shared else pts
            if len(q) > 1 and _segments_intersect(q, r.pts):
                return False
        for n, away in ((a, pts[min(12, len(pts) - 1)] - pts[0]), (b, pts[max(-13, -len(pts))] - pts[-1])):
            for r in self.roads:
                if n in (r.a, r.b):
                    p = r.points_from(n)
                    v = p[min(12, len(p) - 1)] - p[0]
                    if np.degrees(np.arccos(np.clip(v @ away / (np.linalg.norm(v) * np.linalg.norm(away)), -1, 1))) < sharp:
                        return False
        return True

    def link(self, rng, froms, tos, limit, count, amp=0.08, used=()) -> int:
        """Relie deux groupes de noeuds par leurs paires les plus proches qui conviennent."""
        P = np.array(self.nodes)
        pairs = sorted(((float(np.linalg.norm(P[a] - P[b])), int(a), int(b)) for a in froms for b in tos))
        done, taken = 0, set(used)
        for _, a, b in pairs:
            if done >= count:
                break
            if a in taken or b in taken:
                continue
            for trial in range(5):
                pts = _curvy_road(rng, P[a], P[b], amp * 0.5 ** trial) if trial < 4 else resample(np.stack([P[a], P[b]]), SAMPLE_STEP)
                if np.abs(curvature(pts)).max() < 1 / 60.0 and self.fits(a, b, pts):
                    self.add(a, b, pts, limit, LINK)
                    taken |= {a, b}
                    done += 1
                    break
        return done


def generate_region(seed: int) -> Region:
    for attempt in range(20):
        region = _try(seed, np.random.default_rng(seed * 1009 + attempt))
        if region is not None:
            return region
    raise RuntimeError(f"région {seed} : aucune disposition ne convient")


def _try(seed: int, rng) -> Region | None:
    parts = [generate_city(rng), generate_countryside(rng), generate_city(rng)]
    lanes = int(rng.integers(2, 4))
    half = MEDIAN / 2 + lanes * LANE
    # axe de l'autoroute : deux ondulations lentes (rayons de plus de 1 200 m)
    a1, a2 = rng.uniform(40, 90), rng.uniform(10, 28)
    l1, l2 = rng.uniform(2600, 3600), rng.uniform(1300, 1800)
    p1, p2 = rng.uniform(0, 2 * np.pi, 2)
    wave = lambda x: a1 * np.sin(2 * np.pi * x / l1 + p1) + a2 * np.sin(2 * np.pi * x / l2 + p2)  # noqa: E731
    # villes et campagne au nord de l'autoroute, d'ouest en est
    gaps, x, mids = (rng.uniform(600, 900), rng.uniform(1900, 2600)), 0.0, []
    for k, net in enumerate(parts):
        b = net.bounds
        mid = x + (b[2] - b[0]) / 2
        if k and mid - mids[-1] < 1450:
            x += 1450 - (mid - mids[-1])
            mid = x + (b[2] - b[0]) / 2
        near = wave(np.linspace(x - 100, x + b[2] - b[0] + 100, 50)).max()
        _place(net, x - b[0], near + rng.uniform(330, 400) - b[1])
        mids.append(mid)
        x += (b[2] - b[0]) + (gaps[k] if k < 2 else 0.0)
    xs = np.arange(-1500.0, x + 1500.0, 1.0)
    centre = resample(np.stack([xs, wave(xs)], 1), 1.0)
    cum = np.r_[0.0, np.cumsum(np.linalg.norm(np.diff(centre, axis=0), axis=1))]

    B = _Builder()
    groups = [B.add_net(net, z) for net, z in zip(parts, (CITY_A, COUNTRY, CITY_B))]
    normal = _offset(centre, 1.0) - centre

    def side(s, d):
        i = np.clip(np.round(np.asarray(s)).astype(int), 0, len(centre) - 1)
        return centre[i] + normal[i] * np.asarray(d)[..., None]

    names = list(rng.permutation(NAMES)[:3])
    hubs = []
    for k in range(3):
        s0 = float(cum[int(np.argmin(np.abs(centre[:, 0] - mids[k])))])
        north, south = B.node(side(s0, NODE_AWAY), LINK), B.node(side(s0, -NODE_AWAY), LINK)
        B.add(north, south, resample(np.stack([B.nodes[north], B.nodes[south]]), SAMPLE_STEP), 50 * KMH, BRIDGE)
        hub = Interchange(str(names[k]), north, south, s0)
        for way, node, sg in ((EAST, south, -1.0), (WEST, north, 1.0)):
            ahead = 1.0 if way == EAST else -1.0                # sens de la marche le long de l'axe central
            for leaving in (False, True):
                u = np.linspace(0.0, RAMP, int(RAMP) + 1)       # du carrefour vers l'autoroute
                d = half + (NODE_AWAY - half) * 0.5 * (1 + np.cos(np.pi * u / RAMP))
                pts = side(s0 + (ahead if not leaving else -ahead) * u, sg * d)
                pts[0] = B.nodes[node]
                end = B.node(pts[-1], RAMPS)
                if leaving:
                    B.add(end, node, resample(pts[::-1], SAMPLE_STEP), 70 * KMH, RAMPS)
                    hub.off[way] = (end, node)
                else:
                    B.add(node, end, resample(pts, SAMPLE_STEP), 70 * KMH, RAMPS)
                    hub.on[way] = (node, end)
        if not B.link(rng, [north], groups[k], 70 * KMH, 1, amp=0.05):
            return None
        hubs.append(hub)
    if B.link(rng, groups[0], groups[1], 80 * KMH, 2) < 1 or B.link(rng, groups[1], groups[2], 90 * KMH, 2) < 1:
        return None

    nodes = np.array(B.nodes)
    net = RoadNetwork("region", nodes, B.roads, _compute_junction_radii(nodes, B.roads))
    for r in net.roads:                                         # chaque route doit garder une vraie longueur entre ses deux carrefours
        if r.length < net.junction_radius[r.a] + net.junction_radius[r.b] + 20.0:
            return None
    zone, node_zone = np.array(B.zone), np.array(B.node_zone)
    urban = np.isin(zone, (CITY_A, CITY_B))
    force = {h.south: STOP_SIGN for h in hubs} | {h.north: LIGHT for h in hubs}
    rules = with_priorities(net, place_rules(net, np.random.default_rng(seed + 104_729), urban, set(np.nonzero(zone >= RAMPS)[0]), force))

    axis = [_with_heading(_offset(centre, -half)), _with_heading(_offset(centre, half)[::-1])]
    axis = [_with_heading(resample(a[:, :2], 1.0)) for a in axis]
    where = lambda a, p: float(np.argmin(((a[:, :2] - p) ** 2).sum(1)))  # noqa: E731
    merge = [{i: where(axis[w], nodes[h.on[w][1]]) for i, h in enumerate(hubs)} for w in (EAST, WEST)]
    leave = [{i: where(axis[w], nodes[h.off[w][0]]) for i, h in enumerate(hubs)} for w in (EAST, WEST)]
    region = Region(seed, net, rules, zone, node_zone, Highway(lanes, axis, merge, leave, centre), hubs,
                    {CITY_A: names[0], COUNTRY: names[1], CITY_B: names[2]})
    region.open = _open_ways(region)
    if len(region.open) < 1.5 * len(net.roads):                 # une bonne partie serait inaccessible
        return None
    region.sdf, region.x0, region.y0 = rasterize(net, region.res)
    return region


# ----------------------------------------------------------------------------------------------
# Itinéraires d'un point à un autre, par la route ou par l'autoroute
# ----------------------------------------------------------------------------------------------

@dataclass(frozen=True)
class Spot:
    """Un endroit de la région : sur la route `road`, en venant du noeud `start`, à `s` mètres de ce noeud (axe de la route)."""
    road: int
    start: int
    s: float


def _open_ways(region: Region) -> frozenset:
    """Plus grand ensemble de sens de circulation tous reliés entre eux, compte tenu des virages impossibles et des sens uniques."""
    net = region.net
    ways = [(r, u) for r, road in enumerate(net.roads) for u in (road.a, road.b) if region.oneway(r, u)]
    num, fast = {w: i for i, w in enumerate(ways)}, region.shortcuts()
    src, dst = [], []
    for (r, u), i in num.items():
        v = net.roads[r].other(u)
        nxt = [(q, v) for q in net.incident(v) if q != r and (q, v) in num and _can_turn(net, r, q, v)]
        nxt += [(net.incident(f[0])[0], f[0]) for f in fast.get(v, ())]
        src += [i] * len(nxt)
        dst += [num[w] for w in nxt]
    _, group = connected_components(csr_matrix((np.ones(len(src)), (src, dst)), (len(ways), len(ways))), connection="strong")
    return frozenset(w for w, g in zip(ways, group) if g == np.bincount(group).argmax())


@dataclass
class Leg:
    """Une étape : par la route (suite de noeuds) ou par l'autoroute (sens, échangeurs d'entrée et de sortie)."""
    nodes: list[int] | None = None
    way: int = 0
    enter: int = 0
    leave: int = 0

    @property
    def fast(self) -> bool:
        return self.nodes is None


def _can_turn(net: RoadNetwork, r1: int | None, r2: int, n: int) -> bool:
    """Tourner de r1 vers r2 au noeud n est-il faisable ? Pas d'épingle : moins de 42° entre les deux routes, on ne passe pas (l'entraînement n'en contient pas)."""
    if r1 is None:
        return True
    v = [p[min(14, len(p) - 1)] - p[0] for p in (net.roads[r1].points_from(n), net.roads[r2].points_from(n))]
    c = v[0] @ v[1] / (np.linalg.norm(v[0]) * np.linalg.norm(v[1]))
    return bool(np.degrees(np.arccos(np.clip(c, -1, 1))) > 42.0)


def plan(region: Region, a: Spot, b: Spot) -> list[Leg]:
    """Trajet le plus rapide de a vers b, sans demi-tour. Les coûts sont des secondes ; un carrefour compte pour quelques secondes."""
    net, zone = region.net, region.zone
    fast = region.shortcuts()
    out: dict = {n: [] for n in range(len(net.nodes))}
    for r, road in enumerate(net.roads):
        for u in (road.a, road.b):
            if region.oneway(r, u):
                wait = 9.0 if zone[r] in (CITY_A, CITY_B) else (2.0 if zone[r] >= RAMPS else 5.0)
                out[u].append((road.other(u), road.length / (0.8 * road.speed_limit) + wait, r))
    came = {(x, road.other(x)): r for r, road in enumerate(net.roads) for x in (road.a, road.b)}
    first = net.roads[a.road].other(a.start)
    goal = (b.start, net.roads[b.road].other(b.start))
    if a.road == b.road and a.start == b.start and b.s > a.s + 25.0:
        return [Leg([a.start, first])]
    start = (a.start, first)
    cost, prev, heap = {start: 0.0}, {}, [(0.0, start)]
    while heap:
        c, (u, v) = heapq.heappop(heap)
        if c > cost[(u, v)]:
            continue
        if (u, v) == goal and (u, v) in prev:
            break
        step = [(w, k) for w, k, r in out[v] if w != u and _can_turn(net, came.get((u, v)), r, v)]
        step += [(w, L / 33.0 + 3.0) for w, L, *_ in fast.get(v, ())]
        for w, k in step:
            if c + k < cost.get((v, w), np.inf) or ((v, w) == goal and (v, w) not in prev):
                cost[(v, w)] = c + k
                prev[(v, w)] = (u, v)
                heapq.heappush(heap, (c + k, (v, w)))
    if goal not in prev:
        raise ValueError("aucun trajet entre ces deux endroits")
    edges = [goal]
    while edges[-1] != start or len(edges) == 1:
        edges.append(prev[edges[-1]])
        if edges[-1] == start:
            break
    edges.reverse()
    legs, nodes = [], [edges[0][0]]
    for u, v in edges:
        jump = next((f for f in fast.get(u, ()) if f[0] == v), None)
        if jump is not None:
            legs.append(Leg(nodes))
            legs.append(Leg(None, jump[2], jump[3], jump[4]))
            nodes = [v]
        else:
            nodes.append(v)
    legs.append(Leg(nodes))
    return legs
