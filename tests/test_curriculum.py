"""Tests des mécanismes ajoutés pour apprendre les règles en RL pur (curriculum, répétition d'action, bonus)."""
import numpy as np
import pytest

from autodrive.baselines import RuleBasedDriver
from autodrive.rl.ppo import CURRICULUM
from autodrive.sim.drive_env import GOAL, DriveConfig, DriveEnv
from autodrive.world.pool import MapPool


@pytest.fixture(scope="module")
def pool():
    return MapPool.build(range(12), routes_per_map=8, cache_dir=None, workers=4, verbose=False)


def test_event_start_places_car_before_a_red_light(pool):
    env = DriveEnv(pool, DriveConfig(num_envs=200, lights=True, stop_signs=False, ped_prob=0, traffic_prob=0,
                                     event_start=1.0, event_red=1.0, event_dist=(5.0, 20.0)), seed=0)
    obs = env.reset()
    st = obs[:, env.obs_slices["stop"]]
    has_light = st[:, 1] > 0.5
    assert has_light.mean() > 0.5
    assert (st[has_light, 4] > 0.5).mean() > 0.95          # feu rouge au départ
    d = st[has_light, 0] * 100
    assert d.min() > 3.0 and d.max() < 21.0
    # vitesse de départ toujours arrêtable avant la ligne (3 m/s²)
    assert np.all(env.v[has_light] <= np.sqrt(2 * 3.0 * np.maximum(d - 1.0, 0)) + 1e-3)


@pytest.mark.parametrize("stage", [1, 2, 4, 6])
def test_curriculum_stages_are_fair_for_the_expert(pool, stage):
    """Chaque palier à départs particuliers doit rester jouable : l'expert réussit presque toujours."""
    env = DriveEnv(pool, DriveConfig(num_envs=96, **CURRICULUM[stage][0]), seed=stage)
    pol = RuleBasedDriver(env)
    obs = env.reset()
    reasons = []
    for _ in range(1500):
        obs, r, te, tr, info = env.step(pol(obs))
        if "done_idx" in info:
            reasons += info["ep_reason"].tolist()
        if len(reasons) >= 150:
            break
    assert len(reasons) >= 60
    assert np.mean(np.array(reasons) == GOAL) > 0.95


def test_action_repeat_equals_manual_repetition(pool):
    kw = dict(num_envs=16, lights=False, stop_signs=False, ped_prob=0, traffic_prob=0, random_start_speed=0.0,
              action_mode="speed")
    a = DriveEnv(pool, DriveConfig(action_repeat=4, **kw), seed=5)
    b = DriveEnv(pool, DriveConfig(action_repeat=1, **kw), seed=5)
    a.reset()
    b.reset()
    act = np.tile([[0.0, 0.2]], (16, 1)).astype(np.float32)
    _, ra, *_ = a.step(act)
    rb = np.zeros(16, np.float32)
    for _ in range(4):
        _, r, *_ = b.step(act)
        rb += r
    assert np.allclose(a.x, b.x) and np.allclose(a.v, b.v)
    assert np.allclose(ra, rb, atol=1e-5)


def test_rule_bonus_when_waiting_at_red(pool):
    """Un conducteur qui attend au rouge touche le bonus « règle respectée » en franchissant la ligne."""
    kw = dict(CURRICULUM[1][0])
    kw.update(num_envs=64, event_red=1.0, r_goal=0.0)
    env = DriveEnv(pool, DriveConfig(**kw), seed=1)
    pol = RuleBasedDriver(env)
    obs = env.reset()
    rewards = []
    for _ in range(1200):
        obs, r, te, tr, info = env.step(pol(obs))
        if "done_idx" in info:
            rewards += info["ep_return"].tolist()
        if len(rewards) >= 40:
            break
    # épisodes courts (fin après la ligne) : le bonus +2 domine le retour, sans le +5 d'arrivée
    assert np.median(rewards) > 1.5


def test_yellow_rule_is_fair_and_enforced(pool):
    """Règle de l'orange (R412-31) : l'expert la respecte ; un conducteur qui ignore les feux la viole."""
    from autodrive.baselines import PurePursuit
    from autodrive.sim.drive_env import RED_LIGHT, YELLOW_LIGHT
    kw = dict(num_envs=96, lights=True, stop_signs=False, ped_prob=0.0, traffic_prob=0.0, yellow_rule=True)
    env = DriveEnv(pool, DriveConfig(**kw), seed=4)
    pol = RuleBasedDriver(env)
    obs = env.reset()
    reasons = []
    for _ in range(3000):
        obs, r, te, tr, info = env.step(pol(obs))
        if "done_idx" in info:
            reasons += info["ep_reason"].tolist()
        if len(reasons) >= 120:
            break
    reasons = np.array(reasons)
    assert np.mean(reasons == GOAL) > 0.97
    env = DriveEnv(pool, DriveConfig(**kw), seed=5)
    pp = PurePursuit(env)
    obs = env.reset()
    bad = []
    for _ in range(3000):
        obs, r, te, tr, info = env.step(pp(obs))
        if "done_idx" in info:
            bad += info["ep_reason"].tolist()
    assert np.any(np.isin(bad, (RED_LIGHT, YELLOW_LIGHT)))


def test_optional_observation_blocks(pool):
    base = DriveEnv(pool, DriveConfig(num_envs=4), seed=0)
    full = DriveEnv(pool, DriveConfig(num_envs=4, obs_fine_dist=True, obs_light_timer=True), seed=0)
    assert full.obs_dim == base.obs_dim + 4
    obs = full.reset()
    assert np.isfinite(obs).all()
    near = obs[:, full.obs_slices["near"]]
    assert np.all((near >= 0) & (near <= 1))
    assert np.all(obs[:, full.obs_slices["light_t"]] >= 0)


def test_zone_approach_rewards_creeping_to_the_line(pool):
    """Avec zone_approach, s'approcher lentement d'un feu rouge rapporte ; sans, la progression est nulle."""
    def creep_reward(flag):
        env = DriveEnv(pool, DriveConfig(num_envs=64, lights=True, stop_signs=False, ped_prob=0, traffic_prob=0,
                                         event_start=1.0, event_red=1.0, event_dist=(25.0, 30.0), event_speed=0.0,
                                         zone_approach=flag, w_comfort=0.0), seed=2)
        obs = env.reset()
        st = obs[:, env.obs_slices["stop"]]
        red = (st[:, 4] > 0.5)
        total = np.zeros(env.n)
        for _ in range(20):    # avance lentement (~2 m/s)
            a = np.zeros((env.n, 2), np.float32)
            a[:, 1] = 0.12
            obs, r, *_ = env.step(a)
            total += r
        return total[red].mean()
    assert creep_reward(True) > creep_reward(False) + 0.05
