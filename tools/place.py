"""Build a Roblox place file (.rbxlx) from the runtime, a port's own Luau and its generated game.

    python tools/place.py [--port DIR] [--out FILE] [--assets MAP.json]

The place (with `name` of godotblox.json written as <Name>):

    ReplicatedStorage.<Name>
        engine, roblox       the runtime (src/engine, src/roblox of the toolkit)
        game                 the port's src/ modules (not Main.*.luau, not server/)
        res                  generated scripts, scenes and resources, as modules m0, m1, ...
        assets               generated asset manifests and font tables, likewise
        Index                "res/<path>" and "assets/<name>" -> module name
        Config               name, content folder, autoloads to skip
        ContentMap           content path -> uploaded asset (false in a Studio build)
        Meshes, Surfaces     of a game with models: a MeshPart for each mesh file and a
                             SurfaceAppearance for each picture on them, which the renderer
                             (src/roblox/World.luau) copies: a script can make neither
    ServerStorage.<Name>                           the port's src/server/ modules
    ServerScriptService.<Name>Server               the port's src/Main.server.luau
    StarterPlayer.StarterPlayerScripts.<Name>Client   the port's src/Main.client.luau

The same Luau runs under Lune, where `require` takes file paths. Relative requires become
`script.Parent...` expressions here, and the aliases of the port's .luaurc become instances:
@engine and @roblox the runtime, @game the port's modules (@game/server/... those in
ServerStorage), @place the folder ReplicatedStorage.<Name> itself (Index, Config, ContentMap).

The port's hooks module (godotblox.json "hooks") can take part:
    adapt(path, source) -> source   every generated res module before it is stored
                                    (path: "levels/town.tscn", "player.gd", "_index", ...)
    place(place)                    the whole place before it is written, see class Place
    verify(xml)                     the finished file; raise to refuse it
"""
from __future__ import annotations

import argparse
import base64
import json
import os
import re
import struct
import sys
from pathlib import Path
from xml.sax.saxutils import escape

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import project  # noqa: E402
from cloud_assets import check_font_pages, manifest as asset_manifest  # noqa: E402
from fsutil import write_text  # noqa: E402
from texture_packs import HOLES, read_packs  # noqa: E402

# Live desktop clients run Luau interpreted (native code generation covers only servers
# and Android clients). GODOTBLOX_INTERPRETED=1 builds a place for Studio that runs the same
# way, so that client frame times measured in Studio match the published game.
INTERPRETED = os.environ.get("GODOTBLOX_INTERPRETED") == "1"

RUNTIME = project.TOOLKIT / "src"
REQUIRED = ("res/_index", "res/_files", "res/project.godot", "assets/images", "assets/fonts/index", "assets/audio")
VALUE_LENGTH = 199_000  # characters; a StringValue holds fewer than 200,000
ENTRY = (".server", ".client", ".headless")


class Node:
    """One instance of the place: class, name, Luau source (scripts), extra properties as
    rbxlx XML, children."""

    def __init__(self, cls: str, name: str, source: str | None = None, props: str = ""):
        self.cls = cls
        self.name = name
        self.source = source
        self.props = props
        self.children: list[Node] = []

    def add(self, child: "Node") -> "Node":
        self.children.append(child)
        return child

    def folder(self, name: str) -> "Node":
        return self.find(name) or self.add(Node("Folder", name))

    def module(self, name: str, source: str) -> "Node":
        return self.add(Node("ModuleScript", name, source))

    def find(self, name: str) -> "Node | None":
        return next((c for c in self.children if c.name == name), None)

    def remove(self, child: "Node") -> None:
        self.children.remove(child)


