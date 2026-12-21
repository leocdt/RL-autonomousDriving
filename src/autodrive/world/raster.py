"""Rasterisation de la chaussée et champ de distance signé (SDF).

La SDF vaut, en chaque cellule, la distance (m) au bord de la chaussée : positive sur la route,
négative en dehors. Elle sert à la fois au lidar (lancer de rayons par « sphere tracing ») et à
la détection de sortie de route, pour un coût quasi nul par pas de simulation.
"""
from __future__ import annotations

import numpy as np
from PIL import Image, ImageDraw
from scipy.ndimage import distance_transform_edt

from .roadnet import LANE_WIDTH, ROAD_HALF_WIDTH, RoadNetwork
from .routes import junction_connectors

SDF_MIN, SDF_MAX = -10.0, 60.0


def _distance_to_polylines(polylines: list[np.ndarray], shape, x0, y0, res) -> np.ndarray:
    """Distance (m) de chaque cellule à la polyligne la plus proche (tracé fin + transformée de distance).

    Plus robuste que le tracé de lignes épaisses de PIL, qui laisse des trous sur les polylignes denses.
    """
    H, W = shape
    img = Image.new("L", (W, H), 0)
    draw = ImageDraw.Draw(img)
    for p in polylines:
        draw.line([((x - x0) / res, (y - y0) / res) for x, y in p], fill=255, width=1)
    return distance_transform_edt(~(np.asarray(img) > 0)) * res


def drivable_mask(net: RoadNetwork, res: float, margin: float = 40.0):
    xmin, ymin, xmax, ymax = net.bounds
    x0, y0 = xmin - margin, ymin - margin
    W = int(np.ceil((xmax - xmin + 2 * margin) / res))
    H = int(np.ceil((ymax - ymin + 2 * margin) / res))
    d_road = _distance_to_polylines([r.pts for r in net.roads], (H, W), x0, y0, res)
    # chaussée des carrefours : bande autour de chaque trajectoire de tourne possible
    cons = [c for n in range(len(net.nodes)) for c in junction_connectors(net, n)]
    d_con = _distance_to_polylines(cons, (H, W), x0, y0, res)
    mask = (d_road <= ROAD_HALF_WIDTH) | (d_con <= LANE_WIDTH / 2 + 1.0)
    return mask, x0, y0


def signed_distance(mask: np.ndarray, res: float) -> np.ndarray:
    d_in = distance_transform_edt(mask) * res
    d_out = distance_transform_edt(~mask) * res
    sdf = np.where(mask, d_in - 0.5 * res, -(d_out - 0.5 * res))
    return np.clip(sdf, SDF_MIN, SDF_MAX).astype(np.float16)


def rasterize(net: RoadNetwork, res: float = 0.5):
    mask, x0, y0 = drivable_mask(net, res)
    return signed_distance(mask, res), x0, y0
