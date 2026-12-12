#!/usr/bin/env python3
"""Playbook for an image that admission control blocked.

  incident.py respond <issue>   delete the image, change both CI registry secrets, close the GitLab issue

Works from the incident itself: the image to delete is read from the issue, and only an
open issue labelled admission-deny is accepted. Images of the application repository
(securepipe/app) are never deleted. Secrets are read from ~/secrets and never printed.
"""
import json
import re
import ssl
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from base64 import b64encode
from datetime import datetime
from pathlib import Path

HOME = Path.home()
CTX = ssl.create_default_context(cafile=str(HOME / "lab-certs/lab-rootCA.pem"))
GITLAB = "https://gitlab.lab.local/api/v4/projects/1/issues"
HARBOR = "https://harbor.lab.local/api/v2.0/projects/securepipe/repositories"
ROTATE = Path(__file__).resolve().parent.parent / "scripts/rotate-credentials.py"
IMAGE = re.compile(r"harbor\.lab\.local/securepipe/([a-z0-9][a-z0-9._-]*):([\w][\w.-]{0,127}?)(?=[:\s]|$)")


def call(url, headers, method="GET", data=None):
    req = urllib.request.Request(url, method=method, headers=headers, data=urllib.parse.urlencode(data).encode() if data else None)
    with urllib.request.urlopen(req, context=CTX, timeout=30) as resp:
        body = resp.read()
    return json.loads(body) if body else None


def respond(iid):
    gl = {"PRIVATE-TOKEN": (HOME / "secrets/gitlab-pat").read_text().strip()}
    issue = call(f"{GITLAB}/{iid}", gl)
    if "admission-deny" not in issue["labels"] or issue["state"] != "opened":
        sys.exit(f"Incident #{iid} is not an open admission incident")
    found = IMAGE.search(issue["description"] or "")
    if not found or found.group(1) == "app":
        sys.exit(f"Incident #{iid} names no removable image")
    repo, tag = found.groups()

    hb = {"Authorization": "Basic " + b64encode(b"admin:" + (HOME / "secrets/harbor-admin-password").read_bytes().strip()).decode()}
    try:
        call(f"{HARBOR}/{repo}/artifacts/{tag}", hb, "DELETE")
        print(f"[1/3] Image deleted             {repo}:{tag}", flush=True)
    except urllib.error.HTTPError as exc:
        if exc.code != 404:
            raise
        print(f"[1/3] Image was already gone    {repo}:{tag}", flush=True)

    # each run renews the robot that is not in use, so two runs renew both
    for _ in range(2):
        subprocess.run([sys.executable, str(ROTATE)], check=True, capture_output=True, text=True, timeout=120)
    print("[2/3] Registry secrets changed  ci-blue, ci-green", flush=True)

    call(f"{GITLAB}/{iid}/notes", gl, "POST", {"body": f"Image {repo}:{tag} deleted from Harbor. Both registry secrets changed, the stolen one no longer works."})
    closed = call(f"{GITLAB}/{iid}", gl, "PUT", {"state_event": "close"})
    print(f"[3/3] Incident closed           #{iid}", flush=True)
    at = re.search(r"^- time: (\S+)", issue["description"], re.M)
    if at:
        took = datetime.fromisoformat(closed["closed_at"].replace("Z", "+00:00")) - datetime.fromisoformat(at.group(1).replace("Z", "+00:00"))
        print(f"\nResolved {round(took.total_seconds())} seconds after the attack was blocked.")


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] != "respond" or not sys.argv[2].isdigit():
        sys.exit(__doc__)
    respond(int(sys.argv[2]))
