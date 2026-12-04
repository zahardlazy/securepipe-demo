#!/usr/bin/env bash
# Task 3 finish: canonical setup script (v4), remove intermediate debug
# scripts, RUNLOG entry, STATUS refresh, commit.
set -euo pipefail
cd "$(dirname "$0")/../.."

BRANCH="$(git branch --show-current)"
[ "$BRANCH" = "onprem/shift" ] || { echo "ERROR: wrong branch $BRANCH" >&2; exit 1; }

printf '\n## Task 3 - Harbor behind edge (%s)\n' "$(date +%F)" >> onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
- Harbor v2.14.6 (online installer) at `~/harbor` (outside the repo); `harbor.yml` holds admin + db passwords; data at `~/harbor-data`; passwords also in `~/secrets/harbor-{admin,db}-password` (600). Proxy publishes NO host ports (`ports: []`, awk targets only the proxy service); the log service keeps its loopback `127.0.0.1:1514` syslog port (Harbor's docker syslog logging driver requires it - documented exception to the no-host-ports rule, loopback only). Edge routes `harbor.lab.local` -> `http://harbor:8080`; the proxy container (`nginx`) is attached to `lab` with alias `harbor`.
- All 9 containers healthy (log, db, redis, registry, registryctl, portal, core, jobservice, nginx); `/api/v2.0/health` through edge returns 200.
- Iterations (each failure diagnosed from primary sources):
  1. `prepare` KeyError `max_job_workers`: minimal harbor.yml lacked required keys; fixed by completing it (jobservice/notification/log sections + database password). Required keys were read from the parser inside the `goharbor/prepare` image.
  2. `prepare` runs as root -> root-owned files. First fix (`chown -R 1000:1000`) was WRONG: it destroyed the gid-10000 group access the service containers need (they run as 10000:10000). Symptoms: harbor-log rsyslogd crash loop with -2103 "no active actions" (config include unreadable -> empty ruleset) and harbor-core "permission denied" on `/etc/core/app.conf`. Correct fix: `chown -R 1000:10000` + `chmod -R g+rX` on `~/harbor` (owner = lab user for docker compose, group = 10000 for containers).
  3. First port-removal sed broke the log service ports (matched both `ports:` blocks); replaced by an awk that only touches the proxy service (identified via `goharbor/nginx-photon`).
  4. Transient first-up errors (syslog logging driver racing harbor-log restarts; one `network sandbox not found` on connect) - both resolved by retry.
- Init: project `securepipe` created (HTTP 201); robot `robot$securepipe+ci` (push+pull on securepipe) created; secret ONLY in `~/secrets/harbor-robot-securepipe-ci.secret` (600, never printed).
- Acceptance `task3-harbor-test.sh` PASSED: throwaway docker:27-dind on `lab`, lab CA trusted (daemon via `/etc/docker/certs.d/harbor.lab.local/ca.crt`, client via system store; NO --insecure, NO -k): `Login Succeeded` (secret via --password-stdin), push `harbor.lab.local/securepipe/task3-test:smoke` (digest sha256:cc58b463f0e3), rmi, pull-back, image present after pull-back.
- Scripts: `onprem/scripts/task3-harbor-setup.sh` (v4 canonical), `task3-harbor-init.sh`, `task3-harbor-test.sh`; intermediate debug scripts removed. `up.sh`/`down.sh` manage harbor via `~/harbor/docker-compose.yml` (compose.yaml also carries the vault service prepared for Task 4).
- Verify: `bash ~/securepipe-demo/onprem/scripts/task3-harbor-test.sh` (stack up); `curl -s --cacert ~/lab-certs/lab-rootCA.pem https://harbor.lab.local/api/v2.0/health`
EOF

sed -i '/^## STATUS$/,$d' onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
## STATUS
- Task 0 (amend AGENTS.md): DONE.
- Task 1 (edge + lab wiring, dummy proof): DONE.
- Task 2 (GitLab CE behind edge): DONE (manual first-login steps in the Task 2 section above).
- Task 3 (Harbor behind edge): DONE - 9/9 containers healthy, project securepipe + robot ci created (secret in ~/secrets), docker login/push/pull proven from a dind container on lab with the CA trusted (no --insecure).
- Next: Task 4 - Vault (file storage, unseal via helper, transit engine, ecdsa-p256 key cosign, least-privilege policy).
EOF

rm -f onprem/scripts/task3-harbor-fix-ports.sh onprem/scripts/task3-harbor-up.sh onprem/scripts/task3-harbor-final.sh

git add onprem/scripts/task3-harbor-setup.sh onprem/scripts/task3-harbor-init.sh onprem/scripts/task3-harbor-test.sh onprem/up.sh onprem/down.sh onprem/compose/compose.yaml onprem/vault onprem/vault-unseal.sh onprem/docs/RUNLOG.md
git commit -m "Task 3: Harbor behind edge (no host ports, 9/9 healthy, project+robot, dind push/pull proof with CA trust)"
git --no-pager log --oneline -2
git status --short
ls onprem/scripts/
echo TASK3-DONE
