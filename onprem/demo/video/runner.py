#!/usr/bin/env python3
"""Host side of the demo recording: four real shells.

capture.js names a command, the shell of that person runs it for real and its output is noted with its times. Only the commands in
build() can be run. Listens on 127.0.0.1 and ends with the capture. Credentials reach the shells through
their environment or a private folder, never through the screen, and are removed at the end.
"""
import base64
import fcntl
import importlib.util
import json
import os
import pty
import re
import shlex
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
TAG = time.strftime("%H%M")
IMG = f"harbor.lab.local/securepipe/app-hotfix:{TAG}"
PART = os.environ.get("PART", "build")
M2 = "sp-m2sim"                  # machine 2: the production worker in VLAN 200 (sp-node-m2)
CA = HOME / "lab-certs/lab-rootCA.pem"
KANIKO = "gcr.io/kaniko-project/executor:v1.24.0-debug"
DONE = re.compile(rb"\x1b\]777;(\d+)\x07")
probe = {"ok": 0, "fail": 0, "on": False}


def build(name, arg):
    return {
        "nc": 'for t in "gitlab.lab.local 443" "vault.lab.local 8200" "harbor.lab.local 443" "192.168.20.100 6443"; do nc -zv -w 3 $t; done',
        "diff": "git diff -U0",
        "commit": 'git commit -qam "Release 1.1 with django" && git log --oneline -1',
        "push": f"git push -o merge_request.create -u origin {BRANCH}",
        "fix": 'git commit -qam "Remove vulnerable django" && git log --oneline -1',
        "push2": "git push",
        "curl": "curl https://app.lab.local/",
        # mallory, root on machine 2 (VLAN 200) with the CI registry secret and a kubeconfig taken from an admin
        "image": f'skopeo copy --dest-creds "$REG_USER:$REG_PASS" docker-archive:app.tar docker://{IMG}',
        "deploy": f"kubectl -n securepipe-app set image deployment/securepipe-app app={IMG}",
        # on-call
        "delete": f"curl -s -u \"admin:$HARBOR_PASSWORD\" -X DELETE -w 'HTTP %{{http_code}}\\n' https://harbor.lab.local/api/v2.0/projects/securepipe/repositories/app-hotfix/artifacts/{TAG}",
        "rotate": "scripts/rotate-credentials.py --all",
        # on-call, from ops01: the release running on-prem, checked on ECR, then deployed to ECS
        "digest": "DIGEST=$(kubectl -n securepipe-app get deploy securepipe-app -o jsonpath='{.spec.template.spec.containers[0].image}' | cut -d@ -f2) && echo $DIGEST",
        # every proof stored with the image on ECR that verifies against the project key: signature, SBOM, provenance, scan
        "verify": 'cosign verify --key cosign.pub --insecure-ignore-tlog=true "$REPO@$DIGEST" 2>/dev/null | jq -r ".[].critical.type"',
        "release": 'jq --arg img "$REPO@$DIGEST" \'.containerDefinitions[0].image = $img\' task.json > release.json && '
                   'REV=$(aws ecs register-task-definition --cli-input-json file://release.json --query taskDefinition.revision --output text) && echo revision $REV',
        "allow": 'aws ecs wait services-stable --cluster "$PREFIX-cluster" --services "$PREFIX-service" && aws logs tail "/aws/lambda/$PREFIX-admission" --since 10m | grep -oE "(ALLOW|DENY) .*" | tail -1 | cut -d" " -f1,3-',
        # mallory again, from her own machine on the Internet, with AWS keys of the account
        "ecrpush": f'docker push "$REPO:{TAG}" | tail -1',
        "ecrdigest": f'DIGEST=$(aws ecr describe-images --repository-name "${{REPO#*/}}" --image-ids imageTag={TAG} --query "imageDetails[0].imageDigest" --output text) && echo $DIGEST',
        "taskdef": 'jq --arg img "$REPO@$DIGEST" \'.containerDefinitions[0].image = $img\' task.json > hotfix.json && '
                   'REV=$(aws ecs register-task-definition --cli-input-json file://hotfix.json --query taskDefinition.revision --output text) && echo revision $REV',
        "update": 'aws ecs update-service --cluster "$PREFIX-cluster" --service "$PREFIX-service" --task-definition "$PREFIX-demo:$REV" --query "service.deployments[0].rolloutState" --output text',
        "stable": 'aws ecs wait services-stable --cluster "$PREFIX-cluster" --services "$PREFIX-service" && aws logs tail "/aws/lambda/$PREFIX-admission" --since 10m | grep -oE "(ALLOW|DENY) .*" | tail -2 | cut -d" " -f1,3-',
        "albcurl": 'curl -s "http://$ALB/"',
    }[name]


