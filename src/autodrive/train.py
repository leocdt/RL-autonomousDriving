"""Lancer un entraînement PPO.

Exemples :
    python -m autodrive.train --run-name lane_v1 --total-steps 20000000
    python -m autodrive.train --run-name nuit1 --total-steps 300000000 --max-hours 8
    python -m autodrive.train --run-name lane_v1 --resume runs/lane_v1/latest.pt
    python -m autodrive.train --run-name test --env w_lat=0.05 --env r_crash=-20
"""
from __future__ import annotations

import argparse
import json
from dataclasses import fields

from .rl.ppo import PPOConfig, train


def _parse_value(v: str):
    try:
        return json.loads(v)
    except json.JSONDecodeError:
        return v


def build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    defaults = PPOConfig()
    for f in fields(PPOConfig):
        name = "--" + f.name.replace("_", "-")
        default = getattr(defaults, f.name)
        if f.name == "env":
            ap.add_argument("--env", action="append", default=[], metavar="CLE=VALEUR",
                            help="surcharge d'un paramètre de DriveConfig (répétable)")
        elif isinstance(default, bool):
            ap.add_argument(name, action=argparse.BooleanOptionalAction, default=default)
        else:
            ap.add_argument(name, type=lambda v, t=type(default): t(float(v)) if t is int else t(v),
                            default=default, help=f"(défaut : {default})")
    return ap


def main(argv=None):
    args = build_parser().parse_args(argv)
    kw = vars(args)
    env_over = dict(item.split("=", 1) for item in kw.pop("env"))
    cfg = PPOConfig(**kw, env={k: _parse_value(v) for k, v in env_over.items()})
    train(cfg)


if __name__ == "__main__":
    main()
