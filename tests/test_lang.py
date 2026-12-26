"""Traduction du launcher : tout texte français affiché a sa version anglaise dans viewer/scripts/lang.gd."""
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "viewer" / "scripts"
STRING = r'"(?:[^"\\]|\\.)*"'
FRENCH = re.compile(r"[àâçéèêëîïôùûœÀÂÇÉÈÊÎÔŒ«]")
# jamais affichés à l'écran : console, nom de fichier, nom de la langue elle-même
IGNORED = {"Français", "Épisode introuvable : ", "%s/%04d-%02d-%02d_%02d-%02d_%s_n°_%d.json", " n° ", "Pont, chaussée", "Culées"}


def table() -> dict:
    src = (SCRIPTS / "lang.gd").read_text(encoding="utf-8")
    body = src.split("const EN := {", 1)[1].split("\n}", 1)[0]
    pairs = re.findall(rf"({STRING})\s*:\s*({STRING})", body)
    keys = [json.loads(k) for k, _ in pairs]
    assert len(keys) == len(set(keys)), "clé en double"
    return {json.loads(k): json.loads(v) for k, v in pairs}


def strings(path: Path):
    """Textes d'un script, sans les commentaires ni ce qui part dans la console."""
    for line in path.read_text(encoding="utf-8").splitlines():
        if re.match(r"\s*(#|print\()", line):
            continue
        for m in re.finditer(rf"{STRING}|#.*", line):
            if m[0].startswith("#"):
                break
            yield line, json.loads(m[0]) if "\\" in m[0] else m[0][1:-1]


def test_every_french_text_has_a_translation():
    en, missing = table(), []
    for path in sorted(SCRIPTS.glob("*.gd")):
        if path.name in ("lang.gd", "buildings.gd", "truck_factory.gd", "highway_builder.gd"):      # enseignes et panneaux du décor
            continue
        for line, txt in strings(path):
            if FRENCH.search(txt) and txt not in en and txt not in IGNORED:
                missing.append(f"{path.name} : {txt}")
        code = path.read_text(encoding="utf-8")
        missing += [f"{path.name} : {k}" for k in re.findall(r'\btr\("((?:[^"\\]|\\.)*)"\)', code) if json.loads(f'"{k}"') not in en]
    assert not missing, "\n".join(missing)


def test_messages_from_the_simulation_are_translated():
    en = table()
    for name in ("engine.py", "highway.py", "ride.py"):
        src = (ROOT / "src/autodrive/live" / name).read_text(encoding="utf-8")
        for txt in re.findall(r'(?:return|else)\s[^"\n]*?"([A-Z][^"]* [^"]*)"', src):
            assert txt in en, f"{name} : {txt}"
    for spec in (ROOT / "runs").glob("*/cerveau.json"):
        for g in json.loads(spec.read_text(encoding="utf-8"))["groups"]:
            assert g["label"] in en, f"{spec} : {g['label']}"


def test_translations_keep_the_same_values():
    for fr, english in table().items():
        assert re.findall(r"%[\d.]*[dfs]", fr) == re.findall(r"%[\d.]*[dfs]", english), fr
        assert not re.search(r"[àâçéèêëîïôùûœ«»]", english), english
