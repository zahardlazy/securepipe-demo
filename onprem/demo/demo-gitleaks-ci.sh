#!/usr/bin/env bash
# onprem/demo/demo-gitleaks-ci.sh - negative test: a secret that bypassed the
# pre-commit hook MUST be caught by CI (gitleaks job fails, later stages skipped).
#
# Flow:
#   1. temp branch demo/gitleaks-negtest from gitlab/main (worktree)
#   2. commit a FRESHLY GENERATED fake AWS key (AKIA + 16 chars [A-Z2-7])
#      with git commit --no-verify (pre-commit hook bypassed on purpose);
#      the key is never printed and never lands on main
#   3. push the branch to the local gitlab (dev1)
#   4. open an MR so a pipeline runs (workflow: MR events + main only)
#   5. wait for the MR pipeline, assert: pipeline failed, gitleaks job FAILED,
#      semgrep + trivy-fs + quality-gate SKIPPED
#   6. print PASS/FAIL, then cleanup: MR closed, branch deleted remote + local
# Secrets: ~/secrets/gitlab-dev1-pat, ~/secrets/gitlab-pat (600, never printed).
set -euo pipefail

SECRETS="$HOME/secrets"
CA="$HOME/lab-certs/lab-rootCA.pem"
DEV1_PAT="$SECRETS/gitlab-dev1-pat"
ROOT_PAT="$SECRETS/gitlab-pat"
GITLAB=https://gitlab.lab.local
PROJ=1
BRANCH=demo/gitleaks-negtest
BRANCH_ESC=demo%2Fgitleaks-negtest
WT=/tmp/gitleaks-demo-worktree

fail=0
ok()  { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }

[ -r "$DEV1_PAT" ] || { echo "ERROR: $DEV1_PAT missing" >&2; exit 2; }
[ -r "$ROOT_PAT" ] || { echo "ERROR: $ROOT_PAT missing" >&2; exit 2; }

cd "$HOME/securepipe-demo"
[ "$(git branch --show-current)" = "onprem/shift" ] || { echo "ERROR: not on onprem/shift" >&2; exit 2; }

api() { printf 'header = "PRIVATE-TOKEN: %s"\n' "$(cat "$DEV1_PAT")" | curl -sS -K - --cacert "$CA" "$@"; }

MR_IID=""
PIPE_ID=""
cleanup() {
    echo "--- cleanup ---"
    if [ -n "$MR_IID" ]; then
        api -X PUT "$GITLAB/api/v4/projects/$PROJ/merge_requests/$MR_IID" \
            -H 'Content-Type: application/json' -d '{"state_event":"close"}' >/dev/null \
            && echo "MR !$MR_IID closed" || echo "WARN: could not close MR !$MR_IID"
        sleep 2
    fi
    api -X DELETE "$GITLAB/api/v4/projects/$PROJ/repository/branches/$BRANCH_ESC" \
        -o /dev/null -w 'remote branch delete: HTTP %{http_code}\n' || true
    git worktree remove --force "$WT" >/dev/null 2>&1 || true
    git branch -D "$BRANCH" >/dev/null 2>&1 || true
    echo "cleanup done (branch $BRANCH deleted locally and remotely)"
}
trap cleanup EXIT

# --- 1. temp branch from gitlab/main in a worktree ---
git worktree remove --force "$WT" >/dev/null 2>&1 || true
git branch -D "$BRANCH" >/dev/null 2>&1 || true
ROOTAUTH="$(printf 'root:%s' "$(cat "$ROOT_PAT")" | base64 | tr -d '\n')"
timeout 90 git -c "http.https://gitlab.lab.local/.extraheader=Authorization: Basic $ROOTAUTH" fetch -q gitlab main
git worktree add -b "$BRANCH" "$WT" FETCH_HEAD >/dev/null
ok "1: temp branch $BRANCH created from gitlab/main"

