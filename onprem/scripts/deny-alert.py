#!/usr/bin/env python3
"""Raise a GitLab issue for every workload Kyverno blocked at admission.

Reads the cluster's PolicyViolation events whose action is "Resource Blocked"
and opens one issue (label admission-deny) per policy and blocked resource in
the lab project. While that issue is open, repeats add nothing; after it is closed, only a
denial newer than the issue opens another one. Run by
securepipe-deny-alert.timer.
"""
import json, ssl, subprocess, sys, urllib.parse, urllib.request
from datetime import datetime
from pathlib import Path

HOME = Path.home()
BASE = "https://gitlab.lab.local/api/v4/projects/securepipe%2Fsecurepipe-demo"
KUBECTL = str(HOME / ".local/bin/kubectl")
LABEL = "admission-deny"
MAX_NEW = 10  # per run, so a broken controller cannot flood the tracker


def blocked(events):
    """{issue title: event} for the newest blocked-admission event of each resource."""
    found = {}
    for e in sorted(events, key=lambda e: e.get("eventTime") or e.get("lastTimestamp") or ""):
        if e.get("reason") != "PolicyViolation" or e.get("action") != "Resource Blocked":
            continue
        res = e.get("related") or {}
        title = "[ADMISSION DENY] {}: {} {}/{}".format(
            e["involvedObject"]["name"], res.get("kind", "?"), res.get("namespace", "-"), res.get("name", "?"))
        found[title[:250]] = e
    return found


def unreported(found, issues):
    """Titles with no open issue and no issue created after the denial."""
    def stamp(value):
        return datetime.fromisoformat(value.replace("Z", "+00:00"))

    covered = set()
    for i in issues:
        e = found.get(i["title"])
        if e and (i["state"] == "opened" or stamp(i["created_at"]) >= stamp(e["eventTime"])):
            covered.add(i["title"])
    return [t for t in found if t not in covered]


def main():
    ctx = ssl.create_default_context(cafile=str(HOME / "lab-certs/lab-rootCA.pem"))
    token = (HOME / "secrets/gitlab-pat").read_text().strip()

    def call(path, data=None):
        body = urllib.parse.urlencode(data).encode() if data else None
        req = urllib.request.Request(BASE + path, data=body, headers={"PRIVATE-TOKEN": token})
        with urllib.request.urlopen(req, context=ctx, timeout=30) as resp:
            return json.loads(resp.read())

    try:
        out = subprocess.run([KUBECTL, "get", "events", "-A", "-o", "json"],
                             check=True, capture_output=True, text=True, timeout=60).stdout
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
        return print(f"deny-alert: cluster not reachable, nothing to do ({type(exc).__name__})")
    found = blocked(json.loads(out)["items"])
    if not found:
        return print("deny-alert: no blocked admissions")
    issues, page = [], 1
    while True:
        batch = call(f"/issues?labels={LABEL}&state=all&per_page=100&page={page}")
        issues += batch
        if len(batch) < 100:
            break
        page += 1
    new = unreported(found, issues)
    for title in new[:MAX_NEW]:
        e = found[title]
        text = e.get("message", "").replace("```", "'''")[:3000]
        desc = (f"Kyverno blocked this workload at admission.\n\n- time: {e.get('eventTime')}\n"
                f"- policy: {e['involvedObject']['name']}\n\n```\n{text}\n```")
        issue = call("/issues", {"title": title, "description": desc, "labels": LABEL})
        print(f"deny-alert: opened issue #{issue['iid']} {title}")
    print(f"deny-alert: {len(found)} blocked, {len(new)} not yet reported")


if __name__ == "__main__":
    sys.exit(main())
