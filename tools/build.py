"""Build a game's port from its Godot project: scripts, scenes, file list, class table,
assets and the place file.

    python tools/build.py [--port DIR]
        --no-assets     skip images, audio and fonts (nothing of those changed)
        --no-place      stop before the place file (enough for headless runs and tests)
        --no-copy       do not copy assets into Roblox Studio's content folder
        --assets MAP    build the place for publishing, with uploaded assets (see cloud_assets.py)

Every step only rewrites the outputs that changed. The steps, each a tool that also runs on
its own with --port:

    models.py            imported models, through Godot -> generated/models/, generated/res/**/*.luau
    gd2luau/gd2luau.py   .gd -> generated/res/**/*.gd.luau, _index.luau, _report.json
    tscn2lua.py          .tscn, .tres, project.godot -> generated/res/**/*.luau
    gen_files.py         the res:// tree -> generated/res/_files.luau
    gen_natives.py       the Godot classes in use -> generated/res/_natives.luau
    assets.py all        generated/assets/, copies in Studio's content folder
    place.py             build/<Name>.rbxlx
"""
from __future__ import annotations

import argparse
import subprocess
import sys
from pathlib import Path

sys.dont_write_bytecode = True
TOOLS = Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS))
import godot_api  # noqa: E402
import project  # noqa: E402


def run(tool: str, *args: str) -> None:
    subprocess.run([sys.executable, str(TOOLS / tool), *args], check=True)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    project.add_argument(ap)
    ap.add_argument("--no-assets", action="store_true")
    ap.add_argument("--no-place", action="store_true")
    ap.add_argument("--no-copy", action="store_true")
    ap.add_argument("--assets", type=Path)
    args = ap.parse_args(argv)
    port = project.load(args.port)
    where = ("--port", str(port.dir))
    # (a model that Godot cannot export is reported; the rest of the game is still built)
    models_failed = subprocess.run([sys.executable, str(TOOLS / "models.py"), *where, "--quiet"]).returncode != 0
    run("blobs.py", *where)
    run("gd2luau/gd2luau.py", *where)
    run("tscn2lua.py", *where)
    run("gen_files.py", *where)
    run("gen_translations.py", *where)
    if godot_api.find_godot() or (godot_api.CACHE / "instances.json").is_file():
        run("gen_natives.py", *where)
    else:
        print("build: Godot 4.5 not found (set GODOTBLOX_GODOT): the game runs with the runtime's own "
              "class table, which lacks the property defaults of other classes it uses")
    if not args.no_assets:
        run("assets.py", "all", *where, "--no-preview", *(["--no-copy"] if args.no_copy else []))
    if not args.no_place:
        run("place.py", *where, *(["--assets", str(args.assets)] if args.assets else []))
    if models_failed:
        print("build: not every model was exported (models.py's lines, first in this output)", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
