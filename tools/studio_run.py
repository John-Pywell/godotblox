"""Run a test module in the running Studio play session, without restarting Play.

    python tools/studio_run.py [--port DIR] test.luau [timeout]
    python tools/studio_run.py [--port DIR] - < test.luau

The module returns function(context) -> result, and the result is printed. `context` is what the
port's client passes: with templates/Main.client.luau it holds Main, tree, globals (the
autoloads), root (ReplicatedStorage.<Name>), script, Platform, Display, Renderer and Devices of
the running game. The client listens only in Studio.
"""
import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import project  # noqa: E402
import studio_bridge as bridge  # noqa: E402


def lua(code, timeout=120):
    res = bridge.call("execute_luau", {"code": code, "datamodel_type": "Client"}, timeout=timeout)
    text = bridge.text_of(res)
    if res.get("error") or res.get("result", {}).get("isError"):
        raise RuntimeError(text)
    return text


def run(port, source, timeout=300):
    source = source.lstrip("\ufeff")
    assert "]====]" not in source
    client = ('local s=game:GetService("Players").LocalPlayer.PlayerScripts:FindFirstChild('
              + json.dumps(port.name + "Client") + ")\n")
    name = "run%d" % int(time.time() * 1000)
    # A new ModuleScript each time: require caches by instance.
    lua(client + 'local rs=game:GetService("ReplicatedStorage")\n'
        'local f=rs:FindFirstChild("StudioRun") or Instance.new("Folder")\nf.Name="StudioRun"\nf.Parent=rs\n'
        f'local m=Instance.new("ModuleScript")\nm.Name={json.dumps(name)}\nm.Source=[====[{source}]====]\nm.Parent=f\n'
        f's:SetAttribute("RunResult",nil)\ns:SetAttribute("TestRun",{json.dumps(name)})\nreturn "ok"')
    end = time.time() + timeout
    while time.time() < end:
        out = lua(client + 'local v=s:GetAttribute("RunResult")\nreturn if v==nil then "<<pending>>" else v')
        if out.strip() != "<<pending>>":
            return out
        time.sleep(.5)
    return "TIMEOUT"


def main(argv=None) -> int:
    port, rest = project.split_argv(sys.argv[1:] if argv is None else argv)
    if not rest or rest[0] in ("-h", "--help"):
        print(__doc__)
        return 2 if not rest else 0
    source = sys.stdin.read() if rest[0] == "-" else Path(rest[0]).read_text(encoding="utf-8")
    print(run(project.load(port), source, float(rest[1]) if len(rest) > 1 else 300))
    return 0


if __name__ == "__main__":
    sys.exit(main())