class Place:
    """What a `place` hook receives. Everything may be changed before the file is written.

    port       the project.Port being built
    services   service class name -> Node (Workspace, Lighting, ReplicatedStorage, ServerStorage,
               ServerScriptService, StarterPlayer); service() adds another
    root       ReplicatedStorage.<Name>
    server     ServerStorage.<Name>
    index      "res/<path>" / "assets/<name>" -> name of its module in root.res / root.assets;
               written as the Index module after the hook ran
    config     the table written as the Config module (JSON-like values)
    """

    def __init__(self, port: project.Port):
        self.port = port
        self.services: dict[str, Node] = {}
        self.root: Node = None
        self.server: Node = None
        self.index: dict[str, str] = {}
        self.config: dict = {}

    def service(self, cls: str, props: str = "") -> Node:
        """The service of that class, added when missing: place.service("HttpService",
        '<bool name="HttpEnabled">true</bool>')."""
        node = self.services.get(cls)
        if node is None:
            node = self.services[cls] = Node(cls, cls, props=props)
        elif props:
            node.props += props
        return node

    def take(self, key: str) -> Node:
        """Removes a generated module ("res/levels/town.tscn") from the shared folder and the
        index and returns it, for a game that delivers it another way (parented elsewhere,
        sent to one player on request)."""
        group = key.split("/", 1)[0]
        node = self.root.find(group).find(self.index.pop(key))
        self.root.find(group).remove(node)
        return node


def lua_value(v) -> str:
    if isinstance(v, bool):
        return "true" if v else "false"
    if v is None:
        return "nil"
    if isinstance(v, (int, float)):
        return repr(v)
    if isinstance(v, str):
        return json.dumps(v, ensure_ascii=False)
    if isinstance(v, (list, tuple)):
        return "{" + ", ".join(lua_value(x) for x in v) + "}"
    if isinstance(v, dict):
        return "{" + ", ".join(f"[{lua_value(k)}] = {lua_value(x)}" for k, x in v.items()) + "}"
    raise TypeError(f"cannot write {type(v).__name__} as Luau")


def rewrite(source: str, name: str) -> str:
    """Lune requires -> Roblox requires (see the module docstring)."""
    def index(expr, parts):
        for part in parts:
            if part == "..":
                expr += ".Parent"
            elif part not in (".", ""):
                expr += f":WaitForChild({json.dumps(part)})"
        return expr

    def relative(m):
        expr = "script.Parent"
        for part in m[1].split("/"):
            if part == "..":
                expr += ".Parent"
            elif part != ".":
                expr += "[" + json.dumps(part) + "]"
        return f"require({expr})"

    def alias(m):
        parts = m[2].split("/") if m[2] else []
        shared = f'game:GetService("ReplicatedStorage"):WaitForChild({json.dumps(name)})'
        if m[1] == "place":
            return f"require({index(shared, parts)})"
        if m[1] == "game" and parts[:1] == ["server"]:
            return f'require({index(f"game:GetService(\"ServerStorage\"):WaitForChild({json.dumps(name)})", parts[1:])})'
        return f"require({index(shared, [m[1], *parts])})"

    source, count = re.subn(r'require\("([.][^"\n]+)"\)', relative, source)
    if count and re.search(r"function[^(\n]*\([^)]*\bscript\b|\blocal\b[^=\n]*\bscript\b", source):
        # a variable called `script` somewhere: the requires go by another name
        top = re.match(r"(?:--!.*\n)*", source).end()
        source = source[:top] + "local _module = script " + source[top:].replace("require(script.Parent", "require(_module.Parent")
    return re.sub(r'require\("@(engine|roblox|game|place)(?:/([^"\n]+))?"\)', alias, source)


def vector3(name: str, x: float, y: float, z: float) -> str:
    return f'<Vector3 name="{name}"><X>{x:.6g}</X><Y>{y:.6g}</Y><Z>{z:.6g}</Z></Vector3>'


def position(name: str, x: float, y: float, z: float) -> str:
    """A CFrame that turns nothing."""
    turn = "".join(f"<R{r}{c}>{int(r == c)}</R{r}{c}>" for r in range(3) for c in range(3))
    return f'<CoordinateFrame name="{name}"><X>{x:.6g}</X><Y>{y:.6g}</Y><Z>{z:.6g}</Z>{turn}</CoordinateFrame>'


