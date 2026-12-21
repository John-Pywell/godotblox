#!/usr/bin/env python3
r"""parity.py - run one probe script in Godot and in the port, and compare what it reports.

    python tools/dev/parity.py [--port DIR] setup            offline copy of the game for Godot
    python tools/dev/parity.py [--port DIR] godot [ARG ...]  run the probe in Godot
    python tools/dev/parity.py [--port DIR] port  [ARG ...]  run the probe in the headless port
    python tools/dev/parity.py [--port DIR] diff  [SECTION ...]   compare the two traces
    python tools/dev/parity.py [--port DIR] all   [ARG ...]  setup, godot, port, diff

The probe is a GDScript file of the port, `parity/probe.gd` unless godotblox.json names another
("parity": {"probe": "..."}). It extends Node and runs as the last autoload, `Parity`, of both
engines at 60 frames a second. It drives the game however it likes (input actions, scene
changes, calls into the game's scripts), prints trace lines

    T|<section>|<step>|<text>

and ends the run with get_tree().quit(). ARG ... reach it as OS.get_cmdline_user_args().
`diff` compares the lines of each section in order; names that the engine generates
(@Node2D@12) compare equal whatever their number. Output, under <port>/build/parity:

    godot.txt, port.txt   everything each run printed
    diff/<section>.txt    unified diff of the section's trace lines (empty: no difference)

Godot never opens the game project. `setup` mirrors it into build/parity/project and changes the
copy: a project name of its own and no custom user folder (so user:// is not the game's), no
editor plugins, none of the autoloads listed in "skip_autoloads", and the probe added. Godot's
own user data folder is redirected into the copy as well. What a game does beyond that is the
game's to switch off: a `parity_project(directory)` function in the port's hooks module is called
on the finished copy, the place to replace scripts that reach a network or a platform service.

More godotblox.json keys under "parity":
    "exclude": ["bin/", ...]   res-relative folders and files left out of the copy
    "ignore": ["regex", ...]   trace lines (the part after T|) that are meant to differ
    "frames": 100000           frame limit of the port run
"""
from __future__ import annotations

import difflib
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import godot_api  # noqa: E402
import project  # noqa: E402
import run_headless  # noqa: E402

PROBE_RES = "_parity/probe.gd"
AUTONAME = re.compile(r"@(\w+)@\d+")
# Left out of the copy wherever they are.
SKIP_NAMES = {".git", ".godot", "__pycache__"}


