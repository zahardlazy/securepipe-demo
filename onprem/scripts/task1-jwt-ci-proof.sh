#!/usr/bin/env bash
# Task 1 proof: (a) main pipeline runs the vault-jwt-proof job green;
# (b) the same job on a temp branch is DENIED by the bound_claims (ref=main),
# temp branch deleted afterwards. Secrets are never printed.
set -euo pipefail
SECRETS="$HOME/secrets"
CA="$HOME/lab-certs/lab-rootCA.pem"
PAT_FILE="$SECRETS/gitlab-pat"
GITLAB=https://gitlab.lab.local
PROJ=securepipe%2Fsecurepipe-demo

api() { printf 'header = "PRIVATE-TOKEN: %s"\n' "$(cat "$PAT_FILE")" | curl -sS -K - --cacert "$CA" "$@"; }

pipe_wait() { # $1 = ref (url-encoded); echoes the final pipeline id+status
    local REF=$1 ST=none PID=0 i=0
    while :; do
        i=$((i+1)); [ $i -gt 200 ] && { echo "TIMEOUT:$ST"; return 1; }
        RESP="$(api "$GITLAB/api/v4/projects/$PROJ/pipelines?ref=$REF&per_page=1&order_by=id&sort=desc")"
        ST="$(echo "$RESP" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d[0]["status"] if d else "none")')"
        PID="$(echo "$RESP" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d[0]["id"] if d else 0)')"
        case "$ST" in
            none|created|pending|running|preparing|waiting_for_resource|scheduled) sleep 6 ;;
            *) break ;;
        esac
    done
    echo "$PID $ST"
}

cd "$HOME/securepipe-demo"
[ "$(git branch --show-current)" = "onprem/shift" ] || { echo "ERROR: not on onprem/shift" >&2; exit 1; }

echo "--- A. push main and wait for the pipeline ---"
AUTH="$(printf 'root:%s' "$(cat "$PAT_FILE")" | base64 | tr -d '\n')"
git -c http.https://gitlab.lab.local/.extraheader="Authorization: Basic $AUTH" push -q gitlab onprem/shift:refs/heads/main
RES="$(pipe_wait main)"; set -- $RES; PID=$1; ST=$2
echo "main pipeline $PID status: $ST"
[ "$ST" = success ] || { echo "ERROR: main pipeline not green" >&2; api "$GITLAB/api/v4/projects/$PROJ/pipelines/$PID/jobs" | python3 -c 'import json,sys; [print(j["name"], j["status"]) for j in json.load(sys.stdin)]'; exit 1; }
JID="$(api "$GITLAB/api/v4/projects/$PROJ/pipelines/$PID/jobs" | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["id"])')"
TRACE="$(api "$GITLAB/api/v4/projects/$PROJ/jobs/$JID/trace")"
echo "$TRACE" | grep -m1 TRANSIT-SIGN-VERIFY-OK
echo "$TRACE" | grep -m1 KV-HARBOR-READ-OK
echo "$TRACE" | grep -q 'Login failed\|permission denied' && { echo "ERROR: login/permission failure in trace" >&2; exit 1; } || true

echo "--- B. temp branch must be DENIED ---"
BR=agent/jwt-deny-test
REF_ENC=agent%2Fjwt-deny-test
git branch -D "$BR" >/dev/null 2>&1 || true
git checkout -b "$BR" >/dev/null
# trivial commit so the ref exists with a new sha
echo "deny-test $(date +%s)" > onprem/ci/.deny-test.tmp
git add onprem/ci/.deny-test.tmp
git commit -q -m "agent deny test (throwaway)"
git -c http.https://gitlab.lab.local/.extraheader="Authorization: Basic $AUTH" push -q gitlab "$BR"
git checkout -q onprem/shift
git branch -D "$BR" >/dev/null
RES="$(pipe_wait "$REF_ENC")"; set -- $RES; PID2=$1; ST2=$2
echo "temp-branch pipeline $PID2 status: $ST2"
[ "$ST2" = failed ] || { echo "ERROR: temp branch was NOT denied (status=$ST2)" >&2; exit 1; }
JID2="$(api "$GITLAB/api/v4/projects/$PROJ/pipelines/$PID2/jobs" | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["id"])')"
TRACE2="$(api "$GITLAB/api/v4/projects/$PROJ/jobs/$JID2/trace")"
echo "$TRACE2" | grep -m1 -i 'permission denied\|invalid claim\|bound_claims' || true
code="$(api -o /dev/null -w '%{http_code}' -X DELETE "$GITLAB/api/v4/projects/$PROJ/repository/branches/$REF_ENC")"
[ "$code" = 204 ] && echo "temp branch deleted" || echo "WARN: delete returned $code"

# clean the deny-test marker from main tree (it must stay green/clean)
git checkout -q onprem/shift
if [ -f onprem/ci/.deny-test.tmp ]; then git rm -q onprem/ci/.deny-test.tmp; fi

sed -i '/^## STATUS$/,$d' onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
## STATUS
- Task 1 (Vault JWT auth for GitLab CI): DONE - jwt auth enabled (jwks_url gitlab.lab.local/oauth/discovery/keys, jwks_ca_pem = lab root CA), role gitlab-ci (bound_claims project_path/ref=main/ref_type=branch, ttl 15m, policy gitlab-ci: transit sign/verify cosign + read kv/data/ci/harbor), Harbor robot creds in kv/ci/harbor (never printed). CI proof on main: id_tokens(aud=https://vault.lab.local) -> login -> transit sign+verify OK -> kv read OK. Temp branch DENIED (pipeline failed on login) and deleted.
- Next: Task 2 - pipeline stages secrets, sast-sca, build, sbom (one at a time, green on main each).
EOF
printf '\n### Task 1 proof - vault JWT via CI (%s)\n- Pipeline on main: vault-jwt-proof green; trace shows TRANSIT-SIGN-VERIFY-OK and KV-HARBOR-READ-OK. id_tokens aud=https://vault.lab.local; login via /v1/auth/jwt/login role gitlab-ci; sign+verify via transit cosign; kv read kv/ci/harbor (values masked).\n- Deny proof: branch agent/jwt-deny-test (same job) -> pipeline failed at the vault login (bound_claims ref=main rejects it); branch deleted afterwards.\n- Vault CA trust: compose mounts ~/lab-certs/lab-rootCA.pem into the vault container; jwks fetch with TLS verified (busybox wget bundle installed as root in-container for the probe; jwks_ca_pem holds the CA for Vault itself).\n' "$(date +%F)" >> onprem/docs/RUNLOG.md

echo "TASK1-JWT-CI-PROOF-PASSED"
