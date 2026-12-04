#!/usr/bin/env bash
# Diagnose why pipeline 4 ignored onprem/ci/.gitlab-ci.yml.
set -euo pipefail
CA="$HOME/lab-certs/lab-rootCA.pem"
PROJ=securepipe%2Fsecurepipe-demo
api() { printf 'header = "PRIVATE-TOKEN: %s"\n' "$(cat "$HOME/secrets/gitlab-pat")" | curl -sS -K - --cacert "$CA" "$@"; }
cd "$HOME/securepipe-demo"
echo "local HEAD: $(git rev-parse HEAD)"
echo "local log:"; git --no-pager log --oneline -3
echo "ci file in local HEAD: $(git cat-file -e HEAD:onprem/ci/.gitlab-ci.yml 2>/dev/null && echo yes || echo NO)"
echo "=== project settings ==="
api "https://gitlab.lab.local/api/v4/projects/$PROJ" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("ci_config_path:", repr(d.get("ci_config_path"))); print("default_branch:", d.get("default_branch")); print("auto_devops:", d.get("auto_devops_enabled"))'
echo "=== pipeline 4 ==="
api "https://gitlab.lab.local/api/v4/projects/$PROJ/pipelines/4" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("sha:", d["sha"]); print("ref:", d["ref"]); print("status:", d["status"])'
echo "=== file on main? ==="
api -o /dev/null -w 'file-on-main HTTP %{http_code}\n' "https://gitlab.lab.local/api/v4/projects/$PROJ/repository/files/onprem%2Fci%2F.gitlab-ci.yml?ref=main"
