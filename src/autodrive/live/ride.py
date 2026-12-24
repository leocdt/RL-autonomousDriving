"""Taxi sans conducteur dans une grande région : aller chercher quelqu'un, puis l'emmener là où il veut.

Le trajet enchaîne des étapes. Sur les routes, le modèle « Priorités » conduit, dans la même simulation que d'habitude ;
sur l'autoroute, le modèle d'autoroute. Le relais se fait sur les bretelles, voiture en marche, sans rien recalculer :
même position, même cap, même vitesse. Un superviseur programmé choisit l'itinéraire et demande les deux arrêts.

Images : celles de la ville, ou celles de l'autoroute (`hw`) ; plus `go` : [état, mètres restants] et `pax` : le passager.
"""
from __future__ import annotations

import os
import pickle
from pathlib import Path

import numpy as np

from ..export3d import R2, junction_connectors
from ..sim.drive_env import CAR_LEN, REASONS as ROAD_REASONS
from ..sim.drive_env import DriveConfig
from ..sim.highway import GOAL as HW_GOAL
from ..sim.highway import LANE_W, REASONS as HW_REASONS
from ..sim.highway import RUNNING, SHOULDER, TRAINING_OFF, HighwayConfig, HighwayEnv
from ..world.decor import generate_decor
from ..world.pool import C_S, DEFAULT_CACHE, E_KIND, E_S, MapPool
from ..world.region import (ACCEL, BRIDGE, CITY_A, CITY_B, COUNTRY, DECEL, EAST, LINK, MEDIAN, RAMPS, Region, Spot, generate_region, plan)
from ..world.roadnet import LANE_WIDTH, ROAD_HALF_WIDTH, RoadNetwork, resample
from ..world.routes import RH, RS, RX, RY, build_route
from ..world.rules import TURN
from . import highway as hw
from .crowd import Strollers

VERSION = 6
TO_CLIENT, BOARDING, RIDING, LEAVING = range(4)
WAIT, WALK, INSIDE, OUT = range(4)                 # passager : attend, marche vers la voiture, à bord, s'éloigne
# durées de la montée et de la descente (s) ; l'animation elle-même est dans viewer/scripts/boarding.gd
WALK_V, START_S, ENTER_S, EXIT_AT, CLOSE_S, WAVE_S = 1.35, 0.3, 1.9, 0.9, 1.3, 1.6
TO_PAY_S, PAY_S = 1.7, 4.2                                             # à l'arrivée : aller jusqu'au terminal, payer par carte
BY_DOOR, AROUND, PAY = np.array([-1.0, 1.32]), np.array([-1.65, 2.0]), np.array([-0.43, 1.42])       # (vers l'avant, vers la droite)
FARE, FARE_KM = 2.60, 1.90                                             # prise en charge, puis prix du kilomètre (euros)
CURB = ROAD_HALF_WIDTH + 1.4                       # le passager attend sur le trottoir


# ------------------------------------------------------------------------------------------ la région, prête à afficher
def load_region(seed: int, cache: Path | str = DEFAULT_CACHE) -> tuple[Region, dict]:
    """Région et sa description pour le visualiseur (une quinzaine de secondes la première fois, puis en cache)."""
    f = Path(cache) / f"region_{VERSION}_{seed}.pkl"
    if f.exists():
        with open(f, "rb") as h:
            return pickle.load(h)
    region = generate_region(seed)
    out = region, describe(region)
    f.parent.mkdir(parents=True, exist_ok=True)
    tmp = f.with_suffix(f".{os.getpid()}.tmp")
    with open(tmp, "wb") as h:
        pickle.dump(out, h, protocol=pickle.HIGHEST_PROTOCOL)
    tmp.rename(f)
    return out


def picture(seed: int) -> dict:
    """La région vue du ciel, en plus léger : pour choisir le passager et la destination."""
    return _sketch(*load_region(seed))


def _sketch(region: Region, world: dict) -> dict:
    X, zone = region.net.nodes, region.node_zone
    towns = [[*(X[zone == z].min(0) - 34), *(X[zone == z].max(0) + 34)] for z in (CITY_A, CITY_B)]
    labels = [[float(X[zone == z][:, 0].mean()), float(X[zone == z][:, 1].max()) + 70.0, region.names[z]] for z in (CITY_A, COUNTRY, CITY_B)]
    return {"roads": [{"pts": r["pts"][::4] + [r["pts"][-1]], "zone": r["zone"]} for r in world["roads"]],
            "axes": [[p[:2] for p in a[::8]] for a in world["highway"]["axes"]], "towns": R2(np.array(towns)), "labels": labels,
            "buildings": [[b[0], b[1], b[2], b[3], b[5]] for b in world["decor"]["buildings"]]}


