"""Pictures of the 3D world for assets.py (`python tools/assets.py surfaces`, after `images`).

A Roblox part shows a whole picture of at most 1,024 pixels a side, through a SurfaceAppearance
that a script cannot give another picture. So the build finds the pictures that are on
surfaces, and the place gets a SurfaceAppearance for each (tools/place.py).

Every picture is also written in coarser sizes, each half the one before: a look that asks for
blocks of texels of a given size on the surface (`texel` in engine/render3d/Looks.luau, the look
of games for the first consoles with 3D) is drawn with the size that comes closest. A pixel of a
coarser size is the one at the middle of the block it stands for, not an average: pictures of
models pack many small islands, whose colours an average would mix.

Blocks alone would lose lettering and faces. A game whose shader falls back to finer blocks where the
colour of one is far from the picture's own says how far with "surfaces": {"seam": 0.3} (the distance
between two linear colours). Such a place gets a block of half the size, or a quarter, or if those are as
far off, the picture's own pixels: so a size is then stored in more pixels than it has blocks, as few as
that takes.

    <port>/generated/assets/_surfaces/<hash>.png    a coarser size, named by its content
    <port>/generated/assets/surfaces.json, .luau    res path -> {width, height, first, files, mean, stored}:
        the files by size, as content paths; `first` is how many times the first one is halved
        (0: it is the picture itself, or a copy of it if its path is too long for a name);
        `stored` how often the pixels of each are halved, where that is less than its blocks are;
        `holes` says that some of a picture is not opaque;
        `mean` is the average colour (0 to 1) of what a picture with transparent places shows

Which pictures: those that a material of a scene, a resource or an exported model names, and those
of the files and folders in "surfaces": {"also": [...]} of godotblox.json, for the ones that only
a script puts on something.
"""
from __future__ import annotations

import hashlib
import io
import json
import re
import time
from pathlib import Path

import project

LARGEST = 1024
# A size with fewer pixels than this along a side is not made, nor more than so many sizes.
SMALLEST = 4
SIZES = 8
# Halvings of a block that a seam may ask for.
FINER = 2
# A size is stored in fewer pixels if at most this share of them then changes by more than so many steps of a channel.
LOST, CHANGED = 0.002, 8
# The share of the picture's own pixels that may be further off than a seam where the finest blocks are drawn.
MISSED = 0.01
# Bytes of a path that still names a SurfaceAppearance: Roblox cuts names after 100, and " holes" may follow.
LONGEST_NAME = 94


def pictures_of(text: str) -> set[str]:
	"""The res:// paths of the textures that the materials of a scene or resource file name, and its
	sprites and decals in the 3D world: those by way of an AtlasTexture or of SpriteFrames, too."""
	paths = {m[2]: m[1] for m in re.finditer(
		r'^\[ext_resource type="[A-Za-z0-9]*Texture[A-Za-z0-9]*"[^\n]*?\bpath="([^"]+)"[^\n]*?\bid="([^"]+)"', text, re.M)}
	if not paths:
		return set()
	whole = re.match(r'\[gd_resource type="(\w+)"', text)
	out = set()
	parts, shown = {}, []  # the text of each sub-resource, and that of the nodes that show pictures
	for section in re.split(r"(?m)^(?=\[)", text):
		head = re.match(r'\[sub_resource type="(\w+)"', section)
		kind = head[1] if head else whole[1] if whole and section.startswith("[resource]") else ""
		if kind == "ShaderMaterial" or kind.endswith("Material3D"):
			out.update(paths[i] for i in re.findall(r'ExtResource\("([^"]+)"\)', section) if i in paths)
		if head:
			parts[re.search(r'\bid="([^"]+)"', section)[1]] = section
		elif re.match(r'\[node [^\n]*\btype="(?:Sprite3D|AnimatedSprite3D|Decal)"', section):
			shown.append(section)
	while shown:
		section = shown.pop()
		out.update(paths[i] for i in re.findall(r'ExtResource\("([^"]+)"\)', section) if i in paths)
		shown += [parts.pop(i) for i in re.findall(r'SubResource\("([^"]+)"\)', section) if i in parts]
	return out


