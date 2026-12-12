#!/usr/bin/env python3
"""SecurePipe join service: the backend behind the portal's "Add a machine to the lab" template.

Runs on machine 1 as the lab user. Standard library only. No page of its own: the
SecurePipe portal (Red Hat Developer Hub, onprem/portal) is the GUI. The portal reaches
it through its proxy (/api/proxy/securepipe-join), which adds the shared token.

  GET  /api/nodes    machines in the cluster (kubectl) + tunnel state (wg)
  GET  /api/job      the current add/verify job: stage, invite line, checks, log
  POST /api/join     start: invite.sh --json -> find-node.sh -> add-node.sh -> verify-node.sh
  POST /api/verify   start verify-node.sh alone
  POST /api/cancel   stop the running job

Every request needs X-SecurePipe-Token = $JOIN_TOKEN (when set) and a known Host; POST
also needs X-SecurePipe: 1. Progress goes to the portal's bell (notifications API), and
the machines are written as catalog entities to $MACHINES_YAML every 30 s.
"""
import hmac
import json
import os
import sys
import urllib.request
import re
import signal
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
MULTIHOST = HERE.parent
sys.path.insert(0, str(MULTIHOST.parent / "portal"))
import lab_actions  # noqa: E402  demo scenes for the portal templates
import portal_identity  # noqa: E402
PORT = int(os.environ.get("NODES_UI_PORT", "18093"))
KUBECTL = os.environ.get("KUBECTL", str(Path.home() / ".local/bin/kubectl"))
BIND = os.environ.get("NODES_UI_BIND", "127.0.0.1")
TOKEN = os.environ.get("JOIN_TOKEN", "")
ADMINS = set(os.environ.get("PORTAL_ADMINS", "user:default/root").split())
PORTAL = os.environ.get("PORTAL_URL", "http://127.0.0.1:7007")
MACHINES_YAML = os.environ.get("MACHINES_YAML", "")
ALLOWED_HOSTS = {f"127.0.0.1:{PORT}", f"localhost:{PORT}", f"{BIND}:{PORT}"}
STAGE_TEXT = {
    "found": "New machine found on the LAN",
    "tunnel": "WireGuard tunnel up",
    "joined": "New machine joined the K3s cluster",
    "isolation": "VLAN 200 isolation as designed",
    "done": "Checks 5/5 passed",
}


def notify(title, description, severity="normal"):
    """Post to the portal bell; the join never fails because the portal is down."""
    if not TOKEN:
        return
    body = json.dumps({"recipients": {"type": "broadcast"},
                       "payload": {"title": title, "description": description, "severity": severity,
                                   "topic": "securepipe-join", "link": "/catalog?filters[kind]=resource&filters[type]=machine"}})
    req = urllib.request.Request(PORTAL + "/api/notifications/notifications", data=body.encode(), method="POST",
                                 headers={"Content-Type": "application/json", "Authorization": "Bearer " + TOKEN})
    try:
        urllib.request.urlopen(req, timeout=5).read()
    except Exception as exc:
        print("notify failed:", exc, flush=True)

# Log lines that move the job to the next stage (first match wins, order matters).
STAGES = [
    ("found", re.compile(r"machine found at (\S+)")),
    ("tunnel", re.compile(r"\[link\] tunnel up")),
    ("joined", re.compile(r"join token deleted on the server")),
    ("isolation", re.compile(r"isolation and MTU as designed")),
    ("done", re.compile(r"^result: \d+ PASS / 0 FAIL")),
]
ANSI = re.compile(r"\x1b\[[0-9;]*m")


