"""Launcher : trafic complet, foule, places le long de la rue, enchaînement conduite puis stationnement.

Les politiques entraînées ne sont pas versionnées : l'agent est remplacé ici par le conducteur à règles.
"""
import numpy as np
import pytest

from autodrive.baselines import RuleBasedDriver
from autodrive.live.ambient import CAR_LEN, LaneGraph
from autodrive.live.engine import CROWD, STOP_GAP, TRAFFIC, LiveEnv
from autodrive.live.site import FAR, STOP_X, STRIP_X, SiteParking, clear_decor, find_sites
from autodrive.sim.drive_env import DriveConfig, DriveEnv
from autodrive.sim.parking_env import CRENEAU, TYPES
from autodrive.world.pool import E_KIND, MapPool
from autodrive.world.routes import RS
from autodrive.world.rules import LIGHT, STOP_SIGN, YIELD, light_state

CFG = dict(num_envs=1, lights=True, stop_signs=True, traffic_prob=1.0)


@pytest.fixture(scope="module")
def pool():
    return MapPool.build(range(3000, 3004), routes_per_map=8, cache_dir=None, workers=1, verbose=False)


def _route(pool, kind="city"):
    ks = [k for k in range(pool.n_routes) if pool.nets[pool.route_map[k]].kind == kind and pool.stop_cnt[k] > 0]
    return max(ks, key=lambda k: pool.route_len[k])


def test_training_traffic_has_one_slot_per_vehicle(pool):
    """traffic_max = 8 doit vraiment pouvoir donner 8 véhicules (il était plafonné à 3)."""
    env = DriveEnv(pool, DriveConfig(num_envs=64, traffic_prob=1.0, traffic_max=8), seed=0)
    env.reset()
    assert env.traffic.active.sum(1).max() > 3
    assert DriveEnv(pool, DriveConfig(num_envs=2), seed=0).traffic.k == 3      # réglage d'entraînement inchangé


def test_lane_graph_follows_routes(pool):
    k = _route(pool)
    g = LaneGraph(pool, int(pool.route_map[k]))
    pieces = g.route_pieces(pool.route_paths[k])
    end = pieces[-1][1] + g.pieces[pieces[-1][0]].length
    assert abs(end - pool.route(k)[-1, RS]) < 3.0                              # même abscisse que l'agent
    for (a, _), (b, _) in zip(pieces[:-1], pieces[1:]):
        assert b in g.pieces[a].nexts
        assert np.linalg.norm(g.pieces[a].pts[-1] - g.pieces[b].pts[0]) < 0.5


@pytest.mark.parametrize("kind", ["city", "countryside"])
def test_dense_traffic_is_orderly(pool, kind):
    """90 s de trafic très dense : pas de voitures l'une dans l'autre, pas de feu grillé, pas de blocage."""
    env = LiveEnv(pool, DriveConfig(**CFG, ped_prob=1.0), 5, _route(pool, kind), traffic=2, crowd=2)
    obs = env.reset()
    driver, tr = RuleBasedDriver(env), env.traffic
    seen, overlaps, red, moved = 0, 0, 0, 0.0
    for _ in range(900):
        lines = {j: (c, c.pc, c.s) for j, c in enumerate(tr.cars) if c is not None}
        obs, *_ = env.step(driver(obs))
        seen = max(seen, int(tr.active.sum()))
        a = np.nonzero(tr.active[0])[0]
        d = np.hypot(tr.x[0, a][:, None] - tr.x[0, a], tr.y[0, a][:, None] - tr.y[0, a]) + np.eye(len(a)) * 1e3
        overlaps += int((d < 1.9).sum()) // 2                                  # plus proche que la largeur d'une voiture
        for j, (car, pc, s) in lines.items():
            c, p = tr.cars[j], tr.graph.pieces[pc]
            if c is not car or p.kind != LIGHT:                                # l'emplacement a pu changer de voiture
                continue
            f0, f1 = s + CAR_LEN / 2, (c.s if c.pc == pc else p.length + c.s) + CAR_LEN / 2
            if f0 <= p.line_s < f1 and int(light_state(*p.light, env.light_clock[0])) == 2:
                red += 1
        moved += sum(c.v for c in tr.cars if c is not None) * 0.1
        if env.over:
            break
    assert seen >= 0.7 * TRAFFIC[kind][0][2]
    assert overlaps == 0 and red == 0
    assert moved / max(seen, 1) > 60.0                                         # chaque voiture avance vraiment


@pytest.fixture(scope="module")
def prio_pool():
    return MapPool.build(range(3000, 3006), routes_per_map=12, cache_dir=None, workers=1, verbose=False, priorities=True)


