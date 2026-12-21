#!/usr/bin/env python3
"""Record the reference data of the tests by running their GDScript drivers in Godot.

	python tests/make_refs.py [--godot <console executable>] [suite ...]

Suites (default: all):
	input      tests/input/ref: key names and event texts, the builtin input map, the input map of
	           the fixture project (tests/input/project), a scripted input sequence, and the
	           fixture's project.godot converted by tools/tscn2lua.py
	files      tests/files/ref/json_ref.json
	physics    tests/physics/ref/physics_ref.json, from ref/scenarios.json
	animation  tests/animation/ref/anim_ref.json, from ref/scenarios.json
	           (written by ref/make_scenarios.py)
	astar      tests/astar/ref/astar_ref.json
	geometry2d, geometry3d  tests/<suite>/ref: the functions of the singleton
	noise      tests/noise/ref: the numbers of FastNoiseLite, and its pictures
	audio3d    tests/audio3d/ref/audio3d_ref.json: what the loudspeakers get of 3D players
	tween      tests/tween/ref/tween_ref.json
	node3d     tests/node3d/ref/node3d_ref.json
	math       tests/math/ref/math_ref.json: the 3D value types
	render3d   tests/render3d/ref/swarm_ref.json: where the particles of CPUParticles3D are; and
	           sprite_ref.json: the rectangles of Sprite3D, from a window
	bytes      tests/bytes/ref: the PackedByteArray methods, and StreamPeerBuffer
	regex      tests/regex/ref/regex_ref.json: RegEx
	random     tests/random/ref/random_ref.json: RandomNumberGenerator and the global random functions
	resources3d  tests/resources3d/ref: one file per scenario script of tests/resources3d/project
	physics3d  tests/physics3d/ref: one file per scenario script of tests/physics3d/project, and one
	           in ref/jolt with the same script run on Jolt Physics
	ui         tests/ui/ref/<name>_ref.json, from the cases of tests/ui/project (UI_CASES)
	gd2luau    tests/gd2luau/ref/cases_ref.json: what `cases()` of the scripts named in LANGUAGE_CASES
	           answers
	skies      tests/models/ref/skies_ref.json: the skies of tests/models/project/skies.tscn, drawn in a window
	models     tests/models/ref/models_ref.json, the binary scene tests/models/project/yard.scn
	           (ref/make_yard.gd), and the export of the models of tests/models/project that
	           tools/models.py makes (tests/models/port/generated/models)

Every driver runs in a new project in a temporary folder, which also holds Godot's user data.
Godot never runs on a game project. The models suite alone runs Godot where its project is,
tests/models/project: Godot imports the models into the project's `.godot` folder.
"""
from __future__ import annotations

import argparse
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

TESTS = Path(__file__).resolve().parent
sys.path.insert(0, str(TESTS.parent / "tools"))

import godot_api  # noqa: E402
import tscn2lua  # noqa: E402

QUIET = "\n[debug]\n\nfile_logging/enable_file_logging=false\nfile_logging/enable_file_logging.pc=false\n"
BARE = 'config_version=5\n\n[application]\n\nconfig/name="{name}"\n'


def record(exe: Path, name: str, files: list[Path], script: str, args: list[str] | None = None,
		flags: list[str] | None = None, project_file: Path | None = None) -> str:
	"""Run `script` in a new project that holds `files` and return the JSON text it wrote. The
	script gets `args` and then the output path as its command line arguments."""
	with tempfile.TemporaryDirectory(prefix="godotblox_ref_") as tmp:
		project = Path(tmp) / "project"
		project.mkdir()
		settings = project_file.read_text(encoding="utf-8") if project_file else BARE.format(name=name)
		(project / "project.godot").write_text(settings + QUIET, encoding="utf-8", newline="\n")
		for file in files:
			shutil.copy(file, project / file.name)
		out = Path(tmp) / "out.json"
		if any(file.suffix in (".ttf", ".png", ".csv") for file in files):
			godot_api.run_godot(exe, project, ["--import"])
		done = godot_api.run_godot(exe, project, [*(flags or []), "-s", script, "--", *(args or []), str(out)])
		if done.returncode != 0 or not out.is_file():
			sys.stderr.write(done.stdout + done.stderr)
			raise SystemExit(f"Godot failed on {script} (exit {done.returncode})")
		# (a script error ends the function it is in, and the record lacks what comes after)
		lines = (done.stdout + done.stderr).splitlines()
		for i, line in enumerate(lines):
			if line.startswith("SCRIPT ERROR"):
				sys.stderr.write("\n".join(lines[i:i + 3]) + "\n")
		return out.read_text(encoding="utf-8").replace("\r\n", "\n")


