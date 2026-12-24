#!/usr/bin/env python3
"""The live demo, one numbered step at a time. Every command is real and is shown before it runs.

  demo.sh            what each step does, and where the lab stands now
  demo.sh check      is everything ready (pages, app version, open incidents, AWS)
  demo.sh 1          a developer sends code with a vulnerable library: the gate stops it
  demo.sh 2          the developer fixes it, a reviewer approves: built, signed, deployed
  demo.sh 3          an attacker with a stolen registry password pushes and deploys an image
  demo.sh 4          the operator answers the incident; the attacker tries again
  demo.sh 5          AWS runs the signed image and refuses an unsigned one, then sleeps
  demo.sh reset      back to version 1.0, nothing left open

Steps 1-4 follow each other; step 5 stands alone. Watch the console http://127.0.0.1:18095 while they run.
Credentials come from ~/secrets and Vault, travel only in the environment of the command, and are never printed.
"""
import base64
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
ONPREM = HERE.parent
HOME = Path.home()
WORK = HOME / ".securepipe-demo"            # outside the repository: the developer's clone and the step state
DEV, STOLEN, STATE = WORK / "dev", WORK / "stolen", WORK / "state.json"
BRANCH = "release-1.1"
CONSOLE, APP = "http://127.0.0.1:18095", "http://127.0.0.1:18080/"

spec = importlib.util.spec_from_file_location("rehearse", HERE / "rehearse-case2.py")
gl = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gl)

B, G, Y, R, D, X = "\033[1m", "\033[1;32m", "\033[1;33m", "\033[1;31m", "\033[2m", "\033[0m"
WHO = {"dev": "dev1@laptop", "rev": "reviewer1@office", "atk": "attacker@unknown", "ops": "operator@securepipe"}


def banner(n, title):
    line = "═" * 72
    print(f"\n{B}{line}\n  STEP {n}  {title}\n{line}{X}", flush=True)


def look(*lines):
    print(f"\n{Y}LOOK AT THE CONSOLE  {CONSOLE}{X}")
    for ln in lines:
        print(f"{Y}  ▸ {ln}{X}")
    print(flush=True)


def ok(text):
    print(f"{G}✔ {text}{X}", flush=True)


def bad(text):
    print(f"{R}✘ {text}{X}", flush=True)
    sys.exit(1)


def load():
    return json.loads(STATE.read_text()) if STATE.exists() else {}


def save(**kv):
    WORK.mkdir(mode=0o700, exist_ok=True)
    st = load(); st.update(kv)
    STATE.write_text(json.dumps(st))


def dev_env():
    auth = base64.b64encode(f"dev1:{gl.token('dev1')}".encode()).decode()
    return {"GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "http.https://gitlab.lab.local/.extraheader",
            "GIT_CONFIG_VALUE_0": f"Authorization: Basic {auth}", "GIT_TERMINAL_PROMPT": "0"}


