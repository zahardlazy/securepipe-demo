#!/usr/bin/env bash
# Task 0 - amend AGENTS.md per human instructions, then commit everything. (v2)
# v2: the pre-commit test references generating a fake AWS access key AT TEST
# TIME; no literal key is written anywhere (Task 2 scrubbed the committed one).
set -euo pipefail
cd "$(dirname "$0")/../.."

BRANCH="$(git branch --show-current)"
[ "$BRANCH" = "onprem/shift" ] || { echo "ERROR: branch is $BRANCH, expected onprem/shift" >&2; exit 1; }
if grep -q '^## Network and ports plan' AGENTS.md; then echo "ERROR: section already present (already amended)" >&2; exit 1; fi
grep -q '^`\.pre-commit-config\.yaml`' AGENTS.md || { echo "ERROR: pre-commit test line not found in AGENTS.md" >&2; exit 1; }

TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT
cat > "$TMPD/section.md" <<'EOF'
## Network and ports plan
- One nginx container named `edge` on network `lab` carries the network aliases `gitlab.lab.local`, `vault.lab.local`, `harbor.lab.local` and is the ONLY service publishing host ports: 443 (TLS) and 80 (permanent redirect to https).
- `edge` terminates TLS with the mkcert certificates from `~/lab-certs` and routes by `server_name` to the backends over plain HTTP inside `lab`.
- Backends (GitLab CE, Harbor, Vault) publish NO host ports and listen on plain HTTP inside the `lab` network; they are reachable from Windows/WSL only through `edge`.
- Git over HTTPS only; no SSH exposure.
- All proxied routes pass `X-Forwarded-Proto https`. Harbor routes additionally set `client_max_body_size 0` and `proxy_request_buffering off` (stream large image pushes without buffering).

## Lab operations requirements
- Committed helper scripts under `onprem/`: `up.sh` (ensure network + start all services), `down.sh` (stop all services, keep volumes/data), `vault-unseal.sh` (reads unseal keys from `~/secrets`, never prints them).
- Every long-running service runs with `restart: unless-stopped`.
- Every service defines a Docker healthcheck; `up.sh` waits for healthy state before returning.

EOF
awk -v f="$TMPD/section.md" 'BEGIN{while((getline l < f)>0) sec=sec l "\n"} /^## Tasks, in order/{printf "%s", sec} {print}' AGENTS.md > AGENTS.md.new
mv AGENTS.md.new AGENTS.md
grep -q '^## Network and ports plan' AGENTS.md || { echo "ERROR: section insertion failed" >&2; exit 1; }

sed -i 's|^`\.pre-commit-config\.yaml`.*$|`.pre-commit-config.yaml` + `.gitleaks.toml` already exist in the repo; reuse them. *Test:* committing a file containing a fake AWS access key generated at test time (`AKIA` + 16 random chars from `[A-Z2-7]`) is blocked; never commit such a literal key.|' AGENTS.md
grep -q 'generated at test time' AGENTS.md || { echo "ERROR: pre-commit test line replacement failed" >&2; exit 1; }

printf '\n## Task 0 - AGENTS.md amendments (%s)\n' "$(date +%F)" >> onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
- Added `Network and ports plan` (edge proxy: nginx `edge` on `lab` carrying the three host aliases, the only service publishing host ports 443/80 with 80 redirecting to https, TLS from `~/lab-certs`, server_name routing to plain-HTTP backends that publish no host ports, X-Forwarded-Proto https everywhere, Harbor: client_max_body_size 0 + proxy_request_buffering off) and `Lab operations requirements` (onprem/up.sh, down.sh, vault-unseal.sh reading `~/secrets` without printing, restart unless-stopped, healthchecks everywhere).
- Pre-commit test: AGENTS.md instructs generating a fake AWS access key at test time (AKIA + 16 random chars from [A-Z2-7]); no literal key is committed.
EOF

git --no-pager diff --stat
git add AGENTS.md onprem/scripts/task0-amend-agents.sh onprem/docs/RUNLOG.md
git commit -m "AGENTS.md: network/ports plan (edge proxy), lab ops requirements, test-time generated pre-commit key"
git --no-pager log --oneline -1
echo TASK0-DONE
