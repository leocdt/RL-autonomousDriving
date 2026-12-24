"""Carrefours à priorité : signalisation cohérente, voitures qui ne s'arrêtent pas, refus de priorité détecté."""
import numpy as np
import pytest

from autodrive.baselines import RuleBasedDriver
from autodrive.sim.cross import OBS, _hidden
from autodrive.sim.drive_env import CAR_HIT, GOAL, PRIORITY, STUCK, DriveConfig, DriveEnv
from autodrive.world.pool import E_KIND, MapPool
from autodrive.world.rules import LIGHT, STOP_SIGN, YIELD, main_roads

KW = dict(cross=True, obs_cross=True, obs_hazard=True, obs_extra=True, obs_fine_dist=True, cross_start=1.0, ped_prob=0.0,
          traffic_prob=0.0, max_off_route=4.0)


@pytest.fixture(scope="module")
def pool():
    return MapPool.build(range(3000, 3006), routes_per_map=12, cache_dir=None, workers=1, verbose=False, priorities=True)


def test_priority_signs(pool):
    old = MapPool.build(pool.seeds, routes_per_map=12, cache_dir=None, workers=1, verbose=False)
    assert np.array_equal(old.route_flat, pool.route_flat)           # mêmes cartes, mêmes itinéraires
    assert (old.stop_tbl[:, E_KIND] == LIGHT).sum() == (pool.stop_tbl[:, E_KIND] == LIGHT).sum()
    kinds = {a.kind for r in pool.rules for a in r.approaches}
    assert kinds == {LIGHT, STOP_SIGN, YIELD}
    for net, rules in zip(pool.nets, pool.rules):
        for n in {a.node for a in rules.approaches if a.kind != LIGHT}:
            main = main_roads(net, rules, n)
            assert len(main) in (0, 2) and len(net.incident(n)) >= 3


def _drive(pool, careful, steps=1200, **kw):
    env = DriveEnv(pool, DriveConfig(num_envs=48, **{**KW, **kw}), seed=2)
    obs, driver, out = env.reset(), RuleBasedDriver(env), []
    for _ in range(steps):
        if not careful:
            obs = obs.copy()
            obs[:, env.obs_slices["cross"]] = 0.0
        obs, *_, info = env.step(driver(obs))
        out += info.get("ep_reason", np.zeros(0, int)).tolist()
    return np.array(out)


def test_looking_beats_ignoring(pool):
    busy = dict(cross_none=0.0, cross_flow=(0.2, 0.3), cross_hidden=False)
    blind, careful = _drive(pool, False, **busy), _drive(pool, True, **busy)
    refused = lambda r: np.isin(r, (PRIORITY, CAR_HIT)).mean()  # noqa: E731
    assert refused(blind) > 0.25 and refused(careful) < 0.5 * refused(blind)
    assert (careful == STUCK).mean() < 0.05                           # attendre son tour n'est pas être bloqué


def test_empty_road_is_free(pool):
    out = _drive(pool, True, 700, cross_none=1.0)
    assert len(out) > 40 and (out == GOAL).mean() > 0.97


def test_buildings_hide_cars():
    b = np.array([[10.0, 0.0, 4.0, 4.0, 10.0, 0.3, 0, 0, 0]], np.float32)
    assert _hidden(0.0, 0.0, 20.0, 0.0, b) and not _hidden(0.0, 0.0, 20.0, 12.0, b) and not _hidden(0.0, 0.0, 6.0, 0.0, b)


def test_observation_block(pool):
    env = DriveEnv(pool, DriveConfig(num_envs=32, **KW), seed=0)
    obs, sl = env.reset(), env.obs_slices["cross"]
    assert sl.stop - sl.start == OBS and sl.stop == env.obs_dim
    for _ in range(60):
        obs, *_ = env.step(np.tile(np.array([[0.0, 0.3]], np.float32), (32, 1)))
        assert np.isfinite(obs).all() and np.abs(obs[:, sl]).max() < 3.0
    assert (obs[:, sl.start] > 0.5).any()                             # quelqu'un arrive, et on le voit


def test_training_only_rules_are_off_when_measuring():
    """Les règles strictes servent à apprendre. En évaluation et dans le launcher, une faute est physique : quelqu'un a dû freiner fort."""
    from autodrive.evaluate import EVAL_OVERRIDES
    from autodrive.live.engine import Engine
    from autodrive.sim.drive_env import DriveConfig
    strict = {k for k in DriveConfig.__dataclass_fields__ if k.endswith("_strict")} | {"stop_vague"}
    assert strict == {"cross_strict", "hazard_strict", "stop_vague"} and all(EVAL_OVERRIDES[k] is False for k in strict)
    _, kw = Engine().drive("prio")
    assert not any(kw[k] for k in strict)
    assert EVAL_OVERRIDES["stop_near"] == DriveConfig().stop_near == 6.0      # la marge d'entraînement n'entre pas dans la mesure