class Job:
    def __init__(self, kind):
        self.kind = kind
        self.id = int(time.time() * 1000)
        self.started = time.time()
        self.ended = None
        self.state = "running"          # running | ok | failed | cancelled
        self.stage = "invite" if kind == "join" else "verify"
        self.stage_times = {self.stage: self.started}
        self.line = None
        self.line_linux = None
        self.host = None
        self.error = None
        self.checks = []                # [{"ok": bool, "text": str}]
        self.log = []                   # [[seconds, text]]
        self.proc = None
        self.lock = threading.Lock()

    def add(self, text):
        text = ANSI.sub("", text.rstrip("\n"))
        with self.lock:
            self.log.append([round(time.time() - self.started, 1), text])
            del self.log[:-800]
            for stage, rx in STAGES:
                m = rx.search(text)
                if m and stage not in self.stage_times:
                    self.stage = stage
                    self.stage_times[stage] = time.time()
                    if stage == "found":
                        self.host = m.group(1)
                    threading.Thread(target=notify, args=(STAGE_TEXT[stage], text[:200]), daemon=True).start()
            m = re.match(r"^(PASS|FAIL)\s+(.*)$", text)
            if m:
                self.checks.append({"ok": m.group(1) == "PASS", "text": m.group(2)})
            if "ERROR" in text and not self.error:
                self.error = text

    def run(self, argv):
        """Run one step; stream its output; return its exit code."""
        if self.state == "cancelled":
            return 1
        self.proc = subprocess.Popen(argv, cwd=MULTIHOST, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                     text=True, bufsize=1, start_new_session=True,
                                     env={**os.environ, "KUBECTL": KUBECTL})
        for line in self.proc.stdout:
            self.add(line)
        return self.proc.wait()

    def cancel(self):
        self.state = "cancelled"
        self.ended = time.time()
        if self.proc and self.proc.poll() is None:
            os.killpg(self.proc.pid, signal.SIGTERM)

    def view(self):
        with self.lock:
            return {
                "id": self.id, "kind": self.kind, "state": self.state, "stage": self.stage,
                "elapsed": round((self.ended or time.time()) - self.started),
                "stage_times": {k: round(v - self.started) for k, v in self.stage_times.items()},
                "line": self.line, "line_linux": self.line_linux, "host": self.host, "error": self.error,
                "checks": list(self.checks), "log": list(self.log),
            }


JOB = None
JOB_LOCK = threading.Lock()


def finish(job, rc):
    job.ended = job.ended or time.time()
    if job.state == "running":
        job.state = "ok" if rc == 0 else "failed"
        if rc != 0 and not job.error:
            job.error = job.log[-1][1] if job.log else f"exit code {rc}"
    what = "Add machine" if job.kind == "join" else "Check machine 2"
    if job.state == "ok":
        notify(f"{what}: done", f"{len([c for c in job.checks if c['ok']])}/{len(job.checks)} checks passed", "normal")
    elif job.state == "failed":
        notify(f"{what}: failed", (job.error or "")[:300], "high")


def join_worker(job):
    out = subprocess.run(["bash", "invite.sh", "--json"], cwd=MULTIHOST, capture_output=True, text=True)
    if out.returncode != 0:
        job.add(out.stderr)
        return finish(job, out.returncode)
    invite = json.loads(out.stdout)
    job.line = invite["line"]
    job.line_linux = invite["line_linux"]
    job.add(f"invite ready (join scripts pinned at {invite['commit'][:12]}); waiting for the new PC")
    found = {}

    def capture(argv):
        rc = job.run(argv)
        for _, text in job.log:
            if text.startswith("FOUND "):
                found["host"] = text.split()[1]
        return rc

    rc = capture(["bash", "find-node.sh", invite["code"], os.environ.get("WAIT_SECONDS", "1800")])
    if rc == 0 and found.get("host"):
        rc = job.run(["bash", "add-node.sh", "ssh", "root@" + found["host"]])
    if rc == 0:
        job.stage = "verify"
        job.stage_times.setdefault("verify", time.time())
        rc = job.run(["bash", "verify-node.sh"])
    finish(job, rc)


def verify_worker(job):
    finish(job, job.run(["bash", "verify-node.sh"]))


