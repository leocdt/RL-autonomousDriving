"""Combien de calculs lancer en parallèle sans remplir la mémoire (un débordement tue d'autres programmes de la machine)."""
from pathlib import Path


def available_gb() -> float:
    try:
        line = next(q for q in Path("/proc/meminfo").read_text().splitlines() if q.startswith("MemAvailable"))
        return int(line.split()[1]) / 1048576
    except (OSError, StopIteration):                # pas Linux : on ne sait pas
        return 1e9


def workers(wanted: int, gb_each: float, keep_gb: float = 4.0) -> int:
    """Au plus `wanted` processus de `gb_each` Go, en laissant `keep_gb` Go au reste de la machine."""
    n = max(1, min(wanted, int((available_gb() - keep_gb) / gb_each)))
    if n < wanted:
        print(f"mémoire : {n} processus au lieu de {wanted}")
    return n
