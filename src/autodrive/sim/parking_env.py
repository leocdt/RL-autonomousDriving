"""Environnement de stationnement vectorisé : bataille, épi, créneau.

Chaque épisode génère un petit parking : une allée (axe x), une rangée de places et des voitures
garées autour de la place visée (occupées au hasard). La voiture part de l'allée et doit
s'immobiliser dans la place, alignée, sans rien toucher. La marche arrière est autorisée.

Obstacles exacts (rectangles orientés) : collisions par le théorème des axes séparateurs, lidar par
intersection rayon/segment. Précision au centimètre, contrairement à la carte raster de la conduite.

Difficulté réglable (0 = facile -> 1 = réaliste) : distance de départ, longueur du créneau, bruit de pose.

Avec `messy`, le monde n'est plus idéal : voisins décalés, de travers ou qui débordent sur la place, place plus
ou moins serrée, créneau avec une voiture devant, derrière, les deux ou aucune, rue plus ou moins large.
"""
from __future__ import annotations

from dataclasses import dataclass

import numpy as np

f32 = np.float32
BATAILLE, EPI, CRENEAU = 0, 1, 2
TYPES = ["bataille", "epi", "creneau"]
RUNNING, PARKED, COLLISION, OUT, TIMEOUT = range(5)
REASONS = ["running", "parked", "collision", "out_of_lot", "timeout"]
CAR_L, CAR_W = 4.6, 1.85
M_OBS = 16                     # obstacles max par épisode (voitures garées, trottoirs, murs)


@dataclass
class ParkingConfig:
    num_envs: int = 256
    dt: float = 0.1
    max_episode_s: float = 60.0
    n_rays: int = 48
    ray_range: float = 15.0
    types: tuple[int, ...] = (BATAILLE, EPI, CRENEAU)
    difficulty: float = 0.0          # 0 -> 1 (le curriculum l'augmente)
    occupancy: float = 0.75          # proba qu'une place voisine soit occupée
    messy: float = 0.0               # part d'épisodes « réalistes » (voisins mal garés, places et rues variables)
    row_ends: tuple[float, float, float] = (0.55, 0.17, 0.16)   # créneau réaliste : voitures devant et derrière,
                                     # devant seulement, derrière seulement (sinon : aucune)
    from_behind: float = 0.15        # créneau réaliste : part de départs avant la place (il faut d'abord la dépasser)
    near_start: float = 0.6          # proba (x (1 - difficulté)) de partir déjà engagé dans la manœuvre
    bataille_reverse: bool = False   # bataille : seule l'entrée en marche arrière est acceptée (garé face à l'allée)
                                     # (curriculum « inversé » : on apprend la fin de la manœuvre d'abord)
    # véhicule
    wheelbase: float = 2.7
    max_steer: float = 0.6
    steer_rate: float = 1.5
    max_accel: float = 2.0
    max_speed: float = 2.5
    # tolérances de réussite (repère de la place)
    tol_long: float = 0.5
    tol_lat: float = 0.25
    tol_yaw: float = 0.1             # rad (~6°)
    tol_speed: float = 0.3
    # récompense
    w_potential: float = 1.0
    w_yaw: float = 2.0               # 1 rad d'erreur de cap « vaut » 2 m
    w_time: float = 0.01
    w_gear: float = 0.02             # changement de sens de marche
    r_parked: float = 10.0
    r_collision: float = -5.0


def _box_corners(cx, cy, h, L, W):
    """(…,) -> (…, 4, 2) sommets d'un rectangle orienté."""
    c, s = np.cos(h)[..., None], np.sin(h)[..., None]
    lx = np.array([L / 2, L / 2, -L / 2, -L / 2], f32) if np.isscalar(L) else np.stack([L / 2, L / 2, -L / 2, -L / 2], -1)
    ly = np.array([W / 2, -W / 2, -W / 2, W / 2], f32) if np.isscalar(W) else np.stack([W / 2, -W / 2, -W / 2, W / 2], -1)
    x = cx[..., None] + lx * c - ly * s
    y = cy[..., None] + lx * s + ly * c
    return np.stack([x, y], -1)


