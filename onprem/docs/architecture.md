# SecurePipe on-prem — kiến trúc đã triển khai

Cập nhật 2026-12-06. Chạy trên MỘT máy Windows 11 + WSL2 (Ubuntu 24.04, ~24 GB RAM).
Mục 6 là phần chưa đạt so với đề (C1NE10.docx) — đọc trước khi demo.

## 0. Trước và sau SecurePipe

Trước (mô hình truyền thống nêu trong đề, KHÔNG dựng trong lab):

```mermaid
flowchart TB
    DEV0["Máy dev .50<br/>token lưu cứng, không kiểm commit"] --> SCM0["Git + CI cũ 192.168.1.10<br/>hardcoded secret, quyền root"]
    SCM0 -->|push image| REG0["Docker Registry v2 .40:5000<br/>HTTP, không quét, không kiểm chữ ký"]
    REG0 -->|pull| K0["Kubernetes .100<br/>không admission, chạy mọi image"]
```

Sau: sơ đồ ở mục 1.

| Tiêu chí | Chưa có SecurePipe | Có SecurePipe (trong lab này) |
|---|---|---|
| Lộ secret | phát hiện sau khi đã lộ | Gitleaks chặn ở pre-commit, quét lại toàn lịch sử trong CI |
| Lỗ hổng code/thư viện | test tay, hoặc lộ ra khi chạy thật | Semgrep, Trivy, SonarQube trong CI; quality gate chặn build |
| Nguồn gốc commit | không kiểm | server từ chối commit không ký đẩy lên `main`; job `commit-signature` fail pipeline ở nhánh khác |
| Toàn vẹn artifact | image có thể bị sửa/tráo | ký Cosign theo digest, SBOM + provenance + tóm tắt quét |
| Kiểm soát lúc chạy | chạy mọi image | Kyverno từ chối image lạ, chưa ký, thiếu bằng chứng, còn CVE Critical |
| Phát hiện và xử lý | chậm, thủ công | thấy ngay trong pipeline; tổng hợp ở SonarQube, DefectDojo, Policy Reporter (chưa đo MTTD/MTTR) |
| Tài nguyên và chi phí | không tốn máy cho an ninh | license 0 đồng, nhưng cả lab chiếm khoảng 12 GB RAM trên máy này |
| Vận hành | đơn giản | phải hiểu DevSecOps, Vault, policy Kyverno |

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
    DEV -->|80, 443 ingress| FW
    CI -->|6443| FW
    FW --> K
    K -->|443 pull, kiểm chữ ký| FW --> HB
    CI -.->|cùng VLAN, không qua firewall| VA
    CI -.-> SQ
    CI -.-> HB