def _sub(region: Region, zones) -> RoadNetwork:
    net = region.net
    keep = [r for r, z in zip(net.roads, region.zone) if z in zones]
    kind = "city" if CITY_A in zones or CITY_B in zones else "countryside"
    return RoadNetwork(kind, net.nodes, keep, net.junction_radius)


def describe(region: Region) -> dict:
    net, rules, H = region.net, region.rules, region.highway
    n = H.lanes
    # rien ne pousse ni ne se construit sur l'autoroute
    sdf = region.sdf.astype(np.float32).copy()
    c = H.centre[::4]
    gy, gx = np.mgrid[0:sdf.shape[0]:8, 0:sdf.shape[1]:8]
    px, py = region.x0 + gx * region.res, region.y0 + gy * region.res
    near = np.abs(np.interp(px, c[:, 0], c[:, 1]) - py) < n * LANE_W + 22.0
    sdf = np.where(np.kron(near, np.ones((8, 8), bool))[:sdf.shape[0], :sdf.shape[1]], 5.0, sdf)
    signals = []
    for i, a in enumerate(rules.approaches):
        if a.kind == TURN:                                         # rien à dessiner
            continue
        pts = net.roads[a.road].points_from(a.node)
        s = np.r_[0.0, np.cumsum(np.linalg.norm(np.diff(pts, axis=0), axis=1))]
        p = np.array([np.interp(a.stop_dist, s, pts[:, 0]), np.interp(a.stop_dist, s, pts[:, 1])])
        k = int(np.clip(np.searchsorted(s, a.stop_dist), 1, len(pts) - 1))
        d = pts[k - 1] - pts[k]
        h = float(np.arctan2(d[1], d[0]))                          # sens d'arrivée au carrefour
        right = np.array([np.sin(h), -np.cos(h)])
        lane, pole = p + right * LANE_WIDTH / 2, p + right * (ROAD_HALF_WIDTH + 0.7)
        signals.append({"id": i, "kind": a.kind, "x": round(float(lane[0]), 2), "y": round(float(lane[1]), 2), "h": round(h, 3),
                        "px": round(float(pole[0]), 2), "py": round(float(pole[1]), 2), "node": int(a.node)})
    roads = [{"pts": R2(resample(r.pts, 2.0)), "a": r.a, "b": r.b, "ra": round(float(net.junction_radius[r.a]), 2),
              "rb": round(float(net.junction_radius[r.b]), 2), "limit": int(round(r.speed_limit * 3.6)), "zone": int(z)}
             for r, z in zip(net.roads, region.zone)]
    nodes = [{"x": round(float(x), 2), "y": round(float(y), 2), "r": round(float(net.junction_radius[i]), 2),
              "kind": int(rules.junction_kind.get(i, 0)), "zone": int(region.node_zone[i]), "connectors": [R2(resample(q, 1.0)) for q in junction_connectors(net, i)]}
             for i, (x, y) in enumerate(net.nodes)]
    walks = [{"x": round(w.x, 2), "y": round(w.y, 2), "h": round(w.heading, 3), "half": round(w.half_len, 2), "road": int(w.road)} for w in rules.crosswalks]
    decor = {}
    for name, zones in (("a", (CITY_A,)), ("c", (COUNTRY, LINK)), ("b", (CITY_B,))):
        decor[name] = generate_decor(_sub(region, zones), sdf, region.x0, region.y0, region.res, region.seed * 7 + len(name) + ord(name))
    rng = np.random.default_rng(region.seed + 5)
    decor["c"]["trees"] += _along(H, n, region, rng)
    axes = [np.round(a[::5], 4).tolist() for a in H.axis]
    aux = [[], []]
    for w in (0, 1):
        for i, h in enumerate(region.interchanges):
            aux[w] += [[round(H.merge[w][i], 1), round(H.merge[w][i] + ACCEL, 1), 0], [round(H.leave[w][i] - DECEL, 1), round(H.leave[w][i], 1), 1]]
    bridges = [{"pts": R2(resample(r.pts, 4.0)), "clear": round(MEDIAN / 2 + n * LANE_W + SHOULDER + 4.0, 1)} for r, z in zip(net.roads, region.zone) if z == BRIDGE]
    allp = np.concatenate([r.pts for r in net.roads] + [H.centre])
    return {"kind": "region", "seed": region.seed, "bounds": R2([*(allp.min(0) - 60), *(allp.max(0) + 60)]), "road_half_width": ROAD_HALF_WIDTH,
            "lane_width": LANE_WIDTH, "roads": roads, "nodes": nodes, "signals": signals,
            "crosswalks": [[w["x"], w["y"], w["h"], w["half"]] for w in walks], "cw_road": [w["road"] for w in walks],
            "decor": {"buildings": sum((d["buildings"] for d in decor.values()), []), "trees": [], "lamps": []}, "zones": decor,
            "names": {str(k): v for k, v in region.names.items()},
            "highway": {"axes": axes, "s0": 0.0, "step": 5.0, "lanes": n, "shoulder": SHOULDER, "limit": 130, "aux": aux, "bridges": bridges,
                        "hubs": [{"name": h.name, "s": [round(H.leave[w][i], 1) for w in (0, 1)]} for i, h in enumerate(region.interchanges)]}}


