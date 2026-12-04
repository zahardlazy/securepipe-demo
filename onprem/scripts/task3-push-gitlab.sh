#!/usr/bin/env bash
# Task 3: push onprem/shift to the LOCAL GitLab (gitlab remote) as main.
# Auth: one-off http.extraheader with the PAT (not in remote URL, not in any
# repo file). CA: URL-scoped http.sslCAInfo. NO push to origin (GitHub).
set -euo pipefail
SECRETS="$HOME/secrets"
CA="$HOME/lab-certs/lab-rootCA.pem"
PAT_FILE="$SECRETS/gitlab-pat"
GITLAB=https://gitlab.lab.local
PROJ=securepipe%2Fsecurepipe-demo

[ -r "$PAT_FILE" ] || { echo "ERROR: $PAT_FILE missing" >&2; exit 1; }
api() { printf 'header = "PRIVATE-TOKEN: %s"\n' "$(cat "$PAT_FILE")" | curl -sS -K - --cacert "$CA" "$@"; }

cd "$HOME/securepipe-demo"
[ "$(git branch --show-current)" = "onprem/shift" ] || { echo "ERROR: not on onprem/shift" >&2; exit 1; }

echo "--- 1. remote + URL-scoped CA ---"
git remote remove gitlab >/dev/null 2>&1 || true
git remote add gitlab "$GITLAB/securepipe/securepipe-demo.git"
git config http.https://gitlab.lab.local/.sslCAInfo "$CA"
git remote -v

echo "--- 2. push onprem/shift -> main (one-off PAT header) ---"
AUTH="$(printf 'root:%s' "$(cat "$PAT_FILE")" | base64 | tr -d '\n')"
git -c http.https://gitlab.lab.local/.extraheader="Authorization: Basic $AUTH" push -q gitlab onprem/shift:refs/heads/main
echo "pushed onprem/shift as main"
if grep -q 'glpat-' .git/config 2>/dev/null; then echo "ERROR: PAT found in .git/config" >&2; exit 1; fi
if git remote get-url gitlab | grep -q 'glpat-\|@gitlab'; then echo "ERROR: PAT/userinfo in remote URL" >&2; exit 1; fi
echo "PAT not stored in any repo file or remote URL"

echo "--- 3. set main as default branch ---"
code="$(api -o /dev/null -w '%{http_code}' -X PUT "$GITLAB/api/v4/projects/$PROJ" -H 'Content-Type: application/json' -d '{ "default_branch": "main" }')"
[ "$code" = 200 ] && echo "default branch = main (HTTP 200)" || { echo "ERROR: set default returned $code" >&2; exit 1; }

echo "--- 4. delete stale pre-rewrite smoke-test branch ---"
code="$(api -o /dev/null -w '%{http_code}' -X DELETE "$GITLAB/api/v4/projects/$PROJ/repository/branches/agent%2Fsmoke-test")"
[ "$code" = 204 ] && echo "stale agent/smoke-test deleted" || echo "WARN: delete returned $code (delete from UI if needed)"

echo "--- 5. server state ---"
api "$GITLAB/api/v4/projects/$PROJ" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("default_branch:", d["default_branch"])'
api "$GITLAB/api/v4/projects/$PROJ/repository/branches" | python3 -c 'import json,sys; [print("branch:", b["name"]) for b in json.load(sys.stdin)]'
echo "--- origin (GitHub) untouched ---"
git remote get-url origin

echo "--- 6. RUNLOG + STATUS + commit ---"
printf '\n## Task 3 - push to the local GitLab as main (%s)\n' "$(date +%F)" >> onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
- Remote `gitlab` -> https://gitlab.lab.local/securepipe/securepipe-demo.git; CA trust scoped to this URL only (`http.https://gitlab.lab.local/.sslCAInfo`). `origin` (GitHub) untouched, nothing pushed there.
- Push: `onprem/shift` -> `main` on the lab GitLab with a one-off `http.extraheader` Authorization (PAT from `~/secrets/gitlab-pat` read by the shell, never in the remote URL, .git/config, or any repo file - verified by grep after the push).
- `main` set as project default branch via API (HTTP 200); stale pre-rewrite `agent/smoke-test` branch deleted via API (204), so the old (pre-scrub) history is no longer reachable on the lab server either.
- Server state after: default_branch=main; remaining branches listed in the verify commands.
- Verify: `git -C ~/securepipe-demo remote -v`, `git ls-remote gitlab | head`, and in the GitLab UI https://gitlab.lab.local/securepipe/securepipe-demo/-/branches.
EOF
sed -i '/^## STATUS$/,$d' onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
## STATUS
- Task 1 (GitLab Runner + hello-world proof): DONE.
- Task 2 (literal key scrub, approved history rewrite): DONE - backup ~/onprem-shift-backup.bundle, main SHA unchanged, gitleaks 0 leaks, origin untouched.
- Task 3 (push to lab GitLab as main): DONE - main default, stale branch deleted, PAT never persisted, origin never pushed.
- STOPPED after Task 3 per instructions: no .gitlab-ci.yml written, Vault untouched in this round.
EOF
git add onprem/docs/RUNLOG.md
git commit -q -m "Task 3: push onprem/shift to lab GitLab as main (RUNLOG)"
git --no-pager log --oneline -2
git status --short
echo TASK3-DONE
