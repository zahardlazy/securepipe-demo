#!/usr/bin/env bash
# Task 2 finish (secrets + sast-sca): RUNLOG + STATUS + commit.
set -euo pipefail
cd "$(dirname "$0")/../.."
[ "$(git branch --show-current)" = "onprem/shift" ] || { echo "ERROR: wrong branch" >&2; exit 1; }

printf '\n## Task 2 (part 1) - stages secrets + sast-sca green on main (%s)\n' "$(date +%F)" >> onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
- Stage `secrets` (job `gitleaks`, image alpine:3.20): gitleaks **8.30.1** from the pinned GitHub tarball; scans git history of the ref with the repo `.gitleaks.toml`; writes `gitleaks-report.json` (`--exit-code 0` + `test -s` non-empty report). Green on pipeline 15.
- Stage `sast-sca` (both green on pipeline 15):
  - job `semgrep` (image python:3.11-slim): `pip install --no-cache-dir semgrep==1.181.0` (same pin as .github/workflows/security.yml), `semgrep scan --config auto` producing `semgrep-results.sarif` + `semgrep-results.json` (asserted non-empty), artifacts 1 day. `.semgrepignore` reused.
  - job `trivy-fs` (image alpine:3.20): trivy **0.76.1** (see Errors) from the pinned release tarball `trivy_0.76.1_Linux-64bit.tar.gz`; `trivy fs --cache-dir .trivy-cache --ignorefile .trivyignore --format json --output trivy-results.json --exit-code 0 .`, artifact `trivy-results.json`, cache `.trivy-cache`.
- Iterations (all diagnosed from traces / release API, then CI-linted before push):
  1. gitleaks job: alpine lacks git (`exec: "git": executable file not found`) -> `apk add curl tar git`; report artifact added.
  2. trivy 0.62.1 does not exist (GitHub 404 for tag; real releases start at v0.73+; latest v0.76.1) -> pinned 0.76.1 with the asset name verified via the release API first.
  3. trivy summary step used python3 (absent in alpine) -> replaced with `grep -c` + block-scalar echo.
  4. A colon+space inside a YAML plain scalar made GitLab parse the script entry as a mapping (pipeline created but 0 jobs, `jobs:trivy-fs:script config should be a string`) -> literal block scalar `- |`; CI lint added before every push (dry-run `POST /ci/lint`), which catches such breaks without burning a pipeline.
- Vault JWT regression (stage vault-proof) stays green in the same pipeline.
- Verify: GitLab UI pipelines on main (15 = all four jobs success); `bash onprem/scripts/poll-pipeline.sh` (polls the local HEAD pipeline via the API).
EOF

sed -i '/^## STATUS$/,$d' onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
## STATUS
- Task 1 (Vault JWT auth for GitLab CI): DONE.
- Task 2 part 1 (secrets + sast-sca stages): DONE - pipeline 15 on main all green (gitleaks 8.30.1, semgrep 1.181.0, trivy 0.76.1, vault-jwt-proof).
- Next: Task 2c - build stage (Kaniko -> harbor.lab.local/securepipe/app, CA trusted in Kaniko, creds from Vault KV, IMAGE_DIGEST dotenv artifact), then Task 2d - sbom (syft CycloneDX by digest).
EOF

git add onprem/docs/RUNLOG.md
git commit -q -m "Task 2 part 1: secrets + sast-sca stages green (gitleaks 8.30.1, semgrep 1.181.0, trivy 0.76.1)"
git --no-pager log --oneline -3
git status --short
echo TASK2-PART1-DONE
