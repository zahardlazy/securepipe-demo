"""SecurePipe operations behind the portal's Self-service templates (pipeline, deploy, verify, checks).

Mounted by onprem/multihost/nodes-ui/server.py under /api/demo/ (same token, same
proxy). Every result is built from a real script run or a real API answer; the
portal only renders the markdown returned here. Secrets are read from ~/secrets
and onprem/dashboard/.env on the server side and never returned.

  POST /api/demo/start/<scene>              start an allow-listed demo script -> {"job": id}
  GET  /api/demo/wait/<job>?case=N          block until "Case N" (or any PASS/FAIL) is reported
  GET  /api/demo/result/<job>               block until the script ends -> summary markdown
  POST /api/demo/pipeline                   start a new pipeline on main -> {"pipeline": id}
  GET  /api/demo/pipeline/<id>/job/<name>   block until that CI job ends -> its key lines
  GET  /api/demo/pipeline/<id>/summary      digest, signature, SBOM, provenance, deploy
  GET  /api/demo/evidence                   Harbor referrers, Vault key + policy, pod digest,
                                            DefectDojo findings, Kyverno policy reports
"""
import json
import os
import re
import ssl
import subprocess
import threading
import time
import urllib.parse
import urllib.request
from pathlib import Path

ONPREM = Path(__file__).resolve().parent.parent
DEMO = ONPREM / "demo"
SECRETS = Path.home() / "secrets"
CA = str(Path.home() / "lab-certs/lab-rootCA.pem")
KUBECTL = os.environ.get("KUBECTL", str(Path.home() / ".local/bin/kubectl"))
GITLAB = "https://gitlab.lab.local/api/v4/projects/1"
HARBOR = "https://harbor.lab.local"
VAULT = "https://vault.lab.local/v1"
DOJO = "https://defectdojo.lab.local/api/v2"
CTX = ssl.create_default_context(cafile=CA)
ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]|section_(start|end):\d+:\S+\r?")
SECRETISH = re.compile(r"((glpat-|hvs\.|squ_|eyJ)[A-Za-z0-9._-]+|token=\S+)")
TS = re.compile(r"^\d{4}-\d\d-\d\dT[\d:.]+Z \d\d[OE]\+? ?")
NOISE = ("$ ", "Uploading", "Using docker", "Running with", "Preparing", "Getting source", "Executing",
         "Downloading", "Fetching", "Checking out", "Skipping Git", "Job succeeded", "Cleaning up", "WARNING",
         "Pulling docker", "No URL provided", "Waiting for deployment", '"', "{", "}", "Removing ",
         "Created cache", "Using payload")

SCRIPTS = {
    "gitleaks-commit": "demo-gitleaks-precommit.sh",
    "gitleaks-ci": "demo-gitleaks-ci.sh",
    "mr-flow": "demo-mr-flow.sh",
    "verify": "demo-verify.sh",
    "kyverno": "demo-kyverno.sh",
}
CASES = {
    "1": ("Image đã ký, đúng digest từ pipeline", "ALLOW"),
    "2": ("Image KHÔNG ký, đẩy tay lên Harbor", "DENY"),
    "3": ("Trỏ lại tag CI sang digest khác", "DENY"),
    "4": ("Image từ docker.io (ngoài registry lab)", "DENY"),
    "5": ("Image đã ký nhưng còn CVE CRITICAL", "DENY"),
    "6": ("Image đã ký nhưng không có attestation quét", "DENY"),
}
REASON = re.compile(r"(no matching signatures|validation error: [^.]+\.|attestation checks failed|"
                    r"verifiedCount: \d+, requiredCount: \d+|configured as immutable|admitted and Running)")


def env_file(name):
    vals = {}
    for line in Path(os.environ.get("DASH_ENV", ONPREM / "dashboard/.env")).read_text().splitlines():
        if "=" in line and not line.startswith("#"):
            k, v = line.split("=", 1)
            vals[k] = v
    return vals.get(name, "")


def http(url, *, headers=None, data=None, method=None, timeout=20):
    req = urllib.request.Request(url, data=data, method=method, headers=headers or {})
    with urllib.request.urlopen(req, context=CTX, timeout=timeout) as r:
        return json.loads(r.read() or b"null")


