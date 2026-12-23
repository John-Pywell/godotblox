"""Font pipeline for assets.py (`python tools/assets.py fonts`).

Finds every (font resource, pixel size) combination the game uses, rasterises the glyphs with
FreeType using the same settings Godot 4.5 uses (TextServerAdvanced::_ensure_glyph) and writes
bitmap atlases + Luau metric modules to <port>/generated/assets/fonts/.

The rasterisation is checked against the glyph caches embedded in the FontFile .tres resources
(Godot's own output); see docs/ASSETS.md for the findings and the module format.

Fonts that scripts load are found by their path in the script; the sizes they are used at are
not. A pixel font is built at the size of its own grid, whose whole multiples the runtime draws
exactly by repeating pixels, and any other font at the default size.

What a game adds through the "fonts" object of its godotblox.json:
    extra            ["res://ui/big.ttf@32", ...]  combinations that scripts set at run time
    use              [{"font": "res://ui/big.ttf", "sizes": [15, 30], "outlines": [4],
                     "antialiasing": 0, ...}, ...]  the same with outline sizes and with the
                     rendering settings that a script gives the font (STYLE_SETTINGS)
    single_phase     ["res://ui/big.ttf@16", ...]  combinations that are only measured, never
                     drawn: one subpixel phase is rasterised
    system_fallback  [[max size, ["res://a.ttf@9", "?res://cjk.ttf@10"]], ...]  stand-ins for
                     the fonts of the operating system that Godot falls back to (see below)
and through the hooks module: font_uses(uses, defs, need) is called with the scanned scene
nodes, the font definitions and need(font key, size, outlines=(), user=None), to ask for
combinations that follow from the game's own rules (per-language fonts set by a script).
"""
from __future__ import annotations

import base64
import hashlib
import io
import json
import math
import re
import time
from pathlib import Path

# Godot constants (servers/text_server.h, scene/theme/default_theme.cpp)
DEFAULT_FONT_SIZE = 16
SUBPIXEL_ONE_HALF_MAX_SIZE = 20
SUBPIXEL_ONE_QUARTER_MAX_SIZE = 16
RTL_DEFAULT_SHADOW_OUTLINE_SIZE = 1
MAX_PAGE = 1024
PAD = 1

# Combinations of which one subpixel phase is enough ("fonts.single_phase"), set in run().
SINGLE_PHASE: set[tuple[str, int]] = set()

# The key of the font built into Godot in the font index.
DEFAULT_KEY = "godot://default_font"

# FontFile properties a script can change -> attribute of FontFileDef. The first three tell the
# styles of one font apart in the font index.
STYLE_SETTINGS = {"antialiasing": "antialiasing", "hinting": "hinting", "subpixel_positioning": "subpixel",
	"force_autohinter": "force_autohinter", "keep_rounding_remainders": "keep_rounding_remainders",
	"disable_embedded_bitmaps": "disable_embedded_bitmaps"}

PREVIEW_LINES = [
	("English", "The quick brown fox jumps over the lazy dog. 0123456789 !?%&()[]{}"),
	("French/German", "Français: déjà vu, cœur, garçon. Deutsch: Größe, Übung, Straße."),
	("Russian", "Съешь же ещё этих мягких французских булок, да выпей чаю."),
	("Turkish", "Türkçe: ıIiİ ğĞ şŞ çÇ öÖ üÜ — Işık ışığı, iğne, İstanbul."),
	("Chinese", "简体中文：你好，世界！泉水的守护者。繁體中文：歡迎回來，旅行者。"),
	("Japanese", "日本語：こんにちは、世界。カタカナとひらがな、漢字のテスト。"),
]

A = None  # the assets module (shared helpers), set in run()


# --------------------------------------------------------------------------------------------
# Godot text resource parsing
# --------------------------------------------------------------------------------------------

_STR = re.compile(r'"(?:\\.|[^"\\])*"')
_HDR = re.compile(r'^\[(\w+)\s*(.*)\]\s*$')
_ATTR = re.compile(r'(\w+)=("(?:\\.|[^"\\])*"|\w+\(\s*[^)]*\)|[^\s\]]+)')
_SECTION_TAGS = ("gd_scene", "gd_resource", "ext_resource", "sub_resource", "resource", "node", "connection", "editable")


def _strip_strings(s: str) -> str:
	if len(s) <= 4096:
		return _STR.sub("", s)
	out = []
	pos = 0
	while True:
		a = s.find('"', pos)
		if a < 0:
			out.append(s[pos:])
			break
		out.append(s[pos:a])
		b = a + 1
		while True:
			b2 = s.find('"', b)
			if b2 < 0:
				return "".join(out) + '"'
			k = b2 - 1
			bs = 0
			while k > a and s[k] == "\\":
				bs += 1
				k -= 1
			if bs % 2 == 0:
				break
			b = b2 + 1
		pos = b2 + 1
	return "".join(out)


def _open(s: str) -> bool:
	t = _strip_strings(s)
	if '"' in t:
		return True
	return (t.count("(") - t.count(")")) + (t.count("{") - t.count("}")) + (t.count("[") - t.count("]")) > 0


def _parse_header(line: str):
	m = _HDR.match(line)
	if not m or m.group(1) not in _SECTION_TAGS:
		return None
	attrs = {}
	for am in _ATTR.finditer(m.group(2)):
		v = am.group(2)
		if v.startswith('"'):
			v = v[1:-1]
		attrs[am.group(1)] = v
	return m.group(1), attrs


def parse_text_resource(text: str):
	"""-> list of (tag, attrs, props) with raw property strings (multi-line values joined)."""
	sections = []
	cur = None
	lines = text.split("\n")
	i = 0
	n = len(lines)
	while i < n:
		line = lines[i]
		i += 1
		if not line:
			continue
		if line[0] == "[":
			h = _parse_header(line)
			if h:
				cur = (h[0], h[1], {})
				sections.append(cur)
				continue
		eq = line.find(" = ")
		if eq <= 0 or cur is None:
			continue
		key, val = line[:eq], line[eq + 3:]
		if _open(val):
			parts = [val]
			while i < n:
				parts.append(lines[i])
				i += 1
				if not _open("\n".join(parts)):
					break
			val = "\n".join(parts)
		cur[2][key] = val
	return sections


def packed_bytes(v: str) -> bytes:
	m = re.match(r"PackedByteArray\((.*)\)\s*$", v, re.S)
	if not m:
		return b""
	body = m.group(1).strip()
	if body.startswith('"'):
		return base64.b64decode(body[1:-1])
	if not body:
		return b""
	return bytes(int(x) for x in body.split(","))


def nums(v: str) -> list[float]:
	p = v.find("(")
	if p >= 0:
		v = v[p + 1:]
	return [float(x) for x in re.findall(r"-?\d+(?:\.\d+)?(?:e[-+]?\d+)?", v)]


def res_id(v: str):
	"""ExtResource("1") / ExtResource( 1 ) / SubResource("x") -> (kind, id)"""
	m = re.match(r'\s*(Ext|Sub)Resource\(\s*"?([^")\s]+)"?\s*\)', v)
	return (m.group(1), m.group(2)) if m else None


# --------------------------------------------------------------------------------------------
# font definitions
# --------------------------------------------------------------------------------------------

class FontFileDef:
	def __init__(self, key: str, origin: str):
		self.key = key
		self.origin = origin          # how it was defined (for the report)
		self.data: bytes | None = None
		self.antialiasing = 1         # FontFile class defaults (scene/resources/font.h)
		self.hinting = 1
		self.subpixel = 1
		self.force_autohinter = False
		self.keep_rounding_remainders = True
		self.disable_embedded_bitmaps = True
		self.allow_system_fallback = True
		self.fallbacks: list[str] = []
		self.caches = {}              # embedded glyph caches {(cache index, size, outline): {...}}
		self.notes: list[str] = []
		self.style_of: str | None = None   # key of the font this is a restyled copy of

	kind = "file"


class FontVariationDef:
	def __init__(self, key: str, origin: str):
		self.key = key
		self.origin = origin
		self.base: str | None = None
		self.spacing = {"top": 0, "bottom": 0, "space": 0, "glyph": 0}
		self.notes: list[str] = []

	kind = "variation"


def _is_pixel_font(data: bytes) -> bool:
	"""ResourceImporterDynamicFont's 'Auto (Except Pixel Fonts)' test: every contour consists of
	on-curve points joined by axis-aligned segments."""
	from fontTools.ttLib import TTFont

	font = TTFont(io.BytesIO(data), lazy=True)
	if "glyf" not in font:
		return False
	glyf = font["glyf"]
	any_glyph = False
	for name in font.getGlyphOrder():
		g = glyf[name]
		if g.numberOfContours == 0:
			continue
		coords, ends, flags = g.getCoordinates(glyf)
		any_glyph = True
		start = 0
		for end in ends:
			for j in range(start, end + 1):
				nxt = j + 1 if j < end else start
				if not (flags[j] & 1):
					return False
				if coords[j][0] != coords[nxt][0] and coords[j][1] != coords[nxt][1]:
					return False
			start = end + 1
	return any_glyph


def pixel_grid(data: bytes) -> int | None:
	"""The size in pixels at which every corner of a pixel font lies on a pixel (within a
	fiftieth of one), None for other fonts."""
	from fontTools.ttLib import TTFont

	if not data or not _is_pixel_font(data):
		return None
	font = TTFont(io.BytesIO(data), lazy=True)
	glyf, upem = font["glyf"], font["head"].unitsPerEm
	values = set()
	for name in font.getGlyphOrder():
		if glyf[name].numberOfContours:
			for x, y in glyf[name].getCoordinates(glyf)[0]:
				values.add(x)
				values.add(y)
	for size in range(4, 65):
		if all(abs(v * size / upem - round(v * size / upem)) <= 0.02 for v in values):
			return size
	return None


def _font_caches(props: dict, images: dict):
	caches = {}
	for k, v in props.items():
		if not k.startswith("cache/"):
			continue
		p = k.split("/")
		if len(p) < 5 or not p[2].isdigit():
			continue
		key = (int(p[1]), int(p[2]), int(p[3]))
		c = caches.setdefault(key, {"glyphs": {}, "textures": {}})
		if p[4] == "glyphs" and len(p) >= 7:
			c["glyphs"].setdefault(int(p[5]), {})[p[6]] = nums(v)
		elif p[4] == "textures" and len(p) >= 7:
			t = c["textures"].setdefault(int(p[5]), {})
			if p[6] == "image":
				rid = res_id(v)
				if rid and rid[1] in images:
					t["image"] = images[rid[1]]
		else:
			vals = nums(v)
			c[p[4]] = vals[0] if vals else v
	return caches


