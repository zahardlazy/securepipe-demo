#!/usr/bin/env bash
# Task 0 - amend AGENTS.md per human instructions, then commit everything.
set -euo pipefail
cd "$(dirname "$0")/../.."

BRANCH="$(git branch --show-current)"
[ "$BRANCH" = "onprem/shift" ] || { echo "ERROR: branch is $BRANCH, expected onprem/shift" >&2; exit 1; }
grep -q 'AKIAIOSFODNN7EXAMPLE' AGENTS.md || { echo "ERROR: old example key not found in AGENTS.md" >&2; exit 1; }
if grep -q '^## Network and ports plan' AGENTS.md; then echo "ERROR: section already present" >&2; exit 1; fi

# random fake AWS key: AKIA + 16 chars from [A-Z2-7]; must not end in EXAMPLE
KEY="AKIA$(head -c 20 /dev/urandom | base32 | tr -d '=\n' | cut -c1-16)"
case "$KEY" in *EXAMPLE) echo "ERROR: unlucky random key ends in EXAMPLE; rerun" >&2; exit 1;; esac
echo "generated fake test key: $KEY"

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

sed -i "s/the public AWS example key \`AKIAIOSFODNN7EXAMPLE\`/the fake, randomly generated AWS key \`$KEY\`/" AGENTS.md
grep -q "$KEY" AGENTS.md || { echo "ERROR: key replacement failed" >&2; exit 1; }
if grep -q 'AKIAIOSFODNN7EXAMPLE' AGENTS.md; then echo "ERROR: old key still present" >&2; exit 1; fi

printf '\n## Task 0 - AGENTS.md amendments (%s)\n' "$(date +%F)" >> onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
- Added `Network and ports plan` (edge proxy: nginx `edge` on `lab` carrying the three host aliases, the only service publishing host ports 443/80 with 80 redirecting to https, TLS from `~/lab-certs`, server_name routing to plain-HTTP backends that publish no host ports, X-Forwarded-Proto https everywhere, Harbor: client_max_body_size 0 + proxy_request_buffering off) and `Lab operations requirements` (onprem/up.sh, down.sh, vault-unseal.sh reading `~/secrets` without printing, restart unless-stopped, healthchecks everywhere).
- Pre-commit test key replaced: `AKIAIOSFODNN7EXAMPLE` -> `__FAKEKEY__` (random AKIA + 16 chars [A-Z2-7], does not end in EXAMPLE so Gitleaks must flag it).
- Verify: `git show HEAD -- AGENTS.md`
EOF
sed -i "s/__FAKEKEY__/$KEY/" onprem/docs/RUNLOG.md

sed -i '/^## STATUS$/,$d' onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
## STATUS
- Task 0 (amend AGENTS.md): DONE - network/ports plan + lab ops requirements + random pre-commit test key, committed.
- Next: Task 1 - edge proxy + lab wiring; dummy-backend proof from a container and from WSL (curl --cacert).
EOF

git --no-pager diff --stat
git add AGENTS.md onprem/scripts/task0-amend-agents.sh onprem/docs/RUNLOG.md
git commit -m "AGENTS.md: network/ports plan (edge proxy), lab ops requirements, random pre-commit key"
git --no-pager log --oneline -2
git status --short
echo TASK0-DONE
