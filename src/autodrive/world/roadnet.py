"""Réseau routier procédural : un graphe de carrefours et la géométrie des routes.

Deux générateurs :
- `generate_city`        : grille déformée, rues droites, 30 ou 50 km/h.
- `generate_countryside` : points dispersés reliés par triangulation, routes sinueuses, 50 à 90 km/h.

Convention : circulation à droite, une voie par sens, coordonnées en mètres.
"""
from __future__ import annotations

import heapq
from dataclasses import dataclass

import numpy as np
from scipy.interpolate import CubicSpline
from scipy.spatial import Delaunay

LANE_WIDTH = 3.5          # largeur d'une voie (m)
SHOULDER = 0.5            # bas-côté roulable de chaque côté (m)
ROAD_HALF_WIDTH = LANE_WIDTH + SHOULDER
SAMPLE_STEP = 1.0         # pas d'échantillonnage de l'axe des routes (m)
KMH = 1 / 3.6


@dataclass
class Road:
    a: int                 # noeud de départ
    b: int                 # noeud d'arrivée
    pts: np.ndarray        # (k, 2) axe central de a vers b ; pts[0] = noeud a, pts[-1] = noeud b
    speed_limit: float     # m/s

    @property
    def length(self) -> float:
        return float(np.linalg.norm(np.diff(self.pts, axis=0), axis=1).sum())

    def other(self, n: int) -> int:
        return self.b if n == self.a else self.a

    def points_from(self, n: int) -> np.ndarray:
        """Axe central orienté depuis le noeud n."""
        return self.pts if n == self.a else self.pts[::-1]


@dataclass
class RoadNetwork:
    kind: str
    nodes: np.ndarray                  # (N, 2)
    roads: list[Road]
    junction_radius: np.ndarray        # (N,) distance noeud -> début des voies (zone de carrefour)

    def incident(self, n: int) -> list[int]:
        return [i for i, r in enumerate(self.roads) if r.a == n or r.b == n]

    def road_between(self, u: int, v: int) -> int:
        for i, r in enumerate(self.roads):
            if (r.a == u and r.b == v) or (r.a == v and r.b == u):
                return i
        raise KeyError((u, v))

    def degree(self) -> np.ndarray:
        d = np.zeros(len(self.nodes), int)
        for r in self.roads:
            d[r.a] += 1
            d[r.b] += 1
        return d

    def shortest_path(self, src: int, dst: int, weights: np.ndarray | None = None) -> list[int] | None:
        """Dijkstra (A* sans heuristique : les graphes font quelques dizaines de noeuds)."""
        w = weights if weights is not None else np.array([r.length for r in self.roads])
        adj: dict[int, list[tuple[int, float]]] = {i: [] for i in range(len(self.nodes))}
        for i, r in enumerate(self.roads):
            adj[r.a].append((r.b, w[i]))
            adj[r.b].append((r.a, w[i]))
        dist = {src: 0.0}
        prev: dict[int, int] = {}
        heap = [(0.0, src)]
        while heap:
            d, u = heapq.heappop(heap)
            if u == dst:
                break
            if d > dist.get(u, np.inf):
                continue
            for v, wv in adj[u]:
                nd = d + wv
                if nd < dist.get(v, np.inf):
                    dist[v] = nd
                    prev[v] = u
                    heapq.heappush(heap, (nd, v))
        if dst not in dist:
            return None
        path = [dst]
        while path[-1] != src:
            path.append(prev[path[-1]])
        return path[::-1]

    @property
    def bounds(self) -> tuple[float, float, float, float]:
        allp = np.concatenate([r.pts for r in self.roads])
        return float(allp[:, 0].min()), float(allp[:, 1].min()), float(allp[:, 0].max()), float(allp[:, 1].max())


# ----------------------------------------------------------------------------------------------
# Outils géométriques
# ----------------------------------------------------------------------------------------------

def resample(pts: np.ndarray, step: float) -> np.ndarray:
    """Rééchantillonne une polyligne à pas constant (en abscisse curviligne)."""
    seg = np.linalg.norm(np.diff(pts, axis=0), axis=1)
    s = np.r_[0.0, np.cumsum(seg)]
    n = max(int(np.ceil(s[-1] / step)), 1)
    s_new = np.linspace(0.0, s[-1], n + 1)
    return np.stack([np.interp(s_new, s, pts[:, 0]), np.interp(s_new, s, pts[:, 1])], axis=1)


def curvature(pts: np.ndarray) -> np.ndarray:
    d1 = np.gradient(pts, axis=0)
    d2 = np.gradient(d1, axis=0)
    num = d1[:, 0] * d2[:, 1] - d1[:, 1] * d2[:, 0]
    den = np.maximum((d1 ** 2).sum(1) ** 1.5, 1e-9)
    return num / den


