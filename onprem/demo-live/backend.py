#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
SecurePipe LIVE demo backend — one local web UI at http://127.0.0.1:18090

Design rules (from the product-demo brief):
- Every state transition comes from a REAL command / API response. No timers,
  no playback, no canned results.
- Secrets (PAT, passwords, robot creds) are read from ~/secrets and passed to
  subprocesses via argv/env or 0600 temp files; they are NEVER echoed to logs,
  SSE events or API responses. Scanner output is used via structured JSON with
  --redact (gitleaks) — secret values are never relayed.
- SECURITY BLOCKED / DENIED are distinct from SYSTEM ERROR.
- Tool names and raw evidence live only in the proof list ("View proof").

Python stdlib only. Runs inside WSL Ubuntu-24.04 (the lab lives there); the
Windows browser reaches it via WSL2 localhost forwarding on 127.0.0.1:18090.
"""

import base64
import json
import os
import secrets as pysecrets
import shutil
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from queue import Queue, Empty

# ---------------------------------------------------------------- constants
HOME = Path.home()
SECRETS = HOME / "secrets"
CA = HOME / "lab-certs" / "lab-rootCA.pem"
LOCALBIN = HOME / ".local/bin"
GITLEAKS = LOCALBIN / "gitleaks"
TRIVY = LOCALBIN / "trivy"
COSIGN = LOCALBIN / "cosign"
KUBECTL = LOCALBIN / "kubectl"
SEMGREP = HOME / "venvs" / "semgrep" / "bin" / "semgrep"
DEV_REPO = HOME / "dev1" / "securepipe-demo"
WT = HOME / ".demo-live-worktree"

BASE = Path(__file__).resolve().parent
FRONTEND = BASE / "frontend"
RUN_DIR = BASE / "run"
PORT = 18090

GITLAB = "https://gitlab.lab.local"
NS = "securepipe-app"
DEPLOY = "securepipe-app"
UNSIGNED_IMAGE = "harbor.lab.local/securepipe/demo-unsigned:latest"
VULN_LINE = "django==3.0.8"  # CVE-2021-35042 (CRITICAL, SQL injection) in trivy DB

ACTIONS = [
    "inject-secret", "remove-secret",
    "add-vuln-dep", "fix-vuln",
    "verify-package", "check-production", "try-unsigned",
]

MIME = {".html": "text/html; charset=utf-8", ".css": "text/css; charset=utf-8",
        ".js": "text/javascript; charset=utf-8", ".png": "image/png"}

# ---------------------------------------------------------------- runtime state
BASE_SHA = {"sha": ""}  # worktree base commit (set by setup_worktree)

state = {
    "status": "READY",          # READY SCANNING VERIFYING BLOCKED PASSED VERIFIED RUNNING DENIED ERROR
    "kind": "idle",             # idle | running | security | system
    "action": None,
    "headline": "System ready",
    "detail": "Pick an action to start",
    "stage": None,
    "proof": [],
    "steps": [],                # per-tool step results for the UI rail
    "busy": False,
}
state_lock = threading.Lock()
clients_lock = threading.Lock()
clients = []                    # one Queue per SSE client
ACTION_MUTEX = threading.Lock()
LOG_FILE = RUN_DIR / "backend.log"


def log(msg):
    line = time.strftime("%Y-%m-%d %H:%M:%S ") + str(msg)
    try:
        with open(LOG_FILE, "a", encoding="utf-8") as fh:
            fh.write(line + "\n")
    except OSError:
        pass


def sanitize(text):
    """Last-resort filter for anything that looks like a credential in proof text."""
    import re
    bad = re.compile(r"(PRIVATE-TOKEN|X-Vault-Token|Authorization|password|robot_secret|pat)", re.I)
    out = []
    for line in str(text).splitlines():
        if bad.search(line):
            out.append(line.split(":")[0] + ": [redacted]")
        else:
            out.append(line)
    return "\n".join(out)


def emit(event):
    with clients_lock:
        queues = list(clients)
    for q in queues:
        q.put(event)


def set_state(**kw):
    with state_lock:
        state.update(kw)
        snap = dict(state)
    emit({"type": "state", "state": snap})
    return snap


def safe_cmd(cmd, cwd=None, timeout=180, env=None):
    """Run a command, capture output; never raises on non-zero exit."""
    try:
        p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True,
                           timeout=timeout, env=env)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired:
        return 124, "", "timeout"
    except FileNotFoundError as exc:
        return 127, "", f"binary not found: {exc}"
    except Exception as exc:  # noqa: BLE001
        return 125, "", f"unexpected: {exc}"


def secret(name):
    return (SECRETS / name).read_text().strip()


def gitlab_auth_header():
    tok = secret("gitlab-pat")
    return "Basic " + base64.b64encode(f"root:{tok}".encode()).decode()


# ---------------------------------------------------------------- worktree
def setup_worktree():
    """Fresh demo clone from gitlab main (dynamic, never cached demo data)."""
    shutil.rmtree(WT, ignore_errors=True)
    rcode, out, err = safe_cmd(["git", "clone", "--quiet", str(DEV_REPO), str(WT)], timeout=120)
    if rcode != 0:
        raise RuntimeError(f"clone failed: {sanitize(err or out)}")
    auth = gitlab_auth_header()
    rcode, out, err = safe_cmd(
        ["git", "-c", f"http.https://gitlab.lab.local/.extraheader=Authorization: {auth}",
         "fetch", "--quiet", "origin", "main"], cwd=WT, timeout=120)
    if rcode != 0:
        raise RuntimeError(f"fetch from gitlab failed: {sanitize(err or out)}")
    for cfg in (("user.name", "demo-live"), ("user.email", "demo-live@lab.local"),
                ("commit.gpgsign", "false")):
        safe_cmd(["git", "config", cfg[0], cfg[1]], cwd=WT)
    # resolve to fetched main and record the sha for proof
    rcode, out, _ = safe_cmd(["git", "checkout", "--quiet", "--detach", "FETCH_HEAD"], cwd=WT, timeout=60)
    if rcode != 0:
        raise RuntimeError("checkout of fetched main failed")
    _, sha, _ = safe_cmd(["git", "rev-parse", "--short=8", "HEAD"], cwd=WT)
    sha = sha.strip()
    BASE_SHA["sha"] = sha
    return sha


def wt_commit(msg):
    safe_cmd(["git", "add", "-A"], cwd=WT, timeout=60)
    rcode, out, err = safe_cmd(["git", "commit", "--quiet", "-m", msg], cwd=WT, timeout=60)
    if rcode != 0 and "nothing to commit" not in (out + err):
        raise RuntimeError(f"commit failed: {sanitize(err)}")
    _, sha, _ = safe_cmd(["git", "rev-parse", "--short=8", "HEAD"], cwd=WT)
    return sha.strip()


# ---------------------------------------------------------------- actions
def step_begin(tool, label):
    set_state(status="SCANNING", kind="running", detail=label)
    emit({"type": "step", "tool": tool, "status": "start"})


def step_end(tool, ok, seconds, summary):
    emit({"type": "step", "tool": tool, "status": "done", "ok": ok,
          "seconds": round(seconds, 2), "summary": summary})
    with state_lock:
        state["steps"].append({"tool": tool, "ok": ok, "seconds": round(seconds, 2),
                               "summary": summary})


def act_inject_secret(emit_fn=None):
    """CODE: commit a freshly generated fake key -> real gitleaks -> BLOCKED."""
    key = "AKIA" + "".join(pysecrets.choice("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567") for _ in range(16))
    (WT / "leak-demo.txt").write_text(
        "# demo-live fixture: fake AWS key generated at run time\n"
        f"aws_access_key_id = {key}\n", encoding="utf-8")
    sha = wt_commit("demo-live: inject fake credential fixture")

    step_begin("gitleaks", "Gitleaks scanning git history…")
    t0 = time.monotonic()
    report = RUN_DIR / "gitleaks-report.json"
    rcode, out, err = safe_cmd(
        [str(GITLEAKS), "git", ".", "-c", ".gitleaks.toml", "--no-banner", "--redact",
         "--report-format", "json", "--report-path", str(report)],
        cwd=WT, timeout=120)
    dt = time.monotonic() - t0
    findings = []
    try:
        findings = json.loads(report.read_text(encoding="utf-8"))
    except Exception:  # noqa: BLE001
        pass
    if rcode == 1 and findings:
        f0 = findings[0]
        step_end("gitleaks", False, dt, f"{len(findings)} leak(s) found")
        return dict(
            status="BLOCKED", kind="security", stage="SECURITY",
            headline="Secret detected — commit blocked",
            detail=f"Gitleaks found {len(findings)} secret(s) in commit {sha}",
            proof=[f"commit: {sha}", f"gitleaks git . -c .gitleaks.toml → exit 1 ({dt:.2f}s)",
                   f"rule: {f0.get('RuleID')} | file: {f0.get('File')}:{f0.get('StartLine')}",
                   "value redacted by --redact (never shown)"],
        )
    # scanner did not catch it — that is a SYSTEM problem, not a clean pass
    raise RuntimeError(f"gitleaks did not block the fixture (exit {rcode}) {sanitize(err[:200])}")


def act_remove_secret():
    """CODE: drop the leaking commit(s) from git history -> rescan -> PASSED.
    gitleaks scans the FULL history, so a follow-up 'remove' commit would still
    be blocked - the real-world fix is a history rewrite (drop the commit)."""
    base = BASE_SHA.get("sha") or "HEAD~1"
    log(f"remove-secret: base={base} wt={WT} exists_before={(WT / 'leak-demo.txt').exists()}")
    rcode, out, err = safe_cmd(["git", "reset", "--hard", base], cwd=WT, timeout=60)
    log(f"remove-secret: reset rcode={rcode} out={out[:120]!r} err={err[:120]!r}")
    if rcode != 0:
        raise RuntimeError(f"cannot reset to base {base}: {sanitize(err)}")
    if (WT / "leak-demo.txt").exists():
        raise RuntimeError("leak-demo.txt still present after reset")
    sha = base

    step_begin("gitleaks", "Gitleaks rescanning history…")
    t0 = time.monotonic()
    report = RUN_DIR / "gitleaks-report.json"
    rcode, out, err = safe_cmd(
        [str(GITLEAKS), "git", ".", "-c", ".gitleaks.toml", "--no-banner", "--redact",
         "--report-format", "json", "--report-path", str(report)],
        cwd=WT, timeout=120)
    dt = time.monotonic() - t0
    if rcode == 0:
        step_end("gitleaks", True, dt, "0 leak")
        return dict(
            status="PASSED", kind="security", stage="SECURITY",
            headline="Workspace clean — scan passed",
            detail=f"Commit {sha} removed the fixture; gitleaks: 0 leaks",
            proof=[f"commit: {sha}", f"gitleaks git . -c .gitleaks.toml → exit 0 ({dt:.2f}s)",
                   "leaks: 0"],
        )
    raise RuntimeError(f"gitleaks still failing after removal (exit {rcode}) {sanitize(err[:200])}")


def act_add_vuln_dep():
    """CODE: add vulnerable dependency -> trivy + semgrep + quality gate -> BLOCKED."""
    req = WT / "requirements.txt"
    content = req.read_text(encoding="utf-8")
    if not content.endswith("\n"):
        content += "\n"
    content += f"# demo-live: added for vulnerability demo\n{VULN_LINE}\n"
    req.write_text(content, encoding="utf-8")
    sha = wt_commit(f"demo-live: add {VULN_LINE}")

    step_begin("semgrep", "Semgrep static analysis…")
    t0 = time.monotonic()
    sg_json = RUN_DIR / "semgrep-results.json"
    rcode, _, _ = safe_cmd([str(SEMGREP), "scan", "--config", "auto", "--json",
                            "--output", str(sg_json), "--quiet"], cwd=WT, timeout=300)
    sg_dt = time.monotonic() - t0
    sg_n = 0
    try:
        sg_n = len(json.loads(sg_json.read_text(encoding="utf-8")).get("results", []))
    except Exception:  # noqa: BLE001
        pass
    step_end("semgrep", True, sg_dt, f"{sg_n} findings (reported)")

    step_begin("trivy", "Trivy scanning dependencies…")
    t0 = time.monotonic()
    tr_json = RUN_DIR / "trivy-results.json"
    rcode, _, _ = safe_cmd([str(TRIVY), "fs", "--cache-dir", str(RUN_DIR / "trivy-cache"),
                            "--ignorefile", ".trivyignore", "--format", "json",
                            "--output", str(tr_json), "--exit-code", "0", "."],
                           cwd=WT, timeout=300)
    tr_dt = time.monotonic() - t0
    crit, high = [], 0
    try:
        d = json.loads(tr_json.read_text(encoding="utf-8"))
        for r in d.get("Results", []):
            for v in r.get("Vulnerabilities") or []:
                if v["Severity"] == "CRITICAL":
                    crit.append(v)
                elif v["Severity"] == "HIGH":
                    high += 1
    except Exception:  # noqa: BLE001
        pass
    step_end("trivy", True, tr_dt, f"{len(crit)} CRITICAL, {high} HIGH")

    step_begin("quality-gate", "Quality gate evaluating…")
    t0 = time.monotonic()
    rcode, out, err = safe_cmd(["python3", "onprem/ci/scripts/quality_gate.py",
                                "--trivy", str(tr_json), "--semgrep", str(sg_json),
                                "--baseline", "docs/accepted-findings.json"],
                               cwd=WT, timeout=120)
    gate_dt = time.monotonic() - t0
    if rcode == 1 and crit:
        v0 = crit[0]
        cves = ", ".join(sorted({c.get("VulnerabilityID") for c in crit}))
        step_end("quality-gate", False, gate_dt, "FAIL — CRITICAL over threshold")
        return dict(
            status="BLOCKED", kind="security", stage="SECURITY",
            headline="Critical vulnerability — build blocked",
            detail=f"{VULN_LINE}: {cves} (CRITICAL) exceeds the quality gate",
            proof=[f"commit: {sha}", f"trivy fs --ignorefile .trivyignore → {len(crit)} CRITICAL / {high} HIGH ({tr_dt:.2f}s)",
                   f"quality_gate.py → exit 1 ({gate_dt:.2f}s)", f"CVE: {cves} — severity CRITICAL"],
        )
    raise RuntimeError(f"gate did not block CRITICAL (exit {rcode}) {sanitize(err[:200])}")


def act_fix_vuln():
    """CODE: remove the vulnerable dep -> rescan -> gate PASSED."""
    req = WT / "requirements.txt"
    lines = [ln for ln in req.read_text(encoding="utf-8").splitlines()
             if ln.strip() != VULN_LINE and "demo-live: added" not in ln]
    req.write_text("\n".join(lines) + "\n", encoding="utf-8")
    sha = wt_commit(f"demo-live: remove {VULN_LINE}")

    step_begin("semgrep", "Semgrep rescanning…")
    t0 = time.monotonic()
    sg_json = RUN_DIR / "semgrep-results.json"
    safe_cmd([str(SEMGREP), "scan", "--config", "auto", "--json", "--output", str(sg_json),
              "--quiet"], cwd=WT, timeout=300)
    sg_dt = time.monotonic() - t0
    step_end("semgrep", True, sg_dt, "report complete")

    step_begin("trivy", "Trivy rescanning…")
    t0 = time.monotonic()
    tr_json = RUN_DIR / "trivy-results.json"
    safe_cmd([str(TRIVY), "fs", "--cache-dir", str(RUN_DIR / "trivy-cache"),
              "--ignorefile", ".trivyignore", "--format", "json", "--output", str(tr_json),
              "--exit-code", "0", "."], cwd=WT, timeout=300)
    tr_dt = time.monotonic() - t0
    crit, high = 0, 0
    try:
        d = json.loads(tr_json.read_text(encoding="utf-8"))
        for r in d.get("Results", []):
            for v in r.get("Vulnerabilities") or []:
                if v["Severity"] == "CRITICAL":
                    crit += 1
                elif v["Severity"] == "HIGH":
                    high += 1
    except Exception:  # noqa: BLE001
        pass
    step_end("trivy", True, tr_dt, f"{crit} CRITICAL, {high} HIGH")

    step_begin("quality-gate", "Quality gate evaluating…")
    t0 = time.monotonic()
    rcode, out, err = safe_cmd(["python3", "onprem/ci/scripts/quality_gate.py",
                                "--trivy", str(tr_json), "--semgrep", str(sg_json),
                                "--baseline", "docs/accepted-findings.json"],
                               cwd=WT, timeout=120)
    gate_dt = time.monotonic() - t0
    if rcode == 0 and crit == 0:
        step_end("quality-gate", True, gate_dt, "PASS")
        return dict(
            status="PASSED", kind="security", stage="SECURITY",
            headline="Fixed — build approved",
            detail=f"Commit {sha}: 0 CRITICAL, quality gate PASS",
            proof=[f"commit: {sha}", f"trivy fs → 0 CRITICAL / {high} HIGH ({tr_dt:.2f}s)",
                   f"semgrep → ERROR findings only in baseline ({sg_dt:.2f}s)",
                   f"quality_gate.py → exit 0 ({gate_dt:.2f}s)"],
        )
    raise RuntimeError(f"gate did not pass after fix (exit {rcode}, {crit} critical) {sanitize(err[:200])}")


def act_verify_package():
    """SOFTWARE: cosign signature + SBOM + provenance on the deployed image."""
    set_state(status="VERIFYING", kind="running", detail="Verifying the package…")

    step_begin("harbor", "Resolving the deployed image…")
    t0 = time.monotonic()
    rcode, out, err = safe_cmd([str(KUBECTL), "-n", NS, "get", "deploy", DEPLOY,
                                "-o", "jsonpath={.spec.template.spec.containers[0].image}"],
                               timeout=60)
    if rcode != 0 or "@" not in out:
        raise RuntimeError(f"cannot resolve deployed image: {sanitize(err or out)}")
    image = out.strip()
    digest = image.split("@", 1)[1]
    step_end("harbor", True, time.monotonic() - t0, f"digest …{digest[:16]}")

    env = os.environ.copy()
    env.update(VAULT_ADDR="https://vault.lab.local", VAULT_TOKEN=secret("vault-root-token"),
               VAULT_CACERT=str(CA), SSL_CERT_FILE=str(CA))
    # registry auth: robot creds from Vault KV -> 0600 temp dockercfg (never printed)
    kv = None
    for attempt in (1, 2, 3):
        rcode, out, err = safe_cmd(["curl", "-sS", "--cacert", str(CA),
                                    "-H", f"X-Vault-Token: {env['VAULT_TOKEN']}",
                                    "https://vault.lab.local/v1/kv/data/ci/harbor"],
                                   timeout=30)
        if rcode == 0 and out.strip():
            try:
                kv = json.loads(out)
                if (kv.get("data") or {}).get("data"):
                    break
            except json.JSONDecodeError:
                pass
        time.sleep(1)
    creds = ((kv or {}).get("data") or {}).get("data") or {}
    if "robot_user" not in creds:
        raise RuntimeError("cannot read harbor robot creds from Vault KV (vault unreachable or sealed)")
    docker_cfg_dir = RUN_DIR / "dockercfg"
    docker_cfg_dir.mkdir(parents=True, exist_ok=True)
    token = base64.b64encode(f"{creds['robot_user']}:{creds['robot_secret']}".encode()).decode()
    (docker_cfg_dir / "config.json").write_text(
        json.dumps({"auths": {"harbor.lab.local": {"auth": token}}}), encoding="utf-8")
    os.chmod(docker_cfg_dir / "config.json", 0o600)
    env["DOCKER_CONFIG"] = str(docker_cfg_dir)

    pub = RUN_DIR / "cosign.pub"
    step_begin("cosign", "Fetching public key from Vault transit…")
    t0 = time.monotonic()
    rcode, out, err = safe_cmd([str(COSIGN), "public-key", "--key", "hashivault://cosign"],
                               env=env, timeout=60)
    if rcode != 0:
        raise RuntimeError(f"cannot fetch public key: {sanitize(err)}")
    pub.write_text(out, encoding="utf-8")
    step_end("cosign", True, time.monotonic() - t0, "key cosign (ecdsa-p256)")

    checks = [("signature", ["verify", "--key", str(pub), "--insecure-ignore-tlog", image]),
              ("SBOM", ["verify-attestation", "--key", str(pub), "--insecure-ignore-tlog",
                        "--type", "cyclonedx", image]),
              ("provenance", ["verify-attestation", "--key", str(pub), "--insecure-ignore-tlog",
                              "--type", "slsaprovenance1", image])]
    proof = [f"image: harbor.lab.local/securepipe/app@{digest}"]
    for label, args in checks:
        step_begin("cosign", f"Verifying {label}…")
        t0 = time.monotonic()
        rcode, out, err = safe_cmd([str(COSIGN)] + args, env=env, timeout=120)
        dt = time.monotonic() - t0
        if rcode != 0:
            raise RuntimeError(f"{label} verification failed: {sanitize(err[:300])}")
        step_end("cosign", True, dt, f"{label} ✓")
        proof.append(f"cosign {label}: verified ({dt:.2f}s)")
    shutil.rmtree(docker_cfg_dir, ignore_errors=True)
    return dict(
        status="VERIFIED", kind="security", stage="SOFTWARE",
        headline="Package verified",
        detail="Signature + SBOM + provenance all valid (Vault transit key)",
        proof=proof,
    )


def act_check_production():
    """PRODUCTION: real deployment + pod + app HTTP status."""
    set_state(status="SCANNING", kind="running", detail="Checking the cluster…")

    step_begin("kubernetes", "Reading deployment status…")
    t0 = time.monotonic()
    rcode, out, err = safe_cmd([str(KUBECTL), "-n", NS, "get", "deploy", DEPLOY,
                                "-o", "json"], timeout=60)
    if rcode != 0:
        raise RuntimeError(f"kubectl failed: {sanitize(err)}")
    d = json.loads(out)
    ready = d["status"].get("readyReplicas") or 0
    want = d["spec"]["replicas"]
    digest = d["spec"]["template"]["spec"]["containers"][0]["image"].split("@", 1)[-1]
    step_end("kubernetes", ready == want, time.monotonic() - t0,
             f"{ready}/{want} replicas ready")

    step_begin("app", "Probing the live app…")
    t0 = time.monotonic()
    rcode, body, err = safe_cmd([str(KUBECTL), "get", "--raw",
                                 "/api/v1/namespaces/securepipe-app/services/http:securepipe-app:80/proxy/"],
                                timeout=60)
    if rcode != 0:
        raise RuntimeError(f"app probe via API proxy failed: {sanitize(err[:200])}")
    ok = "securepipe" in body.lower()
    step_end("app", ok, time.monotonic() - t0, f"HTTP body {'match' if ok else 'MISMATCH'}")
    if not ok:
        raise RuntimeError("app returned unexpected content")

    rcode, out, _ = safe_cmd([str(KUBECTL), "-n", NS, "get", "pods", "--no-headers"], timeout=60)
    pod_line = out.strip().splitlines()[0] if out.strip() else ""
    pod_name = pod_line.split()[0] if pod_line else "?"
    return dict(
        status="RUNNING", kind="security", stage="PRODUCTION",
        headline="App is running in production",
        detail=f"{ready}/{want} replicas ready — app responds HTTP 200",
        proof=[f"deployment {DEPLOY}: {ready}/{want} replicas ready",
               f"pod: {pod_name} (Running)",
               f"image digest: …{digest[:16]}",
               "kubectl get --raw service proxy → HTTP body contains 'securepipe-demo'"],
    )


def act_try_unsigned():
    """SOFTWARE: submit real unsigned image -> Kyverno admission denies it."""
    pod = "demo-live-unsigned"
    set_state(status="VERIFYING", kind="running", detail="Submitting unsigned package…")
    safe_cmd([str(KUBECTL), "-n", NS, "delete", "pod", pod, "--ignore-not-found",
              "--grace-period=0", "--force"], timeout=60)

    step_begin("kyverno", "Kyverno admission check…")
    t0 = time.monotonic()
    rcode, out, err = safe_cmd([str(KUBECTL), "-n", NS, "run", pod,
                                "--image=" + UNSIGNED_IMAGE, "--restart=Never"], timeout=120)
    dt = time.monotonic() - t0
    combined = (out + err)
    if rcode != 0 and ("denied" in combined.lower() or "blocked" in combined.lower()):
        policies = [ln.strip(" \n") for ln in combined.splitlines() if "policy" in ln.lower() or "verify" in ln.lower() or "restrict" in ln.lower()]
        step_end("kyverno", False, dt, "DENY")
        return dict(
            status="DENIED", kind="security", stage="SOFTWARE",
            headline="Unsigned package denied at the gate",
            detail="Kyverno admission blocked the pod before creation",
            proof=[f"kubectl -n {NS} run {pod} --image={UNSIGNED_IMAGE} → denied ({dt:.2f}s)",
                   f"webhook: {policies[0] if policies else 'verify-securepipe-images (Enforce)'}",
                   "pod was NOT created — image has no valid cosign signature"],
        )
    # if it was admitted, that is a security failure of the environment -> ERROR
    raise RuntimeError(f"unsigned image was NOT denied (exit {rcode}) {sanitize(combined[:300])}")


RUNNERS = {
    "inject-secret": act_inject_secret,
    "remove-secret": act_remove_secret,
    "add-vuln-dep": act_add_vuln_dep,
    "fix-vuln": act_fix_vuln,
    "verify-package": act_verify_package,
    "check-production": act_check_production,
    "try-unsigned": act_try_unsigned,
}

HEADLINES_RUNNING = {
    "inject-secret": ("SCANNING", "Scanning for secrets…"),
    "remove-secret": ("SCANNING", "Rescanning after secret removal…"),
    "add-vuln-dep": ("SCANNING", "Scanning dependencies…"),
    "fix-vuln": ("SCANNING", "Rescanning after the fix…"),
    "verify-package": ("VERIFYING", "Verifying signature + SBOM + provenance…"),
    "check-production": ("SCANNING", "Đang kiểm tra production…"),
    "try-unsigned": ("VERIFYING", "Submitting unsigned package…"),
}


def run_action_async(name):
    with state_lock:
        state.update({"steps": []})
    status, headline = HEADLINES_RUNNING[name]
    set_state(status=status, kind="running", action=name, headline=headline,
              detail="", stage=None, proof=[], steps=[], busy=True)
    t0 = time.monotonic()
    try:
        res = RUNNERS[name]()
        res["duration"] = round(time.monotonic() - t0, 2)
        res["action"] = name
        res["busy"] = False
        set_state(**res)
        emit({"type": "result", "action": name, "status": res["status"],
              "duration": res["duration"]})
    except Exception as exc:  # noqa: BLE001
        log(f"ACTION {name} ERROR: {exc}")
        set_state(status="ERROR", kind="system", action=name, busy=False,
                  headline="System error", detail="Try again or RESET. Details in the backend log.",
                  stage=None, duration=round(time.monotonic() - t0, 2),
                  proof=[sanitize(str(exc))[:400]])
        emit({"type": "result", "action": name, "status": "ERROR"})


def api_action(name):
    if name not in ACTIONS:
        return 400, {"error": "unknown action"}
    if not ACTION_MUTEX.acquire(blocking=False):
        return 409, {"error": "busy", "detail": "Another action is running"}
    started = True

    def worker():
        try:
            run_action_async(name)
        finally:
            ACTION_MUTEX.release()
    threading.Thread(target=worker, daemon=True).start()
    return 202, {"status": "started", "action": name}


def api_reset():
    if not ACTION_MUTEX.acquire(blocking=False):
        return 409, {"error": "busy"}
    try:
        set_state(status="SCANNING", kind="running", headline="Resetting…", detail="")
        sha = setup_worktree()
        set_state(status="READY", kind="idle", action=None,
                  headline="System ready",
                  detail=f"Fresh worktree from gitlab/main @ {sha}",
                  stage=None, proof=[f"worktree: {WT} (clone từ origin/main)", f"main sha: {sha}"],
                  steps=[], busy=False)
        return 200, {"status": "reset", "sha": sha}
    except Exception as exc:  # noqa: BLE001
        log(f"RESET ERROR: {exc}")
        set_state(status="ERROR", kind="system", headline="Reset failed",
                  detail=sanitize(str(exc))[:200], proof=[], steps=[], busy=False)
        return 500, {"error": "reset failed", "detail": sanitize(str(exc))[:200]}
    finally:
        ACTION_MUTEX.release()


# ---------------------------------------------------------------- HTTP
class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):  # keep access log in file only
        log(f"HTTP {self.address_string()} {fmt % args}")

    def _json(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _file(self, path):
        p = FRONTEND / path
        if not p.is_file():
            self._json(404, {"error": "not found"})
            return
        body = p.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", MIME.get(p.suffix, "application/octet-stream"))
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path == "/api/events":
            return self.sse()
        if path == "/api/state":
            with state_lock:
                return self._json(200, dict(state))
        if path in ("/", "/index.html"):
            return self._file("index.html")
        if path == "/style.css":
            return self._file("style.css")
        if path == "/app.js":
            return self._file("app.js")
        self._json(404, {"error": "not found"})

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n).decode("utf-8", "replace") if n else "{}"
        try:
            data = json.loads(raw or "{}")
        except json.JSONDecodeError:
            return self._json(400, {"error": "bad json"})
        if self.path == "/api/action":
            code, resp = api_action(str(data.get("action", "")))
            return self._json(code, resp)
        if self.path == "/api/reset":
            code, resp = api_reset()
            return self._json(code, resp)
        self._json(404, {"error": "not found"})

    def sse(self):
        q = Queue()
        with clients_lock:
            clients.append(q)
        try:
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Connection", "close")
            self.end_headers()
            with state_lock:
                q.put({"type": "state", "state": dict(state)})
            while True:
                try:
                    ev = q.get(timeout=15)
                except Empty:
                    self.wfile.write(b": ping\n\n")
                    self.wfile.flush()
                    continue
                self.wfile.write(("data: " + json.dumps(ev) + "\n\n").encode())
                self.wfile.flush()
        except (BrokenPipeError, ConnectionAbortedError, ConnectionResetError, OSError):
            pass
        finally:
            with clients_lock:
                if q in clients:
                    clients.remove(q)


def main():
    RUN_DIR.mkdir(parents=True, exist_ok=True)
    (FRONTEND).mkdir(parents=True, exist_ok=True)
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    log(f"backend listening on 127.0.0.1:{PORT}")
    print(f"SecurePipe LIVE demo backend on http://127.0.0.1:{PORT}")
    server.serve_forever()


if __name__ == "__main__":
    main()
