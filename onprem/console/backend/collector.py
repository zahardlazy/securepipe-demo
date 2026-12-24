"""Read-only pollers. Every value stored here comes from a real API response; failures are recorded, never filled in."""
import asyncio
import json
import re
import ssl
import time
from collections import Counter, deque
from datetime import datetime, timezone
from urllib.parse import quote

import httpx

from . import derive
from .config import Settings

ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
SECTION = re.compile(r"section_(?:start|end):\d+:\S*?(?=\x1b|$|\s)")
TS = re.compile(r"^\d{4}-\d\d-\d\dT(\d\d:\d\d:\d\d)\.\d+Z \d{2}[OE]\+?\s?")
ERRLINE = re.compile(r"(ERROR|FAIL|fatal|denied|panic|exit code|Traceback|refused|forbidden)", re.I)
IMAGE_DIGEST = re.compile(r"IMAGE_DIGEST=(sha256:[0-9a-f]{64})")
GATE = re.compile(r"QUALITY GATE: (PASS|FAIL)(.*)")
VIOLATION = re.compile(r"\s-\s+((?:Trivy|Semgrep|Gitleaks)\b.*)")

ARTIFACT_FILES = {
    "gitleaks": "gitleaks-report.json",
    "semgrep": "semgrep-results.json",
    "trivy-fs": "trivy-results.json",
    "sbom-syft": "sbom.cdx.json",
    "trivy-image": "trivy-image-results.json",
}
FINISHED = {"success", "failed", "canceled", "skipped", "manual"}
PIPE_FINISHED = {"success", "failed", "canceled", "skipped"}


def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def clean_trace(text: str) -> list:
    out = []
    for raw in text.replace("\r\n", "\n").split("\n"):
        line = raw.split("\r")[-1]
        line = SECTION.sub("", ANSI.sub("", line))
        line = TS.sub(lambda m: m.group(1) + " ", line)
        if line.strip():
            out.append(line.rstrip())
    return out


def trace_facts(name: str, lines: list) -> dict:
    facts = {}
    text = "\n".join(lines)
    if name == "kaniko-build":
        m = IMAGE_DIGEST.search(text)
        facts["image_digest"] = m.group(1) if m else None
    elif name == "quality-gate":
        for line in lines:
            m = GATE.search(line)
            if m:
                facts["gate_result"] = m.group(1)
                facts["gate_line"] = "QUALITY GATE: " + m.group(1) + m.group(2)
        facts["violations"] = [m.group(1).strip() for m in map(VIOLATION.search, lines) if m]
    elif name == "cosign-verify":
        facts["verify_ok_marker"] = any("COSIGN-VERIFY-OK" in line for line in lines)
    elif name == "defectdojo-upload":
        facts["upload_lines"] = [line for line in lines if "UPLOAD-OK" in line][-4:]
    return facts


def summarize_artifact(name: str, data) -> dict:
    if name == "gitleaks":
        rules = Counter(x.get("RuleID", "?") for x in data)
        return {"kind": "secrets", "total": len(data), "by_rule": dict(rules.most_common(6))}
    if name == "semgrep":
        res = data.get("results", [])
        sev = Counter(r.get("extra", {}).get("severity", "UNKNOWN") for r in res)
        return {"kind": "sast", "total": len(res), "by_severity": dict(sev), "scan_errors": len(data.get("errors", []))}
    if name in ("trivy-fs", "trivy-image"):
        sev, top, secrets_found, misconf = Counter(), [], [], 0
        for r in data.get("Results") or []:
            misconf += len(r.get("Misconfigurations") or [])
            for s in r.get("Secrets") or []:
                secrets_found.append({"rule": s.get("RuleID"), "severity": s.get("Severity"), "title": s.get("Title"),
                                      "target": r.get("Target"), "line": s.get("StartLine")})
            for v in r.get("Vulnerabilities") or []:
                s = v.get("Severity", "UNKNOWN")
                sev[s] += 1
                if s in ("CRITICAL", "HIGH"):
                    top.append({"id": v.get("VulnerabilityID"), "pkg": v.get("PkgName"),
                                "installed": v.get("InstalledVersion"), "fixed": v.get("FixedVersion"),
                                "severity": s, "target": r.get("Target")})
        top.sort(key=lambda x: (x["severity"] != "CRITICAL", x["id"] or ""))
        return {"kind": "sca", "total": sum(sev.values()), "by_severity": dict(sev), "top": top[:10],
                "secrets": secrets_found, "misconfigurations": misconf, "target": data.get("ArtifactName"),
                "note": "counts after .trivyignore (applied by the CI job)"}
    if name == "sbom-syft":
        return {"kind": "sbom", "components": len(data.get("components", [])),
                "format": data.get("bomFormat"), "spec_version": data.get("specVersion")}
    return {}


