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
  (vertex_color_use_as_albedo) and is not named in "meshes": {"data_colors": [...]} of
  godotblox.json, wildcards for materials whose colours are numbers for a shader of the game. Godot
  takes them for linear light unless the material says that they are sRGB, Roblox always for sRGB; and the material's uv1_scale and uv1_offset are worked into the
  coordinates. A material that the game puts on instead at run time does not change the file.
* What a shader of the game works out for each vertex is for the hook `shape_surface(material,
  arrays)` of the port: it gets the text of the material and the arrays by slot, and gives the arrays to
  write, whose colours count, or None to leave them.
* A surface with more triangles than Roblox accepts in one mesh, or longer than a part can be,
  becomes several files. A triangle that is too long itself is cut.

A surface that hangs on a skeleton becomes a mesh with bones (version 4 of the format), one for
each bind of its skin that it uses, named by the number of the bind. Every bone rests unturned in the
middle of the vertices it holds, so the file needs no skin and no skeleton: the manifest has the
places where its bones rest, and what moves them is what the bind does to that place.

A part cannot be turned inside out, so a model that the game shows mirrored (a scale with one or
three negative numbers) needs a second file with its geometry mirrored along x around the
middle. "meshes": {"mirrored": [...]} of godotblox.json names those models, by file or folder,
or single meshes of one ("street.blend.mesh1");
the runtime warns about one that is missing there.

Roblox draws the triangles of a see-through mesh without regard to which is in front, so that the far
side of a head of hair lies over the face. "meshes": {"see_through": {"models/man.blend": 1.45}} names
the models with bones that the game shows see-through, and from what height on (metres) they do without the
triangles that others cover for more than COVERED of what someone at their height would see of them:
`covered` of the manifest lists the middles of those triangles. Solid, such a model is whole.

