#!/usr/bin/env python3
"""Rehearse "case 2" of demo-3-loi.md end to end, without any clicking.

dev1 opens an MR with a vulnerable dependency (quality gate must fail), fixes it
and changes the app version (MR goes green), reviewer1 approves and merges, the
main pipeline builds, signs and deploys, and the running app answers with the new
version. A second MR reverts the version, so the lab ends as it started.
Takes about 25 minutes. Tokens are read from ~/secrets and never printed.
"""
import base64, json, os, ssl, subprocess, sys, tempfile, time, urllib.error, urllib.parse, urllib.request
from pathlib import Path

HOME = Path.home()
REPO = HOME / "securepipe-demo"
BASE = "https://gitlab.lab.local/api/v4/projects/1"
URL = "https://gitlab.lab.local/securepipe/securepipe-demo.git"
CTX = ssl.create_default_context(cafile=str(HOME / "lab-certs/lab-rootCA.pem"))
NEW = "xanh-la-47"


def token(who):
    return (HOME / "secrets" / f"gitlab-{who}-pat").read_text().strip()


def api(who, path, data=None, method="GET"):
    req = urllib.request.Request(BASE + path, method=method, headers={"PRIVATE-TOKEN": token(who),
                                 "Content-Type": "application/json"},
                                 data=json.dumps(data).encode() if data is not None else None)
    with urllib.request.urlopen(req, context=CTX, timeout=30) as resp:
        return json.loads(resp.read() or "null")


def git(cwd, *args):
    auth = base64.b64encode(f"dev1:{token('dev1')}".encode()).decode()
    env = dict(os.environ, GIT_CONFIG_COUNT="1", GIT_CONFIG_KEY_0="http.https://gitlab.lab.local/.extraheader",
               GIT_CONFIG_VALUE_0=f"Authorization: Basic {auth}", GIT_TERMINAL_PROMPT="0")
    return subprocess.run(["git", "-C", str(cwd), "-c", f"http.sslCAInfo={HOME}/lab-certs/lab-rootCA.pem", *args],
                          check=True, capture_output=True, text=True, env=env, timeout=120).stdout.strip()


def commit(wt, message):
    git(wt, "-c", "user.name=dev1", "-c", "user.email=dev1@lab.local", "-c", "gpg.format=ssh",
        "-c", f"user.signingkey={HOME}/secrets/dev1-signing", "commit", "-q", "-S", "-am", message)
    return git(wt, "rev-parse", "HEAD")


def wait_pipeline(sha, ref=None, minutes=25):
    end = time.time() + minutes * 60
    while time.time() < end:
        found = api("dev1", f"/pipelines?sha={sha}" + (f"&ref={ref}" if ref else ""))
        if found and found[0]["status"] in ("success", "failed", "canceled", "skipped"):
            return found[0]
        time.sleep(15)
    sys.exit(f"FAIL: no finished pipeline for {sha[:8]}")


def check(ok, text):
    print(("PASS: " if ok else "FAIL: ") + text, flush=True)
    if not ok:
        sys.exit(1)


def merge(iid):
    api("reviewer1", f"/merge_requests/{iid}/approve", {}, "POST")
    for _ in range(20):  # GitLab recomputes mergeability shortly after the pipeline ends
        try:
            return api("reviewer1", f"/merge_requests/{iid}/merge", {"should_remove_source_branch": True}, "PUT")
        except urllib.error.HTTPError as exc:
            if exc.code not in (405, 406, 409, 422):
                raise
            time.sleep(10)
    check(False, f"MR !{iid} could not be merged")


def app_version(expected):
    subprocess.run(["bash", str(REPO / "onprem/demo/start-gui.sh")], capture_output=True, timeout=180)
    body = ""
    for _ in range(12):
        try:
            with urllib.request.urlopen("http://127.0.0.1:18080/", timeout=5) as resp:
                body = resp.read().decode().strip()
            if expected in body:
                break
        except OSError:
            pass
        time.sleep(10)
    check(expected in body, f"running app answers {body}")


def set_version(wt, old, new):
    path = wt / "app/app.py"
    text = path.read_text()
    check(f'"version": "{old}"' in text, f"app/app.py holds version {old}")
    path.write_text(text.replace(f'"version": "{old}"', f'"version": "{new}"'))


def deliver(wt, branch, iid, sha, version):
    pipe = wait_pipeline(sha)
    check(pipe["status"] == "success", f"MR !{iid} pipeline #{pipe['id']} {pipe['status']}")
    merged = merge(iid)
    msha = merged.get("merge_commit_sha") or merged["sha"]
    check(merged["state"] == "merged", f"reviewer1 approved and merged MR !{iid} (server hook accepted {msha[:8]})")
    pipe = wait_pipeline(msha, "main")
    check(pipe["status"] == "success", f"main pipeline #{pipe['id']} {pipe['status']} (build, sign, verify, deploy)")
    app_version(version)


def open_branch(root, branch):
    wt = root / branch.replace("/", "-")
    git(REPO, "fetch", "-q", URL, "main")
    git(REPO, "worktree", "add", "-q", "--detach", str(wt), "FETCH_HEAD")
    return wt


def new_mr(branch, title):
    return api("dev1", "/merge_requests", {"source_branch": branch, "target_branch": "main", "title": title}, "POST")["iid"]


def main():
    root = Path(tempfile.mkdtemp(prefix="rehearse-"))
    trees = []
    try:
        wt = open_branch(root, "demo/loi-thu-vien")
        trees.append(wt)
        with open(wt / "requirements.txt", "a") as fh:
            fh.write("django==1.11.0\n")
        sha = commit(wt, "demo: them django==1.11.0")
        git(wt, "push", "-q", "-f", URL, "HEAD:refs/heads/demo/loi-thu-vien")
        iid = new_mr("demo/loi-thu-vien", "demo: thu vien dinh CVE")
        pipe = wait_pipeline(sha)
        failed = [j["name"] for j in api("dev1", f"/pipelines/{pipe['id']}/jobs?per_page=50") if j["status"] == "failed"]
        check(pipe["status"] == "failed" and failed == ["quality-gate"],
              f"vulnerable MR !{iid} pipeline #{pipe['id']} stopped at {failed}")
        git(wt, "checkout", "-q", "HEAD~1", "--", "requirements.txt")
        set_version(wt, "1.0", NEW)
        sha = commit(wt, f"fix: go django loi, doi version sang {NEW}")
        git(wt, "push", "-q", URL, "HEAD:refs/heads/demo/loi-thu-vien")
        deliver(wt, "demo/loi-thu-vien", iid, sha, NEW)

        wt = open_branch(root, "demo/revert-version")
        trees.append(wt)
        set_version(wt, NEW, "1.0")
        sha = commit(wt, "demo: tra version ve 1.0")
        git(wt, "push", "-q", "-f", URL, "HEAD:refs/heads/demo/revert-version")
        deliver(wt, "demo/revert-version", new_mr("demo/revert-version", "demo: revert version"), sha, '"1.0"')
        print("=== RESULT: PASS ===")
    finally:
        for wt in trees:
            subprocess.run(["git", "-C", str(REPO), "worktree", "remove", "--force", str(wt)], capture_output=True)


if __name__ == "__main__":
    main()
