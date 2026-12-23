"""Opt-in foreground test: only the dedicated local fixture receives synthetic text."""
import json
import subprocess
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

native = Path(__file__).resolve().parents[1]
build = native / "build-compat-check"
probe = build / "SpeakOrally.app/Contents/MacOS/SpeakOrally"
token = uuid.uuid4().hex
lock = threading.Lock()
state = {"revision": 0, "kind": "plain", "finished": False}
snapshot = {"revision": -1, "value": ""}
page = (build / "input-fixture.html").read_text()
controller = """<script>
let revision=-1;
const timer=setInterval(async()=>{try{
 const response=await fetch('state',{cache:'no-store'});const command=await response.json();
 if(command.finished){clearInterval(timer);return;}
 if(command.revision!==revision){revision=command.revision;resetField(command.kind);}
 const element=document.getElementById(command.kind);
 await fetch('snapshot',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({revision,value:element.isContentEditable?element.textContent:element.value})});
}catch{}},100);
</script>"""
page = page.replace("</html>", controller + "</html>").encode()

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path == f"/{token}/index.html":
            payload, mime = page, "text/html; charset=utf-8"
        elif self.path == f"/{token}/state":
            with lock:
                payload = json.dumps(state).encode()
            mime = "application/json"
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(payload)

    def do_POST(self):
        if self.path != f"/{token}/snapshot":
            self.send_error(404)
            return
        length = int(self.headers.get("Content-Length", "0"))
        if length > 2048:
            self.send_error(413)
            return
        try:
            value = json.loads(self.rfile.read(length))
            if value.get("revision") == state["revision"]:
                with lock:
                    snapshot.update(value)
        except (ValueError, TypeError):
            self.send_error(400)
            return
        self.send_response(204)
        self.end_headers()

server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
url = f"http://127.0.0.1:{server.server_port}/{token}/index.html"
results = []
try:
    subprocess.run(["/usr/bin/open", "-a", "Google Chrome", url], check=True)
    for kind in ["plain", "multi", "rich"]:
        for iteration in range(1, 4):
            subprocess.run(["/usr/bin/open", "-a", "Google Chrome"], check=True)
            with lock:
                state.update(kind=kind, revision=state["revision"] + 1)
                revision = state["revision"]
            deadline = time.monotonic() + 8
            while snapshot["revision"] != revision and time.monotonic() < deadline:
                time.sleep(0.1)
            if snapshot["revision"] != revision:
                raise RuntimeError("Dedicated fixture did not acknowledge the selected input")
            completed = subprocess.run([str(probe), "--insertion-probe"], text=True, capture_output=True, timeout=25)
            entry = {"control": kind, "iteration": iteration, "passed": completed.returncode == 0,
                     "probe": completed.stdout.strip()}
            results.append(entry)
            print(json.dumps(entry, ensure_ascii=False), flush=True)
            if completed.returncode:
                raise RuntimeError("Insertion failed; matrix stopped to preserve diagnostic evidence")
    print("PASS browser plain, multiline and rich text: 9 verified insertions", flush=True)
finally:
    with lock:
        state["finished"] = True
    time.sleep(0.3)
    server.shutdown()
    server.server_close()
    (build / "browser-matrix-results.json").write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n")