def _connected(n_nodes: int, edges: list[tuple[int, int]]) -> bool:
    if n_nodes == 0:
        return True
    adj = {i: [] for i in range(n_nodes)}
    for a, b in edges:
        adj[a].append(b)
        adj[b].append(a)
    seen = {0}
    stack = [0]
    while stack:
        u = stack.pop()
        for v in adj[u]:
            if v not in seen:
                seen.add(v)
                stack.append(v)
    return len(seen) == n_nodes


def _segments_intersect(p: np.ndarray, q: np.ndarray) -> bool:
    """Teste si deux polylignes (k,2) et (m,2) se croisent (test vectorisé segment/segment)."""
    a, b = p[:-1], p[1:]
    c, d = q[:-1], q[1:]
    lo = np.minimum(a, b)[:, None]
    hi = np.maximum(a, b)[:, None]
    lo2 = np.minimum(c, d)[None]
    hi2 = np.maximum(c, d)[None]
    box = np.all((lo <= hi2) & (lo2 <= hi), axis=-1)
    if not box.any():
        return False
    i, j = np.nonzero(box)

    def cross(u, v):
        return u[:, 0] * v[:, 1] - u[:, 1] * v[:, 0]

    A, B, C, D = a[i], b[i], c[j], d[j]
    d1 = cross(B - A, C - A)
    d2 = cross(B - A, D - A)
    d3 = cross(D - C, A - C)
    d4 = cross(D - C, B - C)
    return bool(np.any((d1 * d2 < 0) & (d3 * d4 < 0)))


def _compute_junction_radii(nodes: np.ndarray, roads: list[Road]) -> np.ndarray:
    """Rayon de la zone de carrefour : assez grand pour que les chaussées ne se chevauchent plus."""
    radii = np.full(len(nodes), 6.0)
    for n in range(len(nodes)):
        dirs = []
        for r in roads:
            if r.a == n or r.b == n:
                p = r.points_from(n)
                k = min(8, len(p) - 1)
                v = p[k] - p[0]
                dirs.append(np.arctan2(v[1], v[0]))
        if len(dirs) < 2:
            continue
        ang = np.sort(np.mod(dirs, 2 * np.pi))
        gaps = np.diff(np.r_[ang, ang[0] + 2 * np.pi])
        theta = max(float(gaps.min()), np.radians(20))
        radii[n] = max(9.0, ROAD_HALF_WIDTH / np.tan(theta / 2) + 4.0)
    return radii


# ----------------------------------------------------------------------------------------------
# Ville
# ----------------------------------------------------------------------------------------------

def generate_city(rng: np.random.Generator) -> RoadNetwork:
    nx, ny = int(rng.integers(4, 7)), int(rng.integers(4, 7))
    xs = np.r_[0.0, np.cumsum(rng.uniform(70, 120, nx - 1))]
    ys = np.r_[0.0, np.cumsum(rng.uniform(70, 120, ny - 1))]
    gx, gy = np.meshgrid(xs, ys, indexing="ij")
    nodes = np.stack([gx.ravel(), gy.ravel()], axis=1) + rng.uniform(-8, 8, (nx * ny, 2))
    idx = lambda i, j: i * ny + j  # noqa: E731

    # limitation de vitesse par « rue » (ligne ou colonne de la grille)
    lim_x = rng.choice([30 * KMH, 50 * KMH], size=ny, p=[0.35, 0.65])   # rues horizontales (j fixe)
    lim_y = rng.choice([30 * KMH, 50 * KMH], size=nx, p=[0.35, 0.65])   # rues verticales (i fixe)
    edges, limits = [], []
    for i in range(nx):
        for j in range(ny):
            if i + 1 < nx:
                edges.append((idx(i, j), idx(i + 1, j)))
                limits.append(lim_x[j])
            if j + 1 < ny:
                edges.append((idx(i, j), idx(i, j + 1)))
                limits.append(lim_y[i])

    # suppression aléatoire de tronçons, en gardant le graphe connexe et sans impasse
    order = rng.permutation(len(edges))
    keep = np.ones(len(edges), bool)
    for e in order:
        if rng.random() > 0.15:
            continue
        keep[e] = False
        kept = [edges[k] for k in range(len(edges)) if keep[k]]
        deg = np.bincount(np.array(kept).ravel(), minlength=len(nodes))
        if deg.min() < 2 or not _connected(len(nodes), kept):
            keep[e] = True

    roads = []
    for k in np.nonzero(keep)[0]:
        a, b = edges[k]
        pts = resample(np.stack([nodes[a], nodes[b]]), SAMPLE_STEP)
        roads.append(Road(a, b, pts, float(limits[k])))
    return RoadNetwork("city", nodes, roads, _compute_junction_radii(nodes, roads))


# ----------------------------------------------------------------------------------------------
# Campagne
# ----------------------------------------------------------------------------------------------

def _poisson_disc(rng, size: float, r: float, tries: int = 4000) -> np.ndarray:
    pts: list[np.ndarray] = []
    for _ in range(tries):
        p = rng.uniform(0, size, 2)
        if all(np.linalg.norm(p - q) >= r for q in pts):
            pts.append(p)
    return np.array(pts)