# --- 2. freshly generated fake AKIA key, committed with --no-verify ---
# key: AKIA + 16 random chars from [A-Z2-7]; written to a file, never echoed.
# NOTE: generated without pipes (tr|head from /dev/urandom dies of SIGPIPE under pipefail)
FAKE_KEY="AKIA$(python3 -c 'import secrets,sys; sys.stdout.write("".join(secrets.choice("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567") for _ in range(16)))')"
printf '# gitleaks negative-test fixture (fake key, generated at test time)\naws_access_key_id = %s\n' "$FAKE_KEY" \
    > "$WT/onprem/demo/leak-fixture.txt"
git -C "$WT" add onprem/demo/leak-fixture.txt
if git -C "$WT" -c user.name=dev1 -c user.email=dev1@lab.local commit -q --no-verify \
    -m "demo: gitleaks CI negative test (fake key, bypassed pre-commit)"; then
    ok "2: fake key committed with --no-verify (pre-commit hook bypassed)"
else
    bad "2: commit failed"; exit 1
fi

# --- 3. push the branch to the local gitlab (dev1) ---
DEVAUTH="$(printf 'dev1:%s' "$(cat "$DEV1_PAT")" | base64 | tr -d '\n')"
if timeout 90 git -C "$WT" -c "http.https://gitlab.lab.local/.extraheader=Authorization: Basic $DEVAUTH" \
    push -q gitlab "HEAD:refs/heads/$BRANCH"; then
    ok "3: branch $BRANCH pushed to gitlab"
else
    bad "3: branch push failed"; exit 1
fi

# --- 4. MR so a pipeline runs (workflow rules: MR events + main only) ---
MR_JSON=$(api -X POST "$GITLAB/api/v4/projects/$PROJ/merge_requests" \
    -H 'Content-Type: application/json' \
    -d "{ \"source_branch\": \"$BRANCH\", \"target_branch\": \"main\", \"title\": \"demo: gitleaks CI negative test\" }")
MR_IID=$(printf '%s' "$MR_JSON" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("iid",""))')
if [ -n "$MR_IID" ]; then ok "4: MR !$MR_IID created (pipeline source: merge_request_event)"; else bad "4: MR creation failed: $MR_JSON"; fi

# --- 5. wait for the MR pipeline (must FAIL), timeout 20 min ---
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
echo "MR pipeline #${PIPE_ID:-none} status: ${STATUS:-none}"
if [ "$STATUS" = failed ]; then
    ok "5: pipeline FAILED (secret caught in CI)"
else
    bad "5: pipeline status=$STATUS (expected failed; pipeline id=${PIPE_ID:-none})"
fi

# --- 6. job-level assertions: gitleaks failed, later stages skipped ---
JOBSTAT=$(api "$GITLAB/api/v4/projects/$PROJ/pipelines/$PIPE_ID/jobs" \
    | python3 -c 'import json,sys; js=json.load(sys.stdin); print(" ".join("%s=%s"%(j["name"],j["status"]) for j in js))')
echo "jobs: $JOBSTAT"
GL=$(printf '%s' "$JOBSTAT" | tr ' ' '\n' | sed -n 's/^gitleaks=//p')
if [ "$GL" = failed ]; then ok "6a: gitleaks job FAILED"; else bad "6a: gitleaks job status=${GL:-missing} (expected failed)"; fi
for j in semgrep trivy-fs quality-gate; do
    JS=$(printf '%s' "$JOBSTAT" | tr ' ' '\n' | sed -n "s/^$j=//p")
    if [ "$JS" = skipped ]; then ok "6b: $j SKIPPED (stage blocked by the gitleaks failure)"; else bad "6b: $j status=${JS:-missing} (expected skipped)"; fi
done

echo "=== MR !${MR_IID:-none}, MR pipeline #${PIPE_ID:-none} ==="
if [ "$fail" = 0 ]; then echo "=== RESULT: PASS ==="; else echo "=== RESULT: FAIL ==="; exit 1; fi
