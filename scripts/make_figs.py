"""Figures de la documentation (préfixe fig_), à partir des runs/*/log.csv et de chiffres du journal."""
import csv
import os
import sys
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
from matplotlib.patches import FancyBboxPatch

ROOT = Path(__file__).resolve().parents[1]
RUNS = ROOT / "runs"
OUT = ROOT / "docs" / "images"

# palette catégorielle de référence (ordre fixe)
C = ["#257de0", "#f47230", "#00b894", "#f2a600", "#ee7fac", "#008a17", "#6a4ce2", "#ec4647"]
TXT, TXT2, GRID = "#191919", "#666666", "#e6e6e6"

plt.rcParams.update({
    "font.size": 10, "axes.edgecolor": "#999999", "axes.labelcolor": TXT, "xtick.color": TXT2,
    "ytick.color": TXT2, "axes.grid": True, "grid.color": GRID, "grid.linewidth": 0.8,
    "axes.spines.top": False, "axes.spines.right": False, "legend.frameon": False,
    "lines.linewidth": 2.0, "figure.dpi": 110, "savefig.dpi": 150, "savefig.bbox": "tight",
})


def load(name):
    p = RUNS / name / "log.csv"
    if not p.exists():
        print(f"[absent] {p}", file=sys.stderr)
        return None
    rows = list(csv.DictReader(open(p)))
    out = {}
    for k in rows[0]:
        vals = []
        for r in rows:
            v = r.get(k, "")
            try:
                vals.append(float(v))
            except (TypeError, ValueError):
                vals.append(np.nan)
        out[k] = np.array(vals)
    return out


def smooth(y, k=5):
    y = np.asarray(y, float)
    out = np.full_like(y, np.nan)
    for i in range(len(y)):
        w = y[max(0, i - k + 1):i + 1]
        w = w[~np.isnan(w)]
        out[i] = w.mean() if len(w) else np.nan
    return out


made = []

# ------------------------------------------------------------------ (a) suivi de voie
lv1, lv2 = load("lane_v1"), load("lane_v2")
if lv1 is not None or lv2 is not None:
    fig, axes = plt.subplots(1, 2, figsize=(10, 3.6))
    for d, name, col in ((lv1, "lane_v1 (pénalités faibles)", C[0]), (lv2, "lane_v2 (pénalités renforcées)", C[1])):
        if d is None:
            continue
        x = d["step"] / 1e6
        axes[0].plot(x, 100 * smooth(d["r_goal"]), color=col, label=name)
        axes[1].plot(x, smooth(d["return"]), color=col, label=name)
    axes[0].set_ylabel("Arrivées à destination (%)")
    axes[0].set_ylim(-3, 103)
    axes[1].set_ylabel("Retour moyen par épisode")
    for ax in axes:
        ax.set_xlabel("Pas de simulation (millions, 1 pas = 0,1 s)")
    axes[0].legend(loc="lower right")
    axes[0].set_title("Taux d'arrivée (entraînement)", fontsize=10, color=TXT)
    axes[1].set_title("Retour (échelles différentes entre les deux runs)", fontsize=10, color=TXT)
    fig.tight_layout()
    fig.savefig(OUT / "fig_lane_courbes.png")
    plt.close(fig)
    made.append("fig_lane_courbes.png")

