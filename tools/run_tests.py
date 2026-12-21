"""Runs headless tests (tests/**/*_test.luau) under Lune and prints one line per test.

    python tools/run_tests.py                the toolkit's own tests (need no game)
    python tools/run_tests.py render         only tests whose path contains "render"
    python tools/run_tests.py --port DIR     the tests of one game's port directory
    python tools/run_tests.py --jobs 4

A test passes when its process exits with 0. The last non-empty output line is shown. Tests
run with the directory that holds `tests/` as the working directory: the toolkit for its own,
the port directory for a game's (whose .luaurc gives them the @engine, @roblox, @headless and
@game aliases). The transpiler's tests (tests/gd2luau) run on scripts and scenes that are
transpiled and converted first, from tests/gd2luau/project into tests/gd2luau/port/generated;
those of tests/resources3d have their whole port built (scripts, scenes, class table).
"""
from __future__ import annotations

import argparse
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import project  # noqa: E402

# The port directory of the transpiler's tests, in the toolkit.
GD2LUAU_PORT = Path("tests") / "gd2luau" / "port"
# The port directory of the 3D resource tests.
RESOURCES3D_PORT = Path("tests") / "resources3d" / "port"


def run(lune: Path, root: Path, test: Path, timeout: int):
	start = time.time()
	try:
		p = subprocess.run([str(lune), "run", test.relative_to(root).as_posix()], cwd=root,
			capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=timeout)
		out = (p.stdout or "") + (p.stderr or "")
		code = p.returncode
	except subprocess.TimeoutExpired as e:
		out = ((e.stdout or b"").decode("utf-8", "replace") if isinstance(e.stdout, bytes) else (e.stdout or "")) + "\ntimeout"
		code = -1
	lines = [ln for ln in out.splitlines() if ln.strip()]
	return test, code, (lines[-1] if lines else ""), time.time() - start, out


def stale_generated(port: project.Port) -> str | None:
	"""The game's sources changed after generated/ was last built, or None."""
	built = port.res / "_files.luau"
	if not built.exists():
		return f"{port.relative(port.generated)}/ is missing"
	since = built.stat().st_mtime
	for rel in port.files():
		if rel.endswith((".gd", ".tscn", ".tres")) or rel == "project.godot":
			if port.source(rel).stat().st_mtime > since:
				return f"{rel} changed after {port.relative(port.generated)}/ was built"
	return None


def main(argv=None) -> int:
	ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
	project.add_argument(ap)
	ap.add_argument("filters", nargs="*")
	ap.add_argument("--jobs", type=int, default=3)
	ap.add_argument("--timeout", type=int, default=600)
	ap.add_argument("--verbose", action="store_true", help="print the full output of failing tests")
	args = ap.parse_args(argv)
	root = project.TOOLKIT
	if args.port:
		port = project.load(args.port)
		root = port.dir
		stale = stale_generated(port)
		if stale:
			print(f"WARNING: {stale}. Tests run against the old generated game; rebuild it first:\n"
				f"    python {project.TOOLKIT / 'tools' / 'build.py'} --port {port.dir} --no-place")
	tests = sorted((root / "tests").rglob("*_test.luau"))
	if args.filters:
		tests = [t for t in tests if any(f in t.relative_to(root).as_posix() for f in args.filters)]
	lune = project.exe("lune")
	if not args.port and any(t.is_relative_to(root / GD2LUAU_PORT.parent) for t in tests):
		p = subprocess.run([sys.executable, str(project.TOOLKIT / "tools" / "gd2luau" / "gd2luau.py"), "--port",
			str(root / GD2LUAU_PORT)], capture_output=True, text=True, encoding="utf-8", errors="replace")
		if p.returncode != 0:
			print(f"FAIL transpiling {GD2LUAU_PORT.parent.as_posix()}/project:\n{p.stdout}{p.stderr}")
			return 1
		p = subprocess.run([sys.executable, str(project.TOOLKIT / "tools" / "tscn2lua.py"), "--port",
			str(root / GD2LUAU_PORT), "--quiet"], capture_output=True, text=True, encoding="utf-8", errors="replace")
		if p.returncode != 0:
			print(f"FAIL converting the scenes of {GD2LUAU_PORT.parent.as_posix()}/project:\n{p.stdout}{p.stderr}")
			return 1
		p = subprocess.run([sys.executable, str(project.TOOLKIT / "tools" / "gen_translations.py"), "--port",
			str(root / GD2LUAU_PORT)], capture_output=True, text=True, encoding="utf-8", errors="replace")
		if p.returncode != 0:
			print(f"FAIL reading the translations of {GD2LUAU_PORT.parent.as_posix()}/project:\n{p.stdout}{p.stderr}")
			return 1
	if not args.port and any(t.is_relative_to(root / RESOURCES3D_PORT.parent) for t in tests):
		p = subprocess.run([sys.executable, str(project.TOOLKIT / "tools" / "build.py"), "--port", str(root / RESOURCES3D_PORT),
			"--no-assets", "--no-place"], capture_output=True, text=True, encoding="utf-8", errors="replace")
		if p.returncode != 0:
			print(f"FAIL building {RESOURCES3D_PORT.as_posix()}:\n{p.stdout}{p.stderr}")
			return 1
	failed = 0
	with ThreadPoolExecutor(max_workers=max(1, args.jobs)) as pool:
		for test, code, last, secs, out in pool.map(lambda t: run(lune, root, t, args.timeout), tests):
			rel = test.relative_to(root / "tests").as_posix()
			ok = code == 0
			failed += not ok
			print(f"{'ok  ' if ok else 'FAIL'} {rel:<36} {secs:5.1f}s  {last[:110]}")
			if not ok and args.verbose:
				print(out[-4000:])
	print(f"{len(tests)} test files, {failed} failed")
	return 1 if failed else 0


if __name__ == "__main__":
	sys.exit(main())
