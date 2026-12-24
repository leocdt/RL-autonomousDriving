"""Voies, raccords de carrefour et itinéraires.

Un itinéraire est une suite de noeuds du graphe (calculée par Dijkstra). On le transforme en une
polyligne dense (pas de 0,5 m) qui suit la voie de droite, avec des raccords en courbe de Bézier
dans les carrefours. Chaque point porte : position, cap, abscisse curviligne, courbure,
vitesse limite et vitesse conseillée (anticipation des virages).
"""
from __future__ import annotations

import numpy as np

from .roadnet import LANE_WIDTH, RoadNetwork, curvature, resample
from .rules import TURN, main_roads

ROUTE_STEP = 0.5          # pas des points d'itinéraire (m)
A_LAT_COMFORT = 2.5       # accélération latérale confortable (m/s²) -> vitesse max en virage
B_COMFORT = 2.0           # décélération confortable (m/s²) -> vitesse conseillée

# colonnes du tableau d'itinéraire
RX, RY, RH, RS, RK, RVLIM, RVADV, RJUNC = range(8)
ROUTE_COLS = 8


def lane_polyline(net: RoadNetwork, road_idx: int, from_node: int) -> np.ndarray:
    """Axe de la voie de droite de la route `road_idx`, parcourue depuis `from_node`, hors carrefours."""
    road = net.roads[road_idx]
    to_node = road.other(from_node)
    pts = road.points_from(from_node)
    s = np.r_[0.0, np.cumsum(np.linalg.norm(np.diff(pts, axis=0), axis=1))]
    s0, s1 = net.junction_radius[from_node], s[-1] - net.junction_radius[to_node]
    if s1 - s0 < 2.0:
        raise ValueError("route trop courte pour ses carrefours")
    keep = (s > s0 + 1e-6) & (s < s1 - 1e-6)            # sinon deux points confondus, donc une direction indéfinie
    ss = np.r_[s0, s[keep], s1]
    core = np.stack([np.interp(ss, s, pts[:, 0]), np.interp(ss, s, pts[:, 1])], axis=1)
    t = np.gradient(core, axis=0)
    t /= np.linalg.norm(t, axis=1, keepdims=True)
    right = np.stack([t[:, 1], -t[:, 0]], axis=1)
    return resample(core + right * (LANE_WIDTH / 2), ROUTE_STEP)


def connector(lane_in: np.ndarray, lane_out: np.ndarray) -> np.ndarray:
    """Raccord de Bézier cubique entre la fin d'une voie entrante et le début d'une voie sortante."""
    p0, p3 = lane_in[-1], lane_out[0]
    t0 = lane_in[-1] - lane_in[-3]
    t1 = lane_out[2] - lane_out[0]
    t0 /= np.linalg.norm(t0)
    t1 /= np.linalg.norm(t1)
    d = 0.4 * np.linalg.norm(p3 - p0)
    p1, p2 = p0 + d * t0, p3 - d * t1
    u = np.linspace(0, 1, 100)[:, None]
    bez = (1 - u) ** 3 * p0 + 3 * (1 - u) ** 2 * u * p1 + 3 * (1 - u) * u ** 2 * p2 + u ** 3 * p3
    return resample(bez, ROUTE_STEP)


def junction_connectors(net: RoadNetwork, node: int) -> list[np.ndarray]:
    """Tous les raccords possibles (hors demi-tour) d'un carrefour : sert à dessiner la chaussée."""
    out = []
    inc = net.incident(node)
    for ri in inc:
        lane_in = lane_polyline(net, ri, net.roads[ri].other(node))
        for ro in inc:
            if ro == ri:
                continue
            out.append(connector(lane_in, lane_polyline(net, ro, node)))
    return out


def _leaves_left(net, rules, node: int, out: int, lane, nxt) -> bool:
    """Quitte-t-on la route prioritaire en tournant à gauche ?"""
    h0, h1 = (np.arctan2(*(p[1] - p[0])[::-1]) for p in (lane[-2:], nxt[:2]))
    return out not in main_roads(net, rules, node) and (h1 - h0 + np.pi) % (2 * np.pi) - np.pi > 0.6