def clean(text):
    return TS.sub("", SECRETISH.sub("[hidden]", ANSI.sub("", text))).rstrip()


# ---------------------------------------------------------------- scripts
class Run:
    def __init__(self, scene):
        self.scene, self.lines, self.rc, self.started = scene, [], None, time.time()
        self.cond = threading.Condition()
        self.proc = subprocess.Popen(["bash", SCRIPTS[scene]], cwd=DEMO, stdout=subprocess.PIPE,
                                     stderr=subprocess.STDOUT, text=True, bufsize=1,
                                     env={**os.environ, "KUBECTL": KUBECTL})
        threading.Thread(target=self._pump, daemon=True).start()

    def _pump(self):
        for line in self.proc.stdout:
            with self.cond:
                self.lines.append(clean(line))
                self.cond.notify_all()
        rc = self.proc.wait()
        with self.cond:
            self.rc = rc
            self.cond.notify_all()

    def wait_for(self, pred, timeout):
        end = time.time() + timeout
        with self.cond:
            while not pred() and self.rc is None and time.time() < end:
                self.cond.wait(1)
            return pred()


RUNS, RUNS_LOCK = {}, threading.Lock()


def start_script(scene):
    if scene not in SCRIPTS:
        return 404, {"error": "unknown scene"}
    with RUNS_LOCK:
        for jid, run in RUNS.items():
            if run.rc is None and run.scene == scene:
                return 409, {"error": "already running", "job": jid}
        jid = f"{scene}-{int(time.time() * 1000)}"
        RUNS[jid] = Run(scene)
    return 200, {"job": jid}


def case_lines(run, n):
    """Lines of section '--- Case n: ...' up to the next section."""
    out, inside = [], False
    for line in run.lines:
        if line.startswith("--- "):
            inside = line.startswith(f"--- Case {n}:")
            continue
        if inside:
            out.append(line)
    return out


POLICY_MSG = re.compile(r"^\s+[\w-]+: '(.*?)'?\s*$")


def case_reason(lines):
    """The admission or registry message itself, trimmed to what a person reads."""
    policy = next((l.strip().rstrip(":") for l in lines if re.match(r"^[a-z0-9-]+:$", l.strip())), "")
    for l in lines:
        m = POLICY_MSG.match(l)
        if m and "attestation checks failed" in m.group(1):
            return (f"Kyverno `{policy}`: attestation vuln-summary đã ký nhưng không qua điều kiện "
                    "`critical == 0` (image còn CVE CRITICAL)")
        if m:
            msg = re.sub(r"^.*?keys: ", "", m.group(1))
            msg = re.sub(r"^validation failure: validation error: ", "", msg)
            msg = re.sub(r" rule \S+ failed at path .*$", "", msg)
            msg = re.sub(r"^image attestations verification failed, ", "attestation: ", msg)
            return f"Kyverno `{policy}`: {msg[:170]}"
        if "configured as immutable" in l:
            return "Harbor: " + l.strip().split("'", 1)[-1].replace("' configured", " configured")[:150]
        if "admitted and Running" in l:
            return "Kyverno cho qua: chữ ký + attestation hợp lệ, pod Running"
    return ""


def wait_case(jid, n, timeout):
    run = RUNS.get(jid)
    if not run:
        return 404, {"error": "unknown job"}
    rx = re.compile(rf"^(PASS|FAIL): Case {re.escape(n)}:")
    run.wait_for(lambda: any(rx.match(l) for l in run.lines), timeout)
    lines = case_lines(run, n)
    verdict = next((l for l in run.lines if rx.match(l)), None)
    title, expected = CASES.get(n, (f"Case {n}", ""))
    reason = case_reason(lines)
    if not verdict:
        return 504, {"markdown": f"Case {n}: chưa có kết quả", "ok": False}
    ok = verdict.startswith("PASS")
    shown = expected if ok else ("DENY" if expected == "ALLOW" else "ALLOW")
    icon = "✅ ALLOW" if shown == "ALLOW" else "🛑 DENY"
    md = f"| {n} | {title} | **{icon}** | {reason or verdict.split(': ', 2)[-1]} |"
    return (200 if ok else 500), {"ok": ok, "verdict": verdict, "markdown": md, "lines": lines[-12:]}


