"""godot_text.py - parser for Godot text resources (.tscn / .tres / project.godot).

Standard library only.  Used by tscn2lua.py.

The grammar follows Godot's core/variant/variant_parser.cpp (VariantParser::get_token /
parse_value / parse_tag / parse_tag_assign_eof) for text resource formats 2, 3 and 4:

    file      := { tag | assign }
    tag       := '[' ident { ident '=' value } ']'          (ConfigFile: '[' anything ']')
    assign    := key '=' value                               (key: chars up to '=', or a quoted string)
    value     := null | true | false | number | inf | nan | string | &"StringName" | ^"NodePath"
               | '[' value,* ']' | '{' (value ':' value),* '}' | '#rrggbbaa'
               | Ident '(' args ')'                           (Vector2, Color, Packed*Array, ExtResource...)
               | 'Array' '[' type ']' '(' '[' ... ']' ')'
               | 'Dictionary' '[' ktype ',' vtype ']' '(' '{' ... '}' ')'
               | 'Object' '(' ClassName { ',' "prop" ':' value } ')'

Everything is tokenised by scanning with `str.find` / anchored, non-backtracking regular
expressions, so parsing is linear in the input size.  Large numeric constructors
(`PackedInt32Array(...)` with megabytes of numbers) take a bulk path: the text up to the
closing parenthesis is split on ',' and converted with `map(int, ...)` / `map(float, ...)`.

Python representation of parsed values
    null                         None
    bool / int / float           bool / int / float
    String                       str
    StringName / NodePath        StringName(str) / NodePath(str)
    Array, Array[T](...)         GArray(list)       .elem_type = "T" or None
    Dictionary                   GDict              .items = [(key, value), ...], .key_type, .value_type
    Vector2(...), Color(...)...  Ctor               .name = canonical Godot 4 type name, .args = [numbers]
    ExtResource / SubResource    ExtRes / SubRes    .id (always a str, also for format=2 integer ids)
    Packed*Array                 Packed             .kind = canonical name; .data = list of numbers,
                                                    bytes (PackedByteArray) or list of str (PackedStringArray)
    Object(Class, "p": v, ...)   Obj                .cls, .props = [(name, value), ...]
    anything else                Unknown            .name = constructor name, .text = original text
"""
from __future__ import annotations

import base64
import binascii
import re

__all__ = [
    "ParseError", "StringName", "NodePath", "ExtRes", "SubRes", "Ctor", "GArray", "GDict",
    "Packed", "Obj", "Unknown", "Section", "Parser", "parse_document", "parse_value",
    "decode_text",
]


class ParseError(Exception):
    def __init__(self, msg: str, line: int):
        super().__init__("line %d: %s" % (line, msg))
        self.msg = msg
        self.line = line


class StringName(str):
    __slots__ = ()


class NodePath(str):
    __slots__ = ()


class ExtRes:
    __slots__ = ("id",)

    def __init__(self, id_: str):
        self.id = id_

    def __repr__(self):
        return "ExtRes(%r)" % (self.id,)

    def __eq__(self, o):
        return type(o) is ExtRes and o.id == self.id

    def __hash__(self):
        return hash(("ExtRes", self.id))


class SubRes:
    __slots__ = ("id",)

    def __init__(self, id_: str):
        self.id = id_

    def __repr__(self):
        return "SubRes(%r)" % (self.id,)

    def __eq__(self, o):
        return type(o) is SubRes and o.id == self.id

    def __hash__(self):
        return hash(("SubRes", self.id))


class Ctor:
    """A math-type constructor: Vector2(1, 2), Color(1, 1, 1, 1), Transform2D(...) ..."""
    __slots__ = ("name", "args")

    def __init__(self, name: str, args: list):
        self.name = name
        self.args = args

    def __repr__(self):
        return "%s(%s)" % (self.name, ", ".join(map(repr, self.args)))

    def __eq__(self, o):
        return type(o) is Ctor and o.name == self.name and o.args == self.args


class GArray(list):
    __slots__ = ("elem_type",)

    def __init__(self, items=(), elem_type=None):
        super().__init__(items)
        self.elem_type = elem_type


