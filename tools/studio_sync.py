"""Replace the source of modules in the place that is open in Studio, without rebuilding it.

    python tools/studio_sync.py [--port DIR] FILE.luau ...

Each file is a module of the runtime (src/engine, src/roblox of the toolkit) or of the port's
src/ folder, and goes to the instance that tools/place.py builds for it. The place must be in Edit
mode, and either the local place file (PlaceId 0) or one that tools/studio_install.py filled.
"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import project  # noqa: E402
import studio_bridge as bridge  # noqa: E402
from place import RUNTIME, rewrite  # noqa: E402


def index(parts) -> str:
    return "".join("[" + json.dumps(p) + "]" for p in parts)


def target(port, path: Path) -> str:
    """The Luau expression for the instance that holds the module `path`."""
    name = port.name
    shared = "game.ReplicatedStorage" + index([name])
    for base in ("engine", "roblox"):
        if path.is_relative_to(RUNTIME / base):
            return shared + index([base, *path.relative_to(RUNTIME / base).with_suffix("").parts])
    if not path.is_relative_to(port.src):
        raise SystemExit(f"{path} is neither in {RUNTIME} nor in {port.src}")
    rel = path.relative_to(port.src).with_suffix("")
    if rel.parts == ("Main.client",):
        return "game.StarterPlayer.StarterPlayerScripts" + index([name + "Client"])
    if rel.parts == ("Main.server",):
        return "game.ServerScriptService" + index([name + "Server"])
    if rel.parts[0] == "server":
        return "game.ServerStorage" + index([name, *rel.parts[1:]])
    return shared + index(["game", *rel.parts])


def sync(port, files) -> None:
    for filename in files:
        path = Path(filename).resolve()
        source = "--!optimize 2\n" + rewrite(path.read_text(encoding="utf-8"), port.name)
        assert "]====]" not in source
        code = (f'local root=game.ReplicatedStorage:FindFirstChild({json.dumps(port.name)})\n'
                'assert(root and (game.PlaceId==0 or root:GetAttribute("godotblox")) and '
                'game:GetService("RunService"):IsEdit())\n'
                f'local m={target(port, path)}\nm.Source=[====[{source}]====]\nreturn m:GetFullName().." "..#m.Source')
        res = bridge.call("execute_luau", {"code": code, "datamodel_type": "Edit"})
        if res.get("error") or res.get("result", {}).get("isError"):
            raise RuntimeError(bridge.text_of(res))
        print(bridge.text_of(res))


def main(argv=None) -> int:
    port, rest = project.split_argv(sys.argv[1:] if argv is None else argv)
    if not rest or rest[0] in ("-h", "--help"):
        print(__doc__)
        return 2 if not rest else 0
    sync(project.load(port), rest)
    return 0


if __name__ == "__main__":
    sys.exit(main())