def script_result(jid, timeout):
    run = RUNS.get(jid)
    if not run:
        return 404, {"error": "unknown job"}
    run.wait_for(lambda: run.rc is not None, timeout)
    checks = [l for l in run.lines if re.match(r"^\s*(PASS|FAIL)\b", l)]
    md = "\n".join(("- ✅ " if c.strip().startswith("PASS") else "- ❌ ") + c.split(":", 1)[-1].strip() for c in checks)
    if run.scene == "kyverno":
        rows = [wait_case(jid, n, 1)[1].get("markdown", "") for n in CASES]
        md = ("| # | Thử triển khai | Kết quả | Lý do (từ Kyverno / Harbor) |\n|---|---|---|---|\n"
              + "\n".join(r for r in rows if r.startswith("|")))
    tail = "\n".join(run.lines[-15:])
    ok = run.rc == 0 and not any(c.strip().startswith("FAIL") for c in checks)
    return (200 if ok else 500), {"ok": ok, "rc": run.rc, "markdown": md or "(không có dòng PASS/FAIL)",
                                  "tail": tail, "seconds": round(time.time() - run.started)}


# ---------------------------------------------------------------- pipeline
def gl(path, token=None, **kw):
    return http(GITLAB + path, headers={"PRIVATE-TOKEN": token or env_file("GITLAB_TOKEN")}, **kw)


def start_pipeline():
    token = (SECRETS / "gitlab-pat").read_text().strip()
    p = gl("/pipeline?ref=main", token=token, method="POST", data=b"")
    return 200, {"pipeline": p["id"], "web_url": p["web_url"]}


KEY = re.compile(r"(-OK\b|_OK\b|PASS\b|FAIL\b|QUALITY GATE|no leaks found|leaks found|Findings:|Total: \d+|"
                 r"Pushed harbor|IMAGE_DIGEST=|verified against|Verification for|pod imageID|rolled out|"
                 r"SBOM|components|CRITICAL|denied|error:)", re.I)
DONE = {"success", "failed", "canceled", "skipped", "manual"}


def pipeline_job(pid, name, timeout):
    end, job = time.time() + timeout, None
    while time.time() < end:
        jobs = gl(f"/pipelines/{int(pid)}/jobs?per_page=100")
        job = next((j for j in jobs if j["name"] == name), None)
        if job and job["status"] in DONE:
            break
        time.sleep(3)
    if not job:
        return 404, {"markdown": f"`{name}`: không có trong pipeline #{pid}", "ok": False}
    trace = ""
    try:
        req = urllib.request.Request(f"{GITLAB}/jobs/{job['id']}/trace", headers={"PRIVATE-TOKEN": env_file("GITLAB_TOKEN")})
        with urllib.request.urlopen(req, context=CTX, timeout=20) as r:
            trace = r.read().decode("utf-8", "replace")
    except Exception:
        pass
    lines = [clean(l) for l in trace.splitlines()]
    lines = [l for l in lines if l.strip() and not l.strip().startswith(NOISE)]
    key = [l for l in dict.fromkeys(l.strip()[:180] for l in lines if KEY.search(l)) if "matching artifact" not in l][-6:]
    ok = job["status"] == "success"
    icon = {"success": "✅", "failed": "❌", "skipped": "⏭️", "canceled": "⛔"}.get(job["status"], "⏳")
    md = f"{icon} **{name}** ({job['stage']}) · {job['status']} · {round(job.get('duration') or 0)} s"
    return (200 if ok else 500), {"ok": ok, "status": job["status"], "markdown": md, "key_lines": key,
                                  "web_url": job["web_url"]}


DIGEST = re.compile(r"(sha256:[0-9a-f]{64})")