# ------------------------------------------------------------------ (b) tentatives sur les feux
# (nom, libellé, durée d'une décision en s, palier à partir duquel les feux sont actifs)
attempts = [
    ("urban_v1", "urban_v1 : tout dès le départ, γ = 0,99", 0.1, None),
    ("urban_v2_g995", "urban_v2_g995 : idem, γ = 0,995", 0.1, None),
    ("rl_speed_safe", "rl_speed_safe : vitesse visée + vitesse sûre", 0.1, 1),
    ("rl_evstart", "rl_evstart : + zone d'arrêt, départs devant les feux", 0.1, 1),
    ("rl_rule", "rl_rule : répétition ×4, bonus de règle, après routes vides", 0.4, 1),
    ("rl_l1_s1", "rl_l1_s1 : feux dès le début (graine 1)", 0.4, 1),
    ("rl_l1_s2", "rl_l1_s2 : feux dès le début (graine 2)", 0.4, 1),
    ("rl_l1_beta", "rl_l1_beta : feux dès le début (loi Beta)", 0.4, 1),
]
fig, ax = plt.subplots(figsize=(10, 4.8))
used = 0
for i, (name, label, dec, stage_on) in enumerate(attempts):
    d = load(name)
    if d is None or "r_red_light" not in d:
        continue
    step = d["step"]
    if stage_on is not None and "stage" in d:
        on = d["stage"] >= stage_on
        if not on.any():
            continue
        start = step[np.argmax(on)]
        mask = on
    else:
        start, mask = 0.0, np.ones_like(step, bool)
    x = (step[mask] - start) / 1e6
    y = 100 * smooth(d["r_red_light"][mask])
    ls = "-" if dec == 0.4 else (0, (4, 2))
    ax.plot(x, y, color=C[i], ls=ls, label=f"{label}  [{dec:.1f} s]".replace(".", ","))
    used += 1
ax.set_xlabel("Décisions depuis l'apparition des feux (millions, cumulées sur les 256 environnements)")
ax.set_ylabel("Épisodes terminés par un feu grillé (%)")
ax.set_ylim(-2, 80)
ax.set_xlim(left=0)
ax.legend(loc="upper right", fontsize=8, ncol=1)
ax.set_title("Taux de feux grillés pendant l'entraînement : trait plein = décision toutes les 0,4 s, "
             "tirets = toutes les 0,1 s", fontsize=10, color=TXT)
fig.tight_layout()
fig.savefig(OUT / "fig_feux_tentatives.png")
plt.close(fig)
made.append("fig_feux_tentatives.png")

# même figure, zoom sur les 2 premiers millions de décisions
fig, ax = plt.subplots(figsize=(10, 4.2))
for i, (name, label, dec, stage_on) in enumerate(attempts):
    d = load(name)
    if d is None or "r_red_light" not in d:
        continue
    step = d["step"]
    if stage_on is not None and "stage" in d:
        on = d["stage"] >= stage_on
        if not on.any():
            continue
        start, mask = step[np.argmax(on)], on
    else:
        start, mask = 0.0, np.ones_like(step, bool)
    x = (step[mask] - start) / 1e6
    y = 100 * smooth(d["r_red_light"][mask])
    keep = x <= 2.0
    ls = "-" if dec == 0.4 else (0, (4, 2))
    ax.plot(x[keep], y[keep], color=C[i], ls=ls, label=name)
ax.set_xlabel("Décisions depuis l'apparition des feux (millions, cumulées sur les 256 environnements)")
ax.set_ylabel("Épisodes terminés par un feu grillé (%)")
ax.set_ylim(-2, 80)
ax.set_xlim(0, 2.0)
ax.legend(loc="upper left", fontsize=8, ncol=4)
ax.set_title("Zoom sur les 2 premiers millions de décisions", fontsize=10, color=TXT)
fig.tight_layout()
fig.savefig(OUT / "fig_feux_zoom.png")
plt.close(fig)
made.append("fig_feux_zoom.png")

