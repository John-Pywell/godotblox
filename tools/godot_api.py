#!/usr/bin/env python3
"""Godot's own description of its API, taken from a Godot 4.5 binary and cached.

    python tools/godot_api.py            make sure the API dump exists, print its path
    python tools/godot_api.py --force    dump it again
    python tools/godot_api.py --godot PATH

The transpiler and gen_natives.py read `extension_api.json` (every class, method, property,
signal, constant and builtin type). It is produced once by running

    godot --headless --dump-extension-api

in a scratch folder under `.cache/godot_api/` of the toolkit, and kept there. gen_natives.py
also needs the property values of fresh instances, which `instances()` collects the same way
with a scratch project. Godot never opens a game project here.

The binary is `--godot PATH`, else the GODOTBLOX_GODOT environment variable, else a 4.5 build
found in the usual install folders or on PATH. GODOTBLOX_API names an existing
extension_api.json to use instead of dumping one.
"""
from __future__ import annotations

import json
import re
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from project import GODOT_VERSION, TOOLKIT  # noqa: E402

CACHE = TOOLKIT / ".cache" / "godot_api"

# Dumps the property values of a fresh instance of every class listed in used.json.
_INSTANCES_GD = r'''extends SceneTree

func enc(v):
	var t = typeof(v)
	match t:
		TYPE_NIL:
			return null
		TYPE_BOOL, TYPE_INT, TYPE_STRING:
			return v
		TYPE_FLOAT:
			if is_nan(v) or is_inf(v):
				return {"t": "float", "v": str(v)}
			return {"t": "float", "v": v}
		TYPE_STRING_NAME:
			return str(v)
		TYPE_NODE_PATH:
			return {"t": "NodePath", "v": str(v)}
		TYPE_VECTOR2, TYPE_VECTOR2I:
			return {"t": "Vector2", "v": [v.x, v.y]}
		TYPE_VECTOR3, TYPE_VECTOR3I:
			return {"t": "Vector3", "v": [v.x, v.y, v.z]}
		TYPE_COLOR:
			return {"t": "Color", "v": [v.r, v.g, v.b, v.a]}
		TYPE_RECT2, TYPE_RECT2I:
			return {"t": "Rect2", "v": [v.position.x, v.position.y, v.size.x, v.size.y]}
		TYPE_TRANSFORM2D:
			return {"t": "Transform2D", "v": [v.x.x, v.x.y, v.y.x, v.y.y, v.origin.x, v.origin.y]}
		TYPE_ARRAY:
			return {"t": "Array", "n": v.size()}
		TYPE_DICTIONARY:
			return {"t": "Dictionary", "n": v.size()}
		TYPE_OBJECT:
			if v == null:
				return null
			return {"t": "Object", "v": v.get_class()}
		TYPE_PACKED_BYTE_ARRAY, TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY, TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY, TYPE_PACKED_STRING_ARRAY, TYPE_PACKED_VECTOR2_ARRAY, TYPE_PACKED_COLOR_ARRAY, TYPE_PACKED_VECTOR3_ARRAY:
			return {"t": "Array", "n": v.size()}
		_:
			return {"t": "other", "v": str(v), "type": t}

func _init():
	var f = FileAccess.open("res://used.json", FileAccess.READ)
	var used = JSON.parse_string(f.get_as_text())
	f.close()
	var out = {}
	for cls in used:
		if not ClassDB.class_exists(cls) or not ClassDB.can_instantiate(cls):
			out[cls] = {"abstract": true}
			continue
		if cls in ["EditorPlugin", "SceneTree", "MainLoop", "Script", "Window", "SubViewport"]:
			out[cls] = {"skipped": true}
			continue
		print("instantiate ", cls)
		var o = ClassDB.instantiate(cls)
		var props = {}
		for p in o.get_property_list():
			if p.usage & (PROPERTY_USAGE_GROUP | PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_SUBGROUP):
				continue
			var name = p.name
			if name == "script":
				continue
			props[name] = {"type": p.type, "v": enc(o.get(name)), "usage": p.usage}
		out[cls] = {"props": props}
		if o is Node:
			o.free()
	var g = FileAccess.open("res://instances.json", FileAccess.WRITE)
	g.store_string(JSON.stringify(out))
	g.close()
	print("dumped ", out.size(), " classes")
	quit()
'''


