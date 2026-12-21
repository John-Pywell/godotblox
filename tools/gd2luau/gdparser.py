"""GDScript 4 lexer + parser producing a small AST (plain Python objects).

Covers the language as games use it:
classes (file-level), signals, enums, consts, vars with annotations, functions, lambdas,
if/elif/else, while, for, match, return/break/continue/pass, await, ternaries, `is`/`as`/`in`,
node path sugar (`$A/B`, `%Name`), string prefixes, typed declarations.
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field
from typing import Any, List, Optional


class GDSyntaxError(Exception):
    def __init__(self, msg, line=0, path=""):
        super().__init__(f"{path}:{line}: {msg}")
        self.line = line
        self.path = path


# --------------------------------------------------------------------------------------------
# Lexer
# --------------------------------------------------------------------------------------------
@dataclass
class Tok:
    kind: str  # NAME NUM STR OP NL INDENT DEDENT EOF ANNOT NODEPATH
    val: Any
    line: int
    extra: Any = None


OPS3 = ("<<=", ">>=", "**=", "...")
OPS2 = (":=", "->", "==", "!=", "<=", ">=", "&&", "||", "<<", ">>", "**", "+=", "-=", "*=", "/=", "%=",
        "&=", "|=", "^=", "..")
OPS1 = "+-*/%<>=!&|^~()[]{}.,:;@$?"

ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "a": "\a", "b": "\b", "f": "\f", "v": "\v", "\\": "\\",
           '"': '"', "'": "'", "0": "\0"}

NAME_RE = re.compile(r"[A-Za-z_\u0080-￿][A-Za-z_0-9\u0080-￿]*")
NUM_RE = re.compile(
    r"0[xX][0-9a-fA-F_]+|0[bB][01_]+|(?:[0-9][0-9_]*\.?[0-9_]*(?:[eE][+-]?[0-9_]+)?|\.[0-9][0-9_]*(?:[eE][+-]?[0-9_]+)?)")
NODEPATH_RE = re.compile(r"[A-Za-z0-9_%]+(?:/[A-Za-z0-9_%]+)*")


def tokenize(src: str, path: str = "") -> List[Tok]:
    """Tokens with NL / INDENT / DEDENT for the statement structure.

    Inside brackets line breaks do not count, except in the block of a multi-line lambda: a
    `func ...:` that ends its line inside brackets opens a block whose lines are indented
    statements again. That block ends at the first line indented no deeper than the line of
    its `func`, at the bracket that encloses the lambda, or at a comma beside the lambda.
    """
    src = src.replace("\r\n", "\n").replace("\r", "\n")
    if src.startswith("\ufeff"):
        src = src[1:]
    toks: List[Tok] = []
    i, n = 0, len(src)
    line = 1
    depth = 0  # bracket nesting
    indents = [0]
    at_line_start = True
    # Lambda blocks inside brackets: [bracket depth of the block, indentation stack]; the first
    # indentation is that of the line of the lambda's `func`.
    frames: List[list] = []
    # Lambdas inside brackets whose header `:` has not come yet: (bracket depth, indentation)
    pending: List[tuple] = []

    def err(msg):
        raise GDSyntaxError(msg, line, path)

    def statement_depth():
        return frames[-1][0] if frames else 0

    def line_indent(pos):
        start = src.rfind("\n", 0, pos) + 1
        k = start
        while k < n and src[k] in " \t":
            k += 1
        return k - start

    def close_frame():
        frame = frames.pop()
        if toks and toks[-1].kind not in ("NL", "INDENT", "DEDENT"):
            toks.append(Tok("NL", None, line))
        for _ in range(len(frame[1]) - 1):
            toks.append(Tok("DEDENT", None, line))

    while i < n:
        if at_line_start and depth == statement_depth():
            # measure indentation
            j = i
            width = 0
            while j < n and src[j] in " \t":
                width += 1
                j += 1
            if j >= n:
                i = j
                break
            c = src[j]
            if c == "\n":
                i = j + 1
                line += 1
                continue
            if c == "#":
                while j < n and src[j] != "\n":
                    j += 1
                i = j
                continue
            stack = frames[-1][1] if frames else indents
            if width > stack[-1]:
                stack.append(width)
                toks.append(Tok("INDENT", None, line))
            else:
                while width < stack[-1] and (len(stack) > 1 or not frames):
                    stack.pop()
                    toks.append(Tok("DEDENT", None, line))
                if frames and len(stack) == 1:
                    frames.pop()  # the line is back at the lambda's level: its block is over
                elif width != stack[-1]:
                    # inconsistent dedent: treat as the enclosing level
                    stack.append(width)
                    toks.append(Tok("INDENT", None, line))
            i = j
            at_line_start = False
            continue

        c = src[i]
        if c == "\n":
            line += 1
            i += 1
            if depth == statement_depth():
                if toks and toks[-1].kind not in ("NL", "INDENT", "DEDENT"):
                    toks.append(Tok("NL", None, line - 1))
                at_line_start = True
            continue
        if c in " \t":
            i += 1
            continue
        if c == "#":
            while i < n and src[i] != "\n":
                i += 1
            continue
        if c == "\\" and i + 1 < n and src[i + 1] == "\n":
            i += 2
            line += 1
            continue
        # strings (with optional prefix r & ^)
        prefix = ""
        j = i
        if c in "r&^" and j + 1 < n and src[j + 1] in "\"'":
            prefix = c
            j += 1
        if src[j] in "\"'":
            q = src[j]
            triple = src.startswith(q * 3, j)
            j += 3 if triple else 1
            buf = []
            start_line = line
            while True:
                if j >= n:
                    err("unterminated string")
                ch = src[j]
                if triple:
                    if src.startswith(q * 3, j):
                        j += 3
                        break
                elif ch == q:
                    j += 1
                    break
                if ch == "\n":
                    line += 1
                if ch == "\\" and prefix != "r":
                    j += 1
                    e = src[j]
                    if e == "\n":
                        line += 1
                        j += 1
                        continue
                    if e == "u":
                        buf.append(chr(int(src[j + 1:j + 5], 16)))
                        j += 5
                        continue
                    if e == "U":
                        buf.append(chr(int(src[j + 1:j + 7], 16)))
                        j += 7
                        continue
                    buf.append(ESCAPES.get(e, "\\" + e))
                    j += 1
                    continue
                buf.append(ch)
                j += 1
            toks.append(Tok("STR", "".join(buf), start_line, prefix))
            i = j
            continue
        if c == "$" or (c == "%" and _unique_name_start(src, i, toks)):
            # node path sugar
            j = i + 1
            if j < n and src[j] in "\"'":
                q = src[j]
                k = src.index(q, j + 1)
                p = src[j + 1:k]
                j = k + 1
            else:
                m = NODEPATH_RE.match(src, j)
                if not m:
                    err("bad node path")
                p = m.group(0)
                j = m.end()
            if c == "%":
                p = "%" + p
            toks.append(Tok("NODEPATH", p, line))
            i = j
            continue
        if c == "@":
            m = NAME_RE.match(src, i + 1)
            if m:
                toks.append(Tok("ANNOT", m.group(0), line))
                i = m.end()
                continue
        m = NUM_RE.match(src, i)
        if m and (c.isdigit() or (c == "." and i + 1 < n and src[i + 1].isdigit())):
            text = m.group(0)
            # `1.` followed by a name is attribute access on an int (e.g. `1.0` fine, `x.1` n/a)
            if text.endswith(".") and m.end() < n and (src[m.end()].isalpha() or src[m.end()] == "_"):
                text = text[:-1]
            toks.append(Tok("NUM", text.replace("_", ""), line))
            i += len(text)
            continue
        m = NAME_RE.match(src, i)
        if m:
            word = m.group(0)
            if word == "func" and depth > statement_depth() and not (toks and toks[-1].kind == "OP" and toks[-1].val == "."):
                pending.append((depth, line_indent(i)))
            toks.append(Tok("NAME", word, line))
            i = m.end()
            continue
        three, two = src[i:i + 3], src[i:i + 2]
        if three in OPS3:
            toks.append(Tok("OP", three, line))
            i += 3
            continue
        if two in OPS2:
            toks.append(Tok("OP", two, line))
            i += 2
            continue
        if c in OPS1:
            if c in "([{":
                depth += 1
            elif c in ")]}":
                if frames and depth == frames[-1][0]:
                    close_frame()
                depth -= 1
                while pending and pending[-1][0] > depth:
                    pending.pop()
            elif c == "," and frames and depth == frames[-1][0]:
                close_frame()
            elif c == ":" and pending and pending[-1][0] == depth:
                _, outer = pending.pop()
                j = i + 1
                while j < n and src[j] in " \t":
                    j += 1
                if j >= n or src[j] in "\n#":
                    frames.append([depth, [outer]])
            toks.append(Tok("OP", c, line))
            i += 1
            continue
        err(f"unexpected character {c!r}")

    while frames:
        close_frame()
    if toks and toks[-1].kind != "NL":
        toks.append(Tok("NL", None, line))
    while len(indents) > 1:
        indents.pop()
        toks.append(Tok("DEDENT", None, line))
    toks.append(Tok("EOF", None, line))
    return toks


def _unique_name_start(src, i, toks):
    """`%Name` unique-node sugar vs the modulo operator."""
    if i + 1 >= len(src) or not (src[i + 1].isalpha() or src[i + 1] == "_"):
        return False
    if not toks:
        return True
    p = toks[-1]
    if p.kind in ("NUM", "STR", "NAME", "NODEPATH"):
        return p.kind == "NAME" and p.val in ("return", "in", "and", "or", "not", "if", "else", "elif", "await")
    if p.kind == "OP" and p.val in (")", "]", "}"):
        return False
    return True


# --------------------------------------------------------------------------------------------
# AST
# --------------------------------------------------------------------------------------------
@dataclass
class Node:
    line: int = 0


@dataclass
class TypeRef(Node):
    name: str = ""          # "int", "Vector2", "Array", "Enemy", "Items.Kind" ...
    args: List["TypeRef"] = field(default_factory=list)


@dataclass
class Param(Node):
    name: str = ""
    type: Optional[TypeRef] = None
    default: Any = None
    infer: bool = False


# expressions
@dataclass
class Num(Node):
    text: str = "0"
    is_float: bool = False


@dataclass
class Str(Node):
    value: str = ""
    prefix: str = ""


@dataclass
class Bool(Node):
    value: bool = False


@dataclass
class Null(Node):
    pass


@dataclass
class Name(Node):
    id: str = ""


@dataclass
class SelfExpr(Node):
    pass


@dataclass
class SuperExpr(Node):
    pass


@dataclass
class Attr(Node):
    obj: Any = None
    name: str = ""


@dataclass
class Index(Node):
    obj: Any = None
    index: Any = None


@dataclass
class Call(Node):
    func: Any = None
    args: List[Any] = field(default_factory=list)


@dataclass
class Unary(Node):
    op: str = ""
    operand: Any = None


@dataclass
class Binary(Node):
    op: str = ""
    left: Any = None
    right: Any = None


@dataclass
class Ternary(Node):
    cond: Any = None
    a: Any = None
    b: Any = None


@dataclass
class ArrayLit(Node):
    items: List[Any] = field(default_factory=list)


@dataclass
class DictLit(Node):
    items: List[Any] = field(default_factory=list)  # (key expr, value expr)


@dataclass
class Lambda(Node):
    params: List[Param] = field(default_factory=list)
    body: List[Any] = field(default_factory=list)
    name: str = ""


@dataclass
class Await(Node):
    expr: Any = None


@dataclass
class NodePath(Node):
    path: str = ""


@dataclass
class IsExpr(Node):
    expr: Any = None
    type: Optional[TypeRef] = None
    negated: bool = False


@dataclass
class AsExpr(Node):
    expr: Any = None
    type: Optional[TypeRef] = None


# statements
@dataclass
class VarStmt(Node):
    name: str = ""
    type: Optional[TypeRef] = None
    value: Any = None
    infer: bool = False


@dataclass
class Assign(Node):
    target: Any = None
    op: str = "="
    value: Any = None


@dataclass
class ExprStmt(Node):
    expr: Any = None


@dataclass
class If(Node):
    branches: List[Any] = field(default_factory=list)  # (cond, body)
    orelse: Optional[List[Any]] = None


@dataclass
class While(Node):
    cond: Any = None
    body: List[Any] = field(default_factory=list)


@dataclass
class For(Node):
    var: str = ""
    iter: Any = None
    body: List[Any] = field(default_factory=list)
    var_type: Optional[TypeRef] = None


@dataclass
class MatchBranch(Node):
    patterns: List[Any] = field(default_factory=list)
    guard: Any = None
    body: List[Any] = field(default_factory=list)


@dataclass
class Match(Node):
    expr: Any = None
    branches: List[MatchBranch] = field(default_factory=list)


@dataclass
class Return(Node):
    value: Any = None


@dataclass
class Break(Node):
    pass


@dataclass
class Continue(Node):
    pass


@dataclass
class Pass(Node):
    pass


@dataclass
class Assert(Node):
    cond: Any = None
    msg: Any = None


# match patterns
@dataclass
class PatWildcard(Node):
    pass


@dataclass
class PatBind(Node):
    name: str = ""


@dataclass
class PatExpr(Node):
    expr: Any = None


@dataclass
class PatArray(Node):
    items: List[Any] = field(default_factory=list)
    open: bool = False


@dataclass
class PatDict(Node):
    items: List[Any] = field(default_factory=list)  # (key expr, pattern|None)
    open: bool = False


# members
@dataclass
class SignalDecl(Node):
    name: str = ""
    params: List[Param] = field(default_factory=list)


@dataclass
class EnumDecl(Node):
    name: Optional[str] = None
    items: List[Any] = field(default_factory=list)  # (name, expr|None)


@dataclass
class ConstDecl(Node):
    name: str = ""
    type: Optional[TypeRef] = None
    value: Any = None
    infer: bool = False


@dataclass
class Accessor(Node):
    func: Optional[str] = None      # `set = func` / `get = func`
    param: Optional[Param] = None   # the value parameter of an inline setter
    body: Optional[List[Any]] = None
    decl: Any = None                # the function an inline accessor is written as


@dataclass
class VarDecl(Node):
    name: str = ""
    type: Optional[TypeRef] = None
    value: Any = None
    infer: bool = False
    export: bool = False
    onready: bool = False
    static: bool = False
    setter: Optional[Accessor] = None
    getter: Optional[Accessor] = None
    annotations: List[Any] = field(default_factory=list)


@dataclass
class FuncDecl(Node):
    name: str = ""
    params: List[Param] = field(default_factory=list)
    rettype: Optional[TypeRef] = None
    body: List[Any] = field(default_factory=list)
    static: bool = False
    is_coroutine: bool = False
    annotations: List[Any] = field(default_factory=list)  # (name, argument expressions)


@dataclass
class ClassDecl(Node):
    name: Optional[str] = None
    extends: Optional[str] = None      # identifier (possibly dotted) or res:// path
    tool: bool = False
    members: List[Any] = field(default_factory=list)
    inner: List["ClassDecl"] = field(default_factory=list)
    path: str = ""


# --------------------------------------------------------------------------------------------
# Parser
# --------------------------------------------------------------------------------------------
ASSIGN_OPS = {"=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>=", "**="}


class Parser:
    def __init__(self, toks: List[Tok], path: str = ""):
        self.toks = toks
        self.i = 0
        self.path = path
        self.await_flag = [False]

    # token helpers
    @property
    def tok(self) -> Tok:
        return self.toks[self.i]

    def peek(self, k=1) -> Tok:
        return self.toks[min(self.i + k, len(self.toks) - 1)]

    def err(self, msg):
        raise GDSyntaxError(msg + f" (got {self.tok.kind} {self.tok.val!r})", self.tok.line, self.path)

    def at_op(self, v) -> bool:
        t = self.tok
        return t.kind == "OP" and t.val == v

    def at_name(self, v=None) -> bool:
        t = self.tok
        return t.kind == "NAME" and (v is None or t.val == v)

    def accept_op(self, v) -> bool:
        if self.at_op(v):
            self.i += 1
            return True
        return False

    def accept_name(self, v) -> bool:
        if self.at_name(v):
            self.i += 1
            return True
        return False

    def expect_op(self, v):
        if not self.accept_op(v):
            self.err(f"expected '{v}'")

    def expect_name(self) -> str:
        if self.tok.kind != "NAME":
            self.err("expected identifier")
        v = self.tok.val
        self.i += 1
        return v

    def skip_nl(self):
        while self.tok.kind == "NL" or self.at_op(";"):
            self.i += 1

    def end_stmt(self):
        if self.tok.kind == "NL" or self.at_op(";"):
            self.i += 1
        elif self.tok.kind in ("EOF", "DEDENT"):
            pass
        else:
            self.err("expected end of statement")

    # ---------------------------------------------------------------- file / class level
    def parse_file(self) -> ClassDecl:
        cls = ClassDecl(line=1, path=self.path)
        self.parse_class_body(cls, top=True)
        if self.tok.kind != "EOF":
            self.err("unexpected token at top level")
        return cls

    def parse_class_body(self, cls: ClassDecl, top: bool):
        pending_annots: List[Any] = []
        while True:
            self.skip_nl()
            t = self.tok
            if t.kind == "EOF":
                break
            if t.kind == "DEDENT":
                if top:
                    self.i += 1
                    continue
                break
            if t.kind == "INDENT":
                # stray indentation at class level (e.g. after a docstring) – ignore
                self.i += 1
                continue
            if t.kind == "ANNOT":
                name = t.val
                self.i += 1
                args = []
                if self.at_op("("):
                    self.i += 1
                    args = self.parse_args(")")
                if name == "tool":
                    cls.tool = True
                else:
                    pending_annots.append((name, args))
                continue
            if t.kind == "STR":
                self.i += 1  # docstring
                self.end_stmt()
                continue
            if t.kind != "NAME":
                self.err("unexpected token in class body")
            kw = t.val
            if kw == "class_name":
                self.i += 1
                cls.name = self.expect_name()
                if self.accept_name("extends"):
                    cls.extends = self.parse_extends()
                self.end_stmt()
            elif kw == "extends":
                self.i += 1
                cls.extends = self.parse_extends()
                self.end_stmt()
            elif kw == "signal":
                self.i += 1
                line = t.line
                name = self.expect_name()
                params = []
                if self.accept_op("("):
                    params = self.parse_params()
                self.end_stmt()
                cls.members.append(SignalDecl(line=line, name=name, params=params))
            elif kw == "enum":
                cls.members.append(self.parse_enum())
            elif kw == "const":
                self.i += 1
                line = t.line
                name = self.expect_name()
                typ, infer, value = self.parse_decl_tail()
                self.end_stmt()
                cls.members.append(ConstDecl(line=line, name=name, type=typ, value=value, infer=infer))
            elif kw in ("var", "static") and (kw == "var" or self.peek().val == "var"):
                static = False
                if kw == "static":
                    static = True
                    self.i += 1
                self.i += 1
                line = t.line
                name = self.expect_name()
                typ, infer, value = self.parse_decl_tail(allow_accessors=True)
                d = VarDecl(line=line, name=name, type=typ, value=value, infer=infer, static=static,
                            annotations=pending_annots)
                for a, _ in pending_annots:
                    if a.startswith("export"):
                        d.export = True
                    elif a == "onready":
                        d.onready = True
                pending_annots = []
                if self.accept_op(":"):
                    self.parse_accessors(d)
                else:
                    self.end_stmt()
                cls.members.append(d)
            elif kw == "func" or (kw == "static" and self.peek().val == "func"):
                static = False
                if kw == "static":
                    static = True
                    self.i += 1
                f = self.parse_func(static)
                f.annotations = pending_annots
                pending_annots = []
                cls.members.append(f)
            elif kw == "class":
                self.i += 1
                inner = ClassDecl(line=t.line, path=self.path)
                inner.name = self.expect_name()
                if self.accept_name("extends"):
                    inner.extends = self.parse_extends()
                self.expect_op(":")
                self.skip_nl()
                if self.tok.kind != "INDENT":
                    self.err("expected indented class body")
                self.i += 1
                self.parse_class_body(inner, top=False)
                if self.tok.kind == "DEDENT":
                    self.i += 1
                cls.inner.append(inner)
            elif kw == "pass":
                self.i += 1
                self.end_stmt()
            else:
                self.err(f"unexpected '{kw}' in class body")

    def parse_accessors(self, d: VarDecl):
        """`set(value): ...`, `get: ...`, `set = name`, `get = name` after `var x...:`, inline
        (comma separated) or as an indented block."""
        def one():
            line = self.tok.line
            kind = self.expect_name()
            if kind not in ("set", "get"):
                self.err("expected 'set' or 'get'")
            if self.accept_op("="):
                acc = Accessor(line=line, func=self.expect_name())
            else:
                param = None
                if self.accept_op("("):
                    params = self.parse_params()
                    if kind == "set":
                        if len(params) != 1:
                            raise GDSyntaxError("a setter takes one parameter", line, self.path)
                        param = params[0]
                self.expect_op(":")
                self.await_flag.append(False)
                body = self.parse_block()
                self.await_flag.pop()
                acc = Accessor(line=line, param=param, body=body)
            if kind == "set":
                d.setter = acc
            else:
                d.getter = acc

        if self.tok.kind == "NL":
            self.i += 1
            while self.tok.kind == "NL":
                self.i += 1
            if self.tok.kind != "INDENT":
                self.err("expected an indented block of 'set' and 'get'")
            self.i += 1
            while self.tok.kind not in ("DEDENT", "EOF"):
                if self.tok.kind == "NL" or self.at_op(","):
                    self.i += 1
                    continue
                one()
            if self.tok.kind == "DEDENT":
                self.i += 1
            return
        one()
        while self.accept_op(","):
            one()
        self.end_stmt()

    def parse_extends(self) -> str:
        if self.tok.kind == "STR":
            v = self.tok.val
            self.i += 1
            return v
        name = self.expect_name()
        while self.accept_op("."):
            name += "." + self.expect_name()
        return name

    def parse_enum(self) -> EnumDecl:
        line = self.tok.line
        self.i += 1
        name = None
        if self.tok.kind == "NAME":
            name = self.expect_name()
        self.expect_op("{")
        items = []
        while not self.at_op("}"):
            n = self.expect_name()
            v = None
            if self.accept_op("="):
                v = self.parse_expr()
            items.append((n, v))
            if not self.accept_op(","):
                break
        self.expect_op("}")
        self.end_stmt()
        return EnumDecl(line=line, name=name, items=items)

    def parse_type(self) -> TypeRef:
        line = self.tok.line
        name = self.expect_name()
        while self.accept_op("."):
            name += "." + self.expect_name()
        args = []
        if self.accept_op("["):
            while not self.at_op("]"):
                args.append(self.parse_type())
                if not self.accept_op(","):
                    break
            self.expect_op("]")
        return TypeRef(line=line, name=name, args=args)

    def parse_decl_tail(self, allow_accessors=False):
        """After the name of a var/const: [: Type] [= expr] | := expr"""
        typ, infer, value = None, False, None
        if self.accept_op(":="):
            infer = True
            value = self.parse_expr()
        else:
            if self.at_op(":") and not (allow_accessors and self.peek().kind == "NL"):
                self.i += 1
                if self.at_op("="):
                    self.i += 1
                    infer = True
                    value = self.parse_expr()
                    return typ, infer, value
                typ = self.parse_type()
            if self.accept_op("="):
                value = self.parse_expr()
        return typ, infer, value

    def parse_params(self) -> List[Param]:
        params = []
        while not self.at_op(")"):
            line = self.tok.line
            name = self.expect_name()
            typ, infer, default = None, False, None
            if self.accept_op(":="):
                infer = True
                default = self.parse_expr()
            else:
                if self.accept_op(":"):
                    if self.accept_op("="):
                        infer = True
                        default = self.parse_expr()
                    else:
                        typ = self.parse_type()
                if default is None and self.accept_op("="):
                    default = self.parse_expr()
            params.append(Param(line=line, name=name, type=typ, default=default, infer=infer))
            if not self.accept_op(","):
                break
        self.expect_op(")")
        return params

    def parse_func(self, static: bool) -> FuncDecl:
        line = self.tok.line
        self.i += 1  # func
        name = self.expect_name()
        self.expect_op("(")
        params = self.parse_params()
        rettype = None
        if self.accept_op("->"):
            rettype = self.parse_type()
        self.expect_op(":")
        self.await_flag.append(False)
        body = self.parse_block()
        is_co = self.await_flag.pop()
        return FuncDecl(line=line, name=name, params=params, rettype=rettype, body=body, static=static,
                        is_coroutine=is_co)

    # ---------------------------------------------------------------- statements
    def parse_block(self) -> List[Any]:
        """Body after ':' — either an indented block or simple statements on the same line."""
        if self.tok.kind == "NL":
            self.i += 1
            # tolerate blank lines
            while self.tok.kind == "NL":
                self.i += 1
            if self.tok.kind != "INDENT":
                self.err("expected indented block")
            self.i += 1
            stmts = []
            while self.tok.kind not in ("DEDENT", "EOF"):
                if self.tok.kind == "NL" or self.at_op(";"):
                    self.i += 1
                    continue
                if self.tok.kind == "INDENT":
                    # over-indented continuation; flatten
                    self.i += 1
                    depth = 1
                    while depth > 0 and self.tok.kind != "EOF":
                        if self.tok.kind == "DEDENT":
                            depth -= 1
                            self.i += 1
                            continue
                        if self.tok.kind == "INDENT":
                            depth += 1
                            self.i += 1
                            continue
                        if self.tok.kind == "NL":
                            self.i += 1
                            continue
                        stmts.append(self.parse_stmt())
                    continue
                stmts.append(self.parse_stmt())
            if self.tok.kind == "DEDENT":
                self.i += 1
            return stmts
        # inline
        stmts = [self.parse_stmt(inline=True)]
        while self.at_op(";"):
            self.i += 1
            if self.tok.kind in ("NL", "EOF", "DEDENT"):
                break
            stmts.append(self.parse_stmt(inline=True))
        if self.tok.kind == "NL":
            self.i += 1
        return stmts

    def parse_stmt(self, inline=False):
        t = self.tok
        line = t.line
        if t.kind == "NAME":
            kw = t.val
            if kw == "var":
                self.i += 1
                name = self.expect_name()
                typ, infer, value = self.parse_decl_tail()
                if not inline:
                    self.end_stmt()
                return VarStmt(line=line, name=name, type=typ, value=value, infer=infer)
            if kw == "const":
                self.i += 1
                name = self.expect_name()
                typ, infer, value = self.parse_decl_tail()
                if not inline:
                    self.end_stmt()
                return VarStmt(line=line, name=name, type=typ, value=value, infer=True)
            if kw == "if":
                return self.parse_if()
            if kw == "while":
                self.i += 1
                cond = self.parse_expr()
                self.expect_op(":")
                body = self.parse_block()
                return While(line=line, cond=cond, body=body)
            if kw == "for":
                self.i += 1
                var = self.expect_name()
                vt = None
                if self.accept_op(":"):
                    vt = self.parse_type()
                if not self.accept_name("in"):
                    self.err("expected 'in'")
                it = self.parse_expr()
                self.expect_op(":")
                body = self.parse_block()
                return For(line=line, var=var, iter=it, body=body, var_type=vt)
            if kw == "match":
                return self.parse_match()
            if kw == "return":
                self.i += 1
                value = None
                if self.tok.kind not in ("NL", "EOF", "DEDENT") and not self.at_op(";"):
                    value = self.parse_expr()
                if not inline:
                    self.end_stmt()
                return Return(line=line, value=value)
            if kw == "break":
                self.i += 1
                if not inline:
                    self.end_stmt()
                return Break(line=line)
            if kw == "continue":
                self.i += 1
                if not inline:
                    self.end_stmt()
                return Continue(line=line)
            if kw == "pass":
                self.i += 1
                if not inline:
                    self.end_stmt()
                return Pass(line=line)
            if kw == "breakpoint":
                self.i += 1
                if not inline:
                    self.end_stmt()
                return Pass(line=line)
            if kw == "assert":
                self.i += 1
                self.expect_op("(")
                args = self.parse_args(")")
                if not inline:
                    self.end_stmt()
                return Assert(line=line, cond=args[0] if args else None, msg=args[1] if len(args) > 1 else None)
        if t.kind == "ANNOT":
            # e.g. @warning_ignore("...") before a statement
            self.i += 1
            if self.at_op("("):
                self.i += 1
                self.parse_args(")")
            if self.tok.kind == "NL":
                self.i += 1
            return self.parse_stmt(inline)
        expr = self.parse_expr()
        if self.tok.kind == "OP" and self.tok.val in ASSIGN_OPS:
            op = self.tok.val
            self.i += 1
            value = self.parse_expr()
            if not inline:
                self.end_stmt()
            return Assign(line=line, target=expr, op=op, value=value)
        if not inline:
            self.end_stmt()
        return ExprStmt(line=line, expr=expr)

    def parse_if(self) -> If:
        line = self.tok.line
        self.i += 1
        node = If(line=line)
        cond = self.parse_expr()
        self.expect_op(":")
        node.branches.append((cond, self.parse_block()))
        while True:
            # elif / else may follow after NL(s)
            save = self.i
            while self.tok.kind == "NL":
                self.i += 1
            if self.at_name("elif"):
                self.i += 1
                cond = self.parse_expr()
                self.expect_op(":")
                node.branches.append((cond, self.parse_block()))
            elif self.at_name("else"):
                self.i += 1
                self.expect_op(":")
                node.orelse = self.parse_block()
                break
            else:
                self.i = save
                break
        return node

    def parse_match(self) -> Match:
        line = self.tok.line
        self.i += 1
        expr = self.parse_expr()
        self.expect_op(":")
        node = Match(line=line, expr=expr)
        while self.tok.kind == "NL":
            self.i += 1
        if self.tok.kind != "INDENT":
            self.err("expected match body")
        self.i += 1
        while self.tok.kind not in ("DEDENT", "EOF"):
            if self.tok.kind == "NL":
                self.i += 1
                continue
            bline = self.tok.line
            patterns = [self.parse_pattern()]
            while self.accept_op(","):
                patterns.append(self.parse_pattern())
            guard = None
            if self.accept_name("when"):
                guard = self.parse_expr()
            self.expect_op(":")
            body = self.parse_block()
            node.branches.append(MatchBranch(line=bline, patterns=patterns, guard=guard, body=body))
        if self.tok.kind == "DEDENT":
            self.i += 1
        return node

    def parse_pattern(self):
        line = self.tok.line
        if self.at_name("_"):
            self.i += 1
            return PatWildcard(line=line)
        if self.at_name("var"):
            self.i += 1
            return PatBind(line=line, name=self.expect_name())
        if self.at_op("["):
            self.i += 1
            items, open_ = [], False
            while not self.at_op("]"):
                if self.accept_op(".."):
                    open_ = True
                else:
                    items.append(self.parse_pattern())
                if not self.accept_op(","):
                    break
            self.expect_op("]")
            return PatArray(line=line, items=items, open=open_)
        if self.at_op("{"):
            self.i += 1
            items, open_ = [], False
            while not self.at_op("}"):
                if self.accept_op(".."):
                    open_ = True
                else:
                    k = self.parse_expr()
                    v = None
                    if self.accept_op(":"):
                        v = self.parse_pattern()
                    items.append((k, v))
                if not self.accept_op(","):
                    break
            self.expect_op("}")
            return PatDict(line=line, items=items, open=open_)
        return PatExpr(line=line, expr=self.parse_ternary_free())

    # ---------------------------------------------------------------- expressions
    def parse_args(self, close: str) -> List[Any]:
        args = []
        while not self.at_op(close):
            args.append(self.parse_expr())
            if not self.accept_op(","):
                break
        self.expect_op(close)
        return args

    def parse_expr(self):
        # GDScript's lowest precedences: `as` below the ternary. Both apply left to right to
        # what comes before them: `a as T if c else b` is `(a as T) if c else b`.
        e = self.parse_or()
        while True:
            if self.at_name("as"):
                line = self.tok.line
                self.i += 1
                e = AsExpr(line=line, expr=e, type=self.parse_type())
            elif self.at_name("if"):
                e = self.ternary_tail(e)
            else:
                return e

    def ternary_tail(self, e):
        line = self.tok.line
        self.i += 1
        cond = self.parse_or()
        if not self.accept_name("else"):
            self.err("expected 'else' in ternary")
        return Ternary(line=line, cond=cond, a=e, b=self.parse_ternary())

    def parse_ternary_free(self):
        return self.parse_or()

    def parse_ternary(self):
        e = self.parse_or()
        if self.at_name("if"):
            return self.ternary_tail(e)
        return e

    def parse_or(self):
        e = self.parse_and()
        while self.at_name("or") or self.at_op("||"):
            line = self.tok.line
            self.i += 1
            e = Binary(line=line, op="or", left=e, right=self.parse_and())
        return e

    def parse_and(self):
        e = self.parse_not()
        while self.at_name("and") or self.at_op("&&"):
            line = self.tok.line
            self.i += 1
            e = Binary(line=line, op="and", left=e, right=self.parse_not())
        return e

    def parse_not(self):
        if self.at_name("not") or self.at_op("!"):
            line = self.tok.line
            self.i += 1
            return Unary(line=line, op="not", operand=self.parse_not())
        return self.parse_in()

    def parse_in(self):
        e = self.parse_comparison()
        while True:
            if self.at_name("in"):
                line = self.tok.line
                self.i += 1
                e = Binary(line=line, op="in", left=e, right=self.parse_comparison())
            elif self.at_name("not") and self.peek().kind == "NAME" and self.peek().val == "in":
                line = self.tok.line
                self.i += 2
                e = Unary(line=line, op="not", operand=Binary(line=line, op="in", left=e, right=self.parse_comparison()))
            else:
                return e

    def parse_comparison(self):
        e = self.parse_bitor()
        while self.tok.kind == "OP" and self.tok.val in ("==", "!=", "<", ">", "<=", ">="):
            op = self.tok.val
            line = self.tok.line
            self.i += 1
            e = Binary(line=line, op=op, left=e, right=self.parse_bitor())
        return e

    def parse_bitor(self):
        e = self.parse_bitxor()
        while self.at_op("|"):
            line = self.tok.line
            self.i += 1
            e = Binary(line=line, op="|", left=e, right=self.parse_bitxor())
        return e

    def parse_bitxor(self):
        e = self.parse_bitand()
        while self.at_op("^"):
            line = self.tok.line
            self.i += 1
            e = Binary(line=line, op="^", left=e, right=self.parse_bitand())
        return e

    def parse_bitand(self):
        e = self.parse_shift()
        while self.at_op("&"):
            line = self.tok.line
            self.i += 1
            e = Binary(line=line, op="&", left=e, right=self.parse_shift())
        return e

    def parse_shift(self):
        e = self.parse_additive()
        while self.tok.kind == "OP" and self.tok.val in ("<<", ">>"):
            op = self.tok.val
            line = self.tok.line
            self.i += 1
            e = Binary(line=line, op=op, left=e, right=self.parse_additive())
        return e

    def parse_additive(self):
        e = self.parse_multiplicative()
        while self.tok.kind == "OP" and self.tok.val in ("+", "-"):
            op = self.tok.val
            line = self.tok.line
            self.i += 1
            e = Binary(line=line, op=op, left=e, right=self.parse_multiplicative())
        return e

    def parse_multiplicative(self):
        e = self.parse_unary()
        while self.tok.kind == "OP" and self.tok.val in ("*", "/", "%"):
            op = self.tok.val
            line = self.tok.line
            self.i += 1
            e = Binary(line=line, op=op, left=e, right=self.parse_unary())
        return e

    def parse_unary(self):
        if self.at_name("not") or self.at_op("!"):
            # a logical not where an operand is expected (`a != !b`)
            line = self.tok.line
            self.i += 1
            return Unary(line=line, op="not", operand=self.parse_not())
        if self.tok.kind == "OP" and self.tok.val in ("-", "+", "~"):
            op = self.tok.val
            line = self.tok.line
            self.i += 1
            operand = self.parse_unary()
            if op == "+":
                return operand
            if op == "-" and isinstance(operand, Num):
                return Num(line=line, text="-" + operand.text, is_float=operand.is_float)
            return Unary(line=line, op=op, operand=operand)
        return self.parse_power()

    def parse_power(self):
        e = self.parse_is()
        if self.at_op("**"):
            line = self.tok.line
            self.i += 1
            return Binary(line=line, op="**", left=e, right=self.parse_unary())
        return e

    def parse_is(self):
        e = self.parse_await()
        while self.at_name("is"):
            line = self.tok.line
            self.i += 1
            negated = self.accept_name("not")
            e = IsExpr(line=line, expr=e, type=self.parse_type(), negated=negated)
        return e

    def parse_await(self):
        if self.at_name("await"):
            line = self.tok.line
            self.i += 1
            self.await_flag[-1] = True
            return Await(line=line, expr=self.parse_await())
        return self.parse_postfix()

    def parse_postfix(self):
        e = self.parse_primary()
        while True:
            t = self.tok
            if t.kind != "OP":
                return e
            if t.val == "(":
                self.i += 1
                e = Call(line=t.line, func=e, args=self.parse_args(")"))
            elif t.val == "[":
                self.i += 1
                idx = self.parse_expr()
                self.expect_op("]")
                e = Index(line=t.line, obj=e, index=idx)
            elif t.val == ".":
                self.i += 1
                e = Attr(line=t.line, obj=e, name=self.expect_name())
            else:
                return e

    def parse_primary(self):
        t = self.tok
        line = t.line
        if t.kind == "NUM":
            self.i += 1
            text = t.val
            is_float = not text.lower().startswith(("0x", "0b")) and any(c in text for c in ".eE")
            return Num(line=line, text=text, is_float=is_float)
        if t.kind == "STR":
            self.i += 1
            value = t.val
            # adjacent string literals are not concatenated in GDScript
            return Str(line=line, value=value, prefix=t.extra or "")
        if t.kind == "NODEPATH":
            self.i += 1
            return NodePath(line=line, path=t.val)
        if t.kind == "OP":
            if t.val == "(":
                self.i += 1
                e = self.parse_expr()
                self.expect_op(")")
                return e
            if t.val == "[":
                self.i += 1
                return ArrayLit(line=line, items=self.parse_args("]"))
            if t.val == "{":
                self.i += 1
                items = []
                while not self.at_op("}"):
                    # Lua-style `key = value` or Python-style `expr: value`
                    if self.tok.kind == "NAME" and self.peek().kind == "OP" and self.peek().val == "=":
                        k = Str(line=self.tok.line, value=self.tok.val)
                        self.i += 2
                    else:
                        k = self.parse_expr()
                        if not self.accept_op("="):  # `"key" = value` (Lua style with a string key)
                            self.expect_op(":")
                    v = self.parse_expr()
                    items.append((k, v))
                    if not self.accept_op(","):
                        break
                self.expect_op("}")
                return DictLit(line=line, items=items)
        if t.kind == "NAME":
            v = t.val
            if v == "true" or v == "false":
                self.i += 1
                return Bool(line=line, value=(v == "true"))
            if v == "null":
                self.i += 1
                return Null(line=line)
            if v == "self":
                self.i += 1
                return SelfExpr(line=line)
            if v == "super":
                self.i += 1
                return SuperExpr(line=line)
            if v == "func":
                return self.parse_lambda()
            self.i += 1
            return Name(line=line, id=v)
        self.err("unexpected token in expression")

    def parse_lambda(self) -> Lambda:
        line = self.tok.line
        self.i += 1
        name = ""
        if self.tok.kind == "NAME":
            name = self.expect_name()
        self.expect_op("(")
        params = self.parse_params()
        if self.accept_op("->"):
            self.parse_type()
        self.expect_op(":")
        self.await_flag.append(False)
        if self.tok.kind == "NL" and self.peek().kind == "INDENT":
            body = self.parse_block()
            if not (self.tok.kind == "OP" and self.tok.val in (")", "]", "}", ",")):
                # A block ends the expression it is in: the next line is a new statement.
                self.toks.insert(self.i, Tok("NL", None, self.tok.line))
        else:
            body = [self.parse_stmt(inline=True)]
            while self.at_op(";"):
                self.i += 1
                body.append(self.parse_stmt(inline=True))
        is_co = self.await_flag.pop()
        lam = Lambda(line=line, params=params, body=body, name=name)
        lam.is_coroutine = is_co  # type: ignore[attr-defined]
        return lam


def parse(src: str, path: str = "") -> ClassDecl:
    return Parser(tokenize(src, path), path).parse_file()
