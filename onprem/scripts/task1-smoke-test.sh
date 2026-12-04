#!/usr/bin/env bash
# Task 1 proof (v5): hello-world pipeline on a THROWAWAY branch.
# The branch is NOT the project default (default is the stuck agent/smoke-test),
# so it CAN be deleted via the API. We delete any stale copy before pushing
# (fresh fast-forward push) and delete it again after the pipeline succeeds.
set -euo pipefail
SECRETS="$HOME/secrets"
CA="$HOME/lab-certs/lab-rootCA.pem"
PAT_FILE="$SECRETS/gitlab-pat"
GITLAB=https://gitlab.lab.local
PROJ=securepipe%2Fsecurepipe-demo
BR=agent/smoke-test-v2
REF_ENC=agent%2Fsmoke-test-v2

[ -r "$PAT_FILE" ] || { echo "ERROR: $PAT_FILE missing (run gitlab-project-setup.sh)" >&2; exit 1; }
api() { printf 'header = "PRIVATE-TOKEN: %s"\n' "$(cat "$PAT_FILE")" | curl -sS -K - --cacert "$CA" "$@"; }

cd "$HOME/securepipe-demo"

echo "--- 0. cleanup local throwaway branch; delete stale remote copy ---"
if [ "$(git branch --show-current)" = "$BR" ]; then git checkout -q onprem/shift; fi
git branch -D "$BR" >/dev/null 2>&1 || true
code="$(api -o /dev/null -w '%{http_code}' -X DELETE "$GITLAB/api/v4/projects/$PROJ/repository/branches/$REF_ENC")"
case "$code" in 204) echo "stale remote branch deleted" ;; 404) echo "no stale remote branch" ;; *) echo "WARN: branch delete returned $code (continuing)" ;; esac

echo "--- 1. remote + URL-scoped CA trust ---"
git remote remove gitlab >/dev/null 2>&1 || true
git remote add gitlab "$GITLAB/securepipe/securepipe-demo.git"
git config http.https://gitlab.lab.local/.sslCAInfo "$CA"
git remote get-url gitlab

echo "--- 2. throwaway branch with a hello-world CI config ---"
git checkout -q onprem/shift
git checkout -b "$BR" >/dev/null
mkdir -p onprem/ci
cat > onprem/ci/.gitlab-ci.yml <<'EOF'
hello-world:
  script:
    - apk add --no-cache curl >/dev/null
    - echo "hello from the lab runner"
    - curl -sS -f --cacert /usr/local/share/ca-certificates/lab-rootCA.crt -o /dev/null -w 'HARBOR_HEALTH=%{http_code}\n' https://harbor.lab.local/api/v2.0/health
    - curl -sS -f --cacert /usr/local/share/ca-certificates/lab-rootCA.crt https://harbor.lab.local/api/v2.0/health
EOF
git add onprem/ci/.gitlab-ci.yml
git commit -q -m "agent smoke test: hello-world job (throwaway branch)"

echo "--- 3. push branch with one-off PAT header (PAT not stored anywhere) ---"
AUTH="$(printf 'root:%s' "$(cat "$PAT_FILE")" | base64 | tr -d '\n')"
git -c http.https://gitlab.lab.local/.extraheader="Authorization: Basic $AUTH" push -q gitlab "$BR"
echo "pushed $BR"
git checkout -q onprem/shift
git branch -D "$BR" >/dev/null

echo "--- 4. wait for the pipeline ---"
ST=none
PIPE_ID=0
i=0
while :; do
    i=$((i+1)); [ $i -gt 150 ] && { echo "TIMEOUT waiting for pipeline (last=$ST)" >&2; exit 1; }
    RESP="$(api "$GITLAB/api/v4/projects/$PROJ/pipelines?ref=$REF_ENC&per_page=1&order_by=id&sort=desc")"
    ST="$(echo "$RESP" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d[0]["status"] if d else "none")')"
    PIPE_ID="$(echo "$RESP" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d[0]["id"] if d else 0)')"
    case "$ST" in
        none|created|pending|running|preparing|waiting_for_resource|scheduled) sleep 6 ;;
        *) break ;;
    esac
done
echo "pipeline $PIPE_ID final status: $ST"
[ "$ST" = success ] || { echo "ERROR: pipeline status = $ST" >&2; exit 1; }

echo "--- 5. job trace evidence ---"
JOB_ID="$(api "$GITLAB/api/v4/projects/$PROJ/pipelines/$PIPE_ID/jobs" | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["id"])')"
TRACE="$(api "$GITLAB/api/v4/projects/$PROJ/jobs/$JOB_ID/trace")"
echo "$TRACE" | grep -m1 'hello from the lab runner'
echo "$TRACE" | grep -m1 'HARBOR_HEALTH='
echo "$TRACE" | grep -m1 'healthy'
echo "$TRACE" | grep -q 'HARBOR_HEALTH=200' || { echo "ERROR: harbor health != 200 in trace" >&2; exit 1; }

echo "--- 6. cleanup: delete throwaway remote branch ---"
code="$(api -o /dev/null -w '%{http_code}' -X DELETE "$GITLAB/api/v4/projects/$PROJ/repository/branches/$REF_ENC")"
[ "$code" = 204 ] && echo "remote branch deleted" || echo "WARN: branch delete returned $code"

echo "TASK1-SMOKE-TEST-PASSED"
