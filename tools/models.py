#!/usr/bin/env python3
"""models.py - export a game's imported models through Godot and convert them for the runtime.

    python tools/models.py [--port DIR] [--force] [--godot PATH] [models ...]

A model is a file that Godot imports as a scene or a mesh (.blend .glb .gltf .fbx .dae .obj),
a scene or resource in Godot's binary format (.scn .res), or a text resource (.tres) that
stores the surfaces of a mesh, which are in Godot's own packing. The runtime reads none of
these, so Godot reads them at build time: `models_export.gd` (same folder) runs in the game's project,
loads each model as the game would, and saves it as a text scene or resource with the arrays of
its meshes beside it. Those are converted like the project's own text scenes.

    <port>/generated/models/<rel>.tscn | .tres    the model as Godot saved it
    <port>/generated/models/<rel>.mesh<N>.bin     the arrays of its mesh N
    <port>/generated/models/<rel>.image<N>.png    picture N that the model holds (not a file of the project)
    <port>/generated/models/<rel>.data<N>.bin     another long array of it (a collision shape's faces)
    <port>/generated/models/<rel>.done.json       what the export of it came to
    <port>/generated/models/_stamps.json          rel -> what the model was when it was exported
    <port>/generated/models/_seen.json            this machine's note of which files it has read
    <port>/generated/res/<rel>.luau               the scene or resource (tscn2lua.py's format)

The .bin files are read as they are by a headless run (`Platform.loadBlob`); a place gets the
ones it needs from tools/place.py.

A picture inside a model is to the game the file res://<rel>.image<N>.png: `Port.files` lists
it and `Port.source` finds it, so the asset build treats it like the project's own pictures.

A model is exported again only when its content, that of its `.import` file, that of a file
it names (the material library of an .obj, the buffers of a .gltf) or the export script changed,
so a build with nothing new does not start Godot, and neither does one on another checkout that
has the folder of an earlier export. Godot must have imported the project before (its
`.godot/imported` folder: open the project in the editor once, or run `godot --headless
--import`); a `.blend` file can only be imported on a machine that has Blender. The export reads
that import, so a model whose import was made from an earlier content of the file is reported
and keeps the export it has until Godot has imported it again.

The export starts Godot on the game's project, as running one of the game's own scripts does:
the project's autoloads start too. Its user data folder is a temporary one, so nothing the game
saves is read or written. Nothing in the project is written by the export.

Named models (res-relative paths) are exported whether they changed or not.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
import tempfile
import urllib.parse
from pathlib import Path

sys.dont_write_bytecode = True
TOOLS = Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS))
import fsutil  # noqa: E402
import godot_api  # noqa: E402
import project  # noqa: E402
import tscn2lua  # noqa: E402

# Files Godot imports as a scene or mesh, and its binary scenes and resources.
EXTENSIONS = (".blend", ".glb", ".gltf", ".fbx", ".dae", ".obj", ".scn", ".res")
EXPORT_SCRIPT = TOOLS / "models_export.gd"
# What follows a model's name in the names of the files that hold its meshes, pictures and other arrays.
MADE = re.compile(r"\.(mesh\d+\.bin|data\d+\.bin|image\d+\.png)")
IMPORT_HOW = ": open the project in the Godot editor, or run `godot --headless --import` in it, then build again"
# Models given to one run of Godot: one that makes Godot stop costs at most the rest of its batch.
BATCH = 40
# Seconds one batch may take.
BATCH_TIMEOUT = 1800


def models_of(port) -> list[str]:
    return sorted([rel for rel in port.files() if rel.lower().endswith(EXTENSIONS)] + port.mesh_resources())


def tool_stamp() -> str:
    """Changes when the export does: a model is exported again."""
    return hashlib.sha1(EXPORT_SCRIPT.read_bytes().replace(b"\r\n", b"\n")).hexdigest()[:12]


def named_by(source: Path) -> list[Path]:
    """The files beside a model that it takes content from by name."""
    names: list[str] = []
    try:
        if source.suffix.lower() == ".obj":
            for line in source.read_text(encoding="utf-8", errors="replace").splitlines():
                if line.startswith("mtllib "):
                    names.append(line[len("mtllib "):].strip())
        elif source.suffix.lower() == ".gltf":
            for buffer in json.loads(source.read_text(encoding="utf-8")).get("buffers", []):
                uri = buffer.get("uri", "")
                if uri and not uri.startswith("data:"):
                    names.append(urllib.parse.unquote(uri))
    except (OSError, ValueError):
        pass
    return [source.parent / name for name in names]


def files_of(port, rel: str) -> list[Path]:
    """The files whose content decides what the export of a model is."""
    source = port.source(rel)
    return [source, Path(str(source) + ".import"), *named_by(source)]


def seen_of(files: list[Path]) -> str:
    """The sizes and times of `files`: while they stay, so does the content."""
    parts = []
    for path in files:
        try:
            st = path.stat()
            parts.append(f"{st.st_size}:{st.st_mtime_ns}")
        except OSError:
            parts.append("-")
    return " ".join(parts)


def stamp_of(files: list[Path], tool: str) -> str:
    """What a model is: the content of `files`, and the export that reads them."""
    digest = hashlib.sha1(tool.encode())
    for path in files:
        digest.update(b"\0")
        try:
            with path.open("rb") as f:
                for chunk in iter(lambda: f.read(1 << 20), b""):
                    digest.update(chunk)
        except OSError:
            digest.update(b"-")
    return digest.hexdigest()


def stamps_of(port, rels: list[str], seen_file: Path) -> dict[str, str]:
    """rel -> stamp of every model. A file is read only when its size or time is not the one
    `seen_file` has from the last build."""
    try:
        seen = json.loads(seen_file.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        seen = {}
    tool = tool_stamp()
    now, kept = {}, {}
    for rel in rels:
        files = files_of(port, rel)
        look = tool + " " + seen_of(files)
        before = seen.get(rel)
        now[rel] = before[1] if isinstance(before, list) and before[0] == look else stamp_of(files, tool)
        kept[rel] = [look, now[rel]]
    fsutil.write_if_changed(str(seen_file), json.dumps(kept, indent=1, sort_keys=True) + "\n")
    return now


def import_fault(port, rel: str) -> str | None:
    """What is wrong with Godot's import of a model, which is what the export reads: nothing
    (None), or that it is missing or was made from an earlier content of the file."""
    source = port.source(rel)
    try:
        settings = Path(str(source) + ".import").read_text(encoding="utf-8")
    except OSError:
        return None  # a file that Godot loads as it is
    found = re.search(r'^path="res://(\.godot/imported/[^"]+)"', settings, re.M)
    if found is None:
        return None
    try:
        record = (port.project / found.group(1)).with_suffix(".md5").read_text(encoding="utf-8")
    except OSError:
        return "Godot has not imported it" + IMPORT_HOW
    made_from = re.search(r'^source_md5="([0-9a-f]+)"', record, re.M)
    if made_from is None or made_from.group(1) != hashlib.md5(source.read_bytes()).hexdigest():
        return "Godot's import of it is of an earlier content of the file" + IMPORT_HOW
    return None


def done_of(out: Path, rel: str) -> dict | None:
    try:
        return json.loads((out / (rel + ".done.json")).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def clear(out: Path, rel: str) -> None:
    """Remove what an earlier export of a model left."""
    folder = (out / rel).parent
    if folder.is_dir():
        name = Path(rel).name
        for path in folder.iterdir():
            if path.is_file() and (path.name in (name + ".tscn", name + ".tres", name + ".done.json")
                                   or MADE.fullmatch(path.name[len(name):] if path.name.startswith(name) else "")):
                path.unlink()


def run_batch(exe: Path, port, out: Path, rels: list[str], home: Path) -> str:
    """Export `rels` with one run of Godot. Returns what Godot printed."""
    jobs = home / "jobs.json"
    jobs.write_text(json.dumps({"out": out.as_posix(), "models": rels}), encoding="utf-8")
    try:
        done = godot_api.run_godot(exe, port.project, ["-s", str(EXPORT_SCRIPT), "--", str(jobs)],
                                   timeout=BATCH_TIMEOUT, home=home / "home")
        return done.stdout + done.stderr
    except subprocess.TimeoutExpired as late:
        return f"Godot was stopped after {BATCH_TIMEOUT} s\n{late.stdout or ''}{late.stderr or ''}"


def export(exe: Path, port, out: Path, rels: list[str]) -> dict[str, str]:
    """Export every model of `rels`; returns rel -> error for those that failed."""
    errors = {}
    left = list(rels)
    for rel in left:
        clear(out, rel)
    with tempfile.TemporaryDirectory(prefix="godotblox_models_") as tmp:
        while left:
            batch, left = left[:BATCH], left[BATCH:]
            printed = run_batch(exe, port, out, batch, Path(tmp))
            for i, rel in enumerate(batch):
                done = done_of(out, rel)
                if done is None:
                    # Godot stopped on this one: the models after it in the batch get another run
                    errors[rel] = "Godot stopped while it exported this model:\n" + printed[-1500:]
                    left = batch[i + 1:] + left
                    break
                if "error" in done:
                    errors[rel] = str(done["error"])
            print(f"models: {len(rels) - len(left)}/{len(rels)} exported", flush=True)
    return errors


def convert(port, out: Path, rel: str, quiet: bool) -> tuple[int, int]:
    """Write the runtime's module of an exported model. Returns (modules written, bytes of its arrays)."""
    text_file = next((p for p in (out / (rel + ".tscn"), out / (rel + ".tres")) if p.is_file()), None)
    if text_file is None:
        raise RuntimeError("the export left no scene or resource")
    source, _stats, enc = tscn2lua.convert_text(rel, tscn2lua.gt.decode_text(text_file.read_bytes()))
    if not quiet:
        for warning in enc.warnings:
            print(f"models: {rel}: {warning}", file=sys.stderr)
    written = int(fsutil.write_if_changed(tscn2lua.out_path_for(str(port.res), rel), source))
    name = Path(rel).name
    array_bytes = sum(path.stat().st_size for path in (out / rel).parent.glob(name.replace("[", "[[]") + ".*.bin")
                      if MADE.fullmatch(path.name[len(name):]))
    return written, array_bytes


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    project.add_argument(ap)
    ap.add_argument("models", nargs="*", help="res-relative models to export again (default: those that changed)")
    ap.add_argument("--force", action="store_true", help="export every model again")
    ap.add_argument("--godot", help="Godot console executable (default: $GODOTBLOX_GODOT, then the usual folders)")
    ap.add_argument("-q", "--quiet", action="store_true", help="do not print the converter's warnings")
    args = ap.parse_args(argv)
    port = project.load(args.port)
    out = port.models
    out.mkdir(parents=True, exist_ok=True)
    stamps_file = out / "_stamps.json"
    try:
        stamps = json.loads(stamps_file.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        stamps = {}
    rels = models_of(port)
    named = {tscn2lua.normalize_arg(m, str(port.project)) for m in args.models}
    unknown = named - set(rels)
    if unknown:
        print("models: not a model of this port: " + ", ".join(sorted(unknown)), file=sys.stderr)
        return 1
    now = stamps_of(port, rels, out / "_seen.json")
    stale = [rel for rel in rels if args.force or rel in named or stamps.get(rel) != now[rel] or done_of(out, rel) is None]
    errors: dict[str, str] = {}
    if stale:
        exe = godot_api.find_godot(args.godot)
        if exe is None:
            print(f"models: Godot {project.GODOT_VERSION} not found (set GODOTBLOX_GODOT): {len(stale)} models that "
                  "are new or changed are not exported, and the game loads nothing for them", file=sys.stderr)
            stale = []
        elif not (port.project / ".godot" / "imported").is_dir():
            print(f"models: {port.project} has no .godot/imported folder: open the project in the Godot editor "
                  "once, or run `godot --headless --import` in it, then build again", file=sys.stderr)
            return 1
        else:
            # (a model whose import is behind keeps the export it has, and is asked about again next time)
            for rel in stale:
                fault = import_fault(port, rel)
                if fault:
                    errors[rel] = fault
            stale = [rel for rel in stale if rel not in errors]
            errors.update(export(exe, port, out, stale))
            for rel in stale:
                if rel in errors:
                    stamps.pop(rel, None)
                else:
                    stamps[rel] = now[rel]
    for rel in list(stamps):
        if rel not in now:
            clear(out, rel)
            del stamps[rel]
    fsutil.write_if_changed(str(stamps_file), json.dumps(stamps, indent=1, sort_keys=True) + "\n")

    written = mesh_bytes = converted = 0
    for rel in rels:
        done = done_of(out, rel)
        if done is None or "error" in done:
            continue
        try:
            modules, size = convert(port, out, rel, args.quiet)
        except Exception as e:  # noqa: BLE001 - one bad model must not stop the build
            errors[rel] = f"{type(e).__name__}: {e}"
            continue
        converted += 1
        written += modules
        mesh_bytes += size
        for warning in done.get("warnings", []):
            if not args.quiet:
                print(f"models: {rel}: {warning}", file=sys.stderr)
    for rel, error in sorted(errors.items()):
        print(f"models: {rel}: {error}", file=sys.stderr)
    print(f"models: {converted} of {len(rels)} models ({len(stale)} exported now, {written} modules written, "
          f"{mesh_bytes / 1048576:.1f} MB of arrays), {len(errors)} errors")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