# ------------------------------------------------------------------ (c) stationnement
p2, p1 = load("park_v2"), load("park_v1")
if p2 is not None:
    fig, (ax1, ax2) = plt.subplots(2, 1, figsize=(10, 5.4), sharex=True,
                                   gridspec_kw={"height_ratios": [2.2, 1]})
    x = p2["step"] / 1e6
    ax1.plot(x, 100 * smooth(p2["r_parked"]), color=C[0], label="park_v2 : places réussies")
    ax1.plot(x, 100 * smooth(p2["r_collision"]), color=C[1], label="park_v2 : collisions")
    if p1 is not None:
        ax1.plot(p1["step"] / 1e6, 100 * smooth(p1["r_parked"]), color="#9c9c9c", ls=(0, (4, 2)),
                 label="park_v1 : places réussies (première version, sans départs proches)")
    ax1.set_ylabel("Épisodes (%)")
    ax1.set_ylim(-3, 103)
    ax1.legend(loc="center right", fontsize=8)
    ax1.set_title("Stationnement : réussite à l'entraînement (difficulté courante, départs proches inclus)",
                  fontsize=10, color=TXT)
    ax2.step(x, np.minimum(1.0, 0.1 * p2["stage"]), where="post", color=C[0], label="park_v2")
    if p1 is not None:
        ax2.step(p1["step"] / 1e6, np.minimum(1.0, 0.1 * p1["stage"]), where="post", color="#9c9c9c",
                 ls=(0, (4, 2)), label="park_v1")
    ax2.set_ylabel("Difficulté")
    ax2.set_ylim(-0.05, 1.08)
    ax2.set_xlabel("Pas de simulation (millions, 1 pas = 0,1 s)")
    ax2.legend(loc="center right", fontsize=8)
    fig.tight_layout()
    fig.savefig(OUT / "fig_parking_courbes.png")
    plt.close(fig)
    made.append("fig_parking_courbes.png")

# ------------------------------------------------------------------ (d) paysage de récompense (chiffres du journal)
groups = ["Palier feux, itinéraire complet\npénalité de vitesse en zone",
          "Palier feux, itinéraire complet\nbonus de décélération",
          "Palier feux, épisodes courts\n+ bonus de règle respectée"]
vals = {"S'arrête au rouge": [20.3, 21.5, 12.4],
        "Ralentit (vitesse visée 30 %)": [9.7, 12.0, 6.7],
        "Ignore le rouge": [8.2, 10.1, 5.5]}
fig, ax = plt.subplots(figsize=(9, 3.9))
w = 0.26
xg = np.arange(len(groups))
for j, (lab, v) in enumerate(vals.items()):
    xs = xg + (j - 1) * (w + 0.02)
    bars = ax.bar(xs, v, width=w, color=C[j], label=lab, edgecolor="white", linewidth=1.5)
    for b, val in zip(bars, v):
        ax.text(b.get_x() + b.get_width() / 2, val + 0.3, f"{val:.1f}".replace(".", ","), ha="center",
                va="bottom", fontsize=8, color=TXT)
ax.set_xticks(xg)
ax.set_xticklabels(groups, fontsize=8.5)
ax.set_ylabel("Retour moyen par épisode")
ax.set_ylim(0, 25)
ax.grid(axis="x", visible=False)
ax.legend(loc="upper right", fontsize=8)
ax.set_title("Conducteurs scriptés (même volant) : « foncer » et « ralentir » rapportent presque autant, "
             "l'arrêt complet nettement plus", fontsize=9.5, color=TXT)
fig.tight_layout()
fig.savefig(OUT / "fig_paysage_recompense.png")
plt.close(fig)
made.append("fig_paysage_recompense.png")

# ------------------------------------------------------------------ (e) schéma d'architecture
fig, ax = plt.subplots(figsize=(12, 5.4))
ax.set_xlim(0, 12)
ax.set_ylim(0, 5.4)
ax.axis("off")


def box(x, y, w, h, title, lines, fc):
    ax.add_patch(FancyBboxPatch((x, y), w, h, boxstyle="round,pad=0.02,rounding_size=0.08",
                                fc=fc, ec="#8a8a8a", lw=1.0))
    ax.text(x + w / 2, y + h - 0.2, title, ha="center", va="top", fontsize=9.5, weight="bold", color=TXT)
    ax.text(x + w / 2, y + h - 0.55, "\n".join(lines), ha="center", va="top", fontsize=8, color=TXT,
            linespacing=1.4)


def arrow(x0, y0, x1, y1):
    ax.annotate("", xy=(x1, y1), xytext=(x0, y0),
                arrowprops=dict(arrowstyle="-|>", color="#555555", lw=1.3, shrinkA=2, shrinkB=2))


