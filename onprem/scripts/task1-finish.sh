#!/usr/bin/env bash
# Task 1 finish: RUNLOG entry, STATUS refresh, commit.
set -euo pipefail
cd "$(dirname "$0")/../.."

BRANCH="$(git branch --show-current)"
[ "$BRANCH" = "onprem/shift" ] || { echo "ERROR: wrong branch $BRANCH" >&2; exit 1; }

printf '\n## Task 1 - GitLab Runner (docker executor) + hello-world proof (%s)\n' "$(date +%F)" >> onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
- Runner: container `gitlab-runner` (gitlab/gitlab-runner 19.5.2, image pulled from docker hub) on network `lab`, `restart: unless-stopped`, config in named volume `lab-runner-config` (adopted by compose via `name: lab-runner-config`), host docker.sock mounted. Now managed by `onprem/compose/compose.yaml` (healthcheck `pgrep -x gitlab-runner`) and waited-for by `onprem/up.sh` (SERVICES includes gitlab-runner).
- Registration (`onprem/scripts/register-runner.sh`, idempotent): non-interactive, token read from `~/secrets/gitlab-runner-token` (never printed), url `https://gitlab.lab.local`, executor docker, image alpine:3.20, `network_mode = lab`, `privileged = false`, `tls-ca-file` (runner->GitLab TLS) and job-container CA mount. Tags/run-untagged NOT passed - stored server-side per human's UI token setup.
- CA trust (two layers):
  - runner itself: `/etc/gitlab-runner/certs/lab-rootCA.pem` inside the config volume (also bind-mounted in compose so it survives volume rebuilds).
  - job containers: `volumes = ["/cache", "/home/starfall/lab-certs/lab-rootCA.pem:/usr/local/share/ca-certificates/lab-rootCA.crt:ro"]`. IMPORTANT (host path!): the runner drives the HOST dockerd via the socket, so bind-mount sources resolve on the host, not inside the runner container. A first attempt used the container path; dockerd then auto-created junk dirs on the host (`/etc/gitlab-runner/certs`) - removed via a throwaway alpine container.
- PAT + project (`onprem/scripts/gitlab-project-setup.sh`): PAT for root (scope api, 7d expiry) created via `docker exec gitlab gitlab-rails runner` and stored ONLY in `~/secrets/gitlab-pat` (600, never printed; API calls carry it via `curl -K -` stdin config, never argv). Group `securepipe` and empty project `securepipe-demo` existed already; project CI config path set to `onprem/ci/.gitlab-ci.yml` (HTTP 200).
- Acceptance proof (`task1-smoke-test.sh` + `task1-verify-retry.sh`): throwaway branch `agent/smoke-test-v2` with a hello-world job pushed via a one-off `http.extraheader` Authorization (PAT not stored in remote URL/any file; remote `gitlab` uses URL-scoped `http.sslCAInfo`). Pipeline job curl `https://harbor.lab.local/api/v2.0/health` from inside the job container with the MOUNTED CA, NO `-k`: trace shows `hello from the lab runner`, `HARBOR_HEALTH=200` and the healthy JSON body. Pipeline final status `success`; throwaway remote branch deleted afterwards (project left clean).
- Iterations (failures diagnosed from primary evidence):
  1. `--docker-privileged false` -> gitlab-runner warns `boolean parameters must be passed ... with =` and IGNORES the flags after it (incl. tls-ca-file) -> x509 verify failure. Fixed to `--docker-privileged=false`.
  2. `--default-image` is not a flag of this runner version -> `flag provided but not defined`; correct flag is `--docker-image`.
  3. `volumes` replacement sed dropped the 4-space TOML indent -> key landed outside `[runners.docker]` -> mount ignored (job: `curl: (77) error setting certificate file`). Fixed to keep the indent.
  4. CA mount used the container path -> wrong host source (junk dirs). Fixed to the host path (see above).
  5. GitLab protected the FIRST branch of the empty project (agent/smoke-test became default): force-push and API delete refused. Worked around by pushing a NEW branch (agent/smoke-test-v2) and deleting it after; the stuck default branch will be removable once `main` exists and is set as default (Task 3).
  6. Re-pushing the same commit SHA does NOT create a new pipeline - poll saw the old failed one. Proven via API `pipelines/2/retry`, which ran a NEW job (id 3) on the corrected runner config.
- Verify: `wsl -d Ubuntu-24.04 -- bash -lc 'docker ps --filter name=gitlab-runner'` (healthy), `... 'docker exec gitlab-runner gitlab-runner verify'` (is valid), and re-run `bash onprem/scripts/task1-smoke-test.sh` (full pipeline proof; takes ~2-3 min).
EOF

sed -i '/^## STATUS$/,$d' onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
## STATUS
- Task 1 (GitLab Runner on lab + hello-world proof): DONE - runner healthy under compose, registered non-interactively, job containers get the lab CA; hello-world pipeline success with HARBOR_HEALTH=200 via mounted CA (no -k). PAT/project/CI-path set.
- Next: Task 2 - remove the literal AKIA key from the repo and history of onprem/shift (PLAN FIRST, human approval before any history rewrite).
EOF

git add onprem/scripts/register-runner.sh onprem/scripts/gitlab-project-setup.sh onprem/scripts/task1-smoke-test.sh onprem/scripts/task1-verify-retry.sh onprem/scripts/debug-trace.sh onprem/compose/compose.yaml onprem/up.sh onprem/docs/RUNLOG.md
git commit -m "Task 1: gitlab-runner on lab (compose-managed, CA-trusted job containers) + hello-world pipeline proof"
git --no-pager log --oneline -2
git status --short
echo TASK1-DONE
