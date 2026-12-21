"""Local bridge to Roblox Studio's built-in StudioMCP proxy.

  python studio_bridge.py serve          # optional daemon for repeated commands
  python studio_bridge.py tools          # list the tools Studio exposes
  python studio_bridge.py call NAME '{"json":"args"}'   # call a tool
  python studio_bridge.py call NAME @file.json          # arguments from a file
  python studio_bridge.py lua Edit|Client|Server file.luau|-   # run Luau in that data model
  python studio_bridge.py play | stop | state | log
  python studio_bridge.py open place.rbxlx   # save and close the open place, then open the file
  python studio_bridge.py doc URL [query]    # fetch a page through Studio

Environment:
  GODOTBLOX_STUDIO_NAME    with several Studio windows open, the start of the name of the one to
                           use, such as "Minimal.rbxlx"
  GODOTBLOX_BRIDGE_IMAGE   where an image returned by a tool is saved (default bridge_image.png)
"""
import atexit, glob, json, os, subprocess, sys, threading, time, urllib.error, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = 13777


def find_exe():
    if sys.platform == "darwin":
        for root in ("/Applications", os.path.expanduser("~/Applications")):
            exe = os.path.join(root, "RobloxStudio.app", "Contents", "MacOS", "StudioMCP")
            if os.access(exe, os.X_OK):
                return exe
        raise SystemExit("StudioMCP not found in RobloxStudio.app")
    base = os.path.join(os.environ["LOCALAPPDATA"], "Roblox", "Versions")
    hits = sorted(glob.glob(os.path.join(base, "*", "StudioMCP.exe")), key=os.path.getmtime)
    if not hits:
        raise SystemExit("StudioMCP.exe not found")
    return hits[-1]


