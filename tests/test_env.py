import numpy as np
import pytest

from autodrive.baselines import PurePursuit, RuleBasedDriver
from autodrive.sim.drive_env import GOAL, REASONS, RED_LIGHT, DriveConfig, DriveEnv
from autodrive.sim.lidar import MapView, lidar_static
from autodrive.sim.vehicle import VehicleParams, step_vehicle
from autodrive.world.pool import MapPool


@pytest.fixture(scope="module")
def pool():
    return MapPool.build(range(4), routes_per_map=6, cache_dir=None, workers=1, verbose=False)


def test_vehicle_drives_straight_and_respects_speed_limits():
    p = VehicleParams()
    x = y = yaw = steer = np.zeros(1, np.float32)
    v = np.zeros(1, np.float32)
    for _ in range(100):   # 10 s plein gaz, tout droit
        x, y, yaw, v, steer, _ = step_vehicle(x, y, yaw, v, steer, np.array([[0.0, 1.0]]), p, 0.1)
    assert abs(float(y[0])) < 1e-4 and float(x[0]) > 100
    assert float(v[0]) <= p.max_speed
    for _ in range(50):    # frein : la vitesse ne devient jamais négative
        x, y, yaw, v, steer, _ = step_vehicle(x, y, yaw, v, steer, np.array([[0.0, -1.0]]), p, 0.1)
    assert float(v[0]) == 0.0


def test_lidar_matches_sdf_on_road(pool):
    view = MapView(pool, 1)
    view.assign(np.array([0]), np.array([0]))
    r = pool.route(0)
    i = len(r) // 3
    x, y, h = r[i, 0:1], r[i, 1:2], r[i, 2:3]
    d = lidar_static(view, x, y, h, np.array([0.0, np.pi / 2, -np.pi / 2], np.float32), 50.0)
    # sur la voie de droite : bord droit à ~2,25 m, bord gauche à ~5,75 m (route droite ou peu courbée)
    assert 1.0 < d[0, 2] < 3.5
    assert 4.0 < d[0, 1] < 7.5
    assert d[0, 0] > 5.0


def test_env_shapes_and_no_nan(pool):
    env = DriveEnv(pool, DriveConfig(num_envs=32), seed=0)
    obs = env.reset()
    assert obs.shape == (32, env.obs_dim)
    rng = np.random.default_rng(0)
    for _ in range(300):
        obs, r, term, trunc, info = env.step(rng.uniform(-1, 1, (32, 2)))
        assert np.isfinite(obs).all() and np.isfinite(r).all()
        if "done_idx" in info:
            assert info["final_obs"].shape == (len(info["done_idx"]), env.obs_dim)


EMPTY_ROADS = dict(lights=False, stop_signs=False, ped_prob=0.0, traffic_prob=0.0)


def _run(env, policy, n_episodes=40, max_steps=4000):
    obs = env.reset()
    reasons = []
    for _ in range(max_steps):
        obs, r, term, trunc, info = env.step(policy(obs))
        if "done_idx" in info:
            reasons += info["ep_reason"].tolist()
        if len(reasons) >= n_episodes:
            break
    return np.array(reasons)


def test_pure_pursuit_solves_empty_roads(pool):
    """Garde-fou : si un contrôleur classique n'y arrive pas, l'environnement est cassé."""
    env = DriveEnv(pool, DriveConfig(num_envs=24, **EMPTY_ROADS), seed=1)
    pp = PurePursuit(env)
    obs = env.reset()
    reasons = []
    for _ in range(2500):
        obs, r, term, trunc, info = env.step(pp(obs))
        if "done_idx" in info:
            reasons += info["ep_reason"].tolist()
        if len(reasons) >= 40:
            break
    assert len(reasons) >= 20
    assert np.mean(np.array(reasons) == GOAL) > 0.95


def test_rule_based_expert_respects_all_rules(pool):
    """Chaque règle doit être respectable : l'expert (pure pursuit + IDM) réussit presque tout."""
    env = DriveEnv(pool, DriveConfig(num_envs=32, ped_prob=1.0, traffic_prob=1.0), seed=2)
    reasons = _run(env, RuleBasedDriver(env), n_episodes=48, max_steps=8000)
    assert len(reasons) >= 30
    assert np.mean(reasons == GOAL) > 0.95