def _sat_overlap(A, B):
    """A : (n, 4, 2), B : (n, M, 4, 2) -> (n, M) chevauchement de rectangles (axes séparateurs)."""
    n, M = B.shape[:2]
    Ab = np.broadcast_to(A[:, None], B.shape)
    overlap = np.ones((n, M), bool)
    for P in (Ab, B):
        for k in range(2):
            e = P[..., k + 1, :] - P[..., k, :]
            axis = np.stack([-e[..., 1], e[..., 0]], -1)
            pa = (Ab * axis[..., None, :]).sum(-1)
            pb = (B * axis[..., None, :]).sum(-1)
            overlap &= (pa.max(-1) >= pb.min(-1)) & (pb.max(-1) >= pa.min(-1))
    return overlap


class ParkingEnv:
    reasons = REASONS

    def __init__(self, cfg: ParkingConfig | None = None, seed: int = 0):
        self.cfg = cfg = cfg or ParkingConfig()
        self.n = n = cfg.num_envs
        self.rng = np.random.default_rng(seed)
        self.ray_angles = np.linspace(-np.pi, np.pi, cfg.n_rays, endpoint=False).astype(f32)
        self.max_steps = int(cfg.max_episode_s / cfg.dt)
        z = lambda dt=f32: np.zeros(n, dt)  # noqa: E731
        self.x, self.y, self.yaw, self.v, self.steer = z(), z(), z(), z(), z()
        self.gx, self.gy, self.gyaw = z(), z(), z()
        self.spot = np.zeros((n, 4, 2), f32)           # coins de la place visée
        self.kind = z(np.int64)
        self.obs_c = np.zeros((n, M_OBS, 4, 2), f32)    # obstacles (coins)
        self.obs_on = np.zeros((n, M_OBS), bool)
        self.bounds = np.zeros((n, 4), f32)             # xmin, ymin, xmax, ymax
        self.prev_action = np.zeros((n, 2), f32)
        self.t = z(np.int64)
        self.phi = z()
        self.ep_return = z(np.float64)
        self.n_gear = z(np.int64)
        self.lidar = np.zeros((n, cfg.n_rays), f32)
        sizes = [("goal", 4), ("goal_ego", 4), ("ego", 4), ("spot", 8), ("type", 3), ("lidar", cfg.n_rays)]
        self.obs_slices, o = {}, 0
        for name, size in sizes:
            self.obs_slices[name] = slice(o, o + size)
            o += size
        self.obs_dim = o
        self.action_dim = 2

    # ------------------------------------------------------------------------------------------
    def _scenario(self, i: int):
        """Génère le parking de l'env i (Python : un reset tous les quelques centaines de pas)."""
        cfg, rng = self.cfg, self.rng
        d = cfg.difficulty
        kind = int(rng.choice(cfg.types))
        if cfg.messy > 0 and rng.random() < cfg.messy:
            kind, boxes, g, spot, start, bounds = self._messy_scenario(kind)
            if rng.random() < cfg.near_start * (1.0 - d):
                start = self._near_start(boxes, g, start, rng) or start
            return kind, boxes, g, spot, start, bounds
        boxes = []                                           # (cx, cy, h, L, W)

        def parked(cx, cy, h):
            boxes.append((cx + rng.normal(0, 0.08), cy + rng.normal(0, 0.08), h + rng.normal(0, 0.03), CAR_L, CAR_W))

        if kind == BATAILLE:
            W, D = 2.6, 5.0
            k0 = 0.0
            for k in range(-3, 4):                            # rangée du bas
                if k != 0 and rng.random() < cfg.occupancy:
                    parked(k0 + k * W, -D / 2, np.pi / 2 * rng.choice([-1, 1]))
            for k in range(-3, 4):                            # rangée d'en face (allée de 7 m)
                if rng.random() < cfg.occupancy:
                    parked(k0 + k * W, 7.0 + D / 2, np.pi / 2 * rng.choice([-1, 1]))
            boxes.append((0.0, -D - 0.5, 0.0, 40.0, 1.0))     # mur du fond
            boxes.append((0.0, 7.0 + D + 0.5, 0.0, 40.0, 1.0))
            gx, gy = 0.0, -D / 2
            # par défaut les deux sens sont acceptés (voir _goal_frame) ; en marche arrière : garé face à l'allée
            gyaw = np.pi / 2 if cfg.bataille_reverse else -np.pi / 2
            spot = _box_corners(np.array(gx), np.array(gy), np.array(np.pi / 2), D, W)
            sx = -rng.uniform(3.0, 4.0 + 8.0 * d)
            sy = rng.uniform(2.5, 4.5)
            bounds = (-20, -D - 1, 20, 7.0 + D + 1)
        elif kind == EPI:
            ang = np.radians(60)
            W, D = 2.6, 5.0
            pitch = W / np.sin(ang)
            h_spot = -ang                                     # on entre en marche avant en tournant à droite
            off = np.array([np.cos(h_spot), np.sin(h_spot)]) * D / 2
            base_y = 0.0
            for k in range(-3, 4):
                cx, cy = k * pitch + off[0], base_y + off[1]
                if k != 0 and rng.random() < cfg.occupancy:
                    parked(cx, cy, h_spot)
            boxes.append((0.0, -D * np.sin(ang) - 1.2, 0.0, 40.0, 1.0))
            boxes.append((0.0, 7.5, 0.0, 40.0, 1.0))         # trottoir d'en face
            gx, gy, gyaw = off[0], base_y + off[1], h_spot
            spot = _box_corners(np.array(gx), np.array(gy), np.array(h_spot), D, W)
            sx = -rng.uniform(4.0, 5.0 + 8.0 * d)
            sy = rng.uniform(2.5, 4.5)
            bounds = (-20, -D - 1.5, 20, 8.0)
        else:
            gap = 7.0 - 1.4 * d + rng.uniform(-0.15, 0.15)    # longueur libre : 7,0 m -> 5,6 m
            lane_y = -1.1
            parked(-(gap / 2 + CAR_L / 2), lane_y, 0.0)       # voitures devant et derrière (toujours)
            parked(gap / 2 + CAR_L / 2, lane_y, 0.0)
            if rng.random() < cfg.occupancy:
                parked(-(gap / 2 + CAR_L * 1.5 + 1.0), lane_y, 0.0)
            if rng.random() < cfg.occupancy:
                parked(gap / 2 + CAR_L * 1.5 + 1.0, lane_y, 0.0)
            boxes.append((0.0, -2.2 - 1.0, 0.0, 50.0, 2.0))   # trottoir
            boxes.append((0.0, 6.5, 0.0, 50.0, 1.0))          # bord opposé de la rue
            gx, gy, gyaw = 0.0, lane_y, 0.0
            spot = _box_corners(np.array(gx), np.array(gy), np.array(0.0), gap, 2.2)
            sx = gap / 2 + CAR_L / 2 + rng.uniform(0.5, 1.0 + 4.0 * d)   # arrêté à hauteur de la voiture devant
            sy = rng.uniform(1.7, 2.6)
            bounds = (-25, -2.2, 25, 6.0)
        syaw = rng.normal(0, 0.05 + 0.1 * d)
        start = (sx, sy, syaw)
        if rng.random() < cfg.near_start * (1.0 - d):
            start = self._near_start(boxes, (gx, gy, gyaw), start, rng) or start
        return kind, boxes, (gx, gy, gyaw), spot, start, bounds

    def _messy_scenario(self, kind: int):
        """Parking tel qu'on le trouve en vrai. Reste toujours faisable : au moins 27 cm de chaque côté en
        bataille et en épi, 40 cm devant et derrière en créneau."""
        cfg, rng = self.cfg, self.rng
        mess = rng.uniform(0.2, 1.0)                          # soin des autres conducteurs, variable d'un parking à l'autre

        def sloppy(lat, lon, yaw):
            """Écarts d'une voiture mal garée : (latéral, longitudinal, angle)."""
            g = np.clip(rng.normal(0, 1, 3), -2.2, 2.2) * mess
            return lat * g[0], lon * g[1], yaw * g[2]

        boxes = []
        if kind == CRENEAU:
            lane_y = -1.1
            u = rng.random()                                  # voisins : les deux, devant, derrière, aucun
            both, only_f, only_r = cfg.row_ends
            front, rear = u < both + only_f, u < both or both + only_f <= u < both + only_f + only_r
            gap = rng.uniform(5.4, 7.6)
            for side, on in ((1, front), (-1, rear)):
                if on:
                    dy, _, dh = sloppy(0.11, 0.0, 0.045)
                    c = _box_corners(np.array(0.0), np.array(0.0), np.array(dh), CAR_L, CAR_W)[:, 0]
                    x = gap / 2 - c.min() if side > 0 else -gap / 2 - c.max()      # la longueur libre est exacte
                    boxes.append((x, lane_y + dy, dh, CAR_L, CAR_W))
                if rng.random() < cfg.occupancy:              # la suivante dans la file
                    dy, dx, dh = sloppy(0.11, 0.3, 0.045)
                    boxes.append((side * (gap / 2 + CAR_L * 1.5 + 1.3) + dx * side, lane_y + dy, dh, CAR_L, CAR_W))
            far = rng.uniform(5.6, 9.0)
            boxes.append((0.0, -3.2, 0.0, 50.0, 2.0))
            boxes.append((0.0, far + 0.5, 0.0, 50.0, 1.0))
            goal = (0.0, lane_y, 0.0)
            spot = _box_corners(np.array(0.0), np.array(lane_y), np.array(0.0), gap, 2.2)
            sx = gap / 2 + CAR_L / 2 + rng.uniform(0.0, 5.0)
            if rng.random() < cfg.from_behind:
                sx = -(gap / 2 + CAR_L / 2 + rng.uniform(0.5, 5.0))                # il arrive avant la place
            start = (sx, rng.uniform(1.7, 2.9), rng.normal(0, 0.08))
            return kind, boxes, goal, spot, start, (-25, -2.2, 25, far)

        W, D = 2.6, 5.0
        ang = np.pi / 2 if kind == BATAILLE else np.radians(60)
        pitch = W / np.sin(ang)
        h = np.pi / 2 if kind == BATAILLE else -ang
        t = np.array([0.0, -1.0]) if kind == BATAILLE else np.array([np.cos(h), np.sin(h)])     # vers le fond de la place
        nrm = np.array([-t[1], t[0]])                         # axe latéral de la place
        ctr = t * D / 2
        edge = {-1: -1e3, 1: 1e3}                             # bords intérieurs des deux voisines, sur l'axe latéral
        for k in range(-3, 4):
            if k == 0 or rng.random() >= cfg.occupancy:
                continue
            c0 = ctr + np.array([k * pitch, 0.0])
            for _ in range(20):
                a, b, dh = sloppy(0.27, 0.24, 0.055)
                c = c0 + nrm * a + t * min(b, 0.3)            # peut dépasser dans l'allée, pas traverser le mur du fond
                hh = h + dh + (np.pi if kind == BATAILLE and rng.random() < 0.5 else 0.0)
                if abs(k) > 1:
                    break
                lat = (_box_corners(np.array(c[0]), np.array(c[1]), np.array(hh), CAR_L, CAR_W) - ctr) @ nrm
                side = int(np.sign(lat.mean()))
                e = lat.min() if side > 0 else lat.max()
                other = edge[-side]
                free = (e - max(other, -W)) if side > 0 else (min(other, W) - e)
                if free > CAR_W + 0.55:
                    edge[side] = e
                    break
            else:
                continue
            boxes.append((c[0], c[1], hh, CAR_L, CAR_W))
        # on vise le milieu de l'espace libre quand une voisine déborde (35 cm de marge si possible)
        room = edge[1] - edge[-1] - CAR_W
        m = min(0.35, room / 2)
        shift = float(np.clip(0.0, edge[-1] + CAR_W / 2 + m, edge[1] - CAR_W / 2 - m))
        g = ctr + nrm * shift
        gyaw = -np.pi / 2 if kind == BATAILLE else h
        spot = _box_corners(np.array(ctr[0]), np.array(ctr[1]), np.array(h), D, W)
        depth = D if kind == BATAILLE else D * np.sin(ang) + 0.7
        boxes.append((0.0, -depth - 0.5, 0.0, 40.0, 1.0))
        if kind == BATAILLE and rng.random() < 0.5:           # allée de parking : une rangée en face
            aisle = rng.uniform(6.3, 8.0)
            for k in range(-3, 4):
                if rng.random() < cfg.occupancy:
                    a, b, dh = sloppy(0.27, 0.24, 0.055)
                    boxes.append((k * W + a, aisle + D / 2 + max(b, -0.3), np.pi / 2 + dh, CAR_L, CAR_W))
            far = aisle + D + 0.5
        else:                                                 # rue : un trottoir en face
            far = rng.uniform(6.8, 10.0)
        boxes.append((0.0, far + 0.5, 0.0, 40.0, 1.0))
        start = (-rng.uniform(3.0, 12.0), rng.uniform(2.3, 4.5), rng.normal(0, 0.10))
        return kind, boxes, (float(g[0]), float(g[1]), gyaw), spot, start, (-20, -depth - 1.0, 20, far + 0.5)

    def _near_start(self, boxes, goal, start, rng):
        """Pose de départ entre la cible et le départ normal, sans collision (tirage avec rejet)."""
        obs = np.stack([_box_corners(np.array(cx), np.array(cy), np.array(h), L, W) for cx, cy, h, L, W in boxes])
        for _ in range(20):
            lam = rng.uniform(0.1, 0.7)
            x = goal[0] + lam * (start[0] - goal[0])
            y = goal[1] + lam * (start[1] - goal[1])
            yaw = goal[2] + rng.uniform(-0.6, 0.6) * lam
            ego = _box_corners(np.array([x]), np.array([y]), np.array([yaw]), CAR_L, CAR_W)
            if not _sat_overlap(ego, obs[None]).any():
                return x, y, yaw
        return None

    def _reset_envs(self, e: np.ndarray):
        for i in e:
            kind, boxes, g, spot, s, b = self._scenario(int(i))
            self.kind[i] = kind
            self.gx[i], self.gy[i], self.gyaw[i] = g
            self.spot[i] = spot
            self.x[i], self.y[i], self.yaw[i] = s
            self.bounds[i] = b
            self.obs_on[i] = False
            self.obs_c[i] = 1e4
            for k, (cx, cy, h, L, W) in enumerate(boxes[:M_OBS]):
                self.obs_c[i, k] = _box_corners(np.array(cx), np.array(cy), np.array(h), L, W)
                self.obs_on[i, k] = True
        self.v[e] = 0.0
        self.steer[e] = 0.0
        self.prev_action[e] = 0.0
        self.t[e] = 0
        self.ep_return[e] = 0.0
        self.n_gear[e] = 0
        self.phi[e] = self._potential(e)
        self.lidar[e] = self._lidar(e)

    def reset(self) -> np.ndarray:
        e = np.arange(self.n)
        self._reset_envs(e)
        return self._observe(e)

    # ------------------------------------------------------------------------------------------
    def _goal_frame(self, e):
        dx, dy = self.x[e] - self.gx[e], self.y[e] - self.gy[e]
        c, s = np.cos(self.gyaw[e]), np.sin(self.gyaw[e])
        lon, lat = c * dx + s * dy, -s * dx + c * dy
        dyaw = (self.yaw[e] - self.gyaw[e] + np.pi) % (2 * np.pi) - np.pi
        # bataille : garé en marche avant OU en marche arrière (cap cible ± pi)
        flip = (self.kind[e] == BATAILLE) & (np.abs(dyaw) > np.pi / 2) & (not self.cfg.bataille_reverse)
        dyaw = np.where(flip, (dyaw + 2 * np.pi) % (2 * np.pi) - np.pi, dyaw)   # wrap(dyaw + pi)
        lat = np.where(flip, -lat, lat)
        lon = np.where(flip, -lon, lon)
        return lon, lat, dyaw

    def _potential(self, e):
        lon, lat, dyaw = self._goal_frame(e)
        return -(np.hypot(lon, lat) + self.cfg.w_yaw * np.abs(dyaw))

    def _lidar(self, e):
        cfg = self.cfg
        ang = self.yaw[e][:, None] + self.ray_angles[None]
        D = np.stack([np.cos(ang), np.sin(ang)], -1)                          # (k, R, 2)
        P = self.obs_c[e]                                                     # (k, M, 4, 2)
        A = P.reshape(len(e), -1, 2)                                          # (k, 4M, 2) segments A->B
        B = np.roll(P, -1, axis=2).reshape(len(e), -1, 2)
        O = np.stack([self.x[e], self.y[e]], -1)[:, None]                     # (k, 1, 2)
        E = B - A
        AO = A - O
        den = D[:, :, None, 0] * E[:, None, :, 1] - D[:, :, None, 1] * E[:, None, :, 0]
        with np.errstate(divide="ignore", invalid="ignore"):
            t = (AO[:, None, :, 0] * E[:, None, :, 1] - AO[:, None, :, 1] * E[:, None, :, 0]) / den
            u = (AO[:, None, :, 0] * D[:, :, None, 1] - AO[:, None, :, 1] * D[:, :, None, 0]) / den
        hit = (t > 0) & (u >= 0) & (u <= 1)
        return np.minimum(np.where(hit, t, cfg.ray_range).min(-1), cfg.ray_range).astype(f32)

    def _observe(self, e) -> np.ndarray:
        cfg, sl = self.cfg, self.obs_slices
        k = len(e)
        obs = np.empty((k, self.obs_dim), f32)
        lon, lat, dyaw = self._goal_frame(e)
        obs[:, sl["goal"]] = np.stack([np.clip(lon / 10, -2, 2), np.clip(lat / 10, -2, 2), np.cos(dyaw), np.sin(dyaw)], 1)
        c, s = np.cos(self.yaw[e]), np.sin(self.yaw[e])
        dx, dy = self.gx[e] - self.x[e], self.gy[e] - self.y[e]
        obs[:, sl["goal_ego"]] = np.stack([np.clip((c * dx + s * dy) / 10, -2, 2), np.clip((-s * dx + c * dy) / 10, -2, 2),
                                           np.cos(-dyaw), np.sin(-dyaw)], 1)
        obs[:, sl["ego"]] = np.stack([self.v[e] / cfg.max_speed, self.steer[e] / cfg.max_steer,
                                      self.prev_action[e, 0], self.prev_action[e, 1]], 1)
        sx = self.spot[e, :, 0] - self.x[e][:, None]
        sy = self.spot[e, :, 1] - self.y[e][:, None]
        obs[:, sl["spot"]] = np.concatenate([(c[:, None] * sx + s[:, None] * sy), (-s[:, None] * sx + c[:, None] * sy)], 1) / 10
        obs[:, sl["type"]] = np.eye(3, dtype=f32)[self.kind[e]]
        obs[:, sl["lidar"]] = self.lidar[e] / cfg.ray_range
        return obs

    # ------------------------------------------------------------------------------------------
    def step(self, action: np.ndarray):
        cfg, n = self.cfg, self.n
        action = np.clip(np.asarray(action, f32), -1, 1)
        e = np.arange(n)
        target = action[:, 0] * cfg.max_steer
        self.steer = (self.steer + np.clip(target - self.steer, -cfg.steer_rate * cfg.dt, cfg.steer_rate * cfg.dt)).astype(f32)
        v_old = self.v
        self.v = np.clip(self.v + action[:, 1] * cfg.max_accel * cfg.dt - 0.5 * self.v * cfg.dt,
                         -cfg.max_speed, cfg.max_speed).astype(f32)
        v_mid = 0.5 * (v_old + self.v)
        beta = np.arctan(0.5 * np.tan(self.steer))
        self.x = (self.x + v_mid * np.cos(self.yaw + beta) * cfg.dt).astype(f32)
        self.y = (self.y + v_mid * np.sin(self.yaw + beta) * cfg.dt).astype(f32)
        self.yaw = ((self.yaw + v_mid / (0.5 * cfg.wheelbase) * np.sin(beta) * cfg.dt + np.pi) % (2 * np.pi) - np.pi).astype(f32)
        self.t += 1
        gear_change = (np.sign(v_old) * np.sign(self.v) < 0)
        self.n_gear += gear_change

        ego = _box_corners(self.x, self.y, self.yaw, CAR_L, CAR_W)
        collision = (_sat_overlap(ego, self.obs_c) & self.obs_on).any(1)
        b = self.bounds
        out = ((ego[..., 0].min(1) < b[:, 0]) | (ego[..., 0].max(1) > b[:, 2]) |
               (ego[..., 1].min(1) < b[:, 1]) | (ego[..., 1].max(1) > b[:, 3]))
        lon, lat, dyaw = self._goal_frame(e)
        parked = ((np.abs(lon) < cfg.tol_long) & (np.abs(lat) < cfg.tol_lat) & (np.abs(dyaw) < cfg.tol_yaw)
                  & (np.abs(self.v) < cfg.tol_speed))
        timeout = self.t >= self.max_steps
        reason = np.full(n, RUNNING, np.int8)
        for flag, code in ((timeout, TIMEOUT), (parked, PARKED), (out, OUT), (collision, COLLISION)):
            reason[flag] = code

        phi = self._potential(e)
        dact = action - self.prev_action
        reward = (cfg.w_potential * (phi - self.phi) - cfg.w_time - cfg.w_gear * gear_change
                  - 0.01 * (dact ** 2).sum(1))
        reward += cfg.r_parked * (reason == PARKED) + cfg.r_collision * ((reason == COLLISION) | (reason == OUT))
        reward = reward.astype(f32)
        self.phi = phi
        self.prev_action = action
        self.ep_return += reward
        self.lidar = self._lidar(e)

        terminated = (reason != RUNNING) & (reason != TIMEOUT)
        truncated = reason == TIMEOUT
        obs = self._observe(e)
        info: dict = {}
        done_idx = np.nonzero(reason != RUNNING)[0]
        if len(done_idx):
            info["done_idx"] = done_idx
            info["final_obs"] = obs[done_idx].copy()
            info["ep_return"] = self.ep_return[done_idx].copy()
            info["ep_length"] = self.t[done_idx].copy()
            info["ep_reason"] = reason[done_idx].copy()
            info["ep_kind"] = self.kind[done_idx].copy()
            info["ep_gear_changes"] = self.n_gear[done_idx].copy()
            info["ep_progress"] = (reason[done_idx] == PARKED).astype(f32)
            info["ep_mean_speed"] = np.zeros(len(done_idx), f32)
            self._reset_envs(done_idx)
            obs[done_idx] = self._observe(done_idx)
        return obs, reward, terminated, truncated, info

    def snapshot(self, i: int) -> dict:
        return dict(x=float(self.x[i]), y=float(self.y[i]), yaw=float(self.yaw[i]), v=float(self.v[i]),
                    steer=float(self.steer[i]), kind=int(self.kind[i]), spot=self.spot[i].copy(),
                    obstacles=self.obs_c[i][self.obs_on[i]].copy(), lidar=self.lidar[i].copy(),
                    goal=(float(self.gx[i]), float(self.gy[i]), float(self.gyaw[i])), t=int(self.t[i]))
