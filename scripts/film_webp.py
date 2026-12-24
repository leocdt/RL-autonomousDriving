"""Assemble des films de Godot (.avi) en une animation .webp pour le README.

    tools/godot --disable-vsync --path viewer --write-movie a.avi --fixed-fps 20 -- --episode=... --start=10 --end=20 --quit-at-end
    python scripts/film_webp.py docs/images/anim.webp a.avi [b.avi ...] [--step 4] [--quality 45] [--width 760] [--skip 4]
"""
import argparse
import io
import struct
from pathlib import Path

from PIL import Image


def frames(path: str) -> list[bytes]:
    """Images JPEG d'un .avi écrit par Godot."""
    raw = Path(path).read_bytes()
    out, i = [], raw.index(b"movi") + 4
    while i + 8 <= len(raw):
        tag, n = raw[i:i + 4], struct.unpack("<I", raw[i + 4:i + 8])[0]
        if tag[2:] not in (b"dc", b"db", b"wb"):
            break
        if tag[2:] != b"wb" and n:
            out.append(raw[i + 8:i + 8 + n])
        i += 8 + n + (n & 1)
    return out


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("out")
    ap.add_argument("films", nargs="+")
    ap.add_argument("--step", type=int, default=4)
    ap.add_argument("--quality", type=int, default=45)
    ap.add_argument("--width", type=int, default=760)
    ap.add_argument("--skip", type=int, default=4, help="premières images de chaque film à jeter")
    a = ap.parse_args()
    ims, ms = [], []
    for film in a.films:
        part = [Image.open(io.BytesIO(b)).convert("RGB") for b in frames(film)[a.skip::a.step]]
        ims += [p.resize((a.width, a.width * p.height // p.width), Image.LANCZOS) for p in part]
        ms += [100] * (len(part) - 1) + [700]
    ims[0].save(a.out, save_all=True, append_images=ims[1:], duration=ms, loop=0, quality=a.quality, method=4)
    print(f"{len(ims)} images, {Path(a.out).stat().st_size // 1024} ko")
