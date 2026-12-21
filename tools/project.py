"""The port directory of one game: where its godotblox.json is, what it says and every path
that follows from it.

A port directory (by convention `<game>/roblox/`) holds everything that belongs to one game:

    godotblox.json   the configuration read here (see README.md for every key)
    src/             the game's own Luau: Main.client.luau, Main.server.luau, other modules
    overrides/       hand-written replacements for generated modules, mirrored by res path
    overlay/         files that stand in for, or add to, the Godot project's, mirrored by res path
    generated/       build output: res/ (scripts, scenes, file list), assets/ (manifests, atlases)
    build/           build output: the place file

Every tool takes `--port <dir>`. Without it the GODOTBLOX_PORT environment variable names the
directory, and without that the nearest godotblox.json at or above the current directory.
"""
from __future__ import annotations

import configparser
import fnmatch
import importlib.util
import json
import os
import re
import subprocess
import sys
from pathlib import Path

TOOLKIT = Path(__file__).resolve().parents[1]
CONFIG_NAME = "godotblox.json"
# The name of a picture that a model holds, as the model export writes it (tools/models_export.gd).
PICTURE = re.compile(r"\.image\d+\.png$")
# How a text resource says that it stores the surfaces of a mesh, in a form that only Godot reads.
SURFACES = b"\n_surfaces = ["
# Files that load() reads: the build converts them, and a script does not read them as data.
RESOURCES = (".gd", ".tscn", ".tres", ".scn", ".res", ".gdshader", ".gdshaderinc", ".import", ".uid")
# Godot versions whose API and text formats the tools follow.
GODOT_VERSION = "4.5"


def exe(name: str) -> Path:
    """A binary of tools/bin (lune, luau-compile, ...), fetched by tools/fetch_bin.py."""
    path = TOOLKIT / "tools" / "bin" / (name + (".exe" if sys.platform == "win32" else ""))
    if not path.is_file():
        raise SystemExit(f"{path} is missing. Run: python {TOOLKIT / 'tools' / 'fetch_bin.py'}")
    return path


def _prefixes(value, key) -> tuple[str, ...]:
    if value is None:
        return ()
    if not isinstance(value, list) or not all(isinstance(v, str) for v in value):
        raise SystemExit(f"{CONFIG_NAME}: {key} must be a list of res-relative paths")
    return tuple(v.replace("\\", "/").removeprefix("res://").lstrip("/") for v in value)


def _matches(rel: str, prefixes: tuple[str, ...]) -> bool:
    """A prefix ending in "/" names a folder, any other names one file."""
    return any(rel.startswith(p) if p.endswith("/") else rel == p for p in prefixes)