def build_route(net: RoadNetwork, path: list[int], rules=None):
    """Polyligne d'itinéraire (P, ROUTE_COLS) pour une suite de noeuds.

    Si `rules` (MapRules) est fourni, renvoie aussi les événements le long de l'itinéraire :
    stops = [(s_ligne, indice_approche)], cws = [(s_passage, indice_passage)], triés par abscisse.
    """
    pieces, limits, junc, lanes = [], [], [], []
    prev_lane = None
    for i in range(len(path) - 1):
        ri = net.road_between(path[i], path[i + 1])
        lane = lane_polyline(net, ri, path[i])
        lim = net.roads[ri].speed_limit
        if prev_lane is not None:
            con = connector(prev_lane, lane)
            pieces.append(con[1:-1])
            limits.append(np.full(len(con) - 2, min(lim, limits[-1][-1])))
            junc.append(np.ones(len(con) - 2))
        lanes.append((len(pieces), ri, path[i], path[i + 1]))
        pieces.append(lane)
        limits.append(np.full(len(lane), lim))
        junc.append(np.zeros(len(lane)))
        prev_lane = lane

    raw = np.concatenate(pieces)
    raw_lim = np.concatenate(limits)
    raw_junc = np.concatenate(junc)
    s_raw = np.r_[0.0, np.cumsum(np.linalg.norm(np.diff(raw, axis=0), axis=1))]
    piece_start = np.r_[0, np.cumsum([len(p) for p in pieces])]
    pts = resample(raw, ROUTE_STEP)
    s = np.r_[0.0, np.cumsum(np.linalg.norm(np.diff(pts, axis=0), axis=1))]
    # report des attributs par plus proche abscisse curviligne
    j = np.clip(np.searchsorted(s_raw, s), 0, len(s_raw) - 1)
    vlim = raw_lim[j]
    is_junc = raw_junc[j]

    d = np.gradient(pts, axis=0)
    heading = np.arctan2(d[:, 1], d[:, 0])
    kappa = curvature(pts)
    kernel = np.ones(9) / 9
    kappa = np.convolve(np.pad(kappa, 4, mode="edge"), kernel, mode="valid")
    v_curve = np.sqrt(A_LAT_COMFORT / np.maximum(np.abs(kappa), 1e-4))
    vlim = np.minimum(vlim, v_curve)

    # vitesse conseillée : on doit pouvoir freiner confortablement avant chaque baisse de limite
    vadv = vlim.copy()
    for k in range(len(vadv) - 2, -1, -1):
        vadv[k] = min(vadv[k], np.sqrt(vadv[k + 1] ** 2 + 2 * B_COMFORT * (s[k + 1] - s[k])))

    route = np.zeros((len(pts), ROUTE_COLS), np.float32)
    route[:, RX], route[:, RY] = pts[:, 0], pts[:, 1]
    route[:, RH], route[:, RS], route[:, RK] = heading, s, kappa
    route[:, RVLIM], route[:, RVADV], route[:, RJUNC] = vlim, vadv, is_junc
    if rules is None:
        return route

    total = float(s[-1])
    stops, cws = [], []
    for k, (pi, ri, u, v) in enumerate(lanes):
        S0 = float(s_raw[piece_start[pi]])
        S1 = float(s_raw[piece_start[pi] + len(pieces[pi]) - 1])
        road = net.roads[ri]
        ru, rv = float(net.junction_radius[u]), float(net.junction_radius[v])
        axis_len = road.length - ru - rv
        scale = (S1 - S0) / max(axis_len, 1e-6)
        if k < len(lanes) - 1:                       # carrefour traversé en fin de voie
            a = rules.approach_at(v, ri)
            if a >= 0 and (rules.approaches[a].kind != TURN or _leaves_left(net, rules, v, lanes[k + 1][1], pieces[pi], pieces[lanes[k + 1][0]])):
                stops.append((S1 - (rules.approaches[a].stop_dist - rv) * scale, a))
        for c in rules.crosswalks_on(ri):
            cw = rules.crosswalks[c]
            s_from_u = cw.s_road if u == road.a else road.length - cw.s_road
            sc = S0 + (s_from_u - ru) * scale
            if 15.0 < sc < total - 8.0:
                cws.append((sc, c))
    return route, sorted(stops), sorted(cws)


def sample_paths(net: RoadNetwork, rng: np.random.Generator, n: int,
                 min_len: float = 250.0, max_len: float = 1500.0, max_tries: int = 2000) -> list[list[int]]:
    """Tire n itinéraires variés : départ/arrivée aléatoires, poids d'arêtes perturbés."""
    lengths = np.array([r.length for r in net.roads])
    paths: list[list[int]] = []
    for _ in range(max_tries):
        if len(paths) >= n:
            break
        a, b = rng.choice(len(net.nodes), 2, replace=False)
        path = net.shortest_path(int(a), int(b), lengths * rng.uniform(1.0, 1.6, len(lengths)))
        if path is None or len(path) < 2:
            continue
        L = sum(net.roads[net.road_between(u, v)].length for u, v in zip(path[:-1], path[1:]))
        if min_len <= L <= max_len:
            paths.append(path)
    return paths
