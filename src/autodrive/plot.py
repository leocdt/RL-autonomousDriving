"""Courbes d'apprentissage d'un ou plusieurs entraînements.

    python -m autodrive.plot runs/lane_v1                    # -> runs/lane_v1/courbes.png
    python -m autodrive.plot runs/a runs/b -o comparaison.png
"""
from __future__ import annotations

import argparse
import csv
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
import numpy as np  # noqa: E402


def load(run: Path) -> dict[str, np.ndarray]:
    with open(run / "log.csv") as f:
        rows = list(csv.DictReader(f))
    return {k: np.array([float(r[k]) if r[k] not in ("", "nan") else np.nan for r in rows]) for k in rows[0]}


def smooth(y: np.ndarray, k: int = 5) -> np.ndarray:
    out = np.copy(y)
    for i in range(len(y)):
        w = y[max(0, i - k + 1):i + 1]
        w = w[~np.isnan(w)]
        out[i] = w.mean() if len(w) else np.nan
    return out


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("runs", nargs="+")
    ap.add_argument("-o", "--out", default="")
    args = ap.parse_args(argv)
    panels = [("return", "Retour moyen par épisode"), ("r_goal", "Taux d'arrivée à destination"),
              ("progress", "Progression moyenne (fraction d'itinéraire)"), ("speed_kmh", "Vitesse moyenne (km/h)"),
              ("r_offroad", "Taux de sortie de route"), ("r_stuck", "Taux de blocage")]
    fig, axes = plt.subplots(2, 3, figsize=(15, 8))
    for run in args.runs:
        d = load(Path(run))
        x = d["step"] / 1e6
        for ax, (k, title) in zip(axes.flat, panels):
            ax.plot(x, smooth(d[k]), label=Path(run).name)
            ax.set_title(title)
            ax.set_xlabel("millions de pas")
            ax.grid(alpha=0.3)
    axes.flat[0].legend()
    fig.tight_layout()
    out = args.out or str(Path(args.runs[0]) / "courbes.png")
    fig.savefig(out, dpi=100)
    print(out)


if __name__ == "__main__":
    main()