WSL = "/mnt/c/WINDOWS/system32/wsl.exe"


class Shell:
    # netns: run the shell inside that network namespace (the developer workstation is sp-dev, VLAN 10),
    # entered as root through wsl.exe and dropped back to this user
    def __init__(self, prompt, cwd, env, netns=None, argv=None):
        self.buf, self.lock, self.log = b"", threading.Lock(), []
        keep = {k: os.environ[k] for k in ("HOME", "USER", "LANG") if k in os.environ}
        full = {**keep, "TERM": "xterm-256color", "PATH": f"{ONPREM}/bin:{HOME}/.local/bin:/usr/local/bin:/usr/bin:/bin", "GIT_PAGER": "cat",
                "HISTFILE": "/dev/null", "PS1": f"\\[\\e[1;32m\\]{prompt}\\[\\e[0m\\] $ ", "PROMPT_COMMAND": 'printf "\\033]777;%s\\007" $?', **env}
        if netns:   # wsl.exe mangles arguments with spaces or quotes: the environment goes in a private rc file
            rc = Path(cwd).parent / f".rc-{netns}"
            rc.write_text("".join(f"export {k}={shlex.quote(v)}\n" for k, v in full.items()) + f"cd {shlex.quote(str(cwd))}\n")
            rc.chmod(0o600)
        self.pid, self.fd = pty.fork()
        if not self.pid and argv:   # env goes to the child by name only (docker exec -e NAME), never on a command line
            os.execvpe(argv[0], argv, {**os.environ, **env})
        if not self.pid:
            os.chdir(cwd)
            if not netns:
                os.execve("/bin/bash", ["bash", "--norc", "--noprofile", "-i"], full)
            os.execv(WSL, ["wsl.exe", "-d", "Ubuntu-24.04", "-u", "root", "--", "ip", "netns", "exec", netns, "runuser", "-u", os.environ["USER"], "--",
                           "env", "-i", f"HOME={HOME}", "TERM=xterm-256color", "bash", "--rcfile", str(rc), "--noprofile", "-i"])
        if netns:   # the shell inside echoes what is typed; the outer terminal must not echo it a second time
            a = termios.tcgetattr(self.fd); a[3] &= ~termios.ECHO; termios.tcsetattr(self.fd, termios.TCSANOW, a)
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLS, 0, 0))
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        try:
            while chunk := os.read(self.fd, 65536):
                if b"\x1b[6n" in chunk:   # wsl.exe asks where the cursor is and waits for the answer
                    os.write(self.fd, b"\x1b[1;1R")
                self.log.append((time.time(), len(self.buf)))
                self.buf += chunk
        except OSError:
            pass

    def run(self, cmd, timeout=900):
        with self.lock:
            seen = len(DONE.findall(self.buf))
            os.write(self.fd, cmd.encode())
            time.sleep(0.4)             # the echo of the command; film.js types it on screen itself
            start = len(self.buf)
            t0 = time.time()
            os.write(self.fd, b"\r")
            while len(DONE.findall(self.buf)) <= seen:
                if time.time() - t0 > timeout:
                    raise TimeoutError(cmd)
                time.sleep(0.05)
            took = time.time() - t0
            time.sleep(0.3)             # the next prompt
            raw = self.buf
            marks = [(t, at) for t, at in self.log if at >= start]
            chunks = [[round(max(0.0, t - t0), 3), base64.b64encode(raw[at:(marks[i + 1][1] if i + 1 < len(marks) else len(raw))]).decode()]
                      for i, (t, at) in enumerate(marks)]
            out = re.sub(r"\x1b\][^\x07]*\x07|\x1b\[[0-9;?]*[A-Za-z]", "", raw[start:].decode("utf-8", "replace"))
            return {"cmd": cmd, "code": int(DONE.findall(raw)[-1]), "out": out, "seconds": took, "chunks": chunks}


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
    if name == "edit":   # what dev1 changes in the editor; the terminal then shows it with git diff
        app, req = dev / "app/app.py", dev / "requirements.txt"
        if arg == "release":
            app.write_text(app.read_text().replace('"version": "1.0"', '"version": "1.1"'))
            req.write_text(req.read_text() + "django==1.11.0\n")
        else:
            req.write_text("".join(l for l in req.read_text().splitlines(True) if "django" not in l))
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
            if parts[0] == "run":
                return self.send(json.dumps(shells[parts[1]].run(build(parts[2], parts[3] if len(parts) > 3 else None))).encode())
            if parts[0] == "ask":
                return self.send(json.dumps(query(parts[1], parts[2] if len(parts) > 2 else None)).encode())
        except BrokenPipeError:
            return None
        except Exception as exc:
            print(f"{self.path}: {type(exc).__name__} {exc}", file=sys.stderr, flush=True)
            return self.send_error(500)
        self.send_error(404)