```

Nguồn sự thật của mạng: `vlan-lab/topology.py`; cấu hình pfSense sinh từ nó
(`pfsense/gen-config.py`). Container giữ nguyên Docker network `lab` và có thêm
card `spv0` trên VLAN (`pfsense/vlan-services.sh`).

## 1b. Hai máy

Production mở rộng sang máy thứ 2 qua đường hầm WireGuard. Đường hầm chỉ mang VLAN 200, máy 2 là node `sp-node-m2` ở 192.168.20.104. Thêm máy 2 bằng một lệnh `multihost/add-node.sh`. Chi tiết, số đo và giới hạn: [multihost.md](multihost.md).

## 2. Pipeline (GitLab lab)

gitleaks → semgrep + trivy fs → SonarQube quality gate → quality gate →
DefectDojo → Kaniko build → Syft SBOM → Trivy image → cosign sign + attest
(khóa transit trong Vault) → cosign verify → deploy theo digest → kiểm tra Vault JWT.

Merge request chỉ chạy tới quality gate; build/ký/deploy chạy trên `main`.

Trước tất cả là `commit-signature`: mọi commit sau mốc `SIGNING_BASELINE` phải ký
SSH bằng khóa có trong biến `ALLOWED_SIGNERS`. Merge do GitLab tạo (không ký) chỉ
được nhận khi cây file đúng bằng kết quả merge tự động của hai cha. Kiểm sống
2026-12-05: MR chứa commit không ký bị fail (pipeline 186), commit đã ký qua (187).

Phía server, Gitaly `pre-receive` hook riêng cho project
(`scripts/install-signed-push-hook.sh`) áp cùng luật cho mọi lần đẩy lên `main`.
Kiểm sống 2026-12-06: commit không ký bị `pre-receive hook declined`, commit đã ký
được nhận, merge của reviewer1 được nhận.

`cosign attest` gắn ba chứng thực: SBOM CycloneDX, SLSA provenance và tóm tắt
Trivy (`attestations/vuln-summary/v1`). Kyverno đòi đủ ba và `critical = 0`.

Job container nằm trên Docker network `lab` nhưng tên `harbor`, `vault`,
`sonarqube`, `defectdojo.lab.local` và `k3d-securepipe-serverlb` trỏ vào bộ chuyển
tiếp trong namespace của runner (`pfsense/front/ci.conf`), nên các luồng đó đi ra
từ 192.168.10.15. Pod gọi Harbor qua 192.168.10.40 (CoreDNS `coredns-custom`), đi
qua pfSense.

Ứng dụng mở ra ngoài bằng Traefik trên 3 worker (hostPort 80/443), tên
`app.lab.local`. Từ namespace `sp-dev` (VLAN 10): clone và push commit đã ký lên
GitLab được, mở app qua ingress được, Vault/Harbor/K3s API bị chặn
(`scripts/dev-vlan-flow.sh`).

## 2b. Cảnh báo khi DENY

`securepipe-deny-alert.timer` (60 giây) đọc sự kiện `PolicyViolation` / `Resource
Blocked` của Kyverno và mở issue GitLab nhãn `admission-deny`, mỗi policy + tài
nguyên một issue (`scripts/deny-alert.py`). Kiểm sống 2026-12-06: bị chặn 03:02:48,
issue mở 03:03:57. Chưa có kênh chat/email.

## 3. Secret và khóa

| Thứ | Cách cấp | Thời hạn |
|---|---|---|
| Token Vault của CI | JWT `id_token` của GitLab, role `gitlab-ci` | 15 phút |
| Mật khẩu Harbor của CI | 2 robot `ci-blue`/`ci-green` luân phiên, ghi vào `kv/data/ci/harbor` (`securepipe-rotate.timer`, 7,5 phút) | chết trong 15 phút khi timer chạy |
| Khóa ký | transit `cosign` trong Vault, không xuất private key | - |
| Public key trong Kyverno | ghim trong policy, cùng timer đối soát lại với Vault | lệch tối đa 7,5 phút |
| Token deploy vào K3s | Vault Kubernetes secrets engine, role `ci-deployer` (`scripts/vault-k8s-engine.py`) | 15 phút |
| Khóa ký commit | SSH, `~/secrets/dev1-signing` và `lab-signing`; public key trong `ALLOWED_SIGNERS` (`scripts/signing-setup.py`) | - |
| Pull secret của app | robot chỉ-pull (`scripts/app-pull-secret.py`) | 90 ngày |

Token deploy là secret động thật. Mật khẩu registry thì vẫn là xoay vòng: nếu
timer dừng, secret đang công bố vẫn sống (robot đặt `duration=-1`).

## 4. Bằng chứng / cách kiểm

```bash
wsl.exe -d Ubuntu-24.04 -u starfall -- bash /home/starfall/securepipe-demo/onprem/tests/run_all.sh
```
```bash
wsl.exe -d Ubuntu-24.04 -u root -- bash /home/starfall/securepipe-demo/onprem/tests/test_vlan_services.sh
```

- Pipeline 185 trên `main` GitLab lab (2026-12-05): 15/15 job success.
- `demo/demo-kyverno.sh`: 6/6 (`docs/task3-kyverno-proof.txt`), gồm image đã ký nhưng
  còn CVE Critical và image đã ký nhưng thiếu tóm tắt quét đều bị DENY.
- `test_pfsense_policy.py` (root, services tách ra): 638 probe, 14 nối được, 624 bị chặn, 0 lệch.
- `test_vlan_services.sh` 26 PASS, `test_pfsense_vm.sh` 9 PASS, `test_vlan_fabric.sh` rc=0.
- `test_signature_gate.sh` 5 PASS; `test_credential_rotation.py` PASS.
- IDE: `.vscode/extensions.json` gợi ý Semgrep và các linter bảo mật.
- AWS: `docs/aws-fallback-proof.txt`.

## 5. Khởi động lại

systemd: `securepipe-lab` → `securepipe-pfsense` → `securepipe-vlan`, `securepipe-gui`,
`securepipe-rotate.timer`, `securepipe-deny-alert.timer`. Đã kiểm qua một lần WSL tắt đột ngột ngày 2026-12-04:
tất cả tự lên lại. Cài lại sau khi sửa script (root): `onprem/systemd/install-vlan.sh`.

## 6. Chưa đạt / giới hạn

- Một máy duy nhất: không HA; VLAN là ảo (bridge 802.1Q), không có switch vật lý.
- Lưu lượng cùng VLAN không đi qua pfSense (gồm CI tới Vault/Harbor/SonarQube).
- Docker network cũ vẫn còn, nên phân vùng không phải biên cô lập tuyệt đối.
- Harbor không chặn được pull image chưa ký hoặc dính CVE (bật content trust thì chặn luôn image đã ký); chặn ở CI và Kyverno.
- Cổng 4443 không có dịch vụ nghe.
- Kyverno dùng public key ghim, không tra Vault trực tiếp lúc admission.
- Robot Harbor tĩnh `ci` cũ vẫn tồn tại (test immutability và script demo còn dùng).
- Không có Rekor/Fulcio (ký bằng Vault, verify bỏ tlog).
- GitLab CE không có push rule: hook server chỉ bảo vệ `main`; nhánh khác vẫn nhận commit không ký và bị chặn ở pipeline.
- Tóm tắt quét trong attestation là kết quả tại lúc build; CVE công bố sau đó chỉ bị bắt ở lần build kế tiếp.
- 5 mục trong `docs/accepted-findings.json` là lỗi cài sẵn để demo, được chấp nhận tiếp tới 2027-01-15.
- Provenance tự tạo, chưa đạt quá SLSA L1.
- AWS fallback: hạ tầng dựng bằng Terraform từ máy này; GitHub Actions (OIDC) chỉ redeploy digest đã ghim.
- AWS: bước kiểm chữ ký (Lambda gắn vào dịch vụ ECS) chỉ bảo vệ dịch vụ này; người có quyền quản trị tài khoản AWS gỡ được nó.
- AWS: workflow GitHub vẫn báo xanh khi ECS từ chối image và quay về bản cũ; `aws-demo.sh` tự kiểm tra trạng thái cuối, workflow thì không.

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

Không cần đăng nhập: `aws-demo.sh` dùng khóa riêng `securepipe-key` trong `~/.aws/credentials` (user IAM `securepipe-lab-operator`, tạo bởi `onprem/aws/operator`). Quyền của user này: chỉ các dịch vụ của lab ở vùng ap-southeast-2 (ECS, ECR, ELB, Lambda, Logs, KMS, Secrets Manager, phần mạng EC2, không tạo được máy EC2) và chỉ các role IAM tên `securepipe-lab-*`. Tạo lại hoặc đổi khóa: `onprem/aws/operator/make-key.sh` (cần một phiên `aws login --profile securepipe` đúng lần đó). Không có khóa thì script tự dùng phiên `aws login` như cũ.

```bash
wsl.exe -d Ubuntu-24.04 -u starfall -- bash /home/starfall/securepipe-demo/onprem/scripts/aws-demo.sh up
```

`up` chờ một người duyệt môi trường `production` trên GitHub (trang Actions). Sau đó:

| Lệnh | Việc |
|---|---|
| `deploy` | đưa đúng image đang chạy on-prem lên AWS, kèm 4 bằng chứng |
| `fake` | thử triển khai một image không ký; ECS phải từ chối và quay về bản cũ |
| `hook` | cài hoặc cập nhật bước kiểm chữ ký |

Bước kiểm nằm ở `onprem/aws/admission`: trước khi khởi động bản mới, ECS gọi một hàm Lambda (stage `PRE_SCALE_UP`), hàm này kiểm chữ ký, SBOM, provenance và tóm tắt quét bằng đúng public key mà Kyverno dùng. Lỗi bất kỳ cũng là từ chối.

Xong demo thì đổi `up` thành `sleep`; xóa hẳn: `destroy`; xem trạng thái và credit: `status`.
ALB chỉ mở cho IP public của máy lúc chạy `up`. Tài khoản gói FREE, hết hạn 2027-06-04.
