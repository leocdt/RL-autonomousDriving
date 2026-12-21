"""Rendu vue de dessus avec matplotlib : galerie de cartes et GIF d'épisodes."""
from __future__ import annotations

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
import numpy as np  # noqa: E402
from matplotlib.animation import FuncAnimation, PillowWriter  # noqa: E402
from matplotlib.collections import LineCollection  # noqa: E402
from matplotlib.colors import ListedColormap  # noqa: E402

from ..world.routes import RX, RY  # noqa: E402

BG = {"city": "#c9c4b8", "countryside": "#9cc28a"}
ROAD = "#55575c"


def draw_map(ax, pool, m: int, junction_marks: bool = False):
    net = pool.nets[m]
    sdf = pool.sdf(m)
    x0, y0, res = float(pool.map_x0[m]), float(pool.map_y0[m]), pool.res
    h, w = sdf.shape
    cmap = ListedColormap([BG[net.kind], ROAD])
    ax.imshow((sdf > 0).astype(np.uint8), cmap=cmap, origin="lower", interpolation="nearest",
              extent=(x0, x0 + w * res, y0, y0 + h * res), vmin=0, vmax=1, zorder=0)
    # marquage central discontinu, hors carrefours
    for r in net.roads:
        s = np.r_[0, np.cumsum(np.linalg.norm(np.diff(r.pts, axis=0), axis=1))]
        keep = (s > net.junction_radius[r.a]) & (s < s[-1] - net.junction_radius[r.b])
        if keep.sum() > 1:
            ax.plot(r.pts[keep, 0], r.pts[keep, 1], color="white", lw=0.6, ls=(0, (4, 6)), zorder=1)
    # passages piétons (bandes blanches parallèles à la route)
    from matplotlib.collections import PolyCollection
    from ..world.roadnet import ROAD_HALF_WIDTH
    stripes = []
    for cw in pool.rules[m].crosswalks:
        c, s_ = np.cos(cw.heading), np.sin(cw.heading)
        for u in np.arange(-ROAD_HALF_WIDTH + 0.5, ROAD_HALF_WIDTH, 1.0):
            loc = np.array([[-1.5, u - 0.25], [1.5, u - 0.25], [1.5, u + 0.25], [-1.5, u + 0.25]])
            stripes.append(np.c_[cw.x + loc[:, 0] * c - loc[:, 1] * s_, cw.y + loc[:, 0] * s_ + loc[:, 1] * c])
    if stripes:
        ax.add_collection(PolyCollection(stripes, facecolors="white", edgecolors="none", alpha=0.85, zorder=1))
    if junction_marks:
        ax.scatter(net.nodes[:, 0], net.nodes[:, 1], s=6, c="k", zorder=2)
    ax.set_aspect("equal")
    ax.set_xticks([])
    ax.set_yticks([])


def gallery(pool, maps: list[int], out: str, routes_per_map: int = 3):
    cols = min(len(maps), 3)
    rows = int(np.ceil(len(maps) / cols))
    fig, axes = plt.subplots(rows, cols, figsize=(5 * cols, 5 * rows), squeeze=False)
    colors = plt.cm.tab10.colors
    for ax, m in zip(axes.flat, maps):
        draw_map(ax, pool, m)
        ks = np.nonzero(pool.route_map == m)[0][:routes_per_map]
        for c, k in enumerate(ks):
            r = pool.route(k)
            ax.plot(r[:, RX], r[:, RY], color=colors[c], lw=1.6, zorder=3)
            ax.plot(r[0, RX], r[0, RY], "o", color=colors[c], ms=5, zorder=4)
            ax.plot(r[-1, RX], r[-1, RY], "*", color=colors[c], ms=10, zorder=4)
        net = pool.nets[m]
        ax.set_title(f"{net.kind} — graine {pool.seeds[m]} — {len(net.nodes)} carrefours")
    for ax in axes.flat[len(maps):]:
        ax.axis("off")
    fig.tight_layout()
    fig.savefig(out, dpi=110)
    plt.close(fig)


def _car_polygon(x, y, yaw, L=4.6, W=1.85):
    c, s = np.cos(yaw), np.sin(yaw)
    pts = np.array([[L / 2, W / 2], [L / 2, -W / 2], [-L / 2, -W / 2], [-L / 2, W / 2]])
    return np.c_[x + pts[:, 0] * c - pts[:, 1] * s, y + pts[:, 0] * s + pts[:, 1] * c]


