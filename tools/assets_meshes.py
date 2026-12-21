"""Mesh files for assets.py (`python tools/assets.py meshes`).

Turns the meshes that the model export wrote (tools/models.py) into Roblox's own mesh format,
one file for each surface: a MeshPart shows one texture, as a surface has one material.

    <port>/generated/assets/_meshes/<hash>.mesh    a surface, named by its content, so that equal ones are one file
    <port>/generated/assets/meshes.json, .luau     "<model>.mesh<N>#<surface>" -> its files and where they go

What is changed on the way:
* Lengths are studs: `studs_per_metre` of godotblox.json (4).
* The corners of a triangle run counter-clockwise seen from the front; in Godot clockwise.
* The vertices are moved so that the middle of their box is the origin, as in a MeshPart; the
  manifest says where that middle was, in metres.
* Roblox always multiplies a mesh's colours in, and has no transform for texture coordinates.
  So the colours are written only for a surface whose material uses them
  (vertex_color_use_as_albedo), and the material's uv1_scale and uv1_offset are worked into the
  coordinates. A material that the game puts on instead at run time does not change the file.
* A surface with more triangles than Roblox accepts in one mesh, or longer than a part can be,
  becomes several files. A triangle that is too long itself is cut.

A part cannot be turned inside out, so a model that the game shows mirrored (a scale with one or
three negative numbers) needs a second file with its geometry mirrored along x around the
middle. "meshes": {"mirrored": [...]} of godotblox.json names those models, by file or folder,
or single meshes of one ("street.blend.mesh1");
the runtime warns about one that is missing there.

Left out, and counted in the output: surfaces of lines or points, and those that hang on a
skeleton or have blend shapes, whose vertices move.
"""
from __future__ import annotations

import hashlib
import re
import struct
import time
from pathlib import Path

import numpy as np

import project

MAX_TRIANGLES = 20000 # in one mesh
MAX_STUDS = 2048.0 # of a part along an axis
STUDS_PER_METRE = 4.0
TRIANGLES = 3 # Mesh.PRIMITIVE_TRIANGLES

# The arrays of a surface (Mesh.ArrayType)
VERTEX, NORMAL, COLOR, UV, BONES, INDEX = 0, 1, 3, 4, 10, 12
SLOTS = 13
# How models_export.gd writes an array, by its kind: numpy type, numbers in an element
KINDS = {1: ("<f4", 3), 2: ("<f4", 2), 3: ("<f4", 4), 4: ("<f4", 1), 5: ("<i4", 1), 6: ("u1", 1), 7: ("<f8", 1), 8: ("<f4", 4)}

VERTEX_TYPE = np.dtype([("position", "<f4", 3), ("normal", "<f4", 3), ("uv", "<f4", 2), ("tangent", "u1", 4), ("color", "u1", 4)])

A = None # the assets module (shared helpers), set in run()


def read_mesh(path: Path) -> list[tuple[dict[int, np.ndarray], bool]]:
	"""The surfaces of a mesh file of the model export: their arrays by slot, and whether they
	have blend shapes."""
	data = path.read_bytes()
	if data[:4] != b"GBM1":
		raise ValueError(f"{path} is not a mesh of the model export")
	at = 8

	def arrays():
		nonlocal at
		out = {}
		for slot in range(SLOTS):
			kind = data[at]
			at += 1
			if kind:
				dtype, width = KINDS[kind]
				count, = struct.unpack_from("<I", data, at)
				at += 4
				values = np.frombuffer(data, dtype, count * width, at)
				at += values.nbytes
				out[slot] = values.reshape(-1, width) if width > 1 else values
		return out

	surfaces = []
	for _ in range(struct.unpack_from("<I", data, 4)[0]):
		main = arrays()
		shapes, = struct.unpack_from("<I", data, at)
		at += 4
		for _ in range(shapes):
			arrays()
		surfaces.append((main, shapes > 0))
	return surfaces


