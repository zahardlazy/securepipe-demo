# SecurePipe portal (GUI tổng)

Một trang cho cả hệ thống: **Red Hat Developer Hub 2.1** (bản Backstage của Red Hat) chạy bằng
[rhdh-local](https://github.com/redhat-developer/rhdh-local) gốc, không fork, không tự viết giao diện.
Thư mục này chỉ chứa cấu hình: danh sách plugin, app-config, catalog và template.

```bash
bash ~/securepipe-demo/onprem/portal/portal.sh up      # lần đầu tải plugin, ~3 phút
bash ~/securepipe-demo/onprem/portal/portal.sh status
bash ~/securepipe-demo/onprem/portal/portal.sh down    # dừng, giữ dữ liệu
```

Mở **http://localhost:7007** trên trình duyệt Windows và bấm **Enter** (Guest). Phải dùng `localhost`:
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

## Demo (Self-service → các ô "Cảnh …")

Mỗi cảnh demo là một template. Bấm **Create** là trang task của RHDH hiện từng bước theo thời gian thực;
phía sau, `lab_actions.py` chạy script trong `onprem/demo/` hoặc đọc API thật (GitLab, Harbor, Vault,
DefectDojo, K3s) rồi trả về bảng markdown. Kịch bản đầy đủ: `onprem/docs/demo-script.md`.

| Template | Chạy gì | Thời gian |
|---|---|---|
| Cảnh 1 · Secret bị chặn ngay lúc commit | `demo/demo-gitleaks-precommit.sh` | ~2 s |
| Cảnh 1b · Secret lọt hook vẫn bị CI chặn | `demo/demo-gitleaks-ci.sh` | ~3' |
| Cảnh 2–3 · MR: chỉ quét + gate, main được bảo vệ | `demo/demo-mr-flow.sh` | ~4' |
| Cảnh 4 · Chạy pipeline đầy đủ | pipeline mới trên main, mỗi job một bước | ~6' |
| Cảnh 5–6 · Bằng chứng | `demo/demo-verify.sh` + Harbor referrers, Vault, DefectDojo, Kyverno | ~10 s |
| Cảnh 7–8 · ALLOW / DENY | `demo/demo-kyverno.sh` (6 case), mỗi case một bước | ~1' |
