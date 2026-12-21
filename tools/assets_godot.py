"""Use Godot 4.5's bundled FreeType for monochrome glyphs when available.

FreeType 2.13.3 changed the mono scan converter. freetype-py's Windows wheel
ships 2.13.2, which differs on curved outlines and exact half-pixel ties.
This helper only runs a private headless project in a temporary folder under
the port's generated/assets.
"""
from __future__ import annotations

import json
import os
import subprocess
import tempfile
from pathlib import Path

# Use the public TextServer API. A raw font buffer avoids importing any resources
# from the game. Dump each LA8 cache page once, including the transparent margins.
_SCRIPT = r'''
extends SceneTree

func _initialize():
	var ts := TextServerManager.get_primary_interface()
	var jobs = JSON.parse_string(FileAccess.get_file_as_string("res://jobs.json"))
	var results := []
	for job in jobs:
		var f := FontFile.new()
		f.data = FileAccess.get_file_as_bytes("res://" + job.file)
		f.antialiasing = TextServer.FONT_ANTIALIASING_NONE
		f.hinting = int(job.hint)
		f.subpixel_positioning = int(job.subpixel)
		f.disable_embedded_bitmaps = job.no_bitmap
		f.force_autohinter = job.autohint
		f.allow_system_fallback = false
		var rid := f.get_rids()[0]
		var size := Vector2i(int(job.size), int(job.outline))
		var glyphs := []
		var pages := {}
		for gid in job.glyphs:
			for phase in range(int(job.phases)):
				var index := int(gid) | (phase << 27)
				ts.font_render_glyph(rid, size, index)
				var tex := ts.font_get_glyph_texture_idx(rid, size, index)
				if tex < 0:
					glyphs.append([-1])
					continue
				var uv := ts.font_get_glyph_uv_rect(rid, size, index)
				var off := ts.font_get_glyph_offset(rid, size, index)
				glyphs.append([tex, uv.position.x, uv.position.y, uv.size.x, uv.size.y, off.x, off.y])
				pages[tex] = true
		for tex in pages:
			var img := ts.font_get_texture_image(rid, size, tex)
			if img.get_format() != Image.FORMAT_LA8:
				push_error("Unexpected glyph texture format")
				quit(1)
				return
			var path := "%d_%d.la" % [results.size(), tex]
			var stream := FileAccess.open("res://" + path, FileAccess.WRITE)
			stream.store_buffer(img.get_data())
			stream.close()
			pages[tex] = [path, img.get_width(), img.get_height()]
		results.append([pages, glyphs])
	var out := FileAccess.open("res://results.json", FileAccess.WRITE)
	out.store_string(JSON.stringify(results))
	out.close()
	quit()
'''


def _executable(override):
	"""The Godot 4.5 binary that rasterizes monochrome fonts, or None."""
	if override == "off":
		return None
	import godot_api
	return godot_api.find_godot(override)


def load_mono_cache(modules, generated: Path, override):
	"""Populate Face.cache, and retain the fractional phases needed for drawing."""
	import numpy as np

	exe = _executable(override)
	if not exe:
		print("  ! WARNING: Godot 4.5 not found (set GODOTBLOX_GODOT). Using freetype-py, whose monochrome\n"
			"    glyphs differ from Godot's by a pixel here and there. Font pages that were uploaded from\n"
			"    a build made with Godot must not be mixed with glyph tables from a build made without.")
		return
	print(f"  Mono rasterizer: {exe}")
	needed = {}
	for mod in modules:
		for fi, gi in mod["glyph_src"].values():
			face = mod["faces"][fi]
			if not face.aa:
				for outline in {0, *mod["outlines"]}:
					needed.setdefault((face, outline), set()).add(gi)

	generated.mkdir(parents=True, exist_ok=True)
	with tempfile.TemporaryDirectory(dir=generated, prefix="_font_bake_") as temp:
		root = Path(temp)
		(root / "project.godot").write_text(
			'config_version=5\n[application]\nconfig/name="FontBake"\n'
			'[debug]\nfile_logging/enable_file_logging=false\nfile_logging/enable_file_logging.pc=false\n'
			'[gui]\nfonts/dynamic_fonts/use_oversampling=false\n', encoding="utf-8")
		(root / "bake.gd").write_text(_SCRIPT, encoding="utf-8")
		jobs = []
		for (face, outline), glyphs in needed.items():
			file = face.sha + ".bin"
			if not (root / file).exists():
				(root / file).write_bytes(face.d.data)
			d = face.d
			jobs.append(dict(file=file, size=face.size, outline=outline, glyphs=sorted(glyphs),
				hint=d.hinting, subpixel=d.subpixel, no_bitmap=d.disable_embedded_bitmaps,
				autohint=d.force_autohinter, phases=face.phase_count))
		(root / "jobs.json").write_text(json.dumps(jobs), encoding="utf-8")
		env = dict(os.environ, APPDATA=temp, LOCALAPPDATA=temp, XDG_DATA_HOME=temp, XDG_CONFIG_HOME=temp,
			XDG_CACHE_HOME=temp)
		res = subprocess.run([str(exe), "--headless", "--path", temp, "--script", "res://bake.gd"],
			cwd=temp, env=env, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=120)
		out = root / "results.json"
		if res.returncode or not out.is_file() or "ERROR:" in res.stderr:
			raise RuntimeError(f"Godot glyph bake failed: {res.stdout[:800]} {res.stderr[:1600]}")
		results = json.loads(out.read_text(encoding="utf-8"))
		for (face, outline), job, (pages, glyphs) in zip(needed, jobs, results, strict=True):
			alpha = {int(k): np.frombuffer((root / file).read_bytes(), np.uint8).reshape(h, w, 2)[:, :, 1]
				for k, (file, w, h) in pages.items()}
			keys = ((gi, q) for gi in job["glyphs"] for q in range(job["phases"]))
			for (gi, q), g in zip(keys, glyphs, strict=True):
				bitmap = (np.zeros((0, 0), np.uint8), 0, 0)
				if g[0] >= 0:
					tex, x, y, w, h, left, top = map(int, g)
					a = alpha[tex][y:y+h, x:x+w]
					ys, xs = np.nonzero(a)
					if xs.size:
						l, t = int(xs.min()), int(ys.min())
						bitmap = (a[t:ys.max()+1, l:xs.max()+1].copy(), left + l, -top - t)
				face.cache[gi, outline, q] = bitmap
