"""Turn raw source data into nodes / edges / swimlane. No value is invented: missing data -> state 'unknown' + reason."""

RANK = {"failed": 5, "unknown": 4, "warning": 3, "running": 2, "queued": 1, "healthy": 1, "not_deployed": 0}
STAGE_ORDER = ["secrets", "sast-sca", "sonarqube", "gate", "dojo-report", "build", "sbom", "sign", "attest", "verify", "deploy",
               "vault-proof"]
JOB_NODES = [
    ("commit-signature", "Commit signature", "secrets"), ("sonarqube", "SonarQube scan", "sonarqube"),
    ("gitleaks", "Gitleaks", "secrets"), ("semgrep", "Semgrep", "sast-sca"), ("trivy-fs", "Trivy fs", "sast-sca"),
    ("quality-gate", "Quality gate", "gate"), ("defectdojo-upload", "Dojo upload", "dojo-report"),
    ("kaniko-build", "Kaniko build", "build"), ("sbom-syft", "Syft SBOM", "sbom"), ("trivy-image", "Trivy image", "sbom"),
    ("cosign-sign", "Cosign sign", "sign"), ("cosign-attest", "Cosign attest", "attest"),
    ("cosign-verify", "Cosign verify", "verify"), ("deploy-securepipe", "Deploy", "deploy"),
    ("vault-jwt-proof", "JWT proof", "vault-proof"),
]
JOB_IDS = {j[0] for j in JOB_NODES}
RUNNING = {"running"}
QUEUED = {"created", "pending", "preparing", "waiting_for_resource", "waiting_for_callback"}
NOT_DEPLOYED = {
    "sonarqube-server": ("SonarQube", "sonarqube", "Not deployed: no container, no sonarqube.lab.local DNS (discovery "
                                        "2026-11-18). Semgrep covers SAST by design."),
    "harbor-scanner": ("Image scanner", "trivy-adapter", "Not deployed: GET /api/v2.0/scanners returned [] and no "
                                                         "trivy-adapter container (discovery 2026-11-18). Image CVEs "
                                                         "come from the CI trivy-fs job + DefectDojo."),
}
EDGES = [
    # (source, target, label, active-when job running, kind)
    ("developer", "gitlab", "git push / MR", None, "flow"),
    ("gitlab", "gitleaks", "source", "gitleaks", "flow"),
    ("gitlab", "semgrep", "source", "semgrep", "flow"),
    ("gitlab", "trivy-fs", "source", "trivy-fs", "flow"),
    ("semgrep", "quality-gate", "semgrep JSON", "quality-gate", "flow"),
    ("trivy-fs", "quality-gate", "trivy JSON", "quality-gate", "flow"),
    ("gitleaks", "quality-gate", "stage order", "quality-gate", "order"),
    ("semgrep", "defectdojo-upload", "semgrep JSON", "defectdojo-upload", "flow"),
    ("trivy-fs", "defectdojo-upload", "trivy JSON", "defectdojo-upload", "flow"),
    ("defectdojo-upload", "defectdojo", "import-scan", "defectdojo-upload", "flow"),
    ("quality-gate", "kaniko-build", "gate passed", "kaniko-build", "order"),
    ("vault", "kaniko-build", "Harbor robot (KV)", "kaniko-build", "flow"),
    ("kaniko-build", "harbor", "push image", "kaniko-build", "flow"),
    ("harbor", "sbom-syft", "pull by digest", "sbom-syft", "flow"),
    ("harbor", "trivy-image", "image layers by digest", "trivy-image", "flow"),
    ("vault", "trivy-image", "Harbor robot (KV)", "trivy-image", "flow"),
    ("sbom-syft", "cosign-attest", "CycloneDX SBOM", "cosign-attest", "flow"),
    ("cosign-sign", "vault", "transit sign", "cosign-sign", "flow"),
    ("cosign-sign", "harbor", "push signature", "cosign-sign", "flow"),
    ("cosign-attest", "vault", "transit sign", "cosign-attest", "flow"),
    ("cosign-attest", "harbor", "push attestations", "cosign-attest", "flow"),
    ("harbor", "cosign-verify", "signature + attestations", "cosign-verify", "flow"),
    ("vault", "cosign-verify", "public key", "cosign-verify", "flow"),
    ("cosign-verify", "deploy-securepipe", "verified digest", "deploy-securepipe", "order"),
    ("vault", "deploy-securepipe", "kubeconfig (KV)", "deploy-securepipe", "flow"),
    ("deploy-securepipe", "k3s", "kubectl apply", "deploy-securepipe", "flow"),
    ("k3s", "kyverno", "admission review", "deploy-securepipe", "flow"),
    ("kyverno", "harbor", "verify signature", "deploy-securepipe", "flow"),
    ("kyverno", "app", "admit pod", "deploy-securepipe", "flow"),
    ("vault-jwt-proof", "vault", "JWT login + sign", "vault-jwt-proof", "flow"),
    ("gitlab", "commit-signature", "commit", "commit-signature", "flow"),
    ("gitlab", "sonarqube", "source", "sonarqube", "flow"),
    ("sonarqube", "sonarqube-server", "analysis", "sonarqube", "flow"),
    ("harbor", "harbor-scanner", "scan on push", "kaniko-build", "flow"),
]