def start(kind):
    global JOB
    with JOB_LOCK:
        if JOB and JOB.state == "running":
            return None
        JOB = Job(kind)
        target = join_worker if kind == "join" else verify_worker
        threading.Thread(target=target, args=(JOB,), daemon=True).start()
        return JOB


_nodes_cache = {"t": 0, "v": None}


def nodes():
    if time.time() - _nodes_cache["t"] < 4 and _nodes_cache["v"]:
        return _nodes_cache["v"]
    result = {"nodes": [], "tunnel": None, "error": None}
    try:
        raw = subprocess.run([KUBECTL, "get", "nodes", "-o", "json"], capture_output=True, text=True, timeout=15)
        pods = subprocess.run([KUBECTL, "get", "pods", "-A", "-o", "jsonpath={range .items[*]}{.spec.nodeName}{'\\n'}{end}",
                               "--field-selector", "status.phase=Running"], capture_output=True, text=True, timeout=15)
        per_node = {}
        for n in pods.stdout.split():
            per_node[n] = per_node.get(n, 0) + 1
        for item in json.loads(raw.stdout or '{"items": []}')["items"]:
            meta, st = item["metadata"], item["status"]
            labels = meta.get("labels", {})
            name = meta["name"]
            ready = next((c["status"] == "True" for c in st.get("conditions", []) if c["type"] == "Ready"), False)
            ip = next((a["address"] for a in st.get("addresses", []) if a["type"] == "InternalIP"), "")
            machine = labels.get("securepipe.lab/machine")
            result["nodes"].append({
                "name": name,
                "machine": f"Machine {machine[1:]}" if machine and machine.startswith("m") else "Machine 1",
                "role": "control plane" if "node-role.kubernetes.io/control-plane" in labels else "worker",
                "ready": ready, "ip": ip,
                "kernel": st.get("nodeInfo", {}).get("kernelVersion", ""),
                "version": st.get("nodeInfo", {}).get("kubeletVersion", ""),
                "created": meta.get("creationTimestamp", ""),
                "pods": per_node.get(name, 0),
                "taints": [t["key"] for t in item.get("spec", {}).get("taints", [])],
            })
        if raw.returncode != 0:
            result["error"] = raw.stderr.strip()[:300] or "kubectl failed"
    except Exception as exc:  # the page shows the reason instead of a blank table
        result["error"] = str(exc)[:300]
    try:
        wg = subprocess.run(["wsl.exe", "-d", "Ubuntu-24.04", "-u", "root", "--", "wg", "show", "sp-wg0", "dump"],
                            capture_output=True, text=True, timeout=15, stdin=subprocess.DEVNULL)
        rows = [r.split("\t") for r in wg.stdout.replace("\r", "").splitlines()[1:]]
        if rows:
            r = rows[0]
            hs = int(r[4]) if r[4].isdigit() else 0
            result["tunnel"] = {"endpoint": r[2], "handshake_age": int(time.time()) - hs if hs else None,
                                "rx": int(r[5]), "tx": int(r[6])}
    except Exception:
        pass
    _nodes_cache.update(t=time.time(), v=result)
    return result


def machines_yaml(result):
    docs = []
    for n in result["nodes"]:
        state = "Ready" if n["ready"] else "NotReady"
        docs.append({
            "apiVersion": "backstage.io/v1alpha1", "kind": "Resource",
            "metadata": {
                "name": n["name"], "title": f'{n["machine"]} · {n["name"]}',
                "description": f'{n["role"]}, {state}, IP {n["ip"]}, {n["pods"]} pod, kubelet {n["version"]}, kernel {n["kernel"]}',
                "tags": [n["machine"].lower().replace("á", "a").replace(" ", "-"), state.lower()],
                "labels": {"securepipe.lab/ready": str(n["ready"]).lower()},
                "links": [{"url": "http://127.0.0.1:14466/c/main/nodes/" + n["name"], "title": "Headlamp", "icon": "dashboard"}],
            },
            "spec": {"type": "machine", "owner": "group:default/securepipe", "system": "securepipe",
                     "dependsOn": [] if n["role"] == "control plane" else ["resource:default/k3s-cluster"]},
        })
    return "\n---\n".join(json.dumps(d, ensure_ascii=False) for d in docs) + "\n"


