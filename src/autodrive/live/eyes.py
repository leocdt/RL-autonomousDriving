"""Le modèle « caméra » dans le launcher : ce qu'il voit, ce qu'il décide, et pourquoi il ralentit.

Même principe que `Explainer` : on lui montre la même scène sans les feux et panneaux, sans les piétons, sans les
voitures, sans l'imprévu, et on compare ses décisions. Ici, c'est l'image elle-même qui est recalculée, et le tour de
lidar avec elle si le modèle en a un.
"""
from __future__ import annotations

import base64
import io

import numpy as np
import torch
from PIL import Image

from ..rl.vision import CH, Eyes, VisionAgent
from ..sim.camera import H, N_CAM, W, Scenery

WITHOUT = ((), ("signs",), ("peds",), ("cars",), ("hazard",))


class EyesExplainer:
    def __init__(self, env, agent: VisionAgent, scenery: Scenery, target_kmh):
        self.env, self.agent, self.model, self.target_kmh = env, agent, agent.model, target_kmh
        self.eyes = Eyes(env, scenery, agent.ck.get("gps_noise", 0.0), seed=int(env.route_k[0]),
                         scan=agent.ck.get("cfg", {}).get("scan", False))
        n = len(WITHOUT)
        self.img = np.empty((n, N_CAM, H, W, CH), np.uint8)
        self.own = np.empty((n, self.eyes.own_dim), np.float32)
        self.prev = [None] * n
        self.started = False

    def set_sky(self, hour: float, weather: str):
        """La nuit et le brouillard choisis dans le menu changent aussi ce que voit la voiture."""
        cam = self.eyes.cam
        cam.light[:] = 0.35 if hour >= 20.5 or hour < 6.0 else (0.65 if hour >= 18.0 else (0.8 if weather == "rain" else 1.0))
        cam.fog[:] = {"fog": 1 / 45.0, "rain": 1 / 200.0}.get(weather, 0.0)

    @torch.inference_mode()
    def __call__(self, obs: np.ndarray):
        self.eyes.look(obs, self.img[:1], self.own[:1], None if self.started else np.arange(1))
        self.started = True
        self.own[1:] = self.own[:1]
        for k, hide in enumerate(WITHOUT[1:], 1):
            rgb = self.eyes.cam(hide=hide)
            grey = (rgb[..., 0].astype(np.int16) * 3 + rgb[..., 1].astype(np.int16) * 6 + rgb[..., 2]) // 10
            last = grey if self.prev[k] is None else self.prev[k]
            self.img[k, ..., :3], self.img[k, ..., 3] = rgb[0], np.clip(128 + grey - last, 0, 255)[0]
            self.prev[k] = grey
            if self.eyes.scan is not None:
                self.own[k, :self.eyes.head] = self.eyes.scan(self.eyes.cam.fog, hide)[0]
        a = self.model(torch.from_numpy(self.img), torch.from_numpy(self.own))[0].mean.clamp(-1, 1).numpy()
        v = self.target_kmh(a[:, 1])
        if self.agent.draws:                           # même numéro de scénario, même course
            torch.manual_seed(int(self.env.t[0]) + 100003 * int(self.env.route_k[0]))
            a[:1] = self.agent.decide(self.img[:1], self.own[:1])
        return a[:1], float(v[0]), [round(float(x - v[0]), 1) for x in v[1:]]

    def picture(self) -> str:
        """Les deux images de la dernière décision, l'une sous l'autre (PNG en base 64)."""
        buf = io.BytesIO()
        Image.fromarray(self.img[0, ..., :3].reshape(N_CAM * H, W, 3)).save(buf, "PNG")
        return base64.b64encode(buf.getvalue()).decode()
