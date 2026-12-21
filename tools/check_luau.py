"""Compile-check Luau files (syntax and bytecode compile) with tools/bin/luau-compile.

    python tools/check_luau.py                 the toolkit: src/, templates/, tests/, examples/
    python tools/check_luau.py --port DIR      the toolkit plus that port's src/, overrides/, generated/
    python tools/check_luau.py <dir or file>...   only these
    --jobs N                                   compile N files at once (default 8)
"""
from __future__ import annotations

import argparse
import os
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import project  # noqa: E402

DEFAULT_JOBS = 8
BATCH = 16  # files compiled by one process


def collect(paths):
    out = []
    for p in paths:
        if os.path.isdir(p):
            for dp, _dns, fns in os.walk(p):
                for fn in fns:
                    if fn.endswith(".luau"):
                        out.append(os.path.join(dp, fn))
        elif os.path.isfile(p):
            out.append(str(p))
    return sorted(set(out))


def check(job):
    compiler, path = job
    r = subprocess.run([compiler, "--binary", "-O1", path], capture_output=True)
    if r.returncode != 0:
        return path, (r.stderr.decode("utf-8", "replace") + r.stdout.decode("utf-8", "replace")[:300]).strip()
    return path, None


def check_batch(job):
    """Errors of up to BATCH files: one process for all of them, one each only when it fails."""
    compiler, paths = job
    r = subprocess.run([compiler, "--binary", "-O1", *paths], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return [] if r.returncode == 0 else [check((compiler, path))[1] for path in paths]


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    project.add_argument(ap)
    ap.add_argument("paths", nargs="*")
    ap.add_argument("--jobs", type=int, default=DEFAULT_JOBS, help="files compiled at once (default %(default)s)")
    args = ap.parse_args(argv)
    paths = list(args.paths)
    if not paths:
        paths = [project.TOOLKIT / d for d in ("src", "templates", "tests", "examples")]
        if args.port:
            port = project.load(args.port)
            paths += [port.src, port.overrides, port.generated, port.dir / "tests"]
    compiler = str(project.exe("luau-compile"))
    files = collect(paths)
    bad = 0
    with ThreadPoolExecutor(max(1, args.jobs)) as ex:
        for errors in ex.map(check_batch, [(compiler, files[i:i + BATCH]) for i in range(0, len(files), BATCH)]):
            for err in filter(None, errors):
                bad += 1
                if bad <= 40:
                    print(err[:400])
    print(f"{len(files)} files checked, {bad} failed")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