def pipeline_summary(pid):
    jobs = {j["name"]: j for j in gl(f"/pipelines/{int(pid)}/jobs?per_page=100")}
    rows = []
    for name in ["commit-signature", "gitleaks", "semgrep", "trivy-fs", "sonarqube", "quality-gate",
                 "defectdojo-upload", "kaniko-build", "sbom-syft", "trivy-image", "cosign-sign",
                 "cosign-attest", "cosign-verify", "deploy-securepipe", "vault-jwt-proof"]:
        j = jobs.get(name)
        if j:
            icon = {"success": "✅", "failed": "❌", "skipped": "⏭️"}.get(j["status"], "⏳")
            rows.append(f"| {j['stage']} | {name} | {icon} {j['status']} | {round(j.get('duration') or 0)} s |")
    md = "| Stage | Job | Kết quả | Thời gian |\n|---|---|---|---|\n" + "\n".join(rows)
    digest = image_digest()
    if digest:
        md += "\n\n" + harbor_md(digest) + "\n\n" + pod_md(digest)
    return 200, {"markdown": md, "digest": digest}


# ---------------------------------------------------------------- evidence
def image_digest():
    out = subprocess.run([KUBECTL, "-n", "securepipe-app", "get", "deploy", "securepipe-app", "-o",
                          "jsonpath={.spec.template.spec.containers[0].image}"], capture_output=True, text=True, timeout=20)
    m = DIGEST.search(out.stdout)
    return m.group(1) if m else None


PRED = {"https://sigstore.dev/cosign/sign/v1": "Chữ ký Cosign (khóa Vault transit)",
        "https://cyclonedx.org/bom": "SBOM CycloneDX (Syft)",
        "https://slsa.dev/provenance/v1": "Provenance SLSA v1",
        "https://securepipe.lab/attestations/vuln-summary/v1": "Tóm tắt lỗ hổng (Trivy) đã ký"}


def harbor_md(digest):
    auth = "Basic " + __import__("base64").b64encode(f"{env_file('HARBOR_USER')}:{env_file('HARBOR_SECRET')}".encode()).decode()
    refs = http(f"{HARBOR}/v2/securepipe/app/referrers/{digest}", headers={"Authorization": auth})
    art = http(f"{HARBOR}/api/v2.0/projects/securepipe/repositories/app/artifacts/{digest}?with_tag=true&with_scan_overview=true",
               headers={"Authorization": auth})
    found = {m.get("annotations", {}).get("dev.sigstore.bundle.predicateType"): m["digest"] for m in refs.get("manifests", [])}
    rows = [f"| {label} | {'✅ có' if p in found else '❌ thiếu'} | `{found.get(p, '')[:19]}` |" for p, label in PRED.items()]
    scan = next(iter((art.get("scan_overview") or {}).values()), {})
    summ = (scan.get("summary") or {}).get("summary", {})
    tags = ", ".join(t["name"] for t in art.get("tags") or [])
    return (f"**Harbor** `harbor.lab.local/securepipe/app@{digest[:19]}…` (tag {tags})\n\n"
            "| Gắn theo digest (OCI referrers) | Trạng thái | Digest |\n|---|---|---|\n" + "\n".join(rows)
            + f"\n\nHarbor quét (Trivy): Critical {summ.get('Critical', 0)} · High {summ.get('High', 0)} · "
              f"Medium {summ.get('Medium', 0)} · Low {summ.get('Low', 0)}")


def pod_md(digest):
    out = subprocess.run([KUBECTL, "-n", "securepipe-app", "get", "pods", "-l", "app=securepipe-app", "-o",
                          "jsonpath={range .items[*]}{.metadata.name} {.spec.nodeName} {.status.containerStatuses[0].imageID} "
                          "{.status.containerStatuses[0].ready}{'\\n'}{end}"], capture_output=True, text=True, timeout=20)
    rows = []
    for line in out.stdout.split("\n"):
        if line.strip():
            name, node, iid, ready = (line.split() + ["", "", "", ""])[:4]
            same = DIGEST.search(iid) and DIGEST.search(iid).group(1) == digest
            rows.append(f"| {name} | {node} | {'✅ trùng' if same else '❌ khác'} | {ready} |")
    return ("**K3s** (pod đang chạy dùng đúng digest vừa ký?)\n\n| Pod | Node | Digest so với Harbor | Ready |\n|---|---|---|---|\n"
            + "\n".join(rows))