def note(x, y, t, ha="center"):
    ax.text(x, y, t, ha=ha, va="center", fontsize=7.5, color=TXT2, linespacing=1.2)


box(0.1, 2.8, 2.9, 2.5, "Génération procédurale", [
    "graphe routier (ville / campagne)", "voies + raccords de Bézier", "itinéraires (Dijkstra)",
    "feux, stops, passages piétons", "chaussée rasterisée, SDF"], "#e8f1fc")
box(0.1, 0.2, 2.9, 2.0, "Banque de cartes", [
    "96 cartes d'entraînement", "24 cartes de test", "(graines disjointes)", "tableaux « à plat », cache disque"],
    "#e8f1fc")
box(4.0, 1.1, 3.4, 4.2, "Simulation vectorisée (numpy)", [
    "256 voitures en parallèle, sans rendu", "bicyclette cinématique (pas de 0,1 s)",
    "lidar 32 rayons (sphere tracing)", "piétons scriptés, trafic IDM", "feux, stops, priorité aux piétons",
    "observation : 102 valeurs", "récompense, fins d'épisode", "",
    "13 500 à 19 000 pas/s", "en entraînement complet"], "#fdeee5")
box(8.4, 3.0, 3.5, 2.3, "PPO (PyTorch, CPU)", [
    "acteur et critique : MLP 2 × 256", "GAE, normalisation des récompenses",
    "bootstrap des épisodes tronqués", "curriculum par paliers"], "#e3f6f1")
box(8.4, 0.2, 3.5, 2.1, "Visualisation 3D (Godot 4)", [
    "rejoue un épisode exporté (JSON)", "décor, voitures, piétons, feux", "générés par code, sans logique"],
    "#fdf3dc")
arrow(1.55, 2.8, 1.55, 2.2)
arrow(3.0, 1.2, 4.0, 1.9)
note(3.5, 2.25, "carte +\nitinéraire\nà chaque\nreset")
arrow(7.4, 4.5, 8.4, 4.5)
note(7.9, 4.85, "obs. et\nrécompenses")
arrow(8.4, 3.6, 7.4, 3.6)
note(7.9, 3.25, "actions\n(256 × 2)")
arrow(7.4, 1.5, 8.4, 1.25)
note(7.9, 1.85, "export\nJSON")
arrow(10.15, 3.0, 10.15, 2.3)
note(10.25, 2.65, "politique entraînée", ha="left")
fig.savefig(OUT / "fig_architecture.png")
plt.close(fig)
made.append("fig_architecture.png")

