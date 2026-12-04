# SecurePipe on-prem — kiến trúc đã triển khai

Cập nhật 2026-12-04. Chạy trên MỘT máy Windows 11 + WSL2 (Ubuntu 24.04, ~24 GB RAM).
Mục 6 là phần chưa đạt so với đề (C1NE10.docx) — đọc trước khi demo.

## 1. Sơ đồ

```mermaid
flowchart LR
    subgraph V10["VLAN 10 Dev 192.168.1.0/24"]
        DEV["dev .50 (network namespace sp-dev)"]
    end
    FW["pfSense CE 2.9.2 (VM QEMU/KVM)<br/>trunk 802.1Q, default deny"]
    subgraph V100["VLAN 100 Security Infra 192.168.10.0/24"]
        GL["GitLab .10"]
        CI["Runner .15"]
        VA["Vault .20:8200"]
        SQ["SonarQube .30:9000<br/>DefectDojo .30/.31:8080"]
        HB["Harbor .40:443"]
    end
    subgraph V200["VLAN 200 Prod 192.168.20.0/24"]
        K["K3s .100:6443 + workers .101-.103<br/>Kyverno Enforce"]
    end
    DEV -->|22, 443| FW --> GL
    CI -->|6443| FW
    FW --> K
    K -->|443 pull| FW --> HB
    CI -.->|cùng VLAN, không qua firewall| VA
    CI -.-> SQ
    CI -.-> HB
```

Nguồn sự thật của mạng: `vlan-lab/topology.py`; cấu hình pfSense sinh từ nó
(`pfsense/gen-config.py`). Container giữ nguyên Docker network `lab` và có thêm
card `spv0` trên VLAN (`pfsense/vlan-services.sh`).

## 2. Pipeline (GitLab lab)

gitleaks → semgrep + trivy fs → SonarQube quality gate → quality gate →
DefectDojo → Kaniko build → Syft SBOM → Trivy image → cosign sign + attest
(khóa transit trong Vault) → cosign verify → deploy theo digest → kiểm tra Vault JWT.

Merge request chỉ chạy tới quality gate; build/ký/deploy chạy trên `main`.

Job container nằm trên Docker network `lab`; tên `harbor.lab.local` và
`k3d-securepipe-serverlb` trỏ vào bộ chuyển tiếp trong namespace của runner
(`pfsense/front/ci.conf`), nên push image và deploy đi ra từ 192.168.10.15.

## 3. Secret và khóa

| Thứ | Cách cấp | Thời hạn |
|---|---|---|
| Token Vault của CI | JWT `id_token` của GitLab, role `gitlab-ci` | 15 phút |
| Mật khẩu Harbor của CI | 2 robot `ci-blue`/`ci-green` luân phiên, ghi vào `kv/data/ci/harbor` (`securepipe-rotate.timer`, 7,5 phút) | chết trong 15 phút khi timer chạy |
| Khóa ký | transit `cosign` trong Vault, không xuất private key | - |
| Public key trong Kyverno | ghim trong policy, cùng timer đối soát lại với Vault | lệch tối đa 7,5 phút |
| Pull secret của app | robot chỉ-pull (`scripts/app-pull-secret.py`) | 90 ngày |

Đây là xoay vòng, không phải Vault dynamic secrets engine. Nếu timer dừng, secret
đang công bố vẫn sống (robot đặt `duration=-1`).

## 4. Bằng chứng / cách kiểm

```bash
wsl.exe -d Ubuntu-24.04 -u starfall -- bash /home/starfall/securepipe-demo/onprem/tests/run_all.sh
```
```bash
wsl.exe -d Ubuntu-24.04 -u root -- bash /home/starfall/securepipe-demo/onprem/tests/test_vlan_services.sh
```

