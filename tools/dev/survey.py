"""Survey of what a game's scenes and resources use: node types and their properties,
sub-resource and resource types, animation tracks, signal connections, groups, shader parameters.

    python tools/dev/survey.py [--port DIR] [--out FILE]

Prints the counts and writes the properties used per type to <port>/build/survey.json. Use it
to see what a game needs from the runtime before porting, and what a runtime change can affect.
"""
import argparse, os, sys, re, json, collections
sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import godot_text as gt
import project
import tscn2lua as t2

def norm_key(k):
    k = re.sub(r"\d+:\d+/\d+", "#:#/#", k)
    k = re.sub(r"\d+:\d+", "#:#", k)
    k = re.sub(r"(?<=/)\d+(?=/|$)", "#", k)
    k = re.sub(r"_\d+(?=/|$)", "_#", k)
    return k

node_types = collections.Counter()
node_props = collections.defaultdict(collections.Counter)
sub_types = collections.Counter()
sub_props = collections.defaultdict(collections.Counter)
res_types = collections.Counter()
res_props = collections.defaultdict(collections.Counter)
track_types = collections.Counter()
track_props = collections.Counter()
track_interp = collections.Counter()
track_update = collections.Counter()
track_methods = collections.Counter()
anim_props = collections.Counter()
conn_signals = collections.Counter()
conn_flags = collections.Counter()
ext_types = collections.Counter()
inst_override_props = collections.Counter()
groups = collections.Counter()
anims_keyform = collections.Counter()
shader_params = collections.Counter()
meta = collections.Counter()

def find_method_names(v, out):
    if isinstance(v, gt.GDict):
        items = list(v.items)
        for k, val in items:
            if k == "method":
                out.append(str(val))
            find_method_names(val, out)
    elif isinstance(v, list):
        for x in v:
            find_method_names(x, out)

def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="Survey of what a game's scenes and resources use.")
    project.add_argument(ap)
    ap.add_argument("--out", help="where to write the per-type property counts (default: <port>/build/survey.json)")
    args = ap.parse_args(argv)
    port = project.load(args.port)
    for rel in t2.list_inputs(port):
        if rel == "project.godot":
            continue
        with open(port.source(rel), "rb") as f:
            text = gt.decode_text(f.read())
        pre, secs = gt.parse_document(text)
        head = secs[0]
        for sec in secs[1:]:
            if sec.name == "ext_resource":
                ext_types[str(sec.attrs.get("type"))] += 1
            elif sec.name == "node":
                ty = sec.attrs.get("type")
                if ty is None:
                    ty = "<instance>" if "instance" in sec.attrs else "<override>"
                ty = str(ty)
                node_types[ty] += 1
                for g in (sec.attrs.get("groups") or []):
                    groups[str(g)] += 1
                for k, v in sec.props:
                    if k.startswith("metadata/_") or k in ("editor_description", "__meta__"):
                        continue
                    node_props[ty][norm_key(k)] += 1
                    if k.startswith("metadata/"):
                        meta[k] += 1
            elif sec.name in ("sub_resource", "resource"):
                ty = str(sec.attrs.get("type")) if sec.name == "sub_resource" else str(head.attrs.get("type"))
                (sub_types if sec.name == "sub_resource" else res_types)[ty] += 1
                tgt = sub_props if sec.name == "sub_resource" else res_props
                d = dict(sec.props)
                for k, v in sec.props:
                    tgt[ty][norm_key(k)] += 1
                    if ty == "ShaderMaterial" and k.startswith("shader_parameter/") or k.startswith("shader_param/"):
                        shader_params[k] += 1
                if ty == "Animation":
                    for k, v in sec.props:
                        m = re.match(r"tracks/(\d+)/(\w+)$", k)
                        if not m:
                            anim_props[k + "=" + repr(v)[:20]] += 1 if k in ("loop", "loop_mode", "step") else 0
                            continue
                        idx, what = m.group(1), m.group(2)
                        if what == "type":
                            track_types[str(v)] += 1
                        elif what == "path":
                            p = str(v)
                            prop = p.split(":", 1)[1] if ":" in p else "<node>"
                            tt = str(d.get("tracks/%s/type" % idx))
                            track_props[tt + " :" + prop] += 1
                        elif what == "interp":
                            track_interp[str(v)] += 1
                        elif what == "keys":
                            tt = str(d.get("tracks/%s/type" % idx))
                            if isinstance(v, gt.GDict):
                                dd = {str(a): b for a, b in v.items}
                                if "update" in dd:
                                    track_update[tt + " update=" + str(dd["update"])] += 1
                            if tt == "method":
                                out = []
                                find_method_names(v, out)
                                for mname in out:
                                    track_methods[mname] += 1
            elif sec.name == "connection":
                conn_signals[str(sec.attrs.get("signal"))] += 1
                conn_flags[str(sec.attrs.get("flags"))] += 1

    def dump(title, c, n=400):
        print("==", title, len(c))
        print("  " + ", ".join("%s:%d" % kv for kv in c.most_common(n)))

    dump("ext types", ext_types)
    dump("node types", node_types)
    dump("groups", groups)
    dump("sub types", sub_types)
    dump("res types", res_types)
    dump("track types", track_types)
    dump("track props", track_props)
    dump("track interp", track_interp)
    dump("track update", track_update)
    dump("track methods", track_methods)
    dump("anim props", anim_props)
    dump("conn signals", conn_signals)
    dump("conn flags", conn_flags)
    dump("shader params", shader_params)
    dump("meta", meta)
    out = {
        "node_props": {k: dict(v) for k, v in node_props.items()},
        "sub_props": {k: dict(v) for k, v in sub_props.items()},
        "res_props": {k: dict(v) for k, v in res_props.items()},
    }
    path = args.out or os.path.join(port.build, "survey.json")
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, indent=1, sort_keys=True)
    print("wrote", path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
