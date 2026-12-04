# SecurePipe on-prem — Kiến trúc đã triển khai (architecture.md)

Trạng thái: **đã cài đặt và chạy xanh** trên MỘT máy Windows 11 + WSL2 (Ubuntu 24.04,
~24 GB RAM). Mọi thứ đều chạy trong Docker / k3d trên Docker network `lab`; chỉ có
container `edge` public port 443/80 ra host. Tài liệu này mô tả đúng những gì
đang chạy và demo được; các khác biệt/giới hạn so với proposal được liệt kê ở mục 4.

## 1. Sơ đồ logic (như đã cài)

```mermaid
flowchart LR
    subgraph Client["Máy dev (Windows 11 + WSL2)"]
        DEV["dev1 — VS Code Remote WSL<br/>pre-commit: Gitleaks"]
        BR["Trình duyệt (GitLab / Harbor / Vault /<br/>DefectDojo / Headlamp / Policy Reporter)"]
    end

    subgraph Host["1 host WSL2 — Docker network `lab` (TLS: mkcert local CA qua edge)"]
        EDGE["edge (nginx)<br/>443/80 — duy nhất 1 service public port<br/>gitlab|vault|harbor|defectdojo.lab.local"]
        GL["GitLab CE 19.5.3<br/>SCM + CI + protected main + MR"]
        RUNNER["gitlab-runner<br/>(Docker executor)"]
        VAULT["HashiCorp Vault 2.2.1<br/>transit key cosign (ecdsa-p256)<br/>JWT auth role gitlab-ci (TTL 15m)<br/>KV: harbor / kubeconfig / defectdojo"]
        HARBOR["Harbor 2.14<br/>project securepipe + robot CI"]
        DD["DefectDojo 3.5.0<br/>product SecurePipe / engagement gitlab-ci"]
        K3D["k3d cluster 'securepipe' (K3s v1.35)<br/>1 control-plane + 3 agents"]
        KY["Kyverno 1.19.2 (Enforce)<br/>verifyImages (SigstoreBundle, cosignOCI11)<br/>restrict-image-registries<br/>reports-controller + lab CA"]
        HL["Headlamp 0.46.0 (RBAC readonly+edit)<br/>Policy Reporter 3.11.2"]
        APP["securepipe-app<br/>(image ký bởi pipeline, deploy theo digest)"]
    end

    DEV -->|"1. commit (Gitleaks chặn secret)"| DEV
    DEV -->|"2. git push HTTPS"| GL
    GL -->|"3. trigger"| RUNNER
    RUNNER -->|"4. JWT → ephemeral token 15m"| VAULT
    RUNNER -->|"5a. upload findings (SARIF/JSON)"| DD
    RUNNER -->|"5b. quality-gate (chặn CRITICAL)"| GL
    RUNNER -->|"6-7. build (Kaniko) + SBOM (Syft)<br/>cosign sign/attest qua Vault transit"| VAULT
    RUNNER -->|"8. push image@digest + chữ ký + attestations"| HARBOR
    RUNNER -->|"9. kubectl deploy manifest (kubeconfig từ Vault)"| K3D
    APP -.->|"10-11. fetch signature/attestation; verify với public key pin trong policy"| HARBOR
    KY -->|"12. ALLOW / DENY"| APP
    K3D --> APP
    KY --> HL
    BR --> EDGE
    DEV --> EDGE
    EDGE --> GL
    EDGE --> VAULT
    EDGE --> HARBOR
    EDGE --> DD
```

## 2. LUỒNG DỮ LIỆU TRƯỚC / SAU (QUAN TRỌNG 1 & 2 trong C1NE10.docx)

**TRƯỚC (không có supply-chain security):** dev push thẳng → build wherever →
registry không ký → K8s chạy mọi image ai đó đưa vào. Không có rào chặn secret,
không có SAST/SCA bắt buộc, không có chữ ký, không có policy khi deploy.

```mermaid
flowchart LR
    A["Dev workstation"] -->|"git push (secret có thể lọt)"| B["Git/GitLab"]
    B --> C["Build không kiểm tra"]
    C -->|"push image bất kỳ"| D["Registry"]
    D -->|"deploy image không xác minh"| E["K8s / Cloud"]
    F["Attacker: image giả mạo / tag repoint"] -.->|chèn| D
```

**SAU (SecurePipe):** mỗi mũi tên đi qua một rào chặn: Gitleaks (commit) →
Semgrep/Trivy + quality-gate (CI) → chữ ký Cosign bằng khóa trong Vault (artifact) →
Kyverno verifyImages Enforce + restrict-registry (runtime) → Policy Reporter/DefectDojo
(quan sát). Chi tiết 12 luồng: bảng ở mục 3.

## 3. 12 luồng dữ liệu (C1NE10.docx ↔ thực tế đã cài)