def _load_images(sections):
	images = {}
	for tag, attrs, props in sections:
		if tag == "sub_resource" and attrs.get("type") == "Image" and "data" in props:
			d = props["data"]
			try:
				fmt = re.search(r'"format":\s*"(\w+)"', d).group(1)
				w = int(re.search(r'"width":\s*(\d+)', d).group(1))
				h = int(re.search(r'"height":\s*(\d+)', d).group(1))
				raw = packed_bytes(re.search(r'"data":\s*(PackedByteArray\(.*?\))', d, re.S).group(1))
			except AttributeError:
				continue
			images[attrs["id"]] = (fmt, w, h, raw)
	return images


def _apply_fontfile_props(d: FontFileDef, props: dict, resolve):
	if "data" in props:
		d.data = packed_bytes(props["data"]) or None
	for name, attr, conv in (
		("antialiasing", "antialiasing", int), ("hinting", "hinting", int),
		("subpixel_positioning", "subpixel", int),
		("force_autohinter", "force_autohinter", lambda s: s == "true"),
		("keep_rounding_remainders", "keep_rounding_remainders", lambda s: s == "true"),
		("disable_embedded_bitmaps", "disable_embedded_bitmaps", lambda s: s == "true"),
		("allow_system_fallback", "allow_system_fallback", lambda s: s == "true"),
	):
		if name in props:
			setattr(d, attr, conv(props[name].strip()))
	for bad in ("multichannel_signed_distance_field", "fixed_size", "oversampling", "generate_mipmaps"):
		if props.get(bad, "").strip() not in ("", "false", "0", "0.0"):
			d.notes.append(f"{bad} = {props[bad]} (not emulated)")
	if "fallbacks" in props:
		for m in re.finditer(r'(?:Ext|Sub)Resource\(\s*"?[^")\s]+"?\s*\)', props["fallbacks"]):
			key = resolve(m.group(0))
			if key:
				d.fallbacks.append(key)


def _apply_variation_props(d: FontVariationDef, props: dict, resolve):
	if "base_font" in props:
		d.base = resolve(props["base_font"])
	for k in ("top", "bottom", "space", "glyph"):
		if "spacing_" + k in props:
			d.spacing[k] = int(float(props["spacing_" + k]))
	for bad in ("variation_embolden", "variation_transform", "variation_opentype", "variation_face_index",
			"opentype_features", "baseline_offset", "fallbacks"):
		if bad in props:
			d.notes.append(f"{bad} = {props[bad][:60]} (not emulated)")


def sfnt_data(data: bytes) -> bytes | None:
	"""Font data that FreeType opens. WOFF2 (which Godot's built-in font is stored as) is
	unpacked with fontTools; that needs the `brotli` package, and gives None without it."""
	if data[:4] != b"wOF2":
		return data
	from fontTools.ttLib import TTFont
	try:
		font = TTFont(io.BytesIO(data))
		font.flavor = None
		out = io.BytesIO()
		font.save(out)
	except ImportError:
		return None
	return out.getvalue()


def load_font_defs(files: list[str]):
	"""All FontFile / FontVariation resources: .ttf imports, .tres files and scene sub-resources."""
	defs: dict[str, object] = {}

	for rel in files:
		low = rel.lower()
		if low.endswith((".ttf", ".otf", ".woff", ".woff2")):
			key = A.res(rel)
			d = FontFileDef(key, "imported font file")
			d.data = sfnt_data(A.PORT.source(rel).read_bytes())
			if d.data is None:
				d.data = b""
				d.notes.append("WOFF2 font: install the Python package brotli to read it")
			imp = A.parse_import(A.PORT.source(rel + ".import"))
			# ResourceImporterDynamicFont option defaults
			d.antialiasing = int(A.imp_num(imp, "antialiasing", 1))
			d.hinting = int(A.imp_num(imp, "hinting", 1))
			d.force_autohinter = A.imp_bool(imp, "force_autohinter", False)
			d.keep_rounding_remainders = A.imp_bool(imp, "keep_rounding_remainders", True)
			d.disable_embedded_bitmaps = A.imp_bool(imp, "disable_embedded_bitmaps", True)
			d.allow_system_fallback = A.imp_bool(imp, "allow_system_fallback", True)
			sp = int(A.imp_num(imp, "subpixel_positioning", 4))
			if sp == 4:
				pixel = _is_pixel_font(d.data)
				sp = 0 if pixel else 1
				d.notes.append("subpixel_positioning=4 (auto except pixel fonts): "
					+ ("pixel font detected -> disabled" if pixel else "not a pixel font -> auto"))
			d.subpixel = sp
			if A.imp_bool(imp, "multichannel_signed_distance_field"):
				d.notes.append("MSDF font (not emulated)")
			if imp.get("fallbacks", "[]") not in ("[]", ""):
				d.notes.append(f"import fallbacks = {imp['fallbacks']} (not resolved)")
			if imp.get("opentype_features", "{}") not in ("{}", ""):
				d.notes.append(f"opentype_features = {imp['opentype_features']} (not emulated)")
			if A.imp_num(imp, "oversampling", 0.0) != 0.0:
				d.notes.append(f"oversampling = {imp['oversampling']} (not emulated)")
			defs[key] = d

	for rel in files:
		if not rel.endswith((".tres", ".tscn")):
			continue
		text = A.PORT.source(rel).read_text(encoding="utf-8", errors="replace")
		is_font_res = rel.endswith(".tres") and re.match(r'\[gd_resource type="(FontFile|FontVariation)"', text)
		if not is_font_res and 'sub_resource type="FontFile"' not in text and 'sub_resource type="FontVariation"' not in text:
			continue
		sections = parse_text_resource(text)
		images = _load_images(sections)
		ext = {}
		for tag, attrs, _props in sections:
			if tag == "ext_resource" and "path" in attrs:
				ext[attrs.get("id", "").strip('"')] = attrs["path"]
		this = A.res(rel)

		def resolve(v, _ext=ext, _this=this):
			rid = res_id(v)
			if not rid:
				return None
			return _ext.get(rid[1]) if rid[0] == "Ext" else f"{_this}::{rid[1]}"

		for tag, attrs, props in sections:
			if tag == "sub_resource" and attrs.get("type") in ("FontFile", "FontVariation"):
				key = f"{this}::{attrs['id']}"
				origin = f"sub-resource of {rel}"
			elif tag == "resource" and is_font_res:
				key = this
				origin = "resource file"
			else:
				continue
			rtype = attrs.get("type") if tag == "sub_resource" else is_font_res.group(1)
			if rtype == "FontFile":
				d = FontFileDef(key, origin)
				_apply_fontfile_props(d, props, resolve)
				d.caches = _font_caches(props, images)
				d.font_name = props.get("font_name", "").strip('"')
			else:
				d = FontVariationDef(key, origin)
				_apply_variation_props(d, props, resolve)
			defs[key] = d
	return defs


def chain_of(defs: dict, key: str, depth=0) -> list[str]:
	"""Font::_update_rids_fb: the font itself, then its fallbacks depth-first."""
	d = defs.get(key)
	if d is None or depth > 8:
		return []
	if d.kind == "variation":
		return chain_of(defs, d.base, depth + 1) if d.base else []
	out = [key]
	for fb in d.fallbacks:
		out.extend(chain_of(defs, fb, depth + 1))
	return out


def base_file_of(defs: dict, key: str):
	d = defs.get(key)
	seen = 0
	while d is not None and d.kind == "variation" and seen < 8:
		key = d.base
		d = defs.get(key)
		seen += 1
	return key if d is not None else None


# --------------------------------------------------------------------------------------------
# usage scan
# --------------------------------------------------------------------------------------------

def _color_alpha(v: str | None, default: float) -> float:
	if v is None:
		return default
	c = nums(v)
	return c[3] if len(c) >= 4 else 1.0


def scan_usage(files: list[str]):
	"""Every scene node that overrides a font: -> list of dicts (scene, node, type, font key,
	size, outline sizes needed, res:// path of the node's script), the text nodes that override
	none and the font sizes those are drawn at."""
	uses = []
	no_font = []
	default_sizes: set[int] = set()
	text_types = ("RichTextLabel", "Label", "Button", "LineEdit", "TextEdit", "CheckBox", "CheckButton",
		"OptionButton", "ItemList", "LinkButton", "MenuButton", "SpinBox", "Tree", "TabContainer", "TabBar",
		"PopupMenu", "CodeEdit", "Label3D", "ProgressBar")
	for rel in files:
		if not rel.endswith(".tscn"):
			continue
		text = A.PORT.source(rel).read_text(encoding="utf-8", errors="replace")
		if "theme_override_font" not in text and not any(f'type="{t}"' in text for t in text_types):
			continue
		this = A.res(rel)
		ext = {}
		cur = None
		nodes = []
		for line in text.split("\n"):
			if line.startswith("["):
				h = _parse_header(line)
				if h:
					tag, attrs = h
					if tag == "ext_resource" and "path" in attrs:
						ext[attrs.get("id", "").strip('"')] = attrs["path"]
					cur = None
					if tag == "node":
						cur = {"attrs": attrs, "props": {}}
						nodes.append(cur)
					continue
			if cur is not None and (line.startswith("theme_override_") or line.startswith("script = ")):
				eq = line.find(" = ")
				if eq > 0:
					cur["props"][line[:eq]] = line[eq + 3:]
		for nd in nodes:
			props = nd["props"]
			attrs = nd["attrs"]
			typ = attrs.get("type", "")
			font_props = [k for k in props if k.startswith("theme_override_fonts/")]
			if not font_props:
				if typ in text_types and typ != "ProgressBar":
					no_font.append(f"{rel}::{attrs.get('name')} ({typ})")
					for k, v in props.items():
						if k.startswith("theme_override_font_sizes/"):
							default_sizes.add(int(float(v)))
				continue
			script = None
			rid = res_id(props.get("script", ""))
			if rid and rid[0] == "Ext":
				script = ext.get(rid[1])
			for fp in font_props:
				slot = fp.split("/", 1)[1]
				rid = res_id(props[fp])
				if not rid:
					continue
				key = ext.get(rid[1]) if rid[0] == "Ext" else f"{this}::{rid[1]}"
				size_prop = props.get(f"theme_override_font_sizes/{slot}_size")
				if size_prop is None and slot == "font":
					size_prop = props.get("theme_override_font_sizes/font_size")
				size = int(float(size_prop)) if size_prop is not None else DEFAULT_FONT_SIZE
				outlines = set()
				if _color_alpha(props.get("theme_override_colors/font_shadow_color"), 0.0) > 0:
					so = int(float(props.get("theme_override_constants/shadow_outline_size", RTL_DEFAULT_SHADOW_OUTLINE_SIZE)))
					if so > 0:
						outlines.add(so)
				osz = int(float(props.get("theme_override_constants/outline_size", 0)))
				if osz > 0 and _color_alpha(props.get("theme_override_colors/font_outline_color"), 1.0) > 0:
					outlines.add(osz)
				uses.append({
					"scene": rel, "node": attrs.get("name", "?"), "parent": attrs.get("parent", ""),
					"type": typ or "(inherited)", "slot": slot,
					"font": key, "size": size, "outlines": sorted(outlines),
					"script": script,
				})
	return uses, no_font, default_sizes


