#!/usr/bin/env python3
r"""render_ref.py - draw test scenes in Godot and in the port, and compare the pictures.

    python tools/dev/render_ref.py [--port DIR] [--scenes DIR] [--no-godot] [--no-port] [name ...]

The test scenes are the .tscn files of <port>/tests/render (or --scenes DIR): small scenes
written for the purpose, which may use the game's textures, fonts, shaders and other resources by
their res:// paths. The .gd files next to them are scripts of the scenes, at res://rt/<name>.gd.
For each scene `name.tscn` the tool writes, next to the scenes,

    ref/name.png              the frame Godot draws
    gen/rt/name.tscn.luau     the scene converted for the Luau runtime (res://rt/name.tscn)
    gen/rt/name.gd.luau       the same for a script

and, under <port>/build/render_ref,

    port/name.png             the frame the port's software renderer draws
    diff/name.png             the pixels that differ, in white

followed by a line per scene with the share of differing pixels. A scene is drawn after three
frames, or after the number in its root node's `metadata/frames`.

Godot runs on a project of its own in build/render_ref/project: the test scenes as
res://rt/<name>.tscn, their scripts, copies of the files they refer to, and the game's [display], [rendering]
and [gui] settings. It has none of the game's autoloads or scripts unless a test scene asks for
one, and the game project itself is never opened. The window is as large as the game's viewport;
it has to be a real window, because Godot's headless display driver draws nothing.

    --no-godot   only convert the scenes and draw them in the port
    --no-port    only record Godot's frames
    --tolerance N   largest channel difference (0-255) that still counts as equal (default 0)
"""
from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import fsutil  # noqa: E402
import godot_api  # noqa: E402
import project  # noqa: E402
import run_headless  # noqa: E402
import tscn2lua  # noqa: E402

RUN_TSCN = """[gd_scene load_steps=2 format=3]

[ext_resource type="Script" path="res://run.gd" id="1"]

[node name="Run" type="Node"]
script = ExtResource("1")
"""

RUN_GD = """extends Node

func _ready():
	var args = OS.get_cmdline_user_args()
	var default_clear = RenderingServer.get_default_clear_color()
	DirAccess.make_dir_recursive_absolute("res://out")
	await get_tree().process_frame
	for path in args:
		var packed = load(path)
		if packed == null:
			print("FAILED to load ", path)
			continue
		var scene = packed.instantiate()
		add_child(scene)
		var frames = 3
		if scene.has_meta("frames"):
			frames = scene.get_meta("frames")
		for i in frames:
			await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var img = get_viewport().get_texture().get_image()
		img.convert(Image.FORMAT_RGBA8)
		img.save_png("res://out/" + path.get_file().get_basename() + ".png")
		print("rendered ", path)
		remove_child(scene)
		scene.free()
		RenderingServer.set_default_clear_color(default_clear)
		await get_tree().process_frame
	get_tree().quit()
"""

RES_PATH = re.compile(r'"res://([^"\n]+)"')
SECTION = r'(?ms)^\[%s\]\n.*?(?=^\[|\Z)'


def settings(port: project.Port) -> tuple[str, int, int]:
    """(project.godot text for the scratch project, viewport width, viewport height)"""
    game = (port.project / "project.godot").read_text(encoding="utf-8").replace("\r\n", "\n")
    parts = ["config_version=5\n", "[application]\n",
             f'config/name="{port.name.lower()}_render_ref"\nrun/main_scene="res://run.tscn"\n'
             f'config/features=PackedStringArray("{godot_api.GODOT_VERSION}")\n']
    for name in ("display", "gui", "rendering"):
        m = re.search(SECTION % name, game)
        if m:
            parts.append(m.group(0).rstrip("\n") + "\n")

    def number(key: str, default: int) -> int:
        m = re.search(rf'(?m)^window/size/{key}=(\d+)', game)
        return int(m.group(1)) if m else default

    return "\n".join(parts), number("viewport_width", 1152), number("viewport_height", 648)


