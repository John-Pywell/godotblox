"""Upload the pictures and sounds of a build to Roblox through Open Cloud, and keep the asset map
that names the uploads (see cloud_assets.py).

    python tools/upload_assets.py [--port DIR] --map MAP.json [--only images|audio] [--limit N]
                                  [--workers N] [--group ID]
    python tools/upload_assets.py [--port DIR] --map MAP.json --recheck

Roblox reviews most uploads after they are made: --recheck asks it again for every recorded upload
not approved yet, records the answers, and names the files of any it rejected.

The files are the ones Studio's content folder holds for a Studio build (tools/assets.py copies
them there). The API key is read from the environment variable ROBLOX_API_KEY, or else from the
file ~/.roblox-api-key; it needs the permission to read and write assets. The uploads belong to
the key's user, or to the group of --group.

A path already in the map is skipped, so the upload can be stopped and run again, unless the
map's id is an upload of other bytes than the file's now. Files with the
same bytes are uploaded once (build/uploads.json remembers each upload by the SHA-256 of its
file, with its moderation state). A picture with no visible pixel is mapped to
{"transparent": true}. The map is read again before each save, so another upload may fill it at
the same time. Meshes are not uploaded here: tools/upload_meshes.py does it in Studio.

Roblox moderates the account that uploads, not only the file: one picture it refuses (a web
address on a sign in a photo is enough) can suspend the account. So a picture is uploaded only
once tools/check_pictures.py has read it and found nothing that leads off Roblox (or the port
lists it as reviewed), and the upload stops at the first request Roblox refuses.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
import threading
import time
import urllib.error
import urllib.request
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import project  # noqa: E402
from assets import find_content_dir  # noqa: E402
from check_pictures import blocked  # noqa: E402
from cloud_assets import required_paths  # noqa: E402
from fsutil import write_text  # noqa: E402

API = "https://apis.roblox.com"
KINDS = {".png": ("Image", "image/png"), ".jpg": ("Image", "image/jpeg"), ".wav": ("Audio", "audio/wav"),
         ".ogg": ("Audio", "audio/ogg"), ".mp3": ("Audio", "audio/mpeg"), ".flac": ("Audio", "audio/flac")}
# Seconds between looks at an upload that Roblox is still processing, and how long to wait for one.
POLL, PATIENCE = 2.0, 600
# Tries of one request that the network or a rate limit failed, and the longest wait between them.
TRIES, LONGEST_WAIT = 8, 120
# Seconds between saves of the map while uploading.
SAVE_EVERY = 15
# Questions about uploads' moderation asked at once.
RECHECK_WORKERS = 5


class Refused(RuntimeError):
    """Roblox refused a request: no other may be sent."""


def api_key() -> str:
    key = os.environ.get("ROBLOX_API_KEY", "").strip()
    if not key:
        path = Path.home() / ".roblox-api-key"
        if path.is_file():
            key = path.read_text(encoding="utf-8").strip()
    if not key:
        raise SystemExit("Set ROBLOX_API_KEY, or save the key in ~/.roblox-api-key")
    return key


class Cloud:
    def __init__(self, key: str):
        self.key = key

    def request(self, method: str, path: str, body: bytes | None = None, content_type: str | None = None,
                auth: bool = True):
        """The JSON answer. Waits and tries again after a rate limit or a failure of the network."""
        for attempt in range(TRIES):
            headers = {"x-api-key": self.key} if auth else {}
            if content_type:
                headers["Content-Type"] = content_type
            req = urllib.request.Request(API + path, data=body, method=method, headers=headers)
            try:
                with urllib.request.urlopen(req, timeout=120) as r:
                    return json.loads(r.read() or b"{}")
            except urllib.error.HTTPError as e:
                text = e.read()[:500].decode("utf-8", "replace")
                if e.code in (401, 403):
                    raise Refused(f"{method} {path}: {e.code} {text}") from None
                if e.code != 429 and e.code < 500:
                    raise RuntimeError(f"{method} {path}: {e.code} {text}") from None
                wait = float(e.headers.get("Retry-After") or 0) or min(2 ** attempt, LONGEST_WAIT)
            except (urllib.error.URLError, TimeoutError, ConnectionError):
                wait = min(2 ** attempt, LONGEST_WAIT)
            time.sleep(wait)
        raise RuntimeError(f"{method} {path}: no answer after {TRIES} tries")

    def user(self) -> int:
        info = self.request("POST", "/api-keys/v1/introspect", json.dumps({"apiKey": self.key}).encode(),
                            "application/json", auth=False)
        return int(info["authorizedUserId"])

    def upload(self, data: bytes, kind: str, mime: str, name: str, creator: dict) -> dict:
        """Upload one file; the finished operation's response (assetId, moderationResult)."""
        boundary = uuid.uuid4().hex
        meta = json.dumps({"assetType": kind, "displayName": name, "description": "",
                           "creationContext": {"creator": creator}})
        body = b"".join([
            f'--{boundary}\r\nContent-Disposition: form-data; name="request"\r\n\r\n{meta}\r\n'.encode(),
            f'--{boundary}\r\nContent-Disposition: form-data; name="fileContent"; filename="{name}"\r\n'
            f'Content-Type: {mime}\r\n\r\n'.encode(), data, f'\r\n--{boundary}--\r\n'.encode()])
        operation = self.request("POST", "/assets/v1/assets", body, f"multipart/form-data; boundary={boundary}")
        end = time.time() + PATIENCE
        while not operation.get("done"):
            if time.time() > end:
                raise RuntimeError(f"upload of {name} still not done after {PATIENCE} s")
            time.sleep(POLL)
            operation = self.request("GET", "/assets/v1/" + operation["path"])
        if "error" in operation:
            raise RuntimeError(f"upload of {name}: {operation['error']}")
        state = operation["response"].get("moderationResult", {}).get("moderationState", "")
        if state == "Rejected":
            raise Refused(f"Roblox rejected the upload of {name} (asset {operation['response'].get('assetId')})")
        return operation["response"]

    def moderation(self, asset_id: str) -> str:
        """The asset's moderation state now (Approved, Reviewing or Rejected)."""
        asset = self.request("GET", f"/assets/v1/assets/{asset_id}?readMask=moderationResult")
        return asset.get("moderationResult", {}).get("moderationState", "")