def default_font(defs: dict, warnings: list[str], godot) -> tuple[str | None, int]:
	"""(key, size) of the font that text without a font override is drawn with: the project's
	gui/theme/custom_font, else the font built into Godot (taken from the engine itself, see
	godot_api.default_font), at gui/theme/default_font_size. The key is None when the project
	sets no font and Godot is not available."""
	text = A.PORT.source("project.godot").read_text(encoding="utf-8", errors="replace")
	gui = re.search(r"^\[gui\]\s*$(.*?)(?=^\[|\Z)", text, re.M | re.S)
	gui = gui.group(1) if gui else ""
	m = re.search(r"^theme/default_font_size=(\d+)", gui, re.M)
	size = int(m.group(1)) if m else DEFAULT_FONT_SIZE
	m = re.search(r'^theme/custom_font="(res://[^"]+)"', gui, re.M)
	if m and m.group(1) in defs:
		return m.group(1), size
	if godot == "off":
		info = None
	else:
		import godot_api
		info = godot_api.default_font(godot)
	if info is None:
		warnings.append("no default font: the project sets no gui/theme/custom_font and Godot 4.5 was not "
			"found (set GODOTBLOX_GODOT) to take its built-in font from")
		return None, size
	data = sfnt_data(Path(info["file"]).read_bytes())
	if data is None:
		warnings.append("no default font: Godot's built-in font is a WOFF2 file, which needs the Python "
			"package brotli to read (pip install brotli), or set gui/theme/custom_font in the project")
		return None, size
	d = FontFileDef(DEFAULT_KEY, f"built into Godot ({info.get('name', '?')})")
	d.data = data
	d.antialiasing = int(info["antialiasing"])
	d.hinting = int(info["hinting"])
	d.subpixel = int(info["subpixel_positioning"])
	d.force_autohinter = bool(info["force_autohinter"])
	d.keep_rounding_remainders = bool(info["keep_rounding_remainders"])
	d.disable_embedded_bitmaps = bool(info["disable_embedded_bitmaps"])
	d.allow_system_fallback = bool(info["allow_system_fallback"])
	defs[DEFAULT_KEY] = d
	return DEFAULT_KEY, size


def fonts_in_scripts(files: list[str], defs: dict) -> dict[str, str]:
	"""{font key: script} of the fonts whose path a script holds."""
	found = {}
	for rel in files:
		if rel.endswith(".gd"):
			text = A.PORT.source(rel).read_text(encoding="utf-8", errors="ignore")
			for m in re.finditer(r"""["'](res://[^"'\n]+?\.(?:ttf|otf|woff2?|tres))["']""", text):
				if m.group(1) in defs:
					found.setdefault(m.group(1), rel)
	return found


def styled(defs: dict, entry: dict) -> str:
	"""The key of the font of a "use" entry: the font itself, or a copy with its settings."""
	import copy

	key = base_file_of(defs, entry["font"])
	d = defs[key]
	changes = {attr: type(getattr(d, attr))(entry[name]) for name, attr in STYLE_SETTINGS.items() if name in entry}
	if all(getattr(d, attr) == v for attr, v in changes.items()):
		return key
	made = copy.copy(d)
	for attr, v in changes.items():
		setattr(made, attr, v)
	made.caches, made.notes = {}, []
	made.origin = "settings of godotblox.json"
	made.key = f"{key}#{made.antialiasing}{made.hinting}{made.subpixel}{int(made.force_autohinter)}{int(made.keep_rounding_remainders)}{int(made.disable_embedded_bitmaps)}"
	made.style_of = key
	defs.setdefault(made.key, made)
	return made.key


def combo(entry: str) -> tuple[str, int]:
	"""'res://ui/big.ttf@32' -> ('res://ui/big.ttf', 32)"""
	key, _, size = entry.rpartition("@")
	if not key or not size.isdigit():
		raise SystemExit(f'godotblox.json: fonts: "{entry}" is not "res://font@size"')
	return key, int(size)


# --------------------------------------------------------------------------------------------
# character set
# --------------------------------------------------------------------------------------------

def collect_charset(files: list[str]):
	"""-> (all code points to rasterise, the subset that actually occurs in project files).
	Always included: ASCII 32..126, Latin-1 and Latin Extended-A.  Added: every non-ASCII
	character (and \\uXXXX escape) found in scripts, scenes, resources and text tables (.json,
	.csv, .po)."""
	observed = set(range(32, 127))
	esc = re.compile(r"\\u([0-9a-fA-F]{4})|\\U([0-9a-fA-F]{6})")
	for rel in files:
		low = rel.lower()
		if not (low.endswith((".gd", ".tscn", ".tres", ".json", ".csv", ".po")) or low == "project.godot"):
			continue
		try:
			text = A.PORT.source(rel).read_text(encoding="utf-8", errors="ignore")
		except OSError:
			continue
		if low.endswith(".tres") and re.match(r'\[gd_resource type="(FontFile|FontVariation)"', text):
			continue  # a font's own glyph caches say nothing about the text the game shows
		found = {ord(ch) for ch in set(text) if ord(ch) >= 0xA0}
		for m in esc.finditer(text):
			found.add(int(m.group(1) or m.group(2), 16))
		observed |= {c for c in found if c >= 0xA0 and not (0xD800 <= c <= 0xDFFF)
			and c not in (0xFEFF, 0xFFFD, 0xFFFE, 0xFFFF)}
	cps = observed | set(range(0xA0, 0x100)) | set(range(0x100, 0x180))
	return cps, observed


# --------------------------------------------------------------------------------------------
# FreeType rasterisation (TextServerAdvanced::_ensure_glyph)
# --------------------------------------------------------------------------------------------

def c_round(x: float) -> int:
	return int(math.floor(abs(x) + 0.5)) * (1 if x >= 0 else -1)


