#!/usr/bin/env python3
"""Host side of the demo recording: four real shells, and the page the recorder films.

The recorder names a command, the shell of that person types it and runs it for real. Only the commands in
build() can be run. Listens on 127.0.0.1 and ends with the recorder. Credentials reach the shells through
their environment or a private folder, never through the screen, and are removed at the end.
"""
import base64
import fcntl
import importlib.util
import json
import os
import pty
import re
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
ONPREM = HERE.parent.parent
HOME = Path.home()
sys.path.insert(0, str(ONPREM / "portal"))
import lab_actions  # noqa: E402

spec = importlib.util.spec_from_file_location("rehearse", HERE.parent / "rehearse-case2.py")
rehearse = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rehearse)

PORT, COLS, ROWS = 18097, 104, 17
BRANCH = "release-1.1"
IMG = f"harbor.lab.local/securepipe/app-hotfix:{time.strftime('%H%M')}"
FONTS = ONPREM / "console/frontend/node_modules/@gitlab/fonts"
FONT = {"mono": FONTS / "gitlab-mono/GitLabMono.woff2", "sans": FONTS / "gitlab-sans/GitLabSans.woff2"}
DONE = re.compile(rb"\x1b\]777;(\d+)\x07")
probe = {"ok": 0, "fail": 0, "on": False}


def build(name, arg):
    return {
        "clear": "clear",
        "version": "sed -i 's/\"version\": \"1.0\"/\"version\": \"1.1\"/' app/app.py",
        "library": 'echo "django==1.11.0" >> requirements.txt',
        "commit": 'git commit -qam "Release 1.1 with django" && git log --oneline -1',
        "push": f"git push -o merge_request.create -u origin {BRANCH}",
        "unlibrary": "sed -i '/django/d' requirements.txt",
        "fix": 'git commit -qam "Remove vulnerable django" && git log --oneline -1',
        "push2": "git push",
        "merge": f"python3 demo/review.py approve {int(arg or 0)}",
        "curl": "curl http://127.0.0.1:18080/",
        "image": f"docker push {IMG}",
        "deploy": f"kubectl -n securepipe-app set image deployment/securepipe-app app={IMG}",
        "respond": f"python3 demo/incident.py respond {int(arg or 0)}",
        "awsdeploy": "scripts/aws-demo.sh deploy",
        "awsfake": "scripts/aws-demo.sh fake",
    }[name]


typed = []  # when each key was typed: the video puts a key sound there


class Shell:
    def __init__(self, prompt, cwd, env):
        self.buf, self.lock = b"", threading.Lock()
        self.pid, self.fd = pty.fork()
        if not self.pid:
            os.chdir(cwd)
            keep = {k: os.environ[k] for k in ("HOME", "USER", "LANG") if k in os.environ}
            os.execve("/bin/bash", ["bash", "--norc", "--noprofile", "-i"], {
                **keep, "TERM": "xterm-256color", "PATH": f"{HOME}/.local/bin:/usr/local/bin:/usr/bin:/bin", "GIT_PAGER": "cat",
                "HISTFILE": "/dev/null", "PS1": f"\\[\\e[1;32m\\]{prompt}\\[\\e[0m\\] $ ", "PROMPT_COMMAND": 'printf "\\033]777;%s\\007" $?', **env})
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLS, 0, 0))
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        try:
            while chunk := os.read(self.fd, 65536):
                self.buf += chunk
        except OSError:
            pass

    def run(self, cmd, timeout=900):
        with self.lock:
            start, seen = len(self.buf), len(DONE.findall(self.buf))
            for ch in cmd:
                typed.append([time.time(), "key"])
                os.write(self.fd, ch.encode())
                time.sleep(0.035)
            time.sleep(0.5)
            t0 = time.time()
            typed.append([t0, "enter"])
            os.write(self.fd, b"\r")
            while len(DONE.findall(self.buf)) <= seen:
                if time.time() - t0 > timeout:
                    raise TimeoutError(cmd)
                time.sleep(0.05)
            took = time.time() - t0
            out = re.sub(r"\x1b\][^\x07]*\x07|\x1b\[[0-9;?]*[A-Za-z]", "", self.buf[start:].decode("utf-8", "replace"))
            return {"code": int(DONE.findall(self.buf)[-1]), "out": out, "seconds": took}


def watch_app():
    """Ask the application for its page once a second while the attack goes on."""
    while True:
        if probe["on"]:
            try:
                with urllib.request.urlopen("http://127.0.0.1:18080/", timeout=3) as r:
                    probe["ok" if r.status == 200 else "fail"] += 1
            except Exception:
                probe["fail"] += 1
        time.sleep(1)