class GDict:
    __slots__ = ("items", "key_type", "value_type")

    def __init__(self, items, key_type=None, value_type=None):
        self.items = items
        self.key_type = key_type
        self.value_type = value_type

    def __repr__(self):
        return "GDict(%r)" % (self.items,)

    def __eq__(self, o):
        return type(o) is GDict and o.items == self.items

    def get(self, key, default=None):
        for k, v in self.items:
            if k == key:
                return v
        return default


class Packed:
    __slots__ = ("kind", "data")

    def __init__(self, kind: str, data):
        self.kind = kind
        self.data = data

    def __repr__(self):
        return "Packed(%s, %d items)" % (self.kind, len(self.data))

    def __eq__(self, o):
        return type(o) is Packed and o.kind == self.kind and o.data == self.data


class Obj:
    __slots__ = ("cls", "props")

    def __init__(self, cls: str, props: list):
        self.cls = cls
        self.props = props

    def __repr__(self):
        return "Obj(%s, %r)" % (self.cls, self.props)


class Unknown:
    __slots__ = ("name", "text")

    def __init__(self, name: str, text: str):
        self.name = name
        self.text = text

    def __repr__(self):
        return "Unknown(%r)" % (self.text,)


class Section:
    """One `[tag key=value ...]` plus the `key = value` assignments that follow it."""
    __slots__ = ("name", "attrs", "props", "line")

    def __init__(self, name: str, attrs: dict, line: int):
        self.name = name
        self.attrs = attrs      # dict (insertion ordered): header attribute -> value
        self.props = []         # list of (key, value) in file order
        self.line = line


# --------------------------------------------------------------------------------------------
# constructor tables

# numeric (math) types -> (canonical Godot 4 name, expected argument count)
MATH_TYPES = {
    "Vector2": ("Vector2", 2), "Vector2i": ("Vector2i", 2),
    "Vector3": ("Vector3", 3), "Vector3i": ("Vector3i", 3),
    "Vector4": ("Vector4", 4), "Vector4i": ("Vector4i", 4),
    "Rect2": ("Rect2", 4), "Rect2i": ("Rect2i", 4),
    "Transform2D": ("Transform2D", 6), "Matrix32": ("Transform2D", 6),
    "Plane": ("Plane", 4),
    "Quaternion": ("Quaternion", 4), "Quat": ("Quaternion", 4),
    "AABB": ("AABB", 6), "Rect3": ("AABB", 6),
    "Basis": ("Basis", 9), "Matrix3": ("Basis", 9),
    "Transform3D": ("Transform3D", 12), "Transform": ("Transform3D", 12),
    "Projection": ("Projection", 16),
    "Color": ("Color", 4),
}

# packed arrays -> (canonical Godot 4 name, element kind)
PACKED_TYPES = {
    "PackedByteArray": ("PackedByteArray", "byte"),
    "PoolByteArray": ("PackedByteArray", "byte"),
    "ByteArray": ("PackedByteArray", "byte"),
    "PackedInt32Array": ("PackedInt32Array", "int"),
    "PackedIntArray": ("PackedInt32Array", "int"),
    "PoolIntArray": ("PackedInt32Array", "int"),
    "IntArray": ("PackedInt32Array", "int"),
    "PackedInt64Array": ("PackedInt64Array", "int"),
    "PackedFloat32Array": ("PackedFloat32Array", "float"),
    "PackedRealArray": ("PackedFloat32Array", "float"),
    "PoolRealArray": ("PackedFloat32Array", "float"),
    "FloatArray": ("PackedFloat32Array", "float"),
    "PackedFloat64Array": ("PackedFloat64Array", "float"),
    "PackedStringArray": ("PackedStringArray", "string"),
    "PoolStringArray": ("PackedStringArray", "string"),
    "StringArray": ("PackedStringArray", "string"),
    "PackedVector2Array": ("PackedVector2Array", "float"),
    "PoolVector2Array": ("PackedVector2Array", "float"),
    "Vector2Array": ("PackedVector2Array", "float"),
    "PackedVector3Array": ("PackedVector3Array", "float"),
    "PoolVector3Array": ("PackedVector3Array", "float"),
    "Vector3Array": ("PackedVector3Array", "float"),
    "PackedVector4Array": ("PackedVector4Array", "float"),
    "PackedColorArray": ("PackedColorArray", "float"),
    "PoolColorArray": ("PackedColorArray", "float"),
    "ColorArray": ("PackedColorArray", "float"),
}

