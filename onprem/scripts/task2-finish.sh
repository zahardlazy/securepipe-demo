#!/usr/bin/env bash
# Task 2 finish: RUNLOG entry, STATUS refresh (incl. manual steps), commit.
set -euo pipefail
cd "$(dirname "$0")/../.."

BRANCH="$(git branch --show-current)"
[ "$BRANCH" = "onprem/shift" ] || { echo "ERROR: wrong branch $BRANCH" >&2; exit 1; }

# sanity: password file present (NEVER print its contents)
docker exec gitlab ls -la /etc/gitlab/initial_root_password

printf '\n## Task 2 - GitLab CE behind edge (%s)\n' "$(date +%F)" >> onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
- Replaced the dummy `gitlab` service with real GitLab CE (`gitlab/gitlab-ce:latest`, digest sha256:6863d156a1a4, 6.08 GB) in `onprem/compose/compose.yaml`. Plain HTTP inside `lab`; TLS terminates at `edge`; no published host ports; SSH not exposed; `restart: unless-stopped`; healthcheck `curl -sf http://localhost:80/-/health` (start_period 420s). Volumes: `lab_gitlab-config`, `lab_gitlab-logs`, `lab_gitlab-data`.
- Omnibus config (GITLAB_OMNIBUS_CONFIG): `external_url https://gitlab.lab.local`, nginx listen 80 / listen_https false / no http->https redirect inside, letsencrypt off, registry disabled, prometheus monitoring off, puma 2 workers, sidekiq concurrency 5, postgresql shared_buffers 256MB, MALLOC_ARENA_MAX=2, trusted_proxies=172.18.0.0/16.
- `up.sh` updated: health wait up to 150 x 4s (GitLab first boot is slow).
- CRITICAL LAB FINDING: the WSL2 instance shuts down ~60s after the last WSL session closes (systemd services do not keep the VM alive). Every shutdown killed the containers mid-boot; `restart: unless-stopped` brought them back on the next boot, so GitLab never finished booting between short sessions (502 from edge, runsv not running inside).
  - Fix for agent sessions: a background keep-alive session (`wsl -d Ubuntu-24.04 -- bash -lc 'sleep 7200'`) holds the VM open.
  - Human note: keep at least one WSL terminal open (e.g. run `wsl -d Ubuntu-24.04` and leave it) whenever you use the lab from the browser, or containers will stop ~1 min after you close everything.
- Acceptance `task2-gitlab-test.sh` PASSED: container on `lab` -> `https://gitlab.lab.local/` (CA trusted, no -k) -> `CODE=200` + GitLab page; WSL host -> same via `curl --cacert ~/lab-certs/lab-rootCA.pem` -> `CODE=200` + GitLab page. `/-/health` through edge returns 404 on this GitLab version (restricted externally; the in-container localhost healthcheck passes and the container reports healthy).
- Initial root password file verified present at `/etc/gitlab/initial_root_password` inside the gitlab container (contents never printed).
- Verify: `bash ~/securepipe-demo/onprem/scripts/task2-gitlab-test.sh`
EOF

sed -i '/^## STATUS$/,$d' onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
## STATUS
- Task 0 (amend AGENTS.md): DONE.
- Task 1 (edge + lab wiring, dummy proof): DONE.
- Task 2 (GitLab CE behind edge): DONE - healthy, TLS via edge proven (no -k). MANUAL STEPS for the human below.
- Next: Task 3 - Harbor behind edge (project securepipe, robot account, docker login/push/pull test from a container on lab with CA trusted).

### MANUAL STEPS (human) - GitLab first login
1. Get the initial root password (valid ~24h after first boot; first boot 2026-11-01 ~01:21 CST):
   wsl -d Ubuntu-24.04 -- bash -lc 'docker exec gitlab cat /etc/gitlab/initial_root_password'
   (I verified the file exists; I have not read or printed it.)
2. Browse to https://gitlab.lab.local (Windows: CA already trusted, hosts already maps the name). Log in as user `root` with that password.
3. CHANGE the root password immediately when prompted (or: avatar -> Edit profile -> Password).
4. Runner registration token (needed later for the CI runner): GitLab 18.x has no global registration token; create one in the UI:
   - Instance runner: Admin Area -> CI/CD -> Runners -> New runner, OR
   - Project runner: Project -> Settings -> CI/CD -> Runners -> New project runner.
   Copy the `glrt-...` authentication token and keep it for the runner task.
5. Keep-alive reminder: keep a WSL terminal open while using the lab (see Task 2 finding above).
EOF

git add onprem/compose/compose.yaml onprem/up.sh onprem/scripts/task2-gitlab-test.sh onprem/scripts/task2-finish.sh onprem/docs/RUNLOG.md
git commit -m "Task 2: GitLab CE behind edge (tuned, healthy) + WSL idle-shutdown finding + manual first-login steps"
git --no-pager log --oneline -2
git status --short
echo TASK2-DONE
