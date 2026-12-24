#!/usr/bin/env python3
"""Runs every panel query through Grafana and fails if one errors, is empty or returns an all-null column."""
import base64
import json
import sys
import time
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
PW = (Path.home() / "secrets/grafana-admin-password").read_text().strip()
AUTH = "Basic " + base64.b64encode(f"admin:{PW}".encode()).decode()
now, bad = int(time.time() * 1000), 0
for f in sorted((HERE / "grafana/dashboards").glob("*.json")):
    for p in json.loads(f.read_text())["panels"]:
        for t in p.get("targets", []):
            span = 3600000 if p.get("timeFrom") else 40 * 86400000
            body = {"from": str(now - span), "to": str(now), "queries": [{**t, "intervalMs": 30000, "maxDataPoints": 500}]}
            req = urllib.request.Request("http://localhost:3000/api/ds/query", json.dumps(body).encode(),
                                         {"Content-Type": "application/json", "Authorization": AUTH})
            try:
                res = json.load(urllib.request.urlopen(req, timeout=60))["results"][t["refId"]]
            except urllib.error.HTTPError as e:
                res = json.loads(e.read()).get("results", {}).get(t["refId"], {"error": str(e)})
            frames, problem = res.get("frames", []), res.get("error")
            sample = []
            for fr in frames:
                for fld, vals in zip(fr["schema"]["fields"], fr["data"]["values"]):
                    sample.append(f"{fld['name']}={vals[:1]}({len(vals)})")
                    if vals and all(v is None for v in vals):
                        problem = problem or f"column {fld['name']} is all null"
            if not problem and not any(v for fr in frames for v in fr["data"]["values"]):
                problem = "no rows"
            bad += bool(problem)
            print(f"{'FAIL' if problem else 'PASS'} {f.stem}: {p['title']} [{t['refId']}] {str(problem)[:260] if problem else ' '.join(sample)[:260]}")
sys.exit(bool(bad))
