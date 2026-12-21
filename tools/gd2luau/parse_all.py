"""Parse every .gd file of the port's Godot project and report syntax errors (parser smoke test).

    python tools/gd2luau/parse_all.py [--port DIR]
"""
import argparse
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import gdparser  # noqa: E402
import project  # noqa: E402


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    project.add_argument(ap)
    port = project.load(ap.parse_args().port)
    files = [rel for rel in port.files() if rel.endswith(".gd")]
    t0 = time.time()
    bad = 0
    stats = {}
    for rel in files:
        try:
            with open(port.source(rel), encoding="utf-8") as fh:
                src = fh.read()
            cls = gdparser.parse(src, rel)
            for m in cls.members:
                stats[type(m).__name__] = stats.get(type(m).__name__, 0) + 1
            if cls.inner:
                stats["inner"] = stats.get("inner", 0) + len(cls.inner)
        except gdparser.GDSyntaxError as e:
            bad += 1
            print("ERR", e)
        except Exception as e:  # noqa: BLE001
            bad += 1
            print("EXC", rel, type(e).__name__, e)
    print(f"{len(files)} files, {bad} failed, {time.time() - t0:.1f}s")
    print(stats)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