def _candidates():
	"""Likely Godot executables on Windows, macOS and Linux, most specific first."""
	home = Path.home()
	v = "Godot_v" + GODOT_VERSION
	if sys.platform == "win32":
		roots = [home / "Apps" / "Godot 4", home / "Apps", home / "Downloads", home / "Desktop"]
		roots += [Path(os.environ[n]) for n in ("ProgramFiles", "LOCALAPPDATA") if os.environ.get(n)]
		roots += [r / name for r in roots for name in ("Godot", "Godot 4")]
		for root in roots:
			# Prefer the console build: it writes to the terminal and waits for exit.
			yield from sorted(root.glob(f"{v}*/{v}*console.exe"), reverse=True)
			yield from sorted(root.glob(f"{v}*console.exe"), reverse=True)
	elif sys.platform == "darwin":
		for root in (Path("/Applications"), home / "Applications"):
			for app in [*sorted(root.glob(f"Godot*{GODOT_VERSION}*.app"), reverse=True), root / "Godot.app"]:
				yield app / "Contents" / "MacOS" / "Godot"
	else:
		for root in (home / "Apps", home / ".local" / "bin", home / "bin", Path("/opt"), Path("/usr/local/bin")):
			yield from sorted(root.glob(f"{v}*linux*"), reverse=True)
			yield from sorted(root.glob(f"{v}*/{v}*linux*"), reverse=True)
	for cmd in ("godot4", "godot", "Godot"):
		found = shutil.which(cmd)
		if found:
			yield Path(found)


def godot_version(exe: Path) -> str:
	try:
		out = subprocess.run([str(exe), "--version"], capture_output=True, text=True, timeout=30).stdout
	except (OSError, subprocess.SubprocessError):
		return ""
	return out.strip()


def find_godot(override: str | None = None) -> Path | None:
	"""The Godot binary to run: `override`, else $GODOTBLOX_GODOT, else the first build of the
	supported version in the usual install folders or on PATH. None when there is none."""
	named = override or os.environ.get("GODOTBLOX_GODOT")
	if named:
		return Path(named).resolve(strict=True)
	seen = set()
	for exe in _candidates():
		if exe in seen or not exe.is_file():
			continue
		seen.add(exe)
		if godot_version(exe).startswith(GODOT_VERSION + "."):
			return exe
	return None


WINDOW = ["--position", "5000,5000", "--resolution", "128x72"]


def run_godot(exe: Path, scratch: Path, args: list[str], timeout=300, home: Path | None = None,
		window: bool = False):
	"""Run Godot on the project in `scratch` with its user data in `home` (default: inside the
	scratch folder). Only with a `window`, kept out of sight, does it draw anything."""
	home = str(home or scratch / "_home")
	os.makedirs(home, exist_ok=True)
	env = dict(os.environ, APPDATA=home, LOCALAPPDATA=home, XDG_DATA_HOME=home, XDG_CONFIG_HOME=home,
		XDG_CACHE_HOME=home)
	return subprocess.run([str(exe), *(WINDOW if window else ["--headless"]), "--path", str(scratch), *args], cwd=scratch, env=env,
		capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=timeout)


def _scratch() -> Path:
	CACHE.mkdir(parents=True, exist_ok=True)
	scratch = Path(tempfile.mkdtemp(dir=CACHE, prefix="scratch_"))
	(scratch / "project.godot").write_text(
		'config_version=5\n\n[application]\nconfig/name="godotblox_api"\n\n'
		'[debug]\nfile_logging/enable_file_logging=false\nfile_logging/enable_file_logging.pc=false\n',
		encoding="utf-8")
	return scratch


def _need_godot(godot):
	exe = find_godot(godot)
	if exe is None:
		raise SystemExit(f"Godot {GODOT_VERSION} not found. Set GODOTBLOX_GODOT to its console executable, "
			"or GODOTBLOX_API to an existing extension_api.json.")
	return exe


def api_json(godot: str | None = None, force: bool = False) -> Path:
	"""Path of extension_api.json, dumping it first when it is not cached."""
	named = os.environ.get("GODOTBLOX_API")
	if named:
		return Path(named).resolve(strict=True)
	out = CACHE / "extension_api.json"
	if out.is_file() and not force:
		return out
	exe = _need_godot(godot)
	scratch = _scratch()
	try:
		res = run_godot(exe, scratch, ["--dump-extension-api"])
		dumped = scratch / "extension_api.json"
		if not dumped.is_file():
			raise SystemExit(f"{exe} wrote no extension_api.json:\n{res.stdout[-800:]}\n{res.stderr[-800:]}")
		header = json.loads(dumped.read_text(encoding="utf-8"))["header"]
		version = f"{header['version_major']}.{header['version_minor']}"
		if version != GODOT_VERSION:
			raise SystemExit(f"{exe} is Godot {version}; the tools follow Godot {GODOT_VERSION}")
		os.replace(dumped, out)
		for stale in (*CACHE.glob("extension_api.json*.pickle"), CACHE / "instances.json"):
			stale.unlink(missing_ok=True)
		print(f"godot_api: {header['version_full_name']} -> {out}", file=sys.stderr)
	finally:
		shutil.rmtree(scratch, ignore_errors=True)
	return out


