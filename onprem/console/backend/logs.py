"""Reads on demand for the console's list, detail and log pages. Read-only: GitLab, Docker (GET) and the K8s API."""
import re

from .collector import Collector, clean_trace

SECRET = re.compile(
    r"(glpat-|glrt-|gldt-|hvs\.|hvb\.|sqp_|squ_|ghp_)[\w.\-]{6,}"
    r"|eyJ[\w\-]{8,}(?:\.[\w\-]+){0,2}"
    r"|(?i:(?<=password=)|(?<=passwd=)|(?<=secret=)|(?<=token=)|(?<=authorization: bearer ))[^\s&\"',;]{4,}")
MAX_LINES = 5000
PIPELINES = """query($path: ID!, $n: Int!, $s: PipelineStatusEnum) { project(fullPath: $path) { pipelines(first: $n, status: $s) { nodes {
  id status duration createdAt finishedAt ref path source user { username name }
  commit { shortId title } stages { nodes { name status } } jobs(statuses: [FAILED]) { nodes { name } } } } } }"""


class NotFound(Exception):
    pass


def mask(line: str) -> str:
    return SECRET.sub(lambda m: (m.group(1) or "") + "[masked]", line)


def _num(gid: str) -> int:
    return int(gid.rsplit("/", 1)[1])


async def _project_path(c: Collector) -> str:
    if not getattr(c, "_path", None):
        c._path = (await c._glj(f"/api/v4/projects/{c.s.gitlab_project_id}"))["path_with_namespace"]
    return c._path


async def pipelines(c: Collector, n: int, status: str) -> list:
    r = await c.gl.post("/api/graphql", json={"query": PIPELINES, "variables": {
        "path": await _project_path(c), "n": n, "s": status.upper() or None}})
    r.raise_for_status()
    body = r.json()
    if body.get("errors"):
        raise RuntimeError(body["errors"][0].get("message"))
    return [{
        "id": _num(p["id"]), "status": p["status"].lower(), "duration": p["duration"], "created_at": p["createdAt"],
        "finished_at": p["finishedAt"], "ref": p["ref"], "source": p["source"], "web_url": f"{c.s.gitlab_url}{p['path']}",
        "user": (p["user"] or {}).get("username"), "sha": (p["commit"] or {}).get("shortId"),
        "title": (p["commit"] or {}).get("title"),
        "stages": [{"name": s["name"], "status": s["status"]} for s in p["stages"]["nodes"]],
        "failed_jobs": [j["name"] for j in p["jobs"]["nodes"]],
    } for p in body["data"]["project"]["pipelines"]["nodes"]]


async def _gl_or_404(c: Collector, path: str, **params):
    r = await c.gl.get(path, params=params or None)
    if r.status_code == 404:
        raise NotFound(path)
    r.raise_for_status()
    return r


async def pipeline(c: Collector, pid: int) -> dict:
    base = f"/api/v4/projects/{c.s.gitlab_project_id}"
    p = (await _gl_or_404(c, f"{base}/pipelines/{pid}")).json()
    jobs = (await _gl_or_404(c, f"{base}/pipelines/{pid}/jobs", per_page=100)).json()
    commit = (await _gl_or_404(c, f"{base}/repository/commits/{p['sha']}")).json()
    return {**{k: p.get(k) for k in ("id", "status", "ref", "sha", "source", "created_at", "started_at", "finished_at",
                                     "duration", "queued_duration", "web_url")},
            "user": (p.get("user") or {}).get("username"), "title": commit.get("title"),
            "commit_url": commit.get("web_url"), "author": commit.get("author_name"),
            "jobs": sorted((c._job_public(j) for j in jobs), key=lambda j: j["id"])}


