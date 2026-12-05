# Demo 3 lỗi — cheat sheet (batch 13, đã kiểm chứng 2026-11-17)

Tổng duyệt lại 2026-12-06: case 2 chạy trọn PASS (pipeline #196–#200, MR !29/!30), case 1 và case 3 đúng như dưới. Tự động hóa case 2 (~25 phút): `python3 onprem/demo/rehearse-case2.py`.

Mọi thông điệp dưới đây là output THẬT đã chạy (bằng chứng: `onprem/docs/RUNLOG.md` batch 13, pipeline #114–#118, MR !12/!13). Điều hướng GUI chi tiết: `onprem/docs/demo-gui-storyboard.md`.

## Checklist chuẩn bị (trước giờ demo)
1. **Giữ 1 cửa sổ Ubuntu mở suốt buổi**. WSL tắt VM ~60s sau khi console cuối đóng → cả lab chết (đã thấy: GitLab 502 "GitLab is not responding").
2. `bash onprem/up.sh` nếu lab chưa chạy (tự unseal Vault, chờ k3d + Kyverno Ready).
3. `bash onprem/demo/demo-prep.sh` → reset demo, bật GUI, dev1 clone về main, in readiness + **image line cho case 3**. App phải trả `"version":"1.0"`.
4. Windows hosts: `127.0.0.1 gitlab.lab.local vault.lab.local harbor.lab.local defectdojo.lab.local`; CA mkcert đã trust trong Windows.
5. VS Code Remote-WSL mở folder `\\wsl$\Ubuntu-24.04\home\starfall\dev1\securepipe-demo` (clone dev1, hook sẵn).
6. GitLab: 2 profile đăng nhập sẵn **dev1** và **reviewer1** (mật khẩu: `~/secrets/gitlab-dev1-password`, `~/secrets/gitlab-reviewer1-password`).
7. Headlamp: token trong `~/secrets/headlamp-token` (không in ra màn hình).

Clone dev1 đã cấu hình tự ký commit (`onprem/scripts/signing-setup.py`); commit không ký sẽ fail job `commit-signature`.

## Case 1 — Secret lộ trong code (terminal VS Code của clone dev1)
**Lỗi:** commit chứa khóa AWS (giả, sinh ngẫu nhiên) bị chặn ngay tại máy dev.
**Lệnh theo thứ tự:**
```bash
KEY=$(python3 -c 'import secrets; print("AKIA"+"".join(secrets.choice("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567") for _ in range(16)))')
printf 'AWS_KEY = "%s"\n' "$KEY" > app/settings.py
git add app/settings.py
git commit -m test
```
**Hiện trên màn hình (thật, khóa đã được hook che):**
```
Gitleaks secret scan.....................................................Failed
- hook id: gitleaks
- exit code: 1
Finding:     AWS_KEY = "REDACTED
RuleID:      aws-access-token
File:        app/settings.py
Line:        1
WRN leaks found: 1
```
**Fix:** đưa khóa ra biến môi trường rồi commit lại:
```bash
printf 'import os\nAWS_KEY = os.environ["AWS_KEY"]\n' > app/settings.py
git add app/settings.py
git commit -m "dua khoa ra bien moi truong"
```
→ `Gitleaks secret scan.....................................................Passed`, commit được tạo.
**Dọn sau demo:** `git reset --hard origin/main` (xóa commit demo + file).
**Nói 1 câu:** "Khóa vừa lọt vào code là bị chặn ngay tại máy dev, chưa kịp lên server."

## Case 2 — Thư viện dính CVE (VS Code dev1 + trang GitLab dev1/reviewer1)
**Lỗi:** thêm `django==1.11.0` → quality gate FAIL, không merge được.
**VS Code (dev1):**
```bash
git fetch origin && git checkout -b demo/loi-thu-vien origin/main
echo 'django==1.11.0' >> requirements.txt
git add requirements.txt && git commit -m "demo: them django==1.11.0" && git push -u origin demo/loi-thu-vien
```
**GitLab (dev1):** mở link "create a merge request" trong output push (hoặc Code → Merge requests → New: source `demo/loi-thu-vien`, target `main`) → Create. Chờ MR pipeline: gitleaks/semgrep/trivy-fs xanh, **quality-gate đỏ**. Job quality-gate in (thật):
```
QUALITY GATE: FAIL — 4 vi pham
  - Trivy CVE-2019-14234 (django:1.11.0)
  - Trivy CVE-2019-19844 (django:1.11.0)
  - Trivy CVE-2020-7471 (django:1.11.0)
  - Trivy CVE-2025-64459 (django:1.11.0)
ERROR: Job failed: exit code 1
```
(MR pipeline chỉ chạy các job kiểm tra, gồm `commit-signature`; build/sbom/sign/deploy chỉ chạy ở main — gate là job cuối, fail là dừng.)
**Fix (VS Code):**
```bash
git checkout origin/main -- requirements.txt
sed -i 's/"version": "1.0"/"version": "xanh-la-47"/' app/app.py
git add requirements.txt app/app.py && git commit -m "fix: go django loi, doi version sang xanh-la-47" && git push
```
→ MR pipeline xanh lại (mọi job success).
**GitLab (reviewer1):** mở MR → **Approve** → **Merge** (tick "Delete source branch"). Chờ main pipeline đủ: kaniko-build → sbom-syft → cosign-sign → cosign-attest → cosign-verify → deploy-securepipe (thêm vault-jwt-proof, defectdojo-upload) đều xanh.
**Terminal:** `bash onprem/demo/start-gui.sh` (bắt buộc chạy lại sau deploy — port-forward cũ chết theo pod cũ) rồi `curl http://127.0.0.1:18080/` → thật: `{"app":"securepipe-demo","version":"xanh-la-47"}`.
**Proof digest (tùy chọn, đã kiểm chứng 4 nơi giống nhau):** log kaniko-build ("Pushed harbor...@sha256:..."), Harbor API artifact theo tag short-sha, `cosign verify --key onprem/k8s/cosign.pub --insecure-ignore-tlog harbor.lab.local/securepipe/app@<digest>`, imageID của pod (`docker exec k3d-securepipe-server-0 kubectl -n securepipe-app get pods -o custom-columns=...`). Lệnh đầy đủ: RUNLOG batch 13 PART 2d.
**Revert sau demo:** branch mới `demo/revert-version` từ main, sửa version về `1.0`, push → MR → reviewer1 approve+merge → chờ main pipeline xanh → `bash onprem/demo/reset-demo.sh` → chạy lại `start-gui.sh`, curl phải về `"version":"1.0"`.
**Nói 1 câu:** "Thư viện dính CVE Critical thì bị chặn ở cổng chất lượng, không merge được; sửa xong pipeline xanh, image được ký rồi tự deploy."

## Case 3 — Image lạ bị từ chối, image đã ký được nhận (Headlamp)
**Sự thật RBAC (đã kiểm chứng):** `kubectl auth can-i create pods -n securepipe-app --as=system:serviceaccount:headlamp:headlamp-sa` → `yes`. Headlamp SA ĐƯỢC tạo pod; thứ chặn là **Kyverno**.
**Clicks:** Headlamp `http://127.0.0.1:14466` → đăng nhập token → namespace `securepipe-app` → **Workloads → Pods → Create** → dán YAML.
**Bước 1 — dán `onprem/demo/case3-foreign.yaml`:**
```yaml
apiVersion: v1
kind: Pod
metadata:
  name: demo-nguon-la
  namespace: securepipe-app
spec:
  containers:
    - name: nginx
      image: docker.io/library/nginx:alpine
```
**Hiện trên màn hình (thật, từng chữ):**
```
admission webhook "validate.kyverno.svc-fail" denied the request:
resource Pod/securepipe-app/demo-nguon-la was blocked due to the following policies
restrict-image-registries-securepipe-app:
  only-harbor-securepipe-registry: 'validation failure: validation error: Only images from
  harbor.lab.local/securepipe/* are allowed in namespace securepipe-app.
  rule only-harbor-securepipe-registry failed at path /image/'
```
**Bước 2 — dán `onprem/demo/case3-signed.yaml`** (demo-prep.sh đã tự điền đúng image@digest của deployment hiện tại; KHÔNG gõ tay digest cũ). Pod `demo-da-ky` được tạo, sau ~20s: `1/1 Running` (thật: `demo-da-ky 1/1 Running 0 23s`). Image mặc định chạy `python app.py` nên pod tự Running, không cần command riêng.
**Dọn:** xóa cả 2 pod trong Headlamp (pod lạ không tồn tại vì bị chặn; chỉ cần xóa `demo-da-ky`).
**Nói 1 câu:** "Image chưa ký từ registry lạ thì Kubernetes từ chối ngay; image của pipeline đã ký cosign thì chạy bình thường."

## Cái gì có thể hỏng (error text ĐÃ thấy thật)
| Triệu chứng | Error thật | Xử lý |
|---|---|---|
| GitLab 502 ngay sau khi mở lab / WSL recycle | `GitLab is not responding`, nginx `502 Bad Gateway` | Giữ cửa sổ Ubuntu mở; `up.sh` rồi chờ ~1 phút warm-up; chạy lại `demo-prep.sh` |
| Hook không chạy nổi trong PATH tối thiểu | ``Executable `gitleaks` not found`` | `demo-prep.sh` tự thêm `export PATH="$HOME/.local/bin:$PATH"` vào `.git/hooks/pre-commit` của clone dev1 |
| curl 18080 rỗng sau deploy (exit 52) | `curl: (52) Empty reply from server` | Port-forward chết theo pod cũ → `bash onprem/demo/start-gui.sh` |
| Pipeline fail ở kaniko-build sau down/up | Vault 503 (Vault re-sealed) | `up.sh` tự unseal; retry job |
| Kyverno từ chối cả image đã ký | `sigstore bundle verification failed: no matching signatures found` | Policy phải `type: SigstoreBundle` + `cosignOCI11: true` (đã fix batch 7; chạy lại `onprem/scripts/task2-kyverno-setup.sh`) |
| Policy Reporter báo violation giả | log reports-controller `x509: certificate signed by unknown authority` | Chạy lại `onprem/scripts/task2-kyverno-setup.sh` (batch 11) rồi rollout-restart reports-controller |
| trivy-fs fail vì tải tool | `502` khi tải trivy từ GitHub (transient) | Retry job (batch 12, pipeline #61) |
| Nút Merge xám | MR pipeline chưa xanh / thiếu approve | Project bắt buộc pipeline success + reviewer1 approve |
| Headlamp/PolicyReporter/app mất sau khi WSL restart | port-forward không sống lại | `demo-prep.sh` (luôn chạy lại start-gui.sh) |

**Image line cho demo (đổi sau mỗi main pipeline — lấy từ output demo-prep.sh):** tại thời điểm batch 13 là `harbor.lab.local/securepipe/app@sha256:cccc877b55f995057ee0c3ba1a1b238cef5459990c8b39704bbe0a1d873e7729` (pipeline #118).