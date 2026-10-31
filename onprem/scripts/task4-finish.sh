#!/usr/bin/env bash
# Task 4 finish: RUNLOG entry, STATUS refresh, commit everything left.
set -euo pipefail
cd "$(dirname "$0")/../.."

BRANCH="$(git branch --show-current)"
[ "$BRANCH" = "onprem/shift" ] || { echo "ERROR: wrong branch $BRANCH" >&2; exit 1; }

printf '\n## Task 4 - Vault (file storage, transit, cosign key, policy) (%s)\n' "$(date +%F)" >> onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
- Vault 2.2.1 (`hashicorp/vault:latest`) as compose service `vault`: file storage in named volume `lab-vault-data`, plain HTTP inside `lab`, TLS terminated at edge (`vault.lab.local` -> `http://vault:8200`); `restart: unless-stopped`; healthcheck tolerates sealed/uninitialized states (`?sealedcode=200&uninitcode=200`) so `up.sh` can wait during first boot.
- Two fixes on the way:
  1. compose mounts used `./vault/...` (relative to `compose/`) instead of `../vault/...` -> docker auto-created empty DIRECTORIES at the wrong path -> vault saw no storage stanza ("A storage backend must be specified"). Fixed the paths; removed the root-owned junk dirs via a throwaway alpine container.
  2. `command: server -config=/vault/config/config.hcl` collided with the image entrypoint, which already adds `-config=/vault/config` (vault merges multiple -config flags) -> the listener stanza loaded twice -> "bind: address already in use" on 8200. Fixed: `command: server` (the entrypoint -config directory contains our mounted config.hcl). Also chowned the data volume to uid 100 once (the entrypoint does not chown /vault/data).
- Init: 1 key share / threshold 1 (lab scale). Unseal key + root token ONLY in `~/secrets/vault-unseal-key` and `~/secrets/vault-root-token` (chmod 600, contents never printed in chat or logs).
- `onprem/vault-unseal.sh` v2: the vault CLI refuses piped unseal keys on non-tty stdin, so the helper unseals via the HTTP API - python3 reads the key file and pipes the JSON body to `curl -d @-` (key never on a command line, never printed).
- Transit engine enabled; key `cosign` created (`type=ecdsa-p256`, `key_usages=[digital-signature]`, `supports_signing=true`); least-privilege policy `cosign` loaded (read key / sign / verify only) from `onprem/vault/policy/cosign.hcl`.
- Final status: Sealed false, Version 2.2.1, Storage Type file.
- Verify: `bash ~/securepipe-demo/onprem/vault-unseal.sh` (prints sealed state); `bash ~/securepipe-demo/onprem/scripts/task4-vault-setup.sh` (idempotent).
EOF

sed -i '/^## STATUS$/,$d' onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
## STATUS
- Task 0 (amend AGENTS.md): DONE.
- Task 1 (edge + lab wiring, dummy proof): DONE.
- Task 2 (GitLab CE behind edge): DONE (manual first-login steps in the Task 2 section above).
- Task 3 (Harbor behind edge): DONE - 9/9 healthy, project securepipe + robot ci, dind push/pull proof with CA trust.
- Task 4 (Vault behind edge): DONE - file storage, unsealed via helper, transit engine + ecdsa-p256 key `cosign`, least-privilege policy; key + root token only in ~/secrets (600).
- ALL REQUESTED TASKS (0-4) COMPLETE. Stopped per instructions: no pipeline, no P1/P2.
- Reminder: the WSL instance still shuts down ~60s after the last WSL session closes (Task 2 finding); keep a WSL terminal open while using the lab.
EOF

echo "=== secrets perms (names/modes only) ==="
ls -la "$HOME/secrets"

git add onprem/scripts/task3-finish.sh onprem/scripts/task4-vault-setup.sh onprem/scripts/task4-finish.sh onprem/vault-unseal.sh onprem/compose/compose.yaml onprem/compose/edge/nginx.conf onprem/docs/RUNLOG.md
git commit -m "Task 4: Vault behind edge (file storage, transit cosign ecdsa-p256 key, least-privilege policy)"
git --no-pager log --oneline -3
git status --short
echo TASK4-DONE
