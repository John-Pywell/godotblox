#!/usr/bin/env python3
"""gen_theme.py - write Godot's default theme as data for the runtime.

    python tools/gen_theme.py [--godot PATH]    -> src/engine/gen/ThemeData.luau

Godot builds its default theme in code: the colours, constants, font sizes, style boxes and icons
a control uses when neither the control nor the project's themes set them. This asks a Godot
binary for that theme and writes all of it except the types only an editor-like tool uses (SKIP).

An icon is its pixels: `width height` and runs of `count colour` over a palette of the colours
that occur, in base 36. Icons and style boxes that several types share are written once.
"""
from __future__ import annotations

import argparse
import json
import shutil
import sys
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import fsutil  # noqa: E402
import godot_api  # noqa: E402
from gen_natives import f32, lnum, lstr  # noqa: E402
from project import TOOLKIT  # noqa: E402

OUT = TOOLKIT / "src" / "engine" / "gen" / "ThemeData.luau"
SKIP = {"CodeEdit", "FileDialog", "GraphEdit", "GraphEditMinimap", "GraphFrame", "GraphFrameTitleLabel",
	"GraphNode", "GraphNodeTitleLabel"}

_THEME_GD = r'''extends SceneTree

func num(value):
	if value is Color:
		return {"color": [value.r, value.g, value.b, value.a]}
	if value is Vector2:
		return {"vector": [value.x, value.y]}
	return value

func _init():
	var theme := ThemeDB.get_default_theme()
	var types := {}
	var boxes := []
	var box_of := {}
	var icons := []
	var icon_of := {}
	for type in theme.get_type_list():
		var out := {"colors": {}, "constants": {}, "font_sizes": {}, "styles": {}, "icons": {}}
		out.base = theme.get_type_variation_base(type)
		for item in theme.get_color_list(type):
			out.colors[item] = num(theme.get_color(item, type))
		for item in theme.get_constant_list(type):
			out.constants[item] = theme.get_constant(item, type)
		for item in theme.get_font_size_list(type):
			out.font_sizes[item] = theme.get_font_size(item, type)
		for item in theme.get_stylebox_list(type):
			var box := theme.get_stylebox(item, type)
			if not box_of.has(box):
				box_of[box] = boxes.size()
				var props := {}
				var fresh = ClassDB.instantiate(box.get_class())
				for p in box.get_property_list():
					if p.usage & PROPERTY_USAGE_STORAGE and not p.name.begins_with("resource_") and p.name != "script":
						if box.get(p.name) != fresh.get(p.name):
							props[p.name] = num(box.get(p.name))
				boxes.append({"class": box.get_class(), "props": props})
			out.styles[item] = box_of[box]
		for item in theme.get_icon_list(type):
			var icon := theme.get_icon(item, type)
			if not icon_of.has(icon):
				icon_of[icon] = icons.size()
				var image := icon.get_image()
				if image == null or image.is_empty():
					icons.append({"w": 0, "h": 0, "data": ""})
				else:
					image.convert(Image.FORMAT_RGBA8)
					icons.append({"w": image.get_width(), "h": image.get_height(), "data": image.get_data().hex_encode()})
			out.icons[item] = icon_of[icon]
		types[type] = out
	var file := FileAccess.open("res://theme.json", FileAccess.WRITE)
	file.store_string(JSON.stringify({"types": types, "boxes": boxes, "icons": icons}))
	file.close()
	quit()
'''


def dump(godot: str | None) -> dict:
	exe = godot_api._need_godot(godot)
	scratch = godot_api._scratch()
	try:
		(scratch / "dump_theme.gd").write_text(_THEME_GD, encoding="utf-8")
		res = godot_api.run_godot(exe, scratch, ["--script", "res://dump_theme.gd"])
		written = scratch / "theme.json"
		if not written.is_file():
			raise SystemExit(f"{exe} wrote no theme.json:\n{res.stdout[-800:]}\n{res.stderr[-800:]}")
		return json.loads(written.read_text(encoding="utf-8"))
	finally:
		shutil.rmtree(scratch, ignore_errors=True)


def base36(n: int) -> str:
	digits = "0123456789abcdefghijklmnopqrstuvwxyz"
	out = digits[n % 36]
	while n >= 36:
		n //= 36
		out = digits[n % 36] + out
	return out


def icon(entry: dict) -> str:
	"""{width, height, "palette as RRGGBBAA ...", "count colour ..."}"""
	data = entry["data"]
	pixels = [data[i:i + 8] for i in range(0, len(data), 8)]
	pixels = ["00000000" if p.endswith("00") else p for p in pixels]
	palette = {}
	runs = []
	for p in pixels:
		index = palette.setdefault(p, len(palette))
		if runs and runs[-1][1] == index:
			runs[-1][0] += 1
		else:
			runs.append([1, index])
	text = " ".join(base36(c) + "." + base36(i) if c > 1 else base36(i) for c, i in runs)
	return "{%d, %d, %s, %s}" % (entry["w"], entry["h"], lstr(" ".join(palette)), lstr(text))


def value(v) -> str:
	if isinstance(v, dict):
		if "color" in v:
			return "C(%s)" % ", ".join(lnum(f32(c)) for c in v["color"])
		return "V(%s, 0)" % ", ".join(lnum(f32(c)) for c in v["vector"])
	return lnum(int(v) if isinstance(v, float) and v.is_integer() else v)


def table(items: dict, show) -> str:
	return "{" + ", ".join("%s = %s" % (k, show(v)) for k, v in sorted(items.items())) + "}"


def write(data: dict) -> str:
	types = {name: t for name, t in data["types"].items() if name not in SKIP}
	boxes = sorted({int(i) for t in types.values() for i in t["styles"].values()})
	icons = sorted({int(i) for t in types.values() for i in t["icons"].values()})
	box_at = {old: new for new, old in enumerate(boxes, 1)}
	icon_at = {old: new for new, old in enumerate(icons, 1)}
	lines = ["--!nocheck", "-- generated by tools/gen_theme.py - do not edit",
		"-- types: name = { base, colors, constants, font sizes, style box numbers, icon numbers }",
		"return function(C, V)", "return {", "\tboxes = {"]
	for i in boxes:
		b = data["boxes"][i]
		lines.append("\t\t{%s, %s}," % (lstr(b["class"]), table(b["props"], value)))
	lines += ["\t},", "\ticons = {"]
	for i in icons:
		lines.append("\t\t%s," % icon(data["icons"][i]))
	lines += ["\t},", "\ttypes = {"]
	for name, t in sorted(types.items()):
		lines.append("\t\t%s = {%s, %s, %s, %s, %s, %s}," % (name, lstr(t["base"]), table(t["colors"], value),
			table(t["constants"], value), table(t["font_sizes"], value),
			table(t["styles"], lambda i: str(box_at[int(i)])), table(t["icons"], lambda i: str(icon_at[int(i)]))))
	lines += ["\t},", "}", "end", ""]
	return "\n".join(lines)


def main(argv=None) -> int:
	ap = argparse.ArgumentParser(description="Write Godot's default theme as data for the runtime.")
	ap.add_argument("--godot", help="Godot console executable (default: $GODOTBLOX_GODOT, then the usual folders)")
	args = ap.parse_args(argv)
	text = write(dump(args.godot))
	fsutil.write_text(OUT, text) if hasattr(fsutil, "write_text") else OUT.write_text(text, encoding="utf-8", newline="\n")
	print(f"gen_theme: {len(text)} bytes -> {OUT}")
	return 0


if __name__ == "__main__":
	sys.exit(main())
