"""Read-only view of the AWS extension: what the ECS admission hook decided and how each ECS deployment ended.

Uses the AWS CLI with profile securepipe-console, made by onprem/aws/console-reader/make-key.sh. That user can
only read the hook's log group and describe the lab service: it cannot deploy, start, stop or delete anything.
AWS is called only when the AWS page asks, never in the background; answers are cached for 60 s.
"""
import asyncio
import json
import os
import re
import time
from datetime import datetime, timezone
from pathlib import Path

REGION = "ap-southeast-2"
PREFIX = "securepipe-lab"
LOG_GROUP = f"/aws/lambda/{PREFIX}-admission"
CLUSTER, SERVICE = f"{PREFIX}-cluster", f"{PREFIX}-service"
PROFILE = os.environ.get("CONSOLE_AWS_PROFILE", "securepipe-console")
CACHE_S = 60
TIMEOUT_S = 25
KEPT_DAYS = 30  # retention of the hook's log group (onprem/aws/admission/main.tf)

DECISION = re.compile(r"\b(ALLOW|DENY) (.+?)(?:@(sha256:[0-9a-f]{64}))?: (.*)$")
ACCOUNT = re.compile(r"\b\d{12}\b")
CLOUDWATCH = (f"https://{REGION}.console.aws.amazon.com/cloudwatch/home?region={REGION}"
              f"#logsV2:log-groups/log-group/{LOG_GROUP.replace('/', '$252F')}")


class AwsError(Exception):
    pass


def _iso(ms_or_text):
    if ms_or_text is None:
        return None
    if isinstance(ms_or_text, (int, float)):
        return datetime.fromtimestamp(ms_or_text / 1000, timezone.utc).isoformat().replace("+00:00", "Z")
    return datetime.fromisoformat(str(ms_or_text)).astimezone(timezone.utc).isoformat().replace("+00:00", "Z")


def parse_decision(timestamp_ms, message):
    """One hook log line -> {time, decision, image, digest, reason}, or None when the line is not a decision."""
    m = DECISION.search(message.replace("\t", " ").strip())
    if not m:
        return None
    image = m[2].strip()
    repo = image.rsplit("/", 1)[-1] if "/" in image else image
    return {"time": _iso(timestamp_ms), "decision": m[1], "image": ACCOUNT.sub("…", repo), "digest": m[3],
            "reason": ACCOUNT.sub("…", m[4].strip())[:240]}


def _short_error(err):
    text = err.decode(errors="replace").strip() if isinstance(err, bytes) else str(err)
    if "could not be found" in text and "profile" in text:
        return f"No AWS profile {PROFILE} on this machine. Create it once with onprem/aws/console-reader/make-key.sh."
    if any(w in text for w in ("InvalidClientTokenId", "ExpiredToken", "UnrecognizedClientException", "SignatureDoesNotMatch")):
        return f"AWS refused the key of profile {PROFILE}. Renew it with onprem/aws/console-reader/make-key.sh."
    if "Could not connect" in text or "EndpointConnectionError" in text:
        return "AWS could not be reached from this machine (no internet?)."
    return ACCOUNT.sub("…", text.splitlines()[-1] if text else "unknown error")[:240]


async def _aws(*args):
    env = dict(os.environ, AWS_PROFILE=PROFILE, AWS_REGION=REGION, AWS_PAGER="",
               PATH=f"{Path.home() / '.local/bin'}:{os.environ.get('PATH', '/usr/bin:/bin')}")
    env.pop("AWS_ACCESS_KEY_ID", None), env.pop("AWS_SECRET_ACCESS_KEY", None), env.pop("AWS_SESSION_TOKEN", None)
    try:
        p = await asyncio.create_subprocess_exec("aws", *args, "--region", REGION, "--output", "json", env=env,
                                                 stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
    except FileNotFoundError as e:
        raise AwsError("The AWS CLI is not installed for this user.") from e
    try:
        out, err = await asyncio.wait_for(p.communicate(), TIMEOUT_S)
    except asyncio.TimeoutError as e:
        p.kill()
        raise AwsError(f"AWS did not answer within {TIMEOUT_S} s.") from e
    if p.returncode:
        raise AwsError(_short_error(err))
    return json.loads(out or b"null")


async def _decisions(since_ms):
    d = await _aws("logs", "filter-log-events", "--log-group-name", LOG_GROUP, "--start-time", str(since_ms),
                   "--filter-pattern", "?ALLOW ?DENY", "--max-items", "2000")
    rows = [parse_decision(e["timestamp"], e["message"]) for e in (d or {}).get("events", [])]
    return sorted((r for r in rows if r), key=lambda r: r["time"], reverse=True)


async def _deployments(since_s):
    d = await _aws("ecs", "list-service-deployments", "--cluster", CLUSTER, "--service", SERVICE,
                   "--created-at", f"after={since_s}", "--max-results", "100")
    rows = []
    for x in (d or {}).get("serviceDeployments", []):
        rows.append({"time": _iso(x.get("createdAt")), "finished": _iso(x.get("finishedAt")), "status": x.get("status"),
                     "reason": ACCOUNT.sub("…", x.get("statusReason") or "")[:240] or None})
    return sorted(rows, key=lambda r: r["time"] or "", reverse=True)


async def _service():
    d = await _aws("ecs", "describe-services", "--cluster", CLUSTER, "--services", SERVICE)
    s = ((d or {}).get("services") or [None])[0]
    if not s:
        return {"state": "missing"}
    desired, running = s.get("desiredCount", 0), s.get("runningCount", 0)
    state = "asleep" if desired == 0 and running == 0 else "running" if running >= desired else "starting"
    return {"state": state, "desired": desired, "running": running, "status": s.get("status")}


def _link(deployments, decisions):
    # the hook decides a second or two after ECS creates the deployment: pair each one with the nearest decision after it
    at = lambda iso: datetime.fromisoformat(iso.replace("Z", "+00:00"))
    for dep in deployments:
        if not dep.get("time"):
            continue
        gaps = [((at(d["time"]) - at(dep["time"])).total_seconds(), d) for d in decisions]
        near = min(((g, d) for g, d in gaps if 0 <= g <= 120), key=lambda x: x[0], default=None)
        if near:
            dep["decision"], dep["digest"] = near[1]["decision"], near[1]["digest"]


async def _collect(days):
    now = time.time()
    since = int(now - days * 86400)
    parts = await asyncio.gather(_decisions(since * 1000), _deployments(since), _service(), return_exceptions=True)
    errors = {name: str(r) for name, r in zip(("decisions", "deployments", "service"), parts) if isinstance(r, Exception)}
    for r in parts:
        if isinstance(r, Exception) and not isinstance(r, AwsError):
            raise r
    decisions, deployments, service = (None if isinstance(r, Exception) else r for r in parts)
    if deployments and decisions:
        _link(deployments, decisions)
    return {"checked_at": _iso(now * 1000), "days": days, "kept_days": KEPT_DAYS, "region": REGION, "profile": PROFILE,
            "log_group": LOG_GROUP, "service_name": SERVICE, "cloudwatch_url": CLOUDWATCH,
            "service": service, "decisions": decisions, "deployments": deployments, "errors": errors}


_cache = {}
_lock = asyncio.Lock()


async def view(days):
    async with _lock:
        hit = _cache.get(days)
        if hit and time.monotonic() - hit[0] < CACHE_S:
            return hit[1]
        data = await _collect(days)
        _cache[days] = (time.monotonic(), data)
        return data