def _along(H, n: int, region: Region, rng) -> list:
    """Arbres au bord de l'autoroute, hors des bretelles et des routes."""
    c, out = H.centre, []
    t = np.gradient(c, axis=0)
    normal = np.stack([-t[:, 1], t[:, 0]], 1) / np.linalg.norm(t, axis=1, keepdims=True)
    others = np.concatenate([r.pts[::4] for r in region.net.roads])
    for side in (-1, 1):
        s = 0.0
        while s < len(c) - 40:
            s += rng.exponential(48.0)
            for _ in range(int(rng.choice([1, 2, 5, 9], p=[0.35, 0.3, 0.2, 0.15]))):
                i = int(np.clip(s + rng.normal(0, 13), 0, len(c) - 1))
                p = c[i] + normal[i] * side * (n * LANE_W + 24.0 + rng.gamma(1.5, 16.0))
                if np.abs(others - p).max(1).min() > 9.0:
                    out.append([round(float(p[0]), 1), round(float(p[1]), 1), round(float(rng.uniform(0.8, 1.5)), 2), int(rng.integers(0, 2))])
    return out


# ------------------------------------------------------------------------------------------ simulation des routes
def _road_env(base):
    """`LiveEnv` qui peut changer d'itinéraire en route (défini ici pour éviter un import circulaire)."""

    class RegionEnv(base):
        region: Region = None

        def zone_here(self) -> int:
            path = self.pool.route_paths[int(self.route_k[0])]
            i = self.traffic._ego_index(float(self.s[0]))
            key = self.traffic.graph.pieces[self.traffic.route[i][0]].key
            road = key[0] if self.traffic.graph.pieces[self.traffic.route[i][0]].is_lane else key[1]
            return int(self.region.zone[road]) if len(path) else 0

        def in_town(self) -> bool:
            return self.zone_here() in (CITY_A, CITY_B)

        def switch(self, k: int, near_s: float, pose=None, fresh=False):
            """Passe à l'itinéraire k, à l'abscisse near_s environ. fresh : la circulation recommence autour de la voiture."""
            i = np.arange(1)
            self.route_forced = k
            self._assign_route(0, k)
            if pose is not None:
                self.x[:], self.y[:], self.yaw[:], self.v[:] = pose
            r = self.pool.route(k)
            lo, hi = np.searchsorted(r[:, RS], [near_s - 25.0, near_s + 25.0])
            lo, hi = max(int(lo), 0), max(min(int(hi), len(r)), int(lo) + 2)
            self.ridx[0] = lo + int(np.argmin((r[lo:hi, RX] - self.x[0]) ** 2 + (r[lo:hi, RY] - self.y[0]) ** 2))
            self._track(i)
            stops, cws = self.pool.stops(k), self.pool.crosswalk_events(k)
            front = float(self.s[0]) + CAR_LEN / 2
            self.stop_ptr[0] = int(np.searchsorted(stops[:, E_S], front)) if len(stops) else 0
            self.cw_ptr[0] = self.cw_spawn_ptr[0] = int(np.searchsorted(cws[:, C_S], front)) if len(cws) else 0
            self.stop_ok[:] = self.red_now[:] = self.had_stop[:] = self.had_busy[:] = self.yellow_must[:] = False
            self.still_t[:] = 0.0
            self.prev_light[:] = 0
            self.best_s[:], self.s_start[:], self.last_prog[:], self.t[:] = self.s, self.s, 0, 0
            self.prev_action[:] = 0.0
            self.over, self.park_line = False, None
            self.peds.clear(i)
            if self.cross is not None:
                self.cross.reset(i)
            if fresh:
                self.traffic.spawn_initial(self, i, self.rng)
            else:
                self.traffic.reroute(self)
            self._spawn_peds(i)
            self.hazards.reset(self, i)
            self.lidar[i] = self._lidar(i)
            return self._observe(i)

    return RegionEnv


