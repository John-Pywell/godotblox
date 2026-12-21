#!/usr/bin/env python3
"""gen_natives.py - generate the table of Godot classes the runtime fills its gaps from.

    python tools/gen_natives.py [--port DIR]   -> <port>/generated/res/_natives.luau
    python tools/gen_natives.py --bundled      -> src/engine/gen/NativeData.luau

For every Godot class in the set plus all of their ancestors: parent, integer constants (incl.
enum values), signals and the default value of every property the class declares.
`scene/Natives.luau` uses this to create a stub for each class the engine does not implement
by hand and to fill in properties / constants that the hand-written classes leave out, so
reads of any Godot property return Godot's default.

The bundled table covers the classes the runtime declares itself (`Class.native("X"` in
src/engine) and the list EXTRA below. A port's table adds every class its scripts and scenes
touch (`used_native` in generated/res/_report.json, written by the transpiler) and replaces
the bundled one when the game boots.

Inputs: Godot's extension_api.json and the property values of fresh instances, both obtained
and cached by godot_api.py.
"""
import argparse
import json
import os
import re
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "gd2luau"))
import fsutil  # noqa: E402
import godot_api  # noqa: E402
import project  # noqa: E402
from api import Api  # noqa: E402

EXTRA = [
    "Object", "RefCounted", "Resource", "Node", "CanvasItem", "Node2D", "Control", "Viewport", "Window",
    "SubViewport", "World2D", "KinematicCollision2D", "PhysicsDirectSpaceState2D", "PhysicsRayQueryParameters2D",
    "PhysicsShapeQueryParameters2D", "PhysicsPointQueryParameters2D", "SceneTreeTimer", "InputEventMouseMotion",
    "InputEventShortcut", "Label", "TextureButton", "HBoxContainer", "PanelContainer", "AtlasTexture",
    "Tween", "WeakRef", "ConvexPolygonShape2D", "ConcavePolygonShape2D", "SegmentShape2D", "WorldBoundaryShape2D",
    "SeparationRayShape2D", "AnimationNodeStateMachinePlayback", "TileData", "TileMapLayer", "TileMapPattern",
    "StyleBoxEmpty", "StyleBoxTexture", "Marker2D", "RemoteTransform2D", "VisibleOnScreenNotifier2D",
    "AudioStreamRandomizer", "AudioListener2D", "AudioEffectLowPassFilter", "AudioEffectHighPassFilter",
    "AudioEffectDistortion", "AudioEffectDelay", "AudioEffectChorus", "AudioEffectCompressor", "AudioEffectLimiter",
    "AudioEffectEQ", "AudioEffectFilter", "AudioEffectAmplify", "AudioEffectPitchShift", "HScrollBar", "VScrollBar",
    "ScrollBar", "HSlider", "VSlider", "ProgressBar", "CheckBox", "CheckButton", "LineEdit", "PlaceholderTexture2D",
    "MainLoop", "Texture2D", "ProjectSettings", "Marshalls", "ClassDB", "Performance", "TextServer", "Geometry2D",
    "JavaScriptBridge", "InputEventMIDI", "InputEventGesture", "InputEventScreenTouch", "InputEventScreenDrag",
    "RandomNumberGenerator", "Mutex", "Thread", "Semaphore", "ConfigFile", "RegEx", "RegExMatch", "Noise",
    "FastNoiseLite", "NoiseTexture2D", "CanvasTexture", "LabelSettings", "PhysicsMaterial", "World3D",
    "Engine", "OS", "Time", "DisplayServer", "RenderingServer", "ResourceLoader", "Script", "HTTPClient",
    "AudioStreamMP3", "AudioStreamOggVorbis", "CanvasItemMaterial", "ParticleProcessMaterial",
    "NavigationPolygon", "ConcavePolygonShape3D", "ConvexPolygonShape3D", "StaticBody3D", "CollisionShape3D", "CenterContainer", "MarginContainer", "Panel", "StyleBoxFlat", "Theme",
]
SKIP_3D_ROOTS = ("Node3D",)


def lnum(v) -> str:
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, int):
        return str(v)
    if v != v:
        return "0/0"
    if v in (float("inf"), float("-inf")):
        return "math.huge" if v > 0 else "-math.huge"
    r = repr(float(v))
    if r.endswith(".0"):
        r = r[:-2]
    return r


def lstr(s: str) -> str:
    out = ['"']
    for ch in s:
        o = ord(ch)
        if ch == '"':
            out.append('\\"')
        elif ch == "\\":
            out.append("\\\\")
        elif ch == "\n":
            out.append("\\n")
        elif ch == "\r":
            out.append("\\r")
        elif ch == "\t":
            out.append("\\t")
        elif o < 32:
            out.append("\\x%02x" % o)
        else:
            out.append(ch)
    out.append('"')
    return "".join(out)


def f32(x: float) -> float:
    """Dumped floats are float32 widened to double (9.80000019073486): print them short."""
    import struct
    for digits in range(1, 10):
        s = "%.*g" % (digits, x)
        if struct.unpack("f", struct.pack("f", float(s)))[0] == struct.unpack("f", struct.pack("f", x))[0]:
            return float(s)
    return x


