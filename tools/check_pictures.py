"""Read the text and the codes in every picture that an upload would send, and list what Roblox's
moderation may take for a way off Roblox: web addresses, e-mail addresses, social networks,
phone numbers, QR codes and barcodes; and words for alcohol, tobacco, medicine and drugs.

    python tools/check_pictures.py [--port DIR] [--jobs N] [--text]

Roblox moderates the account that uploads, not only the file: one picture that it refuses can
suspend the account. tools/upload_assets.py uploads only pictures this check has read, and none
that it flagged, unless the port's configuration lists it as seen and harmless:

    "uploads": {"reviewed": ["textures/signs/billboard.png"]}

A picture that someone saw a problem in is held back by its name, or by a pattern of names:

    "uploads": {"held": ["textures/signs/bar_*.png"]}

The pictures are read from Studio's content folder, as an upload sends them; a picture cut into
pages (_pages/) is put together again first, so that no text is cut in two. Smaller sizes of a
picture (_surfaces/) and font pages are not read. What was read is kept in build/picture-check.json
by the SHA-256 of the picture's files, so only new and changed pictures are read again.

Needs Pillow, rapidocr-onnxruntime (text) and zxing-cpp (codes):
    python -m pip install pillow rapidocr-onnxruntime zxing-cpp
The reader misses small and fanciful lettering, and cannot tell what a picture shows: a glass of
beer has no words. Before an upload, also look through the pictures by eye.
--text also prints the text read in pictures that were not flagged, to look through by eye.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from concurrent.futures import ProcessPoolExecutor
from fnmatch import fnmatch
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import project  # noqa: E402
from assets import find_content_dir  # noqa: E402
from cloud_assets import required_paths  # noqa: E402
from fsutil import write_text  # noqa: E402

PAGE = re.compile(r"^_pages/(.*)\.(\d+)\.(\d+)\.png$")
SKIPPED = ("_meshes/", "_fonts/", "_surfaces/")
# Pixels: a picture smaller than this across holds no legible text; one larger than LARGEST is
# halved for the reader, and one smaller than SMALL doubled.
SMALLEST, SMALL, LARGEST = 48, 400, 2048
# Lowest confidence of the reader that counts as text.
CONFIDENCE = 0.6
OFF_ROBLOX = re.compile(
    r"(www|https?|\.(com|net|org|co|ru|uk|io|tv|gg|de|info|me|ly|xyz)\b|@|facebook|instagram|twitter|youtu|discord|"
    r"tiktok|twitch|snapchat|whatsapp|telegram|guilded|reddit|\bfb\b|\binsta\b)", re.I)
DRUGS = re.compile(
    r"(\b(drugs?|druggists?|beers?|wines?|liquors?|spirits|alcohol|whisk(e)?y|vodka|rum|gin|tequila|cocktails?|"
    r"ales?|lagers?|brewery|pubs?|bar|tavern|saloon|happy hour|cigar(ette)?s?|tobacco|smokes?|vapes?|vaping|"
    r"weed|cannabis|marijuana|420|pills?|pharmacy|medicines?|medicinal|dispensary)\b|21\s*\+)", re.I)
PHONE = re.compile(r"\d[\d \-().]{6,}\d")


def groups(port: project.Port) -> dict[str, list[tuple[str, int, int]]]:
    """Picture name -> its files in the content folder, with where each goes in the picture."""
    out: dict[str, list[tuple[str, int, int]]] = {}
    for path in required_paths(port):
        if path.startswith(SKIPPED) or not path.lower().endswith((".png", ".jpg", ".jpeg")):
            continue
        page = PAGE.match(path)
        if page:
            out.setdefault(page.group(1), []).append((path, int(page.group(2)), int(page.group(3))))
        else:
            out[path] = [(path, 0, 0)]
    return out


def digest(folder: Path, parts) -> str:
    h = hashlib.sha256()
    for path, x, y in sorted(parts):
        h.update(f"{path} {x} {y}\n".encode())
        h.update((folder / path).read_bytes())
    return h.hexdigest()


def flags(text: list[str], codes: list[str]) -> list[str]:
    out = [f"code: {c}" for c in codes]
    for line in text:
        if OFF_ROBLOX.search(line):
            out.append(f"address: {line}")
        elif DRUGS.search(line):
            out.append(f"alcohol or drugs: {line}")
        elif PHONE.search(line) and len(re.sub(r"\D", "", line)) >= 7:
            out.append(f"number: {line}")
    return out


_reader = None


def read(job):
    """(name, folder, parts) -> what the picture holds."""
    global _reader
    from PIL import Image
    import zxingcpp
    name, folder, parts = job
    tiles = [(Image.open(Path(folder) / p).convert("RGBA"), x, y) for p, x, y in parts]
    picture = Image.new("RGBA", (max(x + t.width for t, x, _ in tiles), max(y + t.height for t, _, y in tiles)))
    for tile, x, y in tiles:
        picture.paste(tile, (x, y))
    flat = Image.new("RGB", picture.size, (255, 255, 255))
    flat.paste(picture, mask=picture.getchannel("A"))
    found = zxingcpp.read_barcodes(flat)
    if not found and max(flat.size) < SMALL:
        found = zxingcpp.read_barcodes(flat.resize((flat.width * 3, flat.height * 3), Image.NEAREST))
    codes = [f"{c.format}: {c.text}" for c in found]
    text = []
    if min(flat.size) >= SMALLEST:
        if _reader is None:
            from rapidocr_onnxruntime import RapidOCR
            _reader = RapidOCR()
        view = flat
        if max(view.size) > LARGEST:
            view = view.resize((view.width // 2, view.height // 2), Image.LANCZOS)
        elif max(view.size) < SMALL:
            view = view.resize((view.width * 2, view.height * 2), Image.NEAREST)
        lines, _ = _reader(view)
        text = [t for _, t, c in (lines or []) if float(c) >= CONFIDENCE]
    return name, {"text": text, "codes": codes}


def reviewed(port: project.Port) -> set[str]:
    return set(port.config.get("uploads", {}).get("reviewed", []))


def holds(port: project.Port, name: str) -> bool:
    return any(fnmatch(name, pattern) for pattern in port.config.get("uploads", {}).get("held", []))


def load_report(port: project.Port) -> dict:
    path = port.build / "picture-check.json"
    report = json.loads(path.read_text(encoding="utf-8")) if path.is_file() else {}
    for entry in report.values(): # (judged by the rules of now, not of when it was read)
        entry["flags"] = flags(entry["text"], entry["codes"])
    return report


def blocked(port: project.Port, folder: Path) -> dict[str, str]:
    """Content path of each file that may not be uploaded -> why: the files of a picture that
    was not read, was flagged or is held, and its smaller sizes. For tools/upload_assets.py."""
    report, seen, out, held = load_report(port), reviewed(port), {}, {}
    for name, parts in groups(port).items():
        entry = report.get(digest(folder, parts))
        why = ("held (uploads.held)" if holds(port, name)
               else "not checked: run python tools/check_pictures.py" if entry is None
               else None if name in seen or not entry["flags"] else "flagged: " + "; ".join(entry["flags"]))
        if why:
            held[name] = why
            for path, _, _ in parts:
                out[path] = why
    surfaces = port.assets / "surfaces.json"
    for resource, entry in (json.loads(surfaces.read_text(encoding="utf-8")) if surfaces.is_file() else {}).items():
        name = resource.removeprefix("res://")
        why = held.get(name if name.lower().endswith(".png") else name + ".png")
        for path in entry["files"] if why else ():
            out[path] = why
    return out


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    project.add_argument(ap)
    ap.add_argument("--jobs", type=int, default=2, help="pictures read at once (each reader takes about 300 MB)")
    ap.add_argument("--text", action="store_true", help="also print the text of pictures that were not flagged")
    ap.add_argument("--content", help="Studio's content folder")
    args = ap.parse_args(argv)
    port = project.load(args.port)
    content = find_content_dir(args.content)
    if content is None:
        raise SystemExit("Roblox Studio's content folder not found: pass --content")
    folder = content / port.content
    pictures = groups(port)
    missing = [p for parts in pictures.values() for p, _, _ in parts if not (folder / p).is_file()]
    if missing:
        raise SystemExit(f"{len(missing)} files are not in {folder}, including {missing[0]}: run tools/assets.py")
    old, report = load_report(port), {}
    keys = {name: digest(folder, parts) for name, parts in pictures.items()}
    jobs = []
    for name, parts in pictures.items():
        if keys[name] in old:
            report[keys[name]] = old[keys[name]]
        else:
            jobs.append((name, str(folder), parts))
    print(f"Reading {len(jobs)} of {len(pictures)} pictures ({len(pictures) - len(jobs)} read before).", flush=True)
    out = port.build / "picture-check.json"

    def save():
        write_text(str(out), json.dumps(report, ensure_ascii=False, indent=1, sort_keys=True) + "\n")

    with ProcessPoolExecutor(max_workers=max(1, args.jobs)) as pool:
        for n, (name, held) in enumerate(pool.map(read, jobs, chunksize=4), 1):
            held["name"] = name
            held["flags"] = flags(held["text"], held["codes"])
            report[keys[name]] = held
            if n % 100 == 0:
                save()
                print(f"  {n}/{len(jobs)}", flush=True)
    save()
    seen = reviewed(port)
    flagged = sorted((e["name"], e["flags"]) for e in report.values() if e["flags"] and e["name"] in pictures)
    for name, why in flagged:
        print(f"{'seen ' if name in seen else 'FLAG '}{name}: {'; '.join(why)}")
    if args.text:
        for entry in sorted(report.values(), key=lambda e: e["name"]):
            if entry["text"] and not entry["flags"] and entry["name"] in pictures:
                print(f"text {entry['name']}: {' | '.join(entry['text'])}")
    left = [n for n, _ in flagged if n not in seen]
    print(f"{len(pictures)} pictures read: {len(left)} flagged, {len(flagged) - len(left)} reviewed. Report: {out}")
    return 1 if left else 0


if __name__ == "__main__":
    sys.exit(main())
