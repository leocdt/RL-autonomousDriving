import numpy as np

from autodrive.sim.parking_env import (CAR_L, CAR_W, PARKED, ParkingConfig, ParkingEnv, _box_corners,
                                       _sat_overlap)


def test_sat_detects_overlap_and_separation():
    a = _box_corners(np.array([0.0]), np.array([0.0]), np.array([0.0]), 4.0, 2.0)
    near = _box_corners(np.array([[3.0, 6.0]]), np.array([[0.0, 0.0]]), np.array([[0.3, 0.0]]), 4.0, 2.0)
    assert _sat_overlap(a, near).tolist() == [[True, False]]


def test_scenarios_are_feasible():
    """Départ jamais en collision ; la pose cible est libre et comptée « garée »."""
    for d in (0.0, 1.0):
        env = ParkingEnv(ParkingConfig(num_envs=300, difficulty=d), seed=1)
        env.reset()
        start = _box_corners(env.x, env.y, env.yaw, CAR_L, CAR_W)
        assert not (_sat_overlap(start, env.obs_c) & env.obs_on).any()
        env.x[:], env.y[:], env.yaw[:], env.v[:] = env.gx, env.gy, env.gyaw, 0.0
        _, _, _, _, info = env.step(np.zeros((env.n, 2)))
        assert (info["ep_reason"] == PARKED).all()
        assert set(np.unique(info["ep_kind"])) == {0, 1, 2}


def test_reverse_gear_works():
    env = ParkingEnv(ParkingConfig(num_envs=4), seed=0)
    env.reset()
    x0 = env.x.copy()
    for _ in range(10):
        env.step(np.tile([[0.0, -1.0]], (4, 1)))
    assert (env.v < 0).all()


def test_bataille_accepts_both_orientations():
    from autodrive.sim.parking_env import BATAILLE
    env = ParkingEnv(ParkingConfig(num_envs=200, types=(BATAILLE,)), seed=2)
    env.reset()
    env.x[:], env.y[:], env.v[:] = env.gx, env.gy, 0.0
    env.yaw[:] = (env.gyaw + np.pi + np.pi) % (2 * np.pi) - np.pi      # garée en marche arrière
    _, _, _, _, info = env.step(np.zeros((env.n, 2)))
    assert (info["ep_reason"] == PARKED).all()


def test_messy_parking_is_varied_and_feasible():
    """Voisins mal garés : départ et place toujours libres, longueurs, largeurs de rue et voisinages variés."""
    env = ParkingEnv(ParkingConfig(num_envs=900, difficulty=1.0, messy=1.0), seed=3)
    env.reset()
    pose = _box_corners(env.x, env.y, env.yaw, CAR_L, CAR_W)
    assert not (_sat_overlap(pose, env.obs_c) & env.obs_on).any()
    cren = env.kind == 2
    far = env.bounds[cren, 3]
    gaps = np.ptp(env.spot[cren][:, :, 0], axis=1)
    assert far.min() < 6.0 and far.max() > 8.5 and gaps.min() < 5.6 and gaps.max() > 7.3
    ends = [((np.abs(env.obs_c[i][env.obs_on[i]].mean(1)[:, 0]) < 6.3) & (env.obs_c[i][env.obs_on[i]].mean(1)[:, 1] > -1.8)
             & (env.obs_c[i][env.obs_on[i]].mean(1)[:, 1] < 0)).sum() for i in np.nonzero(cren)[0]]
    assert set(ends) == {0, 1, 2}                                  # aucune, une ou deux voitures autour de la place
    env.x[:], env.y[:], env.yaw[:], env.v[:] = env.gx, env.gy, env.gyaw, 0.0
    _, _, _, _, info = env.step(np.zeros((env.n, 2)))
    assert (info["ep_reason"] == PARKED).all()


def test_messy_off_keeps_the_original_scenarios():
    a = ParkingEnv(ParkingConfig(num_envs=50, difficulty=1.0), seed=9)
    b = ParkingEnv(ParkingConfig(num_envs=50, difficulty=1.0, messy=0.0), seed=9)
    assert np.array_equal(a.reset(), b.reset())

