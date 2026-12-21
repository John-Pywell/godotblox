"""Godot API knowledge for the transpiler, loaded from `extension_api.json`
(dump with: godot --headless --dump-extension-api-with-docs)."""
from __future__ import annotations

import json
import os
import pickle
from typing import Dict, Optional


def norm_type(t: Optional[str]) -> Optional[str]:
    """Normalise an API / annotation type name to the transpiler's static type lattice."""
    if not t:
        return None
    if t in ("Variant", "void", "Nil", "null"):
        return None
    if t in ("StringName", "NodePath", "String"):
        return "String"
    if t in ("Vector2i", "Vector2"):
        return "Vector2"
    if t in ("Vector3i", "Vector3"):
        return "Vector3"
    if t in ("Vector4i", "Vector4"):
        return "Vector4"
    if t in ("Rect2i", "Rect2"):
        return "Rect2"
    if t.startswith("Packed") and t.endswith("Array"):
        return "Array"
    if t.startswith("typedarray::") or t.startswith("Array["):
        return "Array"
    if t.startswith("typeddictionary::") or t.startswith("Dictionary["):
        return "Dictionary"
    if t.startswith("enum::") or t.startswith("bitfield::"):
        return "int"
    if "," in t:  # "Texture2D,-AnimatedTexture" style hints
        return norm_type(t.split(",")[0])
    return t


# The elements of an array known to be a PackedByteArray: ints, which are kept in a Luau buffer that
# transpiled code reads and writes itself (src/engine/core/ByteArray.luau).
BYTE = "byte"

# What one element of each packed array type is.
PACKED_ELEMENTS = {
    "PackedByteArray": BYTE, "PackedInt32Array": "int", "PackedInt64Array": "int",
    "PackedFloat32Array": "float", "PackedFloat64Array": "float", "PackedStringArray": "String",
    "PackedVector2Array": "Vector2", "PackedVector3Array": "Vector3", "PackedVector4Array": "Vector4",
    "PackedColorArray": "Color",
}


def value_type(el: Optional[str]) -> Optional[str]:
    """The static type of an element that is read out of an array whose elements are `el`."""
    return "int" if el == BYTE else el


def element_type(t: Optional[str]) -> Optional[str]:
    """The static type of the elements of the array type `t` of the API (`PackedVector3Array`,
    `typedarray::Node`), or None when `t` is no array or does not say."""
    if not t:
        return None
    if t in PACKED_ELEMENTS:
        return PACKED_ELEMENTS[t]
    if t.startswith("typedarray::"):
        inner = t[len("typedarray::"):]
        return norm_type(inner.rsplit(":", 1)[-1]) if inner else None
    return None


class NClass:
    __slots__ = ("name", "parent", "methods", "props", "prop_index", "signals", "consts", "enums", "instantiable",
                 "elements")

    def __init__(self, name):
        self.name = name
        self.parent: Optional[str] = None
        self.methods: Dict[str, tuple] = {}   # name -> (ret type, is_static, is_vararg, nargs, is_virtual)
        self.props: Dict[str, tuple] = {}     # name -> (type, setter, getter)
        self.prop_index: Dict[str, int] = {}  # name -> the index its setter and getter take, for those that take one
        self.signals: Dict[str, int] = {}     # name -> nargs
        self.consts: Dict[str, int] = {}      # includes enum values
        self.enums: Dict[str, Dict[str, int]] = {}
        self.instantiable = True
        self.elements: Dict[str, str] = {}    # method or property that gives an array -> its elements' type


class BClass:
    __slots__ = ("name", "methods", "members", "consts", "enums")

    def __init__(self, name):
        self.name = name
        self.methods: Dict[str, tuple] = {}   # name -> (ret type, is_static)
        self.members: Dict[str, str] = {}
        self.consts: Dict[str, tuple] = {}    # name -> (type, value string)
        self.enums: Dict[str, Dict[str, int]] = {}


# Functions of the @GDScript scope (not part of utility_functions in the JSON)
GDSCRIPT_FUNCS = {
    "load": None, "preload": None, "range": "Array", "len": "int", "print_debug": None, "print_stack": None,
    "get_stack": "Array", "char": "String", "ord": "int", "convert": None, "inst_to_dict": "Dictionary",
    "dict_to_inst": None, "is_instance_of": "bool", "type_exists": "bool", "Color8": "Color", "assert": None,
}

# Builtin value types usable as constructors / namespaces
BUILTIN_TYPES = {
    "bool", "int", "float", "String", "StringName", "NodePath", "Vector2", "Vector2i", "Vector3", "Vector3i",
    "Vector4", "Vector4i", "Rect2", "Rect2i", "Transform2D", "Transform3D", "Basis", "Quaternion", "Plane", "AABB",
    "Projection", "Color", "RID", "Callable", "Signal", "Dictionary", "Array", "PackedByteArray",
    "PackedInt32Array", "PackedInt64Array", "PackedFloat32Array", "PackedFloat64Array", "PackedStringArray",
    "PackedVector2Array", "PackedVector3Array", "PackedColorArray", "PackedVector4Array", "Variant",
}