@pytest.mark.parametrize("hidden", [True, False])
def test_priority_roads_in_full_traffic(prio_pool, hidden):
    """Sur les cartes à priorités : les voitures ne se percutent pas, ne se bloquent pas, et ne nous attendent plus."""
    pool = prio_pool
    ks = [[k for k in range(pool.n_routes) if pool.stop_cnt[k] <= 3 and kind in pool.stops(k)[:, E_KIND]][:2] for kind in (STOP_SIGN, YIELD)]
    ks = ks[0] + ks[1]
    met = waited = 0
    for n, k in enumerate(ks):
        cfg = DriveConfig(**{**CFG, "ped_prob": 0.0}, cross=True, obs_cross=True, obs_hazard=True, obs_extra=True, cross_hidden=hidden,
                          obs_fine_dist=True)
        env = LiveEnv(pool, cfg, n, k, traffic=2, crowd=0)
        obs, driver = env.reset(), RuleBasedDriver(env)
        moved = 0.0
        for _ in range(1500):
            obs, *_ = env.step(driver(obs))
            tr = env.traffic
            j = np.nonzero(tr.active[0])[0]
            moved += tr.v[0, j].sum()
            d = np.hypot(tr.x[0, j][:, None] - tr.x[0, j], tr.y[0, j][:, None] - tr.y[0, j]) + 99 * np.eye(len(j))
            assert d.min() > 1.7                                     # deux voitures ne s'encastrent jamais
            met += int(env.cross.met[0])
            waited += int(env.cross.ev[0] >= 0 and env.v[0] < 0.3)
            if env.over:
                break
        assert moved > 500
    assert met > 0 and waited > 0


def test_crowd_levels_grow_and_respect_the_road(pool):
    k, counts = _route(pool), []
    for level in range(3):
        env = LiveEnv(pool, DriveConfig(**CFG, ped_prob=CROWD[level][0]), 1, k, traffic=0, crowd=level)
        obs, n = env.reset(), 0
        driver = RuleBasedDriver(env)
        for _ in range(600):
            obs, *_ = env.step(driver(obs))
            n = max(n, int(env.peds.active.sum()))
            assert obs[0, env.obs_slices["cw"]][2] <= 1.0                      # au plus 2 piétons annoncés, comme à l'entraînement
            if env.over:
                break
        counts.append(n)
    assert counts[0] <= counts[1] <= counts[2] and counts[2] > counts[0]


@pytest.mark.parametrize("kind", range(3))
def test_sites_and_requested_stop(pool, kind):
    """La place est à droite de la voie, le décor est dégagé, et l'arrêt demandé ressemble à un stop."""
    k, sites = next((k, q) for k in range(pool.n_routes) if (q := find_sites(pool, k, kind, min_s=60.0)))
    site = sites[0]
    route = pool.route(k)
    i = int(np.argmin(np.abs(route[:, RS] - site.s)))
    lx, ly, lh = site.to_local(route[i, 0], route[i, 1], route[i, 2])
    assert abs(lx) < 0.5 and 2.0 < ly < 4.0 and abs(lh) < 0.1
    x, y, h = site.to_world(*site.to_local(12.0, -7.0, 0.4))
    assert np.allclose([x, y, h], [12.0, -7.0, 0.4], atol=1e-5)
    decor = {"buildings": [[*site.to_world(0, -6, 0)[:2], 10, 10, 9, 0.0, "#fff"]], "trees": [], "lamps": []}
    assert clear_decor(decor, site)["buildings"] == []

    env = LiveEnv(pool, DriveConfig(**CFG, ped_prob=0.0), 2, k, traffic=0, crowd=0)
    env.reset()
    env.park_line = 20.0 + float(env.s[0])
    valid, d, sign, _, line = env._stop_info(np.arange(1))
    assert valid[0] and sign[0] == 2 and line[0] == env.park_line and 0 < d[0] < 20

    park = SiteParking(kind, occupancy=0.75, seed=3)
    obs = park.begin(STOP_X[kind], 2.25 if kind == CRENEAU else ly, 0.0, 0.0)
    assert obs.shape == (1, park.obs_dim) and park.bounds[0, 3] == np.float32(FAR[kind])
    assert not (park.step(np.zeros((1, 2)))[4])                                # départ sans collision
    assert abs(STOP_X[kind]) < STRIP_X and min(STOP_GAP.values()) > 0 and TYPES[kind]


