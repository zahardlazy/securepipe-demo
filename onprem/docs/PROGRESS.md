# Batch 9 progress (updated live)

## Task 1 — up.sh unseals Vault: DONE
- up.sh: after compose services healthy, checks vault seal status; if sealed runs onprem/vault-unseal.sh (key from ~/secrets, never printed).
- Verified: down.sh -> up.sh (vault unsealed by the new step), main pipeline #50 all green incl. cosign-verify. Commit 400b4f9.

## Task 2 — deploy stage on main: DONE (pipeline #52)
- DONE: kubeconfig (server https://k3d-securepipe-serverlb:6443, k3s CA/client data, no 127.0.0.1) stored in Vault KV kv/ci/kubeconfig (v1). No new TLS SAN needed: DNS k3d-securepipe-serverlb already in the k3s API cert; reachable from runner on docker network lab.
- DONE: gitlab-ci policy extended with read on kv/data/ci/kubeconfig ONLY (onprem/vault/policy/gitlab-ci.hcl, applied to Vault).
- DONE: onprem/k8s/securepipe-app.yaml (Deployment+Service, ns securepipe-app, __IMAGE__ placeholder, Recreate) + deploy-securepipe job (stage deploy, after verify; kubectl 1.35.10 pinned+checksum; applies manifest with pipeline digest; rollout status; asserts pod imageID digest == pipeline digest).
- Pipeline #51: deploy-securepipe FAILED — kubectl version pin grep expected `gitVersion: v1.35.10/` (trailing slash) which kubectl -o yaml never prints -> grep exit 1. FIXED (grep without trailing slash).
- Pipeline #52 (commit 1c0cf4c): ALL GREEN incl. deploy-securepipe. Trace: rollout complete; pod imageID harbor.lab.local/securepipe/app@sha256:fc9402702f3b14e68a0c49b800bffbf682703fb91d3f639250c1bfa5c3621b70 == pipeline digest; DEPLOY-OK. Cluster: deploy 1/1, svc ClusterIP 80->5000, pod Running (Kyverno admitted the signed digest).

## Task 3 — demo-gitleaks-ci.sh: IN PROGRESS
- DONE: onprem/demo/demo-gitleaks-ci.sh (temp branch from gitlab/main in worktree, freshly generated AKIA+16 chars [A-Z2-7] committed with --no-verify, push as dev1, MR created so a pipeline runs (workflow: MR+main only), wait, assert pipeline failed + gitleaks FAILED + semgrep/trivy-fs/quality-gate SKIPPED, PASS/FAIL, cleanup closes MR and deletes branch local+remote; key never printed).
- CI change needed for the demo to be provable: gitleaks job had `--exit-code 0` (never fails on leaks). Changed to default exit code 1; clean-tree run verified locally first (124 commits, exit 0, report `[]` non-empty so `test -s` still passes). NOT yet pushed.

## Next
- Pushed 646fbb3 + 1c0cf4c to gitlab main (lint valid before push, fetched + rebased on gitlab/main). Waiting for main pipeline (deploy proof + strict gitleaks green). Then run demo-gitleaks-ci.sh.