def test_rules_are_enforced(pool):
    """Un conducteur qui ignore les feux finit par en griller un."""
    env = DriveEnv(pool, DriveConfig(num_envs=32, stop_signs=False, ped_prob=0.0, traffic_prob=0.0), seed=3)
    reasons = _run(env, PurePursuit(env), n_episodes=60, max_steps=8000)
    assert np.any(reasons == RED_LIGHT)


def test_queue_drills_start_behind_a_tight_line_of_cars(pool):
    cfg = DriveConfig(num_envs=64, action_mode="speed", stop_zone=0.4, drill_share=1.0, drill_cw=0.0, drill_queue=1.0,
                      event_dist=(2.0, 45.0), traffic_max=5)
    env = DriveEnv(pool, cfg, seed=5)
    env.reset()
    i = np.array(sorted(env._queued))
    assert len(i) > 40                                         # sauf quand la ligne est trop près du départ
    valid, gap, v = env._lead_info(i)
    assert valid.all() and (gap > 1.0).all() and (gap < 15.0).all() and (v <= 1.5).all()
    rows = env.stop_tbl[env.stop_off_e + env.stop_ptr]
    assert (env.s[i] < rows[i][:, 0]).all()
    for i in env._queued:                                  # tout le monde est avant la ligne, sans se toucher
        s = np.sort(env.traffic.s[i][env.traffic.active[i]])
        assert (np.diff(s) > 4.6).all()


def test_full_stop_rule_needs_real_stillness(pool):
    """`stop_still` : effleurer l'arrêt ne suffit plus, il faut rester immobile près de la ligne."""
    cfg = DriveConfig(num_envs=64, action_mode="speed", stop_zone=0.4, action_repeat=4, lights=False, ped_prob=0.0, traffic_prob=0.0,
                      event_start=1.0, event_dist=(2.0, 5.0), event_speed=0.0, stop_still=0.8)
    env = DriveEnv(pool, cfg, seed=2)
    env.reset()
    env.v[:] = 0.3                                             # au pas : ni arrêté, ni en faute
    valid, d, kind, _, _ = env._stop_info(np.arange(64))
    near = valid & (kind == 2) & (d < 5.5)
    assert near.sum() > 5
    stop = np.tile([0.0, -1.0], (64, 1)).astype(np.float32)
    env.step(stop)
    assert not env.stop_ok[near].any()
    for _ in range(4):
        env.step(stop)
    assert env.stop_ok[near].all()


@pytest.mark.parametrize("near", [6.0, 4.5])
def test_waiting_forever_just_too_far_from_a_stop_line_is_a_fault(pool, near):
    """Immobile là où l'arrêt ne compte pas : il n'aura jamais le droit de repartir. Il faut que ça lui coûte (bloqué, pas « temps écoulé »)."""
    cfg = DriveConfig(num_envs=64, action_mode="speed", stop_zone=0.4, action_repeat=1, lights=False, ped_prob=0.0, traffic_prob=0.0,
                      event_start=1.0, event_dist=(near + 0.15, 11.0), event_speed=0.0, stop_still=0.8, stop_near=near, stuck_s=5.0)
    env = DriveEnv(pool, cfg, seed=2)
    env.reset()
    env.v[:] = 0.0
    valid, d, kind, _, _ = env._stop_info(np.arange(64))
    far = np.nonzero(valid & (kind == 2) & (d > near + 0.05) & (d < 11.5))[0]
    assert len(far) > 10
    stop, why = np.tile([0.0, -1.0], (64, 1)).astype(np.float32), {}
    for _ in range(80):
        _, _, _, _, info = env.step(stop)
        for i, r in zip(info.get("done_idx", ()), info.get("ep_reason", ())):
            why.setdefault(int(i), REASONS[int(r)])
    assert all(why.get(int(i)) == "stuck" for i in far)