def add_models(root: Node, port: project.Port, assets: Path | None) -> bool:
    """The folders Meshes and Surfaces. False for a game without models."""
    held = [port.assets / name for name in ("meshes.json", "surfaces.json")]
    if not all(p.is_file() for p in held):
        return False
    meshes, surfaces = (json.loads(p.read_text(encoding="utf-8")) for p in held)
    if not meshes["meshes"] and not surfaces:
        return False
    ids = json.loads(assets.read_text(encoding="utf-8")) if assets else None

    def content(name: str, path: str) -> str:
        uri = f"rbxassetid://{ids[path]}" if ids is not None else f"rbxasset://{port.content}/{path}"
        return f'<Content name="{name}"><url>{escape(uri)}</url></Content>'

    def attribute(name: str, value: str) -> str:
        """An attribute that is a text. (Scripts do not see TexturePackContent: src/roblox/World.luau reads this.)"""
        def counted(text: str) -> bytes:
            return struct.pack("<I", len(text.encode())) + text.encode()
        data = base64.b64encode(struct.pack("<I", 1) + counted(name) + b"\x02" + counted(value)).decode()
        return f'<BinaryString name="AttributesSerialize">{data}</BinaryString>'

    studs = meshes["studs_per_metre"]
    folder = root.add(Node("Folder", "Meshes"))
    still = ('<bool name="Anchored">true</bool><bool name="CanCollide">false</bool><bool name="CanTouch">false</bool>'
             '<bool name="CanQuery">false</bool><token name="CollisionFidelity">2</token>')
    made = set()
    for files in meshes["meshes"].values():
        for name, *middle, x, y, z, _, mirrored in ((*f[:8], f[8:]) for f in files):
            for file in (name, *mirrored):
                if file not in made:
                    made.add(file)
                    size = [max(v * studs, 0.001) for v in (x, y, z)]
                    part = folder.add(Node("MeshPart", file, props=content("MeshId", f"_meshes/{file}.mesh")
                        + vector3("InitialSize", *size) + vector3("size", *size) + still))
                    bones = meshes["bones"].get(file, ())
                    for i in range(0, len(bones), 4): # (the driver of the 3D world moves them, by the number of the bind)
                        bind, *rest = bones[i:i + 4]
                        part.add(Node("Bone", str(bind), props=position("CFrame",
                            *((v - m) * studs for v, m in zip(rest, middle)))))
    folder = root.add(Node("Folder", "Surfaces"))
    if ids is None:
        return True  # (a SurfaceAppearance takes uploaded pictures only: src/roblox/World.luau makes them)
    packs, bare = read_packs(assets), 0
    holed = {file for entry in surfaces.values() if entry.get("holes") for file in entry["files"]}
    for path in sorted({file for entry in surfaces.values() for file in entry["files"]}):
        if ids[path] == {"transparent": True}:
            continue  # (nothing to upload: tools/cloud_assets.py. src/roblox/World.luau makes a clear one)
        for ending in ("", HOLES) if path in holed else ("",):
            pack = packs.get(ids[path] + ending)
            if pack is None:
                bare += 1
            uri = f"rbxassetid://{pack}"
            held = f'<Content name="TexturePackContent"><uri>{uri}</uri></Content>' + attribute("Pack", uri) if pack else ""
            mode = '<token name="AlphaMode">1</token>' if ending else ""  # (Enum.AlphaMode.Transparency)
            folder.add(Node("SurfaceAppearance", path + ending, props=content("ColorMap", path) + mode + held))
    if bare:
        print(f"{bare} appearances have no recorded pack: Studio uploads one for each whenever it opens "
              "the place (tools/texture_packs.py)")
    return True