class Axis:
    """Une étape d'autoroute dans le monde : s = 0 à l'arrivée de la bretelle d'entrée."""

    def __init__(self, H, way: int, s0: float):
        self.a, self.way, self.s0 = H.axis[way], way, s0
        k = np.gradient(np.unwrap(self.a[:, 2]))
        self.k = np.convolve(np.pad(k, 10, mode="edge"), np.ones(21) / 21, mode="valid")

    def world(self, s, y):
        u = np.clip(np.asarray(s, float) + self.s0, 0, len(self.a) - 1.001)
        i = u.astype(int)
        w = u - i
        x0, y0, h = (self.a[i, c] * (1 - w) + self.a[i + 1, c] * w for c in range(3))
        return x0 - np.sin(h) * y, y0 + np.cos(h) * y, h

    def locate(self, x: float, y: float) -> tuple[float, float, float]:
        i = int(np.argmin((self.a[:, 0] - x) ** 2 + (self.a[:, 1] - y) ** 2))
        h = float(self.a[i, 2])
        dx, dy = x - self.a[i, 0], y - self.a[i, 1]
        return i + dx * np.cos(h) + dy * np.sin(h) - self.s0, -dx * np.sin(h) + dy * np.cos(h), h


class RegionHighway(HighwayEnv):
    """Le simulateur d'autoroute, sur la courbe réelle de la région."""

    def __init__(self, cfg, seed, axis: Axis, length: float, lanes: int):
        self.axis_k, self.axis_s0 = axis.k, axis.s0
        super().__init__(cfg, seed)
        self.reset()
        self.lanes[:] = lanes
        self.on[:] = False
        self.entry_end[:], self.exit_s[:], self.exit_end[:], self.goal_s[:] = ACCEL, length - DECEL, length, 1e9

    def curvature(self, s, e=slice(None)):
        return np.interp(np.asarray(s, float) + self.axis_s0, np.arange(len(self.axis_k)), self.axis_k)

    def fill(self):
        for _ in range(self.k):
            self._spawn(np.arange(1), first=True)

    def drift(self, s: float, y: float, v: float):
        """La circulation continue pendant que l'agent est encore, ou déjà, sur la bretelle."""
        self.s[:], self.y[:], self.v[:], self.psi[:] = s, y, v, 0.0
        self._traffic(self.cfg.dt)
        ds = self.os - self.s[:, None]
        self.on &= (ds < 400.0) & (ds > -260.0)
        if self.rng.random() < 1.5 * self.cfg.dt:
            self._spawn(np.arange(1), first=False)


# ------------------------------------------------------------------------------------------ choix des lieux
def snap(region: Region, x: float, y: float) -> Spot:
    """Endroit accessible le plus proche d'un clic sur la carte : à droite de la chaussée, loin des carrefours."""
    best = None
    for r, road in enumerate(region.net.roads):
        if region.zone[r] >= RAMPS or road.length < 55.0 or not {(r, road.a), (r, road.b)} & region.open:
            continue
        d = np.hypot(*(road.pts - (x, y)).T)
        i = int(d.argmin())
        if best is None or d[i] < best[0]:
            best = (float(d[i]), r, i)
    _, r, i = best
    return _spot(region, r, i, (x, y))


def _spot(region: Region, r: int, i: int, towards=None) -> Spot:
    net, road = region.net, region.net.roads[r]
    s = np.r_[0.0, np.cumsum(np.linalg.norm(np.diff(road.pts, axis=0), axis=1))]
    ra, rb = float(net.junction_radius[road.a]) + 14.0, float(s[-1] - net.junction_radius[road.b]) - 20.0
    at = float(np.clip(s[i], min(ra, rb), max(ra, rb)))
    side = 1.0
    if towards is not None:                        # le côté de la rue où l'on a cliqué
        k = int(np.clip(i, 1, len(road.pts) - 1))
        t = road.pts[k] - road.pts[k - 1]
        side = t[0] * (towards[1] - road.pts[i][1]) - t[1] * (towards[0] - road.pts[i][0])
    for c in region.rules.crosswalks_on(r):        # pas sur un passage piéton
        if abs(region.rules.crosswalks[c].s_road - at) < 9.0:
            at = min(max(at + 14.0, min(ra, rb)), max(ra, rb))
    ways = [Spot(r, road.a, at), Spot(r, road.b, float(s[-1]) - at)]
    want = ways if side <= 0 else ways[::-1]
    return want[0] if (r, want[0].start) in region.open else want[1]


def random_spot(region: Region, rng, zones=(CITY_A, COUNTRY, CITY_B)) -> Spot:
    rs = [r for r, z in enumerate(region.zone) if z in zones and region.net.roads[r].length > 60 and {(r, region.net.roads[r].a), (r, region.net.roads[r].b)} & region.open]
    r = int(rng.choice(rs))
    s = _spot(region, r, int(rng.integers(len(region.net.roads[r].pts))))
    t = Spot(r, region.net.roads[r].other(s.start), region.net.roads[r].length - s.s)
    return t if rng.random() < 0.5 and (r, t.start) in region.open else s