Left out, and counted in the output: surfaces of lines or points, and those that have blend
shapes, whose vertices move.
"""
from __future__ import annotations

import fnmatch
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
# The share of a surface's area whose density of texels counts for all of it (density_of).
SPARSE = 0.2
# How much of a triangle the others cover (covers_of) that a see-through model does without, seen from
# so many sides, between these heights of the eye (the sine of the angle), in a picture that is so many
# pixels across.
COVERED = 0.5
SIDES = 400
LOWEST, HIGHEST = -0.25, 0.4
PICTURE = 384
TRIANGLES = 3 # Mesh.PRIMITIVE_TRIANGLES

# The arrays of a surface (Mesh.ArrayType)
VERTEX, NORMAL, COLOR, UV, UV2, CUSTOM0, BONES, WEIGHTS, INDEX = 0, 1, 3, 4, 5, 6, 10, 11, 12
SLOTS = 13
# How models_export.gd writes an array, by its kind: numpy type, numbers in an element
KINDS = {1: ("<f4", 3), 2: ("<f4", 2), 3: ("<f4", 4), 4: ("<f4", 1), 5: ("<i4", 1), 6: ("u1", 1), 7: ("<f8", 1), 8: ("<f4", 4)}

VERTEX_TYPE = np.dtype([("position", "<f4", 3), ("normal", "<f4", 3), ("uv", "<f4", 2), ("tangent", "u1", 4), ("color", "u1", 4)])

# A mesh with bones: bones that hold a vertex, and bones that the triangles of a subset may use
HOLDERS = 4
SUBSET_BONES = 26
NO_BONE = 0xFFFF
FULL_WEIGHT = 255
BONE_TYPE = np.dtype([("name", "<u4"), ("parent", "<u2"), ("lod_parent", "<u2"), ("reach", "<f4"), ("turn", "<f4", 9), ("position", "<f4", 3)])
SUBSET_TYPE = np.dtype([("faces", "<u4"), ("face_count", "<u4"), ("vertices", "<u4"), ("vertex_count", "<u4"),
	("bone_count", "<u4"), ("bones", "<u2", SUBSET_BONES)])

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
	name = re.search(r'^resource_name = "([^"]*)"', block, re.M)
	return {"text": block, "name": name[1] if name else "", "colors": re.search(r"^vertex_color_use_as_albedo = true", block, re.M) is not None,
		"srgb": re.search(r"^vertex_color_is_srgb = true", block, re.M) is not None,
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
	"""How much of a picture lies on a metre of the triangles: texture coordinates per metre. Where the triangles
	differ, what SPARSE of their area has at most, if that is less than the average: a picture is drawn in blocks of
	one size on all of them, which must not be too coarse for those that show it larger."""
	areas = np.linalg.norm(np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0]), axis=1)
	a, b = uvs[:, 1] - uvs[:, 0], uvs[:, 2] - uvs[:, 0]
	pictures = np.abs(a[:, 0] * b[:, 1] - a[:, 1] * b[:, 0])
	seen = (areas > 0) & (pictures > 0)
	if not seen.any():
		return 0.0
	areas, pictures = areas[seen], pictures[seen]
	each = pictures / areas
	order = np.argsort(each)
	sparse = each[order[np.searchsorted(np.cumsum(areas[order]), SPARSE * areas.sum())]]
	return float(np.sqrt(min(pictures.sum() / areas.sum(), sparse)))


def covers_of(corners: np.ndarray) -> np.ndarray:
	"""For each triangle (its corners: n by 3 by 3, clockwise from its front) how much of what it would show to
	someone who walks round the model, the others cover: 0 to 1."""
	count = len(corners)
	fronts = np.cross(corners[:, 2] - corners[:, 0], corners[:, 1] - corners[:, 0])
	fronts /= np.maximum(np.linalg.norm(fronts, axis=1), 1e-30)[:, None]
	low, high = corners.reshape(-1, 3).min(axis=0), corners.reshape(-1, 3).max(axis=0)
	pixel = np.linalg.norm(high - low) * 2 / PICTURE

	# points all over the triangles, closer to each other than the pixels are
	sides = np.linalg.norm(corners - np.roll(corners, 1, axis=1), axis=2).max(axis=1)
	steps = np.maximum(1, np.ceil(sides / pixel * 1.4).astype(int))
	points, owners = [], []
	for step in np.unique(steps):
		rows = np.flatnonzero(steps == step)
		a, b = np.meshgrid(np.arange(step + 1), np.arange(step + 1))
		inside = a + b <= step
		a, b = a[inside], b[inside]
		weights = np.stack([a, b, step - a - b], axis=1) / step * 0.98 + 0.02 / 3 # (not on the very edge)
		points.append(np.einsum("kc,ncd->nkd", weights, corners[rows]).reshape(-1, 3))
		owners.append(np.repeat(rows, len(weights)))
	points, owners = np.concatenate(points) - (low + high) / 2, np.concatenate(owners)
	share = 1 / np.bincount(owners, minlength=count)

	# directions spread evenly over a sphere
	k = np.arange(SIDES) + 0.5
	height = 1 - 2 * k / SIDES
	turn, reach = np.pi * (1 + 5 ** 0.5) * k, np.sqrt(1 - height ** 2)
	eyes = np.stack([reach * np.cos(turn), height, reach * np.sin(turn)], axis=1)
	shown, covered = np.zeros(count), np.zeros(count)
	for eye in eyes[(height > LOWEST) & (height < HIGHEST)]:
		right = np.cross((0, 1, 0), eye)
		right /= np.linalg.norm(right)
		facing = (fronts @ eye)[owners]
		seen = facing > 0.02
		at, own = points[seen], owners[seen]
		across, up = ((at @ axis / pixel + PICTURE / 2).astype(int) for axis in (right, np.cross(eye, right)))
		cell, near = up * PICTURE + across, at @ eye
		nearest = np.full(PICTURE ** 2, -np.inf)
		np.maximum.at(nearest, cell, near)
		area = share[own] * facing[seen]
		shown += np.bincount(own, area, count)
		covered += np.bincount(own, area * (near < nearest[cell] - pixel * 3 / facing[seen]), count)
	return covered / np.maximum(shown, 1e-9)


def holders_of(arrays: dict[int, np.ndarray], vertices: int) -> tuple[np.ndarray, np.ndarray]:
	"""The binds that hold each vertex and how much, as whole numbers that make FULL_WEIGHT together:
	two tables of HOLDERS columns, the strongest first."""
	binds, weights = arrays[BONES].reshape(vertices, -1), arrays[WEIGHTS].reshape(vertices, -1).astype(np.float64)
	order = np.argsort(-weights, axis=1, kind="stable")[:, :HOLDERS]
	binds, weights = np.take_along_axis(binds, order, axis=1), np.take_along_axis(weights, order, axis=1)
	total = weights.sum(axis=1, keepdims=True)
	weights = np.where(total > 0, weights / np.maximum(total, 1e-30), np.eye(1, HOLDERS)) * FULL_WEIGHT
	parts = np.floor(weights).astype(np.int64)
	parts[:, 0] += FULL_WEIGHT - parts.sum(axis=1)
	return np.where(parts > 0, binds, -1), parts


def with_bones(vertices: np.ndarray, faces: np.ndarray, binds: np.ndarray, parts: np.ndarray) -> tuple[bytes, list[tuple[int, np.ndarray]]]:
	"""A mesh file whose vertices the binds hold (holders_of), and its bones: (bind, where it rests)."""
	names = np.unique(binds[binds >= 0])
	bones, rests = np.zeros(len(names), BONE_TYPE), []
	text = b""
	for i, bind in enumerate(names):
		share = np.where(binds == bind, parts, 0).sum(axis=1)
		held = vertices["position"][share > 0].astype(np.float64)
		rest = np.average(held, axis=0, weights=share[share > 0])
		bones[i] = (len(text), NO_BONE, NO_BONE, np.linalg.norm(held - rest, axis=1).max(), np.eye(3).ravel(), rest)
		text += b"%d\0" % bind
		rests.append((int(bind), rest))

	# the triangles in subsets of no more than SUBSET_BONES bones
	used = [frozenset(b for b in binds[face].ravel() if b >= 0) for face in faces]
	groups: list[tuple[set, list[int]]] = []
	for i, need in enumerate(used):
		for bones_of, rows in groups:
			if len(bones_of | need) <= SUBSET_BONES:
				break
		else:
			bones_of, rows = set(), []
			groups.append((bones_of, rows))
		bones_of |= need
		rows.append(i)
	subsets = np.zeros(len(groups), SUBSET_TYPE)
	out_vertices, out_skin, out_faces = [], [], []
	first_vertex, first_face = 0, 0
	for i, (bones_of, rows) in enumerate(groups):
		table = np.array(sorted(bones_of))
		own, local = np.unique(faces[rows], return_inverse=True)
		skin = np.zeros((len(own), HOLDERS * 2), "u1")
		skin[:, :HOLDERS] = np.where(binds[own] >= 0, np.searchsorted(table, np.maximum(binds[own], 0)), 0)
		skin[:, HOLDERS:] = parts[own]
		listed = np.full(SUBSET_BONES, NO_BONE)
		listed[:len(table)] = np.searchsorted(names, table)
		subsets[i] = (first_face, len(rows), first_vertex, len(own), len(table), listed)
		out_vertices.append(vertices[own])
		out_skin.append(skin)
		out_faces.append(local.reshape(-1, 3).astype("<u4") + first_vertex)
		first_vertex += len(own)
		first_face += len(rows)
	content = (b"version 4.00\n" + struct.pack("<HHIIHHIHBB", 24, 0, first_vertex, first_face, 2, len(bones), len(text), len(subsets), 1, 0)
		+ b"".join(v.tobytes() for v in out_vertices) + b"".join(s.tobytes() for s in out_skin)
		+ b"".join(f.astype("<u4").tobytes() for f in out_faces) + struct.pack("<II", 0, first_face)
		+ bones.tobytes() + text + subsets.tobytes())
	return content, rests


def covered_middles(content: bytes, above: float) -> list[float]:
	"""x, y, z of the middles of the triangles of a mesh file with bones, higher than `above`, that the others
	cover (COVERED)."""
	head = len(b"version 4.00\n")
	size, _, vertices, faces = struct.unpack_from("<HHII", content, head)
	at = head + size
	table = np.frombuffer(content, VERTEX_TYPE, vertices, at)["position"].astype(np.float64)
	corners = table[np.frombuffer(content, "<u4", faces * 3, at + vertices * (VERTEX_TYPE.itemsize + HOLDERS * 2)).reshape(-1, 3)[:, [0, 2, 1]]]
	middles = corners.mean(axis=1)
	return [round(float(v), 3) for v in middles[(covers_of(corners) > COVERED) & (middles[:, 1] > above)].ravel()]


def to_srgb(linear: np.ndarray) -> np.ndarray:
	linear = np.clip(linear, 0, 1)
	return np.where(linear <= 0.0031308, linear * 12.92, 1.055 * linear ** (1 / 2.4) - 0.055)


def colored(content: bytes) -> bool:
	"""Whether a mesh file has a corner that isn't white."""
	head = len(b"version 2.00\n")
	if not content.startswith(b"version 2.00\n"):
		return False
	size, _, _, vertices, _ = struct.unpack_from("<HBBII", content, head)
	return bool((np.frombuffer(content, VERTEX_TYPE, vertices, head + size)["color"] < 255).any())