def run(who, cmd, expect=0):
    """Show the command as typed by that person, run it for real, return (code, output)."""
    print(f"{G}{WHO[who]}{X} $ {B}{cmd}{X}", flush=True)
    cwd, env = {"dev": (DEV, dev_env()), "atk": (WORK, {"DOCKER_CONFIG": str(STOLEN)})}.get(who, (ONPREM, {}))
    p = subprocess.run(["bash", "-c", cmd], cwd=cwd, env={**os.environ, "PATH": f"{HOME}/.local/bin:{os.environ['PATH']}", **env},
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if p.stdout.strip():
        print(f"{D}{p.stdout.rstrip()}{X}", flush=True)
    if expect is not None and (p.returncode == 0) != (expect == 0):
        bad(f"unexpected result (exit {p.returncode})")
    return p.returncode, p.stdout


def root_api(path, data=None, method="GET"):
    req = urllib.request.Request("https://gitlab.lab.local/api/v4/projects/1" + path, method=method,
                                 headers={"PRIVATE-TOKEN": (HOME / "secrets/gitlab-pat").read_text().strip(), "Content-Type": "application/json"},
                                 data=json.dumps(data).encode() if data is not None else None)
    with urllib.request.urlopen(req, context=gl.CTX, timeout=30) as r:
        return json.loads(r.read() or "null")


def app_version():
    try:
        with urllib.request.urlopen(APP, timeout=5) as r:
            return json.loads(r.read()).get("version")
    except (OSError, ValueError):
        return None


def wait_pipeline(sha, ref=None, label="pipeline"):
    """Wait with one live line: which job runs now, how many are done."""
    t0, pipe = time.time(), None
    while time.time() - t0 < 30 * 60:
        found = gl.api("dev1", f"/pipelines?sha={sha}" + (f"&ref={ref}" if ref else ""))
        if found:
            pipe = found[0]
            jobs = gl.api("dev1", f"/pipelines/{pipe['id']}/jobs?per_page=50")
            done = sum(j["status"] in ("success", "failed", "skipped", "canceled") for j in jobs)
            now = ", ".join(j["name"] for j in jobs if j["status"] == "running") or pipe["status"]
            print(f"\r  {label} #{pipe['id']}: {done}/{len(jobs)} jobs done · now: {now:<38} {int(time.time() - t0):>4}s", end="", flush=True)
            if pipe["status"] in ("success", "failed", "canceled", "skipped"):
                print(flush=True)
                return pipe, jobs
        time.sleep(10)
    print(); bad("the pipeline did not finish in 30 minutes")


def close_branch():
    for mr in gl.api("dev1", f"/merge_requests?source_branch={BRANCH}&state=opened"):
        gl.api("dev1", f"/merge_requests/{mr['iid']}", {"state_event": "close"}, "PUT")
    try:
        gl.api("dev1", f"/repository/branches/{BRANCH}", method="DELETE")
    except urllib.error.HTTPError:
        pass


def fresh_clone():
    shutil.rmtree(DEV, ignore_errors=True)
    WORK.mkdir(mode=0o700, exist_ok=True)
    gl.git(WORK, "clone", "-q", gl.URL, str(DEV))
    for k, v in {"user.name": "dev1", "user.email": "dev1@lab.local", "gpg.format": "ssh", "commit.gpgsign": "true",
                 "user.signingkey": f"{HOME}/secrets/dev1-signing", "http.sslCAInfo": f"{HOME}/lab-certs/lab-rootCA.pem"}.items():
        gl.git(DEV, "config", k, v)
    gl.git(DEV, "switch", "-q", "-c", BRANCH)


def open_incidents():
    return root_api("/issues?labels=admission-deny&state=opened&per_page=20")


# ------------------------------------------------------------------ steps
def check():
    banner("0", "Is the lab ready?")
    good = True

    def row(name, fine, detail):
        nonlocal good
        good &= fine
        print(f"  {G + '✔' if fine else R + '✘'}{X} {name:<22} {detail}")
    try:
        urllib.request.urlopen(CONSOLE, timeout=5)
        row("Console", True, CONSOLE)
    except OSError:
        row("Console", False, f"not answering: bash {ONPREM}/console/start.sh start")
    v = app_version()
    row("App on the cluster", v == "1.0", f"version {v}" + ("" if v == "1.0" else "  →  demo.sh reset"))
    inc = open_incidents()
    row("Open incidents", not inc, "none" if not inc else ", ".join(f"#{i['iid']}" for i in inc) + "  →  demo.sh reset")
    running = gl.api("dev1", "/pipelines?status=running")
    row("Pipelines running", not running, "none" if not running else ", ".join(f"#{p['id']}" for p in running))
    key = subprocess.run(["aws", "configure", "list-profiles"], capture_output=True, text=True).stdout.split()
    row("AWS rights", "securepipe-key" in key, "operator key, no sign-in needed" if "securepipe-key" in key else "run onprem/aws/operator/make-key.sh once")
    print(f"\n  {B}Pages{X}   Console {CONSOLE} · GitLab https://gitlab.lab.local · Harbor https://harbor.lab.local · Vault https://vault.lab.local")
    print(f"  {B}Logins{X}  user names and passwords are in ~/secrets (one file each); nothing is printed here")
    print(f"\n{(G + 'READY') if good else (R + 'NOT READY: fix the lines marked ✘')}{X}\n")
    return good


def step1():
    banner(1, "A developer sends code with a vulnerable library")
    if app_version() != "1.0":
        bad("the app must be at version 1.0 first: demo.sh reset")
    close_branch()
    fresh_clone()
    run("dev", "sed -i 's/\"version\": \"1.0\"/\"version\": \"1.1\"/' app/app.py")
    run("dev", 'echo "django==1.11.0" >> requirements.txt')
    run("dev", 'git commit -qam "Release 1.1 with django" && git log --oneline -1')
    run("dev", f"git push -o merge_request.create -u origin {BRANCH}")
    sha = gl.git(DEV, "rev-parse", "HEAD")
    look("Latest pipeline: who sent it, which commit, which step runs now",
         "It will stop at Gate. Click the red step, then View log: the four critical flaws are listed")
    pipe, jobs = wait_pipeline(sha, label="merge request pipeline")
    failed = [j["name"] for j in jobs if j["status"] == "failed" and not j.get("allow_failure")]
    mr = gl.api("dev1", f"/merge_requests?source_branch={BRANCH}&state=opened")
    save(mr=mr[0]["iid"] if mr else None)
    if pipe["status"] == "failed" and "quality-gate" in failed:
        ok(f"stopped at the quality gate (pipeline #{pipe['id']}): nothing was built, nothing was signed")
    else:
        bad(f"expected a stop at quality-gate, got {pipe['status']} {failed}")


def step2():
    banner(2, "The developer fixes it, a reviewer approves, the pipeline releases")
    iid = load().get("mr")
    if not iid or not DEV.exists():
        bad("run step 1 first")
    run("dev", "sed -i '/django/d' requirements.txt")
    run("dev", 'git commit -qam "Remove vulnerable django" && git log --oneline -1')
    run("dev", "git push")
    sha = gl.git(DEV, "rev-parse", "HEAD")
    look("The same merge request runs again and passes the gate")
    pipe, _ = wait_pipeline(sha, label="merge request pipeline")
    if pipe["status"] != "success":
        bad(f"merge request pipeline #{pipe['id']} {pipe['status']}")
    ok("merge request pipeline green")
    print(f"\n{D}  The writer cannot approve their own change. Another person does:{X}")
    run("rev", f"python3 demo/review.py approve {iid}")
    mr = gl.api("dev1", f"/merge_requests/{iid}")
    look("A pipeline on main: Build, Sign and Deploy turn green one by one",
         "Images: the new image carries a signature, an SBOM and provenance")
    pipe, _ = wait_pipeline(mr["merge_commit_sha"] or mr["sha"], "main", label="main pipeline")
    if pipe["status"] != "success":
        bad(f"main pipeline #{pipe['id']} {pipe['status']}")
    subprocess.run(["bash", str(HERE / "start-gui.sh")], capture_output=True, timeout=180)  # forward to the new pod
    run("dev", f"curl -s {APP}")
    if app_version() == "1.1":
        ok("version 1.1 is live, and it is signed")
    else:
        bad("the app does not answer 1.1")


def step3():
    banner(3, "An attacker with a stolen registry password")
    sys.path.insert(0, str(ONPREM / "portal"))
    import lab_actions
    STOLEN.mkdir(parents=True, mode=0o700, exist_ok=True)
    lab_actions._robot_config(STOLEN)       # the CI robot's password, as a thief would hold it
    img = f"harbor.lab.local/securepipe/app-hotfix:{time.strftime('%H%M')}"
    subprocess.run(f"c=$(docker create alpine:3.20) && docker export $c | docker import - {img} >/dev/null; docker rm $c >/dev/null",
                   shell=True, check=True)
    save(image=img, since=time.time())
    before = {i["iid"] for i in open_incidents()}
    print(f"{D}  The password works, so the registry takes the image:{X}")
    run("atk", f"docker push {img}")
    print(f"\n{D}  But the cluster checks the signature before it runs anything:{X}")
    code, out = run("atk", f"kubectl -n securepipe-app set image deployment/securepipe-app app={img}", expect=None)
    if code == 0 or "no matching signatures" not in out:
        bad("the cluster did not refuse the unsigned image")
    ok("refused: the image has no signature from our Vault key")
    look("Open incidents: a new incident names this image and the reason",
         "Click it: the time line shows when it was blocked")
    for _ in range(30):
        new = [i for i in open_incidents() if i["iid"] not in before]
        if new:
            save(incident=new[0]["iid"])
            ok(f"incident #{new[0]['iid']} opened {int(time.time() - load()['since'])} s after the attempt")
            return
        time.sleep(3)
    bad("no incident opened within 90 seconds")


def step4():
    banner(4, "The operator answers, the attacker tries again")
    st = load()
    if not st.get("incident"):
        bad("run step 3 first")
    run("ops", f"python3 scripts/incident.py respond {st['incident']}")
    look("The incident moves to Resolved, with who acted and after how long")
    print(f"{D}  The stolen password was changed, so the second try fails at the door:{X}")
    code, out = run("atk", f"docker push {st['image']}", expect=None)
    subprocess.run(["docker", "rmi", st["image"]], capture_output=True)
    shutil.rmtree(STOLEN, ignore_errors=True)
    if code != 0:
        ok("refused: the stolen password no longer works")
    else:
        bad("the registry still accepted the stolen password")


def step5():
    banner(5, "AWS runs the signed image and refuses an unsigned one")
    profiles = subprocess.run(["aws", "configure", "list-profiles"], capture_output=True, text=True).stdout.split()
    prof = "securepipe-key" if "securepipe-key" in profiles else "securepipe"
    lbs = subprocess.run(["aws", "elbv2", "describe-load-balancers", "--profile", prof, "--region", "ap-southeast-2",
                          "--query", "length(LoadBalancers)", "--output", "text"], capture_output=True, text=True).stdout.strip()
    if lbs in ("", "0", "None"):
        print(f"{Y}  AWS is asleep. Waking it takes about 6 minutes and one click: approve the deploy on GitHub")
        print(f"  https://github.com/zahardlazy/securepipe-demo/actions (Review deployments → production → Approve){X}")
        run("ops", "scripts/aws-demo.sh up")
    run("ops", "scripts/aws-demo.sh deploy")
    code, out = run("ops", "scripts/aws-demo.sh fake")
    ok("AWS ran our signed image and never started the unsigned one")
    if sys.stdin.isatty():
        input(f"\n{Y}Press Enter to put AWS to sleep (stops the hourly charge)…{X}")
    run("ops", "scripts/aws-demo.sh sleep")


def reset():
    banner("R", "Back to the start")
    close_branch()
    for i in open_incidents():
        root_api(f"/issues/{i['iid']}/notes", {"body": "Closed by demo.sh reset."}, "POST")
        root_api(f"/issues/{i['iid']}", {"state_event": "close"}, "PUT")
        ok(f"incident #{i['iid']} closed")
    shutil.rmtree(WORK, ignore_errors=True)
    if app_version() != "1.0":
        print(f"{D}  Releasing 1.0 again through a merge request (about 10 minutes):{X}")
        run("ops", "python3 demo/video/restore.py")
    check()


STEPS = {"check": check, "1": step1, "2": step2, "3": step3, "4": step4, "5": step5, "reset": reset}

if __name__ == "__main__":
    arg = sys.argv[1] if len(sys.argv) > 1 else ""
    if arg not in STEPS:
        print(__doc__)
        st = load()
        print(f"Now: app version {app_version()}, open incidents {len(open_incidents())}" +
              (f", merge request !{st['mr']}" if st.get("mr") else "") + (f", incident #{st['incident']}" if st.get("incident") else ""))
        sys.exit(0 if not arg else 2)
    t0 = time.time()
    STEPS[arg]()
    print(f"{D}  ({int(time.time() - t0)} s){X}")