- Pipeline 182 trên `main` GitLab lab (2026-12-04): 14/14 job success, gồm SonarQube và deploy.
- `run_all.sh` không root: rc=0, 33 dòng PASS; các test cần root bị SKIP.
- `test_pfsense_policy.py` (root, khi chưa gắn service, chạy lại 2026-12-04): 638 probe, 0 lệch so với topology.
- `test_vlan_services.sh`: 26 PASS (dev bị chặn tới Vault/Harbor/K3s; pull image qua VLAN 200→100).
- `test_credential_rotation.py`: secret cũ bị Harbor từ chối sau 2 vòng; public key bị sửa được khôi phục.
- AWS: `docs/aws-fallback-proof.txt`.

## 5. Khởi động lại

systemd: `securepipe-lab` → `securepipe-pfsense` → `securepipe-vlan`, `securepipe-gui`,
`securepipe-rotate.timer`. Đã kiểm qua một lần WSL tắt đột ngột ngày 2026-12-04:
tất cả tự lên lại. Cài lại sau khi sửa script (root): `onprem/systemd/install-vlan.sh`.

## 6. Chưa đạt / giới hạn

- Một máy duy nhất: không HA; VLAN là ảo (bridge 802.1Q), không có switch vật lý.
- Lưu lượng cùng VLAN không đi qua pfSense.
- Pod (gồm Kyverno) vẫn đi Docker network; job CI gọi Vault/SonarQube/DefectDojo qua `edge` trên Docker network, không qua VLAN.
- Docker network cũ vẫn còn, nên phân vùng không phải biên cô lập tuyệt đối.
- Harbor không chặn được pull image chưa ký (bật content trust thì chặn luôn image đã ký); chặn ở Kyverno.
- Cổng 4443 không có dịch vụ nghe.
- Kyverno dùng public key ghim, không tra Vault trực tiếp lúc admission.
- Robot Harbor tĩnh `ci` cũ vẫn tồn tại (test immutability và script demo còn dùng).
- Không có Rekor/Fulcio (ký bằng Vault, verify bỏ tlog).
- GitLab CE không ép được mọi commit phải ký.
- AWS fallback: hạ tầng dựng bằng Terraform từ máy này; GitHub Actions (OIDC) chỉ redeploy digest đã ghim.
- `kyverno-reports-controller` nâng limit 768Mi bằng lệnh trực tiếp, chưa nằm trong helm values.

## 7. Chi phí theo hạng mục demo

| Hạng mục | Chi phí |
|---|---|
| GitLab CE + Runner, Vault, SonarQube Community, DefectDojo, Harbor, K3s, Kyverno, Headlamp, Policy Reporter | 0 đồng license (bản cộng đồng) |
| pfSense CE | đơn hàng Netgate $0 |
| VLAN, TLS (mkcert) | 0 |
| Phần cứng | 1 PC có sẵn (điện) |
| AWS fallback, một lần apply → verify → destroy | ước tính < US$0.10, chưa đối chiếu hóa đơn |
| AWS nếu bỏ chạy cả tháng (ALB + Fargate 0.25 vCPU + IPv4 + KMS + Secrets) | ước tính thô US$45–55/tháng theo giá niêm yết nhớ được, chưa kiểm lại |
| AWS chế độ ngủ (KMS + secret + ECR) | ước tính ~US$1,5/tháng, chưa đối chiếu hóa đơn |
| KMS key còn chờ xóa (2026-12-11) | không tính phí trong thời gian chờ xóa |

## 8. AWS: bật khi cần

```bash
wsl.exe -d Ubuntu-24.04 -u starfall -- /home/starfall/.local/bin/aws login --profile securepipe
```
```bash
wsl.exe -d Ubuntu-24.04 -u starfall -- bash /home/starfall/securepipe-demo/onprem/scripts/aws-demo.sh up
```

Xong demo thì đổi `up` thành `sleep`; xóa hẳn: `destroy`; xem trạng thái và credit: `status`.
ALB chỉ mở cho IP public của máy lúc chạy `up`. Tài khoản gói FREE, hết hạn 2027-06-04.
