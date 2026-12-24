"""Processus de calcul du launcher : reçoit un scénario, fait conduire le modèle, envoie les images.

    python -m autodrive.live --connect 54321                     # lancé par le visualiseur Godot
    python -m autodrive.live --out essai.json --mode enchaine --maneuver epi --seed 12    # sans Godot

Protocole : une ligne JSON par message, sur une connexion TCP locale (127.0.0.1).
Reçu : {"cmd": "run", "id": 3, "mode": ..., "kind": ..., "traffic": 0..2, "crowd": 0..2, "maneuver": ...,
        "surprises": 0..2, "seed": ..., "silenced": ["regles", ...]}      zones du réseau éteintes au départ
       {"cmd": "clock", "t": 12.3, "speed": 1}      instant affiché : le calcul garde 1 s d'avance
       {"cmd": "event", "what": "crossing" | "panic" | "parked" | "amber"}      imprévu provoqué par l'utilisateur
       {"cmd": "silence", "zones": ["regles", ...]}      éteint exactement ces zones du réseau de conduite
       {"cmd": "stop"}
Envoyé : {"type": "ready"}, puis pour chaque scénario start / frames / notice / end (ou error), avec le même "id".
Un nouveau « run » ou un « stop » reçu pendant un calcul l'interrompt.
"""
from __future__ import annotations

import argparse
import json
import os
import select
import socket
import sys
import time
import traceback
from pathlib import Path

os.environ.setdefault("OMP_NUM_THREADS", "2")
COURSES = Path(__file__).resolve().parents[3] / "cache" / "courses.jsonl"


class Interrupted(Exception):
    pass


def _dumps(msg: dict) -> str:
    return json.dumps(msg, separators=(",", ":"), ensure_ascii=False)


def serve(port: int):
    sock = socket.create_connection(("127.0.0.1", port), timeout=10)
    sock.settimeout(None)
    buf = b""

    def send(msg: dict):
        sock.sendall(_dumps(msg).encode() + b"\n")

    def receive() -> dict | None:
        nonlocal buf
        while b"\n" not in buf:
            chunk = sock.recv(65536)
            if not chunk:
                return None                          # le visualiseur est fermé
            buf += chunk
        line, buf = buf.split(b"\n", 1)
        return json.loads(line)

    held: list[dict] = []                            # message à traiter après l'interruption de la course

    def poll() -> list[dict]:
        """Commandes reçues pendant une course ; une demande de course ou d'arrêt l'interrompt."""
        out = []
        while b"\n" in buf or select.select([sock], [], [], 0)[0]:
            msg = receive()
            if msg is None or msg.get("cmd") in ("run", "stop"):
                held.append(msg)
                raise Interrupted
            out.append(msg)
        return out

    import torch
    torch.set_num_threads(1)
    from .engine import Control, Engine
    engine = Engine(verbose=True)
    try:
        engine.drive(), engine.park(), engine.pool()
    except Exception as err:                         # modèle absent, cache illisible...
        traceback.print_exc()
        send({"type": "error", "id": 0, "message": f"{type(err).__name__} : {err}"})
        return
    send({"type": "ready"})
    while (req := held.pop() if held else receive()) is not None:
        rid = req.get("id", 0)
        if req.get("cmd") == "region":                   # carte à afficher pour commander le taxi
            from .ride import picture
            try:
                send({"type": "region", "id": rid, "data": picture(int(req.get("n") or 1))})
            except Exception as err:
                traceback.print_exc()
                send({"type": "error", "id": rid, "message": f"{type(err).__name__} : {err}"})
            continue
        if req.get("cmd") != "run":
            continue
        opts = {k: req.get(k) for k in ("mode", "kind", "traffic", "crowd", "maneuver", "surprises", "weather", "hour", "model", "seed", "silenced", "region", "start", "client", "dest")}
        for k in ("traffic", "crowd", "surprises", "seed", "region"):
            opts[k] = int(opts[k]) if opts[k] is not None else None      # Godot envoie des nombres à virgule
        played = None
        try:
            control = None if req.get("unpaced") else Control(poll)
            for msg in engine.run(opts, control):
                played = msg["data"]["options"] if msg["type"] == "start" else played
                if msg["type"] == "end":
                    remember(played, msg["reason"])
                send({**msg, "id": rid})
                poll() if control is None else None
        except Interrupted:
            remember(played, "interrompue")
            continue
        except (BrokenPipeError, ConnectionResetError):
            return
        except Exception as err:
            traceback.print_exc()
            send({"type": "error", "id": rid, "message": f"{type(err).__name__} : {err}"})


