import numpy as np
import pytest

from autodrive.world.raster import rasterize
from autodrive.world.roadnet import _connected, generate
from autodrive.world.routes import RH, RS, RX, RY, ROUTE_STEP, build_route, sample_paths

KINDS = ["city", "countryside"]


@pytest.fixture(scope="module", params=[(k, s) for k in KINDS for s in (0, 1, 2)], ids=lambda p: f"{p[0]}-{p[1]}")
def world(request):
    kind, seed = request.param
    net = generate(kind, seed)
    sdf, x0, y0 = rasterize(net, 0.5)
    return net, sdf, x0, y0


def test_network_is_connected_without_dead_ends(world):
    net, *_ = world
    assert _connected(len(net.nodes), [(r.a, r.b) for r in net.roads])
    assert net.degree().min() >= 2


def test_generation_is_deterministic():
    a, b = generate("countryside", 5), generate("countryside", 5)
    assert np.allclose(a.nodes, b.nodes)
    assert all(np.allclose(r1.pts, r2.pts) for r1, r2 in zip(a.roads, b.roads))


def test_routes_are_smooth_and_on_the_road(world):
    net, sdf, x0, y0 = world
    paths = sample_paths(net, np.random.default_rng(0), 8)
    assert len(paths) >= 4
    for p in paths:
        r = build_route(net, p)
        step = np.linalg.norm(np.diff(r[:, [RX, RY]], axis=0), axis=1)
        assert np.allclose(step, ROUTE_STEP, atol=0.05)
        assert np.all(np.diff(r[:, RS]) > 0)
        dh = np.angle(np.exp(1j * np.diff(r[:, RH])))
        assert np.abs(dh).max() < 0.2, "cassure de cap dans l'itinéraire"
        ix = ((r[:, RX] - x0) / 0.5).astype(int)
        iy = ((r[:, RY] - y0) / 0.5).astype(int)
        # la voiture fait 0,93 m de demi-largeur : l'itinéraire doit laisser de la marge
        assert sdf[iy, ix].min() > 1.2


def test_sdf_sign_and_scale():
    net = generate("city", 3)
    sdf, x0, y0 = rasterize(net, 0.5)
    r = net.roads[0]
    mid = r.pts[len(r.pts) // 2]
    ix, iy = int((mid[0] - x0) / 0.5), int((mid[1] - y0) / 0.5)
    assert 3.0 < float(sdf[iy, ix]) < 4.5            # axe de la route : ~4 m du bord
    assert float(sdf[0, 0]) < 0                       # coin de la carte : hors route