# ------------------------------------------------------------------ (f) courbes d'entraînement par graine
# graines (couleurs) et une référence (gris) ; trait vertical = passage au dernier palier (stage == 9)
def outcome_curves(runs, gray, panels, title, outname, note_x=5.6, mark=None):
    """runs : [(nom du run, libellé, couleur)] ; gray : nom du run de référence tracé en gris, sous les autres ;
    panels : [(liste de colonnes additionnées, libellé de l'axe, limites)] ;
    mark : (abscisse en millions de décisions, texte) d'un trait vertical gris (ex. point de contrôle intermédiaire)."""
    loaded = [(load(n), n, lab, col) for n, lab, col in runs]
    loaded = [t for t in loaded if t[0] is not None]
    if not loaded:
        return
    fig, axes = plt.subplots(2, 2, figsize=(11, 6.6), sharex=True)
    xmax = max(d["step"][-1] for d, *_ in loaded) / 1e6
    for ax, (keys, ylabel, ylim) in zip(axes.flat, panels):
        for d, name, lab, col in sorted(loaded, key=lambda t: t[1] != gray):
            cols = [d[k] for k in keys if k in d]   # colonne absente (ex. r_yellow_light avant v10) : ignorée
            if not cols:
                continue
            x = d["step"] / 1e6
            is_gray = name == gray
            ax.plot(x, 100 * smooth(np.sum(cols, axis=0), 10), color=col, lw=1.6 if is_gray else 1.8,
                    zorder=1 if is_gray else 2, label=lab)
            if "stage" in d and (d["stage"] >= 9).any():
                x9 = x[np.argmax(d["stage"] >= 9)]
                ax.axvline(x9, color=col, lw=1.0, ls=(0, (3, 2)), zorder=0)
        if mark is not None:
            ax.axvline(mark[0], color=TXT2, lw=0.9, ls=":", zorder=0)
        ax.set_ylabel(ylabel)
        ax.set_ylim(*ylim)
        ax.set_xlim(0, xmax * 1.01)
    if mark is not None:
        lo, hi = panels[0][2]
        axes[0, 0].text(mark[0] + 0.4, lo + 0.06 * (hi - lo), mark[1], fontsize=8, color=TXT2, va="bottom")
    fig.supxlabel("Décisions (millions, cumulées sur les 256 environnements ; 1 décision = 0,4 s)",
                  fontsize=10, color=TXT)
    axes[0, 0].text(note_x, 8, "tirets : passage au dernier palier\n(tout, sans départ particulier)", fontsize=8,
                    color=TXT2, va="bottom")
    h, lab = axes[0, 0].get_legend_handles_labels()
    order = sorted(range(len(lab)), key=lambda i: [r[1] for r in runs].index(lab[i]))
    fig.suptitle(title, fontsize=10.5, color=TXT, y=0.995)
    fig.legend([h[i] for i in order], [lab[i] for i in order], loc="upper center", ncol=len(runs), fontsize=9,
               bbox_to_anchor=(0.5, 0.965))
    fig.tight_layout(rect=(0, 0, 1, 0.93))
    fig.savefig(OUT / outname)
    plt.close(fig)
    made.append(outname)


# v8 : trois graines et v5 graine 1 (règle permissive de l'orange)
outcome_curves(
    [("rl_v8_s1", "v8, graine 1", C[0]), ("rl_v8_s2", "v8, graine 2", C[1]),
     ("rl_v8_s3", "v8, graine 3", C[2]), ("rl_v5_beta", "v5, graine 1 (référence)", "#9c9c9c")],
    "rl_v5_beta",
    [(["r_goal"], "Arrivées à destination (%)", (0, 103)),
     (["r_red_light"], "Feux grillés (%)", (0, 45)),
     (["r_ped_yield"], "Refus de priorité à un piéton (%)", (0, 40)),
     (["r_car_hit"], "Accrochages (%)", (0, 25))],
    "Version v8 : issues des épisodes pendant l'entraînement (moyenne glissante sur 10 itérations)",
    "fig_v8_courbes.png")

# v10 (version définitive) : trois graines, avec v8 graine 1 en gris ; v10 s'entraîne avec la règle de l'orange
# (franchir à l'orange alors que l'arrêt était possible = infraction r_yellow_light), d'où la somme rouge + orange
outcome_curves(
    [("rl_v10_s1", "v10, graine 1", C[0]), ("rl_v10_s2", "v10, graine 2", C[1]),
     ("rl_v10_s3", "v10, graine 3", C[2]), ("rl_v8_s1", "v8, graine 1 (orange permissif)", "#9c9c9c")],
    "rl_v8_s1",
    [(["r_goal"], "Arrivées à destination (%)", (0, 103)),
     (["r_red_light", "r_yellow_light"], "Feux grillés : rouge + orange (%)", (0, 50)),
     (["r_ped_yield"], "Refus de priorité à un piéton (%)", (0, 40)),
     (["r_car_hit"], "Accrochages (%)", (0, 40))],
    "Version définitive v10 : issues des épisodes pendant l'entraînement (moyenne glissante sur 10 itérations)",
    "fig_v10_courbes.png", note_x=6.0, mark=(23.76, "point intermédiaire\n(23,8 M)"))