_WS_RE = re.compile(r"[\x00-\x20]*")
_IDENT_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
_NUM_RE = re.compile(r"-?[0-9]*\.?[0-9]*(?:[eE][-+]?[0-9]*)?")
_HEX_RE = re.compile(r"[0-9A-Fa-f]*")
_STR_RUN_RE = re.compile(r'[^"\\]*')
_BRACKET_RE = re.compile(r'[()\[\]{}"]')
_SURROGATE_RE = re.compile("[\ud800-\udfff]")

_INF = float("inf")
_NAN = float("nan")

_SIMPLE_ESCAPES = {"b": "\b", "t": "\t", "n": "\n", "f": "\f", "r": "\r"}

_DIGITS_DOT = tuple("0123456789.")
_NUM_START = "-0123456789"


def _tonum(s: str):
    """Convert one number token (possibly surrounded by whitespace) to int or float."""
    try:
        return int(s)
    except ValueError:
        pass
    try:
        return float(s)                     # also accepts inf / -inf / nan
    except ValueError:
        t = s.strip()
        if t == "inf_neg":
            return -_INF
        raise


def _tofloat(s: str) -> float:
    try:
        return float(s)
    except ValueError:
        t = s.strip()
        if t == "inf_neg":
            return -_INF
        raise


def decode_text(data: bytes) -> str:
    """Bytes of a Godot text file -> str (UTF-8, BOM dropped, CRLF normalised to LF)."""
    text = data.decode("utf-8-sig")
    if "\r" in text:
        text = text.replace("\r\n", "\n")
    return text


