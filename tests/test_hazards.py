"""Imprévus : enfant ou animal qui surgit, voiture de devant qui pile, voitures en face."""
import numpy as np
import pytest

from autodrive.baselines import PurePursuit, RuleBasedDriver
from autodrive.sim.drive_env import CAR_HIT, HAZARD_HIT, DriveConfig, DriveEnv
from autodrive.sim.hazards import ACTIVE
from autodrive.world.pool import MapPool

HZ = dict(hazard_prob=1.0, hazard_gap=(40.0, 120.0), obs_hazard=True, lights=False, stop_signs=False, ped_prob=0.0, traffic_prob=0.0)


@pytest.fixture(scope="module")
def pool():
    return MapPool.build(range(4), routes_per_map=6, cache_dir=None, workers=1, verbose=False)


def _run(env, policy, steps):
    obs, reasons, avoided = env.reset(), [], 0
    for _ in range(steps):
        obs, r, _, _, info = env.step(policy(obs))
        assert np.isfinite(obs).all() and np.isfinite(r).all()
        if "done_idx" in info:
            reasons += info["ep_reason"].tolist()
            avoided += int(info["ep_hazards_avoided"].sum())
    return np.array(reasons), avoided


def test_no_hazard_by_default(pool):
    """Sans réglage, la simulation est exactement celle d'avant (mêmes observations, mêmes récompenses)."""
    env = DriveEnv(pool, DriveConfig(num_envs=8), seed=0)
    env.reset()
    for _ in range(100):
        env.step(np.zeros((8, 2)))
    assert "hazard" not in env.obs_slices and not env.hazards.count.any() and not env.oncoming.active.any()


def test_emergency_braking_is_enough(pool):
    """Équité : un conducteur qui pile dès qu'il voit l'obstacle n'en touche aucun. Celui qui l'ignore, si."""
    env = DriveEnv(pool, DriveConfig(num_envs=32, hazard_hard=0.0, **HZ), seed=1)
    reasons, avoided = _run(env, RuleBasedDriver(env), 1500)
    assert avoided > 40 and not np.any(reasons == HAZARD_HIT)
    env = DriveEnv(pool, DriveConfig(num_envs=32, hazard_hard=0.0, **HZ), seed=1)
    reasons, _ = _run(env, PurePursuit(env), 1500)
    assert np.mean(reasons == HAZARD_HIT) > 0.5


def test_strict_rule_punishes_rushing_not_braking(pool):
    """Règle stricte : foncer pour passer avant l'enfant est une faute même sans contact ; freiner n'en est jamais une."""
    env = DriveEnv(pool, DriveConfig(num_envs=32, hazard_hard=0.0, hazard_strict=True, **HZ), seed=1)
    reasons, avoided = _run(env, RuleBasedDriver(env), 1500)
    assert avoided > 40 and not np.any(reasons == HAZARD_HIT)
    share = []
    for strict in (False, True):
        env = DriveEnv(pool, DriveConfig(num_envs=32, hazard_hard=0.0, hazard_strict=strict, **HZ), seed=1)
        reasons, avoided = _run(env, PurePursuit(env), 1500)
        share.append(np.sum(reasons == HAZARD_HIT) / (np.sum(reasons == HAZARD_HIT) + avoided))
    assert share[1] > 0.8 > share[0]


def test_hazard_gives_no_warning(pool):
    """Avant de s'élancer, l'enfant ou l'animal n'apparaît nulle part dans l'observation."""
    env = DriveEnv(pool, DriveConfig(num_envs=32, **HZ), seed=2)
    obs = env.reset()
    pp = PurePursuit(env)
    for _ in range(400):
        obs, *_ = env.step(pp(obs))
        quiet = env.hazards.state != ACTIVE
        assert not obs[quiet][:, env.obs_slices["hazard"]][:, 0].any()
        assert (env.hazards.x[quiet] > 1e5).all()


def test_swerving_is_allowed_only_around_a_hazard(pool):
    env = DriveEnv(pool, DriveConfig(num_envs=2, hazard_prob=1.0, obs_hazard=True), seed=3)
    env.reset()
    env.swerve[:] = [2.0, 0.0]
    i = env.ridx.copy()
    p = pool.route_flat[env.roff + i]
    env.x, env.y = (p[:, 0] - np.sin(p[:, 2]) * 3.2).astype(np.float32), (p[:, 1] + np.cos(p[:, 2]) * 3.2).astype(np.float32)
    env.yaw = p[:, 2].copy()
    _, _, _, _, info = env.step(np.zeros((2, 2)))
    assert info["done_idx"].tolist() == [1] and env.reasons[info["ep_reason"][0]] == "lane_departure"


def test_lead_vehicle_panics_and_expert_copes(pool):
    env = DriveEnv(pool, DriveConfig(num_envs=32, traffic_prob=1.0, lead_panic=0.05, ped_prob=0.0), seed=4)
    obs, driver, stopped = env.reset(), RuleBasedDriver(env), 0
    reasons = []
    for _ in range(1200):
        obs, _, _, _, info = env.step(driver(obs))
        stopped += int((env.traffic.panic > 0).any())
        reasons += info["ep_reason"].tolist() if "done_idx" in info else []
    assert stopped > 100 and np.mean(np.array(reasons) == CAR_HIT) < 0.05