| # | Luồng (docx) | Thực tế đã cài | Bằng chứng demo |
|---|---|---|---|
| 1 | Dev → commit, Gitleaks local | pre-commit 4.2.0 + gitleaks 8.30.1 (clone của dev1) | Scene 1: commit `AKIA…` bị CHẶN |
| 2-3 | Dev → GitLab → Runner | HTTPS, dev1 Developer / reviewer1 Maintainer, main protected, MR pipeline | Scene 2-3 |
| 4 | Runner → Vault JWT → cred 15m | JWT auth role `gitlab-ci` (ref main, TTL 15m), KV robot Harbor | job `vault-jwt-proof`, Vault UI |
| 5 | Runner → scan reports / dashboard | **DefectDojo 3.5.0**: job `defectdojo-upload` (Semgrep JSON + Trivy JSON, close_old_findings, dedup) — SonarQube BỎ (Semgrep đã cover SAST, theo AGENTS.md) | dashboard https://defectdojo.lab.local |
| 6-7 | Cosign ký qua Vault | cosign 3.1.4 `--key hashivault://cosign` (transit ecdsa-p256), attest SBOM CycloneDX + provenance SLSA L1 | pipeline graph xanh |
| 8 | Push artifact vào Harbor | image@digest + signature + 2 attestations (OCI referrers) | Harbor UI, Scene 5 |
| 9-12 | Deploy → K8s verify → ALLOW/DENY | k3d + Kyverno 1.19.2 Enforce: `verifyImages` (SigstoreBundle/cosignOCI11, public key export từ Vault và pin trong policy) + `restrict-image-registries`; deploy job assert imageID == digest | demo-kyverno 4/4 PASS; Headlamp Scene 7-8 |

## 4. Đã cài / chưa cài (nói thẳng)

**Đã cài (đều demo được):** mkcert local CA + edge TLS; GitLab CE 19.5.3 + Runner;
Vault 2.2.1 (transit cosign, JWT auth, KV); Harbor 2.14 (robot CI); pipeline GitLab
(pins: gitleaks 8.30.1, semgrep 1.181.0, trivy 0.76.1, kaniko 1.24.0, syft 1.55.0,
cosign 3.1.4, kubectl 1.35.10); quality gate (docs/accepted-findings.json);
k3d (K3s v1.35, 1 control-plane + 3 agents) + Kyverno 1.19.2 Enforce; deploy stage; Headlamp + Policy Reporter;
**DefectDojo 3.5.0**; GUI demo 8 cảnh; RBAC chia quyền đọc/sửa.

**Chưa cài / cố ý bỏ (giới hạn — nói khi demo):**
- **SonarQube**: bỏ theo quyết định thiết kế (Semgrep đã là SAST; tránh trùng lặp).
- **Rekor/Fulcio (Sigstore keyless)**: không dùng — mạng lab không tin được bởi
  Sigstore công khai; ký bằng Vault transit, `--insecure-ignore-tlog` khi verify.
  Hệ quả: SLSA **Level 1** (không có transparency log).
- **DefectDojo** không nối SSO; token CI nằm trong Vault KV (không phải dynamic credential).
- **Harbor policy**: chưa bật được tag immutability/content trust/Trivy adapter; hiện enforcement là CI Trivy + Kyverno. Robot CI vẫn `duration=-1`.
- **Signed commit**: đã có branch proof `security/signed-commit-proof` và GitLab xác minh PGP `verified`; GitLab CE không expose push-rule API để buộc mọi commit phải ký.
- **VLAN 10/100/200, pfSense, DMZ**: chỉ có trên sơ đồ — 1 host duy nhất.
- **AWS/GitHub pipeline** (`.github/workflows`, `infra/`): pipeline dự phòng giữ
  nguyên, KHÔNG đụng theo AGENTS.md; demo chính là on-prem.
- k3d single-control-plane (1 server + 3 agents, không HA control-plane); port-forward cục bộ (127.0.0.1) cho GUI thay vì ingress.

## 5. Bảng so sánh ưu / nhược trước và sau SecurePipe

| | TRƯỚC | SAU SecurePipe |
|---|---|---|
| Secret lộ vào git | phát hiện khi đã lịch sử | chặn NGAY tại commit (Gitleaks hook) |
| Lỗ hổng code/deps | biết khi nào audit | chặn trước build: quality-gate fail CRITICAL/ERROR ngoài baseline ⇒ không build, không ký |
| Artifact | ai cũng push được, tag đổi được | runtime chỉ nhận image có chữ ký/attestation hợp lệ; tag repoint ⇒ DENY |
| Khóa ký | key file lòng vòng | khóa không bao giờ rời Vault; CI chỉ xin token 15 phút |
| Runtime | chạy mọi image | chỉ image từ `harbor.lab.local/securepipe/*` CÓ chữ ký + attestations hợp lệ (Enforce, DENY có message) |
| Quan sát | log rời rạc | Policy Reporter (K8s) + DefectDojo (SAST/SCA) — một chỗ cho reviewer |
| Nhược điểm | — | 1 máy (không HA control-plane); không tlog (SLSA L1); Kyverno 1.19 ClusterPolicy API deprecated (migrate CE later); GUI local port-forward |

## 6. Cách tái lập (reproducible)

```
wsl -d Ubuntu-24.04 -- bash -lc "cd ~/securepipe-demo/onprem && ./up.sh"      # stack + k3d + unseal
wsl -d Ubuntu-24.04 -- bash -lc "~/securepipe-demo/onprem/scripts/defectdojo-init.sh"  # idempotent
wsl -d Ubuntu-24.04 -- bash -lc "cd ~/securepipe-demo && bash onprem/demo/demo-kyverno.sh"  # 4/4 PASS
# git push lên gitlab main -> pipeline đầy đủ (dojo-upload -> build -> sign -> deploy)
```

Chi tiết từng bước: `onprem/docs/RUNLOG.md` (batch 1-12). Kịch bản đứng lớp:
`onprem/docs/demo-script.md` + `onprem/docs/demo-gui-storyboard.md`.