# ------------------------------------------------------------------ (g) robustesse hors distribution
# scripts/stress_eval.py : scénario « tout », 300 épisodes, graine d'évaluation 321, cartes de test.
# Bruit ×k : écarts-types k × (lidar 0,5 m ; distances ligne/passage/véhicule 1 m ; piétons 0,5 m).
def stress(path):
    import json
    p = RUNS / path
    if not p.exists():
        print(f"[absent] {p}", file=sys.stderr)
        return None
    return json.load(open(p))


s_v10_24 = stress("rl_v10_s1/final_24M_stress_x4.json")       # nominal, trafic dense, bruit ×4
s_v12_1, s_v12_4 = stress("rl_v12_noise/final_24M_stress_x1.json"), stress("rl_v12_noise/final_24M_stress_x4.json")
s_v10_40_1, s_v10_40_4 = stress("rl_v10_s1/final_40M_stress_x1.json"), stress("rl_v10_s1/final_40M_stress_x4.json")
# trafic : fichiers séparés (les « trafic_dense » des fichiers *_x1 / *_x4 étaient plafonnés à 3 véhicules)
t_v10_24, t_v12, t_v10_40 = (stress(f"{m}_stress_trafic.json") for m in
                             ("rl_v10_s1/final_24M", "rl_v12_noise/final_24M", "rl_v10_s1/final_40M"))
if all(s is not None for s in (s_v10_24, s_v12_1, s_v12_4, s_v10_40_1, s_v10_40_4, t_v10_24, t_v12, t_v10_40)):
    def sr(d, k):
        return 100 * d[k]["success_rate"]
    conds = ["Nominal", "Trafic très dense\n(8 véhicules au plus)", "Perception bruitée ×1", "Perception bruitée ×4"]
    series = [
        ("v10 graine 1, 23,8 M (sans bruit à l'entraînement)", C[0],
         [sr(s_v10_24, "nominal"), sr(t_v10_24, "trafic_tres_dense"), None, sr(s_v10_24, "perception_bruitee")]),
        ("v12, 23,8 M (bruit ×1 à l'entraînement)", C[1],
         [sr(s_v12_1, "nominal"), sr(t_v12, "trafic_tres_dense"), sr(s_v12_1, "perception_bruitee"),
          sr(s_v12_4, "perception_bruitee")]),
        ("v10 graine 1, 40 M (modèle final)", C[2],
         [sr(s_v10_40_1, "nominal"), sr(t_v10_40, "trafic_tres_dense"), sr(s_v10_40_1, "perception_bruitee"),
          sr(s_v10_40_4, "perception_bruitee")]),
    ]
    fig, ax = plt.subplots(figsize=(10, 4.6))
    w, gap = 0.26, 0.02
    xs = np.arange(len(conds))
    for i, (lab, col, vals) in enumerate(series):
        off = (i - 1) * (w + gap)
        for x, v in zip(xs, vals):
            if v is None:
                ax.text(x + off, 3, "non\nmesuré", ha="center", va="bottom", fontsize=7.5, color=TXT2)
                continue
            ax.bar(x + off, v, width=w, color=col, edgecolor="white", linewidth=1.0, zorder=2,
                   label=lab if x == xs[0] else None)
            ax.text(x + off, v + 1.2, f"{v:.1f}".replace(".", ","), ha="center", va="bottom", fontsize=8, color=TXT)
    ax.set_xticks(xs)
    ax.set_xticklabels(conds)
    ax.set_ylim(0, 108)
    ax.set_yticks(range(0, 101, 20))
    ax.set_ylabel("Réussite, scénario « tout » (%)")
    ax.grid(axis="x", visible=False)
    ax.set_title("Robustesse hors distribution : 300 épisodes par condition, cartes de test, graine d'évaluation 321",
                 fontsize=10.5, color=TXT, pad=28)
    ax.legend(loc="lower center", bbox_to_anchor=(0.5, 1.0), ncol=3, fontsize=8.5)
    fig.tight_layout()
    fig.savefig(OUT / "fig_robustesse.png")
    plt.close(fig)
    made.append("fig_robustesse.png")

print("\n".join(made))