def convert(arrays: dict[int, np.ndarray], material: dict, studs: float) -> list[tuple[bytes, np.ndarray, np.ndarray, float, list]]:
	"""A surface as mesh files: (content, the middle of its box and the box's size, in metres,
	density_of its triangles, its bones: (bind, where it rests in metres))."""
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
	if COLOR in arrays and material["colors"]:
		colors = np.array(arrays[COLOR], np.float64)
		if not material["srgb"]:
			colors[:, :3] = to_srgb(colors[:, :3])
		colors *= 255
	else:
		colors = np.full((len(positions), 4), 255)
	table = np.hstack([positions, normals, uvs, colors])

	# a triangle too long for a part is halved across its longest side until it is not
	limit = MAX_STUDS / studs
	skinned = BONES in arrays and WEIGHTS in arrays
	if skinned:
		binds, parts = holders_of(arrays, len(positions))
	while not skinned:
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
		bones = []
		if skinned:
			content, rests = with_bones(vertices, faces, binds[used], parts[used])
			bones = [(bind, rest / studs + middle) for bind, rest in rests]
		else:
			content = (b"version 2.00\n" + struct.pack("<HBBII", 12, VERTEX_TYPE.itemsize, 12, len(vertices), len(faces))
				+ vertices.tobytes() + faces.tobytes())
		out.append((content, middle, high - low, density_of(table[triangles[piece]][:, :, :3], table[triangles[piece]][:, :, 6:8]), bones))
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
	tinted: set[str] = set() # the files with colours
	bones: dict[str, list] = {} # file -> four numbers for each of its bones
	written: dict[str, int] = {}
	covered: dict[str, list] = {} # file -> the middles of the triangles that it is seen through without
	see_through = (port.config.get("meshes") or {}).get("see_through") or {}
	inverted = project._prefixes((port.config.get("meshes") or {}).get("mirrored"), "meshes.mirrored")
	data_colors = (port.config.get("meshes") or {}).get("data_colors") or []
	shape_surface = port.hook("shape_surface")
	skipped = {"shapes": 0, "lines": 0, "empty": 0}
	errors = []

	def read_resource(rel: str):
		for path in (port.models / (rel + ".tres"), port.source(rel)) if rel else ():
			if path.is_file():
				return path.read_text(encoding="utf-8", errors="replace")
		return None

	def write(content: bytes) -> str:
		name = hashlib.sha256(content).hexdigest()[:20]
		if name not in written:
			if colored(content):
				tinted.add(name)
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
				if shapes:
					skipped["shapes"] += 1
					continue
				material = surface["material"]
				if any(fnmatch.fnmatchcase(material["name"], pattern) for pattern in data_colors):
					material = {**material, "colors": False}
				shaped = shape_surface(material["text"], arrays) if shape_surface else None
				if shaped is not None:
					arrays, material = shaped, {**material, "colors": True}
				files = []
				above = see_through.get(re.sub(r"\.mesh\d+$", "", data))
				for content, middle, size, density, rests in convert(arrays, material, studs):
					entry = [write(content), *(round(float(v), 6) for v in (*middle, *size, density))]
					if rests and above is not None:
						hidden = covered_middles(content, (above - middle[1]) * studs)
						if hidden:
							covered[entry[0]] = hidden
					if rests:
						bones[entry[0]] = [v for bind, rest in rests for v in (bind, *(round(float(x), 6) for x in rest))]
					elif any(project._matches(rel, inverted) for rel in (data, re.sub(r"\.mesh\d+$", "", data))):
						entry.append(write(mirrored(content)))
					files.append(entry)
				if files:
					table[f"{data}#{i}"] = files
				else:
					skipped["empty"] += 1

	stale = [p for p in folder.glob("*.mesh") if p.stem not in written] if folder.is_dir() else []
	for path in stale:
		path.unlink()
	A.write_if_changed(A.GEN / "meshes.json", A.dump_json({"studs_per_metre": studs, "meshes": table, "bones": bones, "covered": covered, "colored": sorted(tinted)}))
	lines = [A.HEADER % "meshes",
		"-- [model mesh#surface] = its files: {file, middle x, y, z, size x, y, z (metres),\n"
		"-- texture coordinates per metre, mirrored file}\n",
		f"return {{\n\tstudsPerMetre = {number(studs)},\n\tmeshes = {{\n"]
	for key in sorted(table):
		files = ", ".join('{"%s", %s}' % (f[0], ", ".join(number(v) if isinstance(v, float) else '"%s"' % v for v in f[1:])) for f in table[key])
		lines.append(f"\t\t[{A.lua_str(key)}] = {{{files}}},\n")
	lines.append("\t},\n\t-- [file] = for each of its bones the bind that moves it and where it rests, x, y, z (metres)\n\tbones = {\n")
	for name in sorted(bones):
		lines.append(f'\t\t["{name}"] = {{{", ".join(number(v) for v in bones[name])}}},\n')
	lines.append("\t},\n\t-- [file] = the middles of the triangles that it is seen through without, x, y, z (studs, from the middle of the file)\n\tcovered = {\n")
	for name in sorted(covered):
		lines.append(f'\t\t["{name}"] = {{{", ".join(number(v) for v in covered[name])}}},\n')
	lines.append("\t},\n\t-- the files whose corners have colours\n\tcolored = {" + ", ".join(f'["{name}"] = true' for name in sorted(tinted)) + "},\n}\n")
	A.write_if_changed(A.GEN / "meshes.luau", "".join(lines))
	if getattr(args, "prune", False):
		print(f"  pruned {copier.prune('_meshes', ('.mesh',))} stale dev copies")
	print(f"  {len(table)} surfaces in {len(written)} files ({len(bones)} with bones), {sum(written.values()) / 1e6:.1f} MB; {len(stale)} stale files removed")
	print(f"  left out: {skipped['shapes']} with blend shapes, {skipped['lines']} of lines or points, {skipped['empty']} empty")
	for message in errors:
		print("  ! " + message)
	copier.report()
	print(f"  done in {time.time() - started:.1f}s")
	return 1 if errors else 0