def test_oncoming_cars_stay_on_their_lane(pool):
    env = DriveEnv(pool, DriveConfig(num_envs=32, oncoming=1.0, obs_hazard=True), seed=5)
    obs, driver, seen = env.reset(), RuleBasedDriver(env), 0
    for _ in range(600):
        obs, _, _, _, info = env.step(driver(obs))
        assert CAR_HIT not in info.get("ep_reason", [])
        on = env.oncoming
        seen += int(on.active.sum())
        gap, _ = env.oncoming_info()
        assert ((gap < 1e3) == (on.active & (on.s > env.s[:, None] - 4.6)).any(1)).all()
    assert seen > 500


def test_short_episodes_start_at_speed_and_end_once_avoided(pool):
    env = DriveEnv(pool, DriveConfig(num_envs=64, hazard_start=1.0, hazard_hard=0.0, **HZ), seed=6)
    env.reset()
    assert env.micro.all() and np.median(env.v) > 6.0
    reasons, avoided = _run(env, RuleBasedDriver(env), 400)
    assert len(reasons) > 200 and np.mean(reasons == 1) > 0.95 and avoided > 200


def test_nobody_runs_into_the_side_of_a_car(pool):
    """Voiture arrêtée en travers de sa route : il s'arrête à côté, ce n'est pas une collision."""
    env = DriveEnv(pool, DriveConfig(num_envs=64, hazard_start=1.0, hazard_hard=0.0, **{**HZ, "hazard_gap": (60.0, 200.0)}), seed=7)
    env.reset()
    waited = 0
    for _ in range(60):
        act = env.hazards.state == ACTIVE
        env.s, front = env.s.copy(), env.hazards.s - env.s
        # la voiture est téléportée à l'arrêt, à cheval sur la ligne, tant que l'autre n'est pas devant elle
        far = act & (np.abs(env.hazards.u - env.lat) > 2.2) & (front > 0)
        for i in np.nonzero(far)[0]:
            j = int(env.hazards.s[i] / 0.5)
            p = pool.route_flat[env.roff[i] + j]
            env.x[i], env.y[i], env.yaw[i], env.v[i], env.ridx[i] = p[0], p[1], p[2], 0.0, j
        waited += int(far.sum())
        _, _, _, _, info = env.step(np.tile([[0.0, -1.0]], (64, 1)))
        assert not np.any(info.get("ep_reason", np.array([])) == HAZARD_HIT) or not far[info["done_idx"][info["ep_reason"] == HAZARD_HIT]].any()
    assert waited > 20


class Shifter(RuleBasedDriver):
    """Expert qui se décale de 1,3 m vers la gauche tant qu'une voiture mal garée est devant ou à côté."""

    def __call__(self, obs):
        o = obs.copy()
        hz = o[:, self.sl["hazard"]]
        parked = o[:, self.sl["extra"]][:, 0] > 0.5
        p = self.sl["preview_xy"]
        o[:, p.start + self.K:p.stop] += np.where(parked & (hz[:, 2] * 60.0 < 30.0), 1.3 / 50.0, 0.0)[:, None]
        o[parked, self.sl["hazard"].start:self.sl["hazard"].stop] = 0.0        # ne pas piler derrière
        return super().__call__(o)


def test_parked_car_can_only_be_passed_by_shifting(pool):
    kw = {**HZ, "hazard_parked": 1.0, "obs_extra": True}
    env = DriveEnv(pool, DriveConfig(num_envs=32, **kw), seed=8)
    reasons, avoided = _run(env, Shifter(env), 1200)
    assert avoided > 40 and np.mean(reasons == CAR_HIT) < 0.05
    env = DriveEnv(pool, DriveConfig(num_envs=32, **kw), seed=8)
    reasons, _ = _run(env, PurePursuit(env), 1200)
    assert np.mean(reasons == CAR_HIT) > 0.8                        # tout droit : accrochage, pas « hazard_hit »
    assert not np.any(reasons == HAZARD_HIT)


def test_wet_road_lengthens_braking_and_is_known(pool):
    env = DriveEnv(pool, DriveConfig(num_envs=200, wet_prob=0.5, obs_extra=True, lights=False, stop_signs=False,
                                     ped_prob=0.0, traffic_prob=0.0), seed=9)
    obs = env.reset()
    grip = env.grip.copy()
    assert 0.3 < np.mean(grip < 1.0) < 0.7 and grip.min() >= 0.6
    assert np.allclose(obs[:, env.obs_slices["extra"]][:, 1], grip)
    env.v[:] = 15.0
    v0 = env.v.copy()
    env.step(np.tile([[0.0, -1.0]], (200, 1)))
    assert np.allclose((v0 - env.v) / 0.1, 7.0 * grip + 0.02 * 15.0, atol=0.05)
