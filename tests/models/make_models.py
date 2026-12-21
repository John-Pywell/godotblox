#!/usr/bin/env python3
"""Writes the model files of tests/models/project. Python 3, standard library only.

    python tests/models/make_models.py

    checker.png   8 by 8 pixels, two colours in 2 by 2 squares
    hush.mp3      a silent sound
    crate.obj     a box in two materials (crate.mtl): its sides textured with
                  checker.png, its lids with plate.jpg (16 by 8 pixels, kept as a file: this
                  library writes no JPEG)
    tower.gltf    three nodes that share two meshes: one mesh has two surfaces (one textured, one
                  with a colour for each vertex), one node is moved, turned and scaled
    vine.gltf     a ribbon on a skeleton of 32 joints in a chain, each vertex held by one or three;
                  its material's colours are numbers for a shader (data_colors)

The files are the same on every run. After changing them, import and record again:
`python tests/make_refs.py models`.
"""
from __future__ import annotations

import base64
import json
import math
import struct
import zlib
from pathlib import Path

PROJECT = Path(__file__).resolve().parent / "project"


def png(width: int, height: int, pixel) -> bytes:
    """An 8-bit RGB PNG; pixel(x, y) -> (r, g, b)."""
    rows = b"".join(b"\0" + bytes(c for x in range(width) for c in pixel(x, y)) for y in range(height))

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))


