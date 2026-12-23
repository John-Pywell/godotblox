"""GDScript -> Luau transpiler.

    python gd2luau.py [--port DIR] [--out DIR] [--only TEXT] [--api extension_api.json]

Transpiles every `.gd` script of the port's Godot project (see ../project.py for what belongs
to it). Output, in `<port>/generated/res` unless --out names another folder: one
`<res path>.gd.luau` module per script (a `function(GD) ... return C end` factory),
`_index.luau` (class_name -> path, autoloads) and `_report.json` (API usage, unresolved names,
places that need review).  See ../../ARCHITECTURE.md for the runtime conventions.

A port can change a script before it is parsed: a replacement file in its overlay folder, or
the `patch_script(path, source) -> source` function of its hooks module.
"""
from __future__ import annotations

import json
import os
import re
import sys
import time
from typing import Any, Dict, List, Optional

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import gdparser as P  # noqa: E402
import godot_api  # noqa: E402
import project  # noqa: E402
from fsutil import write_text, write_if_changed  # noqa: E402
from api import Api, norm_type, BUILTIN_TYPES, DYNAMIC_PROPS, GDSCRIPT_FUNCS, PACKED_ELEMENTS, BYTE, value_type  # noqa: E402

# ------------------------------------------------------------------------------------------
# constants
# ------------------------------------------------------------------------------------------
LUA_KEYWORDS = {
    "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "if", "in", "local", "nil", "not",
    "or", "repeat", "return", "then", "true", "until", "while", "continue",
}
# @rpc arguments: value -> the setting it gives
RPC_ARGS = {"authority": "mode", "any_peer": "mode", "call_remote": "sync", "call_local": "sync",
            "reliable": "transfer", "unreliable": "transfer", "unreliable_ordered": "transfer"}
HELPERS = [
    # (local name, GD field)
    ("G", "G"), ("M", "M"), ("M3", "M3"), ("T", "truthy"), ("S", "Str"), ("V2", "V2"), ("A", "A"), ("D", "D"),
    ("Color", "Color"), ("Rect2", "Rect2"), ("Transform2D", "Transform2D"),
    ("V3", "V3"), ("Vector4", "Vector4"), ("Basis", "Basis"), ("Transform3D", "Transform3D"),
    ("Quaternion", "Quaternion"), ("AABB", "AABB"), ("Plane", "Plane"), ("Projection", "Projection"),
    ("add", "add"), ("mod", "mod"), ("has", "contains"), ("iter", "iter"), ("setp", "setp"), ("getp", "getp"),
    ("sig", "sig"), ("setf", "setf"), ("getf", "getf"), ("seti", "seti"), ("idx", "idx"), ("toint", "toint"),
    ("idiv", "idiv"), ("str", "str"), ("strf", "strf"), ("fmt", "fmt"), ("co", "co"), ("await", "await"),
    ("callable", "callable"), ("isa", "is"), ("as_", "as"), ("len", "len"), ("call", "call"), ("mcall", "mcall"),
    ("bytes", "bytes"), ("slice", "Slice"), ("append", "append"),
]
RESERVED_LOCALS = LUA_KEYWORDS | {h[0] for h in HELPERS} | {
    "GD", "C", "C0", "self", "vector", "math", "string", "table", "bit32", "type", "typeof", "error", "select", "tostring",
    "tonumber", "pairs", "ipairs", "next", "print", "rawget", "rawset", "setmetatable", "getmetatable", "unpack",
    "coroutine", "os", "utf8", "buffer", "debug", "require", "game", "script", "workspace", "task", "pcall", "xpcall",
    "assert", "_G", "_", "shared", "tick", "time", "wait", "delay", "spawn", "warn", "newproxy", "gcinfo",
}

P_OR, P_AND, P_CMP, P_CONCAT, P_ADD, P_MUL, P_UNARY, P_POW, P_ATOM, P_PREFIX = 1, 2, 3, 4, 5, 6, 7, 8, 9, 10

NUM = ("int", "float", "num")
UNSET = "<unset>"
FREE_PASSES = 3      # passes over the scripts in which the type of a declaration may still narrow
REPORT_PLACES = 12   # places the report names for each entry

VALUE_COMPONENTS = {
    "Vector2": {"x": "float", "y": "float"},
    "Color": {"r": "float", "g": "float", "b": "float", "a": "float", "r8": "int", "g8": "int", "b8": "int",
              "a8": "int", "h": "float", "s": "float", "v": "float"},
    "Rect2": {"position": "Vector2", "size": "Vector2", "end": "Vector2"},
    "Transform2D": {"x": "Vector2", "y": "Vector2", "origin": "Vector2"},
    "Vector3": {"x": "float", "y": "float", "z": "float"},
    "Vector4": {"x": "float", "y": "float", "z": "float", "w": "float"},
    "Quaternion": {"x": "float", "y": "float", "z": "float", "w": "float"},
    "Basis": {"x": "Vector3", "y": "Vector3", "z": "Vector3"},
    "Transform3D": {"basis": "Basis", "origin": "Vector3"},
    "AABB": {"position": "Vector3", "size": "Vector3", "end": "Vector3"},
    "Plane": {"normal": "Vector3", "d": "float", "x": "float", "y": "float", "z": "float"},
    "Projection": {"x": "Vector4", "y": "Vector4", "z": "Vector4", "w": "Vector4"},
}
# value types held in tables (immutable, with operator metatables); methods are `value:name(...)`
TABLE_VALUES = ("Color", "Rect2", "Transform2D", "Vector4", "Basis", "Transform3D", "Quaternion", "AABB",
                "Plane", "Projection")
TYPES_3D = ("Vector4", "Basis", "Transform3D", "Quaternion", "AABB", "Plane", "Projection")
# static type -> the runtime table holding its constants and static functions
STATIC_TABLE = {"Vector2": "V2", "Vector2i": "V2", "Vector3": "V3", "Vector3i": "V3", "Vector4": "Vector4",
                "Vector4i": "Vector4", "Color": "Color", "Rect2": "Rect2", "Rect2i": "Rect2",
                "Transform2D": "Transform2D", "Basis": "Basis", "Transform3D": "Transform3D",
                "Quaternion": "Quaternion", "AABB": "AABB", "Plane": "Plane", "Projection": "Projection"}
COLOR_VIRTUAL = {"r8", "g8", "b8", "a8", "h", "s", "v"}
UNKNOWN_COMPONENTS = {"x", "y", "z", "w", "r", "g", "b", "a", "origin", "basis", "normal", "d", "r8", "g8", "b8",
                      "a8", "h", "s", "v"}

# builtin functions mapped straight to Luau when every argument is statically a number
MATH_POLY = {  # polymorphic in Godot (accept vectors) -> only direct when args are numbers
    "abs": "math.abs", "floor": "math.floor", "ceil": "math.ceil", "round": "math.round", "sign": "math.sign",
    "min": "math.min", "max": "math.max",
}
MATH_DIRECT = {  # numeric-only signatures
    "sqrt": "math.sqrt", "sin": "math.sin", "cos": "math.cos", "tan": "math.tan", "asin": "math.asin",
    "acos": "math.acos", "atan": "math.atan", "atan2": "math.atan2", "exp": "math.exp", "pow": "math.pow",
    "fmod": "math.fmod", "absf": "math.abs", "absi": "math.abs", "floorf": "math.floor", "ceilf": "math.ceil",
    "roundf": "math.round", "floori": "math.floor", "ceili": "math.ceil", "roundi": "math.round",
    "minf": "math.min", "maxf": "math.max", "mini": "math.min", "maxi": "math.max", "signf": "math.sign",
    "signi": "math.sign", "deg_to_rad": "math.rad", "rad_to_deg": "math.deg", "sinh": "math.sinh",
    "cosh": "math.cosh", "tanh": "math.tanh",
}
INT_FUNCS = {"floori", "ceili", "roundi", "absi", "mini", "maxi", "signi", "clampi", "wrapi", "posmod", "randi",
             "randi_range", "len", "ord", "hash", "typeof", "int", "nearest_po2", "snappedi"}


# What a call may be without counting as work
ARITHMETIC = (set(MATH_POLY) | set(MATH_DIRECT) | INT_FUNCS | BUILTIN_TYPES | {
    "clamp", "clampf", "lerp", "lerpf", "fposmod", "smoothstep", "inverse_lerp", "remap", "is_equal_approx",
    "is_zero_approx", "randf", "randf_range", "range", "Color8"}) - {"hash"}
# Methods of values and containers that take as long whatever they hold
QUICK_METHODS = {"append", "push_back", "size", "is_empty", "get", "dot", "cross", "length", "length_squared",
                 "distance_to", "distance_squared_to", "normalized", "is_zero_approx", "abs", "floor", "ceil", "round",
                 "has_point", "get_center"}


def is_work(node, functions) -> bool:
    """Whether what `node` runs may take long: a loop, or a call that is more than arithmetic.
    `functions(name)`: whether a script's function of that name may, None when no script has one."""
    if isinstance(node, (P.For, P.While)):
        return True
    if isinstance(node, P.Lambda):
        return False
    if isinstance(node, P.Call) and isinstance(node.func, (P.Name, P.Attr)):
        plain = isinstance(node.func, P.Name)
        name = node.func.id if plain else node.func.name
        work = functions(name)
        if work or (work is None and name not in (ARITHMETIC if plain else QUICK_METHODS)):
            return True
    elif isinstance(node, (P.Call, P.Await)):
        return True
    if isinstance(node, P.Node):
        return any(is_work(v, functions) for v in vars(node).values())
    if isinstance(node, (list, tuple)):
        return any(is_work(v, functions) for v in node)
    return False


# Godot's packed array types (a ByteArray at run time for bytes, one Array for all others), the one each PackedByteArray conversion
# returns, and how many `var a := b` initialisers are followed to find an array's declared type.
PACKED_TYPES = (
    "PackedByteArray", "PackedInt32Array", "PackedInt64Array", "PackedFloat32Array", "PackedFloat64Array",
    "PackedVector2Array", "PackedVector3Array", "PackedVector4Array", "PackedColorArray", "PackedStringArray",
)
PACKED_FROM_BYTES = {
    "to_int32_array": "PackedInt32Array", "to_int64_array": "PackedInt64Array",
    "to_float32_array": "PackedFloat32Array", "to_float64_array": "PackedFloat64Array",
    "to_vector2_array": "PackedVector2Array", "to_vector3_array": "PackedVector3Array",
    "to_vector4_array": "PackedVector4Array", "to_color_array": "PackedColorArray",
    "to_byte_array": "PackedByteArray",
}
PACKED_KIND_DEPTH = 4

# Array methods that give one element of the array, and those that give an array of the same
# elements.
ELEMENT_METHODS = {"front", "back", "pop_back", "pop_front", "pop_at", "pick_random", "get", "max", "min"}
SAME_ELEMENTS_METHODS = {"slice", "duplicate", "filter"}
# Methods of both Vector2 and Vector3 whose result differs for a vector whose z is 0, which is all
# that tells the two apart when a script does not say what the receiver is.
VECTOR_KIND_METHODS = {"cross", "angle_to", "max_axis_index", "min_axis_index", "maxf", "minf", "clampf"}
VECTOR_TYPES = {"Vector2", "Vector2i", "Vector3", "Vector3i"}

# How many constants `const A = B`, `const B = C` ... are followed to find the class one holds.
CONST_CLASS_DEPTH = 8


LITERAL_TYPES = {P.Bool: "bool", P.ArrayLit: "Array", P.DictLit: "Dictionary"}


def join(a, b):
    if a == UNSET:
        return b
    if b == UNSET:
        return a
    if a == b:
        return a
    if a == "nil":
        return b
    if b == "nil":
        return a
    if a in NUM and b in NUM:
        return "num"
    return None


def lua_str(s: str) -> str:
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
        elif o < 32 or o == 127:
            out.append("\\%03d" % o)
        else:
            out.append(ch)
    out.append('"')
    return "".join(out)


