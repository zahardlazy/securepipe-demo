# Tiến độ hiện tại (tạm dừng 2026-12-05)

## Đã xong
- Đóng các khoảng hở chính so với đề: lỗi boot Harbor, cổng commit ký, token deploy Vault động, Kyverno chặn CVE Critical / thiếu kết quả quét, ingress worker, CI/pod qua VLAN, luồng dev VLAN 10, linter IDE, tài liệu trước/sau.
- Bằng chứng: pipeline lab 188 15/15; run_all không root 38 PASS; VLAN services 26 PASS; pfSense 638 probe 0 lệch; Kyverno 6/6; GitHub Security Scan (7ce5424) success.
- Lab đã tắt, unit systemd disabled. AWS để ngủ, không đụng trong đợt này.

## Đề xuất khắc phục giới hạn (CHƯA làm, chờ quyết định)
1. Hook pre-receive trên GitLab server từ chối commit không ký.
2. Rà 5 mục quá hạn trong docs/accepted-findings.json (nhóm quyết giữ hay sửa lỗi cố ý).
3. Bỏ luật cổng 4443 (Notary đã bị Harbor bỏ), ghi rõ lệch so với đề.
4. Harbor tách project staging/release; K3s chỉ pull từ release.
5. Luật nftables lọc trong cùng VLAN, sinh từ vlan-lab/topology.py.
- Khó, để hướng phát triển: secret registry động (plugin Vault, chưa kiểm), Rekor tự host, SLSA L2. Không giải quyết bằng phần mềm: một máy, VLAN ảo.

## Việc khác còn treo
- onprem/docs/slides/ chưa commit (người dùng đã giao slide cho Claude khác).

## Bật lại
`wsl.exe -d Ubuntu-24.04 -u root -- systemctl enable --now securepipe-lab securepipe-pfsense securepipe-vlan securepipe-gui securepipe-rotate.timer`

---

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

## Task 3 — demo-gitleaks-ci.sh: DONE (MR pipeline #53, RESULT: PASS)
- Attempt 1 failed: FAKE_KEY generated via `tr | head` from /dev/urandom died of SIGPIPE (141) under pipefail. Fixed: python3/secrets, no pipes. (Also chmod +x needed after WSL restart.)
- Run after WSL cold restart (up.sh auto-unsealed Vault again): MR !4, MR pipeline #53 status failed; jobs gitleaks=failed, semgrep=skipped, trivy-fs=skipped, quality-gate=skipped; RESULT: PASS; cleanup closed MR !4, deleted branch demo/gitleaks-negtest locally + remotely (HTTP 204).
- Prereq pushed earlier (pipeline #52 green): gitleaks job now uses default exit code -> FAILS on leaks (old `--exit-code 0` could never fail). Clean tree verified locally first (exit 0, report `[]`).

## Next
- nothing - batch 9 complete (all 3 tasks DONE)




## Batch 10

### Task 1 - dev1 workspace: DONE (2026-11-06)
- Clone as dev1 (PAT via http.extraheader at clone time, NOT stored in remote URL) -> ~/dev1/securepipe-demo; http.sslCAInfo=lab CA set in the clone config; git identity dev1 <dev1@lab.local>.
- pre-commit 4.2.0 installed user-local in ~/.venvs/pre-commit (bootstrap: venv --without-pip + get-pip pip==25.2, host has no python3-venv/pip); symlinked ~/.local/bin/pre-commit. gitleaks 8.30.1 already at ~/.local/bin (on PATH via ~/.profile).
- Hook installed (.git/hooks/pre-commit). Selftest: fresh fake AKIA key commit BLOCKED (gitleaks aws-access-token, redacted output), normal commit PASSED, no blocked commit in history. 3/3 PASS.


### Task 2 - cluster GUIs: DONE (2026-11-06)
- helm 3.16.4 installed user-local (~/.local/bin, get.helm.sh tarball, sha256 verified).
- Headlamp chart 0.46.0 (ns headlamp, SA headlamp-sa), Policy Reporter chart 3.11.2 + UI (ns policy-reporter, kyvernoPlugin/metrics off). Image tags pinned by chart values AND deployments patched to image@digest (headlamp 8a0ef975..., policy-reporter 2b33409d..., policy-reporter-ui 6427624...) because the charts have no digest field. Install script: onprem/scripts/task2-gui-install.sh (idempotent).
- RBAC: ClusterRole securepipe-readonly (get/list/watch cluster-wide, incl. kyverno.io + wgpolicyk8s.io) + Role securepipe-app-edit (CRUD on workloads/services/configmaps in ns securepipe-app, no secrets/nodes). Headlamp token: static SA-token Secret -> ~/secrets/headlamp-token (600, never printed); verified Authorization works through Headlamp (200 on k8s API).
- onprem/demo/start-gui.sh: port-forwards 127.0.0.1-only - Headlamp 14466, Policy Reporter UI 18082 (svc port 8080), demo app 18080 (svc port 80). Detached with nohup+disown (plain background jobs died when the wrapper exited). Verified: all three URLs HTTP 200; app page {"app":"securepipe-demo","version":"1.0"} served through its Service.
- Gotchas hit: headlamp chart repo is kubernetes-sigs.github.io/headlamp (old URL 404); ghcr tags/list paginates (3.11.2 existed on page 2); service-account-token Secret needs the SA annotation at creation.


### Task 3 - reset-demo.sh: DONE (2026-11-06)
- onprem/demo/reset-demo.sh: closes open MRs, deletes demo/feature branches (remote + local worktrees), deletes bare/test pods in securepipe-app (keeps deployment-managed), deletes Harbor test repos (task*/demo*/test*; app kept) and task*-tagged artifacts, ensures the securepipe-app deployment runs the digest of the latest GREEN main pipeline (Harbor artifact tag == pipeline short sha; falls back to latest pushed digest), prints a readiness list (lab containers, harbor, vault seal, latest main pipeline, k3d node, app readiness, URLs).
- Idempotency proven: two consecutive runs, second pass all no-ops. Bugs hit and fixed during authoring: robot account is FORBIDDEN for repo listing (Harbor admin creds used, from ~/secrets/harbor-admin-password), double json.load on a consumed stream, f-string with escaped quotes.


### Task 4 - demo-gui-storyboard.md: DONE (2026-11-06)
- onprem/docs/demo-gui-storyboard.md: 8 scenes (VS Code pre-commit block, MR gate fail, reviewer1 approve+merge in private window, full main pipeline through deploy-securepipe, Harbor artifact signature/attestations, Vault transit key + gitlab-ci policy, Headlamp + app page via Service, unsigned image denied in Headlamp + Policy Reporter view). Each scene: exact URL/window, exact clicks, expected output, one spoken line. Includes preparation checklist, fallback table (all pointing to committed scripts/proofs), limitations (single machine, no network zones, no Rekor/Fulcio, port-forward-only GUIs, SigstoreBundle static key, no DefectDojo).
