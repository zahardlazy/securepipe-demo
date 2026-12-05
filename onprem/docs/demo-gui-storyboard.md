# SecurePipe on-prem demo — GUI storyboard (8 scenes)

Audience: a technical reviewer watching over the presenter's shoulder on the single
demo machine (Windows 11 + WSL2 Ubuntu-24.04). Every scene below uses what IS built
(see "Limitations"). Nothing here is aspirational.

## Preparation checklist (before the audience sits down)

1. `wsl -d Ubuntu-24.04 -- bash -lc "cd ~/securepipe-demo/onprem && ./up.sh"` — lab up;
   the last line must be `lab stack is up and healthy` (Vault auto-unseals; output
   shows `sealed: False`).
2. `wsl -d Ubuntu-24.04 -- bash -lc "~/securepipe-demo/onprem/demo/reset-demo.sh"` —
   clean MRs/branches/test pods/images; deployment pinned to the latest green main digest.
3. `wsl -d Ubuntu-24.04 -- bash -lc "~/securepipe-demo/onprem/demo/start-gui.sh"` —
   starts the three port-forwards and prints the URLs.
4. Browser (Chrome/Edge, private window): open tabs for
   `https://gitlab.lab.local`, `https://harbor.lab.local`, `https://vault.lab.local`,
   `http://127.0.0.1:14466`, `http://127.0.0.1:18082`, `http://127.0.0.1:18080`.
   HTTPS must show a valid padlock (lab CA already trusted in the Windows store);
   if not, STOP and re-trust the CA — never click through a warning on stage.
5. Logins (never typed on stage): GitLab `root` (password in `~/secrets/gitlab-root-password`),
   Vault token: content of `~/secrets/vault-root-token`,
   Headlamp token: content of `~/secrets/headlamp-token` (paste into the Headlamp
   login box, choose "token" auth).