def write(path: Path, text: str) -> None:
	path.parent.mkdir(exist_ok=True)
	path.write_text(text, encoding="utf-8", newline="\n")
	print(f"wrote {path.relative_to(TESTS.parent).as_posix()} ({len(text)} bytes)")


def suite_input(exe: Path) -> None:
	fixture = TESTS / "input" / "project"
	ref = TESTS / "input" / "ref"
	scripts = [fixture / n for n in ("driver.gd", "dump_map.gd", "enc.gd", "keys.gd", "seq.gd")]
	settings = fixture / "project.godot"
	write(ref / "keys_ref.json", record(exe, "input", scripts, "keys.gd", project_file=settings))
	write(ref / "inputmap_builtins_ref.json", record(exe, "input_builtins", scripts, "dump_map.gd"))
	write(ref / "inputmap_project_ref.json", record(exe, "input", scripts, "dump_map.gd", project_file=settings))
	write(ref / "sequence_ref.json",
		record(exe, "input", scripts, "seq.gd", flags=["--fixed-fps", "60"], project_file=settings))
	source, _stats, enc = tscn2lua.convert_text("project.godot", settings.read_text(encoding="utf-8"))
	for warning in enc.warnings:
		print("warning:", warning)
	write(ref / "project.luau", source)


def suite_files(exe: Path) -> None:
	ref = TESTS / "files" / "ref"
	write(ref / "json_ref.json", record(exe, "json_ref", [ref / "json.gd", ref / "enc.gd"], "json.gd"))


def suite_physics(exe: Path) -> None:
	ref = TESTS / "physics" / "ref"
	write(ref / "physics_ref.json",
		record(exe, "physics_ref", [ref / "gen_physics_ref.gd"], "gen_physics_ref.gd", [str(ref / "scenarios.json")]))


def suite_animation(exe: Path) -> None:
	ref = TESTS / "animation" / "ref"
	scripts = [ref / n for n in ("gen_anim_ref.gd", "anim_driver.gd", "anim_receiver.gd")]
	write(ref / "anim_ref.json", record(exe, "animation_ref", scripts, "gen_anim_ref.gd",
		[str(ref / "scenarios.json")], flags=["--fixed-fps", "60"]))


def suite_astar(exe: Path) -> None:
	ref = TESTS / "astar" / "ref"
	write(ref / "astar_ref.json", record(exe, "astar_ref", [ref / "gen_astar_ref.gd"], "gen_astar_ref.gd"))
	write(ref / "astar_points_ref.json", record(exe, "astar_points_ref", [ref / "gen_astar_points_ref.gd"], "gen_astar_points_ref.gd"))


def suite_geometry3d(exe: Path) -> None:
	ref = TESTS / "geometry3d" / "ref"
	write(ref / "geometry3d_ref.json", record(exe, "geometry3d_ref", [ref / "gen_geometry3d_ref.gd"], "gen_geometry3d_ref.gd"))


def suite_geometry2d(exe: Path) -> None:
	ref = TESTS / "geometry2d" / "ref"
	write(ref / "geometry2d_ref.json", record(exe, "geometry2d_ref", [ref / "gen_geometry2d_ref.gd"], "gen_geometry2d_ref.gd"))


def suite_noise(exe: Path) -> None:
	ref = TESTS / "noise" / "ref"
	for name in ["noise_ref", "noise_images_ref"]:
		write(ref / f"{name}.json", record(exe, name, [ref / f"gen_{name}.gd"], f"gen_{name}.gd"))


def suite_audio3d(exe: Path) -> None:
	ref = TESTS / "audio3d" / "ref"
	write(ref / "audio3d_ref.json", record(exe, "audio3d_ref", [ref / "gen_audio3d_ref.gd"], "gen_audio3d_ref.gd"))


def suite_tween(exe: Path) -> None:
	ref = TESTS / "tween" / "ref"
	write(ref / "tween_ref.json",
		record(exe, "tween_ref", [ref / "gen_tween_ref.gd", ref / "tween_probe.gd"], "gen_tween_ref.gd"))


def suite_node3d(exe: Path) -> None:
	ref = TESTS / "node3d" / "ref"
	write(ref / "node3d_ref.json", record(exe, "node3d_ref", [ref / "gen_node3d_ref.gd"], "gen_node3d_ref.gd"))


def suite_math(exe: Path) -> None:
	ref = TESTS / "math" / "ref"
	write(ref / "math_ref.json", record(exe, "math_ref", [ref / "gen_math_ref.gd"], "gen_math_ref.gd"))


