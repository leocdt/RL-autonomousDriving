import numpy as np
import pytest

from autodrive.live import ride
from autodrive.world.region import ACCEL, BRIDGE, CITY_A, CITY_B, COUNTRY, DECEL, EAST, RAMPS, WEST, Spot, _can_turn, generate_region, plan


@pytest.fixture(scope="module")
def region():
    return generate_region(3)


def test_everything_is_connected(region):
    """D'une rue ouverte, on va à n'importe quelle autre, sans demi-tour, sans épingle et sans prendre une bretelle à contresens."""
    net, rng = region.net, np.random.default_rng(0)
    ways = sorted(w for w in region.open if region.zone[w[0]] < RAMPS)
    assert len(ways) > 1.5 * (region.zone < RAMPS).sum()
    fast = 0
    for _ in range(80):
        a, b = (Spot(*ways[int(rng.integers(len(ways)))], 30.0) for _ in range(2))
        if a.road == b.road:
            continue
        legs = plan(region, a, b)
        fast += any(q.fast for q in legs)
        for q in legs:
            if q.fast:
                assert (q.way == EAST) == (q.leave > q.enter)
                continue
            for u, v, w in zip(q.nodes, q.nodes[1:], q.nodes[2:]):
                r1, r2 = net.road_between(u, v), net.road_between(v, w)
                assert u != w and _can_turn(net, r1, r2, v) and region.oneway(r2, v)
        assert legs[0].nodes[0] == a.start and legs[-1].nodes[-1] == net.roads[b.road].other(b.start)
    assert 5 < fast < 75                                       # tantôt la route, tantôt l'autoroute


def test_ramps_meet_the_highway(region):
    """La fin d'une bretelle d'entrée tombe sur le début de la voie d'accélération, dans l'axe ; de même pour les sorties."""
    H = region.highway
    for i, hub in enumerate(region.interchanges):
        for way in (EAST, WEST):
            ax = ride.Axis(H, way, H.merge[way][i])
            s, y, h = ax.locate(*region.net.nodes[hub.on[way][1]])
            road = region.net.roads[region.net.road_between(*hub.on[way])]
            d = road.points_from(hub.on[way][0])[-1] - road.points_from(hub.on[way][0])[-6]
            assert abs(s) < 2.0 and abs(y) < 0.6 and abs(np.angle(np.exp(1j * (np.arctan2(d[1], d[0]) - h)))) < 0.08
    for way in (EAST, WEST):                                   # assez de place entre deux échangeurs
        for i, j in ((0, 1), (1, 2)) if way == EAST else ((2, 1), (1, 0)):
            s0, s1 = H.leg(way, i, j)
            assert s1 - s0 > ACCEL + DECEL + 100


def test_bridges_cross_the_highway(region):
    for r in np.nonzero(region.zone == BRIDGE)[0]:
        mid = region.net.roads[r].pts[len(region.net.roads[r].pts) // 2]
        assert np.hypot(*(region.highway.centre - mid).T).min() < 3.0


def test_clicks_land_on_the_right_side_of_an_open_street(region):
    for z in (CITY_A, COUNTRY, CITY_B):
        c = region.net.nodes[region.node_zone == z].mean(0)
        s = ride.snap(region, *c)
        assert region.zone[s.road] < RAMPS and (s.road, s.start) in region.open
        x, y, h = ride.place(region, s, ride.CURB)
        lane = ride.place(region, s, 1.75)
        assert np.hypot(x - lane[0], y - lane[1]) == pytest.approx(ride.CURB - 1.75, abs=0.01)


def test_nobody_waits_for_everybody_at_a_light():
    """Course 40 : une voiture qui tournait à gauche cédait à notre file, et notre file lui cédait. Tout restait bloqué après 72 s."""
    from autodrive.live.engine import Engine
    v = []
    for m in Engine().run(dict(mode="taxi", region=2, traffic=1, crowd=1, surprises=0, weather="clear", model="prio", seed=40)):
        for f in m.get("frames") or m.get("data", {}).get("frames", []) if m["type"] in ("start", "frames") else []:
            v.append(f["e"][4])
        if len(v) > 1900:
            break
    still = np.r_[-1, np.nonzero(np.array(v) > 0.3)[0], len(v)]
    assert np.diff(still).max() < 800                          # jamais 80 s d'affilée à l'arrêt
