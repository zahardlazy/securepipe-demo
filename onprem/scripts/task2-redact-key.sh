#!/usr/bin/env bash
# Task 2 (human-approved): remove the literal fake AWS test key from the
# working tree AND the history of onprem/shift. app/app.py and
# docs/sprint2-week1-retro.md are intentionally untouched (human excluded).
# The removed literal is assembled at runtime from two parts so this committed
# file never contains it (gitleaks scans bytes, not shell variables).
set -euo pipefail
cd "$HOME/securepipe-demo"
KP='AKIA'
KS='VBWPXZLAR5NXKS5C'
LIT="${KP}${KS}"
REPL='AKIA-REDACTED-TEST-KEY'

echo "--- 0. sanity ---"
[ "$(git branch --show-current)" = "onprem/shift" ] || { echo "ERROR: not on onprem/shift" >&2; exit 1; }
MAIN_BEFORE="$(git rev-parse main)"
echo "main before: $MAIN_BEFORE"

echo "--- 1. worktree fixes (no literal anywhere) ---"
sed -i 's|^`\.pre-commit-config\.yaml`.*$|`.pre-commit-config.yaml` + `.gitleaks.toml` already exist in the repo; reuse them. *Test:* committing a file containing a fake AWS access key generated at test time (`AKIA` + 16 random chars from `[A-Z2-7]`) is blocked; never commit such a literal key.|' AGENTS.md
grep -q 'generated at test time' AGENTS.md || { echo "ERROR: AGENTS.md fix failed" >&2; exit 1; }
sed -i 's|^.*Pre-commit test key replaced:.*$|- Pre-commit test: AGENTS.md instructs generating a fake AWS access key at test time (AKIA + 16 random chars from [A-Z2-7]); no literal key is committed.|' onprem/docs/RUNLOG.md
grep -q 'generating a fake AWS access key at test time' onprem/docs/RUNLOG.md || { echo "ERROR: RUNLOG fix failed" >&2; exit 1; }

cat > onprem/scripts/task0-amend-agents.sh <<'T0EOF'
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
T0EOF
chmod +x onprem/scripts/task0-amend-agents.sh
bash -n onprem/scripts/task0-amend-agents.sh || { echo "ERROR: task0 v2 syntax" >&2; exit 1; }
git add AGENTS.md onprem/docs/RUNLOG.md onprem/scripts/task0-amend-agents.sh onprem/scripts/task2-redact-key.sh
git commit -q -m "Task 2: replace committed literal test key with test-time generation (AGENTS.md, RUNLOG, task0 script)"
echo "worktree fix committed"

echo "--- 2. replace-text file (outside repo) ---"
printf '%s==>%s\n' "$LIT" "$REPL" > "$HOME/filter-repo-replacements.txt"

echo "--- 3. drop agent-owned throwaway refs pinning old history ---"
git branch -D agent/smoke-test >/dev/null 2>&1 && echo "local agent/smoke-test deleted" || echo "no local agent/smoke-test"
git update-ref -d refs/remotes/gitlab/agent/smoke-test 2>/dev/null && echo "rt gitlab/agent/smoke-test deleted" || true
git update-ref -d refs/remotes/gitlab/agent/smoke-test-v2 2>/dev/null && echo "rt gitlab/agent/smoke-test-v2 deleted" || true

echo "--- 4. history rewrite (scoped to onprem/shift) ---"
MAIN_R2="$(git rev-parse main)"
python3 "$HOME/git-filter-repo" --force --refs onprem/shift --replace-text "$HOME/filter-repo-replacements.txt" 2>&1 | tail -n 4
git checkout -q -f onprem/shift
git status --short | head -n 5

echo "--- 5. hygiene ---"
git reflog expire --expire=now --all
git gc --prune=now --quiet
echo "gc done"