def recheck(cloud: Cloud, record: dict, ids: dict) -> int:
    """Ask Roblox for the state of each upload not approved yet; 1 when it rejected any."""
    waiting = [r for r in record.values() if r.get("moderation") != "Approved"]
    print(f"Asking about {len(waiting)} uploads not approved yet.", flush=True)
    with ThreadPoolExecutor(max_workers=RECHECK_WORKERS) as pool:
        for r, state in zip(waiting, pool.map(lambda r: cloud.moderation(r["id"]), waiting)):
            r["moderation"] = state
    states = {}
    for r in record.values():
        states[r.get("moderation") or "?"] = states.get(r.get("moderation") or "?", 0) + 1
    print(f"States: {states}")
    rejected = {r["id"] for r in record.values() if r.get("moderation") == "Rejected"}
    for asset in sorted(rejected):
        paths = sorted(path for path, held in ids.items() if held == asset)
        print(f"  rejected: asset {asset}, {', '.join(paths) or 'no longer in the map'}")
    return 1 if rejected else 0


def transparent(path: Path) -> bool:
    from PIL import Image
    with Image.open(path) as image:
        if image.mode not in ("RGBA", "LA", "P"):
            return False
        alpha = image.convert("RGBA").getchannel("A")
        return alpha.getextrema()[1] == 0


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    project.add_argument(ap)
    ap.add_argument("--map", type=Path, required=True, help="the asset map to fill (made when missing)")
    ap.add_argument("--only", choices=("images", "audio"))
    ap.add_argument("--limit", type=int, default=0, help="upload at most this many files")
    ap.add_argument("--workers", type=int, default=1, help="uploads at once")
    ap.add_argument("--pause", type=float, default=1.0, help="seconds each worker waits after an upload")
    ap.add_argument("--group", type=int, help="upload for this group instead of the key's user")
    ap.add_argument("--content", help="Studio's content folder")
    ap.add_argument("--recheck", action="store_true", help="only ask again about uploads not approved yet")
    args = ap.parse_args(argv)
    port = project.load(args.port)
    if args.recheck:
        record_path = port.build / "uploads.json"
        record = json.loads(record_path.read_text(encoding="utf-8")) if record_path.is_file() else {}
        ids = json.loads(args.map.read_text(encoding="utf-8")) if args.map.is_file() else {}
        status = recheck(Cloud(api_key()), record, ids)
        write_text(str(record_path), json.dumps(record, indent=1, sort_keys=True) + "\n")
        return status
    content = find_content_dir(args.content)
    if content is None:
        raise SystemExit("Roblox Studio's content folder not found: pass --content")
    folder = content / port.content
    ids = json.loads(args.map.read_text(encoding="utf-8")) if args.map.is_file() else {}
    record_path = port.build / "uploads.json"
    record = json.loads(record_path.read_text(encoding="utf-8")) if record_path.is_file() else {}

    # (an id that this tool recorded for other bytes than the file's now is out of date: the file changed)
    uploaded_ids = {r["id"] for r in record.values()}

    def current(path: str) -> bool:
        held = ids.get(path)
        if not held:
            return False
        if not isinstance(held, str) or held not in uploaded_ids or not (folder / path).is_file():
            return True
        done = record.get(hashlib.sha256((folder / path).read_bytes()).hexdigest())
        return done is not None and done["id"] == held

    wanted = []
    for path in required_paths(port):
        suffix = Path(path).suffix.lower()
        if path.startswith("_meshes/") or suffix not in KINDS or current(path):
            continue
        kind = KINDS[suffix][0]
        if args.only and (kind == "Image") != (args.only == "images"):
            continue
        wanted.append(path)
    missing = [p for p in wanted if not (folder / p).is_file()]
    if missing:
        raise SystemExit(f"{len(missing)} files are not in {folder}, including {missing[0]}: run tools/assets.py")
    held_back = {p: why for p, why in blocked(port, folder).items() if p in set(wanted)}
    if held_back:
        first = next(iter(held_back))
        print(f"{len(held_back)} pictures are held back, including {first}: {held_back[first]}", flush=True)
        wanted = [p for p in wanted if p not in held_back]

    cloud = Cloud(api_key())
    creator = {"groupId": str(args.group)} if args.group else {"userId": str(cloud.user())}
    lock = threading.Lock()
    hashing = {}  # sha256 -> the Event that is set when its upload is recorded
    counts = {"uploaded": 0, "reused": 0, "transparent": 0, "failed": 0}
    saved = [time.time()]
    refused = threading.Event()

    def save():
        held = json.loads(args.map.read_text(encoding="utf-8")) if args.map.is_file() else {}
        held.update(ids)
        write_text(str(args.map), json.dumps(dict(sorted(held.items())), ensure_ascii=False, indent=1) + "\n")
        write_text(str(record_path), json.dumps(record, indent=1, sort_keys=True) + "\n")
        saved[0] = time.time()

    def one(path: str):
        if refused.is_set():
            return
        file = folder / path
        kind, mime = KINDS[file.suffix.lower()]
        if kind == "Image" and transparent(file):
            with lock:
                ids[path] = {"transparent": True}
                counts["transparent"] += 1
            return
        data = file.read_bytes()
        digest = hashlib.sha256(data).hexdigest()
        with lock:
            done = record.get(digest)
            waiting = hashing.get(digest)
            mine = done is None and waiting is None
            if mine:
                hashing[digest] = threading.Event()
        if waiting is not None:
            waiting.wait()
            done = record.get(digest)
        if done is None and mine:
            try:
                answer = cloud.upload(data, kind, mime, f"{kind.lower()} {digest[:12]}", creator)
                done = {"id": str(answer["assetId"]), "kind": kind,
                        "moderation": answer.get("moderationResult", {}).get("moderationState", "")}
                with lock:
                    record[digest] = done
                    counts["uploaded"] += 1
            except Refused:
                refused.set()
                raise
            finally:
                hashing[digest].set()
            time.sleep(args.pause)
        elif done is not None:
            with lock:
                counts["reused"] += 1
        if done is None:
            raise RuntimeError(f"no upload of {path}")
        with lock:
            ids[path] = done["id"]
            if time.time() - saved[0] > SAVE_EVERY:
                save()

    todo = wanted[:args.limit] if args.limit else wanted
    print(f"Uploading {len(todo)} of {len(wanted)} files that are not in the map yet.", flush=True)
    started = time.time()
    with ThreadPoolExecutor(max_workers=max(1, args.workers)) as pool:
        futures = {pool.submit(one, path): path for path in todo}
        for n, future in enumerate(futures, 1):
            try:
                future.result()
            except Refused as e:
                counts["failed"] += 1
                print(f"  ! {futures[future]}: {e}\nStopped: Roblox refused it. Upload nothing more before "
                      "seeing why (the account's notices, the Creator Dashboard).", flush=True)
            except Exception as e:  # noqa: BLE001 (one failed file does not stop the others)
                counts["failed"] += 1
                print(f"  ! {futures[future]}: {e}", flush=True)
            if n % 100 == 0:
                print(f"  {n}/{len(todo)} in {time.time() - started:.0f} s {counts}", flush=True)
    with lock:
        save()
    print(f"Done in {time.time() - started:.0f} s: {counts}. The map is {args.map}.")
    held = [r for r in record.values() if r.get("moderation") not in ("Approved", "")]
    if held:
        print(f"{len(held)} uploads are not approved yet ({held[0]['moderation']}, id {held[0]['id']}).")
    return 1 if counts["failed"] or held_back else 0


if __name__ == "__main__":
    sys.exit(main())