def machines_writer():
    while True:
        try:
            result = nodes()
            if result["nodes"]:
                tmp = MACHINES_YAML + ".tmp"
                Path(tmp).write_text(machines_yaml(result), encoding="utf-8")
                os.replace(tmp, MACHINES_YAML)
        except Exception as exc:
            print("machines writer:", exc, flush=True)
        time.sleep(30)


class Handler(BaseHTTPRequestHandler):
    server_version = "securepipe-nodes"

    def log_message(self, *args):
        pass

    def send(self, code, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Security-Policy", "default-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self' 'unsafe-inline'")
        self.end_headers()
        self.wfile.write(data)

    def demo(self, method):
        path, _, query = self.path.partition("?")
        n = min(int(self.headers.get("Content-Length") or 0), 65536)
        body = self.rfile.read(n) if method == "POST" and n else b""
        res = lab_actions.handle(method, path, query, body)
        return self.send(*res) if res else self.send(404, {"error": "not found"})

    def guard(self):
        if self.headers.get("Host") not in ALLOWED_HOSTS:
            self.send(403, {"error": "bad Host"})
            return False
        if TOKEN and not hmac.compare_digest(self.headers.get("X-SecurePipe-Token", ""), TOKEN):
            self.send(403, {"error": "bad token"})
            return False
        # Only operations started in the portal get here, with the signed-in user's identity.
        try:
            self.user = portal_identity.caller(self.headers.get("Authorization", ""), PORTAL)
        except portal_identity.Denied as exc:
            print(f"DENIED {self.command} {self.path}: {exc}", flush=True)
            self.send(403, {"error": str(exc)})
            return False
        if self.command == "POST":
            print(f"{time.strftime('%F %T')} {self.user} {self.command} {self.path}", flush=True)
        if self.path == "/api/join" and self.user not in ADMINS:
            self.send(403, {"error": f"{self.user} may not add machines (portal-admin only)"})
            return False
        return True

    def do_GET(self):
        if not self.guard():
            return
        if self.path.startswith("/api/demo/"):
            return self.demo("GET")
        if self.path == "/api/nodes":
            return self.send(200, nodes())
        if self.path == "/api/job":
            return self.send(200, JOB.view() if JOB else {"state": "idle"})
        self.send(404, {"error": "not found"})

    def do_POST(self):
        if not self.guard():
            return
        if self.headers.get("X-SecurePipe") != "1":
            return self.send(403, {"error": "missing X-SecurePipe header"})
        if self.path.startswith("/api/demo/"):
            return self.demo("POST")
        if self.path in ("/api/join", "/api/verify"):
            job = start("join" if self.path == "/api/join" else "verify")
            if not job:
                return self.send(409, {"error": "a job is already running"})
            # the portal template shows the paste lines from this reply, so wait for them
            for _ in range(600):
                if job.kind != "join" or job.line or job.state != "running":
                    break
                time.sleep(0.1)
            return self.send(202 if job.state != "failed" else 500, job.view())
        if self.path == "/api/cancel":
            if JOB and JOB.state == "running":
                JOB.cancel()
            return self.send(200, JOB.view() if JOB else {"state": "idle"})
        self.send(404, {"error": "not found"})


if __name__ == "__main__":
    if MACHINES_YAML:
        threading.Thread(target=machines_writer, daemon=True).start()
    print(f"SecurePipe join service on {BIND}:{PORT}", flush=True)
    ThreadingHTTPServer((BIND, PORT), Handler).serve_forever()
