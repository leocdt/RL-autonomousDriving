"""Réseau ouvert : lire les neurones ne change rien à la conduite, en éteindre a l'effet annoncé."""
from pathlib import Path

import numpy as np
import pytest
import torch

from autodrive.brain import Brain, MappedBrain
from autodrive.evaluate import EVAL_OVERRIDES, SCENARIOS
from autodrive.live.engine import DRIVE_CKPT, Control, Engine
from autodrive.rl.ppo import ActorCritic, Agent
from autodrive.sim.drive_env import NO_EVENT, DriveConfig, DriveEnv
from autodrive.world.pool import MapPool

ROOT = Path(__file__).resolve().parents[1]


@pytest.fixture(scope="module")
def small():
    torch.manual_seed(0)
    agent = Agent(ActorCritic(12, 2, hidden=32, dist="beta"), None)
    return agent, [np.zeros(32), np.full(32, 0.1)], np.random.default_rng(0).normal(size=(50, 12)).astype(np.float32)


def test_intact_brain_drives_like_the_model(small):
    agent, rest, obs = small
    assert np.array_equal(Brain(agent, rest)(obs), agent(obs))


def test_silent_neurons_carry_nothing(small):
    agent, rest, obs = small
    brain = Brain(agent, rest)
    brain.silence([[], range(32)])                     # toute la 2e couche : la décision ne dépend plus de rien
    assert np.ptp(brain(obs), axis=0).max() < 1e-6
    brain.silence([[], []])
    assert np.array_equal(brain(obs), agent(obs))


def _shipped(model):
    agent, ck = Agent.load(ROOT / DRIVE_CKPT[model])
    return agent, ck, MappedBrain.load(agent, ROOT / DRIVE_CKPT[model])


@pytest.mark.parametrize("model", ["new", "old"])
def test_shipped_map_is_consistent(model):
    _, _, brain = _shipped(model)
    zones = [set(g["neurons"][1]) for g in brain.spec["groups"]]
    assert [g["key"] for g in brain.spec["groups"]] == ["regles", "obstacles", "volant", "hasard"]
    assert all(len(z) == 20 for z in zones) and len(set().union(*zones)) == 80       # disjointes
    assert set().union(*zones) <= set(brain.spec["alive_idx"][1])                    # aucun neurone inactif
    assert [len(r) for r in brain.spec["rest"]] == [256, 256]


def test_rule_zone_carries_the_red_light():
    """Devant un feu rouge, voie libre : sans la zone des règles le modèle n'a plus de raison de ralentir."""
    agent, ck, brain = _shipped("new")
    kw = {k: v for k, v in ck["env_cfg"].items() if k in DriveConfig.__dataclass_fields__ and k != "num_envs"}
    kw.update({**EVAL_OVERRIDES, **SCENARIOS["feux_stops"]}, preview_dists=tuple(kw["preview_dists"]))
    env = DriveEnv(MapPool.build(range(3000, 3004), routes_per_map=8, cache_dir=None, workers=1, verbose=False),
                   DriveConfig(num_envs=64, **kw), seed=1)
    obs, seen, sl = env.reset(), [], env.obs_slices["stop"].start
    for _ in range(120):
        seen.append(obs[(obs[:, sl + 4] > 0.5) & (obs[:, sl] * NO_EVENT < 25.0) & (obs[:, sl] > 0.03)])
        obs = env.step(agent(obs))[0]
    o = np.concatenate(seen)
    assert len(o) > 100
    speed = {}
    for z in ("", "regles", "hasard"):
        brain.set_groups([z])
        speed[z] = float(np.clip((brain(o)[:, 1] + 0.6) / 1.6, 0, 1).mean())
    gain = {z: speed[z] - speed[""] for z in ("regles", "hasard")}
    assert gain["regles"] > 0.2 and gain["regles"] > 3 * abs(gain["hasard"])      # témoin : 20 neurones au hasard


def test_inspection_agrees_with_silencing():
    agent, _, brain = _shipped("new")
    o = np.random.default_rng(3).normal(size=(1, 112)).astype(np.float32)
    brain.set_groups(["volant"])
    r = brain.inspect(o)
    assert np.allclose(r["intact"], agent(o)[0]) and r["act"].shape == (512,)
    for z, (on, off) in r["zones"].items():
        for value, zones in ((on, {"volant"} - {z}), (off, {"volant", z})):
            brain.set_groups(zones)
            assert np.allclose(brain(o)[0], value, atol=1e-6)


def test_user_can_silence_a_zone_during_a_run():
    todo = [{"cmd": "clock", "t": 1e9}]
    ctl = Control(lambda: [todo.pop(0)] if todo else [])
    seen = []
    for msg in Engine().run(dict(mode="route", traffic=0, crowd=0, surprises=0, seed=4, silenced=["volant"]), ctl):
        frames = msg.get("frames") or msg.get("data", {}).get("frames", [])
        seen += [f["br"] for f in frames if "br" in f]
        if len(seen) == 6:
            todo.append({"cmd": "silence", "zones": ["regles"]})
        if len(seen) >= 14:
            break
    assert seen[0]["off"] == ["volant"] and seen[-1]["off"] == ["regles"]
    assert len(seen[-1]["n"]) == 512 and set(seen[-1]["z"]) == {"regles", "obstacles", "volant", "hasard"}
