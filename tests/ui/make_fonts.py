"""Makes the fonts of the interface tests: tests/ui/project/pixel.ttf and smooth.ttf.

    python tests/ui/make_fonts.py

pixel   a pixel font on a grid of 8 pixels: axis-aligned contours, whole advances, no ellipsis
smooth  curved glyphs whose advances and metrics fall between pixels, with kerning pairs
        (A V, V A, T o, ...) and the ligature f + i

The glyphs are plain shapes that differ from character to character; both fonts cover
printable ASCII and a few characters beyond it.
"""
from __future__ import annotations

import sys
from pathlib import Path

from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen

OUT = Path(__file__).resolve().parent / "project"
CHARS = [*range(32, 127), 0xA0, 0xE9, 0xFC, 0x2013, 0x2014]


def name_of(cp: int) -> str:
	return "space" if cp == 32 else f"u{cp:04X}"


def build(path: Path, family: str, upem: int, ascent: int, descent: int, glyphs: dict, extra: dict, fea: str) -> None:
	"""glyphs: {code point: (advance, draw(pen))}; extra: the same by glyph name."""
	fb = FontBuilder(upem, isTTF=True)
	table = {".notdef": (upem // 2, lambda pen: None)}
	table.update({name_of(cp): v for cp, v in glyphs.items()})
	table.update(extra)
	fb.setupGlyphOrder(list(table))
	cmap = {cp: name_of(cp) for cp in glyphs}
	if "f_i" in extra:
		cmap[0xFB01] = "f_i"
	fb.setupCharacterMap(cmap)
	outlines = {}
	for name, (_advance, draw) in table.items():
		pen = TTGlyphPen(None)
		draw(pen)
		outlines[name] = pen.glyph()
	fb.setupGlyf(outlines)
	left = {name: getattr(g, "xMin", 0) for name, g in outlines.items()}
	fb.setupHorizontalMetrics({name: (advance, left[name]) for name, (advance, _draw) in table.items()})
	fb.setupHorizontalHeader(ascent=ascent, descent=descent)
	fb.setupNameTable({"familyName": family, "styleName": "Regular"})
	fb.setupOS2(sTypoAscender=ascent, sTypoDescender=descent, usWinAscent=ascent, usWinDescent=-descent)
	fb.setupPost()
	fb.setupHead(unitsPerEm=upem, created=0, modified=0)
	if fea:
		fb.addOpenTypeFeatures(fea)
	fb.font.recalcTimestamp = False
	fb.save(path)
	print("wrote", path)


def box(pen, x0, y0, x1, y1) -> None:
	pen.moveTo((x0, y0))
	pen.lineTo((x0, y1))
	pen.lineTo((x1, y1))
	pen.lineTo((x1, y0))
	pen.closePath()


def pixel() -> None:
	def glyph(cp: int):
		width = 0 if cp in (32, 0xA0) else 1 + cp * 7 % 5
		low = -2 if chr(cp) in "gjpqy,;" else 0
		high = 7 if chr(cp).isupper() or chr(cp).isdigit() or chr(cp) in "bdfhklt!?" else 5

		def draw(pen):
			seed = cp * 2654435761 % 2**32
			for x in range(width):
				for y in range(low, high):
					seed = (seed * 1103515245 + 12345) % 2**31
					edge = x in (0, width - 1) or y in (low, high - 1)
					if seed >> 16 & 3 or (edge and seed >> 20 & 1):
						box(pen, x * 100, y * 100, x * 100 + 100, y * 100 + 100)
		return (width + 1) * 100 if width else 300, draw
	build(OUT / "pixel.ttf", "Test Pixel", 800, 700, -200, {cp: glyph(cp) for cp in CHARS}, {}, "")


def ring(pen, cx, cy, rx, ry, clockwise=True) -> None:
	points = [(cx - rx, cy), (cx - rx, cy + ry), (cx, cy + ry), (cx + rx, cy + ry),
		(cx + rx, cy), (cx + rx, cy - ry), (cx, cy - ry), (cx - rx, cy - ry)]
	if not clockwise:
		points = [points[0], *reversed(points[1:])]
	pen.moveTo(points[0])
	pen.qCurveTo(points[1], points[2])
	pen.qCurveTo(points[3], points[4])
	pen.qCurveTo(points[5], points[6])
	pen.qCurveTo(points[7], points[0])
	pen.closePath()


def smooth() -> None:
	def shape(cp: int, advance: int):
		high = 714 if cp < 97 or chr(cp) in "bdfhklt" else 536
		low = -210 if chr(cp) in "gjpqy" else 0

		def draw(pen):
			cx, cy = advance // 2, (high + low) // 2
			rx, ry = (advance - 90) // 2, (high - low) // 2
			if chr(cp) in ".,…":
				for k in range(3 if cp == 0x2026 else 1):
					ring(pen, 130 + 270 * k, 60, 62, 62)
				return
			if cp in (45, 0x2013, 0x2014):
				box(pen, 45, 230, advance - 45, 300)
				return
			ring(pen, cx, cy, rx, ry)
			ring(pen, cx, cy, max(rx - 85, 10), max(ry - 80, 10), False)
			box(pen, 45, low, 45 + 30 + cp % 7 * 9, high)
		return draw

	def advance_of(cp: int) -> int:
		if cp in (32, 0xA0):
			return 263
		return {0x2026: 811, 46: 267, 44: 251, 0x2014: 1003, 0x2013: 503}.get(cp, 331 + cp * 37 % 389)
	glyphs = {cp: (advance_of(cp), (lambda pen: None) if cp in (32, 0xA0) else shape(cp, advance_of(cp)))
		for cp in [*CHARS, 0x2026]}
	extra = {"f_i": (777, shape(0xFB01, 777))}
	pairs = {"AV": -83, "VA": -83, "To": -61, "Yo": -57, "P.": -101, "r,": -41, "LT": -29, "11": 23}
	kern = "\n".join(f"  pos {name_of(ord(a))} {name_of(ord(b))} {v};" for (a, b), v in pairs.items())
	fea = f"feature kern {{\n{kern}\n}} kern;\nfeature liga {{\n  sub {name_of(102)} {name_of(105)} by f_i;\n}} liga;\n"
	build(OUT / "smooth.ttf", "Test Smooth", 1000, 934, -271, glyphs, extra, fea)


if __name__ == "__main__":
	sys.dont_write_bytecode = True
	pixel()
	smooth()
