#!/usr/bin/env bash
# onprem/demo/demo-mr-flow.sh - Batch 8 Task 1: the dev1 part of the MR flow.
# Proves:
#   A. dev1 (Developer) cannot push directly to main (protected: Maintainers)
#   B. dev1 can push a feature branch
#   C. the MR pipeline runs commit-signature, gitleaks, semgrep, trivy-fs, sonarqube, quality-gate ONLY
#      (no build, no Harbor push, no sign, no Vault login) and goes green
# Cleanup: closes the MR, deletes the branch remotely and locally.
# Secrets: ~/secrets/gitlab-dev1-pat (600, never printed).
set -euo pipefail

SECRETS="$HOME/secrets"
CA="$HOME/lab-certs/lab-rootCA.pem"
DEV1_PAT="$SECRETS/gitlab-dev1-pat"
ROOT_PAT="$SECRETS/gitlab-pat"
GITLAB=https://gitlab.lab.local
PROJ=1
BRANCH=feature/mr-flow-demo
BRANCH_ESC=feature%2Fmr-flow-demo
WT=/tmp/mr-flow-worktree

fail=0
ok()  { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }

[ -r "$DEV1_PAT" ] || { echo "ERROR: $DEV1_PAT missing" >&2; exit 2; }
[ -r "$ROOT_PAT" ] || { echo "ERROR: $ROOT_PAT missing" >&2; exit 2; }

cd "$HOME/securepipe-demo"
[ "$(git branch --show-current)" = "onprem/shift" ] || { echo "ERROR: not on onprem/shift" >&2; exit 2; }

api() { printf 'header = "PRIVATE-TOKEN: %s"\n' "$(cat "$DEV1_PAT")" | curl -sS -K - --cacert "$CA" "$@"; }

push_as() { # <dir> <user> <patfile> <localref> <remoteref> ; returns git push exit code
    local dir="$1" u="$2" pf="$3" lref="$4" rref="$5" auth
    auth="$(printf '%s:%s' "$u" "$(cat "$pf")" | base64 | tr -d '\n')"
    git -C "$dir" -c "http.https://gitlab.lab.local/.extraheader=Authorization: Basic $auth" push -q gitlab "$lref:$rref"
}

MR_IID=""
PIPE_ID=""
cleanup() {
    echo "--- cleanup ---"
    if [ -n "$MR_IID" ]; then
        api -X PUT "$GITLAB/api/v4/projects/$PROJ/merge_requests/$MR_IID" \
            -H 'Content-Type: application/json' -d '{"state_event":"close"}' >/dev/null && echo "MR !$MR_IID closed" || echo "WARN: could not close MR !$MR_IID"
        sleep 2
    fi
    api -X DELETE "$GITLAB/api/v4/projects/$PROJ/repository/branches/$BRANCH_ESC" -o /dev/null -w 'branch delete HTTP %{http_code}\n' || true
    git worktree remove --force "$WT" >/dev/null 2>&1 || true
    git branch -D "$BRANCH" >/dev/null 2>&1 || true
    rm -f /tmp/mr-flow-push.err
}
trap cleanup EXIT

# fresh worktree on a branch from gitlab main
git worktree remove --force "$WT" >/dev/null 2>&1 || true
git branch -D "$BRANCH" >/dev/null 2>&1 || true
ROOTAUTH="$(printf 'root:%s' "$(cat "$ROOT_PAT")" | base64 | tr -d '\n')"
git -c "http.https://gitlab.lab.local/.extraheader=Authorization: Basic $ROOTAUTH" fetch -q gitlab main
git worktree add -b "$BRANCH" "$WT" FETCH_HEAD >/dev/null
echo "demo marker $(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$WT/onprem/demo/.mr-flow-marker"
git -C "$WT" add onprem/demo/.mr-flow-marker
git -C "$WT" -c user.name=dev1 -c user.email=dev1@lab.local -c gpg.format=ssh \
    -c user.signingkey="$SECRETS/dev1-signing" commit -q -S -m "demo: feature branch for MR flow"

# --- A. direct push to main by dev1 must be rejected ---
if push_as "$WT" dev1 "$DEV1_PAT" HEAD refs/heads/main 2>/tmp/mr-flow-push.err; then
    bad "A: dev1 push to main was ACCEPTED (must be rejected)"
else
    if grep -qiE 'protected|denied|not allowed' /tmp/mr-flow-push.err; then
        ok "A: dev1 direct push to main rejected (protected branch, Maintainers only)"
    else
        bad "A: push to main failed for an unexpected reason: $(head -3 /tmp/mr-flow-push.err)"
    fi
fi

# --- B. feature branch push ---
if push_as "$WT" dev1 "$DEV1_PAT" HEAD "refs/heads/$BRANCH"; then
    ok "B: dev1 pushed branch $BRANCH"
else
    bad "B: branch push failed"
fi

# --- C. MR creation (dev1 PAT) ---
MR_JSON=$(api -X POST "$GITLAB/api/v4/projects/$PROJ/merge_requests" \
    -H 'Content-Type: application/json' \
    -d "{ \"source_branch\": \"$BRANCH\", \"target_branch\": \"main\", \"title\": \"demo: MR flow (dev1)\" }")
MR_IID=$(printf '%s' "$MR_JSON" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("iid",""))')
if [ -n "$MR_IID" ]; then ok "C: MR !$MR_IID created by dev1"; else bad "C: MR creation failed: $MR_JSON"; fi

# --- D. wait for the MR pipeline (scans + gate only), timeout 20 min ---
STATUS=""
for i in $(seq 1 80); do
    sleep 15
    PIPE_ID=$(api "$GITLAB/api/v4/projects/$PROJ/merge_requests/$MR_IID" \
        | python3 -c 'import json,sys; d=json.load(sys.stdin); p=d.get("head_pipeline") or {}; print(p.get("id",""))' 2>/dev/null || echo "")
    if [ -n "$PIPE_ID" ]; then
        STATUS=$(api "$GITLAB/api/v4/projects/$PROJ/pipelines/$PIPE_ID" \
            | python3 -c 'import json,sys; print(json.load(sys.stdin)["status"])' 2>/dev/null || echo "")
        case "$STATUS" in success|failed|canceled|skipped) break ;; esac
    fi
done
if [ "$STATUS" = success ]; then
    ok "D: MR pipeline #$PIPE_ID finished green"
    JOBS=$(api "$GITLAB/api/v4/projects/$PROJ/pipelines/$PIPE_ID/jobs" \
        | python3 -c 'import json,sys; js=json.load(sys.stdin); print(",".join(sorted(j["name"] for j in js)))')
    echo "MR pipeline jobs: $JOBS"
    if [ "$JOBS" = "commit-signature,gitleaks,quality-gate,semgrep,sonarqube,trivy-fs" ]; then
        ok "E: MR pipeline ran scans + gate only (no build/Harbor/sign/Vault)"
    else
        bad "E: unexpected job set in MR pipeline: $JOBS"
    fi
else
    bad "D: MR pipeline status=$STATUS (pipeline id=${PIPE_ID:-none})"
fi

echo "=== MR !${MR_IID:-none}, MR pipeline #${PIPE_ID:-none} ==="
if [ "$fail" = 0 ]; then echo "=== RESULT: PASS ==="; else echo "=== RESULT: FAIL ==="; exit 1; fi
