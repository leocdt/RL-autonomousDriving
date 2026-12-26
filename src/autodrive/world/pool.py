"""Banque de cartes procédurales pré-générées, stockées à plat pour un accès vectorisé.

Chaque environnement de la simulation pioche une carte et un itinéraire dans la banque à chaque
reset. Toutes les SDF sont concaténées dans un seul tableau (`sdf_flat`), tous les itinéraires
dans un autre (`route_flat`), de même pour les événements (lignes d'arrêt, passages piétons) :
la simu lit n'importe quelle carte avec un simple indexage numpy.

Graines d'entraînement et de test disjointes -> on mesure la généralisation sur des cartes jamais vues.
"""
from __future__ import annotations

import hashlib
import os
import pickle
from concurrent.futures import ProcessPoolExecutor
from dataclasses import dataclass, field
from multiprocessing import get_all_start_methods, get_context
from pathlib import Path

import numpy as np

from .raster import rasterize
from .roadnet import RoadNetwork, generate
from .routes import ROUTE_COLS, ROUTE_STEP, RH, RS, RX, RY, build_route, sample_paths
from .rules import MapRules, place_rules, with_priorities

GEN_VERSION = 2   # à incrémenter quand le générateur change (invalide le cache)
DEFAULT_CACHE = Path(os.environ.get("AUTODRIVE_CACHE", Path(__file__).resolve().parents[3] / "cache" / "maps"))

# colonnes des tables d'événements
A_KIND, A_CYCLE, A_OFFSET, A_G0, A_G1 = range(5)            # approches (feux / stops)
E_S, E_KIND, E_APPR, E_X, E_Y, E_H = range(6)               # lignes d'arrêt le long d'un itinéraire
C_S, C_X, C_Y, C_H, C_HALF, C_GID = range(6)                # passages piétons le long d'un itinéraire


def _kind_for_seed(seed: int, kinds: tuple[str, ...]) -> str:
    return kinds[seed % len(kinds)]


def _build_one(args):
    seed, kind, routes_per_map, res, priorities = args
    net = generate(kind, seed)
    rules = place_rules(net, np.random.default_rng(seed + 104_729))
    if priorities:
        rules = with_priorities(net, rules)
    sdf, x0, y0 = rasterize(net, res)
    rng = np.random.default_rng(seed + 7_919)
    items = []
    for p in sample_paths(net, rng, routes_per_map):
        try:
            route, stops, cws = build_route(net, p, rules)
        except ValueError:
            continue
        items.append((p, route, stops, cws))
    return seed, net, rules, sdf, x0, y0, items


