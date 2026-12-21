"""Run a game's port headless under Lune: no window, no Roblox.

    python tools/run_headless.py [--port DIR] [frames] [--scene res://x.tscn] [--quiet]
        [--render] [--shot out.png] [--shots dir --every N] [--strict]
        [--res dir] [--autoload Name=res://x.gd] [--no-autoloads] [--delegated] [--args a b ...]

Starts <port>/src/Main.headless.luau when the port has one (a game with Luau of its own,
see templates/Main.headless.luau), else the toolkit's src/headless/run.luau. The working
directory is the port directory, where relative output paths (--shot) are resolved.
"""
from __future__ import annotations

import subprocess
import sys
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import project  # noqa: E402


def command(port: project.Port, args: list[str]) -> list[str]:
    """The Lune command line that runs the port headless with `args`."""
    entry = port.src / "Main.headless.luau"
    if not entry.is_file():
        entry = project.TOOLKIT / "src" / "headless" / "run.luau"
    return [str(project.exe("lune")), "run", str(entry), "--", *args]


def main(argv=None) -> int:
    where, rest = project.split_argv(sys.argv[1:] if argv is None else argv)
    if rest[:1] in (["-h"], ["--help"]):
        print(__doc__)
        return 0
    port = project.load(where)
    return subprocess.run(command(port, rest), cwd=port.dir).returncode


if __name__ == "__main__":
    sys.exit(main())
