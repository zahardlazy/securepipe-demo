# SecurePipe — Kịch bản demo 8-10 phút (cho giảng viên)

Nguyên tắc: đi bằng **GUI** (không đọc code/log), mỗi cảnh có "câu nói" sẵn.
Toàn bộ lệnh dự phòng nằm cuối bài. Chuẩn bị 20 phút trước: xem
`demo-gui-storyboard.md` (preparation checklist 7 bước — up.sh, reset-demo.sh,
start-gui.sh, tab trình duyệt, đăng nhập, VS Code WSL, tab dự phòng).

## Bảng thời gian

| # | Cảnh | Thời gian | URL |
|---|---|---|---|
| 1 | Gitleaks chặn secret tại commit | 1' | VS Code (WSL remote, clone dev1) |
| 2 | MR pipeline đỏ tại quality-gate | 1.5' | https://gitlab.lab.local |
| 3 | Reviewer duyệt + merge (main protected) | 1.5' | https://gitlab.lab.local (cửa sổ ẩn danh) |
| 4 | Pipeline đầy đủ: build→SBOM→sign→verify→deploy | 2' | GitLab CI/CD → Pipelines |
| 5 | Harbor: chữ ký + SBOM + provenance theo digest | 1' | https://harbor.lab.local |
| 6 | Vault: transit key + policy least-privilege | 1' | https://vault.lab.local |
| 7 | Headlamp + app đang chạy đúng digest | 1' | http://127.0.0.1:14466 |
| 8 | Ảnh KHÔNG ký bị DENY + DefectDojo + Policy Reporter | 1.5' | Headlamp → https://defectdojo.lab.local → :18082 |

## Chi tiết từng cảnh + câu nói

**Cảnh 1 — Shift-left (VS Code, dev1).** Sửa `requirements.txt` thêm 1 dòng; tạo
`leak.txt` chứa fake AWS key (lệnh có sẵn trong storyboard); `git commit` →
Gitleaks chặn, `[REDACTED]`. Xoá file, commit lại → pass.
*Nói: "Secret chưa kịp rời máy đã bị chặn — không cần đợi CI."*

**Cảnh 2 — Gate.** dev1 push nhánh, tạo MR có pattern vulnerable → pipeline MR chỉ
chạy gitleaks/semgrep/trivy/quality-gate; gate ĐỎ, không có stage build.
*Nói: "CRITICAL ngoài baseline chặn trước khi có bất kỳ build hay ký nào."*

**Cảnh 3 — Phân quyền.** Cửa sổ ẩn danh login reviewer1 → Approve → Merge (chỉ
enable khi pipeline xanh). dev1 push thẳng main = bị từ chối (protected).
*Nói: "Hai người, hai vai trò; main được bảo vệ."*

**Cảnh 4 — Pipeline đầy đủ.** Mở pipeline của merge commit trên main, đi từ trên
xuống: gitleaks → semgrep → trivy → quality-gate → **defectdojo-upload** →
kaniko-build → sbom-syft → cosign-sign → cosign-attest → cosign-verify →
**deploy-securepipe** (DEPLOY-OK: pod imageID == digest pipeline).
*Nói: "Ký bằng khóa nằm trong Vault — CI không giữ key nào, token 15 phút."*

**Cảnh 5 — Harbor.** Project securepipe → repo app → artifact tag = merge SHA →
thấy digest + signature + 2 attestations (cyclonedx, slsaprovenance1).
*Nói: "Cùng digest này được ký và attest — chữ ký nằm trong OCI referrers."*

**Cảnh 6 — Vault UI.** Sign/Verify → key `cosign` (ecdsa-p256, versions, không có
raw key). Policies → `gitlab-ci`: transit sign/verify + KV harbor/cluster/defectdojo + token K3s động 15 phút.
*Nói: "Đây là TOÀN BỘ quyền của CI — least privilege."*

**Cảnh 7 — Headlamp.** Login bằng token (file ~/secrets/headlamp-token) → ns
securepipe-app → Deployment → Pod → image `harbor.lab.local/securepipe/app@sha256:…`
TRÙNG digest cảnh 4-5, 1/1 Ready. Mở http://127.0.0.1:18080 → app trả JSON.
*Nói: "GUI chỉ đọc — RBAC giới hạn."*

