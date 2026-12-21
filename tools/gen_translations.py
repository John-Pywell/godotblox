#!/usr/bin/env python3
"""gen_translations.py - write generated/res/_translations.luau: the text of the game in each
language, from the translation CSV files of the port's Godot project.

    python tools/gen_translations.py [--port DIR]

project.godot lists the game's translations (Internationalization > Locale > Translations) as
the `.translation` files Godot imports from CSV. Those are binary and made by the editor; this
reads the CSV files they come from, by the rules of Godot's CSV translation importer:

  * the first row names the columns: the key column, then one column for each locale
  * a column whose name starts with `_` (notes for translators) is skipped
  * a row with no key is skipped, and so is a key's empty text (the key shows instead)
  * `\\n`, `\\t` and the other C escapes in a key or a text are unescaped

A port may have texts of its own, for what is said differently on Roblox (the name of a key): the
file `texts.csv` in the port directory, of the same form, whose texts take the place of the game's.

The module is `{ fallback = "en", test = "", locales = { en = { KEY = "text", ... }, ... } }`,
which TranslationServer reads (src/engine/scene/Singletons.luau).
"""
from __future__ import annotations

import argparse
import csv
import io
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import fsutil  # noqa: E402
import project  # noqa: E402

# The importer's `delimiter` parameter: comma, semicolon, tab.
DELIMITERS = {0: ",", 1: ";", 2: "\t"}
# String.c_unescape() of Godot: these replacements, one after the other in this order.
UNESCAPES = (("\\a", "\a"), ("\\b", "\b"), ("\\f", "\f"), ("\\n", "\n"), ("\\r", "\r"), ("\\t", "\t"),
             ("\\v", "\v"), ("\\'", "'"), ('\\"', '"'), ("\\\\", "\\"))
DEFAULT_FALLBACK = "en"
# The port's own texts, in the port directory.
OWN_TEXTS = "texts.csv"


def unescape(text: str) -> str:
    for escaped, plain in UNESCAPES:
        text = text.replace(escaped, plain)
    return text


def lua_str(s: str) -> str:
    out = ['"']
    for ch in s:
        if ch == "\\":
            out.append("\\\\")
        elif ch == '"':
            out.append('\\"')
        elif ch == "\n":
            out.append("\\n")
        elif ch == "\r":
            out.append("\\r")
        elif ch == "\t":
            out.append("\\t")
        elif ord(ch) < 32:
            out.append("\\x%02X" % ord(ch))
        else:
            out.append(ch)
    out.append('"')
    return "".join(out)


def setting(text: str, section: str, key: str):
    """The raw value of `key` in `[section]` of a project.godot / .import text, or None."""
    in_section = False
    for line in text.splitlines():
        line = line.strip()
        if line.startswith("["):
            in_section = line == f"[{section}]"
        elif in_section and line.startswith(key + "="):
            return line[len(key) + 1:]
    return None


def strings(value) -> list[str]:
    """The quoted strings of a raw value such as PackedStringArray("a", "b") or ["a"]."""
    return re.findall(r'"((?:[^"\\]|\\.)*)"', value or "")


def read_csv(path: Path, delimiter: str) -> dict[str, dict[str, str]]:
    """locale -> {key: text} of one translation CSV."""
    rows = list(csv.reader(io.StringIO(path.read_text(encoding="utf-8-sig"), newline=""), delimiter=delimiter))
    if not rows:
        return {}
    header = rows[0]
    columns = [(i, name.strip()) for i, name in enumerate(header) if i > 0 and name.strip() and not name.startswith("_")]
    out: dict[str, dict[str, str]] = {name: {} for _i, name in columns}
    for row in rows[1:]:
        if not row or not row[0]:
            continue
        key = unescape(row[0])
        for i, name in columns:
            if i < len(row) and row[i] != "":
                out[name][key] = unescape(row[i])
    return out


def collect(port: project.Port) -> tuple[dict[str, dict[str, str]], str, str, list[str]]:
    """(locale -> {key: text}, fallback locale, test locale, warnings) of the port's project."""
    settings = (port.project / "project.godot").read_text(encoding="utf-8")
    listed = strings(setting(settings, "internationalization", "locale/translations"))
    fallback = (strings(setting(settings, "internationalization", "locale/fallback")) or [DEFAULT_FALLBACK])[0]
    test = (strings(setting(settings, "internationalization", "locale/test")) or [""])[0]
    # each imported CSV: the .translation files it makes, by res path
    made_by: dict[str, tuple[Path, str]] = {}
    for rel in port.files():
        if not rel.endswith(".csv.import"):
            continue
        text = port.source(rel).read_text(encoding="utf-8")
        if strings(setting(text, "remap", "importer")) != ["csv_translation"]:
            continue
        delimiter = DELIMITERS.get(int(setting(text, "params", "delimiter") or 0), ",")
        source = port.source(rel[:-len(".import")])
        for made in strings(setting(text, "deps", "files")):
            made_by[made] = (source, delimiter)
    locales: dict[str, dict[str, str]] = {}
    warnings = []
    parsed: dict[Path, dict[str, dict[str, str]]] = {}
    for res_path in listed:
        parts = res_path.rsplit(".", 2)
        locale = parts[1] if len(parts) == 3 else ""
        entry = made_by.get(res_path)
        if entry is None or not entry[0].is_file():
            warnings.append(f"{res_path}: no imported CSV makes it; its text is left out")
            continue
        source, delimiter = entry
        if source not in parsed:
            parsed[source] = read_csv(source, delimiter)
        if locale not in parsed[source]:
            warnings.append(f"{res_path}: {source.name} has no column named {locale}")
            continue
        locales.setdefault(locale, {}).update(parsed[source][locale])
    own = port.dir / OWN_TEXTS
    if own.is_file():
        for locale, texts in read_csv(own, ",").items():
            for key, text in texts.items():
                if key in locales.get(locale, {}):
                    locales[locale][key] = text
                else:
                    warnings.append(f"{OWN_TEXTS}: the game has no text {key} in {locale}; it is left out")
    return locales, fallback, test, warnings


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    project.add_argument(ap)
    args = ap.parse_args(argv)
    port = project.load(args.port)
    locales, fallback, test, warnings = collect(port)
    for warning in warnings:
        print("gen_translations: warning:", warning)
    lines = ["--!nocheck", "-- generated by tools/gen_translations.py - do not edit", "return {",
             f"\tfallback = {lua_str(fallback)},", f"\ttest = {lua_str(test)},", "\tlocales = {"]
    count = 0
    for locale in sorted(locales):
        lines.append(f"\t\t[{lua_str(locale)}] = {{")
        for key in sorted(locales[locale]):
            lines.append(f"\t\t\t[{lua_str(key)}] = {lua_str(locales[locale][key])},")
            count += 1
        lines.append("\t\t},")
    lines += ["\t},", "}"]
    out = port.res / "_translations.luau"
    fsutil.write_text(str(out), "\n".join(lines) + "\n")
    print(f"gen_translations: {count} texts in {len(locales)} languages -> {port.relative(out)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
