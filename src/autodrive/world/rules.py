"""Signalisation procédurale : feux tricolores, panneaux stop, passages piétons.

- Feux : carrefours de 3 branches ou plus. Les branches opposées sont au vert en même temps ;
  chaque groupe a son vert, puis 3 s d'orange et 2 s de rouge intégral. L'état d'un feu est une
  fonction analytique du temps (pas d'état à simuler).
- Stop : une partie des carrefours non équipés de feux.
- Passages piétons : à l'entrée de certains carrefours (la ligne d'arrêt est alors reculée avant
  le passage) et en milieu de rue.
"""
from __future__ import annotations

from dataclasses import dataclass, field

import numpy as np

from .roadnet import ROAD_HALF_WIDTH, RoadNetwork

LIGHT, STOP_SIGN, YIELD = 1, 2, 3
TURN = 5                       # aucun panneau : tourner à gauche en quittant la route prioritaire, donc laisser passer ceux d'en face
YELLOW_S, ALL_RED_S = 3.0, 2.0
CROSSWALK_WIDTH = 3.0          # largeur de la bande piétonne (m)
SIDEWALK = 1.5                 # les piétons attendent sur le trottoir, à cette distance du bord


@dataclass
class Approach:
    """Une entrée de carrefour contrôlée (feu ou stop)."""
    node: int
    road: int
    kind: int                  # LIGHT, STOP_SIGN, YIELD ou TURN
    stop_dist: float           # distance centre du carrefour -> ligne d'arrêt, le long de la route
    cycle: float = 0.0         # feux uniquement : durée du cycle, décalage, fenêtre de vert [g0, g1)
    offset: float = 0.0
    g0: float = 0.0
    g1: float = 0.0


@dataclass
class Crosswalk:
    road: int
    s_road: float              # abscisse depuis road.a
    x: float
    y: float
    heading: float             # cap de la route (sens a -> b)
    half_len: float = ROAD_HALF_WIDTH + SIDEWALK


@dataclass
class MapRules:
    approaches: list[Approach] = field(default_factory=list)
    crosswalks: list[Crosswalk] = field(default_factory=list)
    junction_kind: dict[int, int] = field(default_factory=dict)   # noeud -> 0 libre / LIGHT / STOP_SIGN
    stop_dist: dict[tuple[int, int], float] = field(default_factory=dict)   # (noeud, route) -> distance

    def approach_at(self, node: int, road: int) -> int:
        for i, a in enumerate(self.approaches):
            if a.node == node and a.road == road:
                return i
        return -1

    def crosswalks_on(self, road: int) -> list[int]:
        return [i for i, c in enumerate(self.crosswalks) if c.road == road]


def light_state(cycle, offset, g0, g1, t):
    """0 = vert, 1 = orange, 2 = rouge (vectorisé)."""
    tc = np.mod(t + offset, cycle)
    return np.where((tc >= g0) & (tc < g1), 0, np.where((tc >= g1) & (tc < g1 + YELLOW_S), 1, 2))


def _point_on_road(net: RoadNetwork, road: int, s: float):
    pts = net.roads[road].pts
    seg = np.linalg.norm(np.diff(pts, axis=0), axis=1)
    cum = np.r_[0.0, np.cumsum(seg)]
    x, y = np.interp(s, cum, pts[:, 0]), np.interp(s, cum, pts[:, 1])
    k = int(np.clip(np.searchsorted(cum, s), 1, len(pts) - 1))
    d = pts[k] - pts[k - 1]
    return float(x), float(y), float(np.arctan2(d[1], d[0]))


def _phase_groups(net: RoadNetwork, node: int, roads: list[int]) -> list[list[int]]:
    """Regroupe les branches opposées (écart angulaire > 135°) dans la même phase."""
    ang = {}
    for r in roads:
        p = net.roads[r].points_from(node)
        v = p[min(8, len(p) - 1)] - p[0]
        ang[r] = np.arctan2(v[1], v[0])
    pairs = []
    for i, a in enumerate(roads):
        for b in roads[i + 1:]:
            diff = abs(np.angle(np.exp(1j * (ang[a] - ang[b]))))
            if diff > np.radians(135):
                pairs.append((abs(np.pi - diff), a, b))
    used, groups = set(), []
    for _, a, b in sorted(pairs):
        if a not in used and b not in used:
            groups.append([a, b])
            used |= {a, b}
    groups += [[r] for r in roads if r not in used]
    return groups


