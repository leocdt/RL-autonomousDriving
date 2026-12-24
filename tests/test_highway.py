import numpy as np

from autodrive.live.highway import Axis, describe, provoke, run
from autodrive.sim.highway import (CAR, CRASH, CUT_IN, EGO_L, GOAL, LANE_W, LENGTH, MISSED_EXIT, OFFROAD, REASONS, RUNNING, TIMEOUT, TRUCK,
                                   UNDERTAKE, WIDTH, HighwayConfig, HighwayEnv, ScriptedDriver)

EMPTY = dict(difficulty=0.0, entry=0.0, exit=0.0, lanes3=0.0, curve=0.0)


def _place(env, j, ds, lane, v, kind=CAR):
    env.on[:, j], env.os[:, j], env.olane[:, j], env.oy[:, j] = True, env.s + ds, lane, (lane + 0.5) * LANE_W
    env.ov[:, j], env.ov0[:, j], env.okind[:, j], env.oL[:, j], env.oW[:, j] = v, v, kind, LENGTH[kind], WIDTH[kind]
    env.oT[:, j], env.owait[:, j], env.serial[:, j] = 1.3, 1e9, j + 1


def _alone(lane=0, v=25.0, **kw):
    env = HighwayEnv(HighwayConfig(num_envs=1, action_repeat=1, **{**EMPTY, **kw}), seed=1)
    env.reset()
    env.y[:], env.v[:], env.psi[:], env.steer[:], env.target[:] = (lane + 0.5) * LANE_W, v, 0.0, 0.0, 0
    env.cover = env._ego_cover()
    return env


def test_world_is_fair_to_a_careful_driver():
    """Un conducteur qui ne double jamais ne fait presque aucune faute : les autres ne lui rentrent pas dedans."""
    env = HighwayEnv(HighwayConfig(num_envs=192, entry=0.0, exit=0.0, distance=1500.0), seed=4)
    act, obs, why = ScriptedDriver(env, "suit"), env.reset(), []
    for _ in range(560):
        obs, _, _, _, info = env.step(act(obs))
        assert np.isfinite(obs).all()
        why += list(info.get("ep_reason", ()))
    why = np.array(why)
    assert len(why) >= 250 and (why == GOAL).mean() > 0.97


def test_cutting_in_front_of_a_fast_car_is_a_fault():
    for strict in (False, True):
        env = _alone(strict=strict)
        _place(env, 0, -34.0, 1, 38.0)
        why = RUNNING
        for _ in range(60):                                    # déboîte sans regarder
            aim = np.clip(0.35 * (1.5 * LANE_W - env.y) - env.v * env.psi, -1, 1)
            _, code = env._step_once(np.array([[aim[0] / 3.0 * 1.2, 0.2]], np.float32))
            why = int(code[0])
            if why != RUNNING:
                break
        assert why in (CUT_IN, CRASH)
    env = _alone(strict=True)                                  # la même, mais personne derrière : aucun reproche
    for _ in range(60):
        aim = np.clip(0.35 * (1.5 * LANE_W - env.y) - env.v * env.psi, -1, 1)
        _, code = env._step_once(np.array([[aim[0] / 3.0 * 1.2, 0.2]], np.float32))
        assert code[0] == RUNNING


def test_passing_on_the_right_is_a_fault():
    env = _alone(lane=0, v=33.0)
    _place(env, 0, 12.0, 1, 26.0)
    codes = {int(env._step_once(np.array([[0.0, 0.7]], np.float32))[1][0]) for _ in range(40)}
    assert UNDERTAKE in codes


def test_exit_must_be_taken():
    for lane, want in ((-1, GOAL), (0, MISSED_EXIT)):
        env = _alone(lane=lane, v=25.0)
        env.exit_s[:], env.exit_end[:], env.goal_s[:] = -10.0, 60.0, 1e9
        codes = {int(env._step_once(np.array([[0.0, 0.3]], np.float32))[1][0]) for _ in range(40)}
        assert want in codes and not codes & {OFFROAD, TIMEOUT}


def test_lane_shaping_does_not_pay_for_staying():
    """Le potentiel vaut plus à gauche d'un camion que derrière lui, et rouler au même endroit ne rapporte rien."""
    env = _alone(w_lane=1.0)
    _place(env, 0, 25.0, 0, 23.0, TRUCK)
    behind = env._promise()[0]
    env.y[:] = 1.5 * LANE_W
    assert env._promise()[0] > behind + 0.4
    env.on[:] = False
    assert env._promise()[0] == 1.0


def test_curved_road_keeps_distances():
    env = HighwayEnv(HighwayConfig(num_envs=1, curve=1.0), seed=3)
    env.reset()
    env.exit_s[:], env.exit_end[:] = 2000.0, 2180.0
    ax = Axis(env, 2180.0)
    a, b = np.array(ax.world(500.0, 0.0)[:2]), np.array(ax.world(500.0, 7.0)[:2])
    assert abs(np.hypot(*(a - b)) - 7.0) < 1e-6
    p = np.stack(ax.world(np.arange(0.0, 1000.0), 0.0)[:2], 1)
    assert np.allclose(np.hypot(*np.diff(p, axis=0).T), 1.0, atol=5e-3)
    m = describe(env, ax, np.random.default_rng(0))
    assert m["kind"] == "highway" and len(m["highway"]["axis"]) == len(ax.s) and m["decor"]["trees"]


