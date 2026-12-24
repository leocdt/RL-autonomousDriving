"""Caméra : l'image montre bien ce qui compte, et l'agent n'a accès à rien d'autre."""
import numpy as np
import pytest
import torch

from autodrive.rl.vision import BASE_ENV, CH, MEMORY, OWN, Eyes, VisionActor
from autodrive.sim.camera import H, N_CAM, W, Cameras, Scenery
from autodrive.sim.drive_env import CAR_LEN, DriveConfig, DriveEnv
from autodrive.sim.scan import REACH, SCAN, SECTORS, RoofScan
from autodrive.world.pool import E_KIND, E_S, MapPool
from autodrive.world.routes import ROUTE_STEP, RH, RX, RY
from autodrive.world.rules import LIGHT


@pytest.fixture(scope="module")
def world():
    pool = MapPool.build(range(3000, 3003), routes_per_map=8, cache_dir=None, workers=1, verbose=False)
    return pool, Scenery(pool, cache=False)


def _at_light(pool, scenery, dist, state, **kw):
    """Une voiture arrêtée à `dist` m d'un feu dans l'état demandé (0 vert, 2 rouge), sans rien d'autre."""
    env = DriveEnv(pool, DriveConfig(num_envs=1, **{**BASE_ENV, "ped_prob": 0.0, "traffic_prob": 0.0, **kw}), seed=0)
    env.reset()
    ev = next(i for i in range(len(pool.stop_tbl)) if pool.stop_tbl[i, E_KIND] == LIGHT and pool.stop_tbl[i, E_S] > 80)
    k = int(np.searchsorted(pool.stop_off, ev, side="right") - 1)
    while pool.stop_cnt[k] == 0:
        k -= 1
    env._assign_route(0, k)
    p = pool.route(k)[int((pool.stop_tbl[ev, E_S] - dist - CAR_LEN / 2) / ROUTE_STEP)]
    env.x[0], env.y[0], env.yaw[0], env.v[0] = p[RX], p[RY], p[RH], 0.0
    env.ridx[0], env.stop_ptr[0] = int((pool.stop_tbl[ev, E_S] - dist) / ROUTE_STEP), ev - pool.stop_off[k]
    env._track(np.arange(1))
    for t in np.arange(0, 120, 0.5):
        env.light_clock[0] = t
        if env._stop_info(np.arange(1))[3][0] == state:
            break
    return env, Cameras(env, scenery, vary=False)()[0].astype(int)


def _lit(img, red: bool):
    """Pixels d'un rouge (ou d'un vert) vif : seules les lampes allumées en ont."""
    r, g, b = img[..., 0], img[..., 1], img[..., 2]
    return ((r > 170) & (g < 90) & (b < 90)) if red else ((g > 170) & (r < 110) & (b < 160))


@pytest.mark.parametrize("dist", [4.0, 15.0, 35.0])
def test_light_colour_is_visible(world, dist):
    _, red = _at_light(*world, dist, 2)
    _, green = _at_light(*world, dist, 0)
    assert _lit(red, True).sum() > _lit(green, True).sum()
    assert _lit(green, False).sum() > _lit(red, False).sum()
    assert (np.abs(red - green).max(-1) > 40).sum() < 40            # rien d'autre ne change dans l'image


def test_hiding_works(world):
    env, img = _at_light(*world, 12.0, 2)
    cam = Cameras(env, world[1], vary=False)
    assert not np.array_equal(cam(hide=("signs",))[0], img)
    assert np.array_equal(cam(hide=("peds", "cars", "hazard"))[0], img)      # il n'y en avait pas


def test_agent_gets_only_pictures_and_its_own_state(world):
    """Changer l'état du feu ne change que l'image, jamais le vecteur transmis à l'agent."""
    pool, scenery = world
    seen = []
    for state in (0, 2):
        env, _ = _at_light(pool, scenery, 20.0, state)
        env.lidar[:] = env._lidar(np.arange(1))
        eyes = Eyes(env, scenery)
        img, own = np.empty((1, N_CAM, H, W, CH), np.uint8), np.empty((1, eyes.own_dim), np.float32)
        eyes.look(env._observe(np.arange(1)), img, own, np.arange(1))
        seen.append((img, own))
        assert eyes.own_dim == sum(env.obs_slices[k].stop - env.obs_slices[k].start for k in OWN) + MEMORY
    assert np.array_equal(seen[0][1], seen[1][1]) and not np.array_equal(seen[0][0], seen[1][0])
    assert not {"stop", "cw", "peds", "lead", "near", "lidar", "track"} & set(OWN)