def suite_render3d(exe: Path) -> None:
	ref = TESTS / "render3d" / "ref"
	write(ref / "swarm_ref.json", record(exe, "swarm_ref", [ref / "gen_swarm_ref.gd"], "gen_swarm_ref.gd", flags=["--fixed-fps", "60"]))
	with tempfile.TemporaryDirectory(prefix="godotblox_ref_", ignore_cleanup_errors=True) as tmp:
		project, out = Path(tmp) / "project", Path(tmp) / "out.json"
		project.mkdir()
		(project / "project.godot").write_text(BARE.format(name="sprites") + QUIET, encoding="utf-8", newline="\n")
		shutil.copy(ref / "gen_sprite_ref.gd", project)
		done = godot_api.run_godot(exe, project, ["-s", "gen_sprite_ref.gd", "--", str(out)], window=True)
		if done.returncode != 0 or not out.is_file():
			raise SystemExit(f"Godot failed on the sprites: {done.stdout}{done.stderr}")
		write(ref / "sprite_ref.json", out.read_text(encoding="utf-8").replace("\r\n", "\n") + "\n")


def suite_bytes(exe: Path) -> None:
	ref = TESTS / "bytes" / "ref"
	for name in ["bytes_ref", "streams_ref"]:
		write(ref / f"{name}.json", record(exe, name, [ref / f"gen_{name}.gd"], f"gen_{name}.gd"))


def suite_regex(exe: Path) -> None:
	ref = TESTS / "regex" / "ref"
	write(ref / "regex_ref.json", record(exe, "regex_ref", [ref / "gen_regex_ref.gd"], "gen_regex_ref.gd"))


def suite_random(exe: Path) -> None:
	ref = TESTS / "random" / "ref"
	write(ref / "random_ref.json", record(exe, "random_ref", [ref / "gen_random_ref.gd"], "gen_random_ref.gd"))


def suite_resources3d(exe: Path, only: list[str]) -> None:
	project = TESTS / "resources3d" / "project"
	helpers = ("record", "scenario")
	files = sorted(f for f in project.iterdir() if f.name != "project.godot")
	for script in files:
		if script.suffix == ".gd" and script.stem not in helpers and not script.stem.startswith("part_") and (not only or any(o in script.stem for o in only)):
			write(TESTS / "resources3d" / "ref" / f"{script.stem}_ref.json",
				record(exe, "resources3d", files, "record.gd", [script.stem], flags=["--fixed-fps", "60", "--quit-after", "2000"]) + "\n")


JOLT = '\n[physics]\n\n3d/physics_engine="Jolt Physics"\n'


def suite_physics3d(exe: Path, only: list[str]) -> None:
	project = TESTS / "physics3d" / "project"
	ref = TESTS / "physics3d" / "ref"
	files = sorted(f for f in project.iterdir() if f.name != "project.godot")
	settings = project / "project.godot"
	with tempfile.TemporaryDirectory(prefix="godotblox_ref_") as tmp:
		jolt = Path(tmp) / "project.godot"
		jolt.write_text(settings.read_text(encoding="utf-8") + JOLT, encoding="utf-8", newline="\n")
		for script in files:
			if script.suffix != ".gd" or script.stem in ("record", "scenario") or script.stem.startswith("part_") or (only and not any(o in script.stem for o in only)):
				continue
			for folder, engine in ((ref, settings), (ref / "jolt", jolt)):
				write(folder / f"{script.stem}_ref.json", record(exe, "physics3d", files, "record.gd", [script.stem],
					flags=["--fixed-fps", "60", "--quit-after", "4000"], project_file=engine) + "\n")


# The cases of tests/ui/project that each reference file holds.
UI_CASES = {
	"drawing": ["redraw_order"],
	"text": ["text_metrics", "text_lines", "text_server"],
	"layout": ["layout", "containers"],
	"theme": ["themes", "boxes"],
	"ranges": ["ranges"],
	"labels": ["labels", "label_words"],
	"buttons": ["buttons"],
	"input": ["routes", "order", "focus", "pressing"],
	"line_edit": ["typing"],
	"text_edit": ["editing"],
	"spin_box": ["spins"],
	"label3d": ["label3d"],
	"popups": ["popups", "choosing", "bars"],
	"tooltips": ["tips"],
}


ui_only: list[str] = []  # the references of UI_CASES to record; none named: all


def suite_ui(exe: Path) -> None:
	project = TESTS / "ui" / "project"
	ref = TESTS / "ui" / "ref"
	files = [ref / "record.gd", *(p for p in sorted(project.iterdir()) if p.suffix != ".godot")]
	for name in ui_only or UI_CASES:
		cases = UI_CASES[name]
		write(ref / f"{name}_ref.json", record(exe, "ui_ref", files, "record.gd", cases,
			flags=["--fixed-fps", "60"], project_file=project / "project.godot"))