# Properties that a class has only through _set and _get, so that the JSON does not list them:
# {class: {name: type}}. (Those with a "/" in their name cannot be written as a member.)
DYNAMIC_PROPS = {
    "PhysicalBone3D": {"bone_name": "StringName"},
}

# The cache of the parsed API. Its name changes with the shape of what is stored.
CACHE_SUFFIX = ".3.pickle"


class Api:
    def __init__(self, json_path: str):
        cache = json_path + CACHE_SUFFIX
        if os.path.exists(cache) and os.path.getmtime(cache) >= os.path.getmtime(json_path):
            with open(cache, "rb") as f:
                self.__dict__.update(pickle.load(f))
            return
        with open(json_path, encoding="utf-8") as f:
            d = json.load(f)
        self.classes: Dict[str, NClass] = {}
        self.builtins: Dict[str, BClass] = {}
        self.utility: Dict[str, Optional[str]] = {}
        self.global_consts: Dict[str, int] = {}
        self.global_enums: Dict[str, Dict[str, int]] = {}
        self.singletons: Dict[str, str] = {}
        for c in d["classes"]:
            nc = NClass(c["name"])
            nc.parent = c.get("inherits")
            nc.instantiable = c.get("is_instantiable", True)
            for m in c.get("methods", []):
                ret = (m.get("return_value") or {}).get("type")
                nc.methods[m["name"]] = (norm_type(ret), m.get("is_static", False), m.get("is_vararg", False),
                                         len(m.get("arguments", [])), m.get("is_virtual", False))
                if element_type(ret) is not None:
                    nc.elements[m["name"]] = element_type(ret)
            for p in c.get("properties", []):
                nc.props[p["name"]] = (norm_type(p["type"]), p.get("setter") or None, p.get("getter") or None)
                if element_type(p["type"]) is not None:
                    nc.elements[p["name"]] = element_type(p["type"])
                if p.get("index", -1) >= 0:
                    nc.prop_index[p["name"]] = p["index"]
            for s in c.get("signals", []):
                nc.signals[s["name"]] = len(s.get("arguments", []))
            for k in c.get("constants", []):
                nc.consts[k["name"]] = k["value"]
            for e in c.get("enums", []):
                vals = {v["name"]: v["value"] for v in e["values"]}
                nc.enums[e["name"]] = vals
                nc.consts.update(vals)
            self.classes[nc.name] = nc
        for b in d["builtin_classes"]:
            bc = BClass(b["name"])
            for m in b.get("methods", []):
                bc.methods[m["name"]] = (norm_type(m.get("return_type")), m.get("is_static", False))
            for m in b.get("members", []):
                bc.members[m["name"]] = norm_type(m["type"])
            for k in b.get("constants", []):
                bc.consts[k["name"]] = (norm_type(k["type"]), k["value"])
            for e in b.get("enums", []):
                vals = {v["name"]: v["value"] for v in e["values"]}
                bc.enums[e["name"]] = vals
            self.builtins[bc.name] = bc
        for u in d["utility_functions"]:
            self.utility[u["name"]] = norm_type(u.get("return_type"))
        for e in d["global_enums"]:
            vals = {v["name"]: v["value"] for v in e["values"]}
            self.global_enums[e["name"]] = vals
            self.global_consts.update(vals)
        for s in d["singletons"]:
            self.singletons[s["name"]] = s["type"]
        with open(cache, "wb") as f:
            pickle.dump(self.__dict__, f)

    # ------------------------------------------------------------------ class queries
    def is_class(self, name) -> bool:
        return name in self.classes

    def chain(self, name):
        while name in self.classes:
            c = self.classes[name]
            yield c
            name = c.parent

    def inherits(self, name, base) -> bool:
        return any(c.name == base for c in self.chain(name))

    def find_method(self, cls, name):
        for c in self.chain(cls):
            m = c.methods.get(name)
            if m is not None:
                return m
        return None

    def find_prop(self, cls, name):
        for c in self.chain(cls):
            p = c.props.get(name)
            if p is not None:
                return p
        return None

    def find_elements(self, cls, name) -> Optional[str]:
        """The type of the elements of the array that the method or property `name` gives. (Some
        properties are declared as plain arrays whose getter returns a packed one.)"""
        for c in self.chain(cls):
            if name in c.elements:
                return c.elements[name]
            if name in c.props:
                getter = c.props[name][2]
                return self.find_elements(cls, getter) if getter and getter != name else None
            if name in c.methods:
                return None
        return None

    def find_signal(self, cls, name) -> bool:
        return any(name in c.signals for c in self.chain(cls))

    def find_const(self, cls, name):
        for c in self.chain(cls):
            if name in c.consts:
                return c.consts[name]
        return None

    def find_enum(self, cls, name):
        for c in self.chain(cls):
            if name in c.enums:
                return c.enums[name]
        return None