def material_of(block: str) -> dict:
	"""What a mesh file has to know of a material: the text of its section."""
	def vector(name: str, default):
		found = re.search(rf"^{name} = Vector3\(([^)]*)\)", block, re.M)
		return [float(n) for n in found[1].split(",")][:2] if found else default
	return {"colors": re.search(r"^vertex_color_use_as_albedo = true", block, re.M) is not None,
		"scale": vector("uv1_scale", [1.0, 1.0]), "offset": vector("uv1_offset", [0.0, 0.0])}


PLAIN = material_of("")


def described(text: str, read_resource) -> dict[str, list[dict]]:
	"""The meshes of an exported model: data name -> for each surface its primitive and material.
	`read_resource(res path)` gives the text of a resource file, or None."""
	sections = re.split(r"(?m)^(?=\[)", text)
	inside, outside = {}, {}
	for section in sections:
		head = section.split("\n", 1)[0]
		name = re.search(r'\bid="([^"]+)"', head)
		if head.startswith("[sub_resource") and "Material" in head:
			inside[name[1]] = section
		elif head.startswith("[ext_resource") and "Material" in head:
			outside[name[1]] = re.search(r'\bpath="res://([^"]+)"', head)[1]
	out = {}
	for section in sections:
		record = re.search(r'(?ms)^metadata/godotblox_mesh = \{(.*?)^\}$', section)
		if record is None:
			continue
		surfaces = []
		for surface in re.findall(r'(?ms)^"aabb".*?^"vertices": \d+$', record[1]):
			material = re.search(r'^"material": (Sub|Ext)Resource\("([^"]+)"\)', surface, re.M)
			block = ""
			if material:
				block = inside.get(material[2], "") if material[1] == "Sub" else read_resource(outside.get(material[2], "")) or ""
			surfaces.append({"primitive": int(re.search(r'^"primitive": (\d+)', surface, re.M)[1]), "material": material_of(block)})
		out[re.search(r'^"data": "([^"]+)"', record[1], re.M)[1]] = surfaces
	return out


def pieces_of(corners: np.ndarray, size: float) -> list[np.ndarray]:
	"""The triangles (their corners: n by 3 by 3) as lists of row numbers, each of no more than
	MAX_TRIANGLES and no longer than `size` along any axis. No triangle may be longer than half
	of that."""
	out, left = [], [np.arange(len(corners))]
	while left:
		rows = left.pop()
		held = corners[rows].reshape(-1, 3)
		low, extent = held.min(axis=0), np.ptp(held, axis=0)
		if len(rows) <= MAX_TRIANGLES and extent.max() <= size:
			out.append(rows)
			continue
		# in two along the longest side, so that each is a piece of the whole and not scattered over it
		axis = extent.argmax()
		middles = corners[rows].mean(axis=1)[:, axis]
		first = middles < low[axis] + extent[axis] / 2
		if len(rows) > MAX_TRIANGLES or first.all() or not first.any():
			first = np.zeros(len(rows), bool)
			first[np.argsort(middles, kind="stable")[:len(rows) // 2]] = True
		left += [rows[~first], rows[first]]
	return out


def density_of(corners: np.ndarray, uvs: np.ndarray) -> float:
	"""How much of a picture lies on a metre of the triangles: texture coordinates per metre."""
	area = np.linalg.norm(np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0]), axis=1).sum()
	a, b = uvs[:, 1] - uvs[:, 0], uvs[:, 2] - uvs[:, 0]
	return float(np.sqrt(np.abs(a[:, 0] * b[:, 1] - a[:, 1] * b[:, 0]).sum() / area)) if area > 0 else 0.0


