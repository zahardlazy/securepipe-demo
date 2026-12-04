# SecurePipe Lab Completion Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Close the verified gaps between the SecurePipe on-prem lab and `D:\workspace\C1NE10 (1).docx` without breaking the currently green pipeline or demo.

**Architecture:** Extend the existing single-host WSL2/Docker lab in place and implement every component required by `D:\workspace\C1NE10 (1).docx`: Harbor policy/scanning, K3s workers, SonarQube, pfSense/VLAN segmentation, signed commits, dynamic/keyless assessment, and the AWS fallback. The user's direct 2026-11-25 instruction overrides the older `AGENTS.md` P2 scope note. Every phase is independently testable and reversible.

**Tech Stack:** WSL2 Ubuntu 24.04, Docker Compose, k3d 5.9.0/K3s 1.35.5, Harbor 2.14.6, GitLab CE 19.5.3, Vault 2.2.1, Kyverno 1.19.2, Cosign 3.1.4, Semgrep 1.181.0, Trivy 0.76.1, Syft 1.55.0.

**Spec:** `D:\workspace\C1NE10 (1).docx`; live gap evidence in `onprem/docs/RUNLOG.md` Batch 15.

## Global Constraints

- Do not push to GitHub `origin`; any GitLab mutation must be limited to the local lab and use existing least-privilege identities.
- Never print credentials, tokens, private keys, or `.env` values.
- Keep the current pipeline #137 and Kyverno 4/4 demo green after every phase.
- Use pinned versions/checksums where the existing lab does.
- No reboot or destructive cluster recreation without explicit evidence that it is necessary.
- Tests must be written and observed RED before the corresponding fix.
- Update `onprem/docs/RUNLOG.md` after each phase with commands, results, and remaining gaps.

## Review Focus

- Repeated CI runs on the same commit must not be blocked by Harbor tag immutability; test a second push of the same tag.
- Harbor scanner/immutability settings must not prevent Kyverno from pulling valid signed OCI referrers; re-run signature verification and admission after changes.
- Adding K3s agents must preserve the existing control-plane data, app digest, and Kyverno policies; verify node Ready and app rollout.
- SonarQube, pfSense/VLAN, and AWS are required by the user's file and must be implemented, not skipped.
- Signed-commit proof must be a real GitLab-verified commit, not a local `git log --show-signature` claim.
- Dynamic credentials/keyless signing may be infeasible on this single-host lab; mark explicitly out of scope rather than faking compliance.

---

### Task 1: Harbor immutability and scanner policy

**Files:**
- Modify: `onprem/ci/.gitlab-ci.yml` (unique short-sha + job-id tag)
- Modify: `onprem/demo/reset-demo.sh` (resolve the unique tag)
- Test: `onprem/tests/test_harbor_immutability.sh`
- Test: `onprem/tests/test_harbor_scanner.sh` (pending API confirmation)

- [x] Step 1: Extend immutability test to assert duplicate tag push is rejected while a new unique tag succeeds.
- [x] Step 2: Run tests and record RED (`immutable=None`, scanner absent).
- [x] Step 3: Implement a verified idempotent Harbor policy path. CI tag and reset logic are updated; immutable rule is scoped to CI tags and verified.
- [x] Step 4: Pinned Trivy adapter registered/assigned and auto-scanning. Harbor pull blocking disabled because it breaks OCI 1.1 signature referrers; CI Trivy + Kyverno retain CRITICAL enforcement.
- [x] Step 5: Re-run pipeline, `demo-verify.sh`, and `demo-kyverno.sh`; all must pass.
- [x] Step 6: Append results to RUNLOG.

### Task 2: K3s worker topology

**Files:**
- Create: `onprem/scripts/task1-k3d-agents.sh`
- Modify: `onprem/up.sh`
- Test: `onprem/tests/test_cluster_workers.sh`

- [x] Step 1: Run worker test and record RED (`node count: 1`).
- [x] Step 2: Add three k3d agent nodes to the existing cluster without recreating the server.
- [x] Step 3: Make `up.sh` start agents and wait for all nodes Ready.
- [x] Step 4: Verify app rollout, Kyverno policies, policy reports, and signed image admission on the expanded cluster.
- [x] Step 5: Append results to RUNLOG.

### Task 3: Signed commit proof and enforcement

**Files:**
- Create: `onprem/scripts/signed-commit-proof.sh`
- Test: `onprem/tests/test_signed_commit.sh`

- [x] Step 1: Run signed-commit test and record RED (proof branch 404).
- [x] Step 2: Generate a lab-only GPG or SSH signing identity outside the repo, register the public key with GitLab, and create a signed proof commit on `security/signed-commit-proof`.
- [x] Step 3: Verify GitLab API reports `verification_status=verified`.
- [x] Step 4: GitLab CE push-rule API returns 404; document the edition limitation and keep the verified proof branch.
- [x] Step 5: Append results to RUNLOG.

### Task 4: Dynamic credentials and keyless signing feasibility
**Files:**
- Create: `onprem/docs/dynamic-credentials-keyless-assessment.md`
- Modify: CI/Vault/Harbor configuration only if the assessment proves a safe implementation.

- [x] Step 1: Document the exact proposal claim and current implementation.
- [x] Step 2: Assess short-lived Harbor/DB credential options; document why a safe implementation is not present.
- [x] Step 3: Assess local Fulcio/Rekor deployment cost and trust requirements; do not claim keyless unless verification succeeds end-to-end.
- [x] Step 4: Mark the items explicitly out of scope with evidence.
- [x] Step 5: Append results to RUNLOG.

### Task 5: Final verification and handoff

- [x] Run `onprem/tests/run_all.sh` — PASS.
- [x] Pipeline #137 SUCCESS (13/13 jobs) on the existing remote config; updated local CI config passes GitLab CI lint but is not committed/pushed.
- [x] Re-run signature/SBOM/provenance, Kyverno 4/4, Demo Live 9/9, and endpoint tests — PASS.
- [x] Run `git diff --check`; review all changes for secrets — PASS.
- [x] Update RUNLOG with final status and remaining out-of-scope/open items.