def vault_md():
    tok = (SECRETS / "vault-root-token").read_text().strip()   # server side only, never returned
    h = {"X-Vault-Token": tok}
    key = http(f"{VAULT}/transit/keys/cosign", headers=h)["data"]
    pol = http(f"{VAULT}/sys/policies/acl/gitlab-ci", headers=h)["data"]["policy"]
    role = {}
    try:
        role = http(f"{VAULT}/auth/jwt/role/gitlab-ci", headers=h)["data"]
    except Exception:
        pass
    pol = "\n".join(l for l in pol.splitlines() if l.strip() and not l.strip().startswith("#"))
    return ("**Vault** · khóa ký nằm trong Vault, CI không bao giờ thấy khóa riêng\n\n"
            f"| Khóa transit `cosign` | |\n|---|---|\n| Loại | {key['type']} |\n| Số phiên bản | {key['latest_version']} |\n"
            f"| Cho xuất khóa riêng | {'có' if key.get('exportable') else 'KHÔNG'} |\n| Cho xóa | {'có' if key.get('deletion_allowed') else 'KHÔNG'} |\n"
            + (f"| Token CI (JWT role gitlab-ci) | TTL {role.get('token_ttl')} s; chỉ cấp khi "
               + ", ".join(f"{k} = {'/'.join(v) if isinstance(v, list) else v}" for k, v in (role.get('bound_claims') or {}).items())
               + " |\n" if role else "")
            + f"\nPolicy `gitlab-ci` (toàn bộ quyền của CI):\n\n```hcl\n{pol}\n```")


def dojo_md():
    try:
        pw = (SECRETS / "defectdojo-admin-password").read_text().strip()
        tok = http(f"{DOJO}/api-token-auth/", method="POST", headers={"Content-Type": "application/json"},
                   data=json.dumps({"username": "admin", "password": pw}).encode())["token"]
        h = {"Authorization": "Token " + tok}
        counts = {s: http(f"{DOJO}/findings/?active=true&duplicate=false&severity={s}&limit=1", headers=h)["count"]
                  for s in ["Critical", "High", "Medium", "Low"]}
        dup = http(f"{DOJO}/findings/?duplicate=true&limit=1", headers=h)["count"]
        return ("**DefectDojo** (Semgrep + Trivy từ CI, đã khử trùng lặp)\n\n| Critical | High | Medium | Low | Trùng đã gộp |\n|---|---|---|---|---|\n"
                f"| {counts['Critical']} | {counts['High']} | {counts['Medium']} | {counts['Low']} | {dup} |")
    except Exception as exc:
        return f"**DefectDojo**: không đọc được ({type(exc).__name__})"


def policy_md():
    out = subprocess.run([KUBECTL, "get", "policyreports", "-A", "-o", "json"], capture_output=True, text=True, timeout=30)
    items = json.loads(out.stdout or '{"items": []}')["items"]
    p = sum(i.get("summary", {}).get("pass", 0) for i in items)
    f = sum(i.get("summary", {}).get("fail", 0) for i in items)
    pols = subprocess.run([KUBECTL, "get", "clusterpolicy", "-o",
                           "jsonpath={range .items[*]}{.metadata.name} {.spec.validationFailureAction}{.spec.rules[0].validate.failureAction}{.spec.rules[0].verifyImages[0].failureAction}{'\\n'}{end}"],
                          capture_output=True, text=True, timeout=20).stdout
    rows = "\n".join(f"| {l.split()[0]} | {' '.join(l.split()[1:]) or 'Enforce'} |" for l in pols.splitlines() if l.strip())
    return (f"**Kyverno** · PolicyReports: {p} pass, {f} fail\n\n| ClusterPolicy | Chế độ |\n|---|---|\n{rows}")


def evidence():
    d = image_digest()
    parts = [harbor_md(d), pod_md(d)] if d else ["(không đọc được digest của deployment)"]
    parts += [vault_md(), dojo_md(), policy_md()]
    return 200, {"markdown": "\n\n---\n\n".join(parts), "digest": d}