def frames_of(text: str) -> int:
    m = re.search(r'(?m)^metadata/frames\s*=\s*(\d+)', text)
    return int(m.group(1)) if m else 3


def copy_closure(port: project.Port, scratch: Path, texts: list[str]) -> None:
    """Copy every project file that `texts` refer to, and what those files refer to in turn."""
    todo = [rel for text in texts for rel in RES_PATH.findall(text)]
    seen = set()
    while todo:
        rel = todo.pop()
        if rel in seen or rel.startswith("rt/") or rel in ("run.tscn", "run.gd"):
            continue
        seen.add(rel)
        src = port.source(rel)
        if not src.is_file():
            print("missing file", rel)
            continue
        dst = scratch / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        if not dst.is_file() or dst.stat().st_mtime < src.stat().st_mtime:
            shutil.copyfile(src, dst)
        sidecar = Path(str(src) + ".import")
        if sidecar.is_file() and not Path(str(dst) + ".import").is_file():
            shutil.copyfile(sidecar, str(dst) + ".import")
        if rel.endswith((".tscn", ".tres", ".gd", ".gdshader")):
            todo.extend(RES_PATH.findall(src.read_text(encoding="utf-8", errors="replace")))


def transpile(out: Path, generated: Path) -> None:
    """Convert the scripts of the test scenes, as part of the scratch project."""
    where = out / "scripts"
    where.mkdir(exist_ok=True)
    fsutil.write_if_changed(str(where / project.CONFIG_NAME),
                            '{"name": "RenderRef", "project": "../project", "files": "all"}\n')
    tool = project.TOOLKIT / "tools" / "gd2luau" / "gd2luau.py"
    done = subprocess.run([sys.executable, str(tool), "--port", str(where), "--out", str(generated), "--only", "rt/"],
                          capture_output=True, text=True, encoding="utf-8", errors="replace")
    if done.returncode != 0:
        raise SystemExit(f"transpiling the scripts of the test scenes failed:\n{done.stdout}{done.stderr}")