def checker() -> bytes:
    return png(8, 8, lambda x, y: (200, 160, 90) if (x // 2 + y // 2) % 2 == 0 else (90, 60, 30))


def crate() -> tuple[str, str]:
    half = (0.5, 0.75, 0.4)
    corners = [(sx * half[0], sy * half[1], sz * half[2]) for sy in (-1, 1) for sz in (-1, 1) for sx in (-1, 1)]
    normals = [(1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)]
    uvs = [(0, 0), (1, 0), (1, 1), (0, 1)]
    # corner numbers (from 1) of each face, counter-clockwise seen from outside, and its normal
    sides = [((2, 4, 8, 6), 1), ((3, 1, 5, 7), 2), ((4, 3, 7, 8), 5), ((1, 2, 6, 5), 6)]
    lids = [((5, 6, 8, 7), 3), ((3, 4, 2, 1), 4)]
    lines = ["# written by tests/models/make_models.py", "mtllib crate.mtl", "o Crate"]
    lines += ["v %g %g %g" % c for c in corners]
    lines += ["vt %g %g" % uv for uv in uvs]
    lines += ["vn %g %g %g" % n for n in normals]
    for material, faces in (("wood", sides), ("metal", lids)):
        lines.append("usemtl " + material)
        for face, normal in faces:
            lines.append("f " + " ".join("%d/%d/%d" % (v, i + 1, normal) for i, v in enumerate(face)))
    mtl = ["# written by tests/models/make_models.py", "newmtl wood", "Kd 1 1 1", "map_Kd checker.png", "",
           "newmtl metal", "Kd 0.3 0.35 0.4", "map_Kd plate.jpg", ""]
    return "\n".join(lines) + "\n", "\n".join(mtl)


class Buffer:
    """The binary buffer of a glTF file and the accessors into it."""

    def __init__(self):
        self.data = b""
        self.views = []
        self.accessors = []

    def add(self, values, kind: str, component: int, pack: str, target: int | None = None, bounds: bool = False) -> int:
        flat = [c for v in values for c in (v if isinstance(v, (tuple, list)) else (v,))]
        raw = struct.pack("<%d%s" % (len(flat), pack), *flat)
        view = {"buffer": 0, "byteOffset": len(self.data), "byteLength": len(raw)}
        if target:
            view["target"] = target
        self.data += raw + b"\0" * (-len(raw) % 4)
        self.views.append(view)
        accessor = {"bufferView": len(self.views) - 1, "componentType": component, "count": len(values), "type": kind}
        if bounds:
            accessor["min"] = [min(v[i] for v in values) for i in range(len(values[0]))]
            accessor["max"] = [max(v[i] for v in values) for i in range(len(values[0]))]
        self.accessors.append(accessor)
        return len(self.accessors) - 1


FLOAT, USHORT, ARRAY_BUFFER, ELEMENT_BUFFER = 5126, 5123, 34962, 34963


def tower() -> str:
    buffer = Buffer()

    def primitive(positions, normals, indices, material, uvs=None, colors=None) -> dict:
        attributes = {"POSITION": buffer.add(positions, "VEC3", FLOAT, "f", ARRAY_BUFFER, True),
                      "NORMAL": buffer.add(normals, "VEC3", FLOAT, "f", ARRAY_BUFFER)}
        if uvs:
            attributes["TEXCOORD_0"] = buffer.add(uvs, "VEC2", FLOAT, "f", ARRAY_BUFFER)
        if colors:
            attributes["COLOR_0"] = buffer.add(colors, "VEC4", FLOAT, "f", ARRAY_BUFFER)
        return {"attributes": attributes, "indices": buffer.add(indices, "SCALAR", USHORT, "H", ELEMENT_BUFFER),
                "material": material, "mode": 4}

    wall = primitive([(-1, 0, 0), (1, 0, 0), (1, 2, 0), (-1, 2, 0)], [(0, 0, 1)] * 4, [0, 1, 2, 0, 2, 3], 0,
                     uvs=[(0, 1), (1, 1), (1, 0), (0, 0)])
    pennant = primitive([(0, 2, 0), (0.75, 2.25, 0), (0, 2.5, 0)], [(0, 0, 1)] * 3, [0, 1, 2], 1,
                        colors=[(1, 0, 0, 1), (0, 1, 0, 1), (0, 0, 1, 0.5)])
    # a pyramid with a face normal on each side
    apex, base = (0, 1, 0), [(-1, 0, 1), (1, 0, 1), (1, 0, -1), (-1, 0, -1)]
    positions, normals = [], []
    for i in range(4):
        a, b = base[i], base[(i + 1) % 4]
        u = [b[k] - a[k] for k in range(3)]
        v = [apex[k] - a[k] for k in range(3)]
        n = (u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0])
        length = math.sqrt(sum(c * c for c in n))
        positions += [a, b, apex]
        normals += [tuple(c / length for c in n)] * 3
    roof = primitive(positions, normals, list(range(12)), 1)
    turn = math.radians(45) / 2
    document = {
        "asset": {"version": "2.0", "generator": "tests/models/make_models.py"},
        "scene": 0,
        "scenes": [{"name": "Scene", "nodes": [0]}],
        "nodes": [
            {"name": "Tower", "children": [1, 2]},
            {"name": "Base", "mesh": 0, "translation": [0, 0.5, 0]},
            {"name": "Top", "mesh": 1, "translation": [0, 2.5, 0], "rotation": [0, math.sin(turn), 0, math.cos(turn)],
             "scale": [1, 0.5, 1.5], "children": [3]},
            {"name": "Flag", "mesh": 0, "translation": [0, 1, 0], "scale": [0.25, 0.25, 0.25]},
        ],
        "meshes": [{"name": "Block", "primitives": [wall, pennant]}, {"name": "Roof", "primitives": [roof]}],
        "materials": [
            {"name": "Stone", "pbrMetallicRoughness": {"baseColorTexture": {"index": 0}, "metallicFactor": 0,
                                                       "roughnessFactor": 0.9}},
            {"name": "Paint", "doubleSided": True,
             "pbrMetallicRoughness": {"baseColorFactor": [0.8, 0.1, 0.1, 1], "metallicFactor": 0.25, "roughnessFactor": 0.5}},
        ],
        "textures": [{"source": 0, "sampler": 0}],
        "samplers": [{"magFilter": 9728, "minFilter": 9728}],
        "images": [{"uri": "checker.png"}],
        "buffers": [{"byteLength": len(buffer.data),
                     "uri": "data:application/octet-stream;base64," + base64.b64encode(buffer.data).decode("ascii")}],
        "bufferViews": buffer.views,
        "accessors": buffer.accessors,
    }
    return json.dumps(document, indent="\t") + "\n"


def vine(joints: int = 32, length: float = 0.25) -> str:
    buffer = Buffer()
    positions, normals, held, weights, indices = [], [], [], [], []
    for i in range(joints + 1):
        at = min(i, joints - 1)
        for side in (-1, 1):
            positions.append((side * 0.2, i * length, 0.05 * side * (i % 3)))
            normals.append((0, 0, 1))
            held.append((at, max(at - 1, 0), min(at + 1, joints - 1), 0))
            weights.append((0.5, 0.25, 0.25, 0) if 0 < at < joints - 1 else (1, 0, 0, 0))
        if i:
            a = 2 * i - 2
            indices += [a, a + 1, a + 3, a, a + 3, a + 2]
    # (the inverse of where each joint rests, column by column)
    inverse = [(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, -i * length, 0, 1) for i in range(joints)]
    primitive = {"attributes": {
        "POSITION": buffer.add(positions, "VEC3", FLOAT, "f", ARRAY_BUFFER, True),
        "NORMAL": buffer.add(normals, "VEC3", FLOAT, "f", ARRAY_BUFFER),
        "JOINTS_0": buffer.add(held, "VEC4", USHORT, "H", ARRAY_BUFFER),
        "WEIGHTS_0": buffer.add(weights, "VEC4", FLOAT, "f", ARRAY_BUFFER),
        "COLOR_0": buffer.add([(0.25, 0.5, 0, 1)] * len(positions), "VEC4", FLOAT, "f", ARRAY_BUFFER)},
        "indices": buffer.add(indices, "SCALAR", USHORT, "H", ELEMENT_BUFFER), "mode": 4, "material": 0}
    matrices = buffer.add(inverse, "MAT4", FLOAT, "f")
    nodes = [{"name": "Vine", "children": [1, 2]}, {"name": "Ribbon", "mesh": 0, "skin": 0}]
    for i in range(joints):
        nodes.append({"name": f"Joint{i}", "translation": [0, length if i else 0, 0], **({"children": [i + 3]} if i + 1 < joints else {})})
    return json.dumps({
        "asset": {"version": "2.0", "generator": "tests/models/make_models.py"}, "scene": 0,
        "scenes": [{"name": "Scene", "nodes": [0]}], "nodes": nodes,
        "meshes": [{"name": "Ribbon", "primitives": [primitive]}],
        "materials": [{"name": "sway_leaf"}],
        "skins": [{"joints": list(range(2, joints + 2)), "inverseBindMatrices": matrices}],
        "buffers": [{"byteLength": len(buffer.data),
                     "uri": "data:application/octet-stream;base64," + base64.b64encode(buffer.data).decode("ascii")}],
        "bufferViews": buffer.views, "accessors": buffer.accessors}, indent="\t") + "\n"


def hush(frames: int = 12, delay: int = 576, padding: int = 700) -> bytes:
    """A silent mono MP3 at 32 kbit/s and 44100 Hz: an ID3 tag, a frame with an encoder's tag that says how many
    samples it added at both ends, and `frames` of 1152 samples."""
    head = bytes((0xFF, 0xFB, 0x10, 0xC0))
    size = 144 * 32000 // 44100
    empty = head + bytes(size - len(head))
    tag = (b"Info" + struct.pack(">II", 1, frames) + b"LAME3.100" + bytes(12)
           + bytes((delay >> 4, (delay & 15) << 4 | padding >> 8, padding & 255)))
    first = head + bytes(17) + tag
    return b"ID3\x04\0\0" + bytes((0, 0, 0, 20)) + bytes(20) + first + bytes(size - len(first)) + empty * frames


def main() -> None:
    PROJECT.mkdir(exist_ok=True)
    (PROJECT / "checker.png").write_bytes(checker())
    (PROJECT / "hush.mp3").write_bytes(hush())
    obj, mtl = crate()
    (PROJECT / "crate.obj").write_text(obj, encoding="utf-8", newline="\n")
    (PROJECT / "crate.mtl").write_text(mtl, encoding="utf-8", newline="\n")
    (PROJECT / "tower.gltf").write_text(tower(), encoding="utf-8", newline="\n")
    (PROJECT / "vine.gltf").write_text(vine(), encoding="utf-8", newline="\n")
    print("wrote checker.png, crate.obj, crate.mtl, tower.gltf, vine.gltf in", PROJECT)


if __name__ == "__main__":
    main()