# The scripts of tests/gd2luau/project with a `cases()`.
LANGUAGE_CASES = ["captures", "members"]


def suite_gd2luau(exe: Path) -> None:
	folder = TESTS / "gd2luau"
	files = [folder / "ref" / "gen_cases_ref.gd", *(folder / "project" / f"{name}.gd" for name in LANGUAGE_CASES)]
	write(folder / "ref" / "cases_ref.json", record(exe, "gd2luau", files, "gen_cases_ref.gd", LANGUAGE_CASES) + "\n")


def suite_models(exe: Path) -> None:
	folder = TESTS / "models"
	project = folder / "project"
	subprocess.run([sys.executable, str(folder / "make_models.py")], check=True)
	# (Godot imports an .obj again only when the .obj itself changed, not its materials)
	shutil.rmtree(project / ".godot", ignore_errors=True)
	with tempfile.TemporaryDirectory(prefix="godotblox_ref_") as tmp:
		out = Path(tmp) / "out.json"
		recorder = folder / "ref" / "gen_models_ref.gd"
		for args in (["-s", str(folder / "ref" / "make_yard.gd")], ["--import"], ["-s", str(recorder), "--", str(out)]):
			done = godot_api.run_godot(exe, project, args, home=Path(tmp) / "home")
			printed = done.stdout + done.stderr
			if done.returncode != 0 or "SCRIPT ERROR" in printed:
				sys.stderr.write(printed)
				raise SystemExit(f"Godot failed on {' '.join(args[:2])} in tests/models/project (exit {done.returncode})")
		write(folder / "ref" / "models_ref.json", out.read_text(encoding="utf-8").replace("\r\n", "\n") + "\n")
	subprocess.run([sys.executable, str(TESTS.parent / "tools" / "models.py"), "--port", str(folder / "port"),
		"--godot", str(exe), "--force"], check=True)


def suite_skies(exe: Path) -> None:
	folder = TESTS / "models"
	with tempfile.TemporaryDirectory(prefix="godotblox_ref_", ignore_cleanup_errors=True) as tmp:
		project, out = Path(tmp) / "project", Path(tmp) / "out.json"
		project.mkdir()
		(project / "project.godot").write_text(BARE.format(name="skies") + QUIET, encoding="utf-8", newline="\n")
		for file in (folder / "project" / "skies.tscn", folder / "project" / "dome.png", folder / "ref" / "gen_skies_ref.gd"):
			shutil.copy(file, project / file.name)
		godot_api.run_godot(exe, project, ["--import"])
		done = godot_api.run_godot(exe, project, ["-s", "gen_skies_ref.gd", "--", str(out)], window=True)
		if done.returncode != 0 or not out.is_file():
			raise SystemExit(f"Godot failed on the skies: {done.stdout}{done.stderr}")
		write(folder / "ref" / "skies_ref.json", out.read_text(encoding="utf-8").replace("\r\n", "\n") + "\n")


SUITES = {
	"input": suite_input,
	"files": suite_files,
	"physics": suite_physics,
	"animation": suite_animation,
	"astar": suite_astar,
	"geometry2d": suite_geometry2d,
	"geometry3d": suite_geometry3d,
	"noise": suite_noise,
	"audio3d": suite_audio3d,
	"tween": suite_tween,
	"node3d": suite_node3d,
	"math": suite_math,
	"render3d": suite_render3d,
	"bytes": suite_bytes,
	"regex": suite_regex,
	"random": suite_random,
	"resources3d": suite_resources3d,
	"physics3d": suite_physics3d,
	"ui": suite_ui,
	"gd2luau": suite_gd2luau,
	"skies": suite_skies,
	"models": suite_models,
}


def main() -> int:
	ap = argparse.ArgumentParser(description="Record the reference data of the tests in Godot.")
	ap.add_argument("suites", nargs="*", choices=[*SUITES, []], help="suites to record (default: all)")
	ap.add_argument("--godot", help="Godot console executable (default: $GODOTBLOX_GODOT or a usual install folder)")
	ap.add_argument("--only", nargs="+", default=[], help="of the ui suite, the references to record; "
		"of resources3d and physics3d, the scenarios with one of these in their name")
	args = ap.parse_args()
	ui_only.extend(args.only)
	exe = godot_api.find_godot(args.godot)
	if exe is None:
		raise SystemExit(f"Godot {godot_api.GODOT_VERSION} not found. Set GODOTBLOX_GODOT to its console executable.")
	for name in args.suites or SUITES:
		if name in ("resources3d", "physics3d"):
			SUITES[name](exe, args.only)
		else:
			SUITES[name](exe)
	return 0


if __name__ == "__main__":
	sys.exit(main())
