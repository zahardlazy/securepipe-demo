# SecurePipe portal (GUI tổng)

Một trang cho cả hệ thống: **Red Hat Developer Hub 2.1** (bản Backstage của Red Hat) chạy bằng
[rhdh-local](https://github.com/redhat-developer/rhdh-local) gốc, không fork, không tự viết giao diện.
Thư mục này chỉ chứa cấu hình: danh sách plugin, app-config, catalog và template.

```bash
bash ~/securepipe-demo/onprem/portal/portal.sh up      # lần đầu tải plugin, ~3 phút
bash ~/securepipe-demo/onprem/portal/portal.sh status
bash ~/securepipe-demo/onprem/portal/portal.sh down    # dừng, giữ dữ liệu
```

Mở **http://localhost:7007** trên trình duyệt Windows, bấm **Sign In** và đăng nhập bằng tài khoản GitLab của lab. Phải dùng `localhost`:
mở bằng `127.0.0.1` thì CSP chặn script của plugin và các tab không hiện.

## Có gì, lấy từ đâu

| Phần | Ở đâu trong portal | Plugin (bản dựng chính thức) |
|---|---|---|
| Pipeline CI, merge request, người đóng góp | securepipe-demo → **Gitlab** | `immobiliarelabs/backstage-plugin-gitlab` 7.0.1 (rhdh-plugin-export-overlays) |
| SonarQube: smells, bugs, security rating, hotspots | securepipe-demo → **Scorecard** | RHDH Scorecard + module SonarQube (catalog RHDH 2.1) |
| Pod, deployment, replicaset, log, lỗi pod | securepipe-demo → **Deployment → Kubernetes / Topology** | `@backstage/plugin-kubernetes`, Topology (catalog RHDH 2.1) |
| Các máy trong cụm (máy 1, máy 2), Ready, IP, số pod | **Catalog → Resource → machine** | catalog file do join service ghi 30 s/lần |
| Thêm máy, kiểm tra máy 2 | **Self-service → Thêm máy vào lab / Kiểm tra máy 2** | scaffolder + `roadiehq http-request` gọi join service qua proxy |
| Tiến độ thêm máy | Chuông 🔔 / **Notifications** | notifications + signals (catalog RHDH 2.1) |
| Harbor, Vault, Kyverno, DefectDojo, GitLab Runner, K3s | **Catalog Graph**, trang **System securepipe** | thực thể catalog + link sang UI gốc (không có plugin RHDH chính thức cho Harbor/DefectDojo/Vault) |

## Đăng nhập và phân quyền

- Chỉ đăng nhập bằng GitLab. Không có Guest. Ứng dụng OAuth do `gitlab-oauth.sh` tạo một lần (scope `read_user`); client id và secret nằm ở `~/secrets/gitlab-oauth-portal-*` (600).
- User và nhóm `securepipe` được nhập từ GitLab mỗi 15 phút. Tài khoản GitLab khớp với user trong portal theo id số, không theo tên.

| Vai trò | Ai | Được làm |
|---|---|---|
| portal-admin | `root` | mọi thứ, gồm thêm máy và sửa vai trò (trang RBAC) |
| portal-operator | thành viên nhóm GitLab `securepipe` (`dev1`, `reviewer1`) | xem và chạy các thao tác, trừ thêm máy |
| portal-viewer | user GitLab khác | chỉ xem |

- Sửa quyền: `rbac/rbac-policy.csv` (tự nạp lại) và `permission.rbac` trong `app-config.local.yaml`.
- Join service kiểm tra chữ ký token của portal (`portal_identity.py`): chỉ nhận thao tác do portal chạy thay một user đã đăng nhập; gọi thẳng vào proxy bị từ chối. Ai chạy thao tác nào được ghi vào `~/.securepipe-join.log`.

## An toàn

- Portal chỉ mở `127.0.0.1:7007`; cổng Node inspector của upstream bị gỡ.
- Token K8s là ServiceAccount chỉ đọc `headlamp/headlamp-sa`. `k8s-portal-read.yaml` chỉ thêm quyền đọc limitranges, resourcequotas và metrics.
- Tin CA nội bộ và CA của K3s qua `NODE_EXTRA_CA_CERTS`. `NODE_TLS_REJECT_UNAUTHORIZED=1`, không dùng `skipTLSVerify`.
- Bí mật chỉ nằm trong `~/rhdh-local/.env` (600), do `setup.sh` ghi từ `~/secrets`, Vault (`kv/ci/sonarqube`) và `onprem/dashboard/.env`. Không bí mật nào được in ra hay commit.
- Join service (`multihost/nodes-ui/server.py`) nghe trên gateway của mạng `lab`. Mỗi request phải có `X-SecurePipe-Token` (`~/secrets/portal-join-token`); proxy của portal tự gắn token này.
- Tắt: trợ lý LLM, drawer quickstart, demo Quay, telemetry Segment.

## Files

- `compose.override.yaml`, `app-config.local.yaml`, `dynamic-plugins.override.yaml`: `setup.sh` chép vào đúng các chỗ mà README của rhdh-local dành cho override.
- `catalog/securepipe.yaml`: hệ thống, ứng dụng, pipeline và các dịch vụ. `catalog/add-machine.template.yaml`: 2 template.
- `catalog/generated/machines.yaml`: do join service ghi, không commit.

## Thao tác trong Self-service

Mỗi template là một thao tác thật trên lab. Trang task của RHDH hiện từng bước theo thời gian thực;
phía sau, `lab_actions.py` chạy script trong `onprem/demo/` hoặc gọi GitLab, Harbor, Vault, DefectDojo, K3s
rồi trả về bảng markdown. Thứ tự dùng khi demo: `onprem/docs/demo-script.md`.

| Template | Làm gì |
|---|---|
| Chạy pipeline CI/CD | pipeline mới trên main, mỗi job là một bước, cuối cùng là digest + Harbor + pod |
| Triển khai image lên K3s | tạo pod với image nhập vào; Kyverno cho qua hoặc chặn; pod thử bị xóa ngay |
| Xác minh image | cosign verify + verify-attestation (khóa Vault) cho image nhập vào |
| Kiểm thử chính sách triển khai | `demo/demo-kyverno.sh`, 6 loại image |
| Tổng quan bảo mật | Vault (khóa, policy, JWT role), DefectDojo, Kyverno |
| Kiểm tra hook Gitleaks / CI chặn secret / quy trình merge request | `demo/demo-gitleaks-precommit.sh`, `demo-gitleaks-ci.sh`, `demo-mr-flow.sh` |
