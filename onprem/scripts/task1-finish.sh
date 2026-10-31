#!/usr/bin/env bash
# Task 1 finish: RUNLOG entry, STATUS refresh, commit.
set -euo pipefail
cd "$(dirname "$0")/../.."

BRANCH="$(git branch --show-current)"
[ "$BRANCH" = "onprem/shift" ] || { echo "ERROR: wrong branch $BRANCH" >&2; exit 1; }

printf '\n## Task 1 - edge proxy + lab wiring (%s)\n' "$(date +%F)" >> onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
- Files: `onprem/compose/compose.yaml` (project `lab`: `edge` + dummy `gitlab`), `onprem/compose/edge/nginx.conf` (80 -> 301 https; per-host TLS with mkcert certs; server_name routing to plain-HTTP backends; X-Forwarded-Proto https; Harbor route: client_max_body_size 0 + proxy_request_buffering off), `onprem/compose/gitlab-dummy/index.html`, helper scripts `onprem/up.sh` / `onprem/down.sh` (per AGENTS.md lab ops requirements), `onprem/scripts/task1-edge-test.sh`.
- `bash onprem/up.sh`: network `lab` reused, both services healthy (restart: unless-stopped; healthchecks: edge listens on 443, gitlab serves local GET).
- Acceptance `task1-edge-test.sh` PASSED:
  1. container on `lab` -> `https://gitlab.lab.local/` through `edge`, CA trusted via `--cacert`, NO `-k` -> `CODE=200` + dummy body.
  2. WSL host -> same URL with `curl --cacert ~/lab-certs/lab-rootCA.pem` (via /etc/hosts -> 127.0.0.1) -> `CODE=200` + dummy body.
  3. `http://gitlab.lab.local/` -> `301` + `Location: https://gitlab.lab.local/`.
- One iteration during the test: the first version cut response headers with `head -3` and missed the `Location:` assertion; fixed by keeping all headers.
- Verify (stack must be up): `bash ~/securepipe-demo/onprem/up.sh && bash ~/securepipe-demo/onprem/scripts/task1-edge-test.sh`
EOF

sed -i '/^## STATUS$/,$d' onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
## STATUS
- Task 0 (amend AGENTS.md): DONE.
- Task 1 (edge + lab wiring, dummy backend proof): DONE - edge healthy on 443/80, TLS routing proven from a container and from WSL (no -k, no --insecure).
- Next: Task 2 - GitLab CE behind edge (external_url https://gitlab.lab.local, memory tuned, no registry, no SSH exposure); after healthy: STOP and document the manual steps (root password, first login, runner token).
EOF

git add onprem/compose onprem/up.sh onprem/down.sh onprem/scripts/task1-edge-test.sh onprem/scripts/task1-finish.sh onprem/docs/RUNLOG.md
git commit -m "Task 1: edge proxy (TLS, 443/80) + lab wiring + dummy-backend proof"
git --no-pager log --oneline -2
git status --short
echo TASK1-DONE