def is_ident(s: str) -> bool:
    return bool(re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", s)) and s not in LUA_KEYWORDS


def field(obj: str, name: str) -> str:
    return f"{obj}.{name}" if is_ident(name) else f"{obj}[{lua_str(name)}]"


def names_read(n, found):
    """Append to `found` every bare identifier the expression `n` reads when it is evaluated
    (a lambda's body runs later, so what it reads is left out)."""
    if isinstance(n, P.Name):
        found.append(n.id)
    elif isinstance(n, P.Lambda):
        return
    elif isinstance(n, P.Node):
        for value in vars(n).values():
            names_read(value, found)
    elif isinstance(n, (list, tuple)):
        for value in n:
            names_read(value, found)


# A variable that holds a script class itself (`var helper = load("res://helper.gd")`) has the
# soft type CLASS_T + the class's path; CLASS_REFS gives the class of each such type.
CLASS_T = "@"
CLASS_REFS: Dict[str, Any] = {}


class Ex:
    __slots__ = ("c", "t", "p", "ns", "lit", "el")

    def __init__(self, c, t=None, p=P_PREFIX, ns=None, lit=None, el=None):
        if t.__class__ is str and t[:1] == CLASS_T:
            if ns is None and t in CLASS_REFS:
                ns = ("class", CLASS_REFS[t])
            t = None
        self.c = c      # code
        self.t = t      # static type
        self.p = p      # precedence
        self.ns = ns    # namespace descriptor for class / type / singleton references
        self.lit = lit  # python value of a literal (numbers / strings) when known
        self.el = el    # static type of the elements, of an array whose declaration gives it

    def noted(self):
        """The type to record for a variable this value is stored in."""
        if self.ns is not None and self.ns[0] == "class":
            return CLASS_T + self.ns[1].path
        return self.t


def mcall(obj: str, name: str, al: str) -> str:
    """Method call `obj:name(args)`; names that are Luau keywords go through GD.mcall."""
    if is_ident(name):
        return f"{obj}:{name}({al})"
    if obj == "self":
        return f"self[{lua_str(name)}](self{', ' + al if al else ''})"
    return f"mcall({obj}, {lua_str(name)}{', ' + al if al else ''})"


def wrap(ex: Ex, minp: int) -> str:
    return ex.c if ex.p >= minp else "(" + ex.c + ")"


def pre(ex: Ex) -> str:
    return ex.c if ex.p == P_PREFIX else "(" + ex.c + ")"


# ------------------------------------------------------------------------------------------
# program model
# ------------------------------------------------------------------------------------------
class Member:
    __slots__ = ("kind", "name", "decl", "owner", "type", "extra", "ret", "coroutine", "el")

    def __init__(self, kind, name, decl, owner, type=None, extra=None):
        self.kind = kind    # var const enum enumval signal func
        self.name = name
        self.decl = decl
        self.owner = owner
        self.type = type    # hard type
        self.extra = extra
        self.ret = None
        self.coroutine = False
        self.el = None      # elements' type of the array a var or const is declared as, or a func to return


class ScriptClass:
    def __init__(self, path, ast: P.ClassDecl, outer: Optional["ScriptClass"] = None):
        self.path = path            # res://... ; an inner class: res://file.gd::Outer::Inner
        self.ast = ast
        self.outer = outer          # the class an inner class is declared in
        self.local_name = ast.name  # the name it has inside its file
        self.name = None if outer else ast.name   # global class_name
        self.extends = ast.extends
        self.parent: Optional[ScriptClass] = None
        self.native_base = "RefCounted"
        self.members: Dict[str, Member] = {}
        self.children: List[ScriptClass] = []
        self.inners: Dict[str, ScriptClass] = {}
        for inner in ast.inner:
            self.inners[inner.name] = ScriptClass(path + "::" + inner.name, inner, self)

    @property
    def top(self) -> "ScriptClass":
        c = self
        while c.outer is not None:
            c = c.outer
        return c

    def all_inner(self):
        """The inner classes declared in this class, at any depth, each after its outer."""
        for inner in self.inners.values():
            yield inner
            yield from inner.all_inner()

    @property
    def tname(self):
        return self.name or self.path


class Local:
    __slots__ = ("name", "lua", "type", "decl", "hard", "el", "assigned", "depth", "at", "writes")

    def __init__(self, name, lua, type, decl, hard):
        self.name, self.lua, self.type, self.decl, self.hard = name, lua, type, decl, hard
        self.el = None  # elements' type, of an array declared with one
        self.assigned = None  # the packed array type the assignment above gave it
        self.depth = 0  # how many lambdas enclose the declaration
        self.at = 0     # when it is declared, in Emitter.clock's time
        self.writes = []  # its assignments: (the lambda they are in or None, time, loops around them there)


SIGNAL_METHODS = {"connect", "disconnect", "is_connected", "emit", "get_connections", "has_connections"}


class Capture:
    """A lambda and the locals of the functions around it that it uses. GDScript copies those when
    the lambda is made, and gives every call of it a fresh copy; a Luau closure shares them with
    the function around it. The copies are written only where the two differ, which is known when
    the whole function has been read: until then a lambda's code holds a mark in each of the three
    places where a copy can add something (`Emitter.capture_text`)."""
    __slots__ = ("outer", "at", "loops", "locals")

    MARK = re.compile("\x01(\\d+)([a-c])\x02")

    def __init__(self, outer: Optional["Capture"]):
        self.outer = outer  # the lambda it is made in, or None
        self.at = 0
        self.loops = ()
        self.locals: Dict[int, Local] = {}

    def copied(self) -> List[str]:
        """The locals that change after the lambda is made, in the function that makes it."""
        out = []
        for loc in self.locals.values():
            for inside, at, loops in loc.writes:
                # (a loop around the declaration too makes a new local each round)
                if inside is self.outer and (at > self.at or any(
                        loop in self.loops and loop > loc.at for loop in loops)):
                    out.append(loc.lua)
                    break
        return out

    def assigned(self) -> List[str]:
        """The locals that the lambda's own body assigns."""
        return [loc.lua for loc in self.locals.values() if any(w[0] is self for w in loc.writes)]

    def text(self, place) -> str:
        if place == "b":
            names = ", ".join(self.assigned())
            return f"local {names} = {names}" if names else ""
        names = ", ".join(self.copied())
        if not names:
            return ""
        return f"(function({names}) return " if place == "a" else f" end)({names})"


class Program:
    def __init__(self, root, api: Api):
        self.root = root
        self.api = api
        self.by_path: Dict[str, ScriptClass] = {}
        self.class_names: Dict[str, ScriptClass] = {}
        self.autoloads: Dict[str, Optional[str]] = {}       # name -> script res path (or None)
        self.autoload_order: List[tuple] = []
        self.soft: Dict[int, Any] = {}
        self.acc: Dict[int, Any] = {}     # what the script being written says about declarations
        self.reads: set = set()           # the declarations whose soft type it asked for
        self.vars_by_name: Dict[str, List[Member]] = {}
        self.funcs_by_name: Dict[str, List[Member]] = {}
        self.script_signals: set = set()
        self.native_signal_names: set = set()
        self.native_prop_names: set = set()
        self.native_method_names: set = set()
        self.prop_type_by_name: Dict[str, Any] = {}
        self.dictionary_keys: set = set()   # the names that key the dictionaries written in the scripts
        self.setp_names: set = set()
        self.getp_names: set = set()
        self.script_setters: set = set()   # script variables with a setter (in any class)
        self.script_getters: set = set()
        self.m_names: set = set()
        self.report: Dict[str, Any] = {}
        self.overrides: Dict[str, str] = {}
        self.decisions: Dict[str, str] = {}
        self.constant_maps = False  # a script asks for a script's constants by name
        self.long_functions: Dict[str, bool] = {}

    # -------------------------------------------------------------------------- loading
    def add_script(self, res_path: str, src: str):
        ast = P.parse(src, res_path)
        sc = ScriptClass(res_path, ast)
        self.by_path[res_path] = sc
        CLASS_REFS[CLASS_T + res_path] = sc
        if "get_script_constant_map" in src:
            self.constant_maps = True
        for inner in sc.all_inner():
            self.by_path[inner.path] = inner
            CLASS_REFS[CLASS_T + inner.path] = inner
        if sc.name:
            self.class_names[sc.name] = sc
        return sc

    def lookup_class(self, name: str, ctx: Optional[ScriptClass]) -> Optional[ScriptClass]:
        """The script class a (possibly dotted) class name denotes inside the class `ctx`: an
        inner class of `ctx` or of a class enclosing it, a global class_name, or an inner
        class of one (`Outer.Inner`)."""
        head, _, rest = name.partition(".")
        found = None
        c = ctx
        while c is not None and found is None:
            if c.local_name == head and c.outer is not None:
                found = c
            else:
                found = c.inners.get(head)
            c = c.outer
        if found is None:
            found = self.class_names.get(head)
        if found is None and head.startswith("res://"):
            return self.by_path.get(name)
        while found is not None and rest:
            part, _, rest = rest.partition(".")
            found = found.inners.get(part)
        return found

    def link(self):
        api = self.api
        for sc in self.by_path.values():
            ext = sc.extends
            if ext is None:
                sc.native_base = "RefCounted"
            elif ext.startswith("res://"):
                sc.parent = self.by_path.get(ext)
                if sc.parent is None:
                    raise SystemExit(f"{sc.path}: extends unknown script {ext}")
            elif self.lookup_class(ext, sc.outer) is not None:
                sc.parent = self.lookup_class(ext, sc.outer)
            elif api.is_class(ext):
                sc.native_base = ext
            else:
                raise SystemExit(f"{sc.path}: extends unknown class {ext}")
        for sc in self.by_path.values():
            c, seen = sc, set()
            while c.parent is not None:
                if id(c) in seen:
                    raise SystemExit(f"{sc.path}: cyclic inheritance")
                seen.add(id(c))
                c = c.parent
            sc.native_base = c.native_base
            if sc.parent:
                sc.parent.children.append(sc)
        for sc in self.by_path.values():
            self.collect_members(sc)
        for sc in self.by_path.values():
            for m in sc.members.values():
                if m.kind == "var":
                    self.vars_by_name.setdefault(m.name, []).append(m)
                elif m.kind == "func":
                    self.funcs_by_name.setdefault(m.name, []).append(m)
                elif m.kind == "signal":
                    self.script_signals.add(m.name)
        # method names needing dynamic dispatch (receivers that may be strings / vectors / callables)
        for b in ("String", "StringName", "Vector2", "Vector2i", "Vector3", "Vector3i", "Callable", "NodePath"):
            self.m_names.update(api.builtins[b].methods.keys())

    def nodes(self):
        """Every node of the scripts' syntax trees."""
        left = [sc.ast for sc in self.by_path.values()]
        while left:
            item = left.pop()
            if isinstance(item, (list, tuple)):
                left.extend(item)
            elif isinstance(item, dict):
                left.extend(item.values())
            elif isinstance(item, P.Node):
                yield item
                left.extend(vars(item).values())

    def used_as_signal(self) -> set:
        out = set()
        for node in self.nodes():
            if isinstance(node, P.Call) and isinstance(node.func, P.Attr) and node.func.name in SIGNAL_METHODS \
                    and isinstance(node.func.obj, P.Attr):
                out.add(node.func.obj.name)
            elif isinstance(node, P.Await) and isinstance(node.expr, P.Attr):
                out.add(node.expr.name)
        return out

    def used_as_key(self) -> set:
        out = set()
        for node in self.nodes():
            if isinstance(node, P.DictLit):
                out.update(key.value for key, _value in node.items if isinstance(key, P.Str))
            elif isinstance(node, P.Index) and isinstance(node.index, P.Str):
                out.add(node.index.value)
        return out

    def inferred_value_type(self, d):
        """The type `var x := value` fixes, when the value is a literal or made by a value type's
        constructor."""
        if not d.infer or d.type is not None:
            return None
        v = d.value
        if isinstance(v, P.Call) and isinstance(v.func, P.Name) and v.func.id in STATIC_TABLE:
            return norm_type(v.func.id)
        if isinstance(v, P.Unary) and v.op == "-":
            v = v.operand
        if isinstance(v, P.Num):
            return "float" if v.is_float else "int"
        if isinstance(v, P.Str) and not v.prefix:
            return "String"
        return LITERAL_TYPES.get(type(v))

    def collect_members(self, sc: ScriptClass):
        for d in sc.ast.members:
            if isinstance(d, P.VarDecl):
                m = Member("var", d.name, d, sc, self.decl_type(d.type, sc) or self.inferred_value_type(d))
                m.el = self.declared_elements(d, sc)
                sc.members[d.name] = m
                if d.setter is not None:
                    self.script_setters.add(d.name)
                if d.getter is not None:
                    self.script_getters.add(d.name)
            elif isinstance(d, P.ConstDecl):
                m = Member("const", d.name, d, sc, self.decl_type(d.type, sc))
                m.el = self.declared_elements(d, sc)
                sc.members[d.name] = m
            elif isinstance(d, P.SignalDecl):
                sc.members[d.name] = Member("signal", d.name, d, sc)
            elif isinstance(d, P.FuncDecl):
                m = Member("func", d.name, d, sc)
                m.ret = self.decl_type(d.rettype, sc)
                m.el = self.elements_of(d.rettype, sc)
                m.coroutine = d.is_coroutine
                sc.members[d.name] = m
            elif isinstance(d, P.EnumDecl):
                values = {}
                nxt = 0  # None after an item whose value is only known when the script runs
                ok = True
                for name, expr in d.items:
                    if expr is None:
                        v = nxt
                    elif isinstance(expr, P.Num) and not expr.is_float:
                        v = int(expr.text, 0)
                    else:
                        ok = False
                        v = None
                    values[name] = v
                    nxt = v + 1 if v is not None else None
                if d.name:
                    sc.members[d.name] = Member("enum", d.name, d, sc, "Dictionary", values if ok else None)
                else:
                    for k, v in values.items():
                        sc.members[k] = Member("enumval", k, d, sc, None if not ok else "int", v)

    def decl_type(self, t: Optional[P.TypeRef], ctx: Optional[ScriptClass] = None):
        if t is None:
            return None
        return self.type_name(t.name, ctx)

    def elements_of(self, t: Optional[P.TypeRef], ctx: Optional[ScriptClass] = None):
        """The static type of the elements of the array type `t` (`Array[Vector3]`,
        `PackedVector3Array`), or None when `t` is no array or does not say."""
        if t is None:
            return None
        if t.name in PACKED_ELEMENTS:
            return PACKED_ELEMENTS[t.name]
        if t.name == "Array" and len(t.args) == 1:
            return self.decl_type(t.args[0], ctx)
        return None

    def declared_elements(self, d, ctx: Optional[ScriptClass] = None):
        """The elements' type of the array a variable or constant is declared as: by its type, or
        (`var a := PackedVector3Array()`) by the packed array it is made as."""
        if d.type is not None:
            return self.elements_of(d.type, ctx)
        v = d.value
        constant = isinstance(d, P.ConstDecl)
        if (constant or d.infer) and isinstance(v, P.Call) and isinstance(v.func, P.Name):
            return PACKED_ELEMENTS.get(v.func.id)
        if constant and isinstance(v, P.ArrayLit):  # a constant array keeps the elements it is written with
            kinds = {self.literal_type(item) for item in v.items}
            if len(kinds) == 1:
                return next(iter(kinds))
        return None

    @staticmethod
    def literal_type(v):
        """The static type of an expression that is a number, a string or a value type's
        constructor call, or None for any other."""
        if isinstance(v, P.Num):
            return "float" if v.is_float else "int"
        if isinstance(v, P.Str):
            return "String"
        if isinstance(v, P.Call) and isinstance(v.func, P.Name) and v.func.id in STATIC_TABLE:
            return norm_type(v.func.id)
        return None

    def type_name(self, name: str, ctx: Optional[ScriptClass] = None):
        """The static type a type name denotes in the class `ctx`: inner classes by path."""
        if ctx is not None and name not in BUILTIN_TYPES:
            sc = self.lookup_class(name, ctx)
            if sc is not None:
                return sc.path if sc.outer is not None else sc.tname
        return norm_type(name)

    def setup_native_sets(self, used_classes: set, engine_api: Optional[dict]):
        api = self.api
        expanded = set()
        for name in used_classes:
            for c in api.chain(name):
                expanded.add(c.name)
        self.used_native = expanded
        by_name: Dict[str, set] = {}
        for cname in sorted(expanded):
            c = api.classes[cname]
            for pn, (pt, _s, _g) in c.props.items():
                self.native_prop_names.add(pn)
                by_name.setdefault(pn, set()).add(pt)
            for pn, pt in DYNAMIC_PROPS.get(cname, {}).items():
                self.native_prop_names.add(pn)
                by_name.setdefault(pn, set()).add(pt)
            for sn in c.signals:
                self.native_signal_names.add(sn)
            for mn in c.methods:
                self.native_method_names.add(mn)
        # signals of objects that neither the scripts nor the Godot classes in use declare (a
        # platform's singleton): what is connected to, emitted or awaited by a name of its own
        for name in self.used_as_signal():
            if not (name in self.vars_by_name or name in self.funcs_by_name or name in self.native_prop_names
                    or name in self.native_method_names):
                self.native_signal_names.add(name)
        self.dictionary_keys = self.used_as_key()
        for pn, ts in by_name.items():
            if len(ts) == 1 and pn not in self.vars_by_name:
                self.prop_type_by_name[pn] = next(iter(ts))
        if engine_api:
            self.setp_names = set(engine_api["setters"])
            self.getp_names = set(engine_api["getters"])
        else:
            self.setp_names = set(self.native_prop_names)
            # A component write (transform.origin.y) first reads the virtual property.
            self.getp_names = set()
            engine = os.path.join(os.path.dirname(__file__), "..", "..", "src", "engine")
            for directory, _, files in os.walk(engine):
                for filename in files:
                    if filename.endswith(".luau"):
                        with open(os.path.join(directory, filename), encoding="utf-8") as f:
                            self.getp_names.update(re.findall(r'Class\.vprop\(\w+,\s*"([\w]+)"', f.read()))
        self.setp_names |= self.script_setters
        self.getp_names |= self.script_getters

    # -------------------------------------------------------------------------- lookups
    def find_member(self, sc: Optional[ScriptClass], name) -> Optional[Member]:
        while sc is not None:
            m = sc.members.get(name)
            if m is not None:
                return m
            sc = sc.parent
        return None

    def script_of(self, t) -> Optional[ScriptClass]:
        if not t:
            return None
        return self.class_names.get(t) or self.by_path.get(t)

    def const_class(self, m: Member) -> Optional[ScriptClass]:
        """The script class a constant holds when its value names one: `preload("res://x.gd")`,
        a class name, an inner class, or another such constant. None for any other value."""
        return self.class_named_by(m.decl.value, m.owner, 0)

    def class_named_by(self, v, ctx: ScriptClass, depth: int) -> Optional[ScriptClass]:
        if depth > CONST_CLASS_DEPTH:
            return None
        if isinstance(v, P.Call):
            if (isinstance(v.func, P.Name) and v.func.id == "preload" and len(v.args) == 1
                    and isinstance(v.args[0], P.Str)):
                return self.by_path.get(v.args[0].value)
            return None
        if isinstance(v, P.Name):
            c = ctx
            while c is not None:
                m = self.find_member(c, v.id)
                if m is not None:
                    return self.class_named_by(m.decl.value, m.owner, depth + 1) if m.kind == "const" else None
                c = c.outer
            return self.lookup_class(v.id, ctx)
        if isinstance(v, P.Attr):
            base = self.class_named_by(v.obj, ctx, depth + 1)
            if base is None:
                return None
            m = self.find_member(base, v.name)
            if m is not None:
                return self.class_named_by(m.decl.value, m.owner, depth + 1) if m.kind == "const" else None
            return base.inners.get(v.name)
        return None

    def native_of(self, t) -> Optional[str]:
        sc = self.script_of(t)
        if sc:
            return sc.native_base
        if t and self.api.is_class(t):
            return t
        return None

    def is_object_type(self, t) -> bool:
        return bool(t) and (self.script_of(t) is not None or self.api.is_class(t))

    # -------------------------------------------------------------------------- soft types
    def note(self, decl, t):
        k = id(decl)
        self.acc[k] = join(self.acc.get(k, UNSET), t)

    def note_by_name(self, name, t):
        """Records what an object of unknown type is given for a variable of a script's. (One declared
        with `:=` keeps its first value's type, whatever others of its name are given.)"""
        for m in self.vars_by_name.get(name, ()):
            if m.type is None and not m.decl.infer:
                self.note(m.decl, t)

    def soft_type(self, decl):
        self.reads.add(id(decl))
        t = self.soft.get(id(decl), UNSET)
        if t == UNSET or t == "nil":
            return None
        return t

    def member_type(self, m: Member):
        if m.type is not None:
            return m.type
        if m.kind in ("var", "const"):
            return self.soft_type(m.decl)
        return None

    def takes_long(self, name: str) -> Optional[bool]:
        """Whether a function of this name may take long (is_work), in any script that has one; None
        when none does. One that calls itself may."""
        found = self.funcs_by_name.get(name)
        if not found:
            return None
        if name not in self.long_functions:
            self.long_functions[name] = True
            self.long_functions[name] = any(is_work(m.decl.body, self.takes_long) for m in found)
        return self.long_functions[name]

    def func_ret(self, m: Member):
        if m.ret is not None or m.decl.rettype is not None:
            return m.ret
        if m.coroutine:
            return None
        return self.soft_type(m.decl)

    def rep(self, category, key, where=None):
        d = self.report.setdefault(category, {})
        lst = d.setdefault(key, [])
        if where and len(lst) < REPORT_PLACES:
            lst.append(where)


# ------------------------------------------------------------------------------------------
# emitter
# ------------------------------------------------------------------------------------------
class Emitter:
    def __init__(self, prog: Program, cls: ScriptClass):
        self.prog = prog
        self.api = prog.api
        self.cls = cls
        self.out: List[str] = []
        self.ind = 0
        self.scopes: List[Dict[str, Local]] = []
        self.func_stack: List[Any] = []
        self.tmp = 0
        self.in_class_level = False
        self.raw_members: set = set()   # variables accessed directly (inside their accessors)
        self.captures: List[Capture] = []       # every lambda of the class, by the number in its marks
        self.lambdas: List[Capture] = []        # the lambdas around the code being emitted
        self.loops: tuple = ()  # the loops around it, inside the innermost lambda (when each began)
        self.clock = 0          # counts declarations, assignments, loops and lambdas in source order

    # ---------------------------------------------------------------------- utilities
    def line(self, s=""):
        self.out.append("\t" * self.ind + s if s else "")

    def where(self, node) -> str:
        return f"{self.cls.path}:{getattr(node, 'line', 0)}"

    def rep(self, cat, key, node=None):
        self.prog.rep(cat, key, self.where(node) if node is not None else None)

    def new_tmp(self) -> str:
        self.tmp += 1
        return f"_t{self.tmp}"

    def push_scope(self):
        self.scopes.append({})

    def pop_scope(self):
        self.scopes.pop()

    def declare(self, name, type=None, decl=None, hard=False) -> Local:
        lua = name + "_" if name in RESERVED_LOCALS else name
        loc = Local(name, lua, type, decl, hard)
        loc.depth, loc.at = len(self.lambdas), self.tick()
        self.scopes[-1][name] = loc
        return loc

    def lookup_local(self, name) -> Optional[Local]:
        for s in reversed(self.scopes):
            loc = s.get(name)
            if loc is not None:
                for lam in self.lambdas[loc.depth:]:
                    lam.locals[id(loc)] = loc
                return loc
        return None

    def tick(self) -> int:
        self.clock += 1
        return self.clock

    def wrote(self, loc: Local):
        """Notes an assignment to a local after its declaration."""
        loc.writes.append((self.lambdas[-1] if self.lambdas else None, self.tick(), self.loops))

    def enter_loop(self):
        """-> what to give back to `self.loops` after the loop"""
        outside = self.loops
        self.loops = outside + (self.tick(),)
        return outside

    def resolve_captures(self):
        """Puts the copies of captured locals into the class's code in place of the marks."""
        if not self.captures:
            return

        def text(m):
            return self.captures[int(m.group(1))].text(m.group(2))

        out = []
        for chunk in self.out:
            if "\x01" not in chunk:
                out.append(chunk)
                continue
            for ln in chunk.split("\n"):
                new = Capture.MARK.sub(text, ln)
                if new.strip() or not ln.strip():  # (a mark alone on its line may give nothing)
                    out.append(new)
        self.out = out

    def local_type(self, loc: Local):
        if loc.hard:
            return loc.type
        if loc.decl is not None:
            return self.prog.soft_type(loc.decl)
        return None

    # ---------------------------------------------------------------------- class
    def emit_class(self) -> str:
        """The module of a script file: its class, then its inner classes."""
        cls = self.cls
        L = self.line
        L("--!nonstrict")
        L(f"-- {cls.path}  (generated by tools/gd2luau; do not edit)")
        L("return function(GD)")
        names = ", ".join(h[0] for h in HELPERS)
        fields = ", ".join("GD." + h[1] for h in HELPERS)
        L(f"local {names} = {fields}")
        self.emit_class_body()
        for inner in self.inner_order():
            L("do")
            sub = Emitter(self.prog, inner)
            sub.ind = self.ind + 1
            sub.emit_class_body()
            self.out.extend(sub.out)
            L("end")
        L("return C")
        L("end")
        return "\n".join(self.out) + "\n"

    def inner_order(self) -> List[ScriptClass]:
        """The file's inner classes, each after its outer class and after a base class
        declared in the same file."""
        todo = list(self.cls.all_inner())
        done = {id(self.cls)}
        order = []
        while todo:
            ready = [c for c in todo if id(c.outer) in done and
                     (c.parent is None or c.parent.top is not self.cls or id(c.parent) in done)]
            if not ready:
                raise SystemExit(f"{self.cls.path}: inner classes that extend each other in a cycle")
            for c in ready:
                todo.remove(c)
                done.add(id(c))
                order.append(c)
        return order

    def class_ref(self, sc: ScriptClass) -> str:
        """Code for the class table of a script class, from inside the class being emitted."""
        if sc is self.cls:
            return "C"
        if sc.outer is None:
            if sc is self.cls.top:
                return "C0"
            if sc.name:
                return field("G", sc.name)
            return f"GD.loadScript({lua_str(sc.path)})"
        return field(self.class_ref(sc.outer), sc.local_name)

    def extends_code(self) -> str:
        cls = self.cls
        if cls.parent is not None:
            return lua_str(cls.parent.path if cls.parent.outer is not None else cls.extends)
        return lua_str(cls.extends if cls.extends else "RefCounted")

    def emit_class_body(self):
        cls, prog = self.cls, self.prog
        ast = cls.ast
        L = self.line
        name = lua_str(cls.name) if cls.name else "nil"
        L(f"local C = GD.class({lua_str(cls.path)}, {name}, {self.extends_code()})")
        if cls.outer is None and cls.inners:
            L("local C0 = C")
        elif cls.outer is not None:
            L(f"{field(self.class_ref(cls.outer), cls.local_name)} = C")

        var_decls = [d for d in ast.members if isinstance(d, P.VarDecl)]
        inst_vars = [d for d in var_decls if not d.static]
        if inst_vars:
            L("GD.members(C, {" + ", ".join(lua_str(d.name) for d in inst_vars) + "})")
        exports = [d for d in inst_vars if d.export]
        if exports:
            items = []
            for d in exports:
                tn = d.type.name if d.type else ""
                flag = 0
                if d.type:
                    base = d.type.name
                    if base == "Array" and d.type.args:
                        if self.is_node_type(d.type.args[0].name):
                            flag = 2
                    elif self.is_node_type(base):
                        flag = 1
                items.append("{" + lua_str(d.name) + ", " + lua_str(tn) + (f", {flag}" if flag else "") + "}")
            L("GD.exports(C, {" + ", ".join(items) + "})")
        sigs = [d for d in ast.members if isinstance(d, P.SignalDecl)]
        if sigs:
            L("GD.signals(C, {" + ", ".join(lua_str(d.name) for d in sigs) + "})")

        # constants, enums, immutable defaults (class level: no `self`)
        self.in_class_level = True
        self.push_scope()
        init_items = []     # (decl) needing per-instance initialisation
        onready_items = []
        for d in self.class_level_order(ast.members):
            if isinstance(d, P.ConstDecl):
                ex = self.e(d.value)
                m = cls.members[d.name]
                if m.type is None:
                    prog.note(d, ex.noted())
                L(f"{field('C', d.name)} = {ex.c}")
            elif isinstance(d, P.EnumDecl):
                pairs = []
                nxt, nxt_code = 0, None
                for name, expr in d.items:
                    if expr is not None:
                        ex = self.e(expr)
                        code = ex.c
                        val = ex.lit if isinstance(ex.lit, int) and not isinstance(ex.lit, bool) else None
                    elif nxt is not None:
                        code, val = str(nxt), nxt
                    else:
                        code, val = f"{nxt_code} + 1", None
                    pairs.append((name, code))
                    if val is not None:
                        nxt, nxt_code = val + 1, None
                    else:
                        nxt, nxt_code = None, f"({code})"
                if d.name:
                    flat = ", ".join(f"{lua_str(k)}, {v}" for k, v in pairs)
                    L(f"{field('C', d.name)} = D({len(pairs)}, {{{flat}}})")
                else:
                    for k, v in pairs:
                        L(f"{field('C', k)} = {v}")
            elif isinstance(d, P.VarDecl) and not d.static:
                m = cls.members[d.name]
                if d.onready:
                    onready_items.append(d)
                    continue
                if d.value is None:
                    if m.type is None:
                        prog.note(d, "nil")
                        continue
                    dflt, mutable = self.type_default(d.type)
                    if dflt is None:
                        continue
                    if mutable:
                        init_items.append(d)
                    else:
                        L(f"{field('C', d.name)} = {dflt}")
                    continue
                if self.is_const_pure(d.value):
                    ex = self.e(d.value)
                    if m.type is None:
                        prog.note(d, ex.noted())
                    if not isinstance(d.value, P.Null):
                        L(f"{field('C', d.name)} = {self.coerce(ex, m.type, m.el)}")
                else:
                    init_items.append(d)
        self.pop_scope()
        self.in_class_level = False
        if prog.constant_maps:
            # what get_script_constant_map() lists: the class's own constants and enums
            names = []
            for d in ast.members:
                if isinstance(d, P.ConstDecl) or (isinstance(d, P.EnumDecl) and d.name):
                    names.append(d.name)
                elif isinstance(d, P.EnumDecl):
                    names.extend(name for name, _expr in d.items)
            if names:
                L("GD.consts(C, {" + ", ".join(lua_str(name) for name in names) + "})")

        for label, items in (("__init", init_items), ("__onready", onready_items)):
            if not items:
                continue
            L(f"function C.{label}(self)")
            self.ind += 1
            self.push_scope()
            self.func_stack.append(None)
            for d in items:
                m = cls.members[d.name]
                if d.value is None:
                    if m.type is None:
                        prog.note(d, "nil")
                        continue
                    dflt, _mutable = self.type_default(d.type)
                    if dflt is not None:
                        L(f"{field('self', d.name)} = {dflt}")
                    continue
                ex = self.e(d.value)
                if m.type is None:
                    prog.note(d, ex.noted())
                L(f"{field('self', d.name)} = {self.coerce(ex, m.type, m.el)}")
            self.func_stack.pop()
            self.pop_scope()
            self.ind -= 1
            L("end")

        for d in ast.members:
            if isinstance(d, P.FuncDecl):
                self.emit_func(d)
        self.emit_accessors(var_decls)
        self.emit_rpcs(ast)
        self.emit_static_vars([d for d in var_decls if d.static])
        self.resolve_captures()

    def emit_accessors(self, var_decls):
        """Setters and getters of script variables, in the class's `__setters` / `__getters`
        (what `setp` / `getp` and scene loading call)."""
        for d in var_decls:
            for kind, acc in (("set", d.setter), ("get", d.getter)):
                if acc is None:
                    continue
                target = field("C.__setters" if kind == "set" else "C.__getters", d.name)
                if acc.func is not None:
                    if kind == "set":
                        self.line(f"{target} = function(self, value) {mcall('self', acc.func, 'value')} end")
                    else:
                        self.line(f"{target} = function(self) return {mcall('self', acc.func, '')} end")
                    continue
                params = []
                if kind == "set":
                    params = [acc.param or P.Param(line=acc.line, name="value")]
                if acc.decl is None:  # one for all passes: types are kept by declaration
                    acc.decl = P.FuncDecl(line=acc.line, name=f"@{d.name}_{kind}ter", params=params, body=acc.body,
                                          rettype=d.type if kind == "get" else None)
                self.emit_func(acc.decl, target=target, raw={d.name})

    def emit_rpcs(self, ast):
        """`GD.rpcs(C, {name = {mode, sync, transfer, channel}})` for the class's @rpc methods."""
        entries = []
        self.in_class_level = True
        self.push_scope()
        for d in ast.members:
            if not isinstance(d, P.FuncDecl):
                continue
            for name, args in d.annotations:
                if name != "rpc":
                    continue
                conf = {"mode": '"authority"', "sync": '"call_remote"', "transfer": '"reliable"', "channel": "0"}
                for a in args:
                    if isinstance(a, P.Str) and a.value in RPC_ARGS:
                        conf[RPC_ARGS[a.value]] = lua_str(a.value)
                    elif isinstance(a, P.Str):
                        raise SystemExit(f"{self.where(a)}: unknown @rpc argument {a.value!r}")
                    else:
                        conf["channel"] = self.e(a).c
                key = d.name if is_ident(d.name) else f"[{lua_str(d.name)}]"
                entries.append(f"{key} = {{{conf['mode']}, {conf['sync']}, {conf['transfer']}, {conf['channel']}}}")
        self.pop_scope()
        self.in_class_level = False
        if entries:
            self.line("GD.rpcs(C, {" + ", ".join(entries) + "})")

    def emit_static_vars(self, decls):
        """Static variables live on the class table of the script that declares them; they are
        initialised when the script loads, after its functions exist."""
        if not decls:
            return
        self.in_class_level = True
        self.push_scope()
        for d in decls:
            m = self.cls.members[d.name]
            if d.value is None:
                if m.type is None:
                    self.prog.note(d, "nil")
                    continue
                dflt, _mutable = self.type_default(d.type)
                if dflt is not None:
                    self.line(f"{field('C', d.name)} = {dflt}")
                continue
            ex = self.e(d.value)
            if m.type is None:
                self.prog.note(d, ex.noted())
            self.line(f"{field('C', d.name)} = {self.coerce(ex, m.type, m.el)}")
        self.pop_scope()
        self.in_class_level = False

    def is_node_type(self, tname) -> bool:
        prog = self.prog
        sc = prog.script_of(tname)
        native = sc.native_base if sc else tname
        return prog.api.is_class(native) and prog.api.inherits(native, "Node")

    def type_default(self, t: P.TypeRef):
        """(code, is_mutable) for the implicit default of a typed variable without initialiser."""
        n = t.name
        if n in ("int", "float"):
            return "0", False
        if n == "bool":
            return "false", False
        if n in ("String", "StringName", "NodePath"):
            return '""', False
        if n in ("Vector2", "Vector2i"):
            return "V2.ZERO", False
        if n == "Color":
            return "Color.new(0, 0, 0, 1)", False
        if n in ("Rect2", "Rect2i"):
            return "Rect2.new()", False
        if n == "Transform2D":
            return "Transform2D.IDENTITY", False
        if n in ("Vector3", "Vector3i"):
            return "V3.ZERO", False
        if n in ("Vector4", "Vector4i"):
            return "Vector4.ZERO", False
        if n in ("Basis", "Transform3D", "Quaternion", "Projection"):
            return n + ".IDENTITY", False
        if n in ("AABB", "Plane"):
            return n + ".new()", False
        if n == "Callable":
            return "G.Callable()", False
        if n == "RID":
            return "G.RID()", False
        if n == "PackedByteArray":
            return "G.PackedByteArray()", True
        if n == "Array" or (n.startswith("Packed") and n.endswith("Array")):
            return "A({n = 0})", True
        if n == "Dictionary":
            return "D(0, {})", True
        if self.is_enum_type(n):
            return "0", False  # Godot defaults an enum-typed variable to 0
        return None, False

    def is_enum_type(self, n: str) -> bool:
        """Whether a type name denotes an enum: own/inherited script enum, native or global enum, or Class.Enum."""
        if "." in n:
            owner, en = n.rsplit(".", 1)
            sc = self.prog.script_of(owner)
            if sc is not None:
                m = self.prog.find_member(sc, en)
                return m is not None and m.kind == "enum"
            if self.api.is_class(owner):
                return self.api.find_enum(owner, en) is not None
            return False
        m = self.prog.find_member(self.cls, n)
        if m is not None:
            return m.kind == "enum"
        if self.cls is not None and self.api.find_enum(self.cls.native_base, n) is not None:
            return True
        return n in self.api.global_enums

    def class_level_order(self, members):
        """The members of a class in the order their class-level values can be computed: as
        written, except that a constant or enum comes before the first constant, enum or
        default that reads it. GDScript lets a constant use one declared further down."""
        declared = {}
        for d in members:
            if isinstance(d, P.ConstDecl):
                declared[d.name] = d
            elif isinstance(d, P.EnumDecl):
                if d.name:
                    declared[d.name] = d
                else:
                    for name, _expr in d.items:
                        declared[name] = d

        def reads(d):
            if isinstance(d, P.ConstDecl):
                exprs = [d.value]
            elif isinstance(d, P.EnumDecl):
                exprs = [expr for _name, expr in d.items]
            elif isinstance(d, P.VarDecl) and not d.static and not d.onready:
                exprs = [d.value]
            else:
                return []
            found = []
            for expr in exprs:
                names_read(expr, found)
            return [declared[n] for n in found if n in declared]

        order, state = [], {}

        def place(d):
            if state.get(id(d)):
                return  # placed, or being placed further up (a cycle: left as written)
            state[id(d)] = 1
            for needed in reads(d):
                if needed is not d:
                    place(needed)
            order.append(d)

        for d in members:
            place(d)
        return order

    def is_const_pure(self, n) -> bool:
        """Expression usable as an immutable class-level default (no self, no mutable containers)."""
        if isinstance(n, (P.Num, P.Str, P.Bool, P.Null)):
            return True
        if isinstance(n, P.Unary) and n.op in ("-", "not", "~"):
            return self.is_const_pure(n.operand)
        if isinstance(n, P.Binary) and n.op in ("+", "-", "*", "/", "%", "<<", ">>", "|", "&", "^", "**"):
            return self.is_const_pure(n.left) and self.is_const_pure(n.right)
        if isinstance(n, P.Call) and isinstance(n.func, P.Name) and n.func.id in (
                "Vector2", "Vector2i", "Color", "Rect2", "Rect2i", "Color8", "deg_to_rad", "rad_to_deg", "sqrt",
                "int", "float", "pow", "Vector3", "Vector3i", "Vector4", "Vector4i", "Basis", "Transform3D",
                "Quaternion", "AABB", "Plane", "Projection"):
            return all(self.is_const_pure(a) for a in n.args)
        if isinstance(n, P.Attr) and isinstance(n.obj, P.Name) and n.obj.id in STATIC_TABLE:
            return True
        if isinstance(n, P.Attr) and isinstance(n.obj, P.Name):
            # NativeClass.CONSTANT / ScriptClass.CONST enum values
            if self.api.is_class(n.obj.id) and self.api.find_const(n.obj.id, n.name) is not None:
                return True
        if isinstance(n, P.Name):
            if n.id in ("PI", "TAU", "INF", "NAN") or n.id in self.api.global_consts:
                return True
            m = self.prog.find_member(self.cls, n.id)
            if m is not None and m.kind in ("const", "enumval"):
                return m.kind == "enumval" or self.is_const_pure(m.decl.value)
            if m is None and self.api.find_const(self.cls.native_base, n.id) is not None:
                return True
        return False

    def coerce(self, ex: Ex, hard_type, el=None) -> str:
        """Value conversion on assignment to a statically typed target. `el`: the elements' type
        of a target that is an array."""
        if el == BYTE and ex.el != BYTE:
            return f"bytes({ex.c})"
        if hard_type == "int" and ex.t != "int":
            if isinstance(ex.lit, (int, float)) and not isinstance(ex.lit, bool):
                return str(int(ex.lit))
            return f"toint({ex.c})"
        return ex.c

    # ---------------------------------------------------------------------- functions
    def emit_func(self, f: P.FuncDecl, target: Optional[str] = None, raw: Optional[set] = None):
        """A method as `function C.name(self, ...)` (a static one without `self`), or a function
        assigned to `target`. `raw`: variables whose accessors this function is, which it reads
        and writes directly (by default those that name it with `set =` / `get =`)."""
        self.push_scope()
        self.tmp = 0
        params = [] if f.static else ["self"]
        for p in f.params:
            pt = self.prog.decl_type(p.type, self.cls)
            loc = self.declare(p.name, pt, p, hard=pt is not None)
            loc.el = self.prog.elements_of(p.type, self.cls)
            params.append(loc.lua)
        if target is not None:
            self.line(f"{target} = function({', '.join(params)})")
        elif is_ident(f.name):
            self.line(f"function C.{f.name}({', '.join(params)})")
        else:
            self.line(f"C[{lua_str(f.name)}] = function({', '.join(params)})")
        saved_raw = self.raw_members
        self.raw_members = raw if raw is not None else self.accessor_vars(f.name)
        self.ind += 1
        self.func_stack.append(f)
        self.emit_param_prologue(f.params)
        if f.is_coroutine:
            self.line("return co(function()")
            self.ind += 1
        self.block(f.body, new_scope=False)
        if f.is_coroutine:
            self.ind -= 1
            self.line("end, self)" if not getattr(self.func_stack[0], "static", True) else "end)")
        self.func_stack.pop()
        self.ind -= 1
        self.line("end")
        self.raw_members = saved_raw
        self.pop_scope()

    def accessor_vars(self, fname) -> set:
        """Variables of the class (and its bases) whose `set = ` / `get = ` names `fname`."""
        out = set()
        c = self.cls
        while c is not None:
            for m in c.members.values():
                if m.kind == "var":
                    for acc in (m.decl.setter, m.decl.getter):
                        if acc is not None and acc.func == fname:
                            out.add(m.name)
            c = c.parent
        return out

    def emit_param_prologue(self, params):
        prog = self.prog
        for p in params:
            loc = self.lookup_local(p.name)
            if p.default is not None:
                ex = self.e(p.default)
                if loc.type is None and p.infer:
                    loc.type, loc.hard = ex.t, ex.t is not None
                self.line(f"if {loc.lua} == nil then {loc.lua} = {self.coerce(ex, loc.type if loc.hard else None)} end")
            if loc.hard and loc.type == "int":
                self.line(f"{loc.lua} = toint({loc.lua})")
            if loc.el == BYTE:
                self.line(f"{loc.lua} = bytes({loc.lua})")
        _ = prog

    # ---------------------------------------------------------------------- statements
    def block(self, stmts, new_scope=True):
        if new_scope:
            self.push_scope()
        n = len(stmts)
        for i, s in enumerate(stmts):
            self.stmt(s, last=(i == n - 1))
        if new_scope:
            self.pop_scope()

    def stmt(self, s, last=True):
        L = self.line
        prog = self.prog
        if isinstance(s, P.ExprStmt):
            e = s.expr
            if isinstance(e, P.Str):
                return  # docstring
            if isinstance(e, (P.Num, P.Bool, P.Null, P.Name, P.SelfExpr)):
                return
            ex = self.e(e)
            if self.is_call_code(e, ex):
                c = ex.c
                if c.startswith("("):
                    c = ";" + c
                L(c)
            else:
                L(f"local _ = {ex.c}")
        elif isinstance(s, P.VarStmt):
            hard_t = prog.decl_type(s.type, self.cls)
            if s.value is not None:
                ex = self.e(s.value)
                if hard_t is None and s.infer:
                    hard_t = ex.t
                code = self.coerce(ex, hard_t, prog.elements_of(s.type, self.cls))
                loc = self.declare(s.name, hard_t, s, hard=hard_t is not None)
                if s.type is not None:
                    loc.el = prog.elements_of(s.type, self.cls)
                elif s.infer and not isinstance(s.value, P.ArrayLit):
                    loc.el = ex.el  # (`:=` of an array literal is an array of anything)
                if not loc.hard:
                    prog.note(s, ex.noted())
                L(f"local {loc.lua} = {code}")
            else:
                loc = self.declare(s.name, hard_t, s, hard=hard_t is not None)
                loc.el = prog.elements_of(s.type, self.cls)
                dflt = None
                if s.type is not None:
                    dflt, _m = self.type_default(s.type)
                else:
                    prog.note(s, "nil")
                L(f"local {loc.lua}" + (f" = {dflt}" if dflt else ""))
        elif isinstance(s, P.Assign):
            self.assign(s)
        elif isinstance(s, P.If):
            first = True
            for cond, body in s.branches:
                c = self.cond(cond)
                L(("if " if first else "elseif ") + c + " then")
                first = False
                self.ind += 1
                self.block(body)
                self.ind -= 1
            if s.orelse is not None:
                L("else")
                self.ind += 1
                self.block(s.orelse)
                self.ind -= 1
            L("end")
        elif isinstance(s, P.While):
            outside = self.enter_loop()
            L(f"while {self.cond(s.cond)} do")
            self.ind += 1
            self.offer_pause(s.body)
            self.block(s.body)
            self.ind -= 1
            L("end")
            self.loops = outside
        elif isinstance(s, P.For):
            self.for_stmt(s)
        elif isinstance(s, P.Match):
            self.match_stmt(s)
        elif isinstance(s, P.Return):
            f = self.func_stack[-1] if self.func_stack else None
            code = "return"
            if s.value is not None:
                ex = self.e(s.value)
                rett = el = None
                if isinstance(f, P.FuncDecl):
                    m = self.cls.members.get(f.name)
                    if m is not None and m.decl is f:
                        rett, el = m.ret, m.el
                        if m.ret is None and f.rettype is None and not f.is_coroutine:
                            self.note_return(f, ex.noted())
                code = "return " + self.coerce(ex, rett, el)
            else:
                if isinstance(f, P.FuncDecl) and f.rettype is None and not f.is_coroutine:
                    self.note_return(f, "nil")
            L(code if last else f"do {code} end")
        elif isinstance(s, P.Break):
            L("break" if last else "do break end")
        elif isinstance(s, P.Continue):
            L("continue" if last else "do continue end")
        elif isinstance(s, (P.Pass, P.Assert)):
            pass
        else:
            raise SystemExit(f"{self.where(s)}: unsupported statement {type(s).__name__}")

    def note_return(self, f, t):
        prog = self.prog
        prog.note(f, t)
        # propagate to overridden definitions in ancestors so that base-typed calls stay sound
        c = self.cls.parent
        while c is not None:
            m = c.members.get(f.name)
            if m is not None and m.kind == "func":
                prog.note(m.decl, t)
            c = c.parent

    def is_call_code(self, node, ex: Ex) -> bool:
        if isinstance(node, (P.Call, P.Await)):
            return ex.p == P_PREFIX and ex.c.endswith(")")
        return False

    def cond(self, node) -> str:
        return self.truthy(self.e(node), P_OR)

    def truthy(self, ex: Ex, minp=P_OR) -> str:
        t = ex.t
        if t == "bool":
            return wrap(ex, minp)
        # Inferred scalars can still be null, including before first assignment.
        # T handles nil and only evaluates side-effecting expressions once.
        return f"T({ex.c})"

    def for_stmt(self, s: P.For):
        L = self.line
        it = s.iter
        self.push_scope()
        var_t = self.prog.decl_type(s.var_type, self.cls)
        header = None
        array = None  # the variable that holds the array it goes through
        if isinstance(it, P.Call) and isinstance(it.func, P.Name) and it.func.id == "range" and \
                self.lookup_local("range") is None and 1 <= len(it.args) <= 3:
            args = [self.e(a) for a in it.args]
            outside = self.enter_loop()
            loc = self.declare(s.var, "int", s, hard=True)
            if len(args) == 1:
                header = f"for {loc.lua} = 0, {self.minus1(args[0])} do"
            elif len(args) == 2:
                header = f"for {loc.lua} = {args[0].c}, {self.minus1(args[1])} do"
            else:
                step = args[2]
                if isinstance(step.lit, (int, float)) and step.lit != 0:
                    if step.lit > 0:
                        header = f"for {loc.lua} = {args[0].c}, {self.minus1(args[1])}, {step.c} do"
                    else:
                        header = f"for {loc.lua} = {args[0].c}, {wrap(args[1], P_ADD)} + 1, {step.c} do"
                else:
                    header = f"for _, {loc.lua} in GD.range({args[0].c}, {args[1].c}, {step.c}) do"
        else:
            ex = self.e(it)
            outside = self.enter_loop()
            if ex.t in ("int", "float", "num"):
                loc = self.declare(s.var, "int", s, hard=True)
                header = f"for {loc.lua} = 0, {self.minus1(ex)} do"
            else:
                if var_t is None and ex.t == "Array" and ex.el is not None:
                    var_t = value_type(ex.el)  # the elements of a typed array are the loop variable's type
                loc = self.declare(s.var, var_t, s, hard=var_t is not None)
                if ex.t == "Array":
                    # by its places, several times as fast as an iterator; it may grow or shrink on the way
                    array, place = self.new_tmp(), self.new_tmp()
                    L("do")
                    self.ind += 1
                    L(f"local {array} = {ex.c}")
                    header = f"for {place} = 0, math.huge do"
                elif ex.t == "Dictionary":
                    header = f"for _, {loc.lua} in {ex.c} do"
                else:
                    header = f"for _, {loc.lua} in iter({ex.c}) do"
        L(header)
        self.ind += 1
        if array is not None:
            L(f"if {place} >= {array}.n then break end")
            L(f"local {loc.lua} = {array}[{place}]")
        self.offer_pause(s.body)
        self.block(s.body)
        self.ind -= 1
        L("end")
        if array is not None:
            self.ind -= 1
            L("end")
        self.loops = outside
        self.pop_scope()

    def offer_pause(self, body):
        """At the top of a loop: long work may pause here (src/engine/core/Slice.luau). Not in a
        loop that only computes, whose turns are too short to be worth a look at the clock."""
        if is_work(body, self.prog.takes_long):
            self.line("if slice.on then slice.check() end")

    def minus1(self, ex: Ex) -> str:
        if isinstance(ex.lit, int) and not isinstance(ex.lit, bool):
            return str(ex.lit - 1)
        return f"{wrap(ex, P_ADD)} - 1"

    def match_stmt(self, s: P.Match):
        L = self.line
        ex = self.e(s.expr)
        L("do")
        self.ind += 1
        subject = self.new_tmp()
        L(f"local {subject} = {ex.c}")
        first = True
        has_default = False
        for br in s.branches:
            conds = []
            binds = []
            always = False
            for pat in br.patterns:
                if isinstance(pat, P.PatWildcard):
                    always = True
                elif isinstance(pat, P.PatBind):
                    always = True
                    binds.append(pat.name)
                elif isinstance(pat, P.PatExpr):
                    pex = self.e(pat.expr)
                    conds.append(f"{subject} == {wrap(pex, P_CMP + 1)}")
                else:
                    raise SystemExit(f"{self.where(pat)}: unsupported match pattern {type(pat).__name__}")
            self.push_scope()
            guard = None
            for b in binds:
                self.declare(b, None, None)
            if always and br.guard is None:
                if first:
                    L("do")
                else:
                    L("else")
                has_default = True
            else:
                c = " or ".join(conds) if not always else "true"
                if br.guard is not None:
                    if binds:
                        raise SystemExit(f"{self.where(br)}: match guard with bindings is not supported")
                    guard = self.cond(br.guard)
                    c = f"({c}) and {guard}" if c != "true" else guard
                L(("if " if first else "elseif ") + c + " then")
            self.ind += 1
            for b in binds:
                L(f"local {self.lookup_local(b).lua} = {subject}")
            self.block(br.body, new_scope=False)
            self.ind -= 1
            self.pop_scope()
            first = False
            if has_default:
                break
        if not first:
            L("end")
        self.ind -= 1
        L("end")

    # ---------------------------------------------------------------------- assignment
    def assign(self, s: P.Assign):
        prog = self.prog
        tmp_start = self.tmp
        mark = len(self.out)
        lv = self.resolve_lv(s.target, plain=(s.op == "="))
        if s.op == "=":
            value = self.e(s.value)
            if isinstance(s.target, P.Name) and (loc := self.lookup_local(s.target.id)) is not None:
                loc.assigned = self.packed_kind(s.value, 0)
        else:
            cur = self.lv_read(lv)
            rhs = self.e(s.value)
            op = s.op[:-1]
            # fast path: plain Luau compound assignment on raw storage with numeric / vector operands
            if lv["kind"] in ("local", "raw") and op in ("+", "-", "*") and \
                    cur.t in ("int", "float", "num", "Vector2") and rhs.t in ("int", "float", "num", "Vector2") and \
                    not (lv.get("hard") == "int" and (cur.t != "int" or rhs.t != "int")):
                self.note_lv(lv, self.binop_type(op, cur, rhs))
                self.wrote_lv(lv)
                self.line(f"{lv['code']} {op}= {rhs.c}")
                return
            if lv["kind"] in ("local", "raw") and op == "+" and cur.t == "String":
                self.note_lv(lv, "String")
                self.wrote_lv(lv)
                self.line(f"{lv['code']} ..= {wrap(rhs, P_CONCAT)}")
                return
            value = self.binop(op, cur, rhs, s)
        self.lv_write(lv, value, s)
        if self.tmp != tmp_start:
            # temporaries were introduced: keep them scoped
            body = self.out[mark:]
            del self.out[mark:]
            self.line("do")
            self.out.extend("\t" + ln for ln in body)
            self.line("end")

    def resolve_lv(self, node, plain=False) -> dict:
        """Resolve an assignment target into a descriptor that can be read and written repeatedly.
        `plain`: target of a simple `=` (sub-expressions are evaluated once, no temporaries needed)."""
        if isinstance(node, P.Name):
            name = node.id
            loc = self.lookup_local(name)
            if loc is not None:
                return {"kind": "local", "code": loc.lua, "loc": loc, "type": self.local_type(loc),
                        "hard": loc.type if loc.hard else None, "el": loc.el}
            return self.self_member_lv(name, node)
        if isinstance(node, P.Attr):
            if isinstance(node.obj, P.SelfExpr):
                return self.self_member_lv(node.name, node)
            if self.ns_probe(node.obj) or self.is_class_path(node.obj):
                ns = self.e(node.obj)
                if ns.ns is not None and ns.ns[0] == "class":
                    m = self.prog.find_member(ns.ns[1], node.name)
                    if m is not None and m.kind == "var" and m.decl.static:
                        return {"kind": "raw", "code": field(self.class_ref(m.owner), node.name), "member": m,
                                "type": self.prog.member_type(m), "hard": m.type}
            objex, objlv = self.resolve_obj(node.obj, plain)
            return {"kind": "attr", "obj": objex, "objlv": objlv, "name": node.name, "node": node}
        if isinstance(node, P.Index):
            objex, objlv = self.resolve_obj(node.obj, plain)
            if self.is_member_index(objex, node.index):
                return {"kind": "attr", "obj": objex, "objlv": objlv, "name": node.index.value, "node": node}
            ix = self.e(node.index)
            if not plain and not self.is_simple(node.index):
                ix = self.stable(ix)
            return {"kind": "index", "obj": objex, "objlv": objlv, "index": ix, "node": node}
        raise SystemExit(f"{self.where(node)}: cannot assign to {type(node).__name__}")

    def resolve_obj(self, o, plain):
        """Receiver of an attribute / index assignment: (expression, lvalue descriptor or None)."""
        prog, cls = self.prog, self.cls
        if isinstance(o, P.SelfExpr):
            return Ex("self", cls.tname), None
        if isinstance(o, P.Name):
            if self.lookup_local(o.id) is None:
                m = prog.find_member(cls, o.id)
                if (m is None or m.kind != "var") and \
                        (m is not None or self.api.find_prop(cls.native_base, o.id) is None):
                    return self.e(o), None  # constant / global / namespace: never written back
            lv = self.resolve_lv(o)
            return self.lv_read(lv), lv
        if isinstance(o, (P.Attr, P.Index)):
            if isinstance(o, P.Attr) and not isinstance(o.obj, P.SelfExpr):
                # namespace members (Class.CONST, Enum.X) are plain expressions
                if self.ns_probe(o.obj):
                    return self.e(o), None
            lv = self.resolve_lv(o)
            return self.lv_read(lv), lv
        ex = self.e(o)
        if plain:
            return ex, None
        return self.stable(ex), None

    def is_class_path(self, o) -> bool:
        """`Outer.Inner` (a class named through another)."""
        return isinstance(o, P.Attr) and isinstance(o.obj, P.Name) and self.ns_probe(o.obj) and \
            self.prog.lookup_class(o.obj.id + "." + o.name, self.cls) is not None

    def ns_probe(self, o) -> bool:
        """True when `o` is a bare name denoting a namespace (class, builtin type, singleton, enum)."""
        if not isinstance(o, P.Name) or self.lookup_local(o.id) is not None:
            return False
        m = self.prog.find_member(self.cls, o.id)
        if m is not None:
            return m.kind == "enum"
        name = o.id
        if name in self.prog.autoloads:
            return False
        inner = self.prog.lookup_class(name, self.cls)
        if inner is not None and inner.outer is not None:
            return True
        return name in self.prog.class_names or name in BUILTIN_TYPES or self.api.is_class(name)

    def is_global_name(self, node) -> bool:
        if not isinstance(node, P.Name):
            return False
        if self.lookup_local(node.id) is not None:
            return False
        if self.prog.find_member(self.cls, node.id) is not None:
            return False
        return node.id in self.prog.autoloads

    def is_simple(self, node) -> bool:
        if isinstance(node, (P.Num, P.Str, P.Bool, P.Null, P.SelfExpr)):
            return True
        if isinstance(node, P.Name):
            return True
        if isinstance(node, P.Attr):
            return self.is_simple(node.obj)
        if isinstance(node, P.Unary) and node.op == "-":
            return self.is_simple(node.operand)
        if isinstance(node, P.Binary) and node.op in ("+", "-", "*"):
            return self.is_simple(node.left) and self.is_simple(node.right)
        return False

    def stable(self, ex: Ex) -> Ex:
        """Bind an expression with possible side effects to a temporary."""
        t = self.new_tmp()
        self.line(f"local {t} = {ex.c}")
        return Ex(t, ex.t)

    def self_member_lv(self, name, node) -> dict:
        prog, cls = self.prog, self.cls
        m = prog.find_member(cls, name)
        if m is not None:
            if m.kind == "var":
                if m.decl.static:
                    return {"kind": "raw", "code": field(self.class_ref(m.owner), name), "member": m,
                            "type": prog.member_type(m), "hard": m.type}
                if (m.decl.setter is not None or m.decl.getter is not None) and name not in self.raw_members:
                    return {"kind": "sprop", "code": field("self", name), "obj": Ex("self", cls.tname), "name": name,
                            "member": m, "type": prog.member_type(m), "hard": m.type}
                return {"kind": "raw", "code": field("self", name), "member": m, "type": prog.member_type(m),
                        "hard": m.type}
            if m.kind == "const":
                self.rep("assign_to_const", name, node)
                return {"kind": "raw", "code": field("C", name), "member": None, "type": None, "hard": None}
            raise SystemExit(f"{self.where(node)}: cannot assign to {m.kind} {name}")
        p = self.api.find_prop(cls.native_base, name)
        if p is not None:
            self.rep("native_prop_write", f"{cls.native_base}.{name}", node)
            return {"kind": "nprop", "obj": Ex("self", cls.tname), "name": name, "type": p[0], "hard": p[0]}
        self.rep("unresolved_assign", name, node)
        return {"kind": "raw", "code": field("self", name), "member": None, "type": None, "hard": None}

    def lv_read(self, lv) -> Ex:
        k = lv["kind"]
        el = lv.get("el") or (lv["member"].el if lv.get("member") is not None else None)
        if k in ("local", "raw"):
            return Ex(lv["code"], lv["type"], el=el)
        if k == "sprop":
            if lv["member"].decl.getter is not None:
                return Ex(f"getp({lv['obj'].c}, {lua_str(lv['name'])})", lv["type"], el=el)
            return Ex(lv["code"], lv["type"], el=el)
        if k == "nprop":
            return self.attr_read(lv["obj"], lv["name"], None, self_access=True)
        if k == "attr":
            return self.attr_read(lv["obj"], lv["name"], lv["node"])
        if k == "index":
            return self.index_read(lv["obj"], lv["index"])
        raise AssertionError(k)

    def note_lv(self, lv, t):
        prog = self.prog
        k = lv["kind"]
        if k == "local":
            loc = lv["loc"]
            if not loc.hard and loc.decl is not None:
                prog.note(loc.decl, t)
        elif k in ("raw", "sprop"):
            m = lv.get("member")
            if m is not None and m.type is None:
                prog.note(m.decl, t)

    def wrote_lv(self, lv):
        if lv["kind"] == "local":
            self.wrote(lv["loc"])

    def lv_write(self, lv, value: Ex, node):
        prog = self.prog
        k = lv["kind"]
        L = self.line
        el = lv.get("el") or (lv["member"].el if lv.get("member") is not None else None)
        if k in ("local", "raw"):
            self.note_lv(lv, value.noted())
            self.wrote_lv(lv)
            L(f"{lv['code']} = {self.coerce(value, lv.get('hard'), el)}")
            return
        if k == "sprop":
            self.note_lv(lv, value.noted())
            v = self.coerce(value, lv.get("hard"), el)
            if lv["member"].decl.setter is not None:
                L(f"setp({lv['obj'].c}, {lua_str(lv['name'])}, {v})")
            else:
                L(f"{lv['code']} = {v}")
            return
        if k == "nprop":
            name = lv["name"]
            v = self.coerce(value, lv.get("hard"))
            if name in prog.setp_names:
                L(f"setp(self, {lua_str(name)}, {v})")
            else:
                L(f"{field('self', name)} = {v}")
            return
        if k == "attr":
            obj: Ex = lv["obj"]
            name = lv["name"]
            ot = obj.t
            comp = None
            if ot in VALUE_COMPONENTS:
                if name in VALUE_COMPONENTS[ot]:
                    comp = ot
                else:
                    self.rep("bad_component_write", f"{ot}.{name}", node)
                    comp = ot
            elif ot is None and name in UNKNOWN_COMPONENTS:
                comp = "?"
            if comp is not None:
                if comp == "Vector2" and name == "x":
                    new = Ex(f"vector.create({value.c}, {pre(obj)}.y, 0)", "Vector2")
                elif comp == "Vector2" and name == "y":
                    new = Ex(f"vector.create({pre(obj)}.x, {value.c}, 0)", "Vector2")
                elif comp == "Vector3" and name in ("x", "y", "z"):
                    parts = [value.c if c == name else f"{pre(obj)}.{c}" for c in ("x", "y", "z")]
                    new = Ex(f"vector.create({', '.join(parts)})", "Vector3")
                else:
                    new = Ex(f"setf({obj.c}, {lua_str(name)}, {value.c})", ot)
                objlv = lv["objlv"]
                if objlv is not None:
                    self.lv_write(objlv, new, node)
                else:
                    if comp == "?":
                        L(new.c)
                    else:
                        self.rep("component_write_lost", f"{ot}.{name}", node)
                        L(f"local _ = {new.c}")
                return
            # ordinary property write
            if ot in ("Dictionary",):
                L(f"{field(pre(obj), name)} = {value.c}")
                return
            sc = prog.script_of(ot)
            hard = None
            if sc is not None:
                m = prog.find_member(sc, name)
                if m is not None and m.kind == "var":
                    if m.type is None:
                        prog.note(m.decl, value.noted())
                    if m.decl.static:
                        L(f"{field(self.class_ref(m.owner), name)} = {self.coerce(value, m.type, m.el)}")
                    elif m.decl.setter is not None:
                        L(f"setp({obj.c}, {lua_str(name)}, {self.coerce(value, m.type, m.el)})")
                    else:
                        L(f"{field(pre(obj), name)} = {self.coerce(value, m.type, m.el)}")
                    return
            native = prog.native_of(ot)
            if native is not None:
                p = self.api.find_prop(native, name)
                if p is not None:
                    hard = p[0]
                    self.rep("native_prop_write", f"{native}.{name}", node)
            if hard is None and (native is None or self.api.find_prop(native, name) is None):
                prog.note_by_name(name, value.noted())
                if name not in prog.vars_by_name and name not in prog.native_prop_names:
                    self.rep("dyn_prop_write", name, node)
            v = self.coerce(value, hard)
            if name in prog.setp_names:
                L(f"setp({obj.c}, {lua_str(name)}, {v})")
            else:
                L(f"{field(pre(obj), name)} = {v}")
            return
        if k == "index":
            obj = lv["obj"]
            ix: Ex = lv["index"]
            if obj.t in ("Vector2", "String", "Vector3", "Vector4", "Basis", "Quaternion", "Projection"):
                new = Ex(f"seti({obj.c}, {ix.c}, {value.c})", obj.t)
                if lv["objlv"] is not None:
                    self.lv_write(lv["objlv"], new, node)
                else:
                    L(f"local _ = {new.c}")
                return
            if (self.prog.is_object_type(obj.t) or obj.t in (None, "Variant")) and ix.t not in NUM and \
                    not self.is_plain_key(ix, self.prog.setp_names):
                L(f"seti({obj.c}, {ix.c}, {value.c})")
                return
            if self.in_buffer(obj, ix):
                L(f"buffer.writeu8({pre(obj)}._b, {ix.c}, {value.c})")
                return
            L(f"{pre(obj)}[{ix.c}] = {value.c}")
            return
        raise AssertionError(k)

    # ---------------------------------------------------------------------- expressions
    def e(self, n) -> Ex:
        m = getattr(self, "e_" + type(n).__name__, None)
        if m is None:
            raise SystemExit(f"{self.where(n)}: unsupported expression {type(n).__name__}")
        return m(n)

    def e_Num(self, n: P.Num) -> Ex:
        text = n.text
        neg = text.startswith("-")
        body = text[1:] if neg else text
        if n.is_float:
            if body.startswith("."):
                body = "0" + body
            if body.endswith("."):
                body += "0"
            body = body.replace(".e", ".0e").replace(".E", ".0E")
            val = float(body)
            return Ex(("-" if neg else "") + body, "float", P_UNARY if neg else P_ATOM, lit=-val if neg else val)
        val = int(body, 0)
        if val >= 2 ** 53:
            body = repr(float(val))
        return Ex(("-" if neg else "") + body, "int", P_UNARY if neg else P_ATOM, lit=-val if neg else val)

    def e_Str(self, n: P.Str) -> Ex:
        return Ex(lua_str(n.value), "String", P_ATOM, lit=n.value)

    def e_Bool(self, n: P.Bool) -> Ex:
        return Ex("true" if n.value else "false", "bool", P_ATOM, lit=n.value)

    def e_Null(self, n) -> Ex:
        return Ex("nil", "nil", P_ATOM)

    def e_SelfExpr(self, n) -> Ex:
        return Ex("self", self.cls.tname)

    def e_SuperExpr(self, n) -> Ex:
        raise SystemExit(f"{self.where(n)}: bare 'super' is not supported")

    def e_NodePath(self, n: P.NodePath) -> Ex:
        self.rep("native_method", "Node.get_node")
        return Ex(f"self:get_node({lua_str(n.path)})", "Node")

    def e_Name(self, n: P.Name) -> Ex:
        name = n.id
        loc = self.lookup_local(name)
        if loc is not None:
            return Ex(loc.lua, self.local_type(loc), el=loc.el)
        r = self.self_member_read(name, n)
        if r is not None:
            return r
        r = self.enclosing_read(name, n)
        if r is not None:
            return r
        return self.global_name(name, n)

    def self_member_read(self, name, node, explicit_self=False) -> Optional[Ex]:
        r = self.self_member_read_plain(name, node, explicit_self)
        if r is not None and r.el is None and r.t in ("Array", None):
            m = self.prog.find_member(self.cls, name)
            if m is not None and m.kind in ("var", "const"):
                r.el = m.el
        return r

    def self_member_read_plain(self, name, node, explicit_self=False) -> Optional[Ex]:
        prog, cls, api = self.prog, self.cls, self.api
        m = prog.find_member(cls, name)
        if m is not None:
            if m.kind == "var":
                if m.decl.static:
                    return Ex(field(self.class_ref(m.owner), name), prog.member_type(m))
                if self.in_class_level:
                    self.rep("member_in_class_level", name, node)
                if m.decl.getter is not None and name not in self.raw_members:
                    return Ex(f"getp(self, {lua_str(name)})", prog.member_type(m))
                return Ex(field("self", name), prog.member_type(m))
            if m.kind == "func" and m.decl.static:
                return self.static_callable("C", m)
            if m.kind == "const":
                return self.const_read("C", m)
            if m.kind == "enum":
                return Ex(field("C", name), "Dictionary", ns=("enum", m.extra))
            if m.kind == "enumval":
                if m.extra is not None:
                    return Ex(str(m.extra), "int", P_ATOM if m.extra >= 0 else P_UNARY, lit=m.extra)
                return Ex(field("C", name), "int")
            if m.kind == "signal":
                return Ex(f"sig(self, {lua_str(name)})", "Signal")
            if m.kind == "func":
                return Ex(f"callable(self, {lua_str(name)})", "Callable")
        native = cls.native_base
        p = api.find_prop(native, name)
        if p is not None:
            return self.attr_read(Ex("self", cls.tname), name, node, self_access=True)
        if api.find_signal(native, name):
            self.rep("native_signal", f"{native}.{name}", node)
            return Ex(f"sig(self, {lua_str(name)})", "Signal")
        v = api.find_const(native, name)
        if v is not None:
            return Ex(f"{v}", "int", P_ATOM if v >= 0 else P_UNARY, lit=v)
        en = api.find_enum(native, name)
        if en is not None:
            return Ex(field("G." + native, name), "Dictionary", ns=("enum", en))
        if api.find_method(native, name) is not None:
            self.rep("native_method", f"{native}.{name}", node)
            return Ex(f"callable(self, {lua_str(name)})", "Callable")
        if explicit_self:
            self.rep("unresolved_self_member", name, node)
            return Ex(field("self", name), None)
        return None

    def static_callable(self, ref: str, m: Member) -> Ex:
        """A static function as a value. It is looked up when it is called, since its class may
        still be loading, and takes the parameters it declares (`get_argument_count`)."""
        args = ", ".join(f"a{i + 1}" for i in range(len(m.decl.params)))
        return Ex(f"function({args}) return {field(ref, m.name)}({args}) end", "Callable", P_ATOM)

    def enclosing_read(self, name, node) -> Optional[Ex]:
        """A name an inner class sees in the classes around it: their constants, enums and inner
        classes (not their static functions and variables, as in Godot)."""
        prog = self.prog
        c = self.cls.outer
        while c is not None:
            m = prog.find_member(c, name)
            if m is not None:
                ref = self.class_ref(m.owner)
                if m.kind == "const":
                    return self.const_read(ref, m)
                if m.kind == "enum":
                    return Ex(field(ref, name), "Dictionary", ns=("enum", m.extra))
                if m.kind == "enumval":
                    if m.extra is not None:
                        return Ex(str(m.extra), "int", P_ATOM if m.extra >= 0 else P_UNARY, lit=m.extra)
                    return Ex(field(ref, name), "int")
            c = c.outer
        sc = prog.lookup_class(name, self.cls)
        if sc is not None and sc.outer is not None:
            return Ex(self.class_ref(sc), None, ns=("class", sc))
        return None

    def const_read(self, ref: str, m: Member) -> Ex:
        """Reading the constant `m` from the class the Luau expression `ref` gives: its literal
        when it is a number or a boolean, a class reference when it holds a script class."""
        lit = self.const_literal(m)
        if lit is not None:
            return lit
        held = self.prog.const_class(m)
        if held is not None:
            return Ex(field(ref, m.name), None, ns=("class", held))
        return Ex(field(ref, m.name), self.prog.member_type(m), el=m.el)

    def const_literal(self, m: Member) -> Optional[Ex]:
        v = m.decl.value
        if isinstance(v, P.Num):
            return self.e_Num(v)
        if isinstance(v, P.Bool):
            return self.e_Bool(v)
        return None

    def global_name(self, name, node) -> Ex:
        prog, api = self.prog, self.api
        if name in prog.autoloads:
            path = prog.autoloads[name]
            sc = prog.by_path.get(path) if path else None
            self.rep("autoload_use", name)
            return Ex(field("G", name), sc.tname if sc else None)
        if name in prog.class_names:
            return Ex(field("G", name), None, ns=("class", prog.class_names[name]))
        if name in BUILTIN_TYPES:
            return Ex(field("G", name), None, ns=("builtin", name))
        if name in api.singletons:
            self.rep("singleton", name, node)
            return Ex(field("G", name), None, ns=("singleton", name))
        if api.is_class(name):
            self.rep("native_class_ref", name, node)
            return Ex(field("G", name), None, ns=("native", name))
        if name in api.global_consts:
            v = api.global_consts[name]
            return Ex(f"{v}", "int", P_ATOM if v >= 0 else P_UNARY, lit=v)
        if name == "PI":
            return Ex("math.pi", "float")
        if name == "TAU":
            return Ex("6.283185307179586", "float", P_ATOM, lit=6.283185307179586)
        if name == "INF":
            return Ex("math.huge", "float")
        if name == "NAN":
            return Ex("(0 / 0)", "float")
        if name in api.utility or name in GDSCRIPT_FUNCS:
            self.rep("global_func_ref", name, node)
            return Ex(field("G", name), "Callable")
        if name in api.global_enums:
            return Ex(field("G", name), "Dictionary", ns=("enum", api.global_enums[name]))
        self.rep("unresolved_name", name, node)
        if name[:1].isupper():
            return Ex(field("G", name), None, ns=("unknown", name))
        return Ex(field("self", name), None)

    # ---- attribute access
    def e_Attr(self, n: P.Attr) -> Ex:
        if isinstance(n.obj, P.SelfExpr):
            r = self.self_member_read(n.name, n, explicit_self=True)
            return r
        if isinstance(n.obj, P.SuperExpr):
            return Ex(field("C.__super", n.name), None)
        obj = self.e(n.obj)
        if obj.ns is not None:
            return self.ns_attr(obj, n.name, n)
        return self.attr_read(obj, n.name, n)

    def ns_attr(self, obj: Ex, name, node) -> Ex:
        prog, api = self.prog, self.api
        kind = obj.ns[0]
        if kind == "enum":
            vals = obj.ns[1]
            if vals is not None and name in vals and vals[name] is not None:
                v = vals[name]
                return Ex(f"{v}", "int", P_ATOM if v >= 0 else P_UNARY, lit=v)
            return Ex(field(obj.c, name), None)
        if kind == "builtin":
            tname = obj.ns[1]
            b = api.builtins.get(tname)
            nt = norm_type(tname)
            if tname in ("Vector2", "Vector2i"):
                if b and name in b.consts:
                    return Ex(field("V2", name), "Vector2")
                return Ex(field("V2", name), None)
            if tname == "Color":
                return Ex(field("Color", name), "Color" if (b and name in b.consts) else None)
            if tname in ("Rect2", "Rect2i"):
                return Ex(field("Rect2", name), None)
            if tname == "Transform2D":
                return Ex(field("Transform2D", name), "Transform2D" if (b and name in b.consts) else None)
            if tname in STATIC_TABLE:
                return Ex(field(STATIC_TABLE[tname], name), nt if (b and name in b.consts) else None)
            if tname in ("String", "StringName"):
                return Ex(field("S", name), None)
            self.rep("builtin_static", f"{tname}.{name}", node)
            _ = nt
            return Ex(field("G." + tname, name), None)
        if kind == "class":
            sc: ScriptClass = obj.ns[1]
            m = prog.find_member(sc, name)
            if m is not None:
                if m.kind == "const":
                    return self.const_read(obj.c, m)
                if m.kind == "enum":
                    return Ex(field(obj.c, name), "Dictionary", ns=("enum", m.extra))
                if m.kind == "enumval" and m.extra is not None:
                    return Ex(str(m.extra), "int", P_ATOM, lit=m.extra)
                if m.kind == "var" and m.decl.static:
                    return Ex(field(self.class_ref(m.owner), name), prog.member_type(m), el=m.el)
                if m.kind == "func" and m.decl.static:
                    return self.static_callable(self.class_ref(m.owner), m)
                self.rep("static_script_member", f"{sc.tname}.{name}", node)
                return Ex(field(obj.c, name), None)
            if name in sc.inners:
                return Ex(field(obj.c, name), None, ns=("class", sc.inners[name]))
            v = api.find_const(sc.native_base, name)
            if v is not None:
                return Ex(f"{v}", "int", P_ATOM if v >= 0 else P_UNARY, lit=v)
            if name == "new":
                return Ex(f"{obj.c}.new", None)
            self.rep("static_script_member", f"{sc.tname}.{name}", node)
            return Ex(field(obj.c, name), None)
        if kind == "native":
            cname = obj.ns[1]
            v = api.find_const(cname, name)
            if v is not None:
                return Ex(f"{v}", "int", P_ATOM if v >= 0 else P_UNARY, lit=v)
            en = api.find_enum(cname, name)
            if en is not None:
                return Ex(field(obj.c, name), "Dictionary", ns=("enum", en))
            self.rep("native_static", f"{cname}.{name}", node)
            return Ex(field(obj.c, name), None)
        if kind == "singleton":
            sname = obj.ns[1]
            cname = api.singletons[sname]
            v = api.find_const(cname, name)
            if v is not None:
                return Ex(f"{v}", "int", P_ATOM if v >= 0 else P_UNARY, lit=v)
            p = api.find_prop(cname, name)
            self.rep("singleton_member", f"{sname}.{name}", node)
            if p is not None:
                return Ex(field(obj.c, name), p[0])
            return Ex(field(obj.c, name), None)
        self.rep("unknown_global_member", f"{obj.ns[1]}.{name}", node)
        return Ex(field(obj.c, name), None)

    def attr_read(self, obj: Ex, name, node, self_access=False) -> Ex:
        """`obj.name` for an ordinary (non-namespace) receiver."""
        r = self.attr_read_plain(obj, name, node, self_access)
        if r.el is None and r.t in ("Array", None):
            r.el = self.member_elements(obj.t, name)
        return r

    def member_elements(self, ot, name):
        """The elements' type of the array that the member `name` of the static type `ot` is declared
        as (a script's variable or constant, or a property of an engine class)."""
        sc = self.prog.script_of(ot)
        if sc is not None:
            m = self.prog.find_member(sc, name)
            if m is not None:
                return m.el if m.kind in ("var", "const") else None
        native = self.prog.native_of(ot)
        if native is not None and self.api.find_prop(native, name) is not None:
            return self.api.find_elements(native, name)
        return None

    def attr_read_plain(self, obj: Ex, name, node, self_access=False) -> Ex:
        prog, api = self.prog, self.api
        ot = obj.t
        o = pre(obj)
        if ot in VALUE_COMPONENTS:
            comps = VALUE_COMPONENTS[ot]
            if name in comps:
                if ot == "Color" and name in COLOR_VIRTUAL:
                    return Ex(f"getf({obj.c}, {lua_str(name)})", comps[name])
                return Ex(field(o, name), comps[name])
            self.rep("bad_component_read", f"{ot}.{name}", node)
            return Ex(field(o, name), None)
        if ot == "Dictionary":
            return Ex(field(o, name), None)
        if ot == "String" or ot in NUM or ot == "bool" or ot == "Array":
            self.rep("bad_attr_read", f"{ot}.{name}", node)
            return Ex(field(o, name), None)
        sc = prog.script_of(ot)
        native = prog.native_of(ot)
        if sc is not None:
            m = prog.find_member(sc, name)
            if m is not None:
                if m.kind == "var":
                    if m.decl.static:
                        return Ex(field(self.class_ref(m.owner), name), prog.member_type(m))
                    if m.decl.getter is not None:
                        return Ex(f"getp({obj.c}, {lua_str(name)})", prog.member_type(m))
                    return Ex(field(o, name), prog.member_type(m))
                if m.kind == "func" and m.decl.static:
                    return self.static_callable(self.class_ref(m.owner), m)
                if m.kind == "const":
                    held = prog.const_class(m)
                    if held is not None:
                        return Ex(field(o, name), None, ns=("class", held))
                    return Ex(field(o, name), prog.member_type(m))
                if m.kind == "signal":
                    return Ex(f"sig({obj.c}, {lua_str(name)})", "Signal")
                if m.kind == "func":
                    return Ex(f"callable({obj.c}, {lua_str(name)})", "Callable")
                if m.kind == "enumval" and m.extra is not None:
                    return Ex(str(m.extra), "int", P_ATOM, lit=m.extra)
                return Ex(field(o, name), None)
        if native is not None:
            p = api.find_prop(native, name)
            if p is not None:
                self.rep("native_prop_read", f"{native}.{name}", node)
                if name in prog.getp_names:
                    return Ex(f"getp({obj.c}, {lua_str(name)})", p[0])
                return Ex(field(o, name), p[0])
            if api.find_signal(native, name):
                self.rep("native_signal", f"{native}.{name}", node)
                return Ex(f"sig({obj.c}, {lua_str(name)})", "Signal")
            v = api.find_const(native, name)
            if v is not None:
                return Ex(f"{v}", "int", P_ATOM if v >= 0 else P_UNARY, lit=v)
            if api.find_method(native, name) is not None:
                self.rep("native_method", f"{native}.{name}", node)
                return Ex(f"callable({obj.c}, {lua_str(name)})", "Callable")
        # unknown receiver (or a member the static type does not declare)
        if name in prog.getp_names:
            guess = None if name in prog.dictionary_keys else prog.prop_type_by_name.get(name)
            return Ex(f"getp({obj.c}, {lua_str(name)})", guess)
        is_var = name in prog.vars_by_name or name in prog.native_prop_names
        if not is_var:
            if name in prog.script_signals or name in prog.native_signal_names:
                self.rep("dyn_signal", name, node)
                return Ex(f"sig({obj.c}, {lua_str(name)})", "Signal")
            if name in prog.funcs_by_name or name in prog.native_method_names:
                self.rep("dyn_method_ref", name, node)
                return Ex(f"callable({obj.c}, {lua_str(name)})", "Callable")
            if ot is None or self.prog.is_object_type(ot):
                self.rep("dyn_prop_read", name, node)
        elif name in prog.script_signals or name in prog.native_signal_names:
            # both a property and a signal somewhere: resolve at runtime
            return Ex(f"sig({obj.c}, {lua_str(name)})", None)
        elif name in prog.vars_by_name and name in prog.funcs_by_name:
            # a variable of one script and a method of another: the same
            self.rep("dyn_member_or_method", name, node)
            return Ex(f"GD.member({obj.c}, {lua_str(name)})", None)
        if name in prog.dictionary_keys:
            return Ex(field(o, name), None)  # it may be a dictionary's entry, which can be anything
        t = prog.prop_type_by_name.get(name)
        if t is None and name in prog.vars_by_name and name not in prog.native_prop_names:
            ts = {prog.member_type(m) for m in prog.vars_by_name[name]}
            if len(ts) == 1:
                t = next(iter(ts))
        return Ex(field(o, name), t)

    # ---- indexing
    def e_Index(self, n: P.Index) -> Ex:
        obj = self.e(n.obj)
        if self.is_member_index(obj, n.index):
            return self.attr_read(obj, n.index.value, n)
        ix = self.e(n.index)
        return self.index_read(obj, ix)

    def is_member_index(self, obj: Ex, index) -> bool:
        """`object["name"]`, which is `object.name`."""
        return isinstance(index, P.Str) and index.value.isidentifier() and obj.ns is None and \
            self.prog.is_object_type(obj.t)

    def is_plain_key(self, ix: Ex, names) -> bool:
        """Whether an index with the key `ix` means the same for a dictionary and for an object of
        any class: the key is known, and no class has an accessor (`names`) for it."""
        return isinstance(ix.lit, str) and ix.lit not in names and "/" not in ix.lit and ":" not in ix.lit

    def index_read(self, obj: Ex, ix: Ex) -> Ex:
        if obj.t == "String":
            return Ex(f"idx({obj.c}, {ix.c})", "String")
        if obj.t in ("Vector2", "Vector3", "Vector4", "Quaternion"):
            return Ex(f"idx({obj.c}, {ix.c})", "float")
        if obj.t == "Basis":
            return Ex(f"idx({obj.c}, {ix.c})", "Vector3")
        if obj.t == "Projection":
            return Ex(f"idx({obj.c}, {ix.c})", "Vector4")
        if self.prog.is_object_type(obj.t) and ix.t not in NUM:
            return Ex(f"idx({obj.c}, {ix.c})", None)
        # An untyped local can hold a string, including a save path. Luau
        # string indexing with [0] silently returns nil and can stall a loop.
        if obj.t in (None, "Variant", "StringName") and not self.is_plain_key(ix, self.prog.getp_names):
            return Ex(f"idx({obj.c}, {ix.c})", None)
        if self.in_buffer(obj, ix):
            return Ex(f"buffer.readu8({pre(obj)}._b, {ix.c})", "int")
        return Ex(f"{pre(obj)}[{ix.c}]", value_type(obj.el) if obj.t == "Array" else None)

    @staticmethod
    def in_buffer(obj: Ex, ix: Ex) -> bool:
        """Whether `obj[ix]` is a byte of an array's buffer. A negative index counts from the end,
        which only the array itself does."""
        return obj.t == "Array" and obj.el == BYTE and ix.t in NUM and \
            not (isinstance(ix.lit, (int, float)) and ix.lit < 0)

    # ---- literals / containers
    def e_ArrayLit(self, n: P.ArrayLit) -> Ex:
        if not n.items:
            return Ex("A({n = 0})", "Array")
        made = [self.e(i) for i in n.items]
        items = [ex.c for ex in made]
        first = items[0]
        rest = items[1:]
        body = f"[0] = {first}" + "".join(", " + r for r in rest) + f", n = {len(items)}"
        kinds = {ex.t for ex in made}
        el = next(iter(kinds)) if len(kinds) == 1 and all(ex.ns is None for ex in made) else None
        return Ex("A({" + body + "})", "Array", el=None if el == "nil" else el)

    def e_DictLit(self, n: P.DictLit) -> Ex:
        if not n.items:
            return Ex("D(0, {})", "Dictionary")
        parts = []
        for k, v in n.items:
            parts.append(self.e(k).c)
            parts.append(self.e(v).c)
        if len(parts) > 12:
            ind = "\t" * (self.ind + 1)
            rows = []
            for i in range(0, len(parts), 2):
                rows.append(f"{ind}{parts[i]}, {parts[i + 1]},")
            return Ex(f"D({len(n.items)}, {{\n" + "\n".join(rows) + "\n" + "\t" * self.ind + "})", "Dictionary")
        return Ex(f"D({len(n.items)}, {{{', '.join(parts)}}})", "Dictionary")

    def e_Lambda(self, n: P.Lambda) -> Ex:
        self.push_scope()
        number = len(self.captures)
        lam = Capture(self.lambdas[-1] if self.lambdas else None)
        self.captures.append(lam)
        self.lambdas.append(lam)
        saved_loops, self.loops = self.loops, ()
        params = []
        for p in n.params:
            pt = self.prog.decl_type(p.type, self.cls)
            loc = self.declare(p.name, pt, p, hard=pt is not None)
            loc.el = self.prog.elements_of(p.type, self.cls)
            params.append(loc.lua)
        saved_out, saved_ind = self.out, self.ind
        self.out = []
        self.ind = saved_ind + 1
        self.func_stack.append(n)
        self.line(f"\x01{number}b\x02")
        self.emit_param_prologue(n.params)
        is_co = getattr(n, "is_coroutine", False)
        if is_co:
            self.line("return co(function()")
            self.ind += 1
        self.block(n.body, new_scope=False)
        if is_co:
            self.ind -= 1
            self.line("end, self)" if not getattr(self.func_stack[0], "static", True) else "end)")
        self.func_stack.pop()
        body = self.out
        self.out, self.ind = saved_out, saved_ind
        self.pop_scope()
        self.lambdas.pop()
        self.loops = saved_loops
        lam.at, lam.loops = self.tick(), saved_loops
        code = f"\x01{number}a\x02function({', '.join(params)})\n" + "\n".join(body) + "\n" + \
            "\t" * self.ind + f"end\x01{number}c\x02"
        return Ex(code, "Callable", P_ATOM)

    def e_Await(self, n: P.Await) -> Ex:
        ex = self.e(n.expr)
        t = None
        if isinstance(n.expr, P.Call):
            t = self.call_ret_type_for_await(n.expr)
        return Ex(f"await({ex.c})", t)

    def call_ret_type_for_await(self, call: P.Call):
        f = call.func
        m = None
        if isinstance(f, P.Name) and self.lookup_local(f.id) is None:
            m = self.prog.find_member(self.cls, f.id)
        if m is not None and m.kind == "func":
            return m.ret
        return None

    def e_Ternary(self, n: P.Ternary) -> Ex:
        c = self.cond(n.cond)
        a = self.e(n.a)
        b = self.e(n.b)
        t = a.t if a.t == b.t else (join(a.t, b.t) if (a.t and b.t) else None)
        if t == "nil":
            t = None
        return Ex(f"(if {c} then {a.c} else {b.c})", t, el=a.el if a.el == b.el else None)

    def e_IsExpr(self, n: P.IsExpr) -> Ex:
        ex = self.e(n.expr)
        code = self.is_check(ex, n.type, n)
        if n.negated:
            return Ex(f"not {wrap(Ex(code, 'bool', P_CMP), P_UNARY)}", "bool", P_UNARY)
        return Ex(code, "bool", P_CMP if " == " in code else P_PREFIX)

    def type_token(self, tname, node) -> str:
        prog = self.prog
        sc = prog.lookup_class(tname, self.cls)
        if sc is not None and (sc.outer is not None or "." in tname):
            return self.class_ref(sc)
        if tname in prog.class_names:
            return f"G.{tname}"
        if tname in BUILTIN_TYPES:
            return f"GD.types.{tname}"
        if self.api.is_class(tname):
            self.rep("native_class_ref", tname, node)
            return f"G.{tname}"
        # preloaded script constant used as a type, e.g. `x is SomeScript`
        loc = self.lookup_local(tname)
        if loc is not None:
            return loc.lua
        m = prog.find_member(self.cls, tname)
        if m is not None:
            return field("C", tname)
        self.rep("unresolved_type", tname, node)
        return f"G.{tname}"

    def is_check(self, ex: Ex, t: P.TypeRef, node) -> str:
        tn = t.name
        if tn in ("String", "StringName", "NodePath"):
            return f'type({ex.c}) == "string"'
        if tn == "bool":
            return f'type({ex.c}) == "boolean"'
        if tn in ("Vector2", "Vector2i", "Vector3", "Vector3i"):
            return f'type({ex.c}) == "vector"'
        if tn == "float":
            return f'type({ex.c}) == "number"'
        return f"isa({ex.c}, {self.type_token(tn, node)})"

    def e_AsExpr(self, n: P.AsExpr) -> Ex:
        ex = self.e(n.expr)
        tn = n.type.name
        if self.is_enum_type(tn):  # an enum's values are integers: `code as Key`
            return ex if ex.t == "int" else Ex(f"toint({ex.c})", "int")
        nt = self.prog.type_name(tn, self.cls)
        el = self.prog.elements_of(n.type, self.cls)
        if ex.t is not None and ex.t == nt:
            if el is not None:
                ex.el = el
            return ex
        return Ex(f"as_({ex.c}, {self.type_token(tn, n)})", nt, el=el)

    # ---- operators
    def e_Unary(self, n: P.Unary) -> Ex:
        ex = self.e(n.operand)
        if n.op == "not":
            return Ex("not " + self.truthy(ex, P_UNARY), "bool", P_UNARY)
        if n.op == "-":
            c = wrap(ex, P_UNARY)
            if c.startswith("-"):
                c = "(" + c + ")"
            lit = -ex.lit if isinstance(ex.lit, (int, float)) and not isinstance(ex.lit, bool) else None
            return Ex("-" + c, ex.t, P_UNARY, lit=lit)
        if n.op == "~":
            return Ex(f"bit32.bnot({ex.c})", "int")
        raise SystemExit(f"{self.where(n)}: unary {n.op}")

    def e_Binary(self, n: P.Binary) -> Ex:
        op = n.op
        if op in ("and", "or"):
            a = self.e(n.left)
            b = self.e(n.right)
            p = P_AND if op == "and" else P_OR
            return Ex(f"{self.truthy(a, p)} {op} {self.truthy(b, p + 1)}", "bool", p)
        a = self.e(n.left)
        b = self.e(n.right)
        return self.binop(op, a, b, n)

    def binop_type(self, op, a: Ex, b: Ex):
        at, bt = a.t, b.t
        if op in ("==", "!=", "<", ">", "<=", ">=", "in"):
            return "bool"
        if op in ("&", "|", "^", "<<", ">>"):
            return "int"
        if op == "%":
            if at == "String":
                return "String"
            if at == "int" and bt == "int":
                return "int"
            if at in NUM and bt in NUM:
                return "num" if "num" in (at, bt) else "float"
            return None
        if op == "**":
            if at == "int" and bt == "int":
                return "int"
            if at in NUM and bt in NUM:
                return "float"
            return None
        if op == "+" and (at == "String" or bt == "String"):
            return "String"
        if at in NUM and bt in NUM:
            if at == "int" and bt == "int":
                return "int"
            if at == "float" or bt == "float":
                return "float"
            return "num"
        if at == "Vector2" and (bt == "Vector2" or bt in NUM):
            return "Vector2"
        if bt == "Vector2" and at in NUM and op == "*":
            return "Vector2"
        if at == "Color" and (bt == "Color" or bt in NUM):
            return "Color"
        if at == "Array" and bt == "Array" and op == "+":
            return "Array"
        if at == "Transform2D" and op == "*":
            return bt if bt in ("Vector2", "Transform2D", "Rect2") else None
        for vt in ("Vector3", "Vector4"):
            if at == vt and (bt == vt or bt in NUM):
                return vt
            if bt == vt and at in NUM and op == "*":
                return vt
        if at == "Vector3" and op == "*" and bt in ("Basis", "Quaternion", "Transform3D"):
            return "Vector3"
        if op == "*" and at in TYPES_3D and at != "Vector4":
            if bt in NUM:
                return at
            products = {
                "Basis": ("Basis", "Vector3"),
                "Transform3D": ("Transform3D", "Vector3", "AABB", "Plane"),
                "Quaternion": ("Quaternion", "Vector3"),
                "Projection": ("Projection", "Vector4", "Vector3"),
            }
            if bt in products.get(at, ()):
                return bt if bt != at else at
            return None
        if at == "Quaternion" and bt == "Quaternion" and op in ("+", "-"):
            return "Quaternion"
        if at in ("Quaternion", "Basis", "Transform3D") and op == "/" and bt in NUM:
            return at
        if op in ("+", "-", "*", "/"):
            # A vector and a value of unknown type: only a vector of its kind is added to it or
            # taken from it, and what multiplies or divides it (a number, a vector, a transform)
            # gives a vector of its kind.
            for vt in ("Vector2", "Vector3"):
                if (at == vt and bt is None) or (bt == vt and at is None):
                    return vt
        return None

    def binop(self, op, a: Ex, b: Ex, node) -> Ex:
        r = self.binop_plain(op, a, b, node)
        if op == "+" and a.t == "Array" and b.t == "Array":
            r.el = a.el if a.el == b.el else None
        elif op == "*" and r.t is None:
            # a transform times the points of a packed array: the points it gives
            for transform, point in (("Transform3D", "Vector3"), ("Transform2D", "Vector2")):
                for first, second in ((a, b), (b, a)):
                    if first.t == transform and second.t == "Array" and second.el == point:
                        r.t, r.el = "Array", point
        return r

    def binop_plain(self, op, a: Ex, b: Ex, node) -> Ex:
        t = self.binop_type(op, a, b)
        at, bt = a.t, b.t

        def infix(sym, p, right_assoc=False):
            if right_assoc:
                return Ex(f"{wrap(a, p + 1)} {sym} {wrap(b, p)}", t, p)
            return Ex(f"{wrap(a, p)} {sym} {wrap(b, p + 1)}", t, p)

        if op == "==":
            return infix("==", P_CMP)
        if op == "!=":
            return infix("~=", P_CMP)
        if op in ("<", ">", "<=", ">="):
            if at in ("Vector2", "Vector3") or bt in ("Vector2", "Vector3"):
                # Luau cannot order vectors: Godot compares them component by component
                first, second = (a, b) if op in ("<", ">=") else (b, a)
                code = f"GD.less({first.c}, {second.c})"
                if op in ("<=", ">="):
                    return Ex("not " + code, "bool", P_UNARY)
                return Ex(code, "bool")
            return infix(op, P_CMP)
        if op == "in":
            if bt == "Array":
                return Ex(f"{pre(b)}:has({a.c})", "bool")
            if bt == "Dictionary":
                return Ex(f"{pre(b)}:has({a.c})", "bool")
            return Ex(f"has({a.c}, {b.c})", "bool")
        if op == "+":
            if at == "String" or bt == "String":
                # GDScript only allows String + String, so the other operand is a string at runtime
                return infix("..", P_CONCAT, True)
            if (at in NUM or at == "Vector2") and (bt in NUM or bt == "Vector2"):
                return infix("+", P_ADD)
            if at == bt and at in ("Vector3", "Vector4", "Quaternion"):
                return infix("+", P_ADD)
            if at in ("Color",) and bt in ("Color",):
                return infix("+", P_ADD)
            if at == "Array" and bt == "Array":
                return infix("+", P_ADD)
            return Ex(f"add({a.c}, {b.c})", t)
        if op == "-":
            return infix("-", P_ADD)
        if op == "*":
            return infix("*", P_MUL)
        if op == "/":
            if at == "int" and bt == "int":
                self.rep("int_division", self.where(node))
                if isinstance(a.lit, int) and isinstance(b.lit, int) and b.lit != 0 and a.lit % b.lit == 0:
                    v = a.lit // b.lit
                    return Ex(str(v), "int", P_ATOM if v >= 0 else P_UNARY, lit=v)
                return Ex(f"idiv({a.c}, {b.c})", "int")
            definite = ("float", "Vector2", "Color", "String", "Transform2D", "Vector3", "Vector4", "Quaternion",
                        "Basis", "Transform3D")
            key = self.where(node)
            decision = self.prog.decisions.get(key)
            if decision == "int":
                return Ex(f"idiv({a.c}, {b.c})", "int")
            if at not in definite and bt not in definite and decision != "float":
                self.rep("division_review", f"{key}  [{at} / {bt}]  {a.c} / {b.c}"[:240])
            if at in NUM and bt in NUM:
                t = "float"
            return infix("/", P_MUL)
        if op == "%":
            if at == "String":
                return self.format_op(a, b, node)
            if at in NUM and bt in NUM:
                return Ex(f"math.fmod({a.c}, {b.c})", t)
            return Ex(f"mod({a.c}, {b.c})", t)
        if op == "**":
            return infix("^", P_POW, True)
        if op == "&":
            return Ex(f"bit32.band({a.c}, {b.c})", "int")
        if op == "|":
            return Ex(f"bit32.bor({a.c}, {b.c})", "int")
        if op == "^":
            return Ex(f"bit32.bxor({a.c}, {b.c})", "int")
        if op == "<<":
            return Ex(f"bit32.lshift({a.c}, {b.c})", "int")
        if op == ">>":
            return Ex(f"bit32.rshift({a.c}, {b.c})", "int")
        raise SystemExit(f"{self.where(node)}: operator {op}")

    def format_op(self, a: Ex, b: Ex, node) -> Ex:
        return Ex(f"fmt({a.c}, {b.c})", "String")

    # ---- calls
    def args(self, nodes) -> List[Ex]:
        return [self.e(a) for a in nodes]

    def e_Call(self, n: P.Call) -> Ex:
        f = n.func
        if isinstance(f, P.SuperExpr):
            fn = self.func_stack[-1] if self.func_stack else None
            name = getattr(fn, "name", None)
            if not isinstance(fn, P.FuncDecl):
                raise SystemExit(f"{self.where(n)}: super() outside a method")
            args = self.args(n.args)
            return Ex(field("C.__super", name) + "(" + ", ".join(["self"] + [a.c for a in args]) + ")",
                      self.super_ret(name))
        if isinstance(f, P.Attr) and isinstance(f.obj, P.SuperExpr):
            args = self.args(n.args)
            return Ex(field("C.__super", f.name) + "(" + ", ".join(["self"] + [a.c for a in args]) + ")",
                      self.super_ret(f.name))
        if isinstance(f, P.Name):
            return self.call_name(f.id, n)
        if isinstance(f, P.Attr):
            return self.call_attr(f, n)
        fx = self.e(f)
        args = self.args(n.args)
        self.rep("call_of_expression", self.where(n))
        return Ex("call(" + ", ".join([fx.c] + [a.c for a in args]) + ")", None)

    def super_ret(self, name):
        prog = self.prog
        if self.cls.parent is not None:
            m = prog.find_member(self.cls.parent, name)
            if m is not None and m.kind == "func":
                return prog.func_ret(m)
        mm = self.api.find_method(self.cls.native_base, name)
        return mm[0] if mm else None

    def call_name(self, name, n: P.Call) -> Ex:
        prog, cls, api = self.prog, self.cls, self.api
        # calls resolve to methods first: a local variable may share its name with a method
        m = prog.find_member(cls, name)
        loc = self.lookup_local(name)
        if loc is not None and not (m is not None and m.kind == "func") and \
                api.find_method(cls.native_base, name) is None:
            args = self.args(n.args)
            self.rep("call_of_local", name, n)
            return Ex("call(" + ", ".join([loc.lua] + [a.c for a in args]) + ")", None)
        if m is None and name == "new": # (another instance of the class whose function this is)
            return Ex(f"C.new({', '.join(a.c for a in self.args(n.args))})", cls.tname)
        if m is not None:
            args = self.args(n.args)
            al = ", ".join(a.c for a in args)
            if m.kind == "func":
                if m.decl.static:
                    return Ex(f"{field('C', name)}({al})", prog.func_ret(m), el=m.el)
                return Ex(mcall("self", name, al), prog.func_ret(m), el=m.el)
            self.rep("call_of_member", name, n)
            return Ex("call(" + ", ".join([field("self", name)] + [a.c for a in args]) + ")", None)
        nm = api.find_method(cls.native_base, name)
        if nm is not None:
            args = self.args(n.args)
            self.rep("native_method", f"{cls.native_base}.{name}", n)
            return Ex(mcall("self", name, ", ".join(a.c for a in args)), self.native_ret(cls.native_base, name, nm, n),
                      el=api.find_elements(cls.native_base, name))
        return self.call_global(name, n)

    def native_ret(self, cname, name, minfo, call: P.Call):
        t = minfo[0]
        if name in ("get_node", "get_node_or_null", "get_parent", "get_child", "find_child", "get_owner",
                    "instantiate", "duplicate", "get_collider"):
            return None if name in ("duplicate", "get_collider") else (t or "Node")
        return t

    def call_global(self, name, n: P.Call) -> Ex:
        prog, api = self.prog, self.api
        A = n.args
        if name in ("preload", "load"):
            args = self.args(A)
            t = None
            if args and isinstance(args[0].lit, str):
                p = args[0].lit
                self.rep("load_path", p)
                if p.endswith(".tscn") or p.endswith(".scn"):
                    t = "PackedScene"
                elif p.endswith(".gd"):
                    sc = prog.by_path.get(p)
                    if sc is not None:
                        return Ex(f"G.load({args[0].c})", None, ns=("class", sc))
            return Ex(f"G.load({', '.join(a.c for a in args)})", t)
        if name == "str":
            args = self.args(A)
            if len(args) == 1:
                a = args[0]
                if a.t == "String":
                    return Ex(a.c, "String", a.p)
                if a.t == "float":
                    return Ex(f"strf({a.c})", "String")
                if a.t == "Vector3":
                    return Ex(f"V3.tostring({a.c})", "String")
                if a.t in ("num", None):
                    self.str_review(a, n)
                return Ex(f"str({a.c})", "String")
            parts = []
            for a in args:
                if a.t == "float":
                    parts.append(f"strf({a.c})")
                elif a.t == "Vector3":
                    parts.append(f"V3.tostring({a.c})")
                else:
                    if a.t in ("num", None):
                        self.str_review(a, n)
                    parts.append(a.c)
            return Ex(f"str({', '.join(parts)})", "String")
        if name == "len":
            a = self.e(A[0])
            if a.t == "String":
                return Ex(f"S.length({a.c})", "int")
            if a.t == "Array":
                return Ex(f"{pre(a)}.n", "int")
            return Ex(f"len({a.c})", "int")
        if name == "int":
            a = self.e(A[0])
            if a.t == "int":
                return a
            if a.t in NUM:
                return Ex(f"toint({a.c})", "int")
            return Ex(f"G.int({a.c})", "int")
        if name == "float":
            a = self.e(A[0])
            if a.t in NUM:
                if isinstance(a.lit, int):
                    return Ex(a.c, "float", a.p, lit=float(a.lit))
                return Ex(a.c, "float", a.p)
            return Ex(f"G.float({a.c})", "float")
        if name == "bool":
            a = self.e(A[0])
            if a.t == "bool":
                return a
            return Ex(self.truthy(a), "bool", P_CMP if (a.t in NUM or a.t == "String") else P_PREFIX)
        if name in ("Vector2", "Vector2i"):
            args = self.args(A)
            if len(args) == 0:
                return Ex("V2.ZERO", "Vector2")
            if len(args) == 2:
                if name == "Vector2i" and not (args[0].t == "int" and args[1].t == "int"):
                    return Ex(f"V2.newi({args[0].c}, {args[1].c})", "Vector2")
                return Ex(f"vector.create({args[0].c}, {args[1].c}, 0)", "Vector2")
            if name == "Vector2i":
                return Ex(f"V2.newi({args[0].c})", "Vector2")
            return Ex(f"V2.new({args[0].c})", "Vector2")
        if name == "Color":
            args = self.args(A)
            return Ex(f"Color.new({', '.join(a.c for a in args)})", "Color")
        if name in ("Rect2", "Rect2i"):
            args = self.args(A)
            return Ex(f"Rect2.new({', '.join(a.c for a in args)})", "Rect2")
        if name == "Transform2D":
            args = self.args(A)
            return Ex(f"Transform2D.new({', '.join(a.c for a in args)})", "Transform2D")
        if name in ("Vector3", "Vector3i"):
            args = self.args(A)
            if len(args) == 0:
                return Ex("V3.ZERO", "Vector3")
            if len(args) == 3:
                if name == "Vector3i" and not all(a.t == "int" for a in args):
                    return Ex(f"V3.newi({', '.join(a.c for a in args)})", "Vector3")
                return Ex(f"vector.create({', '.join(a.c for a in args)})", "Vector3")
            return Ex(f"{'V3.newi' if name == 'Vector3i' else 'V3.new'}({args[0].c})", "Vector3")
        if name in ("Vector4", "Vector4i"):
            args = self.args(A)
            return Ex(f"{'Vector4.newi' if name == 'Vector4i' else 'Vector4.new'}({', '.join(a.c for a in args)})",
                      "Vector4")
        if name in TYPES_3D:
            args = self.args(A)
            return Ex(f"{name}.new({', '.join(a.c for a in args)})", name)
        if name == "Callable":
            args = self.args(A)
            return Ex(f"callable({', '.join(a.c for a in args)})", "Callable")
        if name in ("String", "StringName", "NodePath"):
            args = self.args(A)
            if not args:
                return Ex('""', "String", P_ATOM, lit="")
            if args[0].t == "String":
                return args[0]
            return Ex(f"str({args[0].c})", "String")
        if name == "Array" or (name.startswith("Packed") and name.endswith("Array")):
            args = self.args(A)
            el = PACKED_ELEMENTS.get(name)
            if not args and el != BYTE:
                return Ex("A({n = 0})", "Array", el=el)
            return Ex(field("G", name) + f"({', '.join(a.c for a in args)})", "Array", el=el)
        if name == "Dictionary":
            args = self.args(A)
            if not args:
                return Ex("D(0, {})", "Dictionary")
            return Ex(f"G.Dictionary({', '.join(a.c for a in args)})", "Dictionary")
        if name in BUILTIN_TYPES:
            args = self.args(A)
            self.rep("builtin_ctor", name, n)
            return Ex(field("G", name) + f"({', '.join(a.c for a in args)})", norm_type(name))
        if name == "range":
            args = self.args(A)
            return Ex(f"GD.range({', '.join(a.c for a in args)})", "Array")
        if name == "assert":
            return Ex("nil", "nil", P_ATOM)
        if name in api.utility or name in GDSCRIPT_FUNCS:
            args = self.args(A)
            al = ", ".join(a.c for a in args)
            all_num = bool(args) and all(a.t in NUM for a in args)
            ret = api.utility.get(name, GDSCRIPT_FUNCS.get(name))
            if name in INT_FUNCS:
                ret = "int"
            if name in MATH_DIRECT:
                if name in ("floori", "ceili", "roundi", "absi", "mini", "maxi", "signi"):
                    ret = "int"
                elif name in ("pow",):
                    ret = "float"
                return Ex(f"{MATH_DIRECT[name]}({al})", ret)
            if name in MATH_POLY:
                if all_num:
                    if name in ("floor", "ceil", "round", "abs", "sign"):
                        ret = args[0].t
                    else:
                        ts = {a.t for a in args}
                        ret = "int" if ts == {"int"} else ("float" if "float" in ts and "num" not in ts else "num")
                    return Ex(f"{MATH_POLY[name]}({al})", ret)
                self.rep("global_func", name)
                return Ex(field("G", name) + f"({al})", None)
            if name in ("clamp", "lerp", "snapped", "wrap", "move_toward"):
                if all_num:
                    ts = {a.t for a in args}
                    ret = "int" if ts == {"int"} and name != "lerp" else ("float" if "num" not in ts else "num")
                    if name == "lerp":
                        ret = "float"
                else:
                    ret = None
            self.rep("global_func", name)
            return Ex(field("G", name) + f"({al})", ret)
        if name in prog.class_names or api.is_class(name):
            args = self.args(A)
            self.rep("class_called_as_function", name, n)
            return Ex(field("G", name) + f"({', '.join(a.c for a in args)})", None)
        args = self.args(A)
        self.rep("unresolved_call", name, n)
        return Ex(mcall("self", name, ", ".join(a.c for a in args)), None)

    def str_review(self, a: Ex, n):
        fn = self.func_stack[-1] if self.func_stack else None
        _ = fn
        self.rep("str_review", f"{self.where(n)}  str({a.c})"[:200])

    def call_attr(self, f: P.Attr, n: P.Call) -> Ex:
        prog, api = self.prog, self.api
        name = f.name
        if isinstance(f.obj, P.SelfExpr):
            m = prog.find_member(self.cls, name)
            args = self.args(n.args)
            al = ", ".join(a.c for a in args)
            if m is not None and m.kind == "func":
                if m.decl.static:
                    return Ex(f"{field('C', name)}({al})", prog.func_ret(m), el=m.el)
                return Ex(mcall("self", name, al), prog.func_ret(m), el=m.el)
            nm = api.find_method(self.cls.native_base, name)
            if nm is not None:
                self.rep("native_method", f"{self.cls.native_base}.{name}", n)
                return Ex(mcall("self", name, al), self.native_ret(self.cls.native_base, name, nm, n),
                          el=api.find_elements(self.cls.native_base, name))
            self.rep("unresolved_self_call", name, n)
            return Ex(mcall("self", name, al), None)
        obj = self.e(f.obj)
        args = self.args(n.args)
        al = ", ".join(a.c for a in args)
        if obj.ns is not None:
            return self.call_ns(obj, name, args, al, n)
        if name == "to_byte_array" and not args and obj.t in ("Array", None):
            # every packed array but one of bytes is one Array at run time: say which kind this one is declared
            kind = self.packed_kind(f.obj, 0)
            if kind is not None:
                return Ex(mcall(pre(obj), name, lua_str(kind)), "Array", el=BYTE)
            self.rep("packed_kind_unknown", self.where(n))
        if name == "resize" and len(args) == 1 and obj.t in ("Array", None):
            zero = self.zero_element(f.obj, obj)
            if zero is None and (obj.el == BYTE or self.packed_kind(f.obj, 0) == "PackedByteArray"):
                return self.method_call(obj, name, args, n)
            if zero is not None:
                return Ex(mcall(pre(obj), name, f"{al}, {zero}"), "int")
            self.rep("resize_unfilled", self.where(n))
        return self.method_call(obj, name, args, n)

    def zero_element(self, node, obj: Ex) -> Optional[str]:
        """What `resize` puts into the new places of the array `node`: the zero of a packed or typed
        array's elements, or None when it leaves null, or the source does not say."""
        kind = self.packed_kind(node, 0)
        el = PACKED_ELEMENTS[kind] if kind is not None else obj.el
        if el is None or el == BYTE:  # (a PackedByteArray fills itself)
            return None
        zero, mutable = self.type_default(P.TypeRef(name=el))
        return None if mutable else zero

    def packed_kind(self, node, depth: int) -> Optional[str]:
        """The packed array type (`PackedFloat32Array` ...) the expression `node` is declared
        to have, or None when the source does not say."""
        if depth > PACKED_KIND_DEPTH:
            return None

        def declared(decl):
            t = getattr(decl, "type", None)
            if t is not None:
                return t.name if t.name in PACKED_TYPES else None
            value = getattr(decl, "value", None)
            return self.packed_kind(value, depth + 1) if value is not None else None

        if isinstance(node, P.AsExpr):
            return node.type.name if node.type.name in PACKED_TYPES else None
        if isinstance(node, P.Name):
            loc = self.lookup_local(node.id)
            if loc is not None:
                return (declared(loc.decl) if loc.decl is not None else None) or loc.assigned
            m = self.prog.find_member(self.cls, node.id)
            return declared(m.decl) if m is not None and m.kind in ("var", "const") else None
        if isinstance(node, P.Attr):
            sc = self.cls if isinstance(node.obj, P.SelfExpr) else self.prog.script_of(self.e(node.obj).t)
            if sc is not None:
                m = self.prog.find_member(sc, node.name)
                if m is not None:
                    return declared(m.decl) if m.kind in ("var", "const") else None
            # of an object the source says nothing about: what every variable of that name is
            kinds = {declared(m.decl) for m in self.prog.vars_by_name.get(node.name, ())}
            return next(iter(kinds)) if len(kinds) == 1 else None
        if isinstance(node, P.Call):
            if isinstance(node.func, P.Name) and node.func.id in PACKED_TYPES:
                return node.func.id
            if isinstance(node.func, P.Attr):
                return PACKED_FROM_BYTES.get(node.func.name)
        return None

    def call_ns(self, obj: Ex, name, args, al, n) -> Ex:
        prog, api = self.prog, self.api
        kind = obj.ns[0]
        if kind == "enum":
            return self.method_call(Ex(obj.c, "Dictionary"), name, args, n)
        if kind == "builtin":
            tname = obj.ns[1]
            b = api.builtins.get(tname)
            ret = b.methods[name][0] if (b and name in b.methods) else None
            if tname in ("Vector2", "Vector2i"):
                return Ex(field("V2", name) + f"({al})", ret)
            if tname in ("String", "StringName"):
                return Ex(field("S", name) + f"({al})", ret)
            if tname in ("Color", "Rect2", "Transform2D"):
                return Ex(field(tname, name) + f"({al})", ret)
            if tname in STATIC_TABLE:
                return Ex(field(STATIC_TABLE[tname], name) + f"({al})", ret)
            self.rep("builtin_static", f"{tname}.{name}", n)
            return Ex(field("G." + tname, name) + f"({al})", ret)
        if kind == "class":
            sc: ScriptClass = obj.ns[1]
            if name == "new":
                return Ex(f"{obj.c}.new({al})", sc.tname)
            m = prog.find_member(sc, name)
            if m is not None and m.kind == "func":
                return Ex(field(obj.c, name) + f"({al})", prog.func_ret(m), el=m.el)
            self.rep("static_script_call", f"{sc.tname}.{name}", n)
            return Ex(field(obj.c, name) + f"({al})", None)
        if kind == "native":
            cname = obj.ns[1]
            if name == "new":
                self.rep("native_new", cname, n)
                return Ex(f"{obj.c}.new({al})", cname)
            nm = api.find_method(cname, name)
            self.rep("native_static_call", f"{cname}.{name}", n)
            return Ex(field(obj.c, name) + f"({al})", nm[0] if nm else None)
        if kind == "singleton":
            sname = obj.ns[1]
            cname = api.singletons[sname]
            nm = api.find_method(cname, name)
            self.rep("singleton_member", f"{sname}.{name}", n)
            return Ex(field(obj.c, name) + f"({al})", nm[0] if nm else None)
        self.rep("unknown_global_member", f"{obj.ns[1]}.{name}", n)
        if name == "new":
            return Ex(f"{obj.c}.new({al})", None)
        return Ex(field(obj.c, name) + f"({al})", None)

    def method_call(self, obj: Ex, name, args: List[Ex], n) -> Ex:
        r = self.method_call_plain(obj, name, args, n)
        if obj.t == "Array":
            if obj.el is not None and name in ELEMENT_METHODS and r.t is None:
                r.t = value_type(obj.el)
            elif name in SAME_ELEMENTS_METHODS and r.t == "Array":
                r.el = obj.el
        elif r.el is None and r.t in ("Array", None):
            r.el = self.method_elements(obj.t, name)
        return r

    def method_elements(self, ot, name):
        """The elements' type of the array that the method `name` of the static type `ot` is declared
        to return (a script's function, or a method of an engine class)."""
        sc = self.prog.script_of(ot)
        if sc is not None:
            m = self.prog.find_member(sc, name)
            if m is not None:
                return m.el if m.kind == "func" else None
        native = self.prog.native_of(ot)
        if native is not None and self.api.find_method(native, name) is not None:
            return self.api.find_elements(native, name)
        return None

    def vector_call(self, obj: Ex, name, args: List[Ex], n) -> Optional[Ex]:
        """A call of a method that Vector2 and Vector3 both have, on a receiver of unknown type,
        when an argument says which of the two a vector receiver is: nothing but z tells them
        apart at run time, and a Vector3 may have a z of 0."""
        prog, api = self.prog, self.api
        v2, v3 = api.builtins["Vector2"].methods, api.builtins["Vector3"].methods
        if name not in v2 or name not in v3:
            return None
        kinds = {a.t for a in args if a.t in ("Vector2", "Vector3")}
        if len(kinds) != 1:
            return None
        kind = next(iter(kinds))
        recv_al = ", ".join([obj.c] + [a.c for a in args])
        holders = {b for b, c in api.builtins.items() if name in c.methods}
        if holders <= VECTOR_TYPES and name not in prog.funcs_by_name and name not in prog.native_method_names:
            # nothing but a vector has this method: the receiver is one, of the argument's kind
            self.rep("vector_method", name)
            methods = v3 if kind == "Vector3" else v2
            return Ex(field("V3" if kind == "Vector3" else "V2", name) + f"({recv_al})", methods[name][0])
        if kind == "Vector3":
            self.rep("m_dispatch", name)
            return Ex(field("M3", name) + f"({recv_al})", self.dyn_ret(name))
        return None

    def method_call_plain(self, obj: Ex, name, args: List[Ex], n) -> Ex:
        prog, api = self.prog, self.api
        ot = obj.t
        al = ", ".join(a.c for a in args)
        recv_al = ", ".join([obj.c] + [a.c for a in args])
        if name == "new":
            return Ex(f"{pre(obj)}.new({al})", None)
        if ot == "String":
            b = api.builtins["String"]
            ret = b.methods[name][0] if name in b.methods else None
            if name not in b.methods:
                self.rep("bad_string_method", name, n)
            self.rep("string_method", name)
            if name == "format":
                ret = "String"
            return Ex(field("S", name) + f"({recv_al})", ret)
        if ot == "Vector2":
            b = api.builtins["Vector2"]
            ret = b.methods[name][0] if name in b.methods else None
            if name not in b.methods:
                self.rep("bad_vector_method", name, n)
            self.rep("vector_method", name)
            return Ex(field("V2", name) + f"({recv_al})", ret)
        if ot == "Vector3":
            b = api.builtins["Vector3"]
            ret = b.methods[name][0] if name in b.methods else None
            if name not in b.methods:
                self.rep("bad_vector_method", name, n)
            self.rep("vector_method", name)
            return Ex(field("V3", name) + f"({recv_al})", ret)
        if ot in ("Array", "Dictionary", "Signal") or ot in TABLE_VALUES:
            bname = ot
            b = api.builtins[bname]
            ret = b.methods[name][0] if name in b.methods else None
            if name not in b.methods:
                self.rep("bad_builtin_method", f"{bname}.{name}", n)
            self.rep("builtin_method", f"{bname}.{name}")
            if ot == "Array":
                # (found through a function of the metatable, these cost several times what they do)
                if name == "size" and not args:
                    return Ex(f"{pre(obj)}.n", ret)
                if name == "is_empty" and not args:
                    return Ex(f"{pre(obj)}.n == 0", ret, P_CMP)
                if name in ("append", "push_back") and len(args) == 1:
                    return Ex(f"append({recv_al})", ret)
            return Ex(mcall(pre(obj), name, al), ret)
        if ot == "Callable":
            b = api.builtins["Callable"]
            ret = b.methods[name][0] if name in b.methods else None
            self.rep("m_dispatch", name)
            return Ex(field("M", name) + f"({recv_al})", ret)
        sc = prog.script_of(ot)
        native = prog.native_of(ot)
        if sc is not None:
            m = prog.find_member(sc, name)
            if m is not None and m.kind == "func":
                if m.decl.static:
                    return Ex(f"{field(self.class_ref(m.owner), name)}({al})", prog.func_ret(m))
                return Ex(mcall(pre(obj), name, al), prog.func_ret(m))
        if native is not None:
            nm = api.find_method(native, name)
            if nm is not None:
                self.rep("native_method", f"{native}.{name}", n)
                return Ex(mcall(pre(obj), name, al), self.native_ret(native, name, nm, n))
        # a function every script that has it declares static takes no receiver
        scripted = prog.funcs_by_name.get(name, ())
        static_only = (bool(scripted) and all(m.decl.static for m in scripted)
                       and name not in prog.native_method_names and name not in prog.m_names)
        if not static_only and any(m.decl.static for m in scripted):
            self.rep("static_or_method", name, n)
        if sc is not None or native is not None:
            # statically an object, but the method is defined by a script further down
            if name not in prog.funcs_by_name and name not in prog.native_method_names:
                self.rep("unknown_method", f"{ot}.{name}", n)
            if static_only:
                return Ex(f"{field(pre(obj), name)}({al})", self.dyn_ret(name))
            return Ex(mcall(pre(obj), name, al), self.dyn_ret(name))
        # unknown receiver
        if name in prog.m_names:
            known = self.vector_call(obj, name, args, n)
            if known is not None:
                return known
            if name in VECTOR_KIND_METHODS:
                self.rep("vector_kind_unknown", name, n)
            self.rep("m_dispatch", name)
            return Ex(field("M", name) + f"({recv_al})", self.dyn_ret(name))
        if name not in prog.funcs_by_name:
            self.rep("dyn_method", name, n)
        if static_only:
            self.rep("dyn_static_call", name, n)
            return Ex(f"{field(pre(obj), name)}({al})", self.dyn_ret(name))
        return Ex(mcall(pre(obj), name, al), self.dyn_ret(name))

    def dyn_ret(self, name):
        """Return type of a method called on a receiver of unknown type, when every candidate agrees."""
        prog, api = self.prog, self.api
        ts = set()
        for m in prog.funcs_by_name.get(name, ()):
            ts.add(prog.func_ret(m))
        if name in prog.native_method_names:
            for cname in prog.used_native:
                mi = api.classes[cname].methods.get(name)
                if mi is not None:
                    ts.add(mi[0])
        for b in ("String", "Vector2", "Vector3", "Array", "Dictionary", "Callable", "Signal") + TABLE_VALUES:
            mi = api.builtins[b].methods.get(name)
            if mi is not None:
                ts.add(mi[0])
        if len(ts) == 1:
            t = next(iter(ts))
            if t in ("bool", "int", "float", "String", "Vector2", "Vector3"):
                return t
        return None


# ------------------------------------------------------------------------------------------
# driver
# ------------------------------------------------------------------------------------------
def scan_scene_types(port):
    """Native class names used by scenes / resources (node types, resource types): the project's
    text ones, and the models as tools/models.py had Godot write them."""
    used = set()
    pat = re.compile(r'^\[(?:node|sub_resource|ext_resource|gd_resource)[^\]]*?\btype="(\w+)"', re.M)
    texts = [port.source(rel) for rel in port.files() if rel.endswith((".tscn", ".tres"))]
    for base, _dirs, names in os.walk(port.models):
        texts += [os.path.join(base, name) for name in names if name.endswith((".tscn", ".tres"))]
    for path in texts:
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                txt = f.read()
        except OSError:
            continue
        used.update(pat.findall(txt))
    return used


def parse_autoloads(port):
    out = []
    with open(port.source("project.godot"), encoding="utf-8") as f:
        txt = f.read()
    m = re.search(r"^\[autoload\]\s*$(.*?)(?=^\[|\Z)", txt, re.M | re.S)
    if not m:
        return out
    for line in m.group(1).splitlines():
        mm = re.match(r'^(\w+)="\*?(res://[^"]+)"', line.strip())
        if mm:
            out.append((mm.group(1), mm.group(2)))
    return out


def main(argv):
    import argparse
    ap = argparse.ArgumentParser()
    project.add_argument(ap)
    ap.add_argument("--out", default=None, help="output directory (default: <port>/generated/res)")
    ap.add_argument("--api", default=None, help="extension_api.json (default: the cached dump of tools/godot_api.py)")
    ap.add_argument("--overlay", default=None,
                    help="another directory of replacement or added .gd files (mirrors res://), read before the port's own overlay")
    ap.add_argument("--engine-api", default=None, help="json with native setter / getter property names")
    ap.add_argument("--decisions", default=None, help="json: 'res://path:line' -> 'int' | 'float' for divisions")
    ap.add_argument("--only", default=None, help="write only the scripts whose path contains this")
    args = ap.parse_args(argv)

    port = project.load(args.port)
    out_dir = args.out or str(port.res)
    t0 = time.time()
    api = Api(args.api or str(godot_api.api_json()))
    prog = Program(str(port.project), api)
    if args.decisions and os.path.exists(args.decisions):
        with open(args.decisions, encoding="utf-8") as f:
            prog.decisions = json.load(f)

    sources = {rel: str(port.source(rel)) for rel in port.files() if rel.endswith(".gd")}
    if args.overlay and os.path.isdir(args.overlay):
        for dp, _dns, fns in os.walk(args.overlay):
            for fn in fns:
                if fn.endswith(".gd"):
                    rel = os.path.relpath(os.path.join(dp, fn), args.overlay).replace("\\", "/")
                    sources[rel] = os.path.join(dp, fn)
    patch = port.hook("patch_script")
    # Scripts that are mostly text (translation tables): their words are not names of classes.
    no_scan = project._prefixes(port.config.get("skip_class_scan"), "skip_class_scan")
    code_refs = set()
    ident = re.compile(r"\b[A-Z][A-Za-z0-9_]+\b")
    for rel in sorted(sources):
        with open(sources[rel], encoding="utf-8") as f:
            src = f.read()
        if patch:
            src = patch(rel, src)
        prog.add_script("res://" + rel, src)
        if not project._matches(rel, no_scan):
            code_refs.update(ident.findall(src))
    for name, path in parse_autoloads(port):
        script = path if path.endswith(".gd") else None
        if script is not None and script not in prog.by_path:
            script = None
        prog.autoloads[name] = script
        prog.autoload_order.append((name, path))
    prog.link()

    used = scan_scene_types(port)
    for sc in prog.by_path.values():
        used.add(sc.native_base)
    used.update(("Node", "Node2D", "CanvasItem", "Object", "RefCounted", "Resource", "SceneTree", "Viewport",
                 "Window", "PackedScene", "Texture2D", "Timer", "Control"))
    used.update(c for c in code_refs if api.is_class(c) and c not in prog.class_names)
    used = {u for u in used if api.is_class(u)}
    engine_api = None
    if args.engine_api and os.path.exists(args.engine_api):
        with open(args.engine_api, encoding="utf-8") as f:
            engine_api = json.load(f)
    prog.setup_native_sets(used, engine_api)

    targets = [sc for sc in prog.by_path.values() if sc.outer is None]  # inner classes go with their file
    outputs: Dict[str, str] = {}
    # Each pass writes the scripts again that read a type the pass before changed, until none changes.
    said: Dict[str, Dict[int, Any]] = {}
    read: Dict[str, set] = {}
    reports: Dict[str, Dict[str, Any]] = {}
    pending = targets
    npass = 0
    while True:
        npass += 1
        for sc in pending:
            prog.acc, prog.reads, prog.report = said[sc.path], read[sc.path], reports[sc.path] = {}, set(), {}
            outputs[sc.path] = Emitter(prog, sc).emit_class()
        types: Dict[int, Any] = {}
        for sc in targets:
            for k, t in said[sc.path].items():
                types[k] = join(types.get(k, UNSET), t)
        changed = set()
        for k in set(types) | set(prog.soft):
            old, new = prog.soft.get(k, UNSET), types.get(k, UNSET)
            if npass > FREE_PASSES:  # from here on types only widen, so that the passes come to an end
                new = join(old, new)
            if new != old:
                changed.add(k)
                prog.soft[k] = new
        print(f"pass {npass}: {len(pending)} scripts, {len(changed)} type changes", file=sys.stderr)
        if not changed:
            break
        pending = [sc for sc in targets if not changed.isdisjoint(read[sc.path])]

    prog.report = {}
    for sc in targets:
        for category, entries in reports[sc.path].items():
            merged = prog.report.setdefault(category, {})
            for key, places in entries.items():
                lst = merged.setdefault(key, [])
                lst.extend(places[:REPORT_PLACES - len(lst)])

    n = 0
    for sc in targets:
        if args.only and args.only not in sc.path:
            continue
        rel = sc.path[len("res://"):]
        dst = os.path.join(out_dir, rel + ".luau")
        write_if_changed(dst, outputs[sc.path])
        n += 1
    if args.only:
        print(f"transpiled {n} scripts in {time.time() - t0:.1f}s ({npass} passes)", file=sys.stderr)
        return

    # scripts that no longer exist
    expected = {os.path.normcase(os.path.join(out_dir, sc.path[len("res://"):] + ".luau")) for sc in targets}
    for dp, _dns, fns in os.walk(out_dir):
        for fn in fns:
            if fn.endswith(".gd.luau") and os.path.normcase(os.path.join(dp, fn)) not in expected:
                os.remove(os.path.join(dp, fn))

    # index module
    idx = ["--!nonstrict", "-- generated by tools/gd2luau", "return {", "\tclass_names = {"]
    for name in sorted(prog.class_names):
        idx.append(f"\t\t{name} = {lua_str(prog.class_names[name].path)},")
    idx.append("\t},")
    idx.append("\tautoloads = {")
    for name, path in prog.autoload_order:
        idx.append(f"\t\t{{{lua_str(name)}, {lua_str(path)}}},")
    idx.append("\t},")
    idx.append("\tscripts = {")
    for sc in sorted(targets, key=lambda s: s.path):
        idx.append(f"\t\t{lua_str(sc.path)},")
    idx.append("\t},")
    idx.append("}")
    write_if_changed(os.path.join(out_dir, "_index.luau"), "\n".join(idx) + "\n")

    prog.report["used_native"] = {c: [] for c in sorted(prog.used_native)}
    report = {k: {kk: vv for kk, vv in sorted(v.items())} for k, v in sorted(prog.report.items())}
    write_text(os.path.join(out_dir, "_report.json"), json.dumps(report, indent=1))
    print(f"transpiled {n} scripts in {time.time() - t0:.1f}s ({npass} passes)", file=sys.stderr)
    for cat in sorted(report):
        print(f"  {cat}: {len(report[cat])}", file=sys.stderr)


if __name__ == "__main__":
    main(sys.argv[1:])