def pipeline_of(sha, ref=None):
    found = rehearse.api("dev1", f"/pipelines?sha={sha}" + (f"&ref={ref}" if ref else ""))
    return found[0] if found else {}


def query(name, arg):
    if name == "mr":
        sha = rehearse.git(dev, "rev-parse", "HEAD")
        mrs = rehearse.api("dev1", f"/merge_requests?source_branch={BRANCH}&state=opened")
        return {"iid": mrs[0]["iid"] if mrs else None, "pipeline": pipeline_of(sha)}
    if name == "main":
        mr = rehearse.api("dev1", f"/merge_requests/{int(arg)}")
        return {"state": mr["state"], "pipeline": pipeline_of(mr["merge_commit_sha"] or mr["sha"], "main") if mr["state"] == "merged" else {}}
    if name == "forward":  # the port-forward points at the old pod after a release
        subprocess.run(["bash", str(HERE.parent / "start-gui.sh")], capture_output=True, timeout=180)
        return {}
    if name == "watch":
        probe.update(ok=0, fail=0, on=True)
    return probe


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def send(self, body, kind="application/json"):
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.headers.get("Sec-Fetch-Site") not in (None, "none", "same-origin"):
            return self.send_error(403)
        parts = self.path.strip("/").split("/")
        try:
            if parts == [""]:
                return self.send((HERE / "stage.html").read_bytes(), "text/html; charset=utf-8")
            if parts[0] == "font":
                return self.send(FONT[parts[1]].read_bytes(), "font/woff2")
            if parts[0] == "out":
                return self.send(shells[parts[1]].buf[int(parts[2]):], "application/octet-stream")
            if parts[0] == "run":
                return self.send(json.dumps(shells[parts[1]].run(build(parts[2], parts[3] if len(parts) > 3 else None))).encode())
            if parts[0] == "typed":
                return self.send(json.dumps(typed).encode())
            if parts[0] == "ask":
                return self.send(json.dumps(query(parts[1], parts[2] if len(parts) > 2 else None)).encode())
        except BrokenPipeError:
            return None
        except Exception as exc:
            print(f"{self.path}: {type(exc).__name__} {exc}", file=sys.stderr, flush=True)
            return self.send_error(500)
        self.send_error(404)


root = Path(tempfile.mkdtemp(prefix="sp-demo-"))
stolen, dev, shells, code = root / "stolen", root / "securepipe-demo", {}, 1
try:
    stolen.mkdir(mode=0o700)
    lab_actions._robot_config(stolen)
    # a plain one-platform image, so that the push prints only what matters
    subprocess.run(f"c=$(docker create alpine:3.20) && docker export $c | docker import - {IMG}; docker rm $c", shell=True, check=True, capture_output=True)
    rehearse.git(root, "clone", "-q", rehearse.URL, str(dev))
    for k, v in {"user.name": "dev1", "user.email": "dev1@lab.local", "gpg.format": "ssh", "commit.gpgsign": "true",
                 "user.signingkey": f"{HOME}/secrets/dev1-signing", "http.sslCAInfo": f"{HOME}/lab-certs/lab-rootCA.pem"}.items():
        rehearse.git(dev, "config", k, v)
    rehearse.git(dev, "switch", "-q", "-c", BRANCH)
    auth = base64.b64encode(f"dev1:{rehearse.token('dev1')}".encode()).decode()
    shells = {
        "dev": Shell("dev1@laptop", dev, {"GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "http.https://gitlab.lab.local/.extraheader",
                                          "GIT_CONFIG_VALUE_0": f"Authorization: Basic {auth}", "GIT_TERMINAL_PROMPT": "0"}),
        "rev": Shell("reviewer1@office", ONPREM, {}),
        "atk": Shell("attacker@unknown", root, {"DOCKER_CONFIG": str(stolen)}),
        "ops": Shell("operator@securepipe", ONPREM, {}),
    }
    threading.Thread(target=watch_app, daemon=True).start()
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    print(f"image {IMG}, branch {BRANCH}", flush=True)
    code = subprocess.run(sys.argv[1:]).returncode
finally:
    for s in shells.values():
        os.kill(s.pid, signal.SIGKILL)
    for mr in rehearse.api("dev1", f"/merge_requests?source_branch={BRANCH}&state=opened"):
        rehearse.api("dev1", f"/merge_requests/{mr['iid']}", {"state_event": "close"}, "PUT")
        rehearse.git(dev, "push", "-q", "origin", "--delete", BRANCH)
    subprocess.run(["docker", "rmi", IMG], capture_output=True)
    shutil.rmtree(root, ignore_errors=True)
sys.exit(code)
