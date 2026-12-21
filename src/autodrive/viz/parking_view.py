"""Rendu vue de dessus du stationnement (images et GIF)."""
from __future__ import annotations

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
import numpy as np  # noqa: E402
from matplotlib.animation import FuncAnimation, PillowWriter  # noqa: E402

from ..sim.parking_env import CAR_L, CAR_W, TYPES, _box_corners  # noqa: E402


def draw_scene(ax, snap, title=""):
    ax.clear()
    ax.set_facecolor("#5b5d63")
    for c in snap["obstacles"]:
        big = np.ptp(c[:, 0]) > 10 or np.ptp(c[:, 1]) > 10
        ax.add_patch(plt.Polygon(c, color="#b9b4a9" if big else "#2f6fb0", ec="k", lw=0.5))
    ax.add_patch(plt.Polygon(snap["spot"], fill=False, ec="#facc15", lw=2, ls="--"))
    gx, gy, gyaw = snap["goal"]
    ax.arrow(gx, gy, 1.5 * np.cos(gyaw), 1.5 * np.sin(gyaw), color="#facc15", width=0.08)
    ego = _box_corners(np.array(snap["x"]), np.array(snap["y"]), np.array(snap["yaw"]), CAR_L, CAR_W)
    ax.add_patch(plt.Polygon(ego, color="#e11d48", ec="k", lw=0.8))
    ax.plot([snap["x"]], [snap["y"]], "w.", ms=3)
    ax.set_xlim(gx - 13, gx + 13)
    ax.set_ylim(gy - 9, gy + 11)
    ax.set_aspect("equal")
    ax.set_xticks([])
    ax.set_yticks([])
    ax.set_title(title or TYPES[snap["kind"]], fontsize=9)


def record(env, policy, out, env_i=0, max_steps=700, frame_every=2, fps=15, title=""):
    obs = env.reset()
    snaps, reason = [], None
    for _ in range(max_steps):
        snaps.append(env.snapshot(env_i))
        obs, r, term, trunc, info = env.step(policy(obs))
        if "done_idx" in info and env_i in info["done_idx"]:
            reason = env.reasons[int(info["ep_reason"][list(info["done_idx"]).index(env_i)])]
            break
    fig, ax = plt.subplots(figsize=(5, 4))
    frames = list(range(0, len(snaps), frame_every))

    def update(fi):
        s = snaps[fi]
        end = f" — {reason}" if fi == frames[-1] and reason else ""
        draw_scene(ax, s, f"{title} {TYPES[s['kind']]}  t={s['t'] * env.cfg.dt:4.1f}s  v={s['v']:+.1f} m/s{end}")

    FuncAnimation(fig, update, frames=frames).save(out, writer=PillowWriter(fps=fps), dpi=80)
    plt.close(fig)
    return reason, len(snaps)