def job_state(job):
    if not job:
        return "unknown"
    st = job.get("status")
    if st == "success":
        return "healthy"
    if st == "failed":
        return "warning" if job.get("allow_failure") else "failed"
    if st in RUNNING:
        return "running"
    if st in QUEUED:
        return "queued"
    if st in ("skipped", "canceled", "canceling", "manual", "scheduled"):
        return "warning"
    return "unknown"


def short(d):
    return d.split(":", 1)[1][:12] if d and ":" in d else d


def worst(states):
    states = [s for s in states if s != "not_deployed"]
    return max(states, key=lambda s: RANK[s]) if states else "unknown"


class Ctx:
    def __init__(self, sources):
        self.src = sources

    def data(self, name):
        return self.src[name].data

    def ok(self, name):
        return self.src[name].ok is True

    def err(self, name):
        s = self.src[name]
        if s.ok is None:
            return f"{name}: not polled yet"
        return None if s.ok else f"{name}: {s.error}"

    def container(self, name):
        d = self.data("docker")
        return (d or {}).get("containers", {}).get(name)


def containers_state(ctx, names):
    """failed if a container is missing/not running/unhealthy; returns (state, problems, rows)."""
    if not ctx.ok("docker"):
        return "unknown", [ctx.err("docker")], []
    problems, rows = [], []
    for n in names:
        c = ctx.container(n)
        if not c:
            problems.append(f"container {n} not found")
            continue
        rows.append(c)
        if c["status"] != "running":
            problems.append(f"{n}: {c['status']} (exit {c['exit_code']})")
        elif c["health"] == "unhealthy":
            problems.append(f"{n}: unhealthy - {c['health_output'] or 'no healthcheck output'}")
    return ("failed" if problems else "healthy"), problems, rows


def node(nid, label, kind, state, badge, summary, *, stage=None, last_event=None, error=None, details=None,
         digest=None, meta=None):
    return {"id": nid, "label": label, "kind": kind, "state": state, "badge": badge, "summary": summary,
            "stage": stage, "last_event": last_event, "error": error, "digest": digest, "meta": meta or {},
            "details": details or {}}


DIGEST_CONSUMERS = ["sbom-syft", "trivy-image", "cosign-sign", "cosign-attest", "cosign-verify", "deploy-securepipe"]


def attach_job_digests(jobs):
    """kaniko-build's IMAGE_DIGEST is passed to these jobs via its dotenv artifact (onprem/ci/.gitlab-ci.yml)."""
    k = jobs.get("kaniko-build")
    kd = (k or {}).get("details", {})
    digest = (kd.get("facts") or {}).get("image_digest")
    k_pid = (kd.get("job") or {}).get("pipeline_id")
    if k and digest:
        k["digest"] = digest
    for nid in DIGEST_CONSUMERS:
        n = jobs.get(nid)
        if not n or not digest:
            continue
        job = n["details"].get("job") or {}
        if job.get("pipeline_id") == k_pid and job.get("status") not in ("skipped", "manual", "created"):
            n["digest"] = digest
            n["details"]["digest_source"] = f"IMAGE_DIGEST from kaniko-build dotenv, pipeline #{k_pid}"


