#!/usr/bin/env python3
"""Step-3 verifier: trigger a real pipeline and compare GitLab's own job records with the dashboard every 3 s.
usage: verify_live.py main            -> reviewer1 runs a pipeline on main (full chain)
       verify_live.py mr <branch>     -> dev1 opens an MR for <branch> (MR pipeline)
"""
import json, ssl, sys, time, urllib.request, urllib.error
from pathlib import Path

H = Path.home()
CTX = ssl.create_default_context(cafile=str(H / ".local/share/mkcert/rootCA.pem"))
GL = "https://gitlab.lab.local/api/v4/projects/1"


def dashboard_url(env_path=None):
    path = Path(env_path) if env_path else H / "securepipe-demo/onprem/dashboard/.env"
    port = "18092"
    if path.exists():
        for line in path.read_text().splitlines():
            line = line.strip()
            if line.startswith("PORT="):
                port = line.split("=", 1)[1].strip()
                break
    return f"http://127.0.0.1:{port}"


DASH = dashboard_url()


def req(method, url, token=None, body=None, ctx=CTX):
    h = {"PRIVATE-TOKEN": token} if token else {}
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        h["Content-Type"] = "application/json"
    r = urllib.request.Request(url, data=data, method=method, headers=h)
    try:
        with urllib.request.urlopen(r, context=ctx if url.startswith("https") else None, timeout=20) as x:
            return x.status, json.loads(x.read() or b"null")
    except urllib.error.HTTPError as e:
        return e.code, e.read()[:300].decode(errors="replace")


def start(mode, branch):
    if mode == "main":
        tok = (H / "secrets/gitlab-reviewer1-pat").read_text().strip()
        s, p = req("POST", f"{GL}/pipeline", tok, {"ref": "main"})
        print(f"trigger as reviewer1: POST /pipeline ref=main -> HTTP {s} id={p.get('id') if isinstance(p, dict) else p}")
        return p["id"], None
    tok = (H / "secrets/gitlab-dev1-pat").read_text().strip()
    s, b = req("GET", f"{GL}/repository/branches/{branch.replace('/', '%2F')}", tok)
    print(f"branch {branch}: HTTP {s} commit={b.get('commit', {}).get('short_id') if isinstance(b, dict) else b}")
    s, mr = req("POST", f"{GL}/merge_requests", tok, {"source_branch": branch, "target_branch": "main",
                                                      "title": "Flow Monitor step 3: vulnerable dependency",
                                                      "remove_source_branch": True})
    print(f"MR as dev1: HTTP {s} iid={mr.get('iid') if isinstance(mr, dict) else mr}")
    iid = mr["iid"]
    for _ in range(40):
        s, ps = req("GET", f"{GL}/merge_requests/{iid}/pipelines", tok)
        if ps:
            return ps[0]["id"], iid
        time.sleep(3)
    sys.exit("no MR pipeline appeared")


def main():
    root = (H / "secrets/gitlab-pat").read_text().strip()
    mode = sys.argv[1]
    pid, iid = start(mode, sys.argv[2] if len(sys.argv) > 2 else None)
    print(f"pipeline #{pid}\n")
    t0, last_sig, streak, persistent, finished_polls = time.time(), None, {}, [], 0
    edge_issues = []
    while True:
        _, p = req("GET", f"{GL}/pipelines/{pid}", root)
        _, jobs = req("GET", f"{GL}/pipelines/{pid}/jobs?per_page=100", root)
        gl = {j["name"]: j["status"] for j in jobs}
        _, snap = req("GET", f"{DASH}/api/state")
        dp = (snap.get("pipeline") or {})
        dash = {j["name"]: j["status"] for lane in snap["swimlane"] for j in lane["jobs"]} if dp.get("id") == pid else {}
        nodes = {n["id"]: n for n in snap["nodes"]}
        active = sorted(e["id"] for e in snap["edges"] if e["active"])
        mism = sorted(n for n in gl if gl[n] != dash.get(n))
        if dp.get("id") != pid:
            mism = ["<dashboard not yet on this pipeline>"]
        for n in list(streak):
            if n not in mism:
                streak.pop(n)
        for n in mism:
            streak[n] = streak.get(n, 0) + 1
            if streak[n] == 2:
                persistent.append((round(time.time() - t0), n, gl.get(n), dash.get(n)))
        running = [n for n, st in gl.items() if st == "running"]
        for n in running:
            want = [e["id"] for e in snap["edges"] if e.get("when_job") == n]
            if dp.get("id") == pid and dash.get(n) == "running" and not all(w in active for w in want):
                edge_issues.append((round(time.time() - t0), n, [w for w in want if w not in active]))
            if dp.get("id") == pid and dash.get(n) == "running" and nodes.get(n, {}).get("state") != "running":
                edge_issues.append((round(time.time() - t0), f"node {n} state", nodes.get(n, {}).get("state")))
        sig = json.dumps([p["status"], gl, dash, active])
        if sig != last_sig:
            last_sig = sig
            tl = ", ".join(f"{n}={s}" for n, s in gl.items() if s not in ("created",))
            print(f"t+{round(time.time() - t0):>3}s gitlab #{pid} {p['status']:<8} | {tl}")
            print(f"        dashboard #{dp.get('id')} {dp.get('status')} | mismatch={mism or 'none'} | "
                  f"active edges={active or 'none'} | overall={snap['overall']['state']}")
        if p["status"] in ("success", "failed", "canceled"):
            finished_polls += 1
            if finished_polls >= 3:
                break
        time.sleep(3)
    print(f"\n== result for pipeline #{pid} ({p['status']}) after {round(time.time() - t0)}s ==")
    print("persistent mismatches (>=2 polls):", persistent or "NONE")
    print("running-job edge/node issues:", edge_issues or "NONE")
    print("final dashboard node states vs GitLab:")
    for n, st in gl.items():
        nd = nodes.get(n, {})
        print(f"  {n:18} gitlab={st:8} node={nd.get('state'):8} badge={nd.get('badge')}")
    for n, st in gl.items():
        if st == "failed":
            _, d = req("GET", f"{DASH}/api/node/{n}")
            det = d["details"]
            print(f"\n-- failed node {n}: summary: {d['summary']}")
            print("   facts:", json.dumps(det.get("facts"), ensure_ascii=False))
            print("   error_excerpt:")
            for line in det.get("error_excerpt", []):
                print("     |", line)
            print("   job log link:", det["job"]["web_url"])
    for n in ("app", "harbor", "kaniko-build"):
        print(f"  {n}: state={nodes[n]['state']} badge={nodes[n]['badge']} digest={nodes[n].get('digest')}")
    if iid:
        print(f"\nMR iid={iid}")


if __name__ == "__main__":
    main()