def record_episode(env, policy, out: str, env_i: int = 0, max_steps: int = 3000, frame_every: int = 3,
                   fps: int = 10, view: float = 70.0, title: str = ""):
    """Joue un épisode de l'env `env_i` avec `policy` et l'enregistre en GIF (caméra qui suit la voiture)."""
    obs = env.reset()
    snaps, rewards, reason = [], [], None
    from ..sim.drive_env import REASONS
    for _ in range(max_steps):
        snaps.append(env.snapshot(env_i))
        obs, r, term, trunc, info = env.step(policy(obs))
        rewards.append(float(r[env_i]))
        if "done_idx" in info and env_i in info["done_idx"]:
            reason = REASONS[int(info["ep_reason"][list(info["done_idx"]).index(env_i)])]
            break
    k = snaps[0]["route_k"]
    m = int(env.pool.route_map[k])
    route = env.pool.route(k)

    fig, ax = plt.subplots(figsize=(5.5, 5.5))
    draw_map(ax, env.pool, m)
    ax.plot(route[:, RX], route[:, RY], color="#3b82f6", lw=1.2, alpha=0.7, zorder=2)
    ax.plot(route[-1, RX], route[-1, RY], "*", color="#f59e0b", ms=14, zorder=3)
    car = plt.Polygon(_car_polygon(0, 0, 0), color="#e11d48", zorder=5)
    ax.add_patch(car)
    from matplotlib.collections import PolyCollection
    stops = snaps[0]["stops"]
    seg = []
    for st in stops:   # ligne d'arrêt en travers de la voie
        x, y, h = st[3], st[4], st[5]
        nx, ny = -np.sin(h), np.cos(h)
        seg.append([(x - 1.75 * nx, y - 1.75 * ny), (x + 1.75 * nx, y + 1.75 * ny)])
    stop_lines = LineCollection(seg, linewidths=3, zorder=4)
    ax.add_collection(stop_lines)
    light_col = {0: "#22c55e", 1: "#f59e0b", 2: "#ef4444", -1: "#ffffff"}
    others = PolyCollection([], facecolors="#2563eb", edgecolors="k", linewidths=0.4, zorder=5)
    ax.add_collection(others)
    peds_sc = ax.scatter([], [], s=18, zorder=6, edgecolors="k", linewidths=0.4)
    rays = LineCollection([], colors="#fde047", linewidths=0.5, alpha=0.6, zorder=4)
    ax.add_collection(rays)
    txt = ax.text(0.02, 0.98, "", transform=ax.transAxes, va="top", fontsize=8, family="monospace",
                  bbox=dict(facecolor="white", alpha=0.8, lw=0))
    if title:
        ax.set_title(title, fontsize=9)
    frames = list(range(0, len(snaps), frame_every))
    cum = np.cumsum(rewards)

    def update(fi):
        s = snaps[fi]
        car.set_xy(_car_polygon(s["x"], s["y"], s["yaw"]))
        ang = s["yaw"] + env.ray_angles
        ends = np.c_[s["x"] + s["lidar"] * np.cos(ang), s["y"] + s["lidar"] * np.sin(ang)]
        rays.set_segments([[(s["x"], s["y"]), tuple(e)] for e in ends])
        stop_lines.set_colors([light_col[l] for l in s["lights"]] or ["w"])
        others.set_verts([_car_polygon(c[0], c[1], c[2]) for c in s["cars"]])
        peds_sc.set_offsets(s["peds"][:, :2] if len(s["peds"]) else np.empty((0, 2)))
        peds_sc.set_color(["#f97316" if b else "#a3a3a3" for b in s["peds"][:, 2]] if len(s["peds"]) else [])
        ax.set_xlim(s["x"] - view / 2, s["x"] + view / 2)
        ax.set_ylim(s["y"] - view / 2, s["y"] + view / 2)
        end = f"\nfin : {reason}" if fi == frames[-1] and reason else ""
        txt.set_text(f"t={s['t'] * env.cfg.dt:5.1f}s  v={s['v'] * 3.6:5.1f} km/h (lim {s['vlim'] * 3.6:3.0f})\n"
                     f"R cumulée={cum[fi]:6.2f}{end}")
        return car, rays, txt

    anim = FuncAnimation(fig, update, frames=frames, blit=False)
    anim.save(out, writer=PillowWriter(fps=fps), dpi=80)
    plt.close(fig)
    return reason, float(cum[-1]), len(snaps)