def job_nodes(ctx):
    gl = ctx.data("gitlab")
    out = {}
    latest_id = ((gl or {}).get("latest") or {}).get("id")
    for nid, label, stage in JOB_NODES:
        if gl is None:
            out[nid] = node(nid, label, "job", "unknown", None, "no GitLab data", stage=stage, error=ctx.err("gitlab"))
            continue
        j = gl["focus"].get(nid)
        runs = gl["runs"].get(nid, [])
        if not j:
            out[nid] = node(nid, label, "job", "unknown", None, "no run of this job in the last 100 GitLab jobs",
                            stage=stage, details={"runs": runs})
            continue
        in_latest = j["pipeline_id"] == latest_id
        state = job_state(j)
        status = j["status"]
        f = j.get("findings") or {}
        facts = j.get("facts") or {}
        badge = None
        if status in RUNNING:
            badge = "running"
        elif status in QUEUED:
            badge = "queued"
        elif nid == "gitleaks" and "total" in f:
            badge = f"{f['total']} leaks"
        elif nid == "semgrep" and "by_severity" in f:
            b = f["by_severity"]
            badge = f"E{b.get('ERROR', 0)} W{b.get('WARNING', 0)}"
        elif nid == "trivy-fs" and "by_severity" in f:
            b = f["by_severity"]
            badge = f"C{b.get('CRITICAL', 0)} H{b.get('HIGH', 0)}" + (f" S{len(f['secrets'])}" if f.get("secrets")
                                                                      else "")
        elif nid == "quality-gate" and facts.get("gate_result"):
            badge = facts["gate_result"] + (f" {len(facts['violations'])}" if facts.get("violations") else "")
        elif nid == "kaniko-build" and facts.get("image_digest"):
            badge = "pushed"
        elif nid == "sbom-syft" and "components" in f:
            badge = f"{f['components']} comps"
        else:
            badge = status
        if not in_latest:
            badge = f"last #{j['pipeline_id']}"
        summary = f"{status} in pipeline #{j['pipeline_id']} ({j['ref']})"
        if not in_latest:
            summary += f" - not part of latest pipeline #{latest_id}"
        if status == "failed" and j.get("failure_reason"):
            summary += f" - {j['failure_reason']}"
        stale_err = ctx.err("gitlab")
        if stale_err:
            state = "unknown"
        out[nid] = node(
            nid, label, "job", state, badge, summary, stage=stage,
            last_event=j.get("finished_at") or j.get("started_at") or j.get("created_at"), error=stale_err,
            meta={"in_latest": in_latest, "status": status, "duration": j.get("duration"),
                  "started_at": j.get("started_at"), "pipeline_id": j["pipeline_id"],
                  "sev": f.get("by_severity") if isinstance(f, dict) else None,
                  "secrets": len(f.get("secrets") or []) if isinstance(f, dict) else 0},
            details={
                "job": {k: j.get(k) for k in ("id", "status", "stage", "created_at", "started_at", "finished_at",
                                              "duration", "queued_duration", "failure_reason", "allow_failure",
                                              "web_url", "pipeline_id", "ref", "runner")},
                "in_latest_pipeline": in_latest,
                "now_running": j.get("trace_tail", [])[-8:] if status in RUNNING else [],
                "trace_tail": j.get("trace_tail", [])[-25:],
                "trace_lines": j.get("trace_lines"),
                "trace_error": j.get("trace_error"),
                "error_excerpt": j.get("error_excerpt", []),
                "findings": j.get("findings"),
                "facts": facts,
                "runs": runs,
            })
    return out


def running_jobs(ctx):
    gl = ctx.data("gitlab") or {}
    return {j["name"] for j in gl.get("latest_jobs", []) if j["status"] in RUNNING}


