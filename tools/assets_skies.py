"""Skies for assets.py (`python tools/assets.py skies`, after `images`): the six pictures of Roblox's Sky.

Roblox shows a sky as a cube of pictures, and cannot work one out as Godot's sky materials do. So the
build draws the sky of every Environment that a scene or a resource file has:

    PanoramaSkyMaterial     its picture, laid on the cube
    ProceduralSkyMaterial   the colours of the sky and of the ground, `sky_cover`, and the sun
    PhysicalSkyMaterial     the light that the air scatters from the sun, and `night_sky`
    a plain colour          `background_mode` "Clear Color" and "Custom Color"

The sun is the first visible DirectionalLight3D of the same scene file, where the scene puts it: it stands
still in the picture. A sky whose material is a shader is drawn by the game's hook `draw_pictures`
(tools/project.py) with `cube` below, and named at run time by `Hooks.surroundings`:

    from assets_skies import cube
    def draw_pictures(save):
        for face, picture in cube(colour, 512).items():        # colour(x, y, z) -> linear r, g, b
            save(f"art/evening_{face}.png", picture)

    <port>/generated/assets/_skies/<hash>.png       a face, named by its content
    <port>/generated/assets/skies.json, .luau       key -> {bk, dn, ft, lf, rt, up, light}: the files, and the
        sky's average colour. The key is made of the settings (`key_of`, and the same in
        src/engine/render3d/Skies.luau), so a script that changes them needs a sky that some file has.
"""
from __future__ import annotations

import hashlib
import io
import json
import math
import time

import numpy as np

import godot_text as gt

# The faces of Roblox's Sky, by the end of the property's name (SkyboxBk, ...): the direction, in the
# game's axes, that lies in the middle of the picture, and those to the right and to the top of it.
#
# From the skybox page of Roblox's documentation: to someone who turns right in the cube, the pictures come as left,
# back, right, front; the top one joins the left one at its bottom edge, the bottom one the left one at its
# top edge. The page doesn't say which way of the world the front is: here it is that of a part's Front (-z).
# If a sky stands the wrong way round, it is by half a turn: change TURN in src/roblox/Sky.luau.
FACES = {
	"bk": ((0, 0, 1), (-1, 0, 0), (0, 1, 0)),
	"dn": ((0, -1, 0), (0, 0, 1), (1, 0, 0)),
	"ft": ((0, 0, -1), (1, 0, 0), (0, 1, 0)),
	"lf": ((1, 0, 0), (0, 0, 1), (0, 1, 0)),
	"rt": ((-1, 0, 0), (0, 0, -1), (0, 1, 0)),
	"up": ((0, 1, 0), (0, 0, 1), (-1, 0, 0)),
}
SMOOTH_SIZE, PLAIN_SIZE, LARGEST, SMALLEST = 256, 8, 1024, 64 # pixels along a side
BACKGROUND_COLOR, BACKGROUND_SKY = 1, 2 # Environment.BG_*
CLEAR_COLOR = (0.3, 0.3, 0.3)
SKY_ONLY_LIGHT = 1 # DirectionalLight3D.SKY_MODE_LIGHT_ONLY

WHITE = (1.0, 1.0, 1.0, 1.0)
# What a material is made of, with Godot's defaults. The order is that of the key.
KINDS = {
	"PanoramaSkyMaterial": (("energy_multiplier", 1.0), ("panorama", None), ("filter", True)),
	"ProceduralSkyMaterial": (
		("sky_top_color", (0.385, 0.454, 0.55, 1.0)), ("sky_horizon_color", (0.6463, 0.6558, 0.6708, 1.0)), ("sky_curve", 0.15),
		("sky_energy_multiplier", 1.0), ("sky_cover", None), ("sky_cover_modulate", WHITE),
		("ground_bottom_color", (0.2, 0.169, 0.133, 1.0)), ("ground_horizon_color", (0.6463, 0.6558, 0.6708, 1.0)), ("ground_curve", 0.02),
		("ground_energy_multiplier", 1.0), ("sun_angle_max", 30.0), ("sun_curve", 0.15), ("energy_multiplier", 1.0)),
	"PhysicalSkyMaterial": (
		("rayleigh_coefficient", 2.0), ("rayleigh_color", (0.3, 0.405, 0.6, 1.0)), ("mie_coefficient", 0.005), ("mie_eccentricity", 0.8),
		("mie_color", (0.69, 0.729, 0.812, 1.0)), ("turbidity", 10.0), ("sun_disk_scale", 1.0), ("ground_color", (0.1, 0.07, 0.034, 1.0)),
		("energy_multiplier", 1.0), ("night_sky", None)),
}


def linear(v):
	v = np.asarray(v, np.float64)
	return np.where(v <= 0.04045, v / 12.92, ((np.maximum(v, 0) + 0.055) / 1.055) ** 2.4)