class Mcp:
    def __init__(self):
        self.lock = threading.Lock()
        self.pending = {}
        self.next_id = 1
        self.start()

    def start(self):
        self.p = subprocess.Popen([find_exe(), "--stdio"], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        threading.Thread(target=self.reader, daemon=True).start()
        self.request("initialize", {"protocolVersion": "2024-11-05", "capabilities": {},
                                    "clientInfo": {"name": "godotblox", "version": "0.1"}})
        self.notify("notifications/initialized")

    def reader(self):
        for line in self.p.stdout:
            try:
                msg = json.loads(line)
            except Exception:
                continue
            ev = self.pending.get(msg.get("id"))
            if ev:
                ev["msg"] = msg
                ev["ev"].set()

    def close(self):
        self.p.stdin.close()
        try:
            self.p.wait(timeout=3)
        except subprocess.TimeoutExpired:
            self.p.terminate()
            self.p.wait()

    def notify(self, method, params=None):
        obj = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            obj["params"] = params
        with self.lock:
            self.p.stdin.write((json.dumps(obj) + "\n").encode())
            self.p.stdin.flush()

    def request(self, method, params=None, timeout=600):
        with self.lock:
            rid = self.next_id
            self.next_id += 1
            slot = {"ev": threading.Event()}
            self.pending[rid] = slot
            obj = {"jsonrpc": "2.0", "id": rid, "method": method}
            if params is not None:
                obj["params"] = params
            self.p.stdin.write((json.dumps(obj) + "\n").encode())
            self.p.stdin.flush()
        if not slot["ev"].wait(timeout):
            self.pending.pop(rid, None)
            return {"error": {"message": "bridge timeout"}}
        self.pending.pop(rid, None)
        return slot["msg"]


def dispatch(mcp, path, body):
    if path == "/tools":
        return mcp.request("tools/list", timeout=30)
    if path == "/call":
        return mcp.request("tools/call", {"name": body["name"], "arguments": body.get("arguments", {})},
                           timeout=body.get("timeout", 600))
    return {"error": {"message": "unknown path"}}


def serve():
    mcp = Mcp()

    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
            res = dispatch(mcp, self.path, body)
            data = json.dumps(res).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()


_direct = None


def post(path, obj, timeout=660):
    global _direct
    if _direct is None:
        req = urllib.request.Request(f"http://127.0.0.1:{PORT}{path}", data=json.dumps(obj).encode())
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return json.loads(r.read())
        except urllib.error.URLError as exc:
            # Only fall back if no connection was made. A timed-out call might
            # already have changed the place and must never be replayed.
            if not isinstance(exc.reason, ConnectionRefusedError):
                raise
        _direct = Mcp()
        atexit.register(_direct.close)
        if path == "/call":
            # Studio registers asynchronously with a newly started proxy.
            deadline = time.monotonic() + min(timeout, 6)
            while True:
                listing = dispatch(_direct, "/call", {"name": "list_roblox_studios", "timeout": 5})
                if "error" in listing or listing["result"].get("isError"):
                    return listing
                if json.loads(text_of(listing)).get("studios") or time.monotonic() >= deadline:
                    break
                time.sleep(.25)
            if obj["name"] == "list_roblox_studios":
                return listing
    return dispatch(_direct, path, obj)


_studio_id = None


def studio_id():
    """Studio instances get a fresh id whenever a place is opened; look it up per invocation."""
    global _studio_id
    if _studio_id is None:
        # With several Studio windows open, GODOTBLOX_STUDIO_NAME picks the one whose listed
        # name starts with it. Windows register with a new proxy one after another, so wait
        # briefly for the wanted one.
        want = os.environ.get("GODOTBLOX_STUDIO_NAME")
        deadline = time.monotonic() + 15
        while True:
            res = post("/call", {"name": "list_roblox_studios", "arguments": {}})
            txt = res["result"]["content"][0]["text"]
            studios = json.loads(txt)["studios"]
            if want is not None:
                studios = [s for s in studios if str(s.get("name", "")).startswith(want)]
            if studios or want is None or time.monotonic() >= deadline:
                break
            time.sleep(.5)
        if not studios:
            raise SystemExit("no Studio instance connected")
        _studio_id = studios[0]["id"]
    return _studio_id


def call(name, args=None, timeout=660):
    args = dict(args or {})
    if name != "list_roblox_studios" and "studio_id" not in args:
        args["studio_id"] = studio_id()
    return post("/call", {"name": name, "arguments": args, "timeout": timeout}, timeout=timeout + 30)


def text_of(res):
    if "error" in res:
        return "ERROR: " + json.dumps(res["error"])
    return "\n".join(c.get("text", "") for c in res.get("result", {}).get("content", []) if c.get("type") == "text")


def show(res):
    if "error" in res:
        print("ERROR:", json.dumps(res["error"], indent=1))
        return
    result = res.get("result", {})
    if "tools" in result:
        for t in result["tools"]:
            print("==", t["name"], "--", (t.get("description") or "")[:3000])
            print("   schema:", json.dumps(t.get("inputSchema", {}))[:3000])
        return
    if result.get("isError"):
        print("TOOL ERROR")
    for c in result.get("content", []):
        if c.get("type") == "text":
            print(c["text"])
        elif c.get("type") == "image":
            import base64
            out = os.environ.get("GODOTBLOX_BRIDGE_IMAGE", "bridge_image.png")
            with open(out, "wb") as f:
                f.write(base64.b64decode(c["data"]))
            print(f"[image saved to {out}]")
        else:
            print(json.dumps(c)[:2000])


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    if len(sys.argv) < 2 or sys.argv[1] in ("-h", "--help"):
        print(__doc__)
        sys.exit(0 if len(sys.argv) > 1 else 2)
    cmd = sys.argv[1]
    if cmd == "serve":
        serve()
    elif cmd == "tools":
        show(post("/tools", {}))
    elif cmd == "call":
        arg = sys.argv[3] if len(sys.argv) > 3 else "{}"
        if arg.startswith("@"):
            arg = open(arg[1:], encoding="utf-8").read()
        show(call(sys.argv[2], json.loads(arg)))
    elif cmd == "lua":
        # lua <Edit|Client|Server> <file.luau | - >  : run a Luau file in the given datamodel
        dm = sys.argv[2]
        src = sys.stdin.read() if sys.argv[3] == "-" else open(sys.argv[3], encoding="utf-8").read()
        show(call("execute_luau", {"code": src, "datamodel_type": dm}))
    elif cmd == "play":
        show(call("start_stop_play", {"is_start": True}))
    elif cmd == "stop":
        show(call("start_stop_play", {"is_start": False}))
    elif cmd == "state":
        show(call("get_studio_state"))
    elif cmd == "log":
        show(call("get_console_output"))
    elif cmd == "open":
        # open <place file>: save+close whatever is open (local scratch places only), then open the file
        st = text_of(call("get_studio_state"))
        if "Play" in st or "Run" in st:
            call("start_stop_play", {"is_start": False})
            time.sleep(2)
        call("save_place")
        print(text_of(call("close_place"))[:200])
        _studio_id = None
        time.sleep(2)
        print(text_of(call("open_place", {"file_path": os.path.abspath(sys.argv[2])}))[:300])
    elif cmd == "doc":
        # doc <url> [query]
        a = {"url": sys.argv[2]}
        if len(sys.argv) > 3:
            a["query"] = sys.argv[3]
            a["context_lines"] = 12
        show(call("http_get", a))
    elif cmd == "raw":
        print(json.dumps(post("/call", {"name": sys.argv[2], "arguments": json.loads(sys.argv[3] if len(sys.argv) > 3 else "{}")}))[:20000])
    else:
        raise SystemExit(f"unknown command {cmd}\n{__doc__}")