@pytest.mark.parametrize("kind", ["city", "countryside"])
def test_surprises_in_full_traffic(pool, kind):
    """Imprévus fréquents dans le trafic complet : l'expert s'en sort, les autres voitures ne traversent personne."""
    cfg = DriveConfig(**CFG, ped_prob=0.0, obs_hazard=True, hazard_prob=1.0, hazard_gap=(40.0, 90.0), hazard_brake=(3.0, 6.0),
                      hazard_hard=0.0)
    met = 0
    for seed in range(3):
        env = LiveEnv(pool, cfg, seed, _route(pool, kind), traffic=1, crowd=0)
        obs, driver, tr, hz = env.reset(), RuleBasedDriver(env), env.traffic, env.hazards
        for _ in range(700):
            obs, _, _, _, info = env.step(driver(obs))
            gap, v = env.oncoming_info()
            assert gap.shape == v.shape == (1,)
            if env.over:
                assert env.reasons[info["ep_reason"][0]] != "hazard_hit"
                break
        met += int(hz.count[0])
    assert met >= 3


def test_messy_street_parking_is_free_of_collisions(pool):
    for kind in range(3):
        for seed in range(20):
            park = SiteParking(kind, 0.75, seed, messy=1.0, far=9.0)
            park.begin(STOP_X[kind], 2.25 if kind == CRENEAU else 3.2, 0.0, 0.0)
            _, _, _, _, info = park.step(np.zeros((1, 2)))
            assert "ep_reason" not in info and park.bounds[0, 3] == 9.0



def test_user_can_provoke_events(pool):
    """Direct : le calcul attend l'affichage, et les événements demandés se produisent."""
    from autodrive.live.engine import Control
    cfg = DriveConfig(**CFG, ped_prob=0.0, obs_hazard=True, hazard_prob=1e-9)
    env = LiveEnv(pool, cfg, 1, _route(pool), traffic=0, crowd=0)
    obs, driver, did = env.reset(), RuleBasedDriver(env), set()
    box = [{"cmd": "clock", "t": 5.0, "speed": 1.0}]
    ctl = Control(lambda: [box.pop()] if box else [])
    ctl.sync(5.9)                                     # moins d'une seconde d'avance : on continue
    assert ctl.shown == 5.0
    for _ in range(1500):
        for what in ("crossing", "amber", "panic"):
            if what not in did:
                ctl.wanted.append(what)
                before = (int(env.hazards.state[0]), float(env.light_clock[0]))
                if ctl.trigger(env) is None:
                    did.add(what)
                    assert what != "crossing" or env.hazards.state[0] != before[0]
                    assert what != "amber" or env._stop_info(np.arange(1))[3][0] == 1
        obs, *_ = env.step(driver(obs))
        if env.over:
            break
    assert {"crossing", "amber"} <= did


@pytest.mark.parametrize("v0, away, grip", [(8.0, 45.0, 1.0), (13.0, 58.0, 0.7), (2.0, 10.0, 1.0)])
def test_camera_model_is_stopped_at_the_parking_spot(pool, v0, away, grip):
    """L'arrêt devant les places n'est ni un feu ni un stop : la caméra ne peut pas le voir, le superviseur la ralentit."""
    from autodrive.live.engine import SPOT, _Recorder
    k = 0
    env = LiveEnv(pool, DriveConfig(num_envs=1, action_mode="speed", stop_zone=0.4, max_episode_s=300.0, lights=False), 1, k, 0, 0, grip)
    env.reset()
    env.traffic.clear(0)
    env.peds.clear(np.arange(1))
    env.traffic.count = 0
    env.park_line = float(env.s[0]) + away
    env.v[:] = v0
    see = _Recorder(env, int(pool.route_map[k]), None)._perceived(np.arange(1))
    assert see["stop"][1] == SPOT                              # affiché autrement qu'une ligne de stop
    full = np.array([[0.0, 1.0]], np.float32)
    assert env.slow_for_spot(np.array([[0.0, -1.0]], np.float32))[0, 1] == -1.0      # il ne fait jamais accélérer
    for _ in range(200):
        act = full.copy()
        act[0, 0] = np.clip(-0.4 * env.lat[0] - 1.2 * env.herr[0], -1, 1)
        env.step(env.slow_for_spot(act))
        if env.v[0] < 0.2:
            break
    assert env.v[0] < 0.5 and 0.0 < env.to_spot() < 1.6 and env.stop_ok[0] and not env.over


def test_last_rides_are_remembered(tmp_path):
    import json

    from autodrive.live.__main__ import remember
    f = tmp_path / "courses.jsonl"
    for k in range(205):
        remember(dict(seed=k), "car_hit", f)
    remember(None, "rien", f)
    lines = [json.loads(q) for q in f.read_text().splitlines()]
    assert len(lines) == 200 and lines[-1]["options"] == {"seed": 204} and lines[-1]["fin"] == "car_hit"