def mean_of(picture) -> list[float] | None:
	"""The average colour of a picture by its alpha, or None if it has no transparent place (or nothing else)."""
	from PIL import ImageStat
	alpha = picture.getchannel("A")
	if alpha.getextrema()[0] == 255 or alpha.getextrema()[1] == 0:
		return None
	return [round(value / 255, 3) for value in ImageStat.Stat(picture.convert("RGB"), mask=alpha.point(lambda a: 255 * (a > 127))).mean] \
		if alpha.getextrema()[1] > 127 else None


def unseen(picture) -> bool:
	"""Whether a picture (RGBA) has no visible pixel."""
	return picture.getchannel("A").getextrema()[1] == 0


def blocks_of(pixels, halved: int):
	"""The pixel at the middle of each block of 2 ** halved."""
	block = 1 << halved
	h, w = max(pixels.shape[0] // block, 1), max(pixels.shape[1] // block, 1)
	return pixels[block // 2::block, block // 2::block][:h, :w]


def spread(pixels, halvings: int, height: int, width: int):
	"""Each pixel as a block, up to the size asked for (the last ones go on where there are too few)."""
	import numpy as np
	whole = pixels.repeat(1 << halvings, 0).repeat(1 << halvings, 1)[:height, :width]
	return np.pad(whole, ((0, height - whole.shape[0]), (0, width - whole.shape[1]), (0, 0)), "edge")


def with_seams(pixels, halved: int, seam: float, least: int = 0):
	"""A picture (RGBA bytes) in blocks of 2 ** halved, finer where a block's colour is further than `seam` from the
	picture's own. -> the pixels, and how often they are halved: `least` times or more."""
	import numpy as np
	levels = np.arange(256) / 255
	linear = np.where(levels <= 0.04045, levels / 12.92, ((levels + 0.055) / 1.055) ** 2.4)
	def missed(size):
		blocks = linear[blocks_of(pixels, size)[..., :3]].repeat(1 << size, 0).repeat(1 << size, 1)
		whole = linear[pixels[:blocks.shape[0], :blocks.shape[1], :3]]
		return (((blocks[:whole.shape[0], :whole.shape[1]] - whole) ** 2).sum(-1) >= seam * seam).mean()

	stored = max(halved - FINER, 0)
	while stored > 0 and missed(stored) > MISSED:
		stored -= 1
	h, w = (side << halved - stored for side in blocks_of(pixels, halved).shape[:2])
	out = spread(blocks_of(pixels, stored), 0, h, w)
	own = linear[out[..., :3]]
	open_ = np.ones((h, w), bool)
	for size in range(halved, max(stored, halved - FINER - 1), -1):
		blocks = spread(blocks_of(pixels, size), size - stored, h, w)
		near = open_ & (((linear[blocks[..., :3]] - own) ** 2).sum(-1) < seam * seam)
		out[near] = blocks[near]
		open_ &= ~near
	for size in range(halved, stored, -1):
		small = blocks_of(out, size - stored)
		lost = np.abs(spread(small, size - stored, h, w).astype(int) - out).max(-1) > CHANGED
		if size <= least or lost.mean() <= LOST:
			return small, size
	return out, stored


def fits_name(path: str) -> bool:
	"""Whether a content path can be the name of an instance; the picture gets one by its content otherwise."""
	return len(path.encode("utf-8")) <= LONGEST_NAME


def run(args, assets) -> int:
	import numpy as np
	from PIL import Image
	started = time.time()
	print("[surfaces]")
	port = assets.PORT
	images = json.loads((assets.GEN / "images.json").read_text(encoding="utf-8"))
	also = project._prefixes((port.config.get("surfaces") or {}).get("also"), "surfaces.also")
	seam = (port.config.get("surfaces") or {}).get("seam")
	files = assets.game_files()
	texts = [port.source(f) for f in files if f.endswith((".tscn", ".tres"))]
	if port.models.is_dir():
		texts += [p for p in port.models.rglob("*.t*") if p.suffix in (".tscn", ".tres")]
	wanted = {key for key in images if project._matches(key[len("res://"):], also)}
	for path in texts:
		if path.is_file():
			wanted |= pictures_of(path.read_text(encoding="utf-8", errors="replace"))
	folder = assets.GEN / "_surfaces"
	copier = assets.DevCopier(args, "surfaces")
	written: dict[str, int] = {}
	def store(picture) -> str:
		held = io.BytesIO()
		picture.save(held, "PNG")
		name = f"_surfaces/{hashlib.sha256(held.getvalue()).hexdigest()[:20]}.png"
		if name not in written:
			written[name] = len(held.getvalue())
			assets.write_if_changed(assets.GEN / name, held.getvalue())
			copier.copy(assets.GEN / name, name)
		return name

	table = {}
	missing = sorted(key for key in wanted if key not in images)
	for key in sorted(wanted & images.keys()):
		entry = images[key]
		rel = key[len("res://"):]
		w, h = entry["w"], entry["h"]
		first = 0
		while max(w, h) >> first > LARGEST:
			first += 1
		own = rel if rel.lower().endswith(".png") else rel + ".png"
		with Image.open(port.dir / entry["file"] if "file" in entry else port.source(rel)) as picture:
			picture = picture.convert("RGBA")
			names = ([own] if fits_name(own) else [store(picture)]) if first == 0 else []
			mean, holes = mean_of(picture), picture.getchannel("A").getextrema()[0] < 255
			pixels = np.asarray(picture) if seam else None
			stored = [first] if names else []
			for size in range(max(first, 1), SIZES):
				if min(w, h) >> size < SMALLEST:
					break
				if seam:
					small, halved = with_seams(pixels, size, seam, first)
					small = Image.fromarray(small)
				else:
					block, halved = 1 << size, size
					cw, ch = max(w // block, 1), max(h // block, 1)
					# (NEAREST takes the pixel at the middle of each block)
					small = picture.resize((cw, ch), Image.Resampling.NEAREST, box=(0, 0, cw * block, ch * block))
				if names and unseen(small) and not unseen(picture):
					# (nothing of thin lines is left: the finer size stands in, for a sign must not vanish from afar)
					names.append(names[-1])
					stored.append(stored[-1])
					continue
				stored.append(halved)
				names.append(store(small))
		if names:
			table[key] = {"w": w, "h": h, "first": first, "files": names} | ({"mean": mean} if mean else {}) | ({"holes": True} if holes else {}) \
				| ({"stored": stored} if seam else {})
		else:
			missing.append(f"{key}: too long and narrow for any size")
	stale = [p for p in folder.glob("*.png") if "_surfaces/" + p.name not in written] if folder.is_dir() else []
	for path in stale:
		path.unlink()
	assets.write_if_changed(assets.GEN / "surfaces.json", assets.dump_json(table))
	lines = [assets.HEADER % "surfaces", "-- [res path] = {width, height, how often the first file is halved, {content paths}, its average colour if it has transparent places, how often the pixels of each file are halved}\n", "return {\n"]
	for key, entry in table.items():
		names = ", ".join(assets.lua_str(name) for name in entry["files"])
		mean = ", {" + ", ".join(f"{value:g}" for value in entry["mean"]) + "}" if "mean" in entry else ""
		if "stored" in entry:
			mean = (mean or ", nil") + ", {" + ", ".join(map(str, entry["stored"])) + "}"
		lines.append(f"\t[{assets.lua_str(key)}] = {{{entry['w']}, {entry['h']}, {entry['first']}, {{{names}}}{mean}}},\n")
	lines.append("}\n")
	assets.write_if_changed(assets.GEN / "surfaces.luau", "".join(lines))
	if getattr(args, "prune", False):
		print(f"  pruned {copier.prune('_surfaces', ('.png',))} stale dev copies")
	print(f"  {len(table)} pictures on surfaces, {len(written)} coarser sizes of them, {sum(written.values()) / 1e6:.1f} MB; {len(stale)} stale files removed")
	for message in missing:
		print("  ! not in the image list: " + message)
	copier.report()
	print(f"  done in {time.time() - started:.1f}s")
	return 0