def service_nodes(ctx, jobs):
    gl = ctx.data("gitlab") or {}
    run = running_jobs(ctx)
    latest = gl.get("latest") or {}
    out = {}

    # developer
    if ctx.data("gitlab") is None:
        out["developer"] = node("developer", "Developer", "actor", "unknown", None, "no GitLab data",
                                error=ctx.err("gitlab"))
    else:
        c, mr = latest.get("commit") or {}, latest.get("merge_request")
        who = (mr or {}).get("author") or latest.get("user")
        out["developer"] = node(
            "developer", "Developer", "actor", "unknown" if ctx.err("gitlab") else "healthy",
            c.get("short_id"), f"{who} · {c.get('title')}" if c else "no commit data",
            last_event=latest.get("created_at"), error=ctx.err("gitlab"),
            details={"commit": c, "merge_request": mr, "pipeline_source": latest.get("source"),
                     "pipeline_user": latest.get("user"), "ref": latest.get("ref")})

    # gitlab
    cstate, probs, rows = containers_state(ctx, ["gitlab", "gitlab-runner"])
    runners = gl.get("runners") or []
    state = cstate
    if ctx.err("gitlab"):
        state = "failed" if cstate == "failed" else "unknown"
    elif cstate == "healthy":
        if not any(r.get("online") for r in runners):
            state, probs = "warning", probs + ["no online runner"]
        elif latest.get("status") in RUNNING | QUEUED:
            state = "running"
    out["gitlab"] = node(
        "gitlab", "GitLab CE", "service", state,
        f"#{latest.get('id')}" if latest else None,
        f"GitLab {gl.get('version')} · runners online: {sum(1 for r in runners if r.get('online'))}/{len(runners)}"
        + (f" · {'; '.join(probs)}" if probs else ""),
        stage=latest.get("status"), last_event=latest.get("created_at"), error=ctx.err("gitlab"),
        details={"version": gl.get("version"), "runners": runners, "containers": rows, "problems": probs,
                 "latest_pipeline": latest, "runs": gl.get("pipelines", [])[:10]})

    # harbor
    hb = ctx.data("harbor")
    hnames = ["nginx", "harbor-core", "harbor-db", "harbor-jobservice", "harbor-portal", "redis", "registry",
              "registryctl", "harbor-log"]
    cstate, probs, rows = containers_state(ctx, hnames)
    main = gl.get("last_main_success") or {}
    focus_k = (gl.get("focus") or {}).get("kaniko-build") or {}
    built = (focus_k.get("facts") or {}).get("image_digest") or main.get("image_digest")
    art = next((a for a in (hb or {}).get("artifacts", []) if a["digest"] == built), None) if hb else None
    kinds = ((art or {}).get("referrers") or {}).get("kinds", {})
    attached = {k: k in kinds for k in ("signature", "sbom", "provenance")}
    if hb is None or ctx.err("harbor"):
        state = "failed" if cstate == "failed" else "unknown"
    elif hb["health"].get("status") != "healthy" or cstate == "failed":
        state = "failed"
        probs = probs + [f"{c['name']}: {c['status']}" for c in hb["health"].get("components", [])
                         if c.get("status") != "healthy"]
    elif run & {"kaniko-build", "sbom-syft", "trivy-image", "cosign-sign", "cosign-attest", "cosign-verify"}:
        state = "running"
    elif art and not all(attached.values()):
        att = (gl.get("focus") or {}).get("cosign-attest") or {}
        state = "warning" if att.get("status") in ("success", "failed") else "healthy"
        if state == "warning":
            probs = probs + [f"missing on {short(built)}: " + ", ".join(k for k, v in attached.items() if not v)]
    else:
        state = "healthy"
    badge = None
    if art:
        missing = [k for k, v in (("sig", "signature"), ("sbom", "sbom"), ("prov", "provenance")) if not attached[v]]
        badge = "3/3 linked" if not missing else "no " + "+".join(missing)
    out["harbor"] = node(
        "harbor", "Harbor", "service", state, badge,
        (f"{hb['repository']['artifact_count']} images in "
         f"{ctx.data('harbor')['repository']['name']}" if hb else "no Harbor data")
        + (f" · {'; '.join(probs)}" if probs else ""),
        stage=", ".join(sorted(run & {"kaniko-build", "sbom-syft", "cosign-sign", "cosign-attest", "cosign-verify"}))
        or None,
        last_event=(hb or {}).get("repository", {}).get("update_time"), error=ctx.err("harbor"),
        digest=built if art else None,
        details={"health": (hb or {}).get("health"), "containers": rows, "problems": probs,
                 "latest_built_digest": built, "latest_built_attached": attached if art else None,
                 "latest_built_in_harbor": bool(art) if hb and built else None,
                 "runs": (hb or {}).get("artifacts", [])[:10]})

    # vault
    vt = ctx.data("vault")
    cstate, probs, rows = containers_state(ctx, ["vault"])
    vjobs = {"kaniko-build", "trivy-image", "cosign-sign", "cosign-attest", "cosign-verify", "deploy-securepipe", "vault-jwt-proof"}
    if vt is None or ctx.err("vault"):
        state = "failed" if cstate == "failed" else "unknown"
        badge = None
    else:
        h, k = vt["health"], vt["transit_key"] or {}
        if h.get("sealed") or not h.get("initialized") or cstate == "failed":
            state = "failed"
            probs = probs + (["sealed"] if h.get("sealed") else [])
        elif k.get("present") is False:
            state, probs = "failed", probs + [f"transit key missing: {k.get('error')}"]
        elif k.get("present") is None:
            state, probs = "unknown", probs + [f"transit key unreadable: {k.get('error')}"]
        elif run & vjobs:
            state = "running"
        else:
            state = "healthy"
        badge = "sealed" if h.get("sealed") else "unsealed"
    out["vault"] = node(
        "vault", "Vault", "service", state, badge,
        (f"Vault {vt['health'].get('version')} · {'sealed' if vt['health'].get('sealed') else 'unsealed'}" if vt else "no Vault data")
        + (f" · {'; '.join(probs)}" if probs else ""),
        stage=", ".join(sorted(run & vjobs)) or None, error=ctx.err("vault"),
        details={"health": (vt or {}).get("health"), "transit_key": (vt or {}).get("transit_key"),
                 "containers": rows, "problems": probs,
                 "runs": ((gl.get("runs") or {}).get("cosign-sign") or [])[:10]})

    # defectdojo
    dd = ctx.data("defectdojo")
    dnames = ["dojo-nginx", "dojo-uwsgi", "dojo-postgres", "dojo-redis", "dojo-celery-worker", "dojo-celery-beat"]
    cstate, probs, rows = containers_state(ctx, dnames)
    hard = [p for p in probs if "unhealthy" not in p]
    if dd is None or ctx.err("defectdojo"):
        state = "failed" if hard else "unknown"
    elif hard or dd["web_http"] != 200:
        state = "failed"
    elif probs:
        state = "warning"
    elif "defectdojo-upload" in run:
        state = "running"
    else:
        state = "healthy"
    fnd = (dd or {}).get("findings")
    if fnd:
        s = fnd["active_by_severity"]
        badge = f"C{s['Critical']} H{s['High']} M{s['Medium']}"
    else:
        badge = "no data"
    out["defectdojo"] = node(
        "defectdojo", "DefectDojo", "service", state, badge,
        (("sign-in page answers" if dd['web_http'] == 200 else f"sign-in page answers HTTP {dd['web_http']}") if dd else "no DefectDojo data")
        + (f" · {'; '.join(probs)}" if probs else "")
        + (f" · {dd['findings_error']}" if dd and dd.get("findings_error") else ""),
        error=ctx.err("defectdojo"),
        details={"web_http": (dd or {}).get("web_http"), "findings": fnd, "findings_error": (dd or {}).get(
            "findings_error"), "engagement": (dd or {}).get("engagement"), "containers": rows, "problems": probs,
                 "runs": ((gl.get("runs") or {}).get("defectdojo-upload") or [])[:10]})

    # k3s / kyverno / app
    k8 = ctx.data("k8s")
    cstate, probs, rows = containers_state(ctx, [
        "k3d-securepipe-server-0", "k3d-securepipe-serverlb", "k3d-securepipe-agent-1-0", "k3d-securepipe-agent-2-0",
        "k3d-securepipe-agent-3-0"])
    if k8 is None or ctx.err("k8s"):
        state = "failed" if cstate == "failed" else "unknown"
    else:
        notready = [n["name"] for n in k8["nodes"] if n["ready"] != "True"]
        probs = probs + [f"machine {n} is offline" for n in notready]
        # a joined machine that is switched off leaves the cluster degraded, not down
        own = [n for n in notready if n.startswith("k3d-")]
        state = ("failed" if own or cstate == "failed" else "warning" if notready
                 else "running" if "deploy-securepipe" in run else "healthy")
    out["k3s"] = node(
        "k3s", "K3s (k3d)", "service", state,
        "node Ready" if k8 and all(n["ready"] == "True" for n in k8["nodes"]) else None,
        (f"{sum(n['ready'] == 'True' for n in k8['nodes'])} of {len(k8['nodes'])} nodes ready · {k8['nodes'][0]['kubelet'] if k8['nodes'] else ''}" if k8 else "no K8s data")
        + (f" · {'; '.join(probs)}" if probs else ""),
        error=ctx.err("k8s"),
        details={"nodes": (k8 or {}).get("nodes"), "containers": rows, "problems": probs,
                 "runs": ((gl.get("runs") or {}).get("deploy-securepipe") or [])[:10]})

    if k8 is None or ctx.err("k8s"):
        out["kyverno"] = node("kyverno", "Kyverno", "service", "unknown", None, "no K8s data", error=ctx.err("k8s"))
        out["app"] = node("app", "securepipe-app", "service", "unknown", None, "no K8s data", error=ctx.err("k8s"))
        return out

    pods = k8["kyverno_pods"]
    badpods = [p["name"] for p in pods if not (p["phase"] == "Running" and p["ready"])]
    badpol = [p["name"] for p in k8["policies"] if p["ready"] != "True"]
    pr = k8["policy_reports"]
    # reports also cover ReplicaSets kept only as rollout history; a result matters when something of it still runs
    live = [p["name"] for p in k8["app_pods"]]
    for f in pr["failing"]:
        f["in_use"] = any(p == f["resource"] or p.startswith(f"{f['resource']}-") for p in live)
    fails = sum(f["in_use"] for f in pr["failing"])
    old = len(pr["failing"]) - fails
    probs = [f"pod {p} not ready" for p in badpods] + [f"policy {p} not Ready" for p in badpol]
    if any("admission" in p for p in badpods) or badpol or not pods:
        state = "failed"
    elif badpods or fails:
        state = "warning"
        if fails:
            probs.append(f"{fails} running workloads break a policy")
    else:
        state = "running" if "deploy-securepipe" in run else "healthy"
    enforce = sum(1 for p in k8["policies"] if "Enforce" in p["failure_actions"])
    out["kyverno"] = node(
        "kyverno", "Kyverno", "service", state, f"{fails} fail",
        f"{len(pods) - len(badpods)}/{len(pods)} pods ready · policy results: {pr['summary'].get('pass', 0)} pass, "
        f"{fails} fail" + (f", {old} for old versions that no longer run" if old else ""),
        last_event=(k8["policy_events"][0]["time"] if k8["policy_events"] else None),
        details={"pods": pods, "policies": k8["policies"], "policy_reports": pr, "problems": probs,
                 "runs": k8["policy_events"][:10]})

    dep = k8["deployment"]
    running_digests = sorted({(p["image_id"] or "").split("@")[-1] for p in k8["app_pods"]
                              if p["owner"] == "ReplicaSet" and p["image_id"]})
    expected = main.get("image_digest")
    probs = []
    rolling = dep.get("progressing_reason") == "ReplicaSetUpdated" or (
        dep.get("observed_generation") or 0) < (dep.get("generation") or 0)
    if not dep["replicas"] or dep["ready"] < dep["replicas"]:
        state = "running" if ("deploy-securepipe" in run or rolling) else "failed"
        probs.append(f"ready {dep['ready']}/{dep['replicas']}"
                     + (" - rolling out (Progressing=ReplicaSetUpdated)" if rolling else ""))
    elif expected and running_digests and expected not in running_digests and "deploy-securepipe" not in run:
        state = "warning"
        probs.append(f"running {', '.join(short(d) for d in running_digests)} != last green main build "
                     f"{short(expected)} (#{main.get('pipeline_id')})")
    else:
        state = "running" if "deploy-securepipe" in run else "healthy"
    out["app"] = node(
        "app", "Running app", "service", state, f"{dep['ready']}/{dep['replicas']} ready",
        f"{dep['ready']} of {dep['replicas']} replicas ready" + (f" · {'; '.join(probs)}" if probs else ""),
        digest=running_digests[0] if len(running_digests) == 1 else None,
        details={"deployment": dep, "pods": k8["app_pods"], "running_digests": running_digests,
                 "expected_digest": expected, "expected_from_pipeline": main.get("pipeline_id"),
                 "digest_match": (expected in running_digests) if expected and running_digests else None,
                 "events": k8["events"][:10], "problems": probs})
    return out


