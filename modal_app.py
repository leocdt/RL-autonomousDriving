"""Entraîner sur Modal (CPU uniquement : le GPU n'apporte rien avec des observations vectorielles).

Première fois :
    .venv/bin/pip install modal
    .venv/bin/modal setup                      # connexion au compte (interactif)

Lancer un entraînement (--detach : continue même si tu fermes le terminal) :
    .venv/bin/modal run --detach modal_app.py --args "--run-name m1 --total-steps 100000000 --threads 8"

Récupérer les résultats :
    .venv/bin/modal volume get autodrive-data runs/m1 runs/

Coût indicatif : 8 cœurs + 16 Go ≈ 0,5 $/h (tarifs modal.com/pricing, déc. 2026).
"""
import shlex

import modal

app = modal.App("autodrive")

image = (
    modal.Image.debian_slim(python_version="3.12")
    .pip_install("numpy>=2.0", "scipy>=1.13", "matplotlib>=3.9", "pillow>=10")
    .pip_install("torch", index_url="https://download.pytorch.org/whl/cpu")
    .env({"AUTODRIVE_CACHE": "/data/cache/maps"})
    .add_local_python_source("autodrive")
)
volume = modal.Volume.from_name("autodrive-data", create_if_missing=True)


@app.function(image=image, cpu=8, memory=16384, timeout=24 * 3600, volumes={"/data": volume})
def train_remote(argv: list[str]):
    import threading

    from autodrive.train import main

    # sauvegarde régulière du volume pendant l'entraînement (checkpoints récupérables à tout moment)
    stop = threading.Event()

    def periodic_commit():
        while not stop.wait(600):
            volume.commit()

    t = threading.Thread(target=periodic_commit, daemon=True)
    t.start()
    try:
        main(argv + ["--runs-dir", "/data/runs"])
    finally:
        stop.set()
        volume.commit()


@app.local_entrypoint()
def run(args: str = ""):
    train_remote.remote(shlex.split(args))