def _curvy_road(rng, a: np.ndarray, b: np.ndarray, amp: float) -> np.ndarray:
    """Route sinueuse de a vers b : spline passant par des points de contrôle décalés latéralement."""
    chord = b - a
    L = float(np.linalg.norm(chord))
    t_hat = chord / L
    n_hat = np.array([-t_hat[1], t_hat[0]])
    n_ctrl = int(rng.integers(1, 3)) if L > 250 else 1
    fr = np.sort(rng.uniform(0.25, 0.75, n_ctrl)) if n_ctrl > 1 else np.array([0.5])
    offs = rng.uniform(-amp, amp, n_ctrl) * L
    ctrl = np.vstack([a, a + fr[:, None] * chord + offs[:, None] * n_hat, b])
    u = np.r_[0.0, fr, 1.0]
    cs = CubicSpline(u, ctrl, bc_type="natural")
    dense = cs(np.linspace(0, 1, max(int(L / 2), 30)))
    return resample(dense, SAMPLE_STEP)


def generate_countryside(rng: np.random.Generator) -> RoadNetwork:
    size = float(rng.uniform(800, 1100))
    nodes = _poisson_disc(rng, size, r=170.0)
    tri = Delaunay(nodes)
    cand = set()
    for s in tri.simplices:
        for i in range(3):
            a, b = sorted((int(s[i]), int(s[(i + 1) % 3])))
            cand.add((a, b))
    cand = sorted(cand, key=lambda e: np.linalg.norm(nodes[e[0]] - nodes[e[1]]))
    cand = [e for e in cand if np.linalg.norm(nodes[e[0]] - nodes[e[1]]) < 420]

    # arbre couvrant minimal (Kruskal) + quelques arêtes en plus pour créer des boucles
    parent = list(range(len(nodes)))

    def find(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    edges = []
    for a, b in cand:
        ra, rb = find(a), find(b)
        if ra != rb:
            parent[ra] = rb
            edges.append((a, b))
        elif rng.random() < 0.35:
            edges.append((a, b))

    # pas d'angles trop aigus entre deux routes d'un même carrefour
    changed = True
    while changed:
        changed = False
        for n in range(len(nodes)):
            inc = [e for e in edges if n in e]
            if len(inc) < 2:
                continue
            ang = []
            for e in inc:
                m = e[1] if e[0] == n else e[0]
                v = nodes[m] - nodes[n]
                ang.append(np.arctan2(v[1], v[0]))
            o = np.argsort(np.mod(ang, 2 * np.pi))
            a_sorted = np.mod(np.array(ang)[o], 2 * np.pi)
            gaps = np.diff(np.r_[a_sorted, a_sorted[0] + 2 * np.pi])
            k = int(np.argmin(gaps))
            if gaps[k] < np.radians(40):
                e1, e2 = inc[o[k]], inc[o[(k + 1) % len(inc)]]
                L1 = np.linalg.norm(nodes[e1[0]] - nodes[e1[1]])
                L2 = np.linalg.norm(nodes[e2[0]] - nodes[e2[1]])
                drop = e1 if L1 > L2 else e2
                trial = [e for e in edges if e != drop]
                if _connected(len(nodes), trial):
                    edges = trial
                    changed = True
                    break

    # pas de cul-de-sac
    deg = np.bincount(np.array(edges).ravel(), minlength=len(nodes))
    keep_nodes = np.nonzero(deg >= 2)[0]
    while len(keep_nodes) < len(nodes):
        remap = {int(o): i for i, o in enumerate(keep_nodes)}
        edges = [(remap[a], remap[b]) for a, b in edges if a in remap and b in remap]
        nodes = nodes[keep_nodes]
        deg = np.bincount(np.array(edges).ravel(), minlength=len(nodes))
        keep_nodes = np.nonzero(deg >= 2)[0]

    # géométrie sinueuse : rayon de courbure minimal 45 m, pas de croisement sans carrefour
    roads: list[Road] = []
    for a, b in edges:
        amp = 0.12
        for _ in range(6):
            pts = _curvy_road(rng, nodes[a], nodes[b], amp)
            ok = np.abs(curvature(pts)).max() < 1 / 45.0
            if ok:
                for r in roads:
                    if len({a, b} & {r.a, r.b}) == 0 and _segments_intersect(pts, r.pts):
                        ok = False
                        break
            if ok:
                break
            amp *= 0.5
        else:
            pts = resample(np.stack([nodes[a], nodes[b]]), SAMPLE_STEP)
        lim = float(rng.choice([50, 70, 80, 90], p=[0.15, 0.3, 0.3, 0.25])) * KMH
        roads.append(Road(a, b, pts, lim))
    return RoadNetwork("countryside", nodes, roads, _compute_junction_radii(nodes, roads))


GENERATORS = {"city": generate_city, "countryside": generate_countryside}


def generate(kind: str, seed: int) -> RoadNetwork:
    return GENERATORS[kind](np.random.default_rng(seed))
