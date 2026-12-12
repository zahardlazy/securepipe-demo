"""Pages Audit and Alerts. Read only, like the rest of the console: Docker GET (archive of one log file) and
Prometheus GET on the lab network. Asked only while one of the two pages is open, cached 30 s.

- Vault audit log (/vault/logs/audit.log, turned on by onprem/vault/enable-audit.sh): who used the signing key,
  which CI jobs logged in, every use of the root token, every refused request. Values are HMAC-hashed by Vault.
- Pushes the main-branch hook refused (onprem/gitlab-hooks/pre-receive writes one JSON line each).
- Prometheus alert rules (onprem/monitoring/prometheus/alerts.yml): now, and when they fired in the last 7 days.
"""
import asyncio
import base64
import io
import json
import re
import tarfile
import time
from datetime import datetime, timezone

import httpx

from .collector import Collector

VAULT_LOG = ("vault", "/vault/logs/audit.log")
PUSH_LOG = ("gitlab", "/var/log/gitlab/gitaly/securepipe-refused-push.log")
PROMETHEUS = "sp-prometheus"
MAX_BYTES = 64 * 1024 * 1024       # past this, ask for onprem/vault/rotate-audit.sh instead of reading
CACHE_S = 30
HISTORY_DAYS = 7
SIGN = re.compile(r"^transit/(sign|verify)/([^/]+)")
_cache: dict = {}
_lock = asyncio.Lock()


class TooBig(Exception):
    pass


async def _file(c: Collector, container: str, path: str):
    """The file's lines, or None when it does not exist yet. Docker answers HEAD with the file's stat."""
    h = await c.dk.head(f"/containers/{container}/archive", params={"path": path})
    if h.status_code == 404:
        return None, 0
    h.raise_for_status()
    size = json.loads(base64.b64decode(h.headers.get("X-Docker-Container-Path-Stat", "e30="))).get("size", 0)
    if size > MAX_BYTES:
        raise TooBig(size)
    r = await c.dk.get(f"/containers/{container}/archive", params={"path": path})
    r.raise_for_status()
    with tarfile.open(fileobj=io.BytesIO(r.content)) as t:
        m = t.next()
        data = t.extractfile(m).read() if m else b""
    return data.decode("utf-8", "replace").splitlines(), size


def _who(auth: dict) -> str:
    name = auth.get("display_name") or ""
    if "root" in (auth.get("policies") or []):
        return "root token"
    m = re.match(r"jwt-project_path:([^:]+):ref_type:\w+:ref:(.+)$", name)
    return f"CI job · {m.group(1)} · {m.group(2)}" if m else name.removeprefix("token-") or "no token"


def vault_entries(lines: list) -> dict:
    """Keep what an auditor asks about; skip routine reads by the monitors."""
    uses, refused = [], {}
    for line in lines:
        try:
            d = json.loads(line)
        except ValueError:
            continue
        if d.get("type") != "response":
            continue
        req, auth, err = d.get("request") or {}, d.get("auth") or {}, d.get("error") or ""
        path, when = req.get("path") or "", d.get("time", "")[:19] + "Z"
        client = ((req.get("headers") or {}).get("user-agent") or [""])[0].split(" ")[0]
        if err:
            reason = "invalid or expired token" if "invalid token" in err else "permission denied" if "permission denied" in err else err.strip()[:120]
            k = (path, reason, _who(auth), client)
            g = refused.setdefault(k, {"path": path, "reason": reason, "who": _who(auth), "client": client, "count": 0, "first": when})
            g["count"] += 1
            g["last"] = when
            continue
        m = SIGN.match(path)
        if m:
            what = "signed" if m.group(1) == "sign" else "verified"
        elif path.startswith("auth/jwt/login"):
            what = "ci_login"
        elif "root" in (auth.get("policies") or []):
            what = "root"
        else:
            continue
        uses.append({"time": when, "what": what, "key": m.group(2) if m else None, "path": path, "who": _who(auth), "client": client})
    uses.sort(key=lambda x: x["time"], reverse=True)
    return {"uses": uses[:300], "refused": sorted(refused.values(), key=lambda x: x["last"], reverse=True)}


def push_entries(lines: list) -> list:
    out = []
    for line in lines:
        try:
            d = json.loads(line)
        except ValueError:
            continue
        out.append({k: d.get(k) for k in ("time", "user", "protocol", "ref", "new", "reason")})
    return sorted(out, key=lambda x: x["time"] or "", reverse=True)[:200]


async def _prom(c: Collector, path: str, params: dict) -> dict:
    """Prometheus publishes no host port; the console host reaches it on the lab network by its container address."""
    info = await c.dk.get(f"/containers/{PROMETHEUS}/json")
    info.raise_for_status()
    ip = next((n["IPAddress"] for n in info.json()["NetworkSettings"]["Networks"].values() if n.get("IPAddress")), None)
    if not ip:
        raise RuntimeError("Prometheus is not running")
    async with httpx.AsyncClient(timeout=10) as h:
        r = await h.get(f"http://{ip}:9090{path}", params=params)
    r.raise_for_status()
    return r.json()["data"]


