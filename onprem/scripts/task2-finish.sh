#!/usr/bin/env bash
# Task 2 finish: RUNLOG (sbom + pipeline summary), port .github/scripts to
# onprem/ci/scripts, STATUS refresh, commit.
set -euo pipefail
cd "$(dirname "$0")/../.."
[ "$(git branch --show-current)" = "onprem/shift" ] || { echo "ERROR: wrong branch" >&2; exit 1; }

printf '\n## Task 2 (part 3) - sbom stage green; pipeline part 1 complete (%s)\n' "$(date +%F)" >> onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
- Stage `sbom` (job `sbom-syft`, image alpine:3.20): syft **1.55.0** from the pinned release tarball `syft_1.55.0_linux_amd64.tar.gz` (asset name verified via the release API first - lesson from the trivy 0.62.1 incident). Scans the pushed image BY DIGEST (`${IMAGE_DEST}@${IMAGE_DIGEST}` from the kaniko-build dotenv artifact) and emits CycloneDX JSON (`sbom.cdx.json`, asserted non-empty, artifact 1 day).
- Harbor auth for syft: same Vault JWT flow as the build job (id_tokens -> /v1/auth/jwt/login -> kv/data/ci/harbor robot creds, secret never echoed), docker-style auth file for the private registry pull, lab CA trusted via the mounted `/usr/local/share/ca-certificates/lab-rootCA.crt`.
- sbom iterations: (1) lint caught a colon+space plain-scalar YAML break BEFORE pushing (no wasted pipeline); (2) `jq: not found` - jq was installed after first use; moved into the first `apk add`.
- RESULT: pipeline 20 on main all green - `gitleaks`, `semgrep`, `trivy-fs`, `kaniko-build`, `sbom-syft`, `vault-jwt-proof`. The requested pipeline part 1 (stages secrets, sast-sca, build, sbom) is COMPLETE and reproducible from `onprem/ci/.gitlab-ci.yml`.
- Ported `.github/scripts/generate_provenance.sh` and `quality_gate.py` to `onprem/ci/scripts/` unchanged (for the later sign/attest/gate stages; .github untouched).
- Verify: GitLab UI pipelines on main; `bash onprem/scripts/poll-pipeline.sh` polls the local-HEAD pipeline via the API; artifacts (gitleaks/semgrep/trivy/sbom reports) downloadable from each job page.
EOF

mkdir -p onprem/ci/scripts
cp .github/scripts/generate_provenance.sh onprem/ci/scripts/generate_provenance.sh
cp .github/scripts/quality_gate.py onprem/ci/scripts/quality_gate.py
chmod +x onprem/ci/scripts/generate_provenance.sh
ls -la onprem/ci/scripts/

sed -i '/^## STATUS$/,$d' onprem/docs/RUNLOG.md
cat >> onprem/docs/RUNLOG.md <<'EOF'
## STATUS
- Task 1 (Vault JWT auth for GitLab CI): DONE.
- Task 2 (pipeline part 1: secrets, sast-sca, build, sbom): DONE - pipeline 20 all green (gitleaks 8.30.1, semgrep 1.181.0, trivy 0.76.1, kaniko 1.24.0-debug, syft 1.55.0, vault-jwt-proof regression).
- Scripts ported: onprem/ci/scripts/{generate_provenance.sh,quality_gate.py} (from .github/scripts, unchanged).
- STOPPED per instructions: no sign/attest/gate stages yet, K3s untouched.
EOF

git add onprem/ci/.gitlab-ci.yml onprem/ci/scripts onprem/docs/RUNLOG.md onprem/scripts/task2-part1-finish.sh
git commit -m "Task 2 complete: sbom stage green (syft 1.55.0 CycloneDX by digest) + port CI scripts"
git --no-pager log --oneline -3
git status --short
echo TASK2-DONE