def remember(options: dict | None, reason: str, path: Path = COURSES):
    """Garde les réglages des dernières courses, sur cette machine seulement : on peut rejouer celle qui a mal fini (--replay)."""
    if options is None:
        return
    old = path.read_text().splitlines() if path.exists() else []
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join([*old[-199:], json.dumps(dict(date=time.strftime("%Y-%m-%d %H:%M:%S"), fin=reason, options=options), ensure_ascii=False)]) + "\n")


def to_file(args):
    import torch
    torch.set_num_threads(1)
    from .engine import Engine
    data, frames = None, []
    options = dict(mode=args.mode, kind=args.kind, traffic=args.traffic, crowd=args.crowd, maneuver=args.maneuver, surprises=args.surprises,
                   weather=args.weather, hour=args.hour, model=args.model, seed=args.seed, region=args.region, silenced=args.silence.split(",") if args.silence else [])
    if args.replay:
        past = json.loads(COURSES.read_text().splitlines()[-args.replay])
        options = past["options"]
        print("rejoue la course du", past["date"], ":", past["fin"])
    for msg in Engine(verbose=True).run(options):
        if msg["type"] == "start":
            data = msg["data"]
            frames = data["frames"]
        elif msg["type"] == "frames":
            frames.extend(msg["frames"])
        else:
            data.update(reason=msg["reason"], **{"return": msg["return"]})
    with open(args.out, "w") as f:
        f.write(_dumps(data))
    print(f"{args.out} : scénario n° {data['options']['seed']}, {len(frames)} images, fin = {data['reason']}")


def main():
    from ..sim.parking_env import TYPES
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--connect", type=int, default=0, help="port local du visualiseur")
    ap.add_argument("--out", default="", help="écrire un épisode JSON au lieu de servir le visualiseur")
    ap.add_argument("--replay", type=int, default=0, help="rejouer une course du launcher : 1 la dernière, 2 l'avant-dernière... (sans les imprévus provoqués à la main)")
    ap.add_argument("--mode", choices=["route", "parking", "enchaine", "taxi"], default="route")
    ap.add_argument("--kind", choices=["city", "countryside", "highway"], default="city")
    ap.add_argument("--traffic", type=int, choices=[0, 1, 2], default=1)
    ap.add_argument("--crowd", type=int, choices=[0, 1, 2], default=1)
    ap.add_argument("--maneuver", choices=TYPES, default="creneau")
    ap.add_argument("--surprises", type=int, choices=[0, 1, 2], default=1)
    ap.add_argument("--weather", choices=["clear", "rain", "fog"], default="clear")
    ap.add_argument("--hour", type=float, default=15.0, help="heure (la nuit assombrit les images du modèle caméra)")
    ap.add_argument("--model", choices=["new", "old", "eyes", "prio"], default="new")
    ap.add_argument("--silence", default="", help="zones du réseau à éteindre : regles,obstacles,volant,hasard")
    ap.add_argument("--seed", type=int)
    ap.add_argument("--region", type=int, default=1, help="taxi : numéro de la région")
    args = ap.parse_args()
    if args.connect:
        serve(args.connect)
    elif args.out:
        to_file(args)
    else:
        ap.error("donner --connect ou --out")


if __name__ == "__main__":
    sys.exit(main())