class Parity:
    def __init__(self, port: project.Port):
        self.port = port
        self.config = port.config.get("parity") or {}
        self.out = port.build / "parity"
        self.scratch = self.out / "project"
        self.probe = (port.dir / self.config.get("probe", "parity/probe.gd")).resolve()
        if not self.probe.is_file():
            raise SystemExit(f"probe script {self.probe} not found")

    # -- the copy that Godot runs -------------------------------------------------------------

    def setup(self) -> None:
        port = self.port
        exclude = project._prefixes(self.config.get("exclude"), "parity.exclude")
        kept = {".godot", "_home", "_parity", "project.godot"}
        self.scratch.mkdir(parents=True, exist_ok=True)
        wanted = set()
        copied = 0
        for base, dirs, files in os.walk(port.project):
            here = Path(base)
            rel_dir = here.relative_to(port.project).as_posix()
            rel_dir = "" if rel_dir == "." else rel_dir + "/"
            dirs[:] = sorted(d for d in dirs if d not in SKIP_NAMES and (here / d).resolve() != port.dir
                             and not project._matches(rel_dir + d + "/", exclude))
            for name in files:
                rel = rel_dir + name
                if project._matches(rel, exclude) or rel == "project.godot":
                    continue
                wanted.add(rel)
                src, dst = here / name, self.scratch / rel
                stat = src.stat()
                if not dst.is_file() or dst.stat().st_size != stat.st_size or dst.stat().st_mtime < stat.st_mtime:
                    dst.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(src, dst)
                    copied += 1
        removed = 0
        for base, dirs, files in os.walk(self.scratch):
            here = Path(base)
            if here == self.scratch:
                dirs[:] = [d for d in dirs if d not in kept]
            for name in files:
                rel = (here / name).relative_to(self.scratch).as_posix()
                if rel not in wanted and rel not in kept:
                    (here / name).unlink()
                    removed += 1
        self.write_project()
        self.sync_probe()
        home = self.scratch / "_home"
        home.mkdir(exist_ok=True)
        (home / ".gdignore").write_text("", encoding="utf-8")
        hook = port.hook("parity_project")
        if hook:
            hook(self.scratch)
        print(f"parity: {copied} files copied, {removed} removed -> {self.scratch}")
        exe = self.godot()
        print("parity: importing ...")
        done = godot_api.run_godot(exe, self.scratch, ["--import"], timeout=3600)
        if done.returncode != 0:
            sys.stderr.write(done.stdout[-3000:] + done.stderr[-3000:])
            raise SystemExit(f"Godot import failed (exit {done.returncode})")

    def write_project(self) -> None:
        port = self.port
        text = (port.project / "project.godot").read_text(encoding="utf-8").replace("\r\n", "\n")
        name = port.name.lower() + "_parity"
        text, n = re.subn(r'(?m)^config/name=.*$', f'config/name="{name}"', text, count=1)
        if n == 0:
            raise SystemExit("project.godot has no config/name")
        text = re.sub(r'(?m)^config/(use_custom_user_dir|custom_user_dir_name)=.*\n', "", text)
        for skipped in port.skip_autoloads:
            text = re.sub(rf'(?m)^{re.escape(skipped)}=.*\n', "", text)
        text = re.sub(r'(?ms)^\[editor_plugins\]\n.*?(?=^\[|\Z)', "", text)
        line = f'Parity="*res://{PROBE_RES}"\n'
        if "[autoload]\n" in text:
            text = re.sub(r'(\[autoload\]\n(?:(?!\[).*\n)*?)(\n*(?=\[)|\n*\Z)', lambda m: m[1] + line + "\n", text, count=1)
        else:
            text = text.rstrip("\n") + "\n\n[autoload]\n\n" + line
        (self.scratch / "project.godot").write_text(text, encoding="utf-8", newline="\n")

    def sync_probe(self) -> None:
        dst = self.scratch / PROBE_RES
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(self.probe, dst)

    def godot(self) -> Path:
        exe = godot_api.find_godot()
        if exe is None:
            raise SystemExit(f"Godot {godot_api.GODOT_VERSION} not found. Set GODOTBLOX_GODOT to its console executable.")
        return exe

    # -- the two runs -------------------------------------------------------------------------

    def record(self, command: list[str], cwd: Path, env: dict | None, name: str) -> int:
        self.out.mkdir(parents=True, exist_ok=True)
        lines = 0
        with open(self.out / (name + ".txt"), "w", encoding="utf-8", newline="\n") as f:
            p = subprocess.Popen(command, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                 text=True, encoding="utf-8", errors="replace")
            for line in p.stdout:
                f.write(line)
                if line.startswith("T|"):
                    lines += 1
                else:
                    print(f"{name}: {line.rstrip()[:200]}")
            code = p.wait()
        print(f"parity: {name} wrote {lines} trace lines (exit {code})")
        return code

    def run_godot(self, args: list[str], window: bool) -> int:
        if not (self.scratch / "project.godot").is_file():
            raise SystemExit("no copy of the project yet: run `parity.py setup` first")
        self.sync_probe()
        home = str(self.scratch / "_home")
        env = dict(os.environ, APPDATA=home, LOCALAPPDATA=home, XDG_DATA_HOME=home, XDG_CONFIG_HOME=home,
                   XDG_CACHE_HOME=home)
        command = [str(self.godot()), "--path", str(self.scratch), "--fixed-fps", "60", "--disable-vsync",
                   "--audio-driver", "Dummy"]
        if not window:
            command.insert(1, "--headless")
        return self.record([*command, "--", *args], self.scratch, env, "godot")

    def run_port(self, args: list[str]) -> int:
        port = self.port
        overlay, gen = self.out / "overlay", self.out / "gen"
        dst = overlay / PROBE_RES
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(self.probe, dst)
        subprocess.run([sys.executable, str(project.TOOLKIT / "tools" / "gd2luau" / "gd2luau.py"), "--port", str(port.dir),
                        "--out", str(gen), "--overlay", str(overlay), "--only", "_parity/"], check=True)
        frames = str(int(self.config.get("frames", 100000)))
        command = run_headless.command(port, [frames, "--res", str(gen), "--autoload", f"Parity=res://{PROBE_RES}",
                                              "--args", *args])
        return self.record(command, port.dir, None, "port")

    # -- comparison ---------------------------------------------------------------------------

    def load(self, name: str) -> dict[str, list[str]]:
        path = self.out / (name + ".txt")
        if not path.is_file():
            raise SystemExit(f"{path} not found: run `parity.py {name}` first")
        ignore = [re.compile(rx) for rx in self.config.get("ignore", [])]
        sections: dict[str, list[str]] = {}
        for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
            if not line.startswith("T|"):
                continue
            parts = line.split("|", 2)
            if len(parts) < 3 or any(rx.search(line[2:]) for rx in ignore):
                continue
            sections.setdefault(parts[1], []).append(AUTONAME.sub(r"@\1@#", parts[2]))
        return sections

    def diff(self, only: list[str]) -> int:
        godot, port = self.load("godot"), self.load("port")
        folder = self.out / "diff"
        folder.mkdir(parents=True, exist_ok=True)
        total = 0
        for name in only or sorted(set(godot) | set(port)):
            a, b = godot.get(name, []), port.get(name, [])
            d = list(difflib.unified_diff(a, b, "godot", "port", n=0, lineterm=""))
            changed = sum(1 for line in d[2:] if line[:1] in "+-")
            total += changed
            safe = re.sub(r"[^\w.-]", "_", name) or "_"
            (folder / (safe + ".txt")).write_text("\n".join(d) + ("\n" if d else ""), encoding="utf-8", newline="\n")
            print(f"{name:28s} godot {len(a):6d} port {len(b):6d} differing {changed:6d}")
        if not godot and not port:
            print("parity: no trace lines in either run")
            return 1
        print(f"parity: {total} differing lines")
        return 1 if total else 0


def main(argv=None) -> int:
    where, rest = project.split_argv(sys.argv[1:] if argv is None else argv)
    if not rest or rest[0] in ("-h", "--help"):
        print(__doc__)
        return 0 if rest else 2
    command, args = rest[0], rest[1:]
    window = "--window" in args
    args = [a for a in args if a != "--window"]
    parity = Parity(project.load(where))
    if command == "setup":
        parity.setup()
    elif command == "godot":
        return parity.run_godot(args, window)
    elif command == "port":
        return parity.run_port(args)
    elif command == "diff":
        return parity.diff(args)
    elif command == "all":
        parity.setup()
        parity.run_godot(args, window)
        parity.run_port(args)
        return parity.diff([])
    else:
        raise SystemExit(f"unknown command {command}\n{__doc__}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