def srgb(v):
	v = np.clip(v, 0, 1)
	return np.where(v <= 0.0031308, v * 12.92, 1.055 * v ** (1 / 2.4) - 0.055)


def light_of(color) -> np.ndarray:
	return linear(color[:3])


def sample(picture: np.ndarray, d: np.ndarray, smooth: bool = True) -> np.ndarray:
	"""A panorama (rows of linear r, g, b, a) in the directions `d`: SKY_COORDS of Godot's sky shaders."""
	h, w = picture.shape[:2]
	x = (np.arctan2(d[..., 0], -d[..., 2]) / (2 * math.pi) % 1) * w - 0.5
	y = np.arccos(np.clip(d[..., 1], -1, 1)) / math.pi * h - 0.5
	if not smooth:
		return picture[np.clip(np.round(y).astype(int), 0, h - 1), np.round(x).astype(int) % w]
	x0, y0 = np.floor(x).astype(int), np.floor(y).astype(int)
	fx, fy = (x - x0)[..., None], (y - y0)[..., None]
	top, bottom = np.clip(y0, 0, h - 1), np.clip(y0 + 1, 0, h - 1)
	return ((picture[top, x0 % w] * (1 - fx) + picture[top, (x0 + 1) % w] * fx) * (1 - fy)
		+ (picture[bottom, x0 % w] * (1 - fx) + picture[bottom, (x0 + 1) % w] * fx) * fy)


def smoothstep(lo: float, hi: float, v):
	t = np.clip((v - lo) / ((hi - lo) or 1e-9), 0, 1)
	return t * t * (3 - 2 * t)


def panorama(m: dict, sun, pictures):
	picture = pictures(m["panorama"])
	if picture is None:
		return lambda d: np.zeros(d.shape)
	return lambda d: sample(picture, d, m["filter"])[..., :3] * m["energy_multiplier"]


def procedural(m: dict, sun, pictures):
	"""The shader of ProceduralSkyMaterial (scene/resources/3d/sky_material.cpp)."""
	top, horizon = (light_of([c * m["sky_energy_multiplier"] for c in m[name][:3]]) for name in ("sky_top_color", "sky_horizon_color"))
	bottom, edge = (light_of([c * m["ground_energy_multiplier"] for c in m[name][:3]]) for name in ("ground_bottom_color", "ground_horizon_color"))
	cover = pictures(m["sky_cover"])

	def colour(d):
		up = np.clip(d[..., 1:2], -1, 1)
		k = np.clip((1 - up) ** (0.6 / m["sky_curve"]), 0, 1)
		sky = top * (1 - k) + horizon * k
		if sun:
			facing = d @ sun["direction"]
			size, widest = math.cos(sun["size"]), math.cos(math.radians(m["sun_angle_max"]))
			c2 = np.clip((size - facing) / ((size - widest) or 1e-9), 0, 1)
			near = np.where(facing > widest, (1 - c2) ** (1.6 / m["sun_curve"] ** 1.4), 0)[..., None]
			near = np.where(facing[..., None] > size, 1, near)
			sky = sky * (1 - near) + sun["light"] * near
		if cover is not None:
			c = sample(cover, d)
			tint = m["sky_cover_modulate"]
			sky = sky + c[..., :3] * light_of(tint) * c[..., 3:] * (tint[3] * m["sky_energy_multiplier"])
		k = np.clip((1 + up) ** (0.6 / m["ground_curve"]), 0, 1)
		return np.where(up >= 0, sky, bottom * (1 - k) + edge * k) * m["energy_multiplier"]
	return colour


def physical(m: dict, sun, pictures):
	"""The shader of PhysicalSkyMaterial (the same file)."""
	night = pictures(m["night_sky"])
	if sun is None:
		return lambda d: sample(night, d)[..., :3] * m["energy_multiplier"] if night is not None else np.zeros(d.shape)
	to_sun = sun["direction"]
	zenith_angle = float(np.clip(to_sun[1], -1, 1))
	energy = max(0.0, 0.757 * zenith_angle) * sun["energy"]
	fade = 1 - min(max(1 - math.exp(to_sun[1]), 0), 1)
	rayleigh = (m["rayleigh_coefficient"] - (1 - fade)) * light_of(m["rayleigh_color"]) * 0.0001
	mie = m["turbidity"] * m["mie_coefficient"] * light_of(m["mie_color"]) * 0.000434
	g = m["mie_eccentricity"]
	disk = sun["size"] * m["sun_disk_scale"]

	def colour(d):
		zenith = np.maximum(d[..., 1:2], 0)
		mass = 1 / (zenith + 0.15 * (3.885 + 54.5 * zenith) ** -1.253)
		extinction = np.exp(-(rayleigh * 8.4e3 * mass + mie * 1.25e3 * mass))
		facing = (d @ to_sun)[..., None]
		scattered = (rayleigh * (3 / (16 * math.pi)) * (1 + (facing * 0.5 + 0.5) ** 2)
			+ mie * 0.0795774715459 * (1 - g * g) / (1 + g * g - 2 * g * facing) ** 1.5) / np.maximum(rayleigh + mie, 1e-12)
		light = np.maximum(energy * scattered * (1 - extinction), 0) ** 1.5
		k = min(max((1 - zenith_angle) ** 5, 0), 1)
		light = light * ((1 - k) + np.sqrt(np.maximum(energy * scattered * extinction, 0)) * k)
		k = smoothstep(-0.1, 0.1, d[..., 1:2])
		light = light * (light_of(m["ground_color"]) * (1 - k) + k)
		if disk > 0:
			light = light + energy * extinction * smoothstep(math.cos(disk), math.cos(disk * 0.5), facing) * sun["color"]
		if night is not None:
			light = light + sample(night, d)[..., :3] * extinction
		return light ** (1 / (1.2 + 1.2 * fade)) * m["energy_multiplier"]
	return colour