def _plain(text: str | None) -> str:
    """A rule's own text still has its {{ $labels.x }} templates (Prometheus fills them in only per alert)."""
    text = re.sub(r"\s*\(\{\{[^}]*\}\}\)", "", text or "")
    return re.sub(r"\{\{\s*\$labels\.(\w+)\s*\}\}", lambda m: {"service": "a service", "instance": "a target"}.get(m.group(1), m.group(1)), text)


def _intervals(values: list, step: int) -> list:
    """[[t, "1"], ...] sampled every step seconds -> [(start, end)] runs."""
    runs, start, prev = [], None, None
    for t, _ in values:
        t = float(t)
        if start is None or t - prev > step * 1.5:
            if start is not None:
                runs.append((start, prev))
            start = t
        prev = t
    if start is not None:
        runs.append((start, prev))
    return runs


def _iso(t: float) -> str:
    return datetime.fromtimestamp(t, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


async def alerts(c: Collector) -> dict:
    return await _cached("alerts", _alerts, c)


async def _alerts(c: Collector) -> dict:
    rules = await _prom(c, "/api/v1/rules", {"type": "alert"})
    now, step = time.time(), 60
    hist = await _prom(c, "/api/v1/query_range", {"query": 'ALERTS{alertstate="firing"}', "start": now - HISTORY_DAYS * 86400,
                                                  "end": now, "step": step})
    out_rules = []
    for g in rules["groups"]:
        for r in g["rules"]:
            out_rules.append({"name": r["name"], "state": r["state"], "health": r["health"], "severity": r["labels"].get("severity"),
                              "summary": _plain(r["annotations"].get("summary")), "description": _plain(r["annotations"].get("description")),
                              "for_s": r.get("duration"), "last_error": r.get("lastError") or None,
                              "alerts": [{"state": a["state"], "since": a.get("activeAt"), "summary": a["annotations"].get("summary"),
                                          "target": a["labels"].get("service") or a["labels"].get("instance")} for a in r.get("alerts", [])]})
    history = []
    for s in hist["result"]:
        lab = s["metric"]
        for a, b in _intervals(s["values"], step):
            history.append({"name": lab.get("alertname"), "severity": lab.get("severity"), "target": lab.get("service") or lab.get("instance"),
                            "start": _iso(a), "end": _iso(b), "ongoing": now - b < step * 2, "lasted_s": int(b - a) + step})
    history.sort(key=lambda x: x["start"], reverse=True)
    return {"rules": out_rules, "history": history, "history_days": HISTORY_DAYS}


async def audit(c: Collector) -> dict:
    return await _cached("audit", _audit, c)


async def _audit(c: Collector) -> dict:
    out, errors = {"vault": None, "pushes": None}, {}
    try:
        lines, size = await _file(c, *VAULT_LOG)
        if lines is not None:   # the file before the last rotation (onprem/vault/rotate-audit.sh), so history survives it
            old, old_size = await _file(c, VAULT_LOG[0], VAULT_LOG[1] + ".1")
            lines, size = (old or []) + lines, size + old_size
        out["vault"] = None if lines is None else {**vault_entries(lines), "since": _first_time(lines), "size": size}
        if lines is None:
            errors["vault"] = "The Vault audit log is off. Turn it on once with onprem/vault/enable-audit.sh."
    except TooBig as e:
        errors["vault"] = f"The Vault audit log is {e.args[0] // 1048576} MB. Rotate it with onprem/vault/rotate-audit.sh."
    except Exception as e:  # noqa: BLE001 - shown on the page
        errors["vault"] = f"Cannot read the Vault audit log: {e}"
    try:
        lines, _ = await _file(c, *PUSH_LOG)
        out["pushes"] = push_entries(lines or [])
    except Exception as e:  # noqa: BLE001
        errors["pushes"] = f"Cannot read the refused-push log in GitLab: {e}"
    return {**out, "errors": errors}


def _first_time(lines: list):
    for line in lines[:5]:
        try:
            return json.loads(line).get("time", "")[:19] + "Z"
        except ValueError:
            continue
    return None


async def _cached(key: str, fn, c: Collector) -> dict:
    async with _lock:
        hit = _cache.get(key)
        if hit and time.monotonic() - hit[0] < CACHE_S:
            return hit[1]
        try:
            data = await fn(c)
        except Exception as e:  # noqa: BLE001 - the page shows it
            data = {"errors": {"read": str(e)[:300]}}
        data["checked_at"] = _iso(time.time())
        _cache[key] = (time.monotonic(), data)
        return data