def place(region: Region, spot: Spot, right: float) -> tuple[float, float, float]:
    """Point à `right` mètres à droite de l'axe de la route, et cap de la voie."""
    pts = region.net.roads[spot.road].points_from(spot.start)
    s = np.r_[0.0, np.cumsum(np.linalg.norm(np.diff(pts, axis=0), axis=1))]
    k = int(np.clip(np.searchsorted(s, spot.s), 1, len(pts) - 1))
    t = (pts[k] - pts[k - 1]) / max(float(np.linalg.norm(pts[k] - pts[k - 1])), 1e-9)
    p = pts[k] + np.array([t[1], -t[0]]) * right
    return float(p[0]), float(p[1]), float(np.arctan2(t[1], t[0]))


def _on_route(route: np.ndarray, p) -> float:
    return float(route[int(np.argmin((route[:, RX] - p[0]) ** 2 + (route[:, RY] - p[1]) ** 2)), RS])


# ------------------------------------------------------------------------------------------ la course
class Ride:
    def __init__(self, engine, o: dict):
        self.o, self.rng = o, np.random.default_rng(o["seed"])
        self.region, self.world = load_region(int(o.get("region") or 1))
        R, rng = self.region, self.rng
        give = lambda key, zones: snap(R, *o[key]) if o.get(key) else random_spot(R, rng, zones)  # noqa: E731
        home = CITY_A if rng.random() < 0.5 else CITY_B
        self.start = give("start", (home,))
        self.client = give("client", (home, COUNTRY))
        self.dest = give("dest", (CITY_A + CITY_B - home, COUNTRY))
        if self.dest.road == self.client.road:
            self.dest = random_spot(R, rng, (COUNTRY,))
        self._sides()
        self._layout()
        self._simulators(engine)

    def _sides(self):
        """Côté de la rue : celui qu'on a choisi si un itinéraire y mène, sinon celui d'en face (comme un vrai taxi)."""
        R = self.region

        def other(s: Spot) -> Spot:
            road = R.net.roads[s.road]
            return Spot(s.road, road.other(s.start), road.length - s.s)
        for c in (self.client, other(self.client)):
            for d in (self.dest, other(self.dest)):
                for a in (self.start, other(self.start)):
                    try:
                        self.trips = [plan(R, a, c), plan(R, c, d)]
                    except ValueError:
                        continue
                    self.start, self.client, self.dest = a, c, d
                    return
        raise ValueError("aucun itinéraire entre ces endroits : choisis une autre rue")

    def _layout(self):
        """Itinéraires de toutes les étapes, bout à bout, et ce qu'on y rencontre."""
        R, items, self.legs = self.region, [], []
        line, events, total = [], [], 0.0
        for t, trip in enumerate(self.trips):
            a, b = (self.start, self.client) if t == 0 else (self.client, self.dest)
            for q, leg in enumerate(trip):
                if leg.fast:
                    s0, s1 = R.highway.leg(leg.way, leg.enter, leg.leave)
                    ax, L = Axis(R.highway, leg.way, s0), s1 - s0
                    s = np.r_[np.arange(0.0, ACCEL * 0.75, 8.0), np.arange(ACCEL * 0.75 + 40.0, L - DECEL + 5.0, 8.0), np.arange(L - DECEL + 40.0, L, 8.0)]
                    y = np.where(s < ACCEL * 0.75 + 1, -LANE_W / 2, np.where(s < L - DECEL + 6.0, LANE_W / 2, -LANE_W / 2))
                    pts = np.stack(ax.world(s, y)[:2], 1)
                    self.legs.append(dict(fast=True, way=leg.way, axis=ax, length=L, off=total, trip=t))
                    line.append(np.c_[pts, np.ones(len(pts))])
                    total += L
                    continue
                route, stops, cws = build_route(R.net, leg.nodes, R.rules)
                s0 = _on_route(route, place(R, a, LANE_WIDTH / 2)) if q == 0 else 0.0
                s1 = _on_route(route, place(R, b, LANE_WIDTH / 2)) if q == len(trip) - 1 else float(route[-1, RS])
                m = (route[:, RS] >= s0) & (route[:, RS] <= s1)
                pts = route[m][::4, [RX, RY]]
                line.append(np.c_[pts, np.zeros(len(pts))])
                for s, k in stops:
                    if s0 < s < s1:
                        events.append([round(total + s - s0, 1), R.rules.approaches[k].kind, k])
                for s, k in cws:
                    if s0 < s < s1:
                        events.append([round(total + s - s0, 1), 9, k])
                self.legs.append(dict(fast=False, k=len(items), s0=s0, s1=s1, off=total - s0, trip=t, stop=q == len(trip) - 1))
                items.append((leg.nodes, route, stops, cws))
                total += s1 - s0
        self.items, self.total, self.line, self.events = items, total, np.concatenate(line), sorted(events)

    def _simulators(self, engine):
        from .engine import CROWD, SURPRISES, WEATHER, LiveEnv
        R, o, rng = self.region, self.o, self.rng
        self.pool = MapPool.assemble([(R.seed, R.net, R.rules, R.sdf, R.x0, R.y0, self.items)], R.res)
        self.agent, kw = engine.drive("prio")
        ped_prob, _, n_walk = CROWD[o["crowd"]]
        hz_prob, hz_gap, panic = SURPRISES[o["surprises"]]
        grip, noise = WEATHER[o["weather"]]
        live = dict(ped_prob=ped_prob, hazard_prob=hz_prob, hazard_gap=hz_gap, hazard_brake=(3.0, 8.0), hazard_hard=0.15, lead_panic=panic,
                    obs_noise=noise, hazard_parked=0.2, max_episode_s=1800.0)
        env = _road_env(LiveEnv)(self.pool, DriveConfig(**{**kw, **live}), int(rng.integers(1 << 31)), 0, o["traffic"], o["crowd"], grip)
        env.region = R
        env.traffic.closed = frozenset(int(r) for r in np.nonzero(R.zone == RAMPS)[0])
        self.repeat = int(env.cfg.action_repeat)
        env.cfg.action_repeat = 1
        env.reset()
        self.env = env
        self.walkers = Strollers(_sub(R, (CITY_A, CITY_B)), n_walk, np.random.default_rng(o["seed"] + 1))
        self.hw_agent, ck = engine.highway()
        keep = {k: tuple(v) if isinstance(v, list) else v for k, v in ck["env_cfg"].items() if k in HighwayConfig.__dataclass_fields__ and k != "num_envs"}
        rain, fog = o["weather"] == "rain", o["weather"] == "fog"
        self.hw_repeat = int(keep.get("action_repeat", 2))
        self.hw_cfg = HighwayConfig(**{**keep, **TRAINING_OFF, "num_envs": 1, "action_repeat": 1, "difficulty": 1.0, "density": hw.DENSITY[o["traffic"]],
                                       "entry": 0.0, "exit": 0.0, "panic": hw.PANIC[o["surprises"]], "wet": float(rain), "fog": float(fog),
                                       "noise": 1.0 if rain else (1.5 if fog else 0.0), "max_episode_s": 1800.0})

    def header(self, policy: str) -> dict:
        R = self.region
        spots = {k: R2(place(R, s, CURB)) for k, s in (("start", self.start), ("client", self.client), ("dest", self.dest))}
        return {"version": 2, "dt": self.env.cfg.dt, "policy": policy, "scenario": "taxi", "options": self.o, "map": self.world, "route": R2(self.line),
                "events": self.events, "ride": {**spots, "length": round(self.total), "first": round(self.legs_until(1)),
                                                "fare": round(FARE + FARE_KM * (self.total - self.legs_until(1)) / 1000.0, 2),
                                                "curb": [bool(R.zone[q.road] in (CITY_A, CITY_B)) for q in (self.client, self.dest)],
                                                "highway": any(q["fast"] for q in self.legs)},
                "sense": {"angles": R2(self.env.ray_angles), "range": self.env.cfg.ray_range, "preview": list(self.env.cfg.preview_dists)}}

    def legs_until(self, trip: int) -> float:
        q = [L for L in self.legs if L["trip"] == trip][0]
        return q["off"] + (0.0 if q["fast"] else q["s0"])