def instances(classes, godot: str | None = None) -> dict:
	"""{class: {"props": {name: {"type", "v", "usage"}}} | {"abstract": true} | {"skipped": true}
	| {"crashed": true}} for every class asked for: the property values of a fresh instance.
	Classes dumped before come from the cache; Godot runs only for new ones. A class whose
	instantiation takes the engine down (some singletons) is recorded as crashed and the dump
	is repeated without it."""
	path = CACHE / "instances.json"
	try:
		known = json.loads(path.read_text(encoding="utf-8"))
	except (OSError, ValueError):
		known = {}
	missing = sorted(set(classes) - set(known))
	if missing:
		exe = _need_godot(godot)
		scratch = _scratch()
		try:
			(scratch / "dump_instances.gd").write_text(_INSTANCES_GD, encoding="utf-8")
			dumped = scratch / "instances.json"
			while missing:
				(scratch / "used.json").write_text(json.dumps(missing), encoding="utf-8")
				res = run_godot(exe, scratch, ["--script", "res://dump_instances.gd"])
				if dumped.is_file():
					known.update(json.loads(dumped.read_text(encoding="utf-8")))
					break
				started = re.findall(r"^instantiate (\w+)", res.stdout, re.M)
				if not started or started[-1] not in missing:
					raise SystemExit(f"{exe} wrote no instances.json:\n{res.stdout[-800:]}\n{res.stderr[-800:]}")
				known[started[-1]] = {"crashed": True}
				missing.remove(started[-1])
		finally:
			shutil.rmtree(scratch, ignore_errors=True)
		CACHE.mkdir(parents=True, exist_ok=True)
		path.write_text(json.dumps(known, sort_keys=True), encoding="utf-8")
	return {c: known[c] for c in classes if c in known}


# Writes the font Godot uses for text that sets none, with its rendering settings.
_FONT_GD = r'''extends SceneTree

func _init():
	var f = ThemeDB.fallback_font
	var out = {}
	if f is FontFile and f.data.size() > 0:
		var g = FileAccess.open("res://default_font.ttf", FileAccess.WRITE)
		g.store_buffer(f.data)
		g.close()
		out = {"name": f.get_font_name(), "antialiasing": f.antialiasing, "hinting": f.hinting,
			"subpixel_positioning": f.subpixel_positioning, "force_autohinter": f.force_autohinter,
			"keep_rounding_remainders": f.keep_rounding_remainders,
			"disable_embedded_bitmaps": f.disable_embedded_bitmaps,
			"allow_system_fallback": f.allow_system_fallback, "size": ThemeDB.fallback_font_size}
	var h = FileAccess.open("res://default_font.json", FileAccess.WRITE)
	h.store_string(JSON.stringify(out))
	h.close()
	quit()
'''


def default_font(godot: str | None = None) -> dict | None:
	"""The font built into Godot, which text without a font of its own is drawn with:
	{"file": Path of the font data, "name", "size" (default font size), "antialiasing", "hinting",
	"subpixel_positioning", "force_autohinter", "keep_rounding_remainders",
	"disable_embedded_bitmaps", "allow_system_fallback"}. Dumped from the engine once and cached.
	None when Godot is not available."""
	data, meta = CACHE / "default_font.ttf", CACHE / "default_font.json"
	if not (data.is_file() and meta.is_file()):
		exe = find_godot(godot)
		if exe is None:
			return None
		scratch = _scratch()
		try:
			(scratch / "dump_font.gd").write_text(_FONT_GD, encoding="utf-8")
			res = run_godot(exe, scratch, ["--script", "res://dump_font.gd"])
			if not (scratch / "default_font.json").is_file():
				raise SystemExit(f"{exe} wrote no default_font.json:\n{res.stdout[-800:]}\n{res.stderr[-800:]}")
			info = json.loads((scratch / "default_font.json").read_text(encoding="utf-8"))
			if not info:
				return None
			CACHE.mkdir(parents=True, exist_ok=True)
			shutil.move(str(scratch / "default_font.ttf"), data)
			meta.write_text(json.dumps(info, sort_keys=True), encoding="utf-8")
		finally:
			shutil.rmtree(scratch, ignore_errors=True)
	info = json.loads(meta.read_text(encoding="utf-8"))
	info["file"] = data
	return info


def main(argv=None) -> int:
	import argparse
	ap = argparse.ArgumentParser(description="Dump and cache Godot's extension_api.json.")
	ap.add_argument("--godot", help="Godot console executable (default: $GODOTBLOX_GODOT, then the usual folders)")
	ap.add_argument("--force", action="store_true", help="dump again even when a cached copy exists")
	args = ap.parse_args(argv)
	print(api_json(args.godot, args.force))
	return 0


if __name__ == "__main__":
	sys.exit(main())