def test_live_trip_and_provoked_events():
    """Une course du launcher avec le conducteur programmé : mêmes messages que la ville, images complètes."""
    from autodrive.live.engine import Control

    class Follow:                                              # reste sur sa voie, à vitesse constante : assez pour tester le format
        def __call__(self, obs):
            return np.tile(np.array([[0.0, 0.2]], np.float32), (len(obs), 1))

    o = dict(seed=5, traffic=2, surprises=0, weather="clear")
    msgs = list(run(Follow(), {}, o, Control(), "essai/final.pt"))
    data = msgs[0]["data"]
    frames = data["frames"] + [f for m in msgs[1:-1] if m["type"] == "frames" for f in m["frames"]]
    assert msgs[-1]["type"] == "end" and msgs[-1]["reason"] in REASONS and data["map"]["kind"] == "highway"
    assert {"e", "c", "a", "fx", "hw", "r"} <= set(frames[0]) and len(frames[0]["fx"]) == 4 and len(frames[0]["c"][0]) == 8
    env = _alone(v=28.0)
    assert provoke(env, "panic")                               # personne devant : refusé, avec un message
    assert provoke(env, "crossing") is None and env.on[0].sum() == 1 and env.ov[0].max() > 35.0
    _place(env, 1, 40.0, 0, 24.0, TRUCK)
    assert provoke(env, "panic") is None and env.opanic[0, 1] > 0
    assert env.oL[0, 1] > EGO_L


def test_squeeze_drills_put_a_car_beside_us_near_the_exit():
    env = HighwayEnv(HighwayConfig(num_envs=64, squeeze=1.0, entry=0.0), seed=2)
    env.reset()
    ds = env.os[:, 0] - env.s
    assert env.on[:, 0].all() and (np.abs(ds) <= 11.0).all() and (env.olane[:, 0] == 0).all()
    assert (env.lane_of(env.y) == 1).all() and (env.exit_s < 900.0).all()
    _, why = env._step_once(np.zeros((64, 2), np.float32))
    assert (why == RUNNING).all()                              # personne ne se touche au départ


def test_abreast_drills_put_a_vehicle_beside_us_on_the_slip_road():
    env = HighwayEnv(HighwayConfig(num_envs=64, abreast=1.0, entry=1.0, obs_near=True), seed=2)
    env.reset()
    ds = np.where(env.on, np.abs(env.os - env.s[:, None]), 1e6)
    beside = ds.argmin(1)
    assert (ds.min(1) <= 14.0).all() and (env.y < 1.3).all()
    assert 0.4 < (env.okind[np.arange(64), beside] == TRUCK).mean() < 0.9
    assert 0.2 < (env.olane[np.arange(64), beside] == 1).mean() < 0.8          # sur la première voie, ou sur la deuxième
    _, why = env._step_once(np.zeros((64, 2), np.float32))
    assert (why == RUNNING).all()


def test_near_distances_tell_alongside_from_clear():
    """Un camion qui nous chevauche encore de 3 m, ou passé de 3 m : l'écart doit se voir, il décide de l'insertion."""
    env = HighwayEnv(HighwayConfig(num_envs=2, obs_near=True, **EMPTY | dict(entry=1.0)), seed=0)
    env.reset()
    env.on[:], env.v[:] = False, 22.0
    env.on[:, 0], env.okind[:, 0], env.olane[:, 0], env.oL[:, 0], env.oW[:, 0] = True, TRUCK, 0, LENGTH[TRUCK], WIDTH[TRUCK]
    env.oy[:, 0], env.ov[:, 0], touch = LANE_W / 2, 22.0, (LENGTH[TRUCK] + 4.6) / 2
    env.os[:, 0] = env.s + touch + np.array([-3.0, 3.0])
    near, cars = (env._observe(np.arange(2))[:, env.obs_slices[k]] for k in ("near", "cars"))
    assert abs(near[1] - near[0]).max() > 0.3 and abs(cars[1] - cars[0]).max() < 0.1      # l'ancienne mesure bouge à peine


def test_training_drills_are_off_in_the_launcher():
    from autodrive.sim.highway import TRAINING_OFF
    assert all(not v and getattr(HighwayConfig(), k) == v for k, v in TRAINING_OFF.items())
    assert {"drill", "squeeze", "abreast", "strict"} <= set(TRAINING_OFF)


def test_second_lane_is_seen_from_the_slip_road():
    """En s'insérant, il filait en diagonale dans la voiture de la deuxième voie : depuis la bretelle, elle n'existait pas pour lui."""
    env = HighwayEnv(HighwayConfig(num_envs=2, obs_near=True, obs_far=True, **EMPTY | dict(entry=1.0)), seed=0)
    env.reset()
    env.on[:], env.v[:] = False, 24.0
    _place(env, 0, 2.0, 1, 24.0)
    env.on[1, 0] = False
    a, b = env._observe(np.arange(2))
    other = np.r_[0:env.obs_slices["far"].start]
    assert np.allclose(a[other][env.obs_slices["cars"]], b[other][env.obs_slices["cars"]])       # invisible autrement
    assert a[env.obs_slices["far"]][0] == 1 and a[env.obs_slices["far"]][1] < 0 and b[env.obs_slices["far"]][0] == 0


def test_flank_drills_are_playable():
    env = HighwayEnv(HighwayConfig(num_envs=128, flank=1.0, entry=0.0, abreast=0.0), seed=2)
    env.reset()
    ds = np.where(env.on & (np.abs(env.olane - env.lane_of(env.y)[:, None]) == 1), np.abs(env.os - env.s[:, None]), 1e6)
    assert (ds.min(1) <= 11.5).mean() > 0.95
    _, why = env._step_once(np.zeros((128, 2), np.float32))
    assert (why == RUNNING).all()