class Port:
    def __init__(self, directory: Path):
        self.dir = directory.resolve()
        path = self.dir / CONFIG_NAME
        try:
            config = json.loads(path.read_text(encoding="utf-8"))
        except OSError:
            raise SystemExit(f"{path} not found") from None
        except ValueError as e:
            raise SystemExit(f"{path}: {e}") from None
        if not isinstance(config, dict):
            raise SystemExit(f"{path}: expected an object")
        self.config = config
        self.name = config.get("name")
        if not isinstance(self.name, str) or not self.name.isidentifier():
            raise SystemExit(f"{path}: name must be an identifier, such as \"MyGame\"")
        self.project = (self.dir / config.get("project", "..")).resolve()
        if not (self.project / "project.godot").is_file():
            raise SystemExit(f"{path}: no project.godot in {self.project}")
        self.content = config.get("content", self.name.lower())
        if not isinstance(self.content, str) or not self.content or "/" in self.content:
            raise SystemExit(f"{path}: content must be a folder name")
        self.exclude = _prefixes(config.get("exclude", ["addons/"]), "exclude")
        self.include = _prefixes(config.get("include"), "include")
        self.src = self.dir / config.get("src", "src")
        self.overrides = self.dir / config.get("overrides", "overrides")
        self.overlay = self.dir / config.get("overlay", "overlay")
        self.generated = self.dir / config.get("generated", "generated")
        self.res = self.generated / "res"
        self.models = self.generated / "models"
        self.drawn = self.generated / "drawn"
        self.assets = self.generated / "assets"
        self.build = self.dir / config.get("build", "build")
        self.skip_autoloads = list(config.get("skip_autoloads", []))
        self._hooks = None
        self._files = None
        self._mesh_resources = None
        self._replaced = None
        # The port directory itself, when it lies inside the project.
        try:
            self._own = self.dir.relative_to(self.project).as_posix() + "/"
        except ValueError:
            self._own = None

    # ---------------------------------------------------------------------------------- hooks
    def hook(self, name: str):
        """The function `name` of the port's hooks module, or None."""
        if self._hooks is None:
            self._hooks = False
            rel = self.config.get("hooks")
            if rel:
                path = self.dir / rel
                spec = importlib.util.spec_from_file_location("godotblox_hooks_" + self.name, path)
                if spec is None or not path.is_file():
                    raise SystemExit(f"{CONFIG_NAME}: hooks module {path} not found")
                module = importlib.util.module_from_spec(spec)
                # The hooks module may import the tools (fsutil, cloud_assets, ...).
                tools = str(TOOLKIT / "tools")
                if tools not in sys.path:
                    sys.path.insert(0, tools)
                module.port = self
                spec.loader.exec_module(module)
                self._hooks = module
        return getattr(self._hooks, name, None) if self._hooks else None

    # ---------------------------------------------------------------------------------- files
    def excluded(self, rel: str) -> bool:
        """Whether a res-relative path is left out of the port."""
        if any(part.startswith(".") for part in rel.split("/")):
            return True
        if self._own and rel.startswith(self._own):
            return True
        return _matches(rel, self.exclude) and not _matches(rel, self.include)

    def _listed(self) -> list[str]:
        """Every file of the project: what git tracks or would track (so nothing that is
        ignored), or the whole tree when the project is not in a git repository. The
        configuration key "files" forces one ("git") or the other ("all")."""
        mode = self.config.get("files")
        if mode not in (None, "git", "all"):
            raise SystemExit(f'{CONFIG_NAME}: files must be "git" or "all"')
        if mode != "all":
            try:
                raw = subprocess.run(
                    ["git", "-C", str(self.project), "-c", "core.quotepath=off", "ls-files", "-z",
                     "--cached", "--others", "--exclude-standard"],
                    check=True, capture_output=True).stdout
                return [p for p in raw.decode("utf-8").split("\0") if p]
            except (OSError, subprocess.CalledProcessError):
                if mode == "git":
                    raise SystemExit(f"{self.project} is not in a git repository") from None
        out = []
        for base, dirs, names in os.walk(self.project):
            dirs[:] = [d for d in dirs if not d.startswith(".")]
            for name in names:
                out.append(os.path.relpath(os.path.join(base, name), self.project).replace(os.sep, "/"))
        return out

    def files(self) -> list[str]:
        """The res-relative paths that make up the game, sorted: the project's files without
        the excluded ones and without folders Godot ignores (a `.gdignore` file), plus the
        overlay's files."""
        if self._files is None:
            listed = self._listed()
            ignored = tuple(p[:-len(".gdignore")] for p in listed if p.endswith("/.gdignore"))
            found = set()
            for rel in listed:
                if self.excluded(rel) or rel.startswith(ignored):
                    continue
                if (self.project / rel).is_file():
                    found.add(rel)
            if self.overlay.is_dir():
                for path in self.overlay.rglob("*"):
                    if path.is_file():
                        found.add(path.relative_to(self.overlay).as_posix())
            self._files = sorted(found)
        return self._files

    def mesh_resources(self) -> list[str]:
        """The res-relative paths of the text resources (.tres) that store the surfaces of a
        mesh, sorted. Godot reads them at build time, as it does the models (tools/models.py),
        and tscn2lua.py leaves them to it."""
        if self._mesh_resources is None:
            found = []
            for rel in self.files():
                if rel.endswith(".tres"):
                    try:
                        if SURFACES in self.source(rel).read_bytes():
                            found.append(rel)
                    except OSError:
                        pass
            self._mesh_resources = found
        return self._mesh_resources

    def data_files(self) -> list[str]:
        """The res-relative paths of the files that scripts read themselves (FileAccess), sorted:
        those that the wildcards of the configuration key "data" name, or, without it, the
        files that are no resources and that the project's first export preset adds to an
        exported game (its include_filter, less its exclude_filter)."""
        wanted, unwanted = self.config.get("data"), []
        if wanted is None:
            wanted = []
            presets = configparser.RawConfigParser(strict=False)
            try:
                presets.read_string((self.project / "export_presets.cfg").read_text(encoding="utf-8"))
            except (OSError, configparser.Error):
                pass
            if presets.has_section("preset.0"):
                wanted, unwanted = (
                    [f.strip() for f in presets.get("preset.0", key, fallback="").strip('"').split(",") if f.strip()]
                    for key in ("include_filter", "exclude_filter"))
        elif not isinstance(wanted, list) or not all(isinstance(v, str) for v in wanted):
            raise SystemExit(f"{CONFIG_NAME}: data must be a list of wildcards, such as \"*.json\"")

        def named(rel: str, filters: list[str]) -> bool:
            # (as Godot matches them: * goes across folders, letter case is ignored, [ is a plain character)
            low = rel.lower()
            return any(fnmatch.fnmatchcase(low, f.removeprefix("res://").lower().replace("[", "[[]")) for f in filters)

        return [rel for rel in self.files()
                if named(rel, wanted) and not named(rel, unwanted) and not rel.lower().endswith(RESOURCES)
                and not Path(str(self.source(rel)) + ".import").is_file()]

    def pictures(self) -> list[str]:
        """The res-relative paths of the pictures that are no files of the project, sorted: those
        that the game's models hold, `<model>.image<N>.png`, which the model export wrote
        (tools/models.py), and those that the port's hook `draw_pictures` made. `files` leaves
        them out."""
        out = [path.relative_to(self.models).as_posix() for path in self.models.rglob("*.image*.png")
               if PICTURE.search(path.name)] if self.models.is_dir() else []
        if self.drawn.is_dir():
            out += [path.relative_to(self.drawn).as_posix() for path in self.drawn.rglob("*.png")]
        return sorted(out)

    def replaced(self) -> dict[str, Path]:
        """The pictures that the port's own files stand in for, wherever the game shows them:
        res-relative picture -> the port's file. The configuration names a picture of the project
        and its stand-in ("images": {"replace": {"textures/sign.png": "replace/sign.png"}}); every
        picture of the game with the same pixels is replaced, the files and those that models
        hold (whose numbers change from one export to the next). A stand-in has the size of what
        it replaces."""
        if self._replaced is None:
            wanted = self.config.get("images", {}).get("replace", {})
            self._replaced = {}
            if wanted:
                from PIL import Image
                key_of = {}
                for picture, stand_in in wanted.items():
                    with Image.open(self.project / picture) as image:
                        size, pixels = image.size, image.convert("RGBA").tobytes()
                    path = self.dir / stand_in
                    with Image.open(path) as image:
                        if image.size != size:
                            raise SystemExit(f"{CONFIG_NAME}: {stand_in} is {image.size[0]}x{image.size[1]}, "
                                             f"{picture} {size[0]}x{size[1]}")
                    key_of.setdefault(size, []).append((pixels, path, picture))
                found = set()
                for rel in [f for f in self.files() if f.lower().endswith(".png")] + self.pictures():
                    file = self.models / rel if PICTURE.search(rel) and not (self.project / rel).is_file() else \
                        self.drawn / rel if (self.drawn / rel).is_file() else self.project / rel
                    try:
                        with Image.open(file) as image:
                            candidates = key_of.get(image.size)
                            pixels = image.convert("RGBA").tobytes() if candidates else None
                    except OSError:
                        continue
                    for held, path, picture in candidates or ():
                        if pixels == held:
                            self._replaced[rel] = path
                            found.add(picture)
                lost = sorted(set(wanted) - found)
                if lost and self.models.is_dir(): # (before the first model export, models show nothing yet)
                    raise SystemExit(f"{CONFIG_NAME}: the game shows no picture like {lost[0]} (images.replace)")
        return self._replaced

    def source(self, rel: str) -> Path:
        """The file to read for a res-relative path: the overlay's copy if it has one, the port's
        stand-in for a replaced picture, and for a picture that a model holds or the build drew
        the file that was written."""
        over = self.overlay / rel
        if over.is_file():
            return over
        if rel.lower().endswith(".png") and rel in self.replaced():
            return self._replaced[rel]
        if PICTURE.search(rel) and not (self.project / rel).is_file():
            return self.models / rel
        drawn = self.drawn / rel
        if rel.endswith(".png") and drawn.is_file():
            return drawn
        return self.project / rel

    def relative(self, path) -> str:
        """A path for messages: relative to the port directory when it is inside it."""
        try:
            return Path(path).resolve().relative_to(self.dir).as_posix()
        except ValueError:
            return str(path)


