"""Ouvrir le réseau de conduite : lire ses 512 neurones cachés, et en éteindre des groupes pendant qu'il conduit.

`scripts/brain_map.py` cherche quels neurones portent chaque réaction (feux, piétons, esquive...) et écrit
`cerveau.json` à côté du modèle. `Brain` s'utilise ensuite comme `Agent` : même appel, même décision tant
qu'aucun groupe n'est éteint.

Éteindre un neurone, c'est le figer à sa valeur de repos (sa moyenne sur route libre) : il ne transmet plus
rien de ce que la voiture perçoit, mais ne pousse pas non plus le réseau vers un état jamais vu, comme le
ferait un zéro.
"""
from __future__ import annotations

import json
from pathlib import Path

import numpy as np
import torch

from .rl.ppo import Agent, normalize_obs

LAYERS = 2


def map_path(checkpoint: str | Path) -> Path:
    return Path(checkpoint).with_name("cerveau.json")


class Brain:
    def __init__(self, agent: Agent, rest: list):
        """rest : valeur de repos de chaque neurone, une ligne par couche cachée."""
        self.agent = agent
        self.obs_rms = agent.obs_rms
        self.net = agent.model.actor
        self.rest = [torch.as_tensor(np.asarray(r), dtype=torch.float32) for r in rest]
        self.off = self.mask([[], []])

    def mask(self, neurons: list) -> list[torch.Tensor]:
        """Neurones à éteindre (une liste d'indices par couche) -> un masque par couche."""
        out = [torch.zeros(len(r), dtype=torch.bool) for r in self.rest]
        for m, idx in zip(out, neurons):
            m[torch.as_tensor(list(idx), dtype=torch.long)] = True
        return out

    def silence(self, neurons: list) -> None:
        """Éteint exactement ces neurones ; tous les autres sont rallumés."""
        self.off = self.mask(neurons)

    @torch.inference_mode()
    def forward(self, obs: np.ndarray, off: list[torch.Tensor]) -> tuple[np.ndarray, list[np.ndarray]]:
        """Action moyenne et activations de chaque couche ; `off` : un masque commun, ou un par ligne."""
        h, act = torch.from_numpy(normalize_obs(obs, self.obs_rms)), []
        for k in range(LAYERS):
            h = self.net[2 * k + 1](self.net[2 * k](h))
            h = torch.where(off[k], self.rest[k], h)
            act.append(h.numpy())
        return self.agent.model.head(self.net[2 * LAYERS](h)).mean.clamp(-1, 1).numpy(), act

    def __call__(self, obs: np.ndarray) -> np.ndarray:
        return self.forward(obs, self.off)[0]


class MappedBrain(Brain):
    """Cerveau dont les groupes de neurones sont connus (`cerveau.json`), commandé par leurs noms."""

    def __init__(self, agent: Agent, spec: dict):
        super().__init__(agent, spec["rest"])
        self.spec = spec
        self.groups = {g["key"]: g for g in spec["groups"]}
        self.silenced: set[str] = set()

    @classmethod
    def load(cls, agent: Agent, checkpoint: str | Path) -> "MappedBrain | None":
        path = map_path(checkpoint)
        return cls(agent, json.loads(path.read_text(encoding="utf-8"))) if path.exists() else None

    def set_groups(self, names) -> None:
        """Éteint exactement ces zones."""
        self.silenced = {n for n in names if n in self.groups}
        self.off = self._mask_of(self.silenced)

    def _mask_of(self, names) -> list[torch.Tensor]:
        return self.mask([[i for n in names for i in self.groups[n]["neurons"][k]] for k in range(LAYERS)])

    def inspect(self, obs: np.ndarray) -> dict:
        """Une décision vue de l'intérieur : écart de chaque neurone à son repos, décision du cerveau intact, et
        décision avec chaque zone allumée puis éteinte (les autres restant comme elles sont)."""
        cases = [self.silenced, set()]
        for n in self.groups:
            cases += [self.silenced - {n}, self.silenced | {n}]
        masks = [self._mask_of(c) for c in cases]
        off = [torch.stack([m[k] for m in masks]) for k in range(LAYERS)]
        a, act = self.forward(np.repeat(obs[:1], len(cases), 0), off)
        return dict(intact=a[1], zones={n: (a[2 + 2 * i], a[3 + 2 * i]) for i, n in enumerate(self.groups)},
                    act=np.concatenate([h[0] - r.numpy() for h, r in zip(act, self.rest)]))