SHADERS = {"PanoramaSkyMaterial": panorama, "ProceduralSkyMaterial": procedural, "PhysicalSkyMaterial": physical}


def directions(face: str, size: int) -> np.ndarray:
	"""The unit vectors through the pixels of a face."""
	middle, right, top = (np.array(v, np.float64) for v in FACES[face])
	at = (np.arange(size) + 0.5) / size * 2 - 1
	d = middle + right * at[None, :, None] - top * at[:, None, None]
	return d / np.linalg.norm(d, axis=-1, keepdims=True)


def cube(colour, size: int) -> dict:
	"""The six pictures of a sky, by the names of FACES. `colour` takes an array of unit vectors (... x 3)
	in the game's axes and gives their linear r, g, b in the same shape."""
	from PIL import Image
	return {face: Image.fromarray(np.round(srgb(colour(directions(face, size))) * 255).astype("u1")) for face in FACES}


def average(colour) -> list[float]:
	"""The colour (sRGB) of the light that comes from everywhere in the sky."""
	total, weight = np.zeros(3), 0.0
	for face in FACES:
		middle = np.array(FACES[face][0], np.float64)
		d = directions(face, 16)
		w = (d @ middle) ** 3
		total += (np.clip(colour(d), 0, None) * w[..., None]).sum((0, 1))
		weight += w.sum()
	return [round(float(v), 4) for v in srgb(total / weight)]


def number(v: float) -> str:
	return f"{v + 0.0:.3f}".replace("-0.000", "0.000")


def key_of(kind: str, energy: float, settings: list) -> str:
	parts = [kind, number(energy)]
	for value in settings:
		if value is None:
			parts.append("-")
		elif isinstance(value, bool):
			parts.append("true" if value else "false")
		elif isinstance(value, str):
			parts.append(value)
		elif isinstance(value, (tuple, list)):
			parts.append(",".join(number(v) for v in value))
		else:
			parts.append(number(value))
	return " ".join(parts)


class File:
	"""The environments and the sun of one scene or resource file."""

	def __init__(self, text: str):
		_, self.sections = gt.parse_document(text)
		self.outside = {s.attrs["id"]: s.attrs.get("path", "") for s in self.sections if s.name == "ext_resource" and "id" in s.attrs}
		self.inside = {s.attrs["id"]: s for s in self.sections if s.name == "sub_resource"}
		self.kind = next((s.attrs.get("type") for s in self.sections if s.name == "gd_resource"), None)

	def resources(self, kind: str):
		for section in self.sections:
			if section.name == "sub_resource" and section.attrs.get("type") == kind or section.name == "resource" and self.kind == kind:
				yield dict(section.props)

	def held(self, value):
		return self.inside.get(value.id) if isinstance(value, gt.SubRes) else None

	def path(self, value):
		return self.outside.get(value.id) if isinstance(value, gt.ExtRes) else None

	def sun(self):
		for section in self.sections:
			if section.name != "node" or section.attrs.get("type") != "DirectionalLight3D":
				continue
			props = dict(section.props)
			if props.get("visible") is False or props.get("sky_mode") == SKY_ONLY_LIGHT:
				continue
			t = plain(props.get("transform")) or (1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0)
			back = np.array((t[2], t[5], t[8]), np.float64) # (rows: the third column is the z axis)
			color = light_of(plain(props.get("light_color")) or WHITE)
			energy = float(props.get("light_energy", 1.0))
			return {"direction": back / (np.linalg.norm(back) or 1), "color": color, "energy": energy, "light": color * energy,
				"size": math.radians(float(props.get("light_angular_distance", 0.0)))}
		return None


def plain(value):
	"""A Color, a vector or a transform as a tuple of numbers; other values as they are."""
	return tuple(float(v) for v in value.args) if isinstance(value, gt.Ctor) else value