def find(start: Path | None = None) -> Path:
    """The port directory named by GODOTBLOX_PORT, else the nearest one at or above `start`."""
    env = os.environ.get("GODOTBLOX_PORT")
    if env:
        return Path(env)
    here = (start or Path.cwd()).resolve()
    for directory in (here, *here.parents):
        if (directory / CONFIG_NAME).is_file():
            return directory
    raise SystemExit(f"No {CONFIG_NAME} at or above {here}. Pass --port <dir> or set GODOTBLOX_PORT.")


def load(port=None) -> Port:
    return Port(Path(port) if port else find())


def add_argument(parser) -> None:
    parser.add_argument("--port", metavar="DIR",
                        help=f"the game's port directory (holds {CONFIG_NAME}); default: $GODOTBLOX_PORT, "
                             "else the nearest one at or above the current directory")


def split_argv(argv):
    """(port, rest): takes `--port DIR` / `--port=DIR` out of an argument list, for tools that
    pass the rest on unchanged."""
    port, rest, i = None, [], 0
    while i < len(argv):
        a = argv[i]
        if a == "--port" and i + 1 < len(argv):
            port = argv[i + 1]
            i += 2
            continue
        if a.startswith("--port="):
            port = a[7:]
        else:
            rest.append(a)
        i += 1
    return port, rest
