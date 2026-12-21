"""Modèle de véhicule : bicyclette cinématique vectorisée, avec limites réalistes.

- Braquage limité en vitesse de rotation (on ne tourne pas le volant instantanément).
- Braquage maximal réduit à haute vitesse (accélération latérale bornée) : prendre un virage
  trop vite élargit la trajectoire, l'agent doit donc apprendre à ralentir avant.
- Freinage plus puissant que l'accélération.
"""
from __future__ import annotations

from dataclasses import dataclass

import numpy as np

f32 = np.float32


@dataclass(frozen=True)
class VehicleParams:
    wheelbase: float = 2.7
    length: float = 4.6
    width: float = 1.85
    max_steer: float = 0.6          # rad
    steer_rate: float = 1.0         # rad/s
    max_accel: float = 3.0          # m/s²
    max_brake: float = 7.0          # m/s²
    max_lat_accel: float = 6.0      # m/s² (adhérence)
    max_speed: float = 30.0         # m/s
    drag: float = 0.02              # 1/s (frottements)
    allow_reverse: bool = False
    max_reverse_speed: float = 3.0  # m/s

    # disques englobants (le long de l'axe) pour les collisions : décalages et rayon
    @property
    def body_offsets(self) -> np.ndarray:
        return np.array([-1.55, 0.0, 1.55], f32)

    @property
    def body_radius(self) -> float:
        return 0.98


def max_steer_at(v: np.ndarray, p: VehicleParams) -> np.ndarray:
    """Braquage max permis par l'adhérence : tan(delta) <= L * a_lat / v²."""
    lim = np.arctan(p.wheelbase * p.max_lat_accel / np.maximum(v * v, 1e-3))
    return np.minimum(lim, p.max_steer).astype(f32)


def step_vehicle(x, y, yaw, v, steer, action, p: VehicleParams, dt: float):
    """Avance l'état d'un pas. action[:, 0] = braquage visé [-1, 1], action[:, 1] = accel/frein [-1, 1].

    Retourne (x, y, yaw, v, steer, accel_appliquée). Tous les tableaux sont de forme (n,).
    """
    a_steer = np.clip(action[:, 0], -1, 1)
    a_long = np.clip(action[:, 1], -1, 1)

    target = a_steer * max_steer_at(np.abs(v), p)
    steer = steer + np.clip(target - steer, -p.steer_rate * dt, p.steer_rate * dt)

    accel = np.where(a_long >= 0, a_long * p.max_accel, a_long * p.max_brake)
    if p.allow_reverse:
        raise NotImplementedError("marche arrière : gérée par l'environnement de parking")
    # le frein ne fait pas reculer : il amène la vitesse à 0
    v_new = v + (accel - p.drag * v) * dt
    v_new = np.clip(v_new, 0.0, p.max_speed)

    # bicyclette cinématique, centre de gravité à mi-empattement
    beta = np.arctan(0.5 * np.tan(steer))
    v_mid = 0.5 * (v + v_new)
    x = x + v_mid * np.cos(yaw + beta) * dt
    y = y + v_mid * np.sin(yaw + beta) * dt
    yaw = yaw + v_mid / (0.5 * p.wheelbase) * np.sin(beta) * dt
    yaw = (yaw + np.pi) % (2 * np.pi) - np.pi
    return x.astype(f32), y.astype(f32), yaw.astype(f32), v_new.astype(f32), steer.astype(f32), accel.astype(f32)