def m2(cmd, **kw):
    return subprocess.run(["docker", "exec", M2, "bash", "-c", cmd], capture_output=True, text=True, **kw)


def aws_env():
    out = subprocess.run(["bash", str(ONPREM / "scripts/aws-demo.sh"), "env"], capture_output=True, text=True, check=True, cwd=ONPREM.parent).stdout
    e = dict(l.split("=", 1) for l in out.split())
    return {"AWS_PROFILE": e["PROFILE"], "AWS_REGION": e["REGION"], "AWS_DEFAULT_REGION": e["REGION"], "AWS_PAGER": "",
            "PREFIX": e["PREFIX"], "REPO": e["REPO"], "ALB": e["ALB"]}


def aws(*args):
    return subprocess.run(["aws", *args], capture_output=True, text=True, env={**os.environ, **AWS})


root = Path(tempfile.mkdtemp(prefix="sp-demo-"))
stolen, dev, shells, code, AWS = root / "stolen", root / "securepipe-demo", {}, 1, {}
try:
    stolen.mkdir(mode=0o700)
    lab_actions._robot_config(stolen)
    user, secret = base64.b64decode(json.loads((stolen / "config.json").read_text())["auths"]["harbor.lab.local"]["auth"]).decode().split(":", 1)
    # a plain one-platform image, so that the push prints only what matters
    subprocess.run(f"c=$(docker create alpine:3.20) && docker export $c | docker import - {IMG}; docker rm $c", shell=True, check=True, capture_output=True)
    rehearse.git(root, "clone", "-q", rehearse.URL, str(dev))
    for k, v in {"user.name": "dev1", "user.email": "dev1@lab.local", "gpg.format": "ssh", "commit.gpgsign": "true",
                 "user.signingkey": f"{HOME}/secrets/dev1-signing", "http.sslCAInfo": str(CA)}.items():
        rehearse.git(dev, "config", k, v)
    rehearse.git(dev, "switch", "-q", "-c", BRANCH)
    auth = base64.b64encode(f"dev1:{rehearse.token('dev1')}".encode()).decode()
    prompt = lambda who, end="$": f"\\[\\e[1;32m\\]{who}\\[\\e[0m\\] {end} "
    done = 'printf "\\033]777;%s\\007" $?'
    shells = {
        "dev": Shell("dev1@laptop", dev, {"GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "http.https://gitlab.lab.local/.extraheader",
                                          "GIT_CONFIG_VALUE_0": f"Authorization: Basic {auth}", "GIT_TERMINAL_PROMPT": "0",
                                          "CURL_CA_BUNDLE": str(CA)}, netns="sp-dev"),
        "ops": Shell("oncall@ops01", ONPREM, {"HARBOR_PASSWORD": (HOME / "secrets/harbor-admin-password").read_text().strip(),
                                              "CURL_CA_BUNDLE": str(CA)}),
    }
    if PART == "attack":
        # what mallory brought to machine 2: the image, and an admin kubeconfig (the cluster API is in the same VLAN)
        tar = root / "app.tar"
        subprocess.run(["docker", "save", IMG, "-o", str(tar)], check=True)
        subprocess.run(["docker", "cp", str(tar), f"{M2}:/root/app.tar"], check=True, capture_output=True)
        kc = subprocess.run(["kubectl", "config", "view", "--minify", "--raw"], capture_output=True, text=True, check=True).stdout
        kc = re.sub(r"server: https://\S+", "server: https://192.168.20.100:6443\n    tls-server-name: kubernetes", kc)
        m2("mkdir -p /root/.kube && ln -sf /usr/local/bin/k3s /usr/local/bin/kubectl", check=True)
        subprocess.run(["docker", "exec", "-i", M2, "bash", "-c", "umask 077; cat > /root/.kube/config"], input=kc, text=True, check=True)
        shells["atk"] = Shell("root@sp-node-m2", root, {"REG_USER": user, "REG_PASS": secret}, argv=[
            "docker", "exec", "-it", "-w", "/root", "-e", "REG_USER", "-e", "REG_PASS", "-e", "TERM=xterm-256color", "-e", "HISTFILE=/dev/null",
            "-e", f"PS1={prompt('root@sp-node-m2', '#')}", "-e", f"PROMPT_COMMAND={done}", M2, "bash", "--norc", "--noprofile", "-i"])
    if PART == "aws" and not os.environ.get("NO_AWS"):
        AWS = aws_env()
        task = json.loads(aws("ecs", "describe-task-definition", "--task-definition", f"{AWS['PREFIX']}-demo", "--query", "taskDefinition", "--output", "json").stdout)
        keep = ("family", "taskRoleArn", "executionRoleArn", "networkMode", "containerDefinitions", "requiresCompatibilities", "cpu", "memory",
                "runtimePlatform", "ephemeralStorage")
        (root / "task.json").write_text(json.dumps({k: task[k] for k in keep if k in task}, indent=2))
        subprocess.run(["docker", "tag", IMG, f"{AWS['REPO']}:{TAG}"], check=True)
        # ECR credentials come from the Amazon ECR credential helper (taken from the local kaniko image), as on a machine set up for ECR
        (root / "docker").mkdir(mode=0o700); (root / "bin").mkdir()
        subprocess.run(f"c=$(docker create {KANIKO}) && docker cp $c:/kaniko/docker-credential-ecr-login {root / 'bin'}/ && docker rm $c", shell=True, check=True, capture_output=True)
        (root / "docker/config.json").write_text(json.dumps({"credHelpers": {AWS["REPO"].split("/", 1)[0]: "ecr-login"}}))
        shells["atk"] = Shell("mallory@unknown", root, {**AWS, "DOCKER_CONFIG": str(root / "docker"),
                                                        "PATH": f"{root / 'bin'}:{HOME}/.local/bin:/usr/local/bin:/usr/bin:/bin"})
        # the release is already on ECR with its proofs (copied before the take: cosign copy + its OCI referrers)
        subprocess.run(["bash", str(ONPREM / "scripts/aws-demo.sh"), "copy"], check=True, capture_output=True)
        shutil.copy(ONPREM / "k8s/cosign.pub", root / "cosign.pub")
        os.kill(shells["ops"].pid, signal.SIGKILL)
        shells["ops"] = Shell("oncall@ops01", root, {**AWS, "CURL_CA_BUNDLE": str(CA), "DOCKER_CONFIG": str(root / "docker"),
                                                     "PATH": f"{root / 'bin'}:{HOME}/.local/bin:/usr/local/bin:/usr/bin:/bin"})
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
    if PART == "attack":
        m2("rm -rf /root/app.tar /root/.kube")
    if AWS:   # the unsigned revision and image mallory left on AWS
        arn = aws("ecs", "describe-task-definition", "--task-definition", f"{AWS['PREFIX']}-demo", "--query", "taskDefinition.[taskDefinitionArn,containerDefinitions[0].image]", "--output", "text").stdout.split()
        if len(arn) == 2 and "@" in arn[1]:
            digest = arn[1].split("@", 1)[1]
            if aws("ecr", "describe-images", "--repository-name", AWS["REPO"].split("/", 1)[1], "--image-ids", f"imageTag={TAG}").returncode == 0 and digest in aws(
                    "ecr", "describe-images", "--repository-name", AWS["REPO"].split("/", 1)[1], "--image-ids", f"imageTag={TAG}").stdout:
                aws("ecs", "deregister-task-definition", "--task-definition", arn[0])
        aws("ecr", "batch-delete-image", "--repository-name", AWS["REPO"].split("/", 1)[1], "--image-ids", f"imageTag={TAG}")
        subprocess.run(["docker", "rmi", f"{AWS['REPO']}:{TAG}"], capture_output=True)
    subprocess.run(["docker", "rmi", IMG], capture_output=True)
    shutil.rmtree(root, ignore_errors=True)
sys.exit(code)