def not_deployed_nodes(ctx):
    out = {}
    containers = ((ctx.data("docker") or {}).get("containers") or {})
    for nid, (label, needle, why) in NOT_DEPLOYED.items():
        seen = [n for n in containers if needle in n]
        if seen:
            state, probs, rows = containers_state(ctx, sorted(seen))
            out[nid] = node(nid, label, "service", state, None,
                            "; ".join(probs) or f"{len(rows)} container{'s' if len(rows) != 1 else ''} running",
                            details={"containers": rows, "problems": probs})
        else:
            out[nid] = node(nid, label, "service", "not_deployed", "not deployed", why)
    return out


def _ts(iso):
    from datetime import datetime
    return datetime.fromisoformat(iso.replace("Z", "+00:00")).timestamp() if iso else None


def _pct(values, q):
    if not values:
        return None
    v = sorted(values)
    k = (len(v) - 1) * q
    lo, hi = int(k), min(int(k) + 1, len(v) - 1)
    return v[lo] + (v[hi] - v[lo]) * (k - lo)


def delivery_metrics(gl, now_iso):
    """DORA-style keys from the last 40 main pipelines (window 30 days). Proxies are labelled as such."""
    if gl.get("main_history") is None:
        return {"loaded": False, "error": gl.get("main_history_error")}
    mains = [m for m in gl["main_history"] if m.get("created_at")]
    now = _ts(now_iso)
    win = 30 * 86400
    in_win = [m for m in mains if now - _ts(m["created_at"]) <= win]
    deploys = [m for m in in_win if m.get("deploy_status") == "success" and m.get("deploy_finished_at")]
    d7 = [m for m in deploys if now - _ts(m["deploy_finished_at"]) <= 7 * 86400]
    lead = [_ts(m["deploy_finished_at"]) - _ts(m["commit_created_at"]) for m in deploys if m.get("commit_created_at")]
    finished = [m for m in in_win if m["status"] in ("success", "failed")]
    failed = [m for m in finished if m["status"] == "failed"]
    recov, fail_start = [], None
    for m in sorted(finished, key=lambda m: m["created_at"]):
        if m["status"] == "failed" and fail_start is None:
            fail_start = _ts(m.get("finished_at") or m["created_at"])
        elif m["status"] == "success" and fail_start is not None:
            recov.append(_ts(m.get("finished_at") or m["created_at"]) - fail_start)
            fail_start = None
    return {
        "loaded": True,
        "basis": {"main_pipelines": len(mains), "in_window": len(in_win), "window_days": 30,
                  "oldest": min((m["created_at"] for m in mains), default=None)},
        "deployment_frequency": {"d30": len(deploys), "d7": len(d7),
                                 "last": max((m["deploy_finished_at"] for m in deploys), default=None),
                                 "definition": "successful deploy-securepipe jobs on main"},
        "lead_time": {"p50_s": _pct(lead, 0.5), "p90_s": _pct(lead, 0.9), "n": len(lead),
                      "definition": "commit created -> deploy-securepipe finished"},
        "change_fail_rate": {"rate": (len(failed) / len(finished)) if finished else None, "failed": len(failed),
                             "total": len(finished),
                             "definition": "proxy: failed / finished main pipelines (no incident data in the lab)"},
        "recovery_time": {"p50_s": _pct(recov, 0.5), "n": len(recov), "open_failure": fail_start is not None,
                          "definition": "failed main pipeline -> next successful main pipeline"},
    }


