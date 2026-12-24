# Kế hoạch triển khai server + máy con (đã chốt và làm xong, 2026-12-10)

## Tiêu chí và kết quả

| Tiêu chí | Kết quả |
|---|---|
| Máy con: dán đúng 1 dòng, không quay lại máy 1 | Đạt: Windows (PowerShell admin) hoặc Linux (terminal có sudo) |
| Không cần biết IP | Đạt: máy 1 dò mạng LAN và nhận máy mới bằng mã mời một lần (HMAC trên host key SSH) |
| Ổn định | Máy 2 thật: join và verify 5/5 nhiều lần, tự phục hồi sau khi mất đường hầm. Linux mới tinh (container sạch): join trong 53 s, cách ly và MTU đạt |
| Một GUI tổng, không tự viết | Red Hat Developer Hub 2.1 (Backstage) qua rhdh-local gốc + plugin chính thức (`onprem/portal/README.md`) |

## Công cụ đã xem và lý do chọn

| Công cụ | Lấy gì | Không dùng vì |
|---|---|---|
| Rancher (lệnh đăng ký có tab Linux/Windows, ca-checksum) | Mẫu "một dòng, ghim checksum" | Cần cả Rancher server (vài GB RAM) |
| MicroK8s `add-node` / `join` | Mẫu mã mời một lần | Khác distro (lab dùng K3s) |
| k3sup (đẩy cài qua SSH) | Mẫu "máy 1 SSH sang máy con" = cách đang dùng | Không tự dò máy |
| KubeEdge / OpenYurt | — | Cần máy con gọi được về server; ở đây máy 1 phải gọi ra (WSL NAT) |
| Sidero Omni | — | Giấy phép BSL, chỉ Talos |
| Headlamp plugin | — | Chỉ có K8s; không bao được GitLab, Sonar, template thêm máy |
| Homepage (gethomepage) | — | Ngoài K8s/GitLab ra chỉ có link |
| **Backstage / Red Hat Developer Hub** | **GUI tổng**: catalog, plugin GitLab, SonarQube (Scorecard), Kubernetes, Topology, scaffolder template, thông báo | Chọn. Tốn RAM thêm ~0,6 GB (giới hạn 2 GB) |

## Thiết kế

1. **Máy con.** `join-windows.ps1` cài WSL và Ubuntu, dùng mirrored networking và mở firewall. `join-linux.sh` dùng được apt/dnf, ufw/firewalld. Cả hai chỉ mở SSH, thêm khóa của máy 1 và ghi "hello" có HMAC.
2. **Máy 1.** `find-node.sh` dò LAN và kiểm HMAC. `add-node.sh` dựng WireGuard (wireguard-go trên WSL), VXLAN VLAN 200 MTU 1370, k3s agent có checksum, token một lần, cách ly qua pfSense. `verify-node.sh` chạy 5 kiểm tra.
3. **GUI.** Template "Thêm máy vào lab" của portal gọi join service, hiện dòng cần dán, báo tiến độ ở chuông. Danh sách máy nằm trong catalog.

## Vận hành

```bash
bash ~/securepipe-demo/onprem/portal/portal.sh up
```
Sau đó: http://localhost:7007 → Self-service → Thêm máy vào lab → chọn hệ điều hành → dán dòng hiện ra trên máy mới.