6. VS Code: "WSL: Connect to WSL" → open folder `\\wsl$\Ubuntu-24.04\home\starfall\dev1\securepipe-demo`
   (dev1's clone, pre-commit hook installed, identity dev1).
7. Rehearsal artifacts to have open in a spare window: `onprem/docs/task3-kyverno-proof.txt`
   and the latest green pipeline page on GitLab.

## Scene 1 — dev1 edits requirements.txt and hits the pre-commit hook

- Window: VS Code (WSL remote) with `dev1/securepipe-demo` open.
- Clicks: open `requirements.txt`, add a line `demo-package==1.2.3`, save.
  In the integrated terminal:
  `python3 -c "import secrets; print('aws_access_key_id = AKIA' + ''.join(secrets.choice('ABCDEFGHIJKLMNOPQRSTUVWXYZ234567') for _ in range(16)))" > leak.txt`
  then `git add leak.txt requirements.txt && git commit -m "add demo dep"`.
- Appears: commit FAILS — gitleaks prints `Finding: aws_access_key_id = [REDACTED]`,
  RuleID `aws-access-token`, and "leaks found: 1". Deleting `leak.txt`, re-staging and
  committing again SUCCEEDS (gitleaks …Passed).
- Say: "Trước khi secret rời máy, hook chặn nó ngay tại commit — không đợi đến CI."

## Scene 2 — MR pipeline fails at the gate

- Window: browser tab `https://gitlab.lab.local/securepipe/securepipe-demo/-/merge_requests`.
- Clicks: as dev1 in VS Code terminal: `git switch -c feature/gate-demo && git push -u origin feature/gate-demo`
  (dev1 cannot push main — protected), click the MR link GitLab prints, click **Create merge request**.
  To force a gate failure BEFORE staging: temporarily append a deliberately vulnerable
  pattern that Semgrep/Trivy flag as CRITICAL/ERROR outside `docs/accepted-findings.json`.
- Appears: the MR pipeline runs ONLY gitleaks, semgrep, trivy-fs, quality-gate.
  quality-gate is red; the build/sign/deploy stages never appear ("staged" grey jobs).
- Say: "Gate chặn CRITICAL ngoài baseline trước khi có bất kỳ build hay ký nào."

## Scene 3 — fix and approval by reviewer1 (private window)

- Window: same MR page, logged out of root; new PRIVATE browser window logged in as
  `reviewer1` (password in `~/secrets/gitlab-reviewer1-password`).
- Clicks: as dev1 fix the finding and `git push` — pipeline turns green on the MR
  (only scans + gate). reviewer1 opens the MR → **Overview** → adds an approving note
  → **Approve** → **Merge** (button only enabled because the pipeline succeeded).
- Appears: "Merged" banner; merge commit on main; a NEW full pipeline starts on main.
- Say: "Reviewer duyệt bằng tài khoản riêng; main được bảo vệ — chỉ merge khi pipeline xanh."

## Scene 4 — full main pipeline through deploy

- Window: GitLab tab → CI/CD → Pipelines → the pipeline of the merge commit.
- Clicks: open the pipeline graph; walk it top-to-bottom: gitleaks → semgrep →
  trivy-fs → quality-gate → kaniko-build → sbom-syft → cosign-sign → cosign-attest →
  cosign-verify → **deploy-securepipe** → vault-jwt-proof.
- Appears: every stage green; deploy-securepipe log ends with
  `DEPLOY-OK (pod imageID digest matches pipeline digest)` and the rollout line.
- Say: "Ảnh được build, scan, ký bằng Vault transit, verify lại, rồi mới được deploy
  lên cluster — và pod chạy đúng digest của pipeline này."

## Scene 5 — Harbor: signature and attestations

- Window: browser tab `https://harbor.lab.local` (root/admin or read-only view).
- Clicks: **Projects** → `securepipe` → repository `app` → click the artifact whose
  tag equals the merge commit short SHA → **Artifacts** detail page → expand
  **Additions / Cosign verification** and the referrers/attachments list.
- Appears: the digest `sha256:…` matching the pipeline; signature entry and the two
  attestations (cyclonedx SBOM, slsaprovenance1).
- Say: "Cùng một digest này được ký và attest — Harbor chỉ là nơi lưu; chữ ký nằm
  trong OCI referrers."

## Scene 6 — Vault: transit key and CI policy

- Window: browser tab `https://vault.lab.local`, sign-in with the token from
  `~/secrets/vault-root-token` (paste, "Sign in with Token").
- Clicks: **Sign/Verify** secrets engine → key `cosign` → show versions/public key.
  Then **Policies** → `gitlab-ci` → show the paths: transit sign/verify, `kv/data/ci/harbor`,
  `kv/data/ci/cluster` + `kubernetes/creds/ci-deployer` (token 15 phút) — và khẳng định đó là TOÀN BỘ quyền của CI.
- Appears: ecdsa-p256 key `cosign`, latest version, no raw key material; the least-
  privilege policy text.
- Say: "CI không giữ key nào — nó xin token ngắn hạn qua JWT và chỉ được sign/verify."

## Scene 7 — Headlamp and the app page

- Window: browser tab `http://127.0.0.1:14466`.
- Clicks: login with the token in `~/secrets/headlamp-token` (file path is printed by
  start-gui.sh; token NEVER printed) → namespace dropdown → `securepipe-app` →
  **Workloads → Deployments** → `securepipe-app` → Pod → container `app`.
- Appears: image `harbor.lab.local/securepipe/app@sha256:…` — SAME digest as scenes 4-5;
  1/1 Ready. Then open `http://127.0.0.1:18080` — the app page served through its Service:
  `{"app":"securepipe-demo","version":"1.0"}`.
- Say: "GUI chỉ đọc với RBAC giới hạn: sửa được namespace app, phần còn lại chỉ xem."

## Scene 8 — unsigned image denied + Policy Reporter

- Window: Headlamp tab.
- Clicks: in Headlamp create a pod (Workloads → Pods → Create) in `securepipe-app`
  with an unsigned image pushed to Harbor during prep
  (e.g. `harbor.lab.local/securepipe/demo-unsigned:latest` — push it before the demo
  with docker, it carries no signature) → Create.
- Appears: Headlamp shows the pod rejected; the Kyverno message:
  `sigstore bundle verification failed: no matching signatures found` (verifyImages,
  Enforce). Then switch to `http://127.0.0.1:18082` — Policy Reporter UI lists the
  PolicyReports: `verify-securepipe-images` / `restrict-image-registries` results for
  the namespace, with the failed resource and reason.
- Say: "Kể cả GUI cũng không đủ quyền để vượt admission — ảnh không ký bị từ chối
  ngay tại API server, và Policy Reporter ghi lại lý do."
- CLI fallback (deterministic, no clicking): `onprem/demo/demo-kyverno.sh` prints
  4/4 PASS with the same denial messages verbatim (also recorded in
  `onprem/docs/task3-kyverno-proof.txt`).

## Fallback list (if a live part misbehaves)

| Fails | Fallback (recorded output, all committed) |
|---|---|
| Pre-commit hook (scene 1) | RUNLOG batch-10 entry + rerun `bash -lc 'cd ~/dev1/securepipe-demo && pre-commit run --all-files'` |
| Gate/MR flow (scenes 2-3) | `onprem/demo/demo-mr-flow.sh` (prints PASS, closes up after itself) + RUNLOG batch 8 |
| Pipeline/deploy (scene 4) | screenshot-free: pipeline pages stay in GitLab history (#50, #52, #54); deploy proof in RUNLOG batch 9 |
| Harbor view (scene 5) | cosign-verify job log in pipeline (cosign verify by digest through Vault transit) |
| Vault UI (scene 6) | `onprem/demo/demo-vault-jwt-proof` job log; `curl https://vault.lab.local/v1/sys/health` |
| Headlamp/app (scene 7) | `kubectl -n securepipe-app get deploy,pod` + `curl http://127.0.0.1:18080` |
| Unsigned denial (scene 8) | `onprem/demo/demo-kyverno.sh` (4/4 PASS) + `onprem/docs/task3-kyverno-proof.txt` |

## Limitations (state plainly)

- Single machine: everything (GitLab, Harbor, Vault, k3d, GUIs) runs on one WSL2
  host; there is no real multi-node cluster.
- Network zones (VLAN 10/100/200, pfSense, DMZ) are NOT built — diagram only.
- No Rekor/Fulcio: cosign signs with an empty signing config (no transparency log);
  verification uses `--insecure-ignore-tlog` + Vault transit. SLSA level 1 provenance.
- The GUIs are bound to 127.0.0.1 via kubectl port-forward (no ingress, no TLS on the
  GUI hops beyond the tunnel-less local forward).
- Kyverno verifyImages uses the SigstoreBundle/cosignOCI11 static-key path; no keyless.
- DefectDojo not installed (P2, out of scope this batch).