def add_blobs(root: Node, port: project.Port, index: dict[str, str]) -> None:
    """The folder Blobs: the models' long arrays (tools/blobs.py), each a StringValue in base64
    whose children hold what is over the length that one may have."""
    folder = root.add(Node("Folder", "Blobs"))
    packed = port.generated / "blobs"
    for i, file in enumerate(sorted(packed.rglob("*.zst")) if packed.is_dir() else ()):
        text = base64.b64encode(file.read_bytes()).decode("ascii")
        node = folder
        for n, at in enumerate(range(0, len(text), VALUE_LENGTH)):
            held = node.add(Node("StringValue", str(n), props=f'<string name="Value">{text[at:at + VALUE_LENGTH]}</string>'))
            if n == 0:
                node = held
        node.name = "b" + str(i)
        index["blob/" + file.relative_to(packed).as_posix()[:-4]] = node.name


def build(port: project.Port, output: Path | None = None, assets: Path | None = None) -> Path:
    name = port.name
    output = output or port.build / f"{name}.rbxlx"
    for path in REQUIRED:
        if not (port.generated / (path + ".luau")).exists():
            raise FileNotFoundError(f"Missing {path}. Run python tools/build.py first.")
    for entry in ("Main.client.luau", "Main.server.luau"):
        if not (port.src / entry).is_file():
            raise FileNotFoundError(f"Missing {port.src / entry}. Copy it from {project.TOOLKIT / 'templates'}.")
    content = asset_manifest(port, assets)
    if assets:
        check_font_pages(port, assets)
    adapt = port.hook("adapt")

    place = Place(port)
    place.service("Workspace")
    root = place.root = place.service("ReplicatedStorage").add(Node("Folder", name))
    dark = ('<float name="Brightness">0</float><float name="EnvironmentDiffuseScale">0</float>'
            '<float name="EnvironmentSpecularScale">0</float><float name="FogEnd">100000</float>')
    if add_models(root, port, assets):
        # The game's own lights and surroundings are set while it runs (src/roblox/World.luau).
        place.service("Workspace", '<bool name="StreamingEnabled">false</bool>')
        place.service("Lighting", '<bool name="GlobalShadows">true</bool><token name="Technology">4</token>'
                      '<token name="LightingStyle">0</token>' + dark)
    else:
        # An empty 3D world: nothing to light, no shadows, no fog.
        place.service("Lighting", '<bool name="GlobalShadows">false</bool><token name="Technology">1</token>' + dark)
    place.server = place.service("ServerStorage").add(Node("Folder", name))

    def folder(parent: Node, path: Path, folder_name: str, skip=()) -> Node:
        node = parent.add(Node("Folder", folder_name))
        for child in sorted(path.iterdir()):
            if child.is_dir():
                if child.name not in skip:
                    folder(node, child, child.name)
            elif child.suffix == ".luau" and not child.stem.endswith(ENTRY):
                node.module(child.stem, rewrite(child.read_text(encoding="utf-8"), name))
        return node

    folder(root, RUNTIME / "engine", "engine")
    folder(root, RUNTIME / "roblox", "roblox")
    folder(root, port.src, "game", skip=("server",))
    if (port.src / "server").is_dir():
        for child in folder(Node("Folder", "server"), port.src / "server", "server").children:
            place.server.add(child)
    root.module("ContentMap", content)

    for group in ("res", "assets"):
        node = root.add(Node("Folder", group))
        directory = port.generated / group
        files = {f.relative_to(directory).as_posix(): f for f in directory.rglob("*.luau")}
        if group == "res" and port.overrides.is_dir():
            files.update((f.relative_to(port.overrides).as_posix(), f) for f in port.overrides.rglob("*.luau"))
        for i, rel in enumerate(sorted(files)):
            source = files[rel].read_text(encoding="utf-8")
            rel = rel[:-5]
            if group == "res":
                if adapt:
                    source = adapt(rel, source)
                if rel.endswith(".gd") and "--!native" not in source[:60]:
                    source = "--!native\n" + source
            place.index[group + "/" + rel] = "m" + str(i)
            node.module("m" + str(i), source)

    add_blobs(root, port, place.index)

    chat = {key: bool((port.config.get("roblox") or {}).get(key)) for key in ("text_chat", "voice_chat")}
    place.config = {"name": name, "content": port.content, "skipAutoloads": port.skip_autoloads, "chat": chat}
    if chat["voice_chat"]:
        # (Roblox makes each player's voice and the camera's listener; src/roblox/Chat.luau places the voices)
        place.service("VoiceChatService", '<bool name="EnableDefaultVoice">true</bool><token name="UseAudioApi">2</token>')
    place.service("ServerScriptService").add(Node(
        "Script", name + "Server", rewrite((port.src / "Main.server.luau").read_text(encoding="utf-8"), name)))
    # The game draws its own controls: no Roblox thumbstick, jump button or character movement.
    player = place.service("StarterPlayer", '<token name="DevTouchMovementMode">5</token>'
                           '<token name="DevComputerMovementMode">3</token>')
    scripts = player.add(Node("StarterPlayerScripts", "StarterPlayerScripts"))
    scripts.add(Node(
        "LocalScript", name + "Client", rewrite((port.src / "Main.client.luau").read_text(encoding="utf-8"), name)))
    # Roblox adds its camera, movement and character sounds to every place, unless something has
    # their names. They would fight the game over the camera and the mouse.
    scripts.add(Node("ModuleScript", "PlayerModule", "return {}\n"))
    for default in ("PlayerScriptsLoader", "RbxCharacterSounds"):
        scripts.add(Node("LocalScript", default, "-- (in the place of Roblox's own)\n"))

    hook = port.hook("place")
    if hook:
        hook(place)
    root.module("Index", "return {\n" + "".join(
        f"[{json.dumps(k, ensure_ascii=False)}]={json.dumps(v)},\n" for k, v in place.index.items()) + "}\n")
    root.module("Config", "return " + lua_value(place.config) + "\n")

    parts = ['<roblox version="4"><External>null</External><External>nil</External>']
    serial = 0

    def write(node: Node):
        nonlocal serial
        serial += 1
        parts.append(f'<Item class="{node.cls}" referent="F{serial}"><Properties>'
                     f'<string name="Name">{escape(node.name)}</string>')
        if node.source is not None:
            source = node.source
            if INTERPRETED:
                source = source.replace("--!native\n", "", 1)
            source = "--!optimize 2\n" + source.replace("]]>", "]]]]><![CDATA[>")
            parts.append(f'<ProtectedString name="Source"><![CDATA[{source}]]></ProtectedString>')
        parts.append(node.props + "</Properties>")
        for child in node.children:
            write(child)
        parts.append("</Item>")

    for service in place.services.values():
        write(service)
    parts.append("</roblox>")
    xml = "".join(parts)
    verify = port.hook("verify")
    if verify:
        verify(xml)
    if re.search(r"[\x00-\x08\x0b\x0c\x0e-\x1f]", xml):
        raise ValueError("control character in generated XML")
    output.parent.mkdir(parents=True, exist_ok=True)
    write_text(str(output), xml)
    print(f"Built {output} with {len(place.index)} generated modules, {len(xml) / 1e6:.1f} MB")
    return output


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    project.add_argument(ap)
    ap.add_argument("--out", type=Path, help="the place file (default: <port>/build/<Name>.rbxlx)")
    ap.add_argument("--assets", type=Path, help="JSON map from content paths to uploaded asset IDs "
                    "(see cloud_assets.py); without it the place reads Studio's content folder")
    args = ap.parse_args(argv)
    try:
        build(project.load(args.port), args.out, args.assets)
    except (ValueError, FileNotFoundError) as exc:
        ap.error(str(exc))
    return 0


if __name__ == "__main__":
    sys.exit(main())