# ---------------------------------------------------------------- routing
def handle(method, path, query):
    """Return (status, body) or None when the path is not ours."""
    q = urllib.parse.parse_qs(query)
    timeout = min(float(q.get("timeout", ["900"])[0]), 1800)
    parts = [p for p in path.split("/") if p][2:]          # strip api, demo
    try:
        if method == "POST" and parts[:1] == ["start"] and len(parts) == 2:
            return start_script(parts[1])
        if method == "GET" and parts[:1] == ["wait"] and len(parts) == 2:
            return wait_case(parts[1], q.get("case", ["1"])[0], timeout)
        if method == "GET" and parts[:1] == ["result"] and len(parts) == 2:
            return script_result(parts[1], timeout)
        if method == "POST" and parts == ["pipeline"]:
            return start_pipeline()
        if method == "GET" and parts[:1] == ["pipeline"] and len(parts) == 4 and parts[2] == "job":
            return pipeline_job(parts[1], parts[3], timeout)
        if method == "GET" and parts[:1] == ["pipeline"] and len(parts) == 3 and parts[2] == "summary":
            return pipeline_summary(parts[1])
        if method == "GET" and parts == ["evidence"]:
            return evidence()
    except Exception as exc:
        return 502, {"error": f"{type(exc).__name__}: {str(exc)[:300]}", "markdown": f"❌ lỗi: {type(exc).__name__}"}
    return None


# ---------------------------------------------------------------- real operations on any image
IMAGE_RE = re.compile(r"^[a-z0-9][a-z0-9./:_@-]{2,250}$")
COSIGN = str(Path.home() / ".local/bin/cosign")


def resolve_image(image):
    image = (image or "").strip()
    if not image:
        d = image_digest()
        return f"harbor.lab.local/securepipe/app@{d}" if d else None
    return image if IMAGE_RE.match(image) else None


def harbor_digest(image):
    """Digest of a harbor.lab.local/<project>/<repo>[:tag|@digest] reference, or None."""
    m = re.match(r"^harbor\.lab\.local/([^/]+)/([^:@]+)(?:[:@](.+))?$", image)
    if not m:
        return None, None, None
    project, repo, ref = m.group(1), m.group(2), m.group(3) or "latest"
    auth = "Basic " + __import__("base64").b64encode(f"{env_file('HARBOR_USER')}:{env_file('HARBOR_SECRET')}".encode()).decode()
    try:
        art = http(f"{HARBOR}/api/v2.0/projects/{project}/repositories/{urllib.parse.quote(repo, safe='')}/artifacts/{ref}",
                   headers={"Authorization": auth})
        return project, repo, art["digest"]
    except Exception:
        return project, repo, None


def verify_image(image):
    img = resolve_image(image)
    if not img:
        return 400, {"markdown": "❌ Tên image không hợp lệ"}
    project, repo, digest = harbor_digest(img)
    ref = f"harbor.lab.local/{project}/{repo}@{digest}" if digest else img
    tok = (SECRETS / "vault-root-token").read_text().strip()
    kv = http(f"{VAULT}/kv/data/ci/harbor", headers={"X-Vault-Token": tok})["data"]["data"]
    import base64
    import tempfile
    with tempfile.TemporaryDirectory() as tmp:
        (Path(tmp) / "config.json").write_text(json.dumps({"auths": {"harbor.lab.local": {"auth": base64.b64encode(
            f"{kv['robot_user']}:{kv['robot_secret']}".encode()).decode()}}}))
        env = {**os.environ, "VAULT_ADDR": "https://vault.lab.local", "VAULT_TOKEN": tok, "VAULT_CACERT": CA,
               "SSL_CERT_FILE": CA, "DOCKER_CONFIG": tmp}
        pub = Path(tmp) / "cosign.pub"
        pub.write_text(subprocess.run([COSIGN, "public-key", "--key", "hashivault://cosign"], env=env,
                                      capture_output=True, text=True, timeout=60).stdout)
        checks = [("Chữ ký Cosign (khóa trong Vault transit)", [COSIGN, "verify", "--key", "hashivault://cosign", "--insecure-ignore-tlog", ref]),
                  ("SBOM CycloneDX (attestation đã ký)", [COSIGN, "verify-attestation", "--key", str(pub), "--insecure-ignore-tlog", "--type", "cyclonedx", ref]),
                  ("Provenance SLSA v1 (attestation đã ký)", [COSIGN, "verify-attestation", "--key", str(pub), "--insecure-ignore-tlog", "--type", "slsaprovenance1", ref]),
                  ("Kết quả quét lỗ hổng (attestation đã ký)", [COSIGN, "verify-attestation", "--key", str(pub), "--insecure-ignore-tlog", "--type", "https://securepipe.lab/attestations/vuln-summary/v1", ref])]
        rows, all_ok = [], True
        for label, argv in checks:
            r = subprocess.run(argv, env=env, capture_output=True, text=True, timeout=120)
            ok = r.returncode == 0
            all_ok &= ok
            err = "" if ok else clean((r.stderr.strip().splitlines() or [""])[-1])[:150].replace("|", "/")
            rows.append(f"| {label} | {'✅ hợp lệ' if ok else '❌ không hợp lệ'} | {err} |")
    md = (f"### {'✅ Image hợp lệ: đã ký và đủ attestation' if all_ok else '🛑 Image KHÔNG hợp lệ'}\n\n`{ref}`\n\n"
          "| Kiểm tra (cosign) | Kết quả | Chi tiết |\n|---|---|---|\n" + "\n".join(rows))
    if digest and project == "securepipe" and repo == "app":
        md += "\n\n" + harbor_md(digest) + "\n\n" + pod_md(digest)
    return 200, {"ok": all_ok, "markdown": md, "image": ref}