def convert(arrays: dict[int, np.ndarray], material: dict, studs: float) -> list[tuple[bytes, np.ndarray, np.ndarray, float]]:
	"""A surface as mesh files: (content, the middle of its box and the box's size, in metres,
	density_of its triangles)."""
	positions = arrays[VERTEX].astype(np.float64)
	if positions.shape[1] == 2: # (Mesh.ARRAY_FLAG_USE_2D_VERTICES)
		positions = np.pad(positions, ((0, 0), (0, 1)))
	index = arrays[INDEX] if INDEX in arrays and len(arrays[INDEX]) else np.arange(len(positions))
	triangles = index[:len(index) // 3 * 3].reshape(-1, 3)
	corners = positions[triangles]
	face = np.cross(corners[:, 2] - corners[:, 0], corners[:, 1] - corners[:, 0])
	seen = np.linalg.norm(face, axis=1) > 0 # (one without an area shows nothing)
	triangles, face = triangles[seen], face[seen]
	if not len(triangles):
		return []

	# what each vertex has, in one table: position, normal, texture coordinate, colour
	if NORMAL in arrays:
		normals = arrays[NORMAL]
	else:
		normals = np.zeros_like(positions)
		for corner in range(3):
			np.add.at(normals, triangles[:, corner], face)
		normals /= np.maximum(np.linalg.norm(normals, axis=1, keepdims=True), 1e-30)
	uvs = arrays[UV] * material["scale"] + material["offset"] if UV in arrays else np.zeros((len(positions), 2))
	colors = arrays[COLOR] * 255 if COLOR in arrays and material["colors"] else np.full((len(positions), 4), 255)
	table = np.hstack([positions, normals, uvs, colors])

	# a triangle too long for a part is halved across its longest side until it is not
	limit = MAX_STUDS / studs
	while True:
		corners = table[triangles][:, :, :3]
		long = np.ptp(corners, axis=1).max(axis=1) > limit / 2
		if not long.any():
			break
		cut = triangles[long]
		sides = np.linalg.norm(corners[long] - np.roll(corners[long], -1, axis=1), axis=2).argmax(axis=1)
		rows = np.arange(len(cut))
		a, b, c = (cut[rows, (sides + k) % 3] for k in range(3))
		between = len(table) + rows
		table = np.vstack([table, (table[a] + table[b]) / 2])
		triangles = np.vstack([triangles[~long], np.stack([a, between, c], axis=1), np.stack([between, b, c], axis=1)])

	out = []
	for piece in pieces_of(table[triangles][:, :, :3], limit):
		used, local = np.unique(triangles[piece], return_inverse=True)
		held = table[used]
		low, high = held[:, :3].min(axis=0), held[:, :3].max(axis=0)
		middle = (low + high) / 2
		vertices = np.zeros(len(used), VERTEX_TYPE)
		vertices["position"] = (held[:, :3] - middle) * studs
		vertices["normal"] = held[:, 3:6]
		vertices["uv"] = held[:, 6:8]
		vertices["color"] = np.clip(np.round(held[:, 8:]), 0, 255)
		faces = local.reshape(-1, 3)[:, [0, 2, 1]].astype("<u4")
		content = (b"version 2.00\n" + struct.pack("<HBBII", 12, VERTEX_TYPE.itemsize, 12, len(vertices), len(faces))
			+ vertices.tobytes() + faces.tobytes())
		out.append((content, middle, high - low, density_of(table[triangles[piece]][:, :, :3], table[triangles[piece]][:, :, 6:8])))
	return out


def mirrored(content: bytes) -> bytes:
	"""A mesh file with everything mirrored along x."""
	head = len(b"version 2.00\n")
	size, _, _, vertices, faces = struct.unpack_from("<HBBII", content, head)
	at = head + size
	table = np.frombuffer(content, VERTEX_TYPE, vertices, at).copy()
	table["position"][:, 0] *= -1
	table["normal"][:, 0] *= -1
	corners = np.frombuffer(content, "<u4", faces * 3, at + table.nbytes).reshape(-1, 3)
	return content[:at] + table.tobytes() + corners[:, [0, 2, 1]].tobytes()


def number(value: float) -> str:
	return f"{value:.6g}"


def run(args, assets) -> int:
	global A
	A = assets
	started = time.time()
	print("[meshes]")
	port = A.PORT
	studs = float(port.config.get("studs_per_metre", STUDS_PER_METRE))
	folder = A.GEN / "_meshes"
	copier = A.DevCopier(args, "meshes")
	table: dict[str, list] = {}
	written: dict[str, int] = {}
	inverted = project._prefixes((port.config.get("meshes") or {}).get("mirrored"), "meshes.mirrored")
	skipped = {"moving": 0, "lines": 0, "empty": 0}
	errors = []

	def read_resource(rel: str):
		for path in (port.models / (rel + ".tres"), port.source(rel)) if rel else ():
			if path.is_file():
				return path.read_text(encoding="utf-8", errors="replace")
		return None

	def write(content: bytes) -> str:
		name = hashlib.sha256(content).hexdigest()[:20]
		if name not in written:
			path = folder / (name + ".mesh")
			if not path.is_file(): # (named by its content)
				A.write_if_changed(path, content)
			copier.copy(path, "_meshes/" + path.name)
			written[name] = len(content)
		return name

	texts = sorted(p for p in port.models.rglob("*.t*") if p.suffix in (".tscn", ".tres")) if port.models.is_dir() else []
	for text in texts:
		for data, surfaces in described(text.read_text(encoding="utf-8"), read_resource).items():
			try:
				held = read_mesh(port.models / (data + ".bin"))
			except (OSError, ValueError) as e:
				errors.append(f"{data}: {e}")
				continue
			for i, (surface, (arrays, shapes)) in enumerate(zip(surfaces, held)):
				if surface["primitive"] != TRIANGLES or VERTEX not in arrays:
					skipped["lines"] += 1
					continue
				if shapes or BONES in arrays:
					skipped["moving"] += 1
					continue
				files = []
				for content, middle, size, density in convert(arrays, surface["material"], studs):
					entry = [write(content), *(round(float(v), 6) for v in (*middle, *size, density))]
					if any(project._matches(rel, inverted) for rel in (data, re.sub(r"\.mesh\d+$", "", data))):
						entry.append(write(mirrored(content)))
					files.append(entry)
				if files:
					table[f"{data}#{i}"] = files
				else:
					skipped["empty"] += 1

	stale = [p for p in folder.glob("*.mesh") if p.stem not in written] if folder.is_dir() else []
	for path in stale:
		path.unlink()
	A.write_if_changed(A.GEN / "meshes.json", A.dump_json({"studs_per_metre": studs, "meshes": table}))
	lines = [A.HEADER % "meshes",
		"-- [model mesh#surface] = its files: {file, middle x, y, z, size x, y, z (metres),\n"
		"-- texture coordinates per metre, mirrored file}\n",
		f"return {{\n\tstudsPerMetre = {number(studs)},\n\tmeshes = {{\n"]
	for key in sorted(table):
		files = ", ".join('{"%s", %s}' % (f[0], ", ".join(number(v) if isinstance(v, float) else '"%s"' % v for v in f[1:])) for f in table[key])
		lines.append(f"\t\t[{A.lua_str(key)}] = {{{files}}},\n")
	lines.append("\t},\n}\n")
	A.write_if_changed(A.GEN / "meshes.luau", "".join(lines))
	if getattr(args, "prune", False):
		print(f"  pruned {copier.prune('_meshes', ('.mesh',))} stale dev copies")
	print(f"  {len(table)} surfaces in {len(written)} files, {sum(written.values()) / 1e6:.1f} MB; {len(stale)} stale files removed")
	print(f"  left out: {skipped['moving']} on a skeleton or with blend shapes, {skipped['lines']} of lines or points, {skipped['empty']} empty")
	for message in errors:
		print("  ! " + message)
	copier.report()
	print(f"  done in {time.time() - started:.1f}s")
	return 1 if errors else 0