def skies_of(file: File, clear) -> list[tuple[str, str, float, dict]]:
	"""(key, kind, energy, settings) of each Environment in a file."""
	out = []
	for props in file.resources("Environment"):
		mode = props.get("background_mode", 0)
		energy = float(props.get("background_energy_multiplier", 1.0))
		if mode in (0, BACKGROUND_COLOR):
			color = clear if mode == 0 else (plain(props.get("background_color")) or (0.0, 0.0, 0.0, 1.0))[:3]
			out.append((key_of("color", energy, [tuple(color)]), "color", energy, {"color": tuple(color)}))
		sky = file.held(props.get("sky")) if mode == BACKGROUND_SKY else None
		material = file.held(dict(sky.props).get("sky_material")) if sky else None
		kind = material.attrs.get("type") if material else None
		if kind in KINDS:
			given = dict(material.props)
			settings = {}
			for name, default in KINDS[kind]:
				value = given.get(name, default)
				settings[name] = file.path(value) if isinstance(value, (gt.ExtRes, gt.SubRes)) else plain(value)
			out.append((key_of(kind, energy, list(settings.values())), kind, energy, settings))
	return out


def run(args, assets) -> int:
	from PIL import Image
	started = time.time()
	print("[skies]")
	port = assets.PORT
	files = [port.source(f) for f in assets.game_files() if f.endswith((".tscn", ".tres"))]
	clear = CLEAR_COLOR
	config = port.source("project.godot")
	if config.is_file():
		for line in config.read_text(encoding="utf-8", errors="replace").splitlines():
			if line.startswith("environment/defaults/default_clear_color="):
				clear = plain(gt.parse_value(line.split("=", 1)[1]))[:3]
	sizes = {}

	def pictures(path):
		if not path or not port.source(path.removeprefix("res://")).is_file():
			return None
		with Image.open(port.source(path.removeprefix("res://"))) as picture:
			held = np.asarray(picture.convert("RGBA"), np.float64) / 255
		sizes[path] = held.shape[1]
		return np.concatenate((linear(held[..., :3]), held[..., 3:]), axis=-1)

	copier = assets.DevCopier(args, "skies")
	table, written = {}, set()
	found = [(key_of("color", 1.0, [tuple(clear)]), "color", 1.0, {"color": tuple(clear)}, None)] # (without an environment)
	for path in files:
		if path.is_file():
			text = path.read_text(encoding="utf-8", errors="replace")
			if 'type="Environment"' in text:
				file = File(text)
				found += [(*sky, file.sun()) for sky in skies_of(file, clear)]
	for key, kind, energy, settings, sun in found:
		if key in table:
			continue
		if kind == "color":
			flat = light_of(settings["color"])
			colour, size = (lambda d, flat=flat, energy=energy: np.broadcast_to(flat * energy, d.shape)), PLAIN_SIZE
		else:
			shade = SHADERS[kind](settings, sun, pictures)
			colour = lambda d, shade=shade, energy=energy: shade(d) * energy
			wide = max((sizes[p] for p in settings.values() if isinstance(p, str) and p in sizes), default=0) // 4
			size = min(max(wide, SMALLEST if kind == "PanoramaSkyMaterial" else SMOOTH_SIZE), LARGEST)
		entry = {}
		for face, picture in cube(colour, size).items():
			held = io.BytesIO()
			picture.save(held, "PNG")
			name = f"_skies/{hashlib.sha256(held.getvalue()).hexdigest()[:20]}.png"
			if name not in written:
				written.add(name)
				assets.write_if_changed(assets.GEN / name, held.getvalue())
				copier.copy(assets.GEN / name, name)
			entry[face] = name
		table[key] = {**entry, "light": average(colour)}
	folder = assets.GEN / "_skies"
	for path in folder.glob("*.png") if folder.is_dir() else ():
		if "_skies/" + path.name not in written:
			path.unlink()
	assets.write_if_changed(assets.GEN / "skies.json", assets.dump_json(table))
	lines = [assets.HEADER % "skies", "-- [settings] = {the pictures of the six faces, light: the average colour}\n", "return {\n"]
	for key, entry in table.items():
		faces = ", ".join(f"{face} = {assets.lua_str(entry[face])}" for face in FACES)
		lines.append(f"\t[{assets.lua_str(key)}] = {{{faces}, light = {{{', '.join(str(v) for v in entry['light'])}}}}},\n")
	lines.append("}\n")
	assets.write_if_changed(assets.GEN / "skies.luau", "".join(lines))
	if getattr(args, "prune", False):
		print(f"  pruned {copier.prune('_skies', ('.png',))} stale dev copies")
	print(f"  {len(table)} skies, {len(written)} pictures")
	copier.report()
	print(f"  done in {time.time() - started:.1f}s")
	return 0