def pipeline_stats(gl):
    runs = [h for h in (gl.get("history") or []) if h]
    done = [h for h in runs if h["status"] in ("success", "failed")]
    durs = [h["duration"] for h in done if h.get("duration")]
    return {
        "runs": [{k: h.get(k) for k in ("id", "status", "ref", "source", "duration", "created_at", "web_url")}
                 for h in reversed(runs)],
        "success_rate": (sum(1 for h in done if h["status"] == "success") / len(done)) if done else None,
        "n": len(done), "p50_s": _pct(durs, 0.5), "p90_s": _pct(durs, 0.9),
    }


def security_posture(nodes):
    def det(nid):
        return (nodes.get(nid) or {}).get("details", {})
    trivy = det("trivy-fs").get("findings") or {}
    sem = det("semgrep").get("findings") or {}
    leaks = det("gitleaks").get("findings") or {}
    gate = det("quality-gate").get("facts") or {}
    harbor, app, kyv = det("harbor"), det("app"), det("kyverno")
    pols = kyv.get("policies") or []
    return {
        "trivy": {"by_severity": trivy.get("by_severity"), "secrets": len(trivy.get("secrets") or []),
                  "pipeline": (det("trivy-fs").get("job") or {}).get("pipeline_id")},
        "semgrep": {"by_severity": sem.get("by_severity")},
        "gitleaks": {"total": leaks.get("total")},
        "gate": {"result": gate.get("gate_result"), "violations": len(gate.get("violations") or []),
                 "pipeline": (det("quality-gate").get("job") or {}).get("pipeline_id")},
        "supply_chain": {"attached": harbor.get("latest_built_attached"), "digest": harbor.get("latest_built_digest"),
                         "running_matches_build": app.get("digest_match"),
                         "enforce": sum(1 for p in pols if "Enforce" in p.get("failure_actions", [])),
                         "policies": len(pols),
                         "report_fail": ((kyv.get("policy_reports") or {}).get("summary") or {}).get("fail")},
    }