**Cảnh 8 — Zero Trust khi deploy.** Trong Headlamp: Create pod trong securepipe-app
với ảnh KHÔNG ký `harbor.lab.local/securepipe/demo-unsigned:latest` (đã push từ
checklist) → bị TỪ CHỒI: `sigstore bundle verification failed: no matching
signatures found`. Chuyển tab **DefectDojo** (`https://defectdojo.lab.local`,
login admin): product SecurePipe → findings từ pipeline (Semgrep/Trivy, dedup).
Chuyển tab **Policy Reporter** (`:18082`): PolicyReports của ns, lý do DENY.
*Nói: "Kể cả tạo từ GUI cũng không vượt được admission — và mọi vi phạm được ghi lại."*

## Kết (30 giây)
Tóm tắt 5 lớp rào: commit hook → CI gate → ký số (Vault) → verify theo digest
(Kyverno Enforce) → dashboard (DefectDojo + Policy Reporter). Giới hạn nói thẳng:
1 máy, VLAN ảo, không Rekor/Fulcio (SLSA L1), lưu lượng cùng VLAN không qua
pfSense, mật khẩu registry là xoay vòng chứ không phải secret động.

## Cảnh thêm nếu còn giờ (2026-12-05)

- **Commit không ký:** MR chứa commit không ký → job `commit-signature` đỏ, log in
  `UNSIGNED or untrusted: <sha>`.
- **Ký nhưng còn CVE Critical:** `bash onprem/demo/demo-kyverno.sh`, case 5 và 6 DENY.
- **Cảnh báo DENY:** sau cảnh DENY chờ khoảng 1 phút, mở GitLab → Issues, nhãn
  `admission-deny`. Đóng issue cũ trước buổi bảo vệ để thấy issue mới hiện ra.
- **Server chặn commit không ký:** đẩy thẳng một commit không ký lên `main` → GitLab
  trả `pre-receive hook declined`, log in `UNSIGNED or untrusted: <sha>`.
- **Dev ở VLAN 10** (root): `wsl.exe -d Ubuntu-24.04 -u root -- bash /home/starfall/securepipe-demo/onprem/scripts/dev-vlan-flow.sh`.

## Lệnh dự phòng (nếu một phần live trục trặc)

| Hỏng | Chạy |
|---|---|
| Hook (cảnh 1) | `cd ~/dev1/securepipe-demo && pre-commit run --all-files` |
| MR/gate (cảnh 2-3) | `bash onprem/demo/demo-mr-flow.sh` (PASS, tự dọn) |
| Pipeline (cảnh 4) | trang pipeline lịch sử (#59, #60) vẫn xanh trong GitLab |
| Harbor (cảnh 5) | log job cosign-verify trong pipeline |
| Vault (cảnh 6) | `curl -s --cacert ~/lab-certs/lab-rootCA.pem https://vault.lab.local/v1/sys/health` |
| Headlamp/app (cảnh 7) | `kubectl -n securepipe-app get pods` + `curl 127.0.0.1:18080` |
| DENY (cảnh 8) | `bash onprem/demo/demo-kyverno.sh` → **6/6 PASS** + `onprem/docs/task3-kyverno-proof.txt` |

## Sau khi WSL/máy khởi động lại (bắt buộc trước demo)
1. `wsl -d Ubuntu-24.04 -- bash -lc "cd ~/securepipe-demo/onprem && ./up.sh"` — phải
   kết thúc `lab stack is up and healthy` (tự unseal Vault).
2. Nếu Harbor 502: chờ 1-2 phút rồi chạy lại up.sh (harbor-core khởi động chậm).
3. Nếu Policy Reporter còn fail cũ: `kubectl -n kyverno rollout restart
   deployment/kyverno-reports-controller` (quét lại sau ~2 phút, fail về 0).
4. Kiểm tra 3 URL GUI: 14466 / 18082 / 18080 và padlock trên 2 site https.
5. Nếu unit đang tắt: `up.sh` chỉ bật lab; VLAN/pfSense cần
   `wsl.exe -d Ubuntu-24.04 -u root -- systemctl start securepipe-vlan securepipe-gui securepipe-rotate.timer`.
6. Giữ một cửa sổ Ubuntu mở trong suốt buổi demo (WSL tự tắt khi không còn cửa sổ —
   từng làm sập Harbor giữa chừng).