class Face:
	"""One font file at one size with one set of render settings."""

	def __init__(self, d: FontFileDef, size: int):
		import freetype

		self.ft = freetype
		self.d = d
		self.size = size
		self.sha = hashlib.sha1(d.data).hexdigest()
		self.face = freetype.Face(io.BytesIO(d.data))
		self.face.set_pixel_sizes(0, size)
		self.family = (self.face.family_name or b"font").decode("utf-8", "replace")
		self.style = (self.face.style_name or b"").decode("utf-8", "replace")
		self.aa = d.antialiasing != 0
		self.ascent = self.face.size.ascender / 64.0
		self.descent = -self.face.size.descender / 64.0
		sp = d.subpixel
		if sp == 3 or (sp == 1 and size <= SUBPIXEL_ONE_QUARTER_MAX_SIZE):
			self.subpixel = "quarter"
		elif sp == 2 or (sp == 1 and size <= SUBPIXEL_ONE_HALF_MAX_SIZE):
			self.subpixel = "half"
		else:
			self.subpixel = None
		self.phase_count = {"quarter": 4, "half": 2}.get(self.subpixel, 1)
		if (d.key, size) in SINGLE_PHASE:
			self.phase_count = 1
		flags = freetype.FT_LOAD_DEFAULT
		if d.hinting == 0:
			flags |= freetype.FT_LOAD_NO_HINTING
		elif d.hinting == 1:
			flags |= freetype.FT_LOAD_TARGET_LIGHT
		else:
			flags |= freetype.FT_LOAD_TARGET_NORMAL
		if d.force_autohinter:
			flags |= freetype.FT_LOAD_FORCE_AUTOHINT
		self.flags = flags
		self.mode = freetype.FT_RENDER_MODE_NORMAL if self.aa else freetype.FT_RENDER_MODE_MONO
		self.cache: dict = {}
		self._tt = None
		short = re.sub(r"[^A-Za-z0-9]+", "", self.family) or "Font"
		if self.style and self.style.lower() not in ("regular", "normal", "book"):
			short += "-" + re.sub(r"[^A-Za-z0-9]+", "", self.style)
		self.short = short

	def settings_key(self):
		d = self.d
		return (self.sha, self.size, d.antialiasing, d.hinting, d.force_autohinter, d.disable_embedded_bitmaps,
			self.subpixel, d.keep_rounding_remainders)

	def has_char(self, cp: int) -> bool:
		return self.face.get_char_index(cp) != 0

	def glyph_index(self, cp: int) -> int:
		return self.face.get_char_index(cp)

	def _bitmap(self, bm):
		import numpy as np

		w, h = bm.width, bm.rows
		if not w or not h:
			return np.zeros((0, 0), np.uint8)
		raw = np.array(bm.buffer, np.uint8).reshape(h, abs(bm.pitch))
		if bm.pixel_mode == self.ft.FT_PIXEL_MODE_MONO:
			return (np.unpackbits(raw, axis=1)[:, :w] * 255).astype(np.uint8)
		return raw[:, :w].copy()

	def render_index(self, gi: int, outline: int = 0, phase: int = 0):
		"""-> (alpha array, left, top) trimmed to the inked box; left/top as FreeType reports them
		(top = rows above the baseline)."""
		import numpy as np

		key = (gi, outline, phase)
		if key in self.cache:
			return self.cache[key]
		ft = self.ft
		flags = self.flags
		if outline or self.d.disable_embedded_bitmaps:
			flags |= ft.FT_LOAD_NO_BITMAP
		self.face.load_glyph(gi, flags)
		slot = self.face.glyph
		if phase and slot.format == ft.FT_GLYPH_FORMAT_OUTLINE:
			ft.FT_Outline_Translate(ft.byref(slot._FT_GlyphSlot.contents.outline), phase * 64 // self.phase_count, 0)
		if not outline:
			slot.render(self.mode)
			arr, left, top = self._bitmap(slot.bitmap), slot.bitmap_left, slot.bitmap_top
		else:
			if slot.format != ft.FT_GLYPH_FORMAT_OUTLINE:
				res = (np.zeros((0, 0), np.uint8), 0, 0)
				self.cache[key] = res
				return res
			stroker = ft.Stroker()
			stroker.set(int(outline * 16.0), ft.FT_STROKER_LINECAP_BUTT, ft.FT_STROKER_LINEJOIN_ROUND, 0)
			g = slot.get_glyph()
			g.stroke(stroker, True)
			bg = g.to_bitmap(self.mode, ft.Vector(0, 0), True)
			arr, left, top = self._bitmap(bg.bitmap), bg.left, bg.top
		if arr.size and arr.any():
			ys = np.nonzero(arr.any(axis=1))[0]
			xs = np.nonzero(arr.any(axis=0))[0]
			arr = arr[ys[0]:ys[-1] + 1, xs[0]:xs[-1] + 1]
			left += int(xs[0])
			top -= int(ys[0])
		else:
			arr, left, top = np.zeros((0, 0), np.uint8), 0, 0
		res = (arr, left, top)
		self.cache[key] = res
		return res

	# HarfBuzz applies the Latin locl substitutions in Noto Sans SC (digits
	# and ellipsis). Pick its default Latin forms for the single-codepoint API.
	def latin_forms(self):
		tt = self.ttfont()
		if "GSUB" not in tt:
			return {}
		t = tt["GSUB"].table
		out = {}
		for script in t.ScriptList.ScriptRecord:
			if script.ScriptTag != "latn" or not script.Script.DefaultLangSys:
				continue
			for idx in script.Script.DefaultLangSys.FeatureIndex:
				fr = t.FeatureList.FeatureRecord[idx]
				if fr.FeatureTag == "locl":
					for li in fr.Feature.LookupListIndex:
						for st in t.LookupList.Lookup[li].SubTable:
							for a, b in getattr(st, "mapping", {}).items():
								out[tt.getGlyphID(a)] = tt.getGlyphID(b)
		return out

	def advance_exact(self, gi: int) -> float:
		"""HarfBuzz hb-ft advance (FT_LOAD_NO_HINTING, 26.6) in pixels, as used by _shape_run."""
		v = abs(self.face.get_advance(gi, self.ft.FT_LOAD_DEFAULT | self.ft.FT_LOAD_NO_HINTING))
		return ((v + (1 << 9)) >> 10) / 64.0

	def ttfont(self):
		if self._tt is None:
			from fontTools.ttLib import TTFont

			self._tt = TTFont(io.BytesIO(self.d.data), lazy=True)
		return self._tt

	def layout_tables(self, needed: set[int], kern_chars: set[int]):
		"""GPOS 'kern' pair adjustments and GSUB 'liga'/'ccmp' ligatures that HarfBuzz applies by
		default. Kerning is limited to pairs of kern_chars (the characters that actually occur in
		the project), ligatures to the needed characters.
		-> (kerning {(l, r): px}, the same in font units, ligatures [(text, cp, glyph_index)])."""
		tt = self.ttfont()
		cmap = tt.getBestCmap() or {}
		name_to_cp: dict[str, int] = {}
		for cp in sorted(cmap):
			name_to_cp.setdefault(cmap[cp], cp)
		glyph_cps: dict[str, list[int]] = {}
		kern_cps: dict[str, list[int]] = {}
		for cp in needed:
			g = cmap.get(cp)
			if g is not None:
				glyph_cps.setdefault(g, []).append(cp)
				if cp in kern_chars:
					kern_cps.setdefault(g, []).append(cp)
		upem = tt["head"].unitsPerEm
		scale = self.size * 64.0 / upem

		def to_px(units):
			return c_round(units * scale) / 64.0

		kerning: dict[tuple[int, int], float] = {}
		kern_units: dict[tuple[int, int], int] = {}
		if "GPOS" in tt and tt["GPOS"].table.FeatureList is not None:
			table = tt["GPOS"].table
			lookups = []
			for fr in table.FeatureList.FeatureRecord:
				if fr.FeatureTag == "kern":
					for li in fr.Feature.LookupListIndex:
						if li not in lookups:
							lookups.append(li)
			for li in lookups:
				per_lookup: dict[tuple[str, str], int] = {}
				for st in table.LookupList.Lookup[li].SubTable:
					if hasattr(st, "ExtSubTable"):
						st = st.ExtSubTable
					if type(st).__name__ != "PairPos":
						continue
					cov = st.Coverage.glyphs
					if st.Format == 1:
						for g1, ps in zip(cov, st.PairSet):
							if g1 not in kern_cps:
								continue
							for pv in ps.PairValueRecord:
								g2 = pv.SecondGlyph
								if g2 in kern_cps and (g1, g2) not in per_lookup:
									per_lookup[(g1, g2)] = getattr(pv.Value1, "XAdvance", 0) or 0 if pv.Value1 else 0
					elif st.Format == 2:
						c1 = st.ClassDef1.classDefs if st.ClassDef1 else {}
						c2 = st.ClassDef2.classDefs if st.ClassDef2 else {}
						for g1 in cov:
							if g1 not in kern_cps:
								continue
							rec = st.Class1Record[c1.get(g1, 0)]
							for g2 in kern_cps:
								if (g1, g2) in per_lookup:
									continue
								v1 = rec.Class2Record[c2.get(g2, 0)].Value1
								per_lookup[(g1, g2)] = (getattr(v1, "XAdvance", 0) or 0) if v1 else 0
				for (g1, g2), units in per_lookup.items():
					if not units:
						continue
					for l in kern_cps[g1]:
						for r in kern_cps[g2]:
							kerning[(l, r)] = kerning.get((l, r), 0.0) + to_px(units)
							kern_units[(l, r)] = kern_units.get((l, r), 0) + units
		kerning = {k: v for k, v in kerning.items() if v}

		ligatures: list[tuple[str, int]] = []
		if "GSUB" in tt and tt["GSUB"].table.FeatureList is not None:
			table = tt["GSUB"].table
			lookups = []
			for fr in table.FeatureList.FeatureRecord:
				if fr.FeatureTag in ("liga", "ccmp", "clig", "rlig"):
					for li in fr.Feature.LookupListIndex:
						if li not in lookups:
							lookups.append(li)
			seen = set()
			for li in lookups:
				for st in table.LookupList.Lookup[li].SubTable:
					if hasattr(st, "ExtSubTable"):
						st = st.ExtSubTable
					if type(st).__name__ != "LigatureSubst":
						continue
					for first, ligs in st.ligatures.items():
						for lig in ligs:
							comps = [first] + list(lig.Component)
							if not all(c in glyph_cps for c in comps):
								continue
							textkey = "".join(chr(min(glyph_cps[c])) for c in comps)
							out = name_to_cp.get(lig.LigGlyph)
							# Charis names the output of liga "f_i" while the cmap's
							# compatibility character points to a separate "fi" glyph.
							if out is None:
								out = {"ff": 0xFB00, "fi": 0xFB01, "fl": 0xFB02,
									"ffi": 0xFB03, "ffl": 0xFB04}.get(textkey)
							if out is None:
								continue
							if textkey not in seen:
								seen.add(textkey)
								ligatures.append((textkey, out, tt.getGlyphID(lig.LigGlyph)))
		ligatures.sort(key=lambda t: (-len(t[0]), t[0]))
		return kerning, kern_units, ligatures


def verify_against_cache(d: FontFileDef):
	"""Compares FreeType renders with every glyph in the FontFile's embedded cache.
	-> (compared, mismatches, sizes)"""
	import numpy as np

	if not d.data or not d.caches:
		return 0, 0, []
	compared = bad = 0
	sizes = []
	faces: dict[int, Face] = {}
	for (ci, size, outline), c in sorted(d.caches.items()):
		if ci != 0 or not c["glyphs"]:
			continue
		face = faces.get(size)
		if face is None:
			face = faces[size] = Face(d, size)
		ok_here = 0
		for gi, g in c["glyphs"].items():
			ti = int(g.get("texture_idx", [-1])[0])
			if ti < 0:
				cached = (np.zeros((0, 0), np.uint8), 0, 0)
			else:
				tex = c["textures"].get(ti, {}).get("image")
				if tex is None or tex[0] != "LumAlpha8":
					continue
				_fmt, tw, th, raw = tex
				alpha = np.frombuffer(raw, np.uint8).reshape(th, tw, 2)[:, :, 1]
				x, y, gw, gh = (int(v) for v in g["uv_rect"])
				sub = alpha[y:y + gh, x:x + gw]
				ox, oy = g["offset"]
				left, top = int(ox), -int(oy)
				if sub.size and sub.any():
					ys = np.nonzero(sub.any(axis=1))[0]
					xs = np.nonzero(sub.any(axis=0))[0]
					cached = (sub[ys[0]:ys[-1] + 1, xs[0]:xs[-1] + 1], left + int(xs[0]), top - int(ys[0]))
				else:
					cached = (np.zeros((0, 0), np.uint8), 0, 0)
			arr, left, top = face.render_index(gi & 0xFFFFFF, outline)
			same = arr.shape == cached[0].shape and (left, top) == (cached[1], cached[2]) and np.array_equal(arr, cached[0])
			if same and not outline and "advance" in g:
				face.face.load_glyph(gi & 0xFFFFFF, face.flags | face.ft.FT_LOAD_NO_BITMAP)
				same = abs(face.face.glyph.advance.x / 64.0 - g["advance"][0]) < 1e-6
			compared += 1
			ok_here += same
			bad += not same
		if not outline and "ascent" in c:
			if abs(c["ascent"] - face.ascent) > 1e-6 or abs(c.get("descent", face.descent) - face.descent) > 1e-6:
				bad += 1
		sizes.append((size, outline, ok_here, len(c["glyphs"])))
	return compared, bad, sizes


# --------------------------------------------------------------------------------------------
# atlas packing
# --------------------------------------------------------------------------------------------

def pack(items):
	"""items: list of (key, alpha array). Shelf packing with 1 px padding into pages of at most
	1024x1024. -> (pages [np array], placement {key: (page, x, y)})"""
	import numpy as np

	boxes = [(k, a) for k, a in items if a.size]
	if not boxes:
		return [], {}
	area = sum((a.shape[1] + PAD) * (a.shape[0] + PAD) for _k, a in boxes)
	maxw = max(a.shape[1] for _k, a in boxes) + 2 * PAD
	width = 64
	while width < MAX_PAGE and (width * width < area * 1.2 or width < maxw):
		width *= 2
	boxes.sort(key=lambda t: (-t[1].shape[0], -t[1].shape[1], t[0]))
	pages = []
	placement = {}
	canvas = None
	x = y = shelf = 0

	def new_page():
		nonlocal canvas, x, y, shelf
		canvas = np.zeros((MAX_PAGE, width), np.uint8)
		pages.append([canvas, 0])
		x = y = PAD
		shelf = 0

	new_page()
	for key, a in boxes:
		h, w = a.shape
		if x + w + PAD > width:
			x = PAD
			y += shelf + PAD
			shelf = 0
		if y + h + PAD > MAX_PAGE:
			new_page()
		canvas[y:y + h, x:x + w] = a
		placement[key] = (len(pages) - 1, x, y)
		x += w + PAD
		shelf = max(shelf, h)
		pages[-1][1] = max(pages[-1][1], y + h + PAD)
	return [c[:used] for c, used in pages], placement


def png_bytes(alpha) -> bytes:
	"""White glyphs, coverage in alpha."""
	import numpy as np
	from PIL import Image

	h, w = alpha.shape
	rgba = np.empty((h, w, 4), np.uint8)
	rgba[:, :, :3] = 255
	rgba[:, :, 3] = alpha
	buf = io.BytesIO()
	Image.fromarray(rgba, "RGBA").save(buf, "PNG", optimize=True)
	return buf.getvalue()


# --------------------------------------------------------------------------------------------
# main
# --------------------------------------------------------------------------------------------

def sanitize(name: str) -> str:
	return re.sub(r"[^A-Za-z0-9_\-]+", "_", name).strip("_")


def module_base_name(key: str) -> str:
	if "::" in key:
		path, sub = key.split("::", 1)
		return sanitize(Path(path).stem + "_" + sub)
	return sanitize(Path(key).stem)


def run(args, assets_module) -> int:
	global A
	A = assets_module
	import numpy as np  # noqa: F401 - fail early when missing

	t0 = time.time()
	print("[fonts]")
	files = A.game_files()
	out_dir = A.GEN / "fonts"
	warnings: list[str] = []
	config = A.PORT.config.get("fonts") or {}
	SINGLE_PHASE.clear()
	SINGLE_PHASE.update(combo(e) for e in config.get("single_phase", []))

	defs = load_font_defs(files)
	uses, no_font_nodes, default_sizes = scan_usage(files)
	charset, observed = collect_charset(files)
	default_key, default_size = default_font(defs, warnings, getattr(args, "godot", None))

	# ---- combinations in use -------------------------------------------------------------------
	# (FontFile key, size) -> {"outlines": set, "users": [...]}
	combos: dict[tuple[str, int], dict] = {}

	def need(file_key: str, size: int, outlines=(), user=None):
		c = combos.setdefault((file_key, size), {"outlines": set(), "users": []})
		c["outlines"].update(outlines)
		if user:
			c["users"].append(user)

	variation_users: dict[str, list[str]] = {}
	for u in uses:
		d = defs.get(u["font"])
		if d is None:
			warnings.append(f"{u['scene']}::{u['node']}: unknown font resource {u['font']}")
			continue
		base = base_file_of(defs, u["font"])
		if base is None:
			warnings.append(f"{u['scene']}::{u['node']}: font variation without a base font ({u['font']})")
			continue
		where = f"{u['scene']}::{u['parent']}/{u['node']}"
		if d.kind == "variation":
			variation_users.setdefault(u["font"], []).append(where)
		need(base, u["size"], u["outlines"], where)
		u["base"] = base
	if default_key:
		for size in sorted(default_sizes | {default_size}):
			need(default_key, size, (), "text without a font override")
	for entry in [*config.get("extra", []), *config.get("single_phase", [])]:
		key, size = combo(entry)
		if key in defs and base_file_of(defs, key):
			need(base_file_of(defs, key), size, (), "fonts of godotblox.json")
		else:
			warnings.append(f"godotblox.json: fonts: {key} is not a font of the game")
	for entry in config.get("use", []):
		font = default_key if entry.get("font") == "default" else entry.get("font")
		if font not in defs or not base_file_of(defs, font) or not entry.get("sizes"):
			warnings.append(f"godotblox.json: fonts.use: {json.dumps(entry)} needs a font of the game and sizes")
			continue
		key = styled(defs, {**entry, "font": font})
		for size in entry["sizes"]:
			need(key, int(size), entry.get("outlines", ()), "fonts of godotblox.json")
	hook = A.PORT.hook("font_uses")
	if hook:
		hook(uses, defs, need)

	grids = {key: pixel_grid(d.data) for key, d in defs.items() if d.kind == "file"}
	built = {defs[key].style_of or key for key, _size in combos}
	for font, script in sorted(fonts_in_scripts(files, defs).items()):
		key = base_file_of(defs, font)
		if key and defs[key].data and (grids[key] or key not in built):
			need(key, grids[key] or default_size, (), f"path in {script}")

	# emulated system fallback: full modules now, "?" (only missing characters) modules later
	sysfb: list[tuple[int, list[tuple[str, int, bool]]]] = []
	for max_size, entries in config.get("system_fallback", []):
		mods = []
		for e in entries:
			only_missing = e.startswith("?")
			key, size = combo(e.lstrip("?"))
			if key in defs:
				mods.append((key, int(size), only_missing))
			else:
				warnings.append(f"system fallback font {key} not found")
		sysfb.append((max_size, mods))

	def sysfb_entries(size: int):
		for max_size, mods in sysfb:
			if size <= max_size:
				return mods
		return []

	for (key, size) in list(combos):
		for fkey, fsize, only_missing in sysfb_entries(size):
			if not only_missing and (fkey, fsize) != (key, size):
				need(fkey, fsize, (), "system fallback emulation")

	# ---- faces ---------------------------------------------------------------------------------
	faces: dict[tuple, Face] = {}

	def face_for(file_key: str, size: int) -> Face | None:
		d = defs[file_key]
		if not d.data:
			return None
		probe = Face(d, size)
		k = probe.settings_key()
		if k not in faces:
			faces[k] = probe
		return faces[k]

	def identity(file_key: str, size: int):
		real = []
		for k in chain_of(defs, file_key):
			f = face_for(k, size)
			if f is not None and f not in real:
				real.append(f)
		return real

	# ---- verification against the embedded caches ---------------------------------------------
	total_cmp = total_bad = 0
	verify_lines = []
	checked = set()
	for key, d in sorted(defs.items()):
		if d.kind != "file" or not d.data or not d.caches:
			continue
		sig = (hashlib.sha1(d.data).hexdigest(), d.antialiasing, d.hinting,
			json.dumps(sorted((list(k), sorted(v["glyphs"])) for k, v in d.caches.items())))
		if sig in checked:
			verify_lines.append(f"    {key}: same font data and cache as an already checked resource")
			continue
		checked.add(sig)
		compared, bad, sizes = verify_against_cache(d)
		total_cmp += compared
		total_bad += bad
		detail = ", ".join(f"{s}px" + (f"/outline {o}" if o else "") + f": {ok}/{n}" for s, o, ok, n in sizes)
		verify_lines.append(f"    {key}: {compared - bad}/{compared} cached glyphs identical ({detail})")

	# ---- modules -------------------------------------------------------------------------------
	# A module is identified by the real faces of a fallback chain; several resources share one.
	modules: dict[tuple, dict] = {}
	combo_module: dict[tuple[str, int], str] = {}
	names_taken: set[str] = set()
	file_keys = sorted((k for k, d in defs.items() if d.kind == "file"),
		key=lambda k: (("::" in k), k))

	def best_name(ident, size):
		for k in file_keys:      # prefer a font file over a sub-resource that resolves to these faces
			real = identity(k, size)
			if real and tuple(f.settings_key() for f in real) == ident:
				return module_base_name(k)
		return None

	def module_for(file_key: str, size: int, restrict=None):
		real = identity(file_key, size)
		if not real:
			warnings.append(f"{file_key}@{size}: no font data anywhere in the fallback chain")
			return None
		ident = tuple(f.settings_key() for f in real)
		mkey = (ident, size, restrict is not None)
		mod = modules.get(mkey)
		if mod is None:
			base = best_name(ident, size) or module_base_name(file_key)
			name = f"{base}_{size}"
			n = 2
			while name in names_taken:
				name = f"{base}_{size}_{n}"
				n += 1
			names_taken.add(name)
			mod = modules[mkey] = {"name": name, "size": size, "faces": real, "outlines": set(),
				"resources": [], "restrict": restrict, "ident": ident}
		if file_key not in mod["resources"]:
			mod["resources"].append(file_key)
		return mod

	kern_units: dict[str, dict] = {}  # font data -> {(left, right): units}

	def resolve_glyphs(mod):
		wanted = charset if mod["restrict"] is None else mod["restrict"]
		glyphs = {}
		missing = []
		for cp in sorted(wanted):
			for fi, face in enumerate(mod["faces"]):
				gi = face.glyph_index(cp)
				if gi:
					glyphs[cp] = (fi, gi)
					break
			else:
				missing.append(cp)
		kerning = {}
		ligatures = []
		for fi, face in enumerate(mod["faces"]):
			have = {cp for cp, (f, _gi) in glyphs.items() if f == fi}
			k, units, l = face.layout_tables(have, observed)
			kerning.update(k)
			if fi == 0:
				kern_units.setdefault(face.sha, {}).update(units)
			ligatures += l
			forms = face.latin_forms()
			for cp in have:
				gi = glyphs[cp][1]
				if gi in forms:
					glyphs[cp] = fi, forms[gi]
			for _text, out_cp, gi in l:
				glyphs.setdefault(out_cp, (fi, gi))
		# HarfBuzz synthesizes narrow no-break space at half the ordinary
		# space advance if there is no entry in this font's cmap.
		mod["synthetic_space"] = 0x202F in missing and 32 in glyphs
		if mod["synthetic_space"]:
			glyphs[0x202F] = glyphs[32]
			missing.remove(0x202F)
		mod["glyph_src"] = glyphs
		mod["missing"] = missing
		mod["kerning"] = kerning
		mod["ligatures"] = [(t, o) for t, o, _ in ligatures if o in glyphs]

	for file_key, size in sorted(combos, key=lambda c: (file_keys.index(c[0]) if c[0] in file_keys else 1e9, c[1])):
		mod = module_for(file_key, size)
		if mod is None:
			continue
		mod["outlines"].update(combos[(file_key, size)]["outlines"])
		combo_module[(file_key, size)] = mod["name"]
	for mod in list(modules.values()):
		resolve_glyphs(mod)
	by_name = {m["name"]: m for m in modules.values()}

	# system fallback lists per module; build the "only missing characters" modules
	sys_keys: dict[str, list[tuple[str, int]]] = {}
	pending: dict[tuple[str, int], set[int]] = {}
	for mod in list(modules.values()):
		still = set(mod["missing"])
		names = []
		for fkey, fsize, only_missing in sysfb_entries(mod["size"]):
			if only_missing:
				if still and (fkey, fsize) not in combo_module:
					pending.setdefault((fkey, fsize), set()).update(still)
				names.append((fkey, fsize))
				continue
			name = combo_module.get((fkey, fsize))
			if name and name != mod["name"]:
				names.append((fkey, fsize))
				still -= set(by_name[name]["glyph_src"])
		sys_keys[mod["name"]] = names
	for (fkey, fsize), chars in sorted(pending.items()):
		mod = module_for(fkey, fsize, restrict=chars)
		if mod is not None:
			resolve_glyphs(mod)
			combo_module[(fkey, fsize)] = mod["name"]
			by_name[mod["name"]] = mod
			combos.setdefault((fkey, fsize), {"outlines": set(), "users": ["system fallback emulation (rare characters only)"]})
	sys_lists = {name: [combo_module[e] for e in lst if e in combo_module and combo_module[e] != name]
		for name, lst in sys_keys.items()}
	# Small text can use the substitute faces in shadows and outlines. The substitutes of
	# large text get none: that would multiply big atlases for the rare character.
	for name, lst in sys_lists.items():
		if by_name[name]["size"] <= 24:
			for fb in lst:
				by_name[fb]["outlines"].update(by_name[name]["outlines"])

	# ---- rasterise -----------------------------------------------------------------------------
	from assets_godot import load_mono_cache

	load_mono_cache(modules.values(), A.GEN, getattr(args, "godot", None))
	face_items = {}
	for mod in modules.values():
		for cp, (fi, gi) in mod["glyph_src"].items():
			face = mod["faces"][fi]
			items = face_items.setdefault(face, {})
			for o in {0, *mod["outlines"]}:
				if (cp, o, 0) not in items:
					items[cp, o, 0] = face.render_index(gi, o)

	# Store only phases that differ from a translated copy of the base image
	# (pixel fonts usually need a distinct bitmap at half a pixel).
	subpixel_notes = []
	for mod in modules.values():
		face = mod["faces"][0]
		mod["subpixel_offsets"] = None
		mod["variants"] = {}
		if face.phase_count == 1:
			continue
		offsets = []
		for q in range(1, face.phase_count):
			shift = int(q * 2 >= face.phase_count)
			offsets.append(shift)
			for o in sorted({0, *mod["outlines"]}):
				variants = []
				for cp, (fi, gi) in sorted(mod["glyph_src"].items()):
					if fi:
						continue
					base, bl, bt = face.render_index(gi, o)
					a, left, top = face.render_index(gi, o, q)
					if np.array_equal(a, base) and (not a.size or (left == bl + shift and top == bt)):
						continue
					face_items[face][cp, o, q] = a, left, top
					variants.append(cp)
				if variants:
					mod["variants"].setdefault(o, {})[q] = variants
		mod["subpixel_offsets"] = offsets
		count = sum(len(v) for phases in mod["variants"].values() for v in phases.values())
		subpixel_notes.append(f"    {mod['name']}: {count} phase-specific rectangles including outlines")

	# ---- pack + write pages --------------------------------------------------------------------
	face_pages: dict[Face, list[str]] = {}
	face_place: dict[Face, dict] = {}
	page_sizes: dict[str, tuple[int, int]] = {} # file -> width and height
	expected_files: set[str] = set()
	page_count = page_pixels = page_bytes = 0
	copier = A.DevCopier(args, "fonts")
	used_tags: dict[str, Face] = {}
	for face in sorted(face_items, key=lambda f: (f.short, f.size, f.aa, f.d.hinting, f.sha)):
		tag = f"{face.short}_{face.size}_{'aa' if face.aa else 'mono'}"
		if tag in used_tags:
			tag += f"_h{face.d.hinting}_{face.sha[:6]}"
		used_tags[tag] = face
		items = face_items[face]
		pages, placement = pack([(k, v[0]) for k, v in sorted(items.items())])
		names = []
		for i, page in enumerate(pages):
			fname = f"{tag}_{i}.png"
			blob = png_bytes(page)
			A.write_if_changed(out_dir / fname, blob)
			copier.copy(out_dir / fname, "_fonts/" + fname)
			names.append(fname)
			expected_files.add(fname)
			page_sizes[fname] = (page.shape[1], page.shape[0])
			page_count += 1
			page_pixels += page.shape[0] * page.shape[1]
			page_bytes += len(blob)
		face_pages[face] = names
		face_place[face] = placement
		face.gray_glyphs = any(((a > 0) & (a < 255)).any() for (cp, o, q), (a, _l, _t) in items.items() if a.size and o == 0)
		face.gray_any = any(((a > 0) & (a < 255)).any() for a, _l, _t in items.values() if a.size)

	# ---- write modules -------------------------------------------------------------------------
	module_data = {}   # name -> python structure (also used by the preview renderer)
	for mod in sorted(modules.values(), key=lambda m: m["name"]):
		real = mod["faces"]
		pages: list[str] = []
		page_index: dict[str, int] = {}

		def page_no(face, local, _pages=pages, _index=page_index):
			fname = face_pages[face][local]
			if fname not in _index:
				_pages.append(fname)
				_index[fname] = len(_pages)
			return _index[fname]

		primary = real[0]
		subpixel = primary.subpixel
		def rectangle(face, cp, outline=0, phase=0):
			key = (cp, outline, phase)
			arr, left, top = face_items[face][key]
			if not arr.size:
				return [0] * 7
			pg, x, y = face_place[face][key]
			return [page_no(face, pg), x, y, int(arr.shape[1]), int(arr.shape[0]), int(left), -int(top)]

		glyph_out = {}
		frac_adv = 0
		for cp, (fi, gi) in sorted(mod["glyph_src"].items()):
			face = real[fi]
			exact = face.advance_exact(gi)
			if cp == 0x202F and mod["synthetic_space"]:
				exact = math.floor(exact * 32) / 64
			entry = rectangle(face, cp) + [c_round(exact)]
			extra = {}
			if fi != 0:
				extra["f"] = fi + 1
			if not exact.is_integer():
				frac_adv += 1
				extra["a"] = exact
			glyph_out[cp] = (entry, extra)
		outlines_out = {}
		for o in sorted(mod["outlines"]):
			og = {}
			for cp, (fi, gi) in sorted(mod["glyph_src"].items()):
				r = rectangle(real[fi], cp, o)
				if r[0]:
					og[cp] = r
			outlines_out[o] = og
		variants_out = {
			o: {q: {cp: rectangle(primary, cp, o, q) for cp in cps} for q, cps in phases.items()}
			for o, phases in mod["variants"].items()
		}
		data = {
			"name": mod["name"], "size": mod["size"],
			"ascent": max(f.ascent for f in real), "descent": max(f.descent for f in real),
			"antialiased": any(f.gray_any for f in real),
			"gray_glyphs": any(f.gray_glyphs for f in real),
			"subpixel": subpixel or False,
			"subpixel_offsets": mod["subpixel_offsets"],
			"keep_rounding_remainders": bool(primary.d.keep_rounding_remainders),
			"fractional_advances": frac_adv,
			"faces": [{"name": f.short, "family": f.family, "ascent": f.ascent, "descent": f.descent,
				"antialiasing": f.d.antialiasing, "hinting": f.d.hinting} for f in real],
			"pages": pages, "glyphs": glyph_out, "outlines": outlines_out,
			"variants": variants_out,
			"kerning": mod["kerning"], "ligatures": mod["ligatures"],
			"missing": mod["missing"], "resources": sorted(mod["resources"]),
			"restricted": mod["restrict"] is not None,
			"system_fallback": sys_lists.get(mod["name"], []),
		}
		data["line_height"] = data["ascent"] + data["descent"]
		module_data[mod["name"]] = data

		L = [A.HEADER % "fonts"]
		L.append(f"-- {', '.join(data['resources'])} at {data['size']} px"
			+ (" (only the characters other fallback fonts lack)" if data["restricted"] else "") + "\n")
		L.append("-- glyphs[codepoint] = {page, x, y, w, h, offset_x, offset_y, advance [, f = face] [, a = exact advance]}\n")
		L.append("-- page 0 = nothing to draw. See docs/ASSETS.md (Fonts).\n")
		L.append("return {\n")
		L.append(f"\tname = {A.lua_str(data['name'])},\n\tsize = {data['size']},\n")
		L.append(f"\tascent = {A.lua_num(data['ascent'])},\n\tdescent = {A.lua_num(data['descent'])},\n")
		L.append(f"\tline_height = {A.lua_num(data['line_height'])},\n")
		L.append(f"\tantialiased = {A.lua_num(data['antialiased'])},\n")
		L.append(f"\tsubpixel = {A.lua_str(subpixel) if subpixel else 'false'},\n")
		if data["subpixel_offsets"] is not None:
			L.append("\tsubpixel_offsets = {0, " + ", ".join(str(v) for v in data["subpixel_offsets"]) + "},\n")
		L.append(f"\tkeep_rounding_remainders = {A.lua_num(data['keep_rounding_remainders'])},\n")
		L.append("\tfaces = {\n")
		for f in data["faces"]:
			L.append(f"\t\t{{name = {A.lua_str(f['name'])}, ascent = {A.lua_num(f['ascent'])}, descent = {A.lua_num(f['descent'])}}},\n")
		L.append("\t},\n")
		L.append("\tpages = {" + ", ".join(A.lua_str(p) for p in pages) + "},\n")
		L.append("\tpage_sizes = {" + ", ".join("{%d, %d}" % page_sizes[p] for p in pages) + "},\n")
		L.append("\tglyphs = {\n")
		for cp, (entry, extra) in glyph_out.items():
			parts = [A.lua_num(v) for v in entry]
			for k in sorted(extra):
				parts.append(f"{k} = {A.lua_num(extra[k])}")
			L.append(f"\t\t[{cp}] = {{{', '.join(parts)}}},\n")
		L.append("\t},\n")
		if outlines_out:
			L.append("\toutlines = {\n")
			for o, og in outlines_out.items():
				L.append(f"\t\t[{o}] = {{\n")
				for cp, entry in og.items():
					L.append(f"\t\t\t[{cp}] = {{{', '.join(str(v) for v in entry)}}},\n")
				L.append("\t\t},\n")
			L.append("\t},\n")
		if variants_out:
			L.append("\tvariants = {\n")
			for o, phases in variants_out.items():
				L.append(f"\t\t[{o}] = {{\n")
				for q, rects in phases.items():
					L.append(f"\t\t\t[{q}] = {{\n")
					for cp, entry in rects.items():
						L.append(f"\t\t\t\t[{cp}] = {{{','.join(map(str, entry))}}},\n")
					L.append("\t\t\t},\n")
				L.append("\t\t},\n")
			L.append("\t},\n")
		kern_items = [((l, r), v) for (l, r), v in sorted(data["kerning"].items()) if l < 65536 and r < 65536]
		if kern_items:
			L.append("\tkerning = {\n")
			for (l, r), v in kern_items:
				L.append(f"\t\t[{l * 65536 + r}] = {A.lua_num(v)},\n")
			L.append("\t},\n")
		if data["ligatures"]:
			L.append("\tligatures = {\n")
			for text, out_cp in data["ligatures"]:
				L.append(f"\t\t{{{A.lua_str(text)}, {out_cp}}},\n")
			L.append("\t},\n")
		L.append("}\n")
		A.write_if_changed(out_dir / f"{mod['name']}.luau", "".join(L))
		expected_files.add(f"{mod['name']}.luau")

	# ---- index ---------------------------------------------------------------------------------
	# every FontFile resource whose chain resolves to a generated module (also unused aliases)
	units_names: dict[str, str] = {}

	def units_module(d: FontFileDef):
		"""Writes the metrics of a font in its own units, from which the runtime works out what
		a size without an atlas measures. -> module name"""
		if not d.data:
			return None
		sha = hashlib.sha1(d.data).hexdigest()
		if sha in units_names:
			return units_names[sha]
		from fontTools.ttLib import TTFont

		face = Face(d, DEFAULT_FONT_SIZE)
		tt = TTFont(io.BytesIO(d.data), lazy=True)
		metrics = tt["hmtx"]
		order = tt.getGlyphOrder()
		wanted = set(charset)
		sources: dict[int, int] = {}
		for mod in modules.values():
			if mod["faces"][0].sha == sha:
				sources.update({cp: gi for cp, (fi, gi) in mod["glyph_src"].items() if fi == 0})
		for cp in wanted - set(sources):
			if face.glyph_index(cp):
				sources[cp] = face.glyph_index(cp)
		name = "units_" + module_base_name(d.key.split("#")[0])
		while name in units_names.values():
			name += "_"
		units_names[sha] = name
		L = [A.HEADER % "fonts", f"-- {d.key.split('#')[0]}: metrics in font units. See docs/ASSETS.md (Fonts).\n", "return {\n"]
		L.append(f"\tfamily = {A.lua_str((face.face.family_name or b'').decode('utf-8', 'replace'))},\n")
		L.append(f"\tupem = {face.face.units_per_EM},\n\tascender = {face.face.ascender},\n\tdescender = {face.face.descender},\n")
		L.append(f"\tround = {A.lua_num(bool(tt['head'].flags & 8))},\n\tadvances = {{\n")
		for cp in sorted(sources):
			L.append(f"\t\t[{cp}] = {metrics[order[sources[cp]]][0]},\n")
		L.append("\t},\n")
		pairs = [(l * 65536 + r, v) for (l, r), v in sorted(kern_units.get(sha, {}).items()) if v and l < 65536 and r < 65536]
		if pairs:
			L.append("\tkerning = {\n" + "".join(f"\t\t[{k}] = {v},\n" for k, v in pairs) + "\t},\n")
		L.append("}\n")
		A.write_if_changed(out_dir / f"{name}.luau", "".join(L))
		expected_files.add(f"{name}.luau")
		return name

	ident_sizes: dict[tuple, dict[int, str]] = {}
	for (ident, size, _restricted), mod in modules.items():
		ident_sizes.setdefault(ident, {})[size] = mod["name"]
	index_fonts = {}
	for key in file_keys:
		d = defs[key]
		sizes = {}
		for size in sorted({m["size"] for m in modules.values()}):
			real = identity(key, size)
			if real:
				name = ident_sizes.get(tuple(f.settings_key() for f in real), {}).get(size)
				if name:
					sizes[size] = name
		if sizes:
			index_fonts[key] = {"kind": "file", "sizes": sizes, "empty_primary": not d.data,
				"units": units_module(d), "grid": grids.get(key) or grids.get(d.style_of),
				"settings": {name: getattr(d, attr) for name, attr in STYLE_SETTINGS.items()},
				"styles": {f"{o.antialiasing},{o.hinting},{o.subpixel}": o.key for _k, o in sorted(defs.items())
					if o.kind == "file" and o.style_of == key},
				"system_fallback": {size: sys_lists.get(name, []) for size, name in sizes.items()}}
	for key, d in sorted(defs.items()):
		if d.kind == "variation":
			base = base_file_of(defs, key)
			if base in index_fonts:
				index_fonts[key] = {"kind": "variation", "base": d.base, "spacing": d.spacing}

	L = [A.HEADER % "fonts"]
	L.append("-- Font resource path -> atlas modules. See docs/ASSETS.md (Fonts).\n")
	L.append("-- Sub-resources of scenes/resources are keyed \"res://file::<sub-resource id>\".\n")
	L.append("return {\n")
	L.append(f"\tdefault_size = {default_size},\n")
	L.append(f"\tpage_prefix = \"rbxasset://{A.PORT.content}/_fonts/\",\n")
	if default_key:
		L.append(f"\tdefault = {A.lua_str(default_key)},\n")
	L.append("\tfonts = {\n")
	for key in sorted(index_fonts):
		e = index_fonts[key]
		if e["kind"] == "file":
			sizes = ", ".join(f"[{s}] = {A.lua_str(n)}" for s, n in sorted(e["sizes"].items()))
			sf = ", ".join(f"[{s}] = {{{', '.join(A.lua_str(n) for n in names)}}}" for s, names in sorted(e["system_fallback"].items()))
			chain = ", ".join(A.lua_str(path) for path in chain_of(defs, key))
			L.append(f"\t\t[{A.lua_str(key)}] = {{kind = \"file\", sizes = {{{sizes}}}, "
				f"chain = {{{chain}}}, empty_primary = {A.lua_num(e['empty_primary'])}, system_fallback = {{{sf}}}, "
				+ (f"units = {A.lua_str(e['units'])}, " if e["units"] else "")
				+ (f"grid = {e['grid']}, " if e["grid"] else "")
				+ f"settings = {{{', '.join(f'{n} = {A.lua_num(v)}' for n, v in e['settings'].items())}}}, "
				f"styles = {{{', '.join(f'[{A.lua_str(k)}] = {A.lua_str(v)}' for k, v in e['styles'].items())}}}}},\n")
		else:
			sp = e["spacing"]
			L.append(f"\t\t[{A.lua_str(key)}] = {{kind = \"variation\", base = {A.lua_str(e['base'])}, "
				f"spacing = {{top = {sp['top']}, bottom = {sp['bottom']}, space = {sp['space']}, glyph = {sp['glyph']}}}}},\n")
	L.append("\t},\n")
	L.append("\tmodules = {\n")
	for name in sorted(module_data):
		md = module_data[name]
		L.append(f"\t\t[{A.lua_str(name)}] = {{size = {md['size']}, pages = {{{', '.join(A.lua_str(p) for p in md['pages'])}}}, "
			f"restricted = {A.lua_num(md['restricted'])}, "
			f"system_fallback = {{{', '.join(A.lua_str(n) for n in md['system_fallback'])}}}}},\n")
	L.append("\t},\n")
	L.append("}\n")
	A.write_if_changed(out_dir / "index.luau", "".join(L))
	expected_files.add("index.luau")

	# ---- usage.json (machine readable investigation result) ------------------------------------
	usage = {
		"coverage": {
			name: {
				"missing_from_resource": [f"U+{cp:04X}" for cp in md["missing"]],
				"missing_after_substitutes": [f"U+{cp:04X}" for cp in md["missing"]
					if not any(cp in module_data[fb]["glyphs"] for fb in md["system_fallback"])],
			}
			for name, md in module_data.items() if not md["restricted"]
		},
		"combinations": [
			{"font": k, "size": s, "module": combo_module.get((k, s)), "outline_sizes": sorted(c["outlines"]),
			 "used_by": sorted(set(c["users"]))}
			for (k, s), c in sorted(combos.items())
		],
		"variations": {k: {"base": d.base, "spacing": d.spacing, "used_by": sorted(variation_users.get(k, []))}
			for k, d in sorted(defs.items()) if d.kind == "variation"},
		"nodes": uses,
		"text_nodes_without_font_override": no_font_nodes,
	}
	A.write_if_changed(out_dir / "usage.json", json.dumps(usage, ensure_ascii=False, indent=1, sort_keys=True) + "\n")
	expected_files.add("usage.json")

	# ---- previews ------------------------------------------------------------------------------
	n_prev = 0 if getattr(args, "no_preview", False) else render_previews(module_data, out_dir)

	# ---- clean stale outputs -------------------------------------------------------------------
	stale = 0
	if out_dir.is_dir():
		for p in out_dir.iterdir():
			if p.is_file() and p.suffix in (".png", ".luau", ".json") and p.name not in expected_files:
				p.unlink()
				stale += 1
	if getattr(args, "prune", False):
		copier.prune("_fonts", (".png",))

	# ---- report --------------------------------------------------------------------------------
	print(f"  font resources: {sum(1 for d in defs.values() if d.kind == 'file')} FontFile, "
		f"{sum(1 for d in defs.values() if d.kind == 'variation')} FontVariation; "
		f"{len(uses)} scene nodes override a font; "
		f"{len(no_font_nodes)} text nodes use the default font ({default_key or 'none available'})")
	for msg in no_font_nodes[:10]:
		print(f"    default font: {msg}")
	print(f"  character set: {len(charset)} code points "
		f"({sum(1 for c in charset if 0x4E00 <= c <= 0x9FFF)} CJK ideographs, "
		f"{sum(1 for c in charset if 0x3040 <= c <= 0x30FF)} kana, {sum(1 for c in charset if 0x400 <= c <= 0x52F)} Cyrillic); "
		f"{len(observed)} of them occur in project files")
	print("  font file settings (as Godot applies them):")
	for key in file_keys:
		d = defs[key]
		used = sorted(s for (k, s) in combos if k == key)
		aa = {0: "none", 1: "gray"}.get(d.antialiasing, str(d.antialiasing))
		hint = {0: "none", 1: "light", 2: "normal"}.get(d.hinting, str(d.hinting))
		sp = {0: "off", 1: "auto", 2: "half", 3: "quarter"}.get(d.subpixel, str(d.subpixel))
		print(f"    {key}: {'%d bytes' % len(d.data) if d.data else 'NO DATA'}, aa={aa}, hinting={hint}, subpixel={sp}, "
			f"keep_rounding_remainders={str(d.keep_rounding_remainders).lower()}, "
			f"fallbacks={d.fallbacks or '-'}, sizes in use={used or '-'}")
		for nmsg in d.notes:
			print(f"      note: {nmsg}")
	print("  combinations (font resource @ size -> module; outline sizes; users):")
	for (k, s), c in sorted(combos.items()):
		users = sorted(set(c["users"]))
		print(f"    {k} @ {s} -> {combo_module.get((k, s))}; outlines {sorted(c['outlines']) or '-'}"
			+ f"; {len(users)} users" + (f" (e.g. {users[0]})" if users else ""))
	print("  font variations:")
	for k, d in sorted(defs.items()):
		if d.kind == "variation":
			print(f"    {k}: base {d.base}, spacing {d.spacing}, {len(variation_users.get(k, []))} users"
				+ "".join(f"; note: {n}" for n in d.notes))
	print("  check against the glyph caches embedded in FontFile resources:")
	for line in verify_lines:
		print(line)
	print(f"    total: {total_cmp - total_bad}/{total_cmp} identical" + ("" if not total_bad else "  <-- MISMATCH"))
	print(f"  modules ({len(module_data)}):")
	for name in sorted(module_data):
		md = module_data[name]
		luau_size = (out_dir / f"{name}.luau").stat().st_size
		print(f"    {name}: {len(md['glyphs'])} glyphs, ascent {md['ascent']:g} descent {md['descent']:g}, "
			f"glyphs {'gray' if md['gray_glyphs'] else '1-bit'}, pages {len(md['pages'])}, "
			f"outlines {sorted(md['outlines']) or '-'}, kerning pairs {len(md['kerning'])}, ligatures {len(md['ligatures'])}, "
			f"non-integer advances {md['fractional_advances']}"
			+ (f", subpixel positioning {md['subpixel']}" if md["subpixel"] else "")
			+ (", keeps rounding remainders" if md["keep_rounding_remainders"] and md["fractional_advances"] else "")
			+ f", {luau_size / 1e3:.0f} kB luau; fallbacks {md['system_fallback'] or '-'}")
	if subpixel_notes:
		print("  subpixel positioned fonts (shifted renders vs. the atlas bitmap):")
		for line in subpixel_notes:
			print(line)
	print(f"  atlas pages: {page_count} PNG files, {page_pixels / 1e6:.2f} MP, {page_bytes / 1e3:.0f} kB")
	print("  characters not available in a chain (Godot would use an OS font; emulated fallbacks apply):")
	nowhere = {}
	for name in sorted(module_data):
		md = module_data[name]
		if md["restricted"]:
			continue
		miss = md["missing"]
		left = set(miss)
		for fb in md["system_fallback"]:
			left -= set(module_data[fb]["glyphs"])
		if left:
			nowhere[name] = sorted(left)
		if not miss:
			print(f"    {name}: none")
			continue
		non_cjk = [c for c in miss if not (0x2E80 <= c <= 0x9FFF or 0xF900 <= c <= 0xFAFF or 0xFE30 <= c <= 0xFE4F or 0xFF00 <= c <= 0xFFEF)]
		used_non_cjk = [c for c in non_cjk if c in observed]
		sample = " ".join(f"U+{c:04X}" for c in used_non_cjk[:24])
		print(f"    {name}: {len(miss)} ({len(miss) - len(non_cjk)} CJK/kana/fullwidth, {len(non_cjk)} other, "
			f"of which {len(used_non_cjk)} occur in project text" + (f": {sample}" if used_non_cjk else "") + ")")
	if nowhere:
		print("  characters missing even with the emulated fallbacks:")
		for name, miss in sorted(nowhere.items()):
			print(f"    {name}: " + " ".join(f"U+{c:04X}" for c in miss[:40]) + (" ..." if len(miss) > 40 else ""))
	else:
		print("  every needed character is drawable in every module once the emulated fallbacks are applied")
	print(f"  previews: {n_prev} PNG files in {A.PORT.relative(out_dir / '_preview')}/")
	if stale:
		print(f"  removed {stale} stale files from {A.PORT.relative(out_dir)}/")
	for w in warnings:
		print(f"  ! {w}")
	copier.report()
	print(f"  done in {time.time() - t0:.1f}s")
	return 1 if total_bad else 0


# --------------------------------------------------------------------------------------------
# preview renderer (reference layout: pen advance + offsets, the way Godot positions glyphs)
# --------------------------------------------------------------------------------------------

def layout_line(md: dict, text: str, fallbacks: list[dict]):
	"""-> list of (module data, codepoint, x) and the line width. Mirrors _shape_run for simple
	left-to-right text: ligatures, kerning added to the left glyph's advance, rounding with
	remainders when the font keeps them, fractional pen positions for subpixel fonts."""
	from fontTools.unicodedata import script

	# ligatures
	cps: list[int] = []
	i = 0
	ligs = md["ligatures"]
	while i < len(text):
		for t, out in ligs:
			if text.startswith(t, i):
				cps.append(out)
				i += len(t)
				break
		else:
			cps.append(ord(text[i]))
			i += 1
	out = []
	pen = 0.0
	rem = 0.0
	last_script = None
	for idx, cp in enumerate(cps):
		src = md
		g = md["glyphs"].get(cp)
		if g is None:
			for fb in fallbacks:
				if cp in fb["glyphs"]:
					src, g = fb, fb["glyphs"][cp]
					break
		if g is None:
			out.append((None, cp, pen))
			pen += md["size"] * 0.6
			continue
		entry, extra = g
		# A fresh shaping run has no carried rounding error. Common punctuation
		# and inherited marks stay with the preceding strong script.
		cur_script = script(chr(cp))
		if cur_script in ("Zyyy", "Zinh"):
			cur_script = last_script
		if chr(cp).isspace() or (idx and out[-1][0] is not src) or (last_script and cur_script != last_script):
			rem = 0.0
		last_script = cur_script
		kern = 0.0
		if src is md and idx + 1 < len(cps):
			kern = md["kerning"].get((cp, cps[idx + 1]), 0.0)
		exact = extra.get("a", entry[7]) + kern
		if src["subpixel"]:
			adv = exact
		else:
			full = rem + exact
			adv = c_round(full)
			if src["keep_rounding_remainders"]:
				rem = full - adv
		out.append((src, cp, pen))
		pen += adv
	return out, pen


def render_previews(module_data, out_dir: Path) -> int:
	import numpy as np
	from PIL import Image

	prev_dir = out_dir / "_preview"
	prev_dir.mkdir(parents=True, exist_ok=True)
	page_cache: dict[str, np.ndarray] = {}

	def page(fname):
		if fname not in page_cache:
			page_cache[fname] = np.asarray(Image.open(out_dir / fname).convert("RGBA"))[:, :, 3].copy()
		return page_cache[fname]

	def blit(canvas, alpha, x, y, color):
		h, w = alpha.shape
		H, W = canvas.shape[:2]
		x0, y0 = max(x, 0), max(y, 0)
		x1, y1 = min(x + w, W), min(y + h, H)
		if x0 >= x1 or y0 >= y1:
			return
		a = alpha[y0 - y:y1 - y, x0 - x:x1 - x].astype(np.float32)[:, :, None] / 255.0 * color[3]
		region = canvas[y0:y1, x0:x1].astype(np.float32)
		region[:, :, :3] = region[:, :, :3] * (1 - a) + np.array(color[:3], np.float32) * a
		canvas[y0:y1, x0:x1] = region.astype(np.uint8)

	written = set()
	for name in sorted(module_data):
		md = module_data[name]
		fbs = [module_data[n] for n in md["system_fallback"] if n in module_data]
		line_h = int(math.ceil(max([md["line_height"]] + [f["line_height"] for f in fbs]))) + 2
		ascent = int(math.ceil(max([md["ascent"]] + [f["ascent"] for f in fbs])))
		lines = [layout_line(md, f"{label}: {text}" if md["size"] < 20 else text, fbs) for label, text in PREVIEW_LINES]
		if md["restricted"]:
			lines = [layout_line(md, "".join(map(chr, md["glyphs"])), [])]
		width = int(max(w for _g, w in lines)) + 12
		outline_sizes = sorted(md["outlines"])
		rows = len(lines) * (1 + len(outline_sizes))
		canvas = np.zeros((rows * line_h + 8, width, 3), np.uint8)
		canvas[:, :] = (38, 40, 52)
		row = 0
		for variant in [0] + outline_sizes:
			for placed, _w in lines:
				base_y = 4 + row * line_h + ascent
				# Godot's RichTextLabel order: shadow outline, shadow, (outline), text
				passes = []
				if variant:
					passes.append(("outline", (1, 1), (0, 0, 0, 1.0)))
					passes.append(("glyph", (1, 1), (0, 0, 0, 1.0)))
				passes.append(("glyph", (0, 0), None))
				for kind, (dx, dy), color in passes:
					for src, cp, x in placed:
						if src is None:
							if kind == "glyph" and color is None:
								s = max(3, md["size"] // 2)
								canvas[base_y - s:base_y, 6 + int(x):6 + int(x) + s] = (220, 40, 40)
							continue
						if kind == "outline":
							e = src["outlines"].get(variant, {}).get(cp)
						else:
							e = src["glyphs"][cp][0]
							if e[0] == 0:
								e = None
						px = math.floor(x)
						if src["subpixel_offsets"]:
							n = len(src["subpixel_offsets"]) + 1
							px, q = divmod(math.floor(x * n + 0.5), n)
							if q:
								alt = src["variants"].get(variant if kind == "outline" else 0, {}).get(q, {}).get(cp)
								if alt is not None:
									e = alt
								else:
									px += src["subpixel_offsets"][q - 1]
						if e is None or not e[0]:
							continue
						alpha = page(src["pages"][e[0] - 1])[e[2]:e[2] + e[4], e[1]:e[1] + e[3]]
						col = color or ((255, 255, 255, 1.0) if src is md else (255, 214, 120, 1.0))
						blit(canvas, alpha, 6 + px + e[5] + dx, base_y + e[6] + dy, col)
				row += 1
		fname = f"{name}.png"
		buf = io.BytesIO()
		Image.fromarray(canvas, "RGB").save(buf, "PNG")
		A.write_if_changed(prev_dir / fname, buf.getvalue())
		written.add(fname)
	for p in prev_dir.iterdir():
		if p.is_file() and p.suffix == ".png" and p.name not in written:
			p.unlink()
	return len(written)
