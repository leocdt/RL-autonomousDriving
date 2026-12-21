"""Accès vectorisé aux cartes (SDF) et lidar par « sphere tracing ».

Sphere tracing : en chaque point, la SDF donne la distance au bord le plus proche, dans toutes les
directions ; on peut donc avancer le rayon de cette distance sans rien traverser. Une vingtaine
d'itérations suffisent pour une portée de 50 m, au lieu de centaines d'échantillons réguliers.
"""
from __future__ import annotations

import numpy as np

f32 = np.float32


class MapView:
    """Paramètres de carte par environnement, pour lire la SDF de chaque env en un seul indexage."""

    def __init__(self, pool, n: int):
        self.pool = pool
        self.sdf_flat = pool.sdf_flat
        self.res = f32(pool.res)
        self.off = np.zeros(n, np.int64)
        self.w = np.ones(n, np.int64)
        self.h = np.ones(n, np.int64)
        self.x0 = np.zeros(n, f32)
        self.y0 = np.zeros(n, f32)

    def assign(self, env_idx: np.ndarray, map_idx: np.ndarray):
        p = self.pool
        self.off[env_idx] = p.map_off[map_idx]
        self.w[env_idx] = p.map_w[map_idx]
        self.h[env_idx] = p.map_h[map_idx]
        self.x0[env_idx] = p.map_x0[map_idx]
        self.y0[env_idx] = p.map_y0[map_idx]

    def sdf(self, x: np.ndarray, y: np.ndarray, e=slice(None)) -> np.ndarray:
        """SDF aux points (k, m) des envs e -> (k, m). Hors carte : valeur du bord (négative, hors route)."""
        w, h = self.w[e][:, None], self.h[e][:, None]
        ix = np.clip(((x - self.x0[e][:, None]) / self.res).astype(np.int64), 0, w - 1)
        iy = np.clip(((y - self.y0[e][:, None]) / self.res).astype(np.int64), 0, h - 1)
        return self.sdf_flat[self.off[e][:, None] + iy * w + ix].astype(f32)


def lidar_static(view: MapView, x, y, yaw, ray_angles: np.ndarray, max_range: float,
                 n_iter: int = 20, eps: float = 0.05, e=slice(None)) -> np.ndarray:
    """Distance (m) au bord de chaussée le long de chaque rayon -> (n, R)."""
    ang = yaw[:, None] + ray_angles[None, :]
    dx, dy = np.cos(ang).astype(f32), np.sin(ang).astype(f32)
    t = np.zeros_like(dx)
    active = np.ones(dx.shape, bool)
    min_step = view.res
    for _ in range(n_iter):
        d = view.sdf(x[:, None] + t * dx, y[:, None] + t * dy, e)
        hit = d <= eps
        active &= ~hit
        t = np.where(active, t + np.maximum(d, min_step), t)
        active &= t < max_range
        if not active.any():
            break
    return np.minimum(t, max_range)


def lidar_circles(x, y, yaw, ray_angles, cx, cy, radius, max_range: float) -> np.ndarray:
    """Distance le long de chaque rayon au premier obstacle circulaire -> (n, R).

    cx, cy : (n, M) centres des obstacles (piétons, véhicules approchés par des disques), radius : (M,) ou (n, M).
    """
    ang = yaw[:, None] + ray_angles[None, :]
    D = np.stack([np.cos(ang), np.sin(ang)], -1).astype(f32)                 # (n, R, 2)
    C = np.stack([cx - x[:, None], cy - y[:, None]], -1).astype(f32)          # (n, M, 2)
    proj = np.einsum("nrk,nmk->nrm", D, C)
    d2 = (C ** 2).sum(-1)[:, None, :] - proj ** 2
    r2 = np.broadcast_to(np.asarray(radius, f32), cx.shape)[:, None, :] ** 2
    inside = r2 - d2
    t = np.where((inside > 0) & (proj > 0), proj - np.sqrt(np.maximum(inside, 0)), max_range)
    return np.minimum(t.min(-1), max_range) if t.shape[-1] else np.full(D.shape[:2], max_range, f32)