def build(sources, now):
    ctx = Ctx(sources)
    jobs = job_nodes(ctx)
    attach_job_digests(jobs)
    services = service_nodes(ctx, jobs)
    nodes = {**services, **jobs, **not_deployed_nodes(ctx)}
    gl = ctx.data("gitlab") or {}
    run = running_jobs(ctx)
    latest = gl.get("latest")

    edges = []
    for src, dst, label, when, kind in EDGES:
        if src not in nodes or dst not in nodes:
            continue
        if kind == "disabled":
            active = False
        elif when is None:
            active = bool(latest and latest.get("status") in QUEUED)
        else:
            active = when in run
        edges.append({"id": f"{src}->{dst}", "source": src, "target": dst, "label": label, "kind": kind,
                      "active": active, "when_job": when})

    lanes = {}
    for j in gl.get("latest_jobs", []):
        lanes.setdefault(j["stage"], []).append({
            **{k: j.get(k) for k in ("id", "name", "status", "duration", "queued_duration", "created_at", "started_at",
                                     "finished_at", "web_url", "failure_reason", "allow_failure")},
            "state": job_state(j), "node_id": j["name"] if j["name"] in JOB_IDS else None})
    order = STAGE_ORDER + sorted(s for s in lanes if s not in STAGE_ORDER)
    swimlane = [{"stage": s, "jobs": sorted(lanes[s], key=lambda x: x["name"])} for s in order if s in lanes]

    svc_ids = ["gitlab", "harbor", "vault", "defectdojo", "k3s", "kyverno", "app", "sonarqube-server", "harbor-scanner"]
    overall = worst(nodes[i]["state"] for i in svc_ids if i in nodes)
    if overall == "running":
        overall = "healthy"
    reasons = [f"{nodes[i]['label']}: {nodes[i]['state']} - {nodes[i]['summary']}" for i in svc_ids
               if i in nodes and nodes[i]["state"] in ("failed", "warning", "unknown")]
    return {
        "generated_at": now,
        "overall": {"state": overall, "reasons": reasons},
        "sources": {name: s.public() for name, s in sources.items()},
        "incidents": (ctx.data("incidents") or {}).get("items"),
        "images": (ctx.data("harbor") or {}).get("artifacts"),
        "pipeline": latest,
        "pipelines": gl.get("pipelines", [])[:10],
        "last_main_success": gl.get("last_main_success"),
        "swimlane": swimlane,
        "kpis": {"delivery": delivery_metrics(gl, now), "pipelines": pipeline_stats(gl),
                 "security": security_posture(nodes)},
        "nodes": list(nodes.values()),
        "edges": edges,
    }
