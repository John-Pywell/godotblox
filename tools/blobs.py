"""The long arrays of the models (generated/models/**/*.bin), as the place holds them.

    python tools/blobs.py [--port DIR]

Each is compressed (zstd), and tools/place.py puts it into the place as text values (base64) that
the runtime reads when a resource is loaded or a script asks for a mesh's arrays
(src/roblox/Place.luau). Every player downloads them, and most games only draw most of their
models, so "meshes" of godotblox.json says which meshes to leave out:

    "drawn": ["models/city.blend", "models/hills/"]   models whose meshes' arrays no script reads
    "read": ["water_*"]                                but these are, by the names of their materials

A script that does read the arrays of one that was left out raises an error that names it, in a
headless run as on Roblox.

The pixels of pictures go the same way, as RGBA bytes: Roblox gives a client those of its own
images only after a wait, and a server not at all. "images": {"read": [...]} of godotblox.json
lists the files and folders ("ui/icons/") of the pictures that scripts read (Texture2D.get_image,
Image.load); a script that reads another gets a warning that names it.

    generated/blobs/<path>.zst   one of them (<path of a picture>.rgba.zst)
    generated/blobs/left_out.json  the res paths of the ones left out
    generated/pictures/<path>.rgba  the pixels of a picture, for headless runs
"""
import fnmatch
import json
import os
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import project  # noqa: E402
from assets_meshes import described  # noqa: E402
from fsutil import write_text  # noqa: E402

PACK = Path(__file__).resolve().parent / "blobs_pack.luau"
MESH = re.compile(r"\.mesh\d+$")


def left_out(port: project.Port) -> set[str]:
    config = port.config.get("meshes") or {}
    drawn = project._prefixes(config.get("drawn"), "meshes.drawn")
    read = config.get("read") or []
    out = set()
    for text in port.models.rglob("*.t*"):
        rel = text.relative_to(port.models).as_posix()
        if text.suffix not in (".tscn", ".tres") or not project._matches(rel[:-5], drawn):
            continue

        def resource(path: str):
            for file in (port.models / (path + ".tres"), port.source(path)) if path else ():
                if file.is_file():
                    return file.read_text(encoding="utf-8", errors="replace")
            return None

        for data, surfaces in described(text.read_text(encoding="utf-8"), resource).items():
            names = [surface["material"]["name"] or "" for surface in surfaces if surface["material"]]
            if not any(fnmatch.fnmatchcase(name, pattern) for name in names for pattern in read):
                out.add(data)
    return out


def pictures(port: project.Port) -> dict[str, Path]:
    """The pictures whose pixels scripts read: res path -> file."""
    wanted = project._prefixes((port.config.get("images") or {}).get("read"), "images.read")
    listed = port.assets / "images.json"
    if not wanted or not listed.is_file():
        return {}
    out = {}
    for path, entry in json.loads(listed.read_text(encoding="utf-8")).items():
        rel = path.removeprefix("res://")
        if project._matches(rel, wanted):
            out[path] = port.dir / entry["file"] if "file" in entry else port.source(rel)
    return out


def pack(jobs: list, folder: Path) -> None:
    """Compresses them, in as many processes as there are cores to spare."""
    jobs = sorted(jobs, key=lambda job: -Path(job[0]).stat().st_size)
    count = min(max((os.cpu_count() or 2) // 2, 1), len(jobs))
    running = []
    for i in range(count):
        listed = folder / f"_jobs{i}.json"
        listed.write_text(json.dumps(jobs[i::count]), encoding="utf-8")
        running.append((listed, subprocess.Popen([str(project.exe("lune")), "run", str(PACK), "--", listed.as_posix()])))
    failed = [process.wait() for _, process in running]
    for listed, _ in running:
        listed.unlink()
    if any(failed):
        raise SystemExit("blobs: packing failed")


def main(argv=None) -> int:
    port, _ = project.split_argv(sys.argv[1:] if argv is None else argv)
    port = project.load(port)
    folder = port.generated / "blobs"
    folder.mkdir(parents=True, exist_ok=True)
    without = left_out(port)
    jobs, kept = [], set()
    for file in sorted(port.models.rglob("*.bin")):
        rel = file.relative_to(port.models).as_posix()[:-4]
        if rel in without:
            continue
        target = folder / (rel + ".zst")
        kept.add(target)
        if not target.is_file() or target.stat().st_mtime < max(file.stat().st_mtime, PACK.stat().st_mtime):
            target.parent.mkdir(parents=True, exist_ok=True)
            jobs.append([str(file), str(target)])
    shown = pictures(port)
    for path, file in shown.items():
        pixels = port.generated / "pictures" / (path.removeprefix("res://") + ".rgba")
        target = folder / (path.removeprefix("res://") + ".rgba.zst")
        kept |= {pixels, target}
        if not pixels.is_file() or pixels.stat().st_mtime < file.stat().st_mtime:
            from PIL import Image
            pixels.parent.mkdir(parents=True, exist_ok=True)
            with Image.open(file) as picture:
                pixels.write_bytes(picture.convert("RGBA").tobytes())
        if not target.is_file() or target.stat().st_mtime < max(pixels.stat().st_mtime, PACK.stat().st_mtime):
            target.parent.mkdir(parents=True, exist_ok=True)
            jobs.append([str(pixels), str(target)])
    for file in (*folder.rglob("*.zst"), *(port.generated / "pictures").rglob("*.rgba")):
        if file not in kept:
            file.unlink()
    pack(jobs, folder)
    write_text(str(folder / "left_out.json"), json.dumps(sorted("res://" + rel for rel in without), ensure_ascii=False))
    size = sum(file.stat().st_size for file in kept if file.suffix == ".zst")
    print(f"blobs: {len(kept) - 2 * len(shown)} arrays, {size / 1e6:.1f} MB ({len(jobs)} packed now), {len(without)} meshes left out, {len(shown)} pictures")
    return 0


if __name__ == "__main__":
    sys.exit(main())