@dataclass
class MapPool:
    res: float
    seeds: list[int]
    nets: list[RoadNetwork]
    rules: list[MapRules]
    sdf_flat: np.ndarray
    map_off: np.ndarray
    map_w: np.ndarray
    map_h: np.ndarray
    map_x0: np.ndarray
    map_y0: np.ndarray
    route_flat: np.ndarray
    route_off: np.ndarray
    route_len: np.ndarray
    route_map: np.ndarray
    appr_tbl: np.ndarray        # (A, 5) toutes les approches de toutes les cartes
    appr_off: np.ndarray        # (n_maps,) indice de la 1re approche de chaque carte
    stop_tbl: np.ndarray        # (E, 6)
    stop_off: np.ndarray        # (n_routes,)
    stop_cnt: np.ndarray
    cw_tbl: np.ndarray          # (C, 6)
    cw_off: np.ndarray
    cw_cnt: np.ndarray
    cw_map_off: np.ndarray      # (n_maps,) indice global du 1er passage physique de chaque carte
    route_paths: list[list[int]] = field(default_factory=list)

    @property
    def n_maps(self) -> int:
        return len(self.nets)

    @property
    def n_routes(self) -> int:
        return len(self.route_off)

    def route(self, k: int) -> np.ndarray:
        o = self.route_off[k]
        return self.route_flat[o:o + self.route_len[k]]

    def stops(self, k: int) -> np.ndarray:
        return self.stop_tbl[self.stop_off[k]:self.stop_off[k] + self.stop_cnt[k]]

    def crosswalk_events(self, k: int) -> np.ndarray:
        return self.cw_tbl[self.cw_off[k]:self.cw_off[k] + self.cw_cnt[k]]

    def sdf(self, m: int) -> np.ndarray:
        o = self.map_off[m]
        return self.sdf_flat[o:o + self.map_w[m] * self.map_h[m]].reshape(self.map_h[m], self.map_w[m])

    def route_length_m(self, k: int) -> float:
        return float(self.route(k)[-1, RS])

    @classmethod
    def build(cls, seeds, kinds=("city", "countryside"), routes_per_map: int = 16, res: float = 0.5,
              cache_dir: Path | str | None = DEFAULT_CACHE, workers: int | None = None, verbose=True,
              priorities: bool = False):
        """priorities : routes prioritaires, stops et cédez le passage aux carrefours sans feux (mêmes cartes sinon)."""
        seeds = [int(s) for s in seeds]
        kinds = tuple(kinds)
        key = hashlib.sha1(repr((GEN_VERSION, seeds, kinds, routes_per_map, res) + (("prio2",) * priorities)).encode()).hexdigest()[:16]
        cache_file = Path(cache_dir) / f"pool_{key}.pkl" if cache_dir else None
        if cache_file and cache_file.exists():
            with open(cache_file, "rb") as f:
                return pickle.load(f)

        jobs = [(s, _kind_for_seed(s, kinds), routes_per_map, res, priorities) for s in seeds]
        workers = workers or min(8, os.cpu_count() or 1)
        if "fork" not in get_all_start_methods():                    # Windows : un seul processus, une fois pour toutes (cache)
            workers = 1
        if verbose:
            print(f"[MapPool] génération de {len(jobs)} cartes ({workers} processus)...", flush=True)
        if workers > 1 and len(jobs) > 1:
            # fork : pas besoin de garde __main__ dans les scripts ; la génération n'utilise pas torch
            with ProcessPoolExecutor(workers, mp_context=get_context("fork")) as ex:
                results = list(ex.map(_build_one, jobs, chunksize=1))
        else:
            results = [_build_one(j) for j in jobs]
        pool = cls.assemble(results, res)
        if cache_file:
            cache_file.parent.mkdir(parents=True, exist_ok=True)
            tmp = cache_file.with_suffix(f".{os.getpid()}.tmp")      # plusieurs processus peuvent construire le même cache
            with open(tmp, "wb") as f:
                pickle.dump(pool, f, protocol=pickle.HIGHEST_PROTOCOL)
            tmp.rename(cache_file)
        if verbose:
            mb = pool.sdf_flat.nbytes / 1e6
            print(f"[MapPool] {pool.n_maps} cartes, {pool.n_routes} itinéraires, {len(pool.appr_tbl)} entrées "
                  f"contrôlées, {sum(len(r.crosswalks) for r in pool.rules)} passages piétons, SDF {mb:.0f} Mo", flush=True)
        return pool

    @classmethod
    def assemble(cls, results, res: float):
        """Range des cartes déjà générées dans des tableaux plats. results : (graine, réseau, règles, SDF, x0, y0, itinéraires)."""
        nets, rules_l, sdfs, x0s, y0s, kept = [], [], [], [], [], []
        routes, route_map, paths = [], [], []
        appr_rows, appr_off = [], []
        stop_rows, stop_off, stop_cnt = [], [], []
        cw_rows, cw_off, cw_cnt, cw_map_off = [], [], [], []
        n_cw_phys = 0
        for seed, net, rules, sdf, x0, y0, items in results:
            if not items:
                continue
            m = len(nets)
            nets.append(net)
            rules_l.append(rules)
            sdfs.append(sdf)
            x0s.append(x0)
            y0s.append(y0)
            kept.append(seed)
            a_base = len(appr_rows)
            appr_off.append(a_base)
            cw_map_off.append(n_cw_phys)
            for a in rules.approaches:
                appr_rows.append([a.kind, a.cycle, a.offset, a.g0, a.g1])
            for p, route, stops, cws in items:
                routes.append(route)
                route_map.append(m)
                paths.append(p)
                stop_off.append(len(stop_rows))
                stop_cnt.append(len(stops))
                for s_line, a in stops:
                    i = min(int(round(s_line / ROUTE_STEP)), len(route) - 1)
                    stop_rows.append([s_line, rules.approaches[a].kind, a_base + a,
                                      route[i, RX], route[i, RY], route[i, RH]])
                cw_off.append(len(cw_rows))
                cw_cnt.append(len(cws))
                for s_cw, c in cws:
                    cw = rules.crosswalks[c]
                    cw_rows.append([s_cw, cw.x, cw.y, cw.heading, cw.half_len, n_cw_phys + c])
            n_cw_phys += len(rules.crosswalks)

        def arr(rows, ncol):
            return np.array(rows, np.float32).reshape(-1, ncol)

        sizes = np.array([s.size for s in sdfs])
        pool = cls(
            res=res, seeds=kept, nets=nets, rules=rules_l,
            sdf_flat=np.concatenate([s.ravel() for s in sdfs]),
            map_off=np.r_[0, np.cumsum(sizes)[:-1]].astype(np.int64),
            map_w=np.array([s.shape[1] for s in sdfs], np.int64),
            map_h=np.array([s.shape[0] for s in sdfs], np.int64),
            map_x0=np.array(x0s, np.float32), map_y0=np.array(y0s, np.float32),
            route_flat=np.concatenate(routes).astype(np.float32),
            route_off=np.r_[0, np.cumsum([len(r) for r in routes])[:-1]].astype(np.int64),
            route_len=np.array([len(r) for r in routes], np.int64),
            route_map=np.array(route_map, np.int64),
            appr_tbl=arr(appr_rows, 5), appr_off=np.array(appr_off, np.int64),
            stop_tbl=arr(stop_rows, 6), stop_off=np.array(stop_off, np.int64),
            stop_cnt=np.array(stop_cnt, np.int64),
            cw_tbl=arr(cw_rows, 6), cw_off=np.array(cw_off, np.int64), cw_cnt=np.array(cw_cnt, np.int64),
            cw_map_off=np.array(cw_map_off, np.int64),
            route_paths=paths,
        )
        assert pool.route_flat.shape[1] == ROUTE_COLS
        return pool
