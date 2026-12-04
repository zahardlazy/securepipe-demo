#!/usr/bin/env bash
# Task 1 finish: RUNLOG entry, STATUS refresh, commit.
set -euo pipefail
cd "$(dirname "$0")/../.."
[ "$(git branch --show-current)" = "onprem/shift" ] || { echo "ERROR: wrong branch" >&2; exit 1; }

printf '\n## Task 1 - Vault JWT auth for GitLab CI (%s)\n' "$(date +%F)" >> onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
- Vault JWT auth enabled (`auth/jwt`); config: jwks_url `https://gitlab.lab.local/oauth/discovery/keys`, `jwks_ca_pem` = lab root CA (mounted into the vault container via compose `${HOME}/lab-certs/lab-rootCA.pem:/vault/certs/lab-rootCA.pem:ro`). Vault-side TLS proof: busybox wget in-container fetched the jwks with the CA installed to its default bundle (as root, one-off; `JWKS-OK-VAULT-SIDE`).
- Role `gitlab-ci` (written via JSON payload on stdin; `vault write` CLI parses inline bound_claims as a string): role_type=jwt, user_claim=sub, **bound_audiences=["https://vault.lab.local"]** (must match the id_tokens aud exactly), token_policies=[gitlab-ci], token_ttl=token_max_ttl=15m, bound_claims project_path=securepipe/securepipe-demo, ref=main, ref_type=branch.
- Policy `onprem/vault/policy/gitlab-ci.hcl`: transit read/sign/verify on `cosign` + read `kv/data/ci/harbor`. Harbor robot credentials stored in kv-v2 `kv/ci/harbor` (read from `~/secrets`, never printed; verified by key names only).
- CI proof job `vault-jwt-proof` (onprem/ci/.gitlab-ci.yml) on main: id_tokens(aud=https://vault.lab.local) -> `/v1/auth/jwt/login` -> transit sign+verify (`TRANSIT-SIGN-VERIFY-OK`) -> kv read (`KV-HARBOR-READ-OK`). Pipeline on main green (Job succeeded).
- Deny proof: branch `agent/jwt-deny-test` (empty commit) -> pipeline FAILED at the vault login (`VAULT-LOGIN-FAILED`: bound_claims ref=main rejects non-main); branch deleted via API (204).
- Two earlier failures diagnosed and fixed (not retried blindly):
  1. bound_audiences `vault.lab.local` did not match the minted `aud: https://vault.lab.local` -> login denied, empty token.
  2. GitLab YAML collapsed the inline `-d '{..."jwt": '"$VAR"'}'` quoting into malformed JSON ("invalid character 'e' looking for beginning of value"); payloads are now built in heredoc files and sent with `--data-binary @file`.
- Note on runner image pinning: job containers use `alpine:3.20` pinned at the runner level (pull always resolves the tag digest; trace shows digest sha256:d9e853e8...). Tools inside jobs are installed with `apk add` from pinned alpine 3.20 repos; `curl`/`jq` versions follow the distro. Full per-tool digest pinning arrives with the Task-2 stage jobs (gitleaks/semgrep/trivy images by digest).
- Verify: GitLab UI pipeline on main (Job succeeded, trace shows the three OK markers); `wsl -d Ubuntu-24.04 -- bash -lc 'docker exec -e VAULT_ADDR=http://127.0.0.1:8200 -e VAULT_TOKEN=$(cat ~/secrets/vault-root-token) vault vault read auth/jwt/role/gitlab-ci'`.
EOF

sed -i '/^## STATUS$/,$d' onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
## STATUS
- Task 1 (Vault JWT auth for GitLab CI): DONE - jwt auth + jwks (lab CA) + role gitlab-ci (bound_claims main, ttl 15m) + kv/ci/harbor; CI proof on main green (sign+verify+kv read), temp branch DENIED and deleted.
- Next: Task 2 - pipeline stages secrets, sast-sca, build, sbom (one at a time, each green on main).
EOF

git add onprem/ci/.gitlab-ci.yml onprem/vault/policy/gitlab-ci.hcl onprem/compose/compose.yaml onprem/scripts/task1-vault-jwt-setup.sh onprem/scripts/task1-jwt-ci-proof.sh onprem/scripts/task1-fix-aud.sh onprem/scripts/task1-deny-proof.sh onprem/scripts/diag-pipeline4.sh onprem/scripts/diag2.sh onprem/scripts/debug-trace.sh onprem/docs/RUNLOG.md
git commit -m "Task 1: vault JWT auth for CI (role gitlab-ci, kv harbor) + main green proof + temp-branch deny proof"
git --no-pager log --oneline -2
git status --short
echo TASK1-DONE