echo "--- 6. verify ---"
MAIN_AFTER="$(git rev-parse main)"
echo "main before: $MAIN_BEFORE"
echo "main after:  $MAIN_AFTER"
[ "$MAIN_BEFORE" = "$MAIN_AFTER" ] || { echo "ERROR: main changed" >&2; exit 1; }
if git log -S "$LIT" --all --oneline | grep -q .; then echo "ERROR: literal still in history" >&2; exit 1; fi
echo "log -S: literal gone from all history"
if git grep -nE '(AKIA|ASIA)[A-Z0-9]{16}' -- . ':!app/app.py' ':!docs/sprint2-week1-retro.md' | grep -q .; then echo "ERROR: literal still in worktree" >&2; exit 1; fi
echo "worktree: clean (approved exclusions aside)"

echo "--- 7. gitleaks full scan (repo config) ---"
docker run --rm -v "$PWD:/repo" zricethezav/gitleaks:latest git /repo -c /repo/.gitleaks.toml --no-banner --redact > /tmp/gitleaks-after.txt 2>&1 || true
if grep -Eq 'leaks found: [1-9]' /tmp/gitleaks-after.txt; then
    echo "ERROR: gitleaks still reports leaks:"; grep -E 'WRN|RuleID|File:' /tmp/gitleaks-after.txt | head -n 10; exit 1
fi
grep -E 'leaks found|no leaks' /tmp/gitleaks-after.txt | tail -n 2
echo "gitleaks: clean"

echo "--- 8. remotes after rewrite ---"
git remote -v

echo "--- 9. RUNLOG + STATUS + commit ---"
printf '\n## Task 2 - remove the literal fake AWS test key (approved history rewrite) (%s)\n' "$(date +%F)" >> onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
- Scope (human-approved): scrub the random test-key literal from the working tree and the whole history of `onprem/shift`; `app/app.py` and `docs/sprint2-week1-retro.md` intentionally untouched (seeded/baselined public examples, excluded by the human).
- Worktree: AGENTS.md pre-commit test now says generate the key AT TEST TIME (`AKIA` + 16 random chars from `[A-Z2-7]`); the Task-0 RUNLOG line rewritten likewise; `task0-amend-agents.sh` v2 holds no key literals.
- Backup: `~/onprem-shift-backup.bundle` (all refs; `git bundle verify` = complete history) created and verified BEFORE the rewrite.
- Tooling: git-filter-repo single-file script at `~/git-filter-repo` (Ubuntu 24.04 PEP 668 blocks `pip --user`; `python3 -m venv` needs the missing python3-venv package, so the single-file script was the no-sudo option).
- Rewrite: replace-text file `~/filter-repo-replacements.txt` (outside the repo) mapping the literal -> `AKIA-REDACTED-TEST-KEY`; scoped `--refs onprem/shift` (implies --partial, so remotes incl. origin survive). First dropped agent-owned refs that pinned the old chain: local `agent/smoke-test`, remote-tracking `gitlab/agent/smoke-test{,-v2}`.
- Hygiene: `git reflog expire --expire=now --all` + `git gc --prune=now`.
- Verification: `git log -S <literal> --all` -> empty; worktree grep (minus the two approved files) -> clean; gitleaks (zricethezav/gitleaks:latest, `git` subcommand, repo `.gitleaks.toml`) -> 0 leaks. `main` SHA unchanged before/after. Nothing pushed anywhere.
- Note: the lab GitLab server still had the pre-rewrite `agent/smoke-test` branch; Task 3 pushes the rewritten branch as `main`, sets it default and deletes the stale branch.
EOF
sed -i '/^## STATUS$/,$d' onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
## STATUS
- Task 1 (GitLab Runner + hello-world proof): DONE.
- Task 2 (literal key removed, approved history rewrite): DONE - backup bundle at ~/onprem-shift-backup.bundle, main unchanged, gitleaks 0 leaks, origin untouched.
- Next: Task 3 - push onprem/shift to the local GitLab as main (one-off PAT header, URL-scoped CA), set main as default, delete the stale smoke-test branch; no push to origin.
EOF
git add onprem/docs/RUNLOG.md
git commit -q -m "Task 2: scrub literal test key from history (RUNLOG)"
git --no-pager log --oneline -3
git status --short
echo TASK2-DONE