async def job(c: Collector, jid: int) -> dict:
    j = (await _gl_or_404(c, f"/api/v4/projects/{c.s.gitlab_project_id}/jobs/{jid}")).json()
    enriched = await c._enrich_job(j)
    return {**c._job_public(j), "user": (j.get("user") or {}).get("username"), "sha": (j.get("commit") or {}).get("short_id"),
            "title": (j.get("commit") or {}).get("title"), "findings": enriched.get("findings"),
            "facts": enriched.get("facts"), "error_excerpt": [mask(x) for x in enriched.get("error_excerpt", [])],
            "artifacts": [{"name": a.get("filename"), "size": a.get("size"), "type": a.get("file_type")}
                          for a in j.get("artifacts", []) if a.get("file_type") != "trace"]}


def _page(lines: list) -> dict:
    return {"total": len(lines), "first": max(1, len(lines) - MAX_LINES + 1), "lines": [mask(x) for x in lines[-MAX_LINES:]]}


async def incident_notes(c: Collector, iid: int) -> list:
    """What people wrote on the incident; GitLab's own activity lines are left out."""
    rows = (await _gl_or_404(c, f"/api/v4/projects/{c.s.gitlab_project_id}/issues/{iid}/notes", sort="asc", per_page=100)).json()
    return [{"created_at": n["created_at"], "author": n["author"]["username"], "body": mask(n["body"][:1000])} for n in rows if not n["system"]]


async def job_log(c: Collector, jid: int) -> dict:
    return _page([x for x in clean_trace((await _gl_or_404(c, f"/api/v4/projects/{c.s.gitlab_project_id}/jobs/{jid}/trace")).text)
                  if not re.fullmatch(r"[\d: ]*", x)])


def log_sources(node: dict) -> list:
    """Only the containers and pods this service is made of can be read, never an arbitrary name."""
    d = node.get("details") or {}
    ns = {"kyverno": "kyverno", "app": "securepipe-app"}.get(node["id"])
    out = [{"id": f"pod:{ns}/{p['name']}", "label": p["name"], "kind": "pod"} for p in d.get("pods") or []] if ns else []
    # proxies mostly log the console's own polling, so they come last and are never the default
    rows = sorted(d.get("containers") or [], key=lambda x: any(w in x["name"] for w in ("nginx", "edge", "serverlb", "portal")))
    return out + [{"id": f"container:{x['name']}", "label": x["name"], "kind": "container"} for x in rows]


def _demux(raw: bytes) -> str:
    """Docker multiplexes stdout and stderr in 8-byte framed chunks unless the container has a TTY."""
    if len(raw) < 8 or raw[0] not in (0, 1, 2) or raw[1:4] != b"\0\0\0":
        return raw.decode("utf-8", "replace")
    out, i = [], 0
    while i + 8 <= len(raw):
        size = int.from_bytes(raw[i + 4:i + 8], "big")
        out.append(raw[i + 8:i + 8 + size])
        i += 8 + size
    return b"".join(out).decode("utf-8", "replace")


async def service_log(c: Collector, node_id: str, source: str, tail: int) -> dict:
    n = c.node_detail(node_id)
    sources = log_sources(n) if n else []
    if not sources:
        raise NotFound(node_id)
    src = next((s for s in sources if s["id"] == source), None) if source else sources[0]
    if not src:
        raise NotFound(source)
    name = src["id"].split(":", 1)[1]
    if src["kind"] == "pod":
        ns, pod = name.split("/")
        r = await c.k8.get(f"/api/v1/namespaces/{ns}/pods/{pod}/log", params={"tailLines": tail, "timestamps": "true"})
        r.raise_for_status()
        text = r.text
    else:
        r = await c.dk.get(f"/containers/{name}/logs", params={"stdout": 1, "stderr": 1, "tail": tail, "timestamps": 1})
        r.raise_for_status()
        text = _demux(r.content)
    # 2026-12-11T12:00:00.123456789Z message -> 12:00:00 message (UTC, like the job logs)
    lines = [re.sub(r"^\d{4}-\d\d-\d\dT(\d\d:\d\d:\d\d)\S* ?", r"\1 ", x) for x in re.sub(r"\x1b\[[0-9;]*[A-Za-z]", "", text).splitlines()]
    return {**_page(lines), "source": src["id"], "sources": sources, "tail": tail}