class Source:
    def __init__(self, name: str, interval: float):
        self.name = name
        self.interval = interval
        self.ok = None
        self.error = None
        self.last_attempt = None
        self.last_success = None
        self.latency_ms = None
        self.data = None

    def public(self) -> dict:
        return {"ok": self.ok, "error": self.error, "last_attempt": self.last_attempt,
                "last_success": self.last_success, "latency_ms": self.latency_ms, "interval_s": self.interval,
                "stale": self.ok is False and self.data is not None}


class Collector:
    def __init__(self, s: Settings):
        self.s = s
        ca = ssl.create_default_context(cafile=s.ca_file)
        k8s_ca = ssl.create_default_context(cafile=s.k8s_ca_file)
        self.gl = httpx.AsyncClient(base_url=s.gitlab_url, verify=ca, timeout=15,
                                    headers={"PRIVATE-TOKEN": s.gitlab_token})
        self.hb = httpx.AsyncClient(base_url=s.harbor_url, verify=ca, timeout=15,
                                    auth=(s.harbor_user, s.harbor_secret))
        self.vt = httpx.AsyncClient(base_url=s.vault_url, verify=ca, timeout=10,
                                    headers={"X-Vault-Token": s.vault_token})
        self.dd = httpx.AsyncClient(base_url=s.dojo_url, verify=ca, timeout=20,
                                    headers={"Authorization": f"Token {s.dojo_token}"} if s.dojo_token else {})
        self.k8 = httpx.AsyncClient(base_url=s.k8s_api, verify=k8s_ca, timeout=10,
                                    headers={"Authorization": f"Bearer {s.k8s_token}"})
        self.dk = httpx.AsyncClient(transport=httpx.AsyncHTTPTransport(uds=s.docker_sock),
                                    base_url="http://docker", timeout=10)
        self.sources = {
            "gitlab": Source("gitlab", 2), "docker": Source("docker", 3), "harbor": Source("harbor", 10),
            "vault": Source("vault", 5), "k8s": Source("k8s", 5), "defectdojo": Source("defectdojo", 30),
            "incidents": Source("incidents", 15),
        }
        self._job_cache = {}
        self._pipe_cache = {}
        self._deploy_cache = {}
        self._mh_task = None
        self._main_hist = None
        self._main_hist_err = None
        self._commit_cache = {}
        self._mr_cache = {}
        self._slow = {}
        self._tasks = []
        self._cond = asyncio.Condition()
        self._dirty = True
        self.version = 0
        self._changes = deque(maxlen=60)
        self._prev_states = {}
        self._snapshot = derive.build(self.sources, now_iso())

    # ---------- lifecycle ----------
    async def start(self):
        fns = {"gitlab": self.fetch_gitlab, "docker": self.fetch_docker, "harbor": self.fetch_harbor,
               "vault": self.fetch_vault, "k8s": self.fetch_k8s, "defectdojo": self.fetch_dojo,
               "incidents": self.fetch_incidents}
        for name, fn in fns.items():
            self._tasks.append(asyncio.create_task(self._loop(self.sources[name], fn)))
        self._tasks.append(asyncio.create_task(self._publisher()))

    async def stop(self):
        for t in self._tasks:
            t.cancel()
        for c in (self.gl, self.hb, self.vt, self.dd, self.k8, self.dk):
            await c.aclose()

    async def _loop(self, src: Source, fn):
        while True:
            t0 = time.monotonic()
            src.last_attempt = now_iso()
            try:
                src.data = await fn()
                src.ok, src.error, src.last_success = True, None, src.last_attempt
            except Exception as e:  # recorded verbatim; nodes depending on it become 'unknown'
                src.ok, src.error = False, f"{type(e).__name__}: {e}"[:500]
            src.latency_ms = round((time.monotonic() - t0) * 1000)
            self._dirty = True
            await asyncio.sleep(src.interval)

    async def _publisher(self):
        while True:
            if self._dirty:
                self._dirty = False
                try:
                    snap = derive.build(self.sources, now_iso())
                    for n in snap["nodes"]:
                        old = self._prev_states.get(n["id"])
                        if old is not None and old != n["state"]:
                            self._changes.appendleft({"time": snap["generated_at"], "id": n["id"], "label": n["label"],
                                                      "from": old, "to": n["state"], "summary": n["summary"],
                                                      "error": n["error"]})
                        self._prev_states[n["id"]] = n["state"]
                    snap["changes"] = list(self._changes)
                    self._snapshot = snap
                except Exception as e:
                    self._snapshot = {**self._snapshot, "derive_error": f"{type(e).__name__}: {e}"}
                async with self._cond:
                    self.version += 1
                    self._cond.notify_all()
            await asyncio.sleep(1)

    async def wait_change(self, seen: int):
        async with self._cond:
            await self._cond.wait_for(lambda: self.version != seen)

    def snapshot(self, full: bool) -> dict:
        snap = {**self._snapshot, "version": self.version}
        if not full:
            snap["nodes"] = [{k: v for k, v in n.items() if k != "details"} for n in snap["nodes"]]
        return snap

    def node_detail(self, node_id: str):
        for n in self._snapshot["nodes"]:
            if n["id"] == node_id:
                return {**n, "version": self.version}
        return None

    def _due(self, key: str, every: float) -> bool:
        t = time.monotonic()
        if t - self._slow.get(key, 0) >= every:
            self._slow[key] = t
            return True
        return False

    # ---------- GitLab ----------
    async def _glj(self, path, **params):
        r = await self.gl.get(path, params=params or None)
        r.raise_for_status()
        return r.json()

    async def _enrich_job(self, job: dict) -> dict:
        jid, status, name = job["id"], job["status"], job["name"]
        cached = self._job_cache.get(jid)
        if cached and cached["status"] == status and status in FINISHED:
            return cached["enriched"]
        pid = self.s.gitlab_project_id
        enriched = {"trace_tail": [], "error_excerpt": [], "facts": {}, "findings": None, "trace_error": None}
        if status not in ("created", "pending", "skipped", "manual", "scheduled"):
            try:
                r = await self.gl.get(f"/api/v4/projects/{pid}/jobs/{jid}/trace")
                r.raise_for_status()
                lines = clean_trace(r.text)
                enriched["trace_lines"] = len(lines)
                enriched["trace_tail"] = lines[-40:]
                enriched["error_excerpt"] = [l for l in lines if ERRLINE.search(l)][-12:] if status == "failed" else []
                enriched["facts"] = trace_facts(name, lines)
            except httpx.HTTPError as e:
                enriched["trace_error"] = f"{type(e).__name__}: {e}"[:300]
        art = ARTIFACT_FILES.get(name)
        if art and status in ("success", "failed"):
            if any(a.get("file_type") == "archive" for a in job.get("artifacts", [])):
                try:
                    r = await self.gl.get(f"/api/v4/projects/{pid}/jobs/{jid}/artifacts/{art}")
                    if r.status_code == 404:
                        enriched["findings"] = {"error": f"{art} not in artifacts (HTTP 404)"}
                    else:
                        r.raise_for_status()
                        enriched["findings"] = {"file": art, **summarize_artifact(name, r.json())}
                except (httpx.HTTPError, ValueError) as e:
                    enriched["findings"] = {"error": f"{type(e).__name__}: {e}"[:300]}
            else:
                enriched["findings"] = {"error": "job has no artifact archive"}
        self._job_cache[jid] = {"status": status, "enriched": enriched}
        if len(self._job_cache) > 400:
            for k in sorted(self._job_cache)[:100]:
                self._job_cache.pop(k, None)
        return enriched

    @staticmethod
    def _job_public(j: dict) -> dict:
        return {k: j.get(k) for k in ("id", "name", "stage", "status", "created_at", "started_at", "finished_at",
                                      "duration", "queued_duration", "failure_reason", "allow_failure", "web_url")} | {
            "pipeline_id": (j.get("pipeline") or {}).get("id"), "ref": j.get("ref"),
            "runner": (j.get("runner") or {}).get("description")}

    async def _pipeline_detail(self, base: str, pid: int) -> dict:
        cached = self._pipe_cache.get(pid)
        if cached:
            return cached
        d = await self._glj(f"{base}/pipelines/{pid}")
        rec = {k: d.get(k) for k in ("id", "status", "ref", "source", "sha", "created_at", "started_at", "finished_at",
                                     "duration", "queued_duration", "web_url")}
        if d["status"] in PIPE_FINISHED:
            self._pipe_cache[pid] = rec
        return rec

    async def _pipeline_history(self, base: str, pipelines: list) -> list:
        sem = asyncio.Semaphore(4)

        async def one(p):
            async with sem:
                return await self._pipeline_detail(base, p["id"])
        return list(await asyncio.gather(*(one(p) for p in pipelines)))

    async def _main_history(self, base: str) -> list:
        """Last 40 main pipelines with their deploy job and commit time - input for the delivery metrics."""
        mains = await self._glj(f"{base}/pipelines", ref="main", per_page=40)
        sem = asyncio.Semaphore(4)

        async def one(p):
            pid = p["id"]
            if pid in self._deploy_cache:
                return self._deploy_cache[pid]
            async with sem:
                det = await self._pipeline_detail(base, pid)
                jobs = await self._glj(f"{base}/pipelines/{pid}/jobs", per_page=100)
            dj = next((j for j in jobs if j["name"] == "deploy-securepipe"), None)
            commit = (jobs[0].get("commit") or {}) if jobs else {}
            rec = {**det, "deploy_status": dj["status"] if dj else None,
                   "deploy_finished_at": dj["finished_at"] if dj else None,
                   "commit_created_at": commit.get("created_at"), "commit_short": commit.get("short_id")}
            if det["status"] in PIPE_FINISHED:
                self._deploy_cache[pid] = rec
            return rec
        return list(await asyncio.gather(*(one(p) for p in mains)))

    async def fetch_gitlab(self) -> dict:
        pid = self.s.gitlab_project_id
        base = f"/api/v4/projects/{pid}"
        pipelines = await self._glj(f"{base}/pipelines", per_page=20)
        history = await self._glj(f"{base}/jobs", per_page=100)
        latest, latest_jobs = None, []
        if pipelines:
            latest = await self._glj(f"{base}/pipelines/{pipelines[0]['id']}")
            latest_jobs = await self._glj(f"{base}/pipelines/{latest['id']}/jobs", per_page=100)
        by_name = {}
        for j in history:
            by_name.setdefault(j["name"], []).append(j)
        focus_raw = {j["name"]: j for j in latest_jobs}
        for name, runs in by_name.items():
            focus_raw.setdefault(name, runs[0])
        last_main_ok = next((p for p in pipelines if p["ref"] == "main" and p["status"] == "success"), None)
        main_kaniko = None
        if last_main_ok:
            main_kaniko = next((j for j in history if j["name"] == "kaniko-build"
                                and (j.get("pipeline") or {}).get("id") == last_main_ok["id"]), None)
        targets = list(focus_raw.values()) + ([main_kaniko] if main_kaniko else [])
        sem = asyncio.Semaphore(4)

        async def enrich(j):
            async with sem:
                return j["id"], await self._enrich_job(j)
        enriched = dict(await asyncio.gather(*(enrich(j) for j in targets)))
        focus = {name: {**self._job_public(j), **enriched[j["id"]]} for name, j in focus_raw.items()}

        commit, mr = None, None
        if latest:
            sha = latest["sha"]
            if sha not in self._commit_cache:
                c = await self._glj(f"{base}/repository/commits/{sha}")
                self._commit_cache[sha] = {k: c.get(k) for k in ("short_id", "title", "author_name",
                                                                  "authored_date", "web_url")}
            commit = self._commit_cache[sha]
            m = re.match(r"refs/merge-requests/(\d+)/", latest["ref"])
            if m:
                iid = m.group(1)
                if iid not in self._mr_cache or self._due(f"mr{iid}", 30):
                    d = await self._glj(f"{base}/merge_requests/{iid}")
                    self._mr_cache[iid] = {"iid": d["iid"], "title": d["title"], "state": d["state"],
                                           "author": (d.get("author") or {}).get("username"),
                                           "source_branch": d["source_branch"], "web_url": d["web_url"]}
                mr = self._mr_cache[iid]
        prev = (self.sources["gitlab"].data or {})
        version, runners = prev.get("version"), prev.get("runners")
        if version is None or self._due("glver", 60):
            version = (await self._glj("/api/v4/version")).get("version")
        if runners is None or self._due("glrun", 15):
            runners = [{"id": r["id"], "description": r.get("description"), "status": r.get("status"),
                        "online": r.get("online")} for r in await self._glj("/api/v4/runners/all", per_page=20)]
        history_runs = await self._pipeline_history(base, pipelines[:20])
        # 40 main pipelines x 2 calls on a cold cache: run in the background so live job states are not delayed
        t = self._mh_task
        if t is not None and t.done():
            if not t.cancelled() and t.exception() is None:
                self._main_hist = t.result()
                self._main_hist_err = None
            elif not t.cancelled():
                self._main_hist_err = f"{type(t.exception()).__name__}: {t.exception()}"[:300]
            self._mh_task = t = None
        if t is None and (self._main_hist is None or self._due("mainhist", 30)):
            self._mh_task = asyncio.create_task(self._main_history(base))
        main_history = self._main_hist
        return {
            "version": version,
            "runners": runners,
            "history": history_runs,
            "main_history": main_history,
            "main_history_error": self._main_hist_err,
            "pipelines": [{k: p.get(k) for k in ("id", "status", "ref", "sha", "source", "created_at", "updated_at",
                                                 "web_url")} for p in pipelines],
            "latest": None if not latest else {
                **{k: latest.get(k) for k in ("id", "status", "ref", "sha", "source", "created_at", "started_at",
                                              "finished_at", "duration", "queued_duration", "web_url")},
                "user": (latest.get("user") or {}).get("username"), "commit": commit, "merge_request": mr},
            "latest_jobs": [self._job_public(j) for j in latest_jobs],
            "focus": focus,
            "runs": {name: [self._job_public(j) for j in runs[:10]] for name, runs in by_name.items()},
            "last_main_success": None if not last_main_ok else {
                "pipeline_id": last_main_ok["id"], "sha": last_main_ok["sha"],
                "kaniko_job_id": main_kaniko["id"] if main_kaniko else None,
                "image_digest": enriched.get(main_kaniko["id"], {}).get("facts", {}).get("image_digest")
                if main_kaniko else None},
        }

    # ---------- Incidents: GitLab issues opened by onprem/scripts for every admission denial ----------
    async def fetch_incidents(self) -> dict:
        rows = await self._glj(f"/api/v4/projects/{self.s.gitlab_project_id}/issues", labels="admission-deny",
                               state="all", per_page=100, order_by="created_at")

        def item(i):
            policy, _, workload = re.sub(r"^\[[^]]*]\s*", "", i["title"]).partition(": ")
            text = i.get("description") or ""
            at = re.search(r"^- time: (\S+)", text, re.M)
            image = re.search(r"\b([\w.-]+(?::\d+)?/[\w./-]+(?::[\w.-]+)?(?:@sha256:[0-9a-f]{64})?)(?=:? )", text[text.find("image "):]) if "image " in text else None
            why = ("Its scan evidence is missing" if "image attestations verification failed" in text and "attestation checks failed" not in text
                   else "Not signed with the project key" if "no matching signatures" in text or "no signatures found" in text
                   else "Has a critical vulnerability" if "attestation checks failed" in text
                   else "From a registry that is not allowed" if policy.startswith("restrict-image-registries")
                   else "Does not meet the policy")
            return {"blocked_at": at.group(1) if at else None, "image": image.group(1) if image else None, "why": why,
                    "what": image.group(1).rsplit('/', 1)[-1].split('@')[0] if image else workload.split("/")[-1],
                    "iid": i["iid"], "title": i["title"], "state": i["state"], "policy": policy, "workload": workload,
                    "created_at": i["created_at"], "closed_at": i["closed_at"], "web_url": i["web_url"],
                    "assignee": (i.get("assignee") or {}).get("username"), "description": (i.get("description") or "")[:3000]}
        return {"items": [item(i) for i in rows]}

    # ---------- Docker (GET only) ----------
    async def fetch_docker(self) -> dict:
        r = await self.dk.get("/containers/json", params={"all": "true"})
        r.raise_for_status()

        async def inspect(cid):
            x = await self.dk.get(f"/containers/{cid}/json")
            x.raise_for_status()
            d = x.json()
            st = d.get("State", {})
            h = st.get("Health")
            last_log = (h.get("Log") or [{}])[-1] if h else {}
            return {"name": d["Name"].lstrip("/"), "status": st.get("Status"), "health": h.get("Status") if h else None,
                    "health_output": (last_log.get("Output") or "").strip()[:240] or None,
                    "restarts": d.get("RestartCount"), "started_at": st.get("StartedAt"),
                    "exit_code": st.get("ExitCode"), "image": d.get("Config", {}).get("Image")}
        items = await asyncio.gather(*(inspect(c["Id"]) for c in r.json()))
        return {"containers": {c["name"]: c for c in items}}

    # ---------- Harbor ----------
    async def fetch_harbor(self) -> dict:
        p, repo = self.s.harbor_project, self.s.harbor_repo
        h = await self.hb.get("/api/v2.0/health", auth=None)
        health = h.json() if h.headers.get("content-type", "").startswith("application/json") else {
            "status": f"HTTP {h.status_code}"}
        r = await self.hb.get(f"/api/v2.0/projects/{p}/repositories/{quote(repo, safe='')}")
        r.raise_for_status()
        repo_info = r.json()
        r = await self.hb.get(f"/api/v2.0/projects/{p}/repositories/{quote(repo, safe='')}/artifacts",
                              params={"page_size": 10, "with_tag": "true", "with_scan_overview": "true",
                                      "with_accessory": "true"})
        r.raise_for_status()
        arts = r.json()

        async def referrers(digest):
            x = await self.hb.get(f"/v2/{p}/{repo}/referrers/{digest}")
            if x.status_code != 200:
                return {"error": f"referrers HTTP {x.status_code}"}
            kinds = {}
            for m in x.json().get("manifests", []):
                pred = (m.get("annotations") or {}).get("dev.sigstore.bundle.predicateType", "")
                kind = ("signature" if pred.endswith("/cosign/sign/v1") else "sbom" if "cyclonedx" in pred
                        else "provenance" if "slsa.dev/provenance" in pred else pred or m.get("artifactType"))
                kinds[kind] = {"digest": m.get("digest"), "predicate_type": pred,
                               "created": (m.get("annotations") or {}).get("org.opencontainers.image.created")}
            return {"kinds": kinds}
        refs = await asyncio.gather(*(referrers(a["digest"]) for a in arts))
        artifacts = []
        for i, a in enumerate(arts):
            artifacts.append({"digest": a["digest"], "tags": [t["name"] for t in (a.get("tags") or [])],
                              "push_time": a.get("push_time"), "size": a.get("size"),
                              "scan_overview": a.get("scan_overview") or None,
                              "accessory_count": len(a.get("accessories") or []),
                              "referrers": refs[i] if i < len(refs) else None})
        return {"health": health, "repository": {"name": repo_info.get("name"),
                                                 "artifact_count": repo_info.get("artifact_count"),
                                                 "update_time": repo_info.get("update_time")},
                "artifacts": artifacts}

    # ---------- Vault ----------
    async def fetch_vault(self) -> dict:
        h = await self.vt.get("/v1/sys/health", headers={"X-Vault-Token": ""})
        health = h.json()
        health["http_status"] = h.status_code
        prev = self.sources["vault"].data or {}
        key = prev.get("transit_key")
        if key is None or self._due("vkey", 30):
            r = await self.vt.get(f"/v1/transit/keys/{self.s.vault_transit_key}")
            if r.status_code == 200:
                d = r.json()["data"]
                key = {"present": True, "name": d["name"], "type": d["type"], "latest_version": d["latest_version"],
                       "error": None}
            else:
                key = {"present": None if r.status_code in (403, 503) else False,
                       "error": f"HTTP {r.status_code}: {r.text[:160]}"}
        if self._due("vrenew", 6 * 3600):
            r = await self.vt.post("/v1/auth/token/renew-self")
            self._slow["vrenew_status"] = r.status_code
        return {"health": {k: health.get(k) for k in ("initialized", "sealed", "standby", "version", "http_status",
                                                      "cluster_name")},
                "transit_key": key, "token_renew_http": self._slow.get("vrenew_status")}

    # ---------- Kubernetes (read-only SA) ----------
    async def _k8j(self, path, **params):
        r = await self.k8.get(path, params=params or None)
        r.raise_for_status()
        return r.json()

    async def fetch_k8s(self) -> dict:
        nodes, kyv_pods, app_pods, dep, cpols, preps, ev, pev = await asyncio.gather(
            self._k8j("/api/v1/nodes"),
            self._k8j("/api/v1/namespaces/kyverno/pods"),
            self._k8j("/api/v1/namespaces/securepipe-app/pods"),
            self._k8j("/apis/apps/v1/namespaces/securepipe-app/deployments/securepipe-app"),
            self._k8j("/apis/kyverno.io/v1/clusterpolicies"),
            self._k8j("/apis/wgpolicyk8s.io/v1alpha2/namespaces/securepipe-app/policyreports"),
            self._k8j("/api/v1/namespaces/securepipe-app/events"),
            self._k8j("/api/v1/events", fieldSelector="involvedObject.kind=ClusterPolicy"),
        )

        def pod(p):
            cs = (p.get("status", {}).get("containerStatuses") or [{}])[0]
            return {"name": p["metadata"]["name"], "phase": p["status"].get("phase"), "ready": cs.get("ready"),
                    "restarts": cs.get("restartCount"), "image": cs.get("image"), "image_id": cs.get("imageID"),
                    "owner": ((p["metadata"].get("ownerReferences") or [{}])[0]).get("kind"),
                    "started": p["status"].get("startTime")}

        def cond(obj, ctype):
            return next((c.get("status") for c in obj.get("status", {}).get("conditions", []) if c["type"] == ctype), None)

        def policy(cp):
            actions = set()
            if cp["spec"].get("validationFailureAction"):
                actions.add(cp["spec"]["validationFailureAction"])
            for rule in cp["spec"].get("rules", []):
                for part in [rule.get("validate") or {}] + (rule.get("verifyImages") or []):
                    if part.get("failureAction"):
                        actions.add(part["failureAction"])
            return {"name": cp["metadata"]["name"], "ready": cond(cp, "Ready"), "failure_actions": sorted(actions),
                    "rules": [r.get("name") for r in cp["spec"].get("rules", [])]}

        def event(e):
            return {"time": e.get("lastTimestamp") or e.get("eventTime") or e["metadata"].get("creationTimestamp"),
                    "type": e.get("type"), "reason": e.get("reason"), "message": (e.get("message") or "")[:400],
                    "object": f"{e['involvedObject'].get('kind')}/{e['involvedObject'].get('name')}",
                    "count": e.get("count")}
        summary = Counter()
        failing = []
        for rep in preps.get("items", []):
            for k, v in (rep.get("summary") or {}).items():
                summary[k] += v
            for res in rep.get("results", []):
                if res.get("result") in ("fail", "error"):
                    failing.append({"policy": res.get("policy"), "rule": res.get("rule"),
                                    "message": (res.get("message") or "")[:300],
                                    "resource": (rep.get("scope") or {}).get("name")})
        spec_r = dep["spec"].get("replicas")
        st = dep.get("status", {})
        return {
            "nodes": [{"name": n["metadata"]["name"], "ready": cond(n, "Ready"),
                       "kubelet": n["status"]["nodeInfo"]["kubeletVersion"]} for n in nodes["items"]],
            "kyverno_pods": [pod(p) for p in kyv_pods["items"]],
            "app_pods": [pod(p) for p in app_pods["items"]],
            "deployment": {"name": "securepipe-app", "replicas": spec_r, "ready": st.get("readyReplicas", 0),
                           "updated": st.get("updatedReplicas", 0), "available": cond(dep, "Available"),
                           "image": dep["spec"]["template"]["spec"]["containers"][0]["image"],
                           "generation": dep["metadata"].get("generation"),
                           "progressing_reason": next((c.get("reason") for c in st.get("conditions", [])
                                                       if c["type"] == "Progressing"), None),
                           "observed_generation": st.get("observedGeneration")},
            "policies": [policy(cp) for cp in cpols["items"]],
            "policy_reports": {"count": len(preps.get("items", [])), "summary": dict(summary), "failing": failing[:20]},
            "events": sorted((event(e) for e in ev["items"]), key=lambda x: x["time"] or "", reverse=True)[:15],
            "policy_events": sorted((event(e) for e in pev["items"]), key=lambda x: x["time"] or "", reverse=True)[:15],
        }

    # ---------- DefectDojo ----------
    async def fetch_dojo(self) -> dict:
        web = await self.dd.get("/login", headers={"Authorization": ""})
        out = {"web_http": web.status_code, "findings": None, "findings_error": None, "engagement": None}
        if not self.s.dojo_token:
            out["findings_error"] = ("findings are not shown here: DefectDojo has no read-only role; "
                                     "open DefectDojo to see them")
            return out
        eid = self.s.dojo_engagement_id
        r = await self.dd.get(f"/api/v2/engagements/{eid}/")
        r.raise_for_status()
        e = r.json()
        out["engagement"] = {"id": e["id"], "name": e["name"], "status": e.get("status"), "updated": e.get("updated")}
        counts = {}
        for sev in ("Critical", "High", "Medium", "Low", "Info"):
            r = await self.dd.get("/api/v2/findings/", params={"limit": 1, "active": "true", "severity": sev,
                                                               "test__engagement": eid})
            r.raise_for_status()
            counts[sev] = r.json()["count"]
        out["findings"] = {"active_by_severity": counts, "active_total": sum(counts.values())}
        return out
