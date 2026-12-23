"""Runs headless tests (tests/**/*_test.luau) under Lune and prints one line per test.

    python tools/run_tests.py                the toolkit's own tests (need no game)
    python tools/run_tests.py render         only tests whose path contains "render"
    python tools/run_tests.py --port DIR     the tests of one game's port directory
    python tools/run_tests.py --jobs 4
    python tools/run_tests.py --jit          natively compiled, as code marked --!native runs in Roblox

Tests run in Luau's interpreter, as the game does on most players' machines.

A test passes when its process exits with 0. The last non-empty output line is shown. Tests
run with the directory that holds `tests/` as the working directory: the toolkit for its own,
the port directory for a game's (whose .luaurc gives them the @engine, @roblox, @headless and
@game aliases). The tests in tests/gd2luau, tests/ui, tests/resources3d, tests/physics3d and tests/models run a
project of their own: the folder's project/ is transpiled and converted into its port/generated
first (SCRIPTED).
"""
from __future__ import annotations

import argparse
import os
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import project  # noqa: E402

# What turns a folder's `project` into its `port`: the scripts, scenes and translations alone,
# or everything a game's build makes but its assets and place file. No step reads what another
# one writes.
CONVERT = (("gd2luau/gd2luau.py",), ("tscn2lua.py", "--quiet"), ("gen_files.py",), ("gen_translations.py",))
BUILD = (("build.py", "--no-assets", "--no-place"),)
# Tests of the toolkit that run scripts of their own: each folder has a `project` and a `port`.
SCRIPTED = {
	Path("tests") / "gd2luau": CONVERT,
	Path("tests") / "ui": (*CONVERT, ("assets.py", "fonts", "--no-copy", "--godot", "off", "--no-preview"),
		("dev/render_ref.py", "--convert")),
	Path("tests") / "resources3d": BUILD,
	Path("tests") / "physics3d": BUILD,
	Path("tests") / "models": BUILD,
}
# Steps that read what those above wrote, one round after the other.
AFTERWARDS = ({
	Path("tests") / "models": (("assets.py", "images", "--no-copy"), ("assets.py", "meshes", "--no-copy"), ("assets.py", "audio", "--no-copy")),
}, {
	# The model build skips assets. Pack pixel data once the image manifest exists.
	Path("tests") / "models": (("assets.py", "surfaces", "--no-copy"), ("assets.py", "skies", "--no-copy"), ("blobs.py",)),
})


def run(lune: Path, root: Path, test: Path, timeout: int, jit: bool):
	start = time.time()
	try:
		p = subprocess.run([str(lune), "run", test.relative_to(root).as_posix()], cwd=root,
			env=dict(os.environ, LUNE_LUAU_JIT="true" if jit else "false"),
			capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=timeout)
		out = (p.stdout or "") + (p.stderr or "")
		code = p.returncode
	except subprocess.TimeoutExpired as e:
		out = ((e.stdout or b"").decode("utf-8", "replace") if isinstance(e.stdout, bytes) else (e.stdout or "")) + "\ntimeout"
		code = -1
	lines = [ln for ln in out.splitlines() if ln.strip()]
	return test, code, (lines[-1] if lines else ""), time.time() - start, out


def build(folder: Path, step: tuple[str, ...]) -> str | None:
	"""Runs one step on a folder's port. -> its output if it failed"""
	tool, *options = step
	p = subprocess.run([sys.executable, str(project.TOOLKIT / "tools" / tool), *options, "--port", str(folder / "port")],
		capture_output=True, text=True, encoding="utf-8", errors="replace")
	return None if p.returncode == 0 else p.stdout + p.stderr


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
	ap.add_argument("--jit", action="store_true", help="run native code, which takes seconds to compile, instead of the interpreter")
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
	folders = [f for f in SCRIPTED if not args.port and any(t.is_relative_to(root / f) for t in tests)]
	scripted = [t for t in tests if any(t.is_relative_to(root / f) for f in folders)]
	failed = 0
	with ThreadPoolExecutor(max_workers=max(1, args.jobs)) as pool:
		# The build steps of the scripted folders share the pool with the tests that need none.
		builds = [(f, step, pool.submit(build, root / f, step)) for f in folders for step in SCRIPTED[f]]
		runs = {t: pool.submit(run, lune, root, t, args.timeout, args.jit) for t in tests if t not in scripted}
		for made in None, *AFTERWARDS:
			steps = builds if made is None else [(f, step, pool.submit(build, root / f, step)) for f in folders for step in made.get(f, ())]
			for folder, step, future in steps:
				error = future.result()
				if error is not None:
					print(f"FAIL {step[0]} on {folder.as_posix()}/project:\n{error}")
					pool.shutdown(cancel_futures=True)
					return 1
		runs.update({t: pool.submit(run, lune, root, t, args.timeout, args.jit) for t in scripted})
		for test in tests:
			_test, code, last, secs, out = runs[test].result()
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
