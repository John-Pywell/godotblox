"""The files a published build needs as Roblox assets, and the content map that names their
uploads.

A Studio build reads images and sounds from Studio's content folder (rbxasset://<content>/...,
copied there by assets.py). A published game cannot: every file has to be uploaded to Roblox,
and the game finds the upload through the ContentMap module that place.py builds from an asset
map, a JSON file that the game's owner keeps:

    { "art/coin.png": 1234567890,                  an image, sound or font page: its asset id
      "_pages/art/big.png.0.0.png": 1234567891,    one page of an image larger than 1024 px
      "sfx/hit.wav": {"id": 1234567892, "start": 0.125, "end": 0.61},   a region of a sound bank
      "sfx/low.wav": {"id": 1234567893, "start": 0, "end": 2, "rate": 0.5},   ... played at a rate
      "_meshes/0a1b2c.mesh": 1234567894,           the mesh of a model's surface (Mesh, not Model)
      "_surfaces/0a1b2c.png": 1234567895,          a picture on models, in one of its sizes
      "_skies/0a1b2c.png": 1234567896,             a side of a sky
      "art/blank.png": {"transparent": true} }     an image with no visible pixel: nothing to upload

    python tools/cloud_assets.py [--port DIR]               write build/asset-map.template.json
    python tools/cloud_assets.py --record-fonts MAP.json    remember which font pages were uploaded

Uploading is not done here.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import project  # noqa: E402
from fsutil import write_text  # noqa: E402

PAGE = 1024


def resource_paths(port: project.Port) -> dict[str, list[str]]:
    """res:// path of every image and sound -> the content paths the builds read for it."""
    images = json.loads((port.assets / "images.json").read_text(encoding="utf-8"))
    audio = json.loads((port.assets / "audio.json").read_text(encoding="utf-8"))
    paths = {}
    for resource, info in images.items():
        rel = resource.removeprefix("res://")
        if not rel.lower().endswith(".png"):
            rel += ".png"
        w, h = info["w"], info["h"]
        if max(w, h) <= PAGE:
            paths[resource] = [rel]
        else:
            step = info.get("page", PAGE)
            paths[resource] = [f"_pages/{rel}.{x}.{y}.png" for y in range(0, h, PAGE) for x in range(0, w, step)]
    for key in audio:
        paths[key] = [key.removeprefix("res://")]
    return paths


def required_paths(port: project.Port) -> list[str]:
    paths = {path for files in resource_paths(port).values() for path in files}
    paths.update("_fonts/" + p.name for p in (port.assets / "fonts").glob("*.png"))
    meshes, surfaces = port.assets / "meshes.json", port.assets / "surfaces.json"
    if meshes.is_file():
        held = json.loads(meshes.read_text(encoding="utf-8"))["meshes"]
        paths.update(f"_meshes/{name}.mesh" for files in held.values() for f in files for name in (f[0], *f[8:]))
    if surfaces.is_file():
        paths.update(name for entry in json.loads(surfaces.read_text(encoding="utf-8")).values() for name in entry["files"])
    skies = port.assets / "skies.json"
    if skies.is_file():
        paths.update(name for entry in json.loads(skies.read_text(encoding="utf-8")).values() for face, name in entry.items() if face != "light")
    return sorted(paths)


def font_pages_file(port: project.Port) -> Path:
    return port.dir / "font-pages.json"


def font_page_hashes(port: project.Port, ids: dict) -> dict:
    """SHA-256 of each generated font page, keyed by path, with its mapped asset id."""
    pages = {}
    for page in sorted((port.assets / "fonts").glob("*.png")):
        key = "_fonts/" + page.name
        pages[key] = {"id": str(ids.get(key, "")), "sha256": hashlib.sha256(page.read_bytes()).hexdigest()}
    return pages


def check_font_pages(port: project.Port, path: Path) -> None:
    """Glyph coordinates are generated with the pages. A page that differs from its upload
    (new text, or FreeType instead of Godot) draws the wrong letters, so refuse to build."""
    ids = json.loads(path.read_text(encoding="utf-8"))
    if not any(k.startswith("_fonts/") for k in ids):
        return
    record = font_pages_file(port)
    recorded = json.loads(record.read_text(encoding="utf-8")) if record.exists() else {}
    stale = [key for key, now in font_page_hashes(port, ids).items() if recorded.get(key) != now]
    if stale:
        raise ValueError(
            f"{len(stale)} font pages differ from their uploads, including {stale[0]}. "
            "Check the build used Godot 4.5 (set GODOTBLOX_GODOT). If the text changed, upload the "
            "new pages, map them, and run python tools/cloud_assets.py --record-fonts MAP.")


def manifest(port: project.Port, path: Path | None) -> str:
    """Source of the ContentMap module: content path -> rbxassetid:// URI, with the regions
    and rates of sounds. `return false` without an asset map (a Studio build)."""
    if not path:
        return "return false"
    ids = json.loads(Path(path).read_text(encoding="utf-8"))
    if not isinstance(ids, dict):
        raise ValueError("Asset map must contain paths mapped to Roblox asset IDs")
    required = required_paths(port)
    extra = sorted(k for k in ids if k not in set(required) and ids[k] not in ("", None))
    result, regions, rates, missing = [], [], [], []
    for key in [*required, *extra]:
        entry = ids.get(key, "")
        if entry == {"transparent": True} and key.endswith(".png"):
            result.append(f'[{json.dumps(key, ensure_ascii=False)}]="",')
            continue
        if isinstance(entry, dict):
            start, end = entry.get("start"), entry.get("end")
            if (key.lower().endswith((".png", ".jpg", ".mp4")) or type(start) not in (int, float)
                    or type(end) not in (int, float) or not 0 <= start < end <= 420):
                raise ValueError(f"Invalid audio region for {key}")
            regions.append(f'[{json.dumps(key, ensure_ascii=False)}]=NumberRange.new({start},{end}),')
            if "rate" in entry:
                rate = entry["rate"]
                if type(rate) not in (int, float) or not 0.25 <= rate <= 4:
                    raise ValueError(f"Invalid playback rate for {key}")
                rates.append(f'[{json.dumps(key, ensure_ascii=False)}]={rate},')
            entry = entry.get("id", "")
        value = str(entry)
        if not (value.isascii() and value.isdecimal() and 0 < int(value) < 2**63):
            missing.append(key)
        else:
            result.append(f'[{json.dumps(key, ensure_ascii=False)}]="rbxassetid://{value}",')
    if missing:
        raise ValueError(f"{len(missing)} missing or invalid Roblox asset IDs, including {missing[0]}")
    if rates:
        result.extend(["audioRates={", *rates, "},"])
    if regions:
        result.extend(["audioRegions={", *regions, "},"])
    return "return {\n" + "\n".join(result) + "\n}"


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    project.add_argument(ap)
    ap.add_argument("--record-fonts", type=Path, metavar="MAP",
                    help="record the font pages of this build as the ones uploaded under the ids of MAP")
    args = ap.parse_args(argv)
    port = project.load(args.port)
    if args.record_fonts:
        ids = json.loads(args.record_fonts.read_text(encoding="utf-8"))
        write_text(str(font_pages_file(port)), json.dumps(font_page_hashes(port, ids), indent=1) + "\n")
        print(f"Recorded uploaded font pages in {font_pages_file(port)}. Confirm each ID shows its page first.")
        return 0
    paths = required_paths(port)
    out = port.build / "asset-map.template.json"
    write_text(str(out), json.dumps(dict.fromkeys(paths, None), ensure_ascii=False, indent=2))
    print(f"Listed {len(paths)} assets in {out}. No files uploaded.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