def deploy_image(image):
    img = resolve_image(image)
    if not img:
        return 400, {"markdown": "❌ Tên image không hợp lệ"}
    name = f"try-{int(time.time())}"
    pod = {"apiVersion": "v1", "kind": "Pod",
           "metadata": {"name": name, "namespace": "securepipe-app", "labels": {"securepipe.lab/try": "portal"}},
           "spec": {"containers": [{"name": "app", "image": img}], "restartPolicy": "Never"}}
    r = subprocess.run([KUBECTL, "apply", "-f", "-"], input=json.dumps(pod), capture_output=True, text=True, timeout=60)
    if r.returncode != 0:
        lines = [clean(l) for l in r.stderr.splitlines()]
        reason = case_reason(lines) or next((l for l in lines if l.strip()), "")[:200]
        return 200, {"allowed": False, "markdown":
                     f"### 🛑 BỊ CHẶN khi vào cụm K3s\n\n`{img}`\n\n**Lý do:** {reason}\n\n```\n" + "\n".join(lines[:12]) + "\n```"}
    state, node, iid = "", "", ""
    for _ in range(45):
        q = subprocess.run([KUBECTL, "-n", "securepipe-app", "get", "pod", name, "-o", "json"], capture_output=True, text=True, timeout=20)
        try:
            st = json.loads(q.stdout)
            node = st["spec"].get("nodeName", "")
            cs = (st["status"].get("containerStatuses") or [{}])[0]
            iid = cs.get("imageID", "")
            state = next(iter(cs.get("state", {}) or {"Pending": 1}))
            if state in ("running", "terminated"):
                break
        except Exception:
            pass
        time.sleep(2)
    subprocess.run([KUBECTL, "-n", "securepipe-app", "delete", "pod", name, "--wait=false"], capture_output=True, timeout=30)
    return 200, {"allowed": True, "markdown":
                 f"### ✅ ĐƯỢC CHO QUA: Kyverno chấp nhận, pod đã chạy\n\n`{img}`\n\n| Pod | Node | Trạng thái | imageID |\n|---|---|---|---|\n"
                 f"| {name} | {node} | {state} | `{iid[-80:]}` |\n\nPod thử đã được xóa sau khi kiểm."}


def security_overview():
    return 200, {"markdown": "\n\n---\n\n".join([vault_md(), dojo_md(), policy_md()])}


_old_handle = handle


def handle(method, path, query, body=None):  # noqa: F811  extends the router above
    parts = [p for p in path.split("/") if p][2:]
    data = {}
    try:
        data = json.loads(body or b"{}")
    except Exception:
        pass
    try:
        if method == "POST" and parts == ["verify-image"]:
            return verify_image(data.get("image", ""))
        if method == "POST" and parts == ["deploy-image"]:
            return deploy_image(data.get("image", ""))
        if method == "GET" and parts == ["overview"]:
            return security_overview()
    except Exception as exc:
        return 502, {"error": f"{type(exc).__name__}: {str(exc)[:300]}", "markdown": f"❌ lỗi: {type(exc).__name__}"}
    return _old_handle(method, path, query)
