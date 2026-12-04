#!/usr/bin/env bash
# Follow-up: list all main pipelines with sha, and CI-lint the config file.
set -euo pipefail
CA="$HOME/lab-certs/lab-rootCA.pem"
PROJ=securepipe%2Fsecurepipe-demo
api() { printf 'header = "PRIVATE-TOKEN: %s"\n' "$(cat "$HOME/secrets/gitlab-pat")" | curl -sS -K - --cacert "$CA" "$@"; }
echo "=== all pipelines (ref=main) ==="
api "https://gitlab.lab.local/api/v4/projects/$PROJ/pipelines?ref=main&per_page=10&sort=desc" \
  | python3 -c 'import json,sys; [print(p["id"], p["sha"][:8], p["status"]) for p in json.load(sys.stdin)]'
echo "=== server main sha ==="
api "https://gitlab.lab.local/api/v4/projects/$PROJ/repository/branches/main" \
  | python3 -c 'import json,sys; b=json.load(sys.stdin); print(b["commit"]["short_id"], b["commit"]["title"])'
echo "=== CI lint of onprem/ci/.gitlab-ci.yml (content from local HEAD) ==="
python3 - <<'PYEOF'
import json, urllib.request, ssl, sys, os
ctx = ssl.create_default_context(cafile=os.path.expanduser("~/lab-certs/lab-rootCA.pem"))
pat = open(os.path.expanduser("~/secrets/gitlab-pat")).read().strip()
content = open(os.path.expanduser("~/securepipe-demo/onprem/ci/.gitlab-ci.yml")).read()
req = urllib.request.Request(
    "https://gitlab.lab.local/api/v4/projects/securepipe%2Fsecurepipe-demo/ci/lint",
    data=json.dumps({"content": content}).encode(),
    headers={"PRIVATE-TOKEN": pat, "Content-Type": "application/json"})
try:
    r = json.load(urllib.request.urlopen(req, context=ctx))
    print("valid:", r.get("valid"))
    for e in (r.get("errors") or [])[:8]:
        print("error:", e)
    warnings = r.get("warnings") or []
    for w in warnings[:5]:
        print("warning:", w)
except Exception as ex:
    print("lint request failed:", ex)
PYEOF
