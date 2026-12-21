"""Upload the meshes of a build to Roblox from Studio, and add them to the asset map (see
cloud_assets.py).

    python tools/upload_meshes.py [--port DIR] --map MAP.json [--limit N] [--at-once N]

Open Cloud takes meshes only in Roblox's own form, so Studio uploads them: it reads each
_meshes/<name>.mesh from its content folder (tools/assets.py copies them there) into an
EditableMesh, bones and all, and AssetService:CreatePlatformContentAsync uploads that as a Mesh
for the user signed in to Studio. Studio has to be open in Edit mode with the Studio bridge
running (tools/studio_bridge.py).

A mesh already in the map is skipped, so the upload can be stopped and run again, unless the
map's id is an upload of other bytes than the file's now. Files with the
same bytes are uploaded once (build/uploads-meshes.json remembers each upload by the SHA-256 of
its file). The map is read again before each save, so another upload may fill it at the same time.
The upload stops at the first mesh Roblox refuses for permission (see upload_assets.py).
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import project  # noqa: E402
import studio_bridge as bridge  # noqa: E402
from assets import find_content_dir  # noqa: E402
from cloud_assets import required_paths  # noqa: E402
from fsutil import write_text  # noqa: E402

# Meshes sent to Studio in one call, and how long one call may take.
BATCH, BATCH_TIME = 60, 600
# A rate limit with no time to wait given: seconds to wait.
RATE_WAIT = 30
# Seconds between calls to Studio.
PAUSE = 2

UPLOAD = """
local AssetService = game:GetService("AssetService")
local HttpService = game:GetService("HttpService")
local names = HttpService:JSONDecode(%s)
local root, atOnce = %s, %d
local results, running = {}, 0
for _, name in names do
	while running >= atOnce do
		task.wait()
	end
	running += 1
	task.spawn(function()
		local mesh
		local ok, result = pcall(function()
			mesh = AssetService:CreateEditableMeshAsync(Content.fromUri(root .. name .. ".mesh"), { FixedSize = false })
			return AssetService:CreatePlatformContentAsync(mesh, Enum.AssetType.Mesh, { Name = "mesh " .. string.sub(name, 1, 12) }).Uri
		end)
		if mesh then
			mesh:Destroy()
		end
		if ok then
			results[name] = { uri = result }
		elseif type(result) == "table" then
			results[name] = { error = tostring(result.Code) .. ": " .. tostring(result.Message), retry = result.RetryAfter,
				limited = result.Code == "RateLimited", refused = result.Code == "PermissionDenied" or result.Code == "NotAllowed" }
		else
			results[name] = { error = tostring(result) }
		end
		running -= 1
	end)
end
while running > 0 do
	task.wait()
end
return HttpService:JSONEncode(results)
"""


def save_map(path: Path, mine: dict) -> None:
    ids = json.loads(path.read_text(encoding="utf-8")) if path.is_file() else {}
    ids.update(mine)
    write_text(str(path), json.dumps(dict(sorted(ids.items())), ensure_ascii=False, indent=1) + "\n")


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    project.add_argument(ap)
    ap.add_argument("--map", type=Path, required=True, help="the asset map to fill (made when missing)")
    ap.add_argument("--limit", type=int, default=0, help="upload at most this many meshes")
    ap.add_argument("--at-once", type=int, default=2, help="uploads Studio makes at once")
    ap.add_argument("--content", help="Studio's content folder")
    args = ap.parse_args(argv)
    port = project.load(args.port)
    content = find_content_dir(args.content)
    if content is None:
        raise SystemExit("Roblox Studio's content folder not found: pass --content")
    folder = content / port.content
    ids = json.loads(args.map.read_text(encoding="utf-8")) if args.map.is_file() else {}
    record_path = port.build / "uploads-meshes.json"
    record = json.loads(record_path.read_text(encoding="utf-8")) if record_path.is_file() else {}

    meshes = [p for p in required_paths(port) if p.startswith("_meshes/")]
    missing = [p for p in meshes if not (folder / p).is_file()]
    if missing:
        raise SystemExit(f"{len(missing)} meshes are not in {folder}, including {missing[0]}: run tools/assets.py")
    digests = {p: hashlib.sha256((folder / p).read_bytes()).hexdigest() for p in meshes}
    # (an id that this tool recorded for other bytes than the file's now is out of date: the file changed)
    recorded = set(record.values())
    wanted = [p for p in meshes if not ids.get(p) or (ids[p] in recorded and record.get(digests[p]) != ids[p])]
    mine = {p: record[digests[p]] for p in wanted if digests[p] in record}
    if mine:
        save_map(args.map, mine)
    names = {}  # one path of each digest still to upload -> its digest
    for p in wanted:
        if digests[p] not in record and digests[p] not in names.values():
            names[p] = digests[p]
    todo = list(names)[:args.limit] if args.limit else list(names)
    print(f"Uploading {len(todo)} meshes ({len(mine)} reused, {len(wanted)} not in the map).", flush=True)
    started, failed = time.time(), {}
    root = f"rbxasset://{port.content}/_meshes/"
    queue = list(todo)
    while queue:
        batch, queue = queue[:BATCH], queue[BATCH:]
        stems = [Path(p).stem for p in batch]
        code = UPLOAD % (json.dumps(json.dumps(stems)), json.dumps(root), args.at_once)
        res = bridge.call("execute_luau", {"code": code, "datamodel_type": "Edit"}, timeout=BATCH_TIME)
        text = bridge.text_of(res)
        try:
            results = json.loads(text[text.index("{"):])
        except ValueError:
            raise SystemExit(f"Studio did not answer: {text[:500]}") from None
        wait, refused = 0, None
        for path, stem in zip(batch, stems):
            result = results.get(stem, {"error": "no answer"})
            if "uri" in result:
                asset = result["uri"].removeprefix("rbxassetid://").split("&")[0]
                record[names[path]] = asset
                failed.pop(path, None)
            elif result.get("limited") and failed.get(path, 0) < 5:
                failed[path] = failed.get(path, 0) + 1
                queue.append(path)
                wait = max(wait, float(result.get("retry") or RATE_WAIT))
            else:
                failed[path] = result["error"]
                print(f"  ! {path}: {result['error']}", flush=True)
                if result.get("refused"):
                    refused = path
        write_text(str(record_path), json.dumps(record, indent=1, sort_keys=True) + "\n")
        save_map(args.map, {p: record[digests[p]] for p in wanted if digests[p] in record})
        done = len(todo) - len(queue)
        print(f"  {done}/{len(todo)} in {time.time() - started:.0f} s", flush=True)
        if refused:
            print(f"Stopped: Roblox refused {refused}. Upload nothing more before seeing why (the account's "
                  "notices, the Creator Dashboard).", flush=True)
            return 1
        time.sleep(max(wait, PAUSE))
    errors = {p: e for p, e in failed.items() if isinstance(e, str)}
    print(f"Done in {time.time() - started:.0f} s: {len(todo) - len(errors)} uploaded, {len(errors)} failed. "
          f"The map is {args.map}.")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