class Parser:
    def __init__(self, text: str):
        self.text = text
        self.n = len(text)
        self.pos = 0

    # ---------------------------------------------------------------- helpers
    def line_at(self, pos: int | None = None) -> int:
        return self.text.count("\n", 0, self.pos if pos is None else pos) + 1

    def error(self, msg: str, pos: int | None = None):
        p = self.pos if pos is None else pos
        snippet = self.text[p:p + 40].replace("\n", "\\n")
        return ParseError("%s (near %r)" % (msg, snippet), self.line_at(p))

    def skip_ws(self) -> str:
        """Skip whitespace and `;` comments; return the next character ('' at EOF)."""
        text = self.text
        pos = _WS_RE.match(text, self.pos).end()
        while pos < self.n and text[pos] == ";":
            nl = text.find("\n", pos)
            pos = self.n if nl < 0 else _WS_RE.match(text, nl).end()
        self.pos = pos
        return text[pos] if pos < self.n else ""

    def expect(self, ch: str):
        if self.skip_ws() != ch:
            raise self.error("expected %r" % ch)
        self.pos += 1

    # ---------------------------------------------------------------- strings
    def parse_string(self) -> str:
        """self.pos is at the opening quote."""
        text = self.text
        start = self.pos + 1
        end = text.find('"', start)
        if end < 0:
            raise self.error("unterminated string")
        if text.find("\\", start, end) < 0:
            self.pos = end + 1
            return text[start:end]
        # slow path: the string contains escapes
        parts = []
        i = start
        n = self.n
        surrogates = False
        while True:
            m = _STR_RUN_RE.match(text, i)
            if m.end() > i:
                parts.append(m.group())
                i = m.end()
            if i >= n:
                raise self.error("unterminated string")
            if text[i] == '"':
                break
            # backslash escape
            i += 1
            if i >= n:
                raise self.error("unterminated string")
            e = text[i]
            i += 1
            simple = _SIMPLE_ESCAPES.get(e)
            if simple is not None:
                parts.append(simple)
            elif e == "u" or e == "U":
                ln = 4 if e == "u" else 6
                hx = text[i:i + ln]
                try:
                    code = int(hx, 16)
                    if len(hx) != ln:
                        raise ValueError
                except ValueError:
                    raise self.error("malformed \\%s escape" % e, i) from None
                i += ln
                if 0xD800 <= code <= 0xDFFF:
                    surrogates = True
                parts.append(chr(code))
            else:
                parts.append(e)            # \" \\ \' and anything else: the character itself
        self.pos = i + 1
        s = "".join(parts)
        if surrogates:
            # join UTF-16 surrogate pairs written as 😀
            s = s.encode("utf-16-le", "surrogatepass").decode("utf-16-le", "surrogatepass")
        return s

    def _skip_string(self, pos: int) -> int:
        """pos at an opening quote; returns the index after the closing quote."""
        text = self.text
        i = pos + 1
        while True:
            i = _STR_RUN_RE.match(text, i).end()
            if i >= self.n:
                raise self.error("unterminated string", pos)
            if text[i] == '"':
                return i + 1
            i += 2

    def _skip_balanced(self, pos: int) -> int:
        """pos at an opening bracket; returns the index after the matching closing bracket."""
        text = self.text
        depth = 0
        i = pos
        while True:
            m = _BRACKET_RE.search(text, i)
            if m is None:
                raise self.error("unbalanced brackets", pos)
            c = m.group()
            if c == '"':
                i = self._skip_string(m.start())
                continue
            i = m.end()
            if c in "([{":
                depth += 1
            else:
                depth -= 1
                if depth == 0:
                    return i

    # ---------------------------------------------------------------- values
    def parse_value(self):
        c = self.skip_ws()
        text = self.text
        pos = self.pos
        if c == '"':
            return self.parse_string()
        if c in _NUM_START and c != "":
            if c == "-" and text[pos + 1:pos + 2] not in _DIGITS_DOT:
                m = _IDENT_RE.match(text, pos + 1)
                word = m.group() if m else ""
                if word == "inf":
                    self.pos = m.end()
                    return -_INF
                if word == "nan":
                    self.pos = m.end()
                    return _NAN
                raise self.error("malformed number")
            m = _NUM_RE.match(text, pos)
            tok = m.group()
            self.pos = m.end()
            try:
                return int(tok)
            except ValueError:
                try:
                    return float(tok)
                except ValueError:
                    raise self.error("malformed number", pos) from None
        if c == "[":
            return self._parse_array()
        if c == "{":
            return self._parse_dict()
        if c == "&" or c == "@":
            if text[pos + 1:pos + 2] != '"':
                raise self.error("expected '\"' after %r" % c)
            self.pos = pos + 1
            return StringName(self.parse_string())
        if c == "^":
            if text[pos + 1:pos + 2] != '"':
                raise self.error("expected '\"' after '^'")
            self.pos = pos + 1
            return NodePath(self.parse_string())
        if c == "#":
            m = _HEX_RE.match(text, pos + 1)
            self.pos = m.end()
            return self._html_color(m.group(), pos)
        m = _IDENT_RE.match(text, pos)
        if m is None:
            if c == "":
                raise self.error("unexpected end of file")
            raise self.error("unexpected character %r" % c)
        ident = m.group()
        self.pos = m.end()
        if ident == "true":
            return True
        if ident == "false":
            return False
        if ident == "null" or ident == "nil":
            return None
        if ident == "inf":
            return _INF
        if ident == "inf_neg":
            return -_INF
        if ident == "nan":
            return _NAN
        return self._parse_construct(ident, pos)

    def _html_color(self, hx: str, pos: int):
        if len(hx) in (3, 4):
            hx = "".join(ch * 2 for ch in hx)
        if len(hx) == 6:
            hx += "ff"
        if len(hx) != 8:
            raise self.error("malformed color", pos)
        return Ctor("Color", [int(hx[i:i + 2], 16) / 255.0 for i in (0, 2, 4, 6)])

    def _parse_array(self) -> GArray:
        self.pos += 1                       # '['
        out = GArray()
        while True:
            c = self.skip_ws()
            if c == "]":
                self.pos += 1
                return out
            if c == ",":
                self.pos += 1
                continue
            if c == "":
                raise self.error("unterminated array")
            out.append(self.parse_value())

    def _parse_dict(self) -> GDict:
        self.pos += 1                       # '{'
        items = []
        while True:
            c = self.skip_ws()
            if c == "}":
                self.pos += 1
                return GDict(items)
            if c == ",":
                self.pos += 1
                continue
            if c == "":
                raise self.error("unterminated dictionary")
            key = self.parse_value()
            self.expect(":")
            items.append((key, self.parse_value()))

    def _number_list(self, conv=_tonum) -> list:
        """self.pos just after '(' of a constructor that only contains numbers."""
        text = self.text
        start = self.pos
        end = text.find(")", start)
        if end < 0:
            raise self.error("missing ')'", start)
        self.pos = end + 1
        inner = text[start:end]
        if not inner or inner.isspace():
            return []
        try:
            if conv is int:
                return list(map(int, inner.split(",")))
            if conv is float:
                return list(map(float, inner.split(",")))
            return [conv(x) for x in inner.split(",")]
        except ValueError:
            pass
        out = []
        for part in inner.split(","):
            if not part or part.isspace():
                continue                    # tolerate a trailing comma
            try:
                v = _tonum(part)
            except ValueError:
                raise self.error("malformed number %r" % part.strip()[:30], start) from None
            if conv is int and type(v) is float and v == v and abs(v) != _INF:
                v = int(v)
            elif conv is float:
                v = float(v)
            out.append(v)
        return out

    def _parse_construct(self, ident: str, start: int):
        text = self.text
        c = self.skip_ws()

        if c == "[" and (ident == "Array" or ident == "Dictionary"):
            tend = self._skip_balanced(self.pos)
            type_text = text[self.pos + 1:tend - 1].strip()
            self.pos = tend
            self.expect("(")
            inner = self.parse_value()
            self.expect(")")
            if ident == "Array":
                if type(inner) is not GArray:
                    raise self.error("typed Array needs an array literal", start)
                inner.elem_type = type_text
                return inner
            if type(inner) is not GDict:
                raise self.error("typed Dictionary needs a dictionary literal", start)
            # split "K, V" at the top-level comma
            depth = 0
            split = -1
            for i, ch in enumerate(type_text):
                if ch in "([":
                    depth += 1
                elif ch in ")]":
                    depth -= 1
                elif ch == "," and depth == 0:
                    split = i
                    break
            if split >= 0:
                inner.key_type = type_text[:split].strip()
                inner.value_type = type_text[split + 1:].strip()
            else:
                inner.key_type = type_text
            return inner

        if c != "(":
            raise self.error("unexpected identifier %r" % ident, start)
        self.pos += 1                       # '('

        math = MATH_TYPES.get(ident)
        if math is not None:
            return Ctor(math[0], self._number_list())

        packed = PACKED_TYPES.get(ident)
        if packed is not None:
            kind, elem = packed
            if elem == "int":
                return Packed(kind, self._number_list(int))
            if elem == "float":
                return Packed(kind, self._number_list(float))
            if elem == "byte":
                if self.skip_ws() == '"':   # format=4: base64 string
                    b64 = self.parse_string()
                    self.expect(")")
                    try:
                        return Packed(kind, base64.b64decode(b64, validate=True))
                    except (binascii.Error, ValueError):
                        raise self.error("malformed base64 in PackedByteArray", start) from None
                nums = self._number_list(int)
                try:
                    return Packed(kind, bytes(nums))
                except ValueError:
                    return Packed(kind, bytes(v & 0xFF for v in nums))
            # strings
            items = []
            while True:
                ch = self.skip_ws()
                if ch == ")":
                    self.pos += 1
                    return Packed(kind, items)
                if ch == ",":
                    self.pos += 1
                    continue
                if ch == "":
                    raise self.error("unterminated PackedStringArray", start)
                v = self.parse_value()
                if not isinstance(v, str):
                    raise self.error("PackedStringArray element is not a string", start)
                items.append(str(v))

        if ident == "ExtResource" or ident == "SubResource":
            v = self.parse_value()
            self.expect(")")
            if type(v) is bool or not isinstance(v, (str, int)):
                raise self.error("%s id must be a string or an integer" % ident, start)
            return ExtRes(str(v)) if ident == "ExtResource" else SubRes(str(v))

        if ident == "NodePath":
            v = self.parse_value()
            self.expect(")")
            if not isinstance(v, str):
                raise self.error("NodePath needs a string", start)
            return NodePath(v)

        if ident == "StringName":
            v = self.parse_value()
            self.expect(")")
            if not isinstance(v, str):
                raise self.error("StringName needs a string", start)
            return StringName(v)

        if ident == "Object":
            if self.skip_ws() == ")":
                raise self.error("Object() without a class name", start)
            m = _IDENT_RE.match(text, self.pos)
            if m is None:
                raise self.error("expected a class name in Object()")
            cls = m.group()
            self.pos = m.end()
            props = []
            while True:
                ch = self.skip_ws()
                if ch == ")":
                    self.pos += 1
                    return Obj(cls, props)
                if ch == ",":
                    self.pos += 1
                    continue
                if ch == "":
                    raise self.error("unterminated Object()", start)
                key = self.parse_value()
                if not isinstance(key, str):
                    raise self.error("Object() property name is not a string", start)
                self.expect(":")
                props.append((str(key), self.parse_value()))

        # unrecognised constructor (RID(), Callable(), Signal(), Resource("..."), ...)
        end = self._skip_balanced(self.pos - 1)
        self.pos = end
        return Unknown(ident, text[start:end])

    # ---------------------------------------------------------------- tags / documents
    def parse_tag(self, simple: bool = False) -> Section:
        """self.pos at '['."""
        text = self.text
        line = self.line_at()
        start = self.pos
        self.pos += 1
        if simple:
            # ConfigFile section: everything up to the first unescaped ']'
            i = self.pos
            while True:
                j = text.find("]", i)
                if j < 0:
                    raise self.error("unterminated section header", start)
                if j > self.pos and text[j - 1] == "\\":
                    i = j + 1
                    continue
                break
            name = text[self.pos:j].strip()
            self.pos = j + 1
            return Section(name, {}, line)
        self.skip_ws()
        m = _IDENT_RE.match(text, self.pos)
        if m is None:
            raise self.error("expected a tag name", start)
        name = m.group()
        self.pos = m.end()
        attrs = {}
        parsing_name = True
        while True:
            c = self.skip_ws()
            if c == "]":
                self.pos += 1
                return Section(name, attrs, line)
            if c == "":
                raise self.error("unterminated tag", start)
            if parsing_name and (c == "." or c == ":"):
                self.pos += 1
                self.skip_ws()
                m = _IDENT_RE.match(text, self.pos)
                if m is None:
                    raise self.error("expected an identifier in the tag name")
                name += c + m.group()
                self.pos = m.end()
                continue
            parsing_name = False
            m = _IDENT_RE.match(text, self.pos)
            if m is None:
                raise self.error("expected an attribute name in [%s]" % name)
            key = m.group()
            self.pos = m.end()
            self.expect("=")
            attrs[key] = self.parse_value()

    def parse_document(self, simple_tags: bool = False):
        """Returns (preamble, sections): the assignments before the first tag, and every tag."""
        text = self.text
        preamble: list = []
        sections: list = []
        target = preamble
        while True:
            c = self.skip_ws()
            if c == "":
                return preamble, sections
            if c == "[":
                sec = self.parse_tag(simple_tags)
                sections.append(sec)
                target = sec.props
                continue
            if c == '"':
                key = self.parse_string()
                self.expect("=")
            else:
                eq = text.find("=", self.pos)
                if eq < 0:
                    raise self.error("expected 'key = value'")
                key = text[self.pos:eq].strip()
                if " " in key or not key.isprintable():
                    # Godot drops every character <= 32 from the key
                    key = "".join(ch for ch in key if ch > " ")
                if not key:
                    raise self.error("missing property name before '='")
                self.pos = eq + 1
            target.append((key, self.parse_value()))


def parse_document(text: str, simple_tags: bool = False):
    return Parser(text).parse_document(simple_tags)


def parse_value(text: str):
    p = Parser(text)
    v = p.parse_value()
    if p.skip_ws() != "":
        raise p.error("trailing characters after value")
    return v