def run(engine, o: dict, ctl, policy: str):
    from ..brain import MappedBrain
    from .engine import DRIVE_CKPT, ROOT, STOP_GAP, Explainer, Scope, _Recorder
    ride = Ride(engine, o)
    env, R, dt = ride.env, ride.region, ride.env.cfg.dt
    brain = MappedBrain.load(ride.agent, ROOT / DRIVE_CKPT["prio"])            # celui des routes ; l'autoroute a son propre réseau
    ctl.silenced = set(o.get("silenced") or ())
    explain, rec = Explainer(env, brain or ride.agent), _Recorder(env, 0, ride.walkers)
    scope = Scope(env, brain, explain) if brain else None
    header = ride.header(policy)
    header["sketch"] = _sketch(R, ride.world)
    if scope:
        header["brain"] = scope.header()
    pax = dict(state=WAIT, t=0.0, walk=1.0, home=place(R, ride.client, CURB), out=place(R, ride.dest, CURB))
    first, batch, clock, reason, back = True, [], 0, "timeout", None           # back : autoroute qu'on vient de quitter, encore visible

    def client(state: int) -> list:
        x, y, h = pax["out"] if state >= OUT else pax["home"]
        return [*R2([x, y, h]), pax["state"], round(pax["t"], 2), round(pax["walk"], 2)]

    def walk_s(spot, leaving: bool) -> float:
        """Temps pour aller du trottoir à la portière, en la contournant ; à l'arrivée, du terminal de paiement au trottoir."""
        dx, dy, c, s = spot[0] - float(env.x[0]), spot[1] - float(env.y[0]), float(np.cos(env.yaw[0])), float(np.sin(env.yaw[0]))
        home = np.array([c * dx + s * dy, s * dx - c * dy])
        path = (PAY, home) if leaving else (home, AROUND, BY_DOOR)
        return max(sum(float(np.linalg.norm(b - a)) for a, b in zip(path, path[1:])) / WALK_V, 0.8)

    def emit(fr: dict, stage: int, done: float):
        nonlocal first, batch
        fr["go"] = [stage, round(max(ride.total - done, 0.0))]
        fr["pax"] = client(pax["state"])
        fr.setdefault("w", [])
        batch.append(fr)
        if len(batch) < (1 if first else ctl.batch):
            return []
        msg = {"type": "start", "data": {**header, "frames": batch}} if first else {"type": "frames", "frames": batch}
        first, batch = False, []
        return [msg]

    # départ : à l'arrêt, au bord de la première rue
    L0 = ride.legs[0]
    x, y, h = place(R, ride.start, LANE_WIDTH / 2)
    obs = env.switch(L0["k"], L0["s0"], (x, y, h, 0.0), fresh=True)
    stage = TO_CLIENT
    for q, leg in enumerate(ride.legs):
        ahead = ride.legs[q + 1] if q + 1 < len(ride.legs) else None
        if leg["fast"]:
            fast, ax = leg["sim"], leg["axis"]
            s, yy, hh = ax.locate(float(env.x[0]), float(env.y[0]))
            fast.s[:], fast.y[:], fast.v[:], fast.steer[:], fast.t[:] = s, yy, env.v, 0.0, 0
            fast.psi[:] = (float(env.yaw[0]) - hh + np.pi) % (2 * np.pi) - np.pi
            fast.cover, fast.prev_action[:], fast.passed[:] = fast._ego_cover(), 0.0, 0
            why, hrec, k, dec = hw.Why(fast, ride.hw_agent), leg["rec"], 0, None
            while True:
                if k % ride.hw_repeat == 0:
                    dec = why(fast._observe(np.arange(1)))
                fr = hrec.frame(dec)
                fr["hw"].update(dir=leg["way"], s=round(fr["hw"]["s"] + ax.s0, 1), leg=q)
                fr["r"] = round(rec.cum, 2)
                fr["l"] = _lights(rec, env)
                yield from emit(fr, stage, leg["off"] + float(fast.s[0]))
                ctl.sync(clock * dt)
                if ctl.wanted and (no := hw.provoke(fast, ctl.wanted.pop(0))):
                    yield {"type": "notice", "text": no}
                r, code = fast._step_once(np.asarray(dec[0], np.float32))
                env.light_clock += dt
                k, clock = k + 1, clock + 1
                rec.cum += float(r[0]) / ride.hw_repeat
                if k % ride.hw_repeat == 0:
                    fast.prev_action = np.asarray(dec[0], np.float32)
                if code[0] != RUNNING:
                    break
            if code[0] != HW_GOAL:
                reason = HW_REASONS[int(code[0])]
                yield from emit({**hrec.frame(dec), "l": _lights(rec, env)}, stage, leg["off"] + float(fast.s[0]))
                break
            px, py, ph = ax.world(fast.s[0], fast.y[0])
            obs = env.switch(ahead["k"], 1.0, (float(px), float(py), float(ph + fast.psi[0]), float(fast.v[0])), fresh=True)
            env.steer[:] = fast.steer
            back = (leg, fast, hrec, 0)
            continue

        # --- étape sur les routes
        if q and not ride.legs[q - 1]["fast"]:                                  # après la montée : même rue, nouvel itinéraire
            obs = env.switch(leg["k"], leg["s0"], fresh=False)
        nxt = ahead if ahead and ahead["fast"] else None
        gap = STOP_GAP["prio"]
        spot, k, decision, end = leg["s1"] + CAR_LEN / 2 + gap, 0, None, None
        while True:
            s = float(env.s[0])
            if leg["stop"] and env.park_line is None and leg["s1"] - s < 110.0:
                stops = ride.pool.stops(leg["k"])
                if not ((stops[:, E_S] > s) & (stops[:, E_S] < leg["s1"])).any():
                    env.park_line = spot
                    env.stop_ok[:], env.still_t[:] = False, 0.0
            if nxt and leg["s1"] - s < 420.0 and "sim" not in nxt:               # l'autoroute s'anime avant qu'on y arrive
                nxt["sim"] = RegionHighway(ride.hw_cfg, int(ride.rng.integers(1 << 31)), nxt["axis"], nxt["length"], R.highway.lanes)
                nxt["rec"] = hw.Recorder(nxt["sim"], nxt["axis"])
                nxt["sim"].drift(s - leg["s1"], -60.0, float(env.v[0]))
                nxt["sim"].fill()
            if k % ride.repeat == 0:
                town = env.in_town()
                env.traffic.count, env.traffic.radius = (env.traffic.k, 150.0) if town else (max(env.traffic.k * 2 // 5, 4), 300.0)
                obs = env._observe(np.arange(1)) if k == 0 else obs
                if scope:
                    brain.set_groups(ctl.silenced)
                    scope.update(obs)
                decision = explain(obs)
            fr = rec.frame(decision)
            if scope and k % ride.repeat == 0:
                fr["br"] = scope.last
            if nxt and "sim" in nxt:
                nxt["sim"].drift(s - leg["s1"], -60.0 if leg["s1"] - s > 120 else -LANE_W / 2, float(env.v[0]))
                fr["c"] += nxt["rec"].cars()
                fr["over"] = nxt["way"]
            elif back:
                L, fast, hrec, age = back
                fast.drift(L["length"] + float(env.s[0]), -60.0, float(env.v[0]))
                fr["c"] += hrec.cars()
                fr["over"] = L["way"]
                back = (L, fast, hrec, age + 1) if age < 140 else None
            yield from emit(fr, stage, leg["off"] + s)
            ctl.sync(clock * dt)
            if (no := ctl.trigger(env)):
                yield {"type": "notice", "text": no}
            act = decision[0]
            if env.park_line is not None and not env.stop_ok[0]:                 # on ne s'arrête pas au centimètre devant un client :
                if env.park_line == spot and spot - float(env.s[0]) - CAR_LEN / 2 < 0.6:
                    env.park_line = spot + 3.0                                   # la ligne recule, et le superviseur finit le freinage
                if env.park_line > spot:
                    act = np.array([[act[0, 0], -1.0]], np.float32)
            obs, r, _, _, info = env.step(act)
            rec.cum += float(r[0])
            k, clock = k + 1, clock + 1
            if "done_idx" in info:
                end = ROAD_REASONS[int(info["ep_reason"][0])]
                break
            if env.park_line is not None and env.stop_ok[0] and abs(env.to_spot()) < gap + 4.0:
                end = "stopped"
                break
        if end == "goal" and nxt:
            continue
        if end != "stopped":
            reason = end
            yield from emit(rec.frame(decision), stage, leg["off"] + float(env.s[0]))
            break
        # --- à l'arrêt : le passager monte, ou descend
        env.v[:] = 0.0
        stage = BOARDING if leg["trip"] == 0 else LEAVING
        pax.update(state=WALK if stage == BOARDING else OUT, t=0.0)
        pax["walk"] = walk_s(pax["home"] if stage == BOARDING else pax["out"], stage == LEAVING)
        still_s = START_S + pax["walk"] + ENTER_S + CLOSE_S if stage == BOARDING else EXIT_AT + ENTER_S + TO_PAY_S + PAY_S + pax["walk"] + WAVE_S
        still = (np.zeros((1, 2), np.float32), 0.0, [0.0] * 4)
        for _ in range(int(still_s / dt)):
            pax["t"] += dt
            env.tick_world(float(env.x[0]), float(env.y[0]), float(env.yaw[0]), 0.0)
            yield from emit(rec.frame(still), stage, leg["off"] + float(env.s[0]))
            ctl.sync(clock * dt)
            clock += 1
        if stage == LEAVING:
            reason = "arrived"
            break
        pax.update(state=INSIDE, t=0.0)
        stage, env.park_line = RIDING, None
    if batch:
        yield {"type": "frames", "frames": batch}
    yield {"type": "end", "reason": reason, "return": round(rec.cum, 2)}


def _lights(rec, env) -> list:
    from ..world.pool import A_CYCLE, A_G0, A_G1, A_OFFSET
    from ..world.rules import light_state
    a = rec.appr
    st = light_state(a[:, A_CYCLE], a[:, A_OFFSET], a[:, A_G0], a[:, A_G1], env.light_clock[0])
    return np.where(rec.is_light, st, -1).astype(int).tolist()