def test_actor_shapes():
    net = VisionActor(37)
    d, v = net(torch.zeros((3, N_CAM, H, W, CH), dtype=torch.uint8), torch.zeros((3, 37)))
    assert d.mean.shape == (3, 2) and v.shape == (3,)


def test_drawn_speed_is_random_but_repeatable():
    """`draws` : la vitesse est tirée dans la loi apprise, le volant reste à sa moyenne."""
    import torch

    from autodrive.rl.vision import CH, VisionActor, VisionAgent
    from autodrive.sim.camera import N_CAM, H, W
    agent = VisionAgent(VisionActor(12), {"draws": True})
    img, own = np.zeros((1, N_CAM, H, W, CH), np.uint8), np.zeros((1, 12), np.float32)
    got = []
    for seed in (1, 1, 2):
        torch.manual_seed(seed)
        got.append(agent.decide(img, own)[0])
    assert np.allclose(got[0], got[1]) and got[0][1] != got[2][1] and got[0][0] == got[2][0]
    assert not VisionAgent(agent.model, {}).draws


def _alone_with(world, what):
    """Une voiture arrêtée, et devant elle, à 12 m : une voiture, un piéton, ou personne. Renvoie l'env et son lidar de toit."""
    env, _ = _at_light(*world, 40.0, 0)
    env.traffic.active[:] = False
    env.peds.active[:] = False
    c, s = np.cos(env.yaw[0]), np.sin(env.yaw[0])
    who = {"cars": env.traffic, "peds": env.peds}.get(what)
    if who is not None:
        who.active[0, 0], who.x[0, 0], who.y[0, 0] = True, env.x[0] + 12 * c, env.y[0] + 12 * s
        if what == "cars":
            who.h[0, 0] = env.yaw[0]
    return env, RoofScan(env, world[1])


@pytest.mark.parametrize("what,gap", [("cars", 12.0 - 2.3), ("peds", 12.0 - 0.3)])
def test_roof_lidar_sees_what_is_there_and_can_hide_it(world, what, gap):
    _, empty = _alone_with(world, None)
    env, scan = _alone_with(world, what)
    nothing, seen = empty()[0], scan()[0]
    assert seen.shape == (SCAN,)
    far = lambda q: (1.0 - q[SECTORS:2 * SECTORS]) * REACH                 # deuxième canal : distance
    changed = np.nonzero(np.abs(far(seen) - far(nothing)) > 0.1)[0]
    assert 1 <= len(changed) <= 12 and abs(far(seen)[changed].min() - gap) < 0.6
    assert np.array_equal(scan(hide=(what,))[0], nothing)                  # effacé : comme s'il n'avait jamais été là
    assert np.array_equal(scan(hide=("hazard", "signs"))[0], seen)


def test_roof_lidar_does_not_know_the_light_colour(world):
    a, b = (RoofScan(_at_light(*world, 20.0, q)[0], world[1])() for q in (0, 2))
    assert np.array_equal(a, b)


def test_explanations_erase_people_from_the_lidar_too(world):
    """Modèle caméra + lidar : « sans les voitures » doit vraiment vouloir dire sans, sinon l'explication est fausse."""
    from autodrive.live.eyes import WITHOUT, EyesExplainer
    from autodrive.rl.vision import VisionAgent
    env, scan = _alone_with(world, "cars")
    n_own = Eyes(env, world[1], scan=True).own_dim
    agent = VisionAgent(VisionActor(n_own, scan=True), {"cfg": {"scan": True}})
    ex = EyesExplainer(env, agent, world[1], lambda a: np.asarray(a))
    ex(env._observe(np.arange(1)))
    lid = ex.own[:, :SCAN]
    assert not np.array_equal(lid[WITHOUT.index(("cars",))], lid[0]) and np.array_equal(lid[WITHOUT.index(("peds",))], lid[0])