def compare(a: Path, b: Path, out: Path, tolerance: int) -> str:
    import numpy as np
    from PIL import Image
    x, y = Image.open(a).convert("RGB"), Image.open(b).convert("RGB")
    if x.size != y.size:
        return f"sizes differ: Godot {x.size[0]}x{x.size[1]}, port {y.size[0]}x{y.size[1]}"
    d = np.abs(np.asarray(x, dtype=np.int16) - np.asarray(y, dtype=np.int16)).max(axis=2)
    bad = d > tolerance
    out.parent.mkdir(parents=True, exist_ok=True)
    Image.fromarray((bad * 255).astype(np.uint8)).save(out)
    return f"{100 * bad.mean():6.2f}% of pixels differ (largest channel difference {int(d.max())})"


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="Draw test scenes in Godot and in the port, and compare the pictures.")
    project.add_argument(ap)
    ap.add_argument("names", nargs="*", help="scene names without .tscn (default: every scene)")
    ap.add_argument("--scenes", help="folder of test scenes (default: <port>/tests/render)")
    ap.add_argument("--no-godot", action="store_true")
    ap.add_argument("--no-port", action="store_true")
    ap.add_argument("--convert", action="store_true", help="only make <scenes>/gen, for tests that draw the scenes themselves")
    ap.add_argument("--tolerance", type=int, default=0)
    args = ap.parse_args(argv)
    port = project.load(args.port)
    tests = Path(args.scenes).resolve() if args.scenes else port.dir / "tests" / "render"
    scenes = {p.stem: p for p in sorted(tests.glob("*.tscn")) if not args.names or p.stem in args.names}
    if not scenes:
        raise SystemExit(f"no test scenes in {tests}")
    out = port.build / "render_ref"
    scratch = out / "project"
    (scratch / "rt").mkdir(parents=True, exist_ok=True)
    (tests / "gen" / "rt").mkdir(parents=True, exist_ok=True)

    text, width, height = settings(port)
    texts = {name: path.read_text(encoding="utf-8").replace("\r\n", "\n") for name, path in scenes.items()}
    fsutil.write_if_changed(str(scratch / "project.godot"), text)
    fsutil.write_if_changed(str(scratch / "run.tscn"), RUN_TSCN)
    fsutil.write_if_changed(str(scratch / "run.gd"), RUN_GD)
    for name, scene in texts.items():
        fsutil.write_if_changed(str(scratch / "rt" / (name + ".tscn")), scene)
        source = tscn2lua.convert_text(f"rt/{name}.tscn", scene)[0]
        fsutil.write_if_changed(str(tests / "gen" / "rt" / (name + ".tscn.luau")), source)
    scripts = {path.name: path.read_text(encoding="utf-8").replace("\r\n", "\n") for path in sorted(tests.glob("*.gd"))}
    for name, script in scripts.items():
        fsutil.write_if_changed(str(scratch / "rt" / name), script)
    copy_closure(port, scratch, [text, *texts.values(), *scripts.values()])
    if scripts and not args.no_port:
        transpile(out, tests / "gen")
    if args.convert:
        return 0

    failed = 0
    if not args.no_godot:
        exe = godot_api.find_godot()
        if exe is None:
            raise SystemExit(f"Godot {godot_api.GODOT_VERSION} not found. Set GODOTBLOX_GODOT to its console executable.")
        # A short path: Godot crashes when the files of its shader cache get names longer than Windows allows.
        home = Path(tempfile.mkdtemp(prefix="gdref"))
        for name in scenes:
            (scratch / "out" / (name + ".png")).unlink(missing_ok=True)
        godot_api.run_godot(exe, scratch, ["--import"], timeout=900)
        env = dict(os.environ, APPDATA=str(home), LOCALAPPDATA=str(home), XDG_DATA_HOME=str(home),
                   XDG_CONFIG_HOME=str(home), XDG_CACHE_HOME=str(home))
        command = [str(exe), "--path", str(scratch), "--resolution", f"{width}x{height}", "--position", "40,40",
                   "--", *(f"res://rt/{n}.tscn" for n in scenes)]
        done = subprocess.run(command, cwd=scratch, env=env, capture_output=True, text=True, encoding="utf-8",
                              errors="replace", timeout=900)
        shutil.rmtree(home, ignore_errors=True)
        for line in done.stdout.splitlines():
            if line.startswith("FAILED") or "ERROR" in line:
                print("godot:", line)
        (tests / "ref").mkdir(exist_ok=True)
        for name in scenes:
            src = scratch / "out" / (name + ".png")
            if src.is_file():
                shutil.copyfile(src, tests / "ref" / (name + ".png"))
            else:
                print("no Godot frame for", name)
                failed += 1
        if failed:
            print(done.stdout[-3000:], done.stderr[-3000:])

    if not args.no_port:
        for name, scene in texts.items():
            shot = out / "port" / (name + ".png")
            shot.parent.mkdir(parents=True, exist_ok=True)
            command = run_headless.command(port, [str(frames_of(scene)), "--quiet", "--no-autoloads", "--res",
                                                  str(tests / "gen"), "--scene", f"res://rt/{name}.tscn", "--shot", str(shot)])
            done = subprocess.run(command, cwd=port.dir, capture_output=True, text=True, encoding="utf-8", errors="replace")
            ref = tests / "ref" / (name + ".png")
            if done.returncode != 0 or not shot.is_file():
                print(f"{name}: the port drew nothing\n{done.stdout[-2000:]}{done.stderr[-2000:]}")
                failed += 1
            elif not ref.is_file():
                print(f"{name}: no reference frame (run without --no-godot)")
            else:
                result = compare(ref, shot, out / "diff" / (name + ".png"), args.tolerance)
                print(f"{name}: {result}")
                if not result.lstrip().startswith("0.00%"):
                    failed += 1
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
