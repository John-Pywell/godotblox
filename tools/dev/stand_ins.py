"""What a game uses of Godot's API that the runtime only has a stand-in for.

    python tools/dev/stand_ins.py [--port DIR] [--sites N]

Takes the native methods, properties and singleton members that the scripts use
(generated/res/_report.json, written by the transpiler) and the node and resource types of the
scenes with their properties (as dev/survey.py counts them), and asks the runtime which of them
it implements (dev/stand_ins.luau). Prints the others, most used first:

    class     (for `new`) the class has only its data
    method    a call warns and returns the default of its type
    property  the value is kept, and nothing acts on it
    signal    it is never emitted
    unknown   Godot has no such member, or the class of the value was not recognized

Calls whose receiver the transpiler could not tell (`dyn_method` in the report) are not listed.
Build the port first: python tools/build.py --port DIR --no-assets --no-place.
"""
import argparse
import collections
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import project  # noqa: E402

USES = ("native_method", "native_prop_read", "native_prop_write", "native_signal", "native_static_call", "singleton_member")
SCENES = ("node_props", "sub_props", "res_props")


def used(port) -> dict[str, list[str]]:
    """Every "Class.member" the game uses, with the places that do."""
    found = collections.defaultdict(list)
    report = json.loads((Path(port.res) / "_report.json").read_text(encoding="utf-8"))
    for kind in USES:
        for member, sites in report[kind].items():
            found[member] += sites or ["(somewhere)"]
    for name in report["native_new"]:
        found[f"{name}.new"] += report["native_new"][name]
    survey = Path(port.build) / "survey.json"
    subprocess.run([sys.executable, str(Path(__file__).with_name("survey.py")), "--port", str(port.dir)],
        stdout=subprocess.DEVNULL, check=True)
    counts = json.loads(survey.read_text(encoding="utf-8"))
    for kind in SCENES:
        for name, properties in counts[kind].items():
            if name.startswith("<"):
                continue
            for member, count in properties.items():
                if "/" not in member and "#" not in member and member != "script":
                    found[f"{name}.{member}"] += [f"scenes ({count})"] * count
    return found


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    project.add_argument(ap)
    ap.add_argument("--sites", type=int, default=1, help="how many of the places that use it to print")
    args = ap.parse_args(argv)
    port = project.load(args.port)
    uses = used(port)
    handle, name = tempfile.mkstemp(suffix=".json")
    try:
        with os.fdopen(handle, "w", encoding="utf-8") as f:
            json.dump(sorted(uses), f)
        out = subprocess.run([str(project.exe("lune")), "run", str(Path(__file__).with_suffix(".luau")), str(port.dir), name],
            capture_output=True, text=True, encoding="utf-8")
    finally:
        os.unlink(name)
    if out.returncode != 0:
        print(out.stdout + out.stderr, file=sys.stderr)
        return 1
    stands = json.loads(out.stdout.splitlines()[-1]) or {}
    for member in sorted(stands, key=lambda m: (-len(uses[m]), m)):
        places = list(dict.fromkeys(uses[member]))[:args.sites]
        print(f"{len(uses[member]):5}  {stands[member]:8}  {member:60}  {', '.join(places)}")
    print(f"{len(uses)} members used, {len(stands)} of them stand-ins")
    return 0


if __name__ == "__main__":
    sys.exit(main())