def place_rules(net: RoadNetwork, rng: np.random.Generator, urban=None, bare=(), force=None) -> MapRules:
    """urban : pour une région, un booléen par route (en ville ou non) ; bare : routes sans passage piéton (bretelles, ponts) ;
    force : signalisation imposée à certains noeuds."""
    urban = np.full(len(net.roads), net.kind == "city") if urban is None else np.asarray(urban, bool)
    p_stop = 0.5
    rules = MapRules()
    deg = net.degree()
    lengths = [r.length for r in net.roads]

    for n in range(len(net.nodes)):
        inc = net.incident(n)
        rj = float(net.junction_radius[n])
        kind = 0
        city = bool(len(inc)) and 2 * int(urban[inc].sum()) >= len(inc)
        p_light, p_cw_junction = (0.7, 0.45) if city else (0.35, 0.1)
        if deg[n] >= 3:
            u = rng.random()
            kind = LIGHT if u < p_light else (STOP_SIGN if u < p_light + (1 - p_light) * p_stop else 0)
        if force and n in force:
            kind = force[n]
        rules.junction_kind[n] = kind
        timing = {}
        if kind == LIGHT:
            groups = _phase_groups(net, n, inc)
            greens = rng.uniform(10.0, 22.0, len(groups))
            cycle = float(np.sum(greens + YELLOW_S + ALL_RED_S))
            offset = float(rng.uniform(0, cycle))
            start = 0.0
            for g, dur in zip(groups, greens):
                for r in g:
                    timing[r] = (start, start + float(dur))
                start += float(dur) + YELLOW_S + ALL_RED_S
        for r in inc:
            road = net.roads[r]
            other_r = float(net.junction_radius[road.other(n)])
            room = lengths[r] - rj - other_r
            has_cw = deg[n] >= 3 and room > 30 and rng.random() < p_cw_junction and r not in bare
            stop_dist = rj + 1.0
            if has_cw:
                d_cw = rj + 1.0 + CROSSWALK_WIDTH / 2
                s_from_a = d_cw if road.a == n else lengths[r] - d_cw
                x, y, h = _point_on_road(net, r, s_from_a)
                rules.crosswalks.append(Crosswalk(r, s_from_a, x, y, h))
                stop_dist = d_cw + CROSSWALK_WIDTH / 2 + 1.0
            rules.stop_dist[(n, r)] = stop_dist
            if kind == LIGHT:
                g0, g1 = timing[r]
                rules.approaches.append(Approach(n, r, LIGHT, stop_dist, cycle, offset, g0, g1))
            elif kind == STOP_SIGN:
                rules.approaches.append(Approach(n, r, STOP_SIGN, stop_dist))

    # passages en milieu de rue
    for r, road in enumerate(net.roads):
        ra, rb = net.junction_radius[road.a], net.junction_radius[road.b]
        if lengths[r] - ra - rb > 60 and rng.random() < (0.35 if urban[r] else 0.05) and r not in bare:
            s = ra + (lengths[r] - ra - rb) * rng.uniform(0.35, 0.65)
            x, y, h = _point_on_road(net, r, s)
            rules.crosswalks.append(Crosswalk(r, s, x, y, h))
    return rules


def with_priorities(net: RoadNetwork, rules: MapRules) -> MapRules:
    """La même carte, avec une route prioritaire à chaque carrefour sans feux.

    La paire de branches la plus droite est prioritaire et n'a plus de panneau. Les autres ont un stop là où il y en
    avait déjà un, un « cédez le passage » aux carrefours jusqu'ici sans signalisation.
    """
    out = MapRules([], rules.crosswalks, dict(rules.junction_kind), rules.stop_dist)
    out.approaches = [a for a in rules.approaches if a.kind == LIGHT]
    deg = net.degree()
    for n in range(len(net.nodes)):
        kind = rules.junction_kind.get(n, 0)
        if kind == LIGHT or deg[n] < 3:
            continue
        inc = net.incident(n)
        main = _phase_groups(net, n, inc)[0]
        if len(main) < 2:                              # aucune paire assez droite : carrefour laissé tel quel
            out.approaches += [a for a in rules.approaches if a.node == n]
            continue
        sign = STOP_SIGN if kind == STOP_SIGN else YIELD
        out.junction_kind[n] = sign
        out.approaches += [Approach(n, r, sign, rules.stop_dist[(n, r)]) for r in inc if r not in main]
        out.approaches += [Approach(n, r, TURN, rules.stop_dist[(n, r)]) for r in main if (n, r) in rules.stop_dist]
    return out


def main_roads(net: RoadNetwork, rules: MapRules, node: int) -> list[int]:
    """Branches prioritaires d'un carrefour à stop ou cédez le passage (vide : aucune, tout le monde a un panneau)."""
    signed = {a.road for a in rules.approaches if a.node == node and a.kind in (STOP_SIGN, YIELD)}
    return [r for r in net.incident(node) if r not in signed] if signed else []