def encode(entry) -> str:
    """instances.json property entry -> Luau expression (None = cannot be represented)."""
    v = entry.get("v")
    ty = entry.get("type")
    if v is None:
        return "E.NIL"
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return lnum(v)
    if isinstance(v, str):
        return lstr(v)
    if isinstance(v, dict):
        t = v.get("t")
        x = v.get("v")
        if t == "float":
            if x is None:
                return "0"
            return lnum(f32(float(x)) if abs(float(x)) < 1e30 else float(x))
        if t in ("Vector2", "Vector2i"):
            return "E.V2(%s, %s)" % (lnum(f32(x[0])), lnum(f32(x[1])))
        if t in ("Vector3", "Vector3i"):
            return "E.V3(%s, %s, %s)" % tuple(lnum(f32(c)) for c in x)
        if t == "Color":
            return "E.Color(%s)" % ", ".join(lnum(f32(c)) for c in x)
        if t in ("Rect2", "Rect2i"):
            return "E.Rect2(%s)" % ", ".join(lnum(f32(c)) for c in x)
        if t == "Transform2D":
            return "E.T2(%s)" % ", ".join(lnum(f32(c)) for c in x)
        if t in ("NodePath", "StringName", "String"):
            return lstr(x or "")
        if t == "Array":
            return "E.ARR"
        if t == "Dictionary":
            return "E.DICT"
        if t == "Object":
            return "E.NIL"
        return None
    return None


def runtime_classes() -> set:
    """Classes the hand-written runtime declares."""
    names = set()
    for directory, _, files in os.walk(os.path.join(ROOT, "src", "engine")):
        for filename in files:
            if filename.endswith(".luau"):
                with open(os.path.join(directory, filename), encoding="utf-8") as f:
                    names.update(re.findall(r'Class\.native\(\s*"(\w+)"', f.read()))
    return names


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    project.add_argument(ap)
    ap.add_argument("--bundled", action="store_true", help="write the runtime's own table instead of a port's")
    ap.add_argument("--godot", help="Godot console executable (default: $GODOTBLOX_GODOT, then the usual folders)")
    args = ap.parse_args(argv)
    api = Api(str(godot_api.api_json(args.godot)))
    used = set(EXTRA) | runtime_classes()
    if args.bundled:
        out = os.path.join(ROOT, "src", "engine", "gen", "NativeData.luau")
    else:
        port = project.load(args.port)
        report = port.res / "_report.json"
        try:
            rep = json.load(open(report, encoding="utf-8"))
        except OSError:
            raise SystemExit(f"{report} is missing: run tools/gd2luau/gd2luau.py first") from None
        used |= set(rep.get("used_native", []))
        out = str(port.res / "_natives.luau")
    used = {c for c in used if api.is_class(c)}
    # ancestors
    full = set()
    for c in used:
        for a in api.chain(c):
            full.add(a.name)

    def is3d(c):
        return any(a.name in SKIP_3D_ROOTS for a in api.chain(c))

    # order: base first, then by name
    def depth(c):
        return len(list(api.chain(c)))
    order = sorted(full, key=lambda c: (depth(c), c))

    inst = godot_api.instances(sorted(full), args.godot)

    # property defaults: own instance, else any dumped descendant
    desc = {}
    for c in inst:
        if "props" not in inst[c]:
            continue
        if not api.is_class(c):
            continue
        for a in api.chain(c):
            desc.setdefault(a.name, []).append(c)

    lines = []
    lines.append("--!nocheck")
    lines.append("-- generated by tools/gen_natives.py - do not edit")
    lines.append("-- { name, parent, constants, {prop, default, ...}, {signal, ...} } base classes first")
    lines.append("return function(E)")
    lines.append("return {")
    nprops = 0
    for c in order:
        nc = api.classes[c]
        consts = ", ".join("%s = %d" % (k, v) for k, v in sorted(nc.consts.items()))
        props = []
        if not is3d(c):
            sources = [c] if c in inst and "props" in inst[c] else []
            sources += [d for d in desc.get(c, []) if d != c]
            for pname in nc.props:
                if "/" in pname:
                    continue
                val = None
                for s in sources:
                    e = inst[s]["props"].get(pname)
                    if e is not None:
                        val = encode(e)
                        if val is not None:
                            break
                if val is None:
                    val = "E.NIL"
                props.append("%s, %s" % (lstr(pname), val))
                nprops += 1
        sigs = ", ".join(lstr(s) for s in sorted(nc.signals))
        parent = lstr(nc.parent) if nc.parent else "nil"
        lines.append("\t{%s, %s, {%s}, {%s}, {%s}}," % (lstr(c), parent, consts, ", ".join(props), sigs))
    lines.append("}")
    lines.append("end")
    fsutil.write_if_changed(out, "\n".join(lines) + "\n")
    print("gen_natives: %d classes, %d property defaults -> %s" % (len(order), nprops, os.path.relpath(out)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
