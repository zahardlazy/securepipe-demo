#!/usr/bin/env python3
"""Run a pipeline on the lab GitLab and report its jobs.

  run-pipeline.py start [ref]      create a pipeline on a fresh clone, print its id
  run-pipeline.py show <id>        print status of the pipeline and its jobs
  run-pipeline.py log <job-id>     tail of one job trace
"""
import json, ssl, sys, urllib.request
from pathlib import Path

HOME = Path.home()
BASE = "https://gitlab.lab.local/api/v4/projects/securepipe%2Fsecurepipe-demo"
CTX = ssl.create_default_context(cafile=str(HOME / "lab-certs/lab-rootCA.pem"))
TOKEN = (HOME / "secrets/gitlab-pat").read_text().strip()


def call(path, method="GET", raw=False):
    req = urllib.request.Request(BASE + path, method=method, headers={"PRIVATE-TOKEN": TOKEN})
    with urllib.request.urlopen(req, context=CTX, timeout=30) as resp:
        body = resp.read()
    return body.decode(errors="replace") if raw else json.loads(body)


cmd, arg = sys.argv[1], (sys.argv[2] if len(sys.argv) > 2 else "main")
if cmd == "start":
    # a fresh clone: a reused build directory carries other branches into history scans
    print(call(f"/pipeline?ref={arg}&variables[][key]=GIT_STRATEGY&variables[][value]=clone", "POST")["id"])
elif cmd == "show":
    print("pipeline", arg, call(f"/pipelines/{arg}")["status"])
    for job in sorted(call(f"/pipelines/{arg}/jobs?per_page=100"), key=lambda j: j["id"]):
        print(f"  {job['id']:>6} {job['name']:<22} {job['status']}")
else:
    print(call(f"/jobs/{arg}/trace", raw=True)[-3000:])
