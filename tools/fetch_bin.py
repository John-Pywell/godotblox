#!/usr/bin/env python3
"""Download the command line tools that the toolkit runs into tools/bin.

    python tools/fetch_bin.py [--force]

    lune           runs the runtime, the tests and a port without Roblox
    luau-compile   checks that Luau compiles (also fetched: luau, luau-analyze, luau-ast)

The versions are pinned: the archives come from the projects' release pages on GitHub and each
is checked against its SHA-256 before anything is unpacked. tools/bin is not part of the
repository. A second run does nothing unless a pinned version changed or --force is given.
"""
from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
import platform
import sys
import urllib.request
import zipfile
from pathlib import Path

LUNE = "0.11.2"
LUAU = "0.750"
LUNE_URL = "https://github.com/lune-org/lune/releases/download/v{version}/lune-{version}-{target}.zip"
LUAU_URL = "https://github.com/luau-lang/luau/releases/download/{version}/luau-{target}.zip"

# (system, machine) -> archive target and SHA-256
LUNE_ARCHIVES = {
    ("windows", "x86_64"): ("windows-x86_64", "6d57c0becb358e5865abc60a5b8c442f4a48e3882439c6e7c39f24216b623790"),
    ("windows", "aarch64"): ("windows-aarch64", "bf152ed4070405864abc5a92f36655ef6a2d4d92e36f32151869ec55fdb4553e"),
    ("linux", "x86_64"): ("linux-x86_64", "319d7ffaca3a0c18ce3bea918f05a9c4d92baec66b9dde4b497d528bdead6b7e"),
    ("linux", "aarch64"): ("linux-aarch64", "54cddb21812ef229769036b63ddd69ab1fecdc66f72ee1559f5c7874bf2ec33a"),
    ("macos", "x86_64"): ("macos-x86_64", "6cc504d9910ec77f0c5b06bfe3d0a3bbf0d68220115eb8a84418ec0d0f71988a"),
    ("macos", "aarch64"): ("macos-aarch64", "36f4fddf552d1f18d33dfde431085a57a849f4f76b400dcaeca4d81a95557593"),
}
# Luau publishes one archive per system: x86-64 for Windows and Linux, universal for macOS.
LUAU_ARCHIVES = {
    ("windows", "x86_64"): ("windows", "9b89613725cf6c665020f0bdb3feee5c9dbc7884aec78db92a38b7bc3419dba4"),
    ("windows", "aarch64"): ("windows", "9b89613725cf6c665020f0bdb3feee5c9dbc7884aec78db92a38b7bc3419dba4"),
    ("linux", "x86_64"): ("ubuntu", "4590dfc8af7dfcec163ab8a0947a5f90dbdca7bb5e12e2cb169dbe8f6e878cab"),
    ("macos", "x86_64"): ("macos", "e8f395aa1e9451e1d0fd24d5a4a24be98e54b525e3a38ac10ece717efe028e01"),
    ("macos", "aarch64"): ("macos", "e8f395aa1e9451e1d0fd24d5a4a24be98e54b525e3a38ac10ece717efe028e01"),
}

BIN = Path(__file__).resolve().parent / "bin"
STAMP = BIN / "versions.json"


def host() -> tuple[str, str]:
    system = {"win32": "windows", "darwin": "macos"}.get(sys.platform, "linux" if sys.platform.startswith("linux") else sys.platform)
    machine = platform.machine().lower()
    machine = {"amd64": "x86_64", "x64": "x86_64", "arm64": "aarch64"}.get(machine, machine)
    return system, machine


def fetch(name: str, url: str, sha256: str) -> list[str]:
    print(f"fetching {url}")
    request = urllib.request.Request(url, headers={"User-Agent": "godotblox-fetch"})
    with urllib.request.urlopen(request, timeout=120) as response:
        data = response.read()
    digest = hashlib.sha256(data).hexdigest()
    if digest != sha256:
        raise SystemExit(f"{name}: SHA-256 is {digest}, expected {sha256}. Nothing was unpacked.")
    written = []
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        for member in archive.infolist():
            # Flat archives of executables: anything with a folder in its name is not expected.
            if member.is_dir() or "/" in member.filename or "\\" in member.filename:
                raise SystemExit(f"{name}: unexpected entry {member.filename!r} in the archive")
            target = BIN / member.filename
            target.write_bytes(archive.read(member))
            if os.name != "nt":
                target.chmod(0o755)
            written.append(member.filename)
    return written


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="Download the pinned lune and luau binaries into tools/bin.")
    ap.add_argument("--force", action="store_true", help="download again even if the pinned versions are present")
    args = ap.parse_args(argv)
    key = host()
    wanted = {"lune": LUNE, "luau": LUAU, "host": "-".join(key)}
    suffix = ".exe" if key[0] == "windows" else ""
    present = all((BIN / (n + suffix)).is_file() for n in ("lune", "luau-compile"))
    if present and not args.force and STAMP.is_file() and json.loads(STAMP.read_text(encoding="utf-8")) == wanted:
        print(f"tools/bin is up to date (lune {LUNE}, luau {LUAU})")
        return 0
    missing = [n for n, table in (("lune", LUNE_ARCHIVES), ("luau", LUAU_ARCHIVES)) if key not in table]
    if missing:
        raise SystemExit(f"no official {' or '.join(missing)} build for {key[0]} {key[1]}: build "
                         f"lune {LUNE} / luau {LUAU} from source and put the binaries into {BIN}")
    BIN.mkdir(exist_ok=True)
    target, sha256 = LUNE_ARCHIVES[key]
    files = fetch("lune", LUNE_URL.format(version=LUNE, target=target), sha256)
    target, sha256 = LUAU_ARCHIVES[key]
    files += fetch("luau", LUAU_URL.format(version=LUAU, target=target), sha256)
    STAMP.write_text(json.dumps(wanted), encoding="utf-8")
    print(f"tools/bin: {', '.join(sorted(files))}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
