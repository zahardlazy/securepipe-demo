=====================================================================
 SecurePipe — Catching Vulnerabilities Before They Ship
 Capstone Project 1 (CMU-CS 450) — Nhóm C1NE.10 — Đại học Duy Tân
 Giảng viên hướng dẫn: ThS. Trần Bàn Thạch
 Thành viên: Mlô Tây Nguyên (trưởng nhóm), Trần Trung Thế,
             Đỗ Huy Phúc, Phạm Trung Hiếu
=====================================================================

0. NGUỒN MÃ
---------------------------------------------------------------------
GitHub : https://github.com/zahardlazy/securepipe-demo
Nhánh  : release/capstone-final

Hệ thống là một chuỗi bảo vệ cung ứng phần mềm chạy tại chỗ (on-prem):
commit -> quét -> build -> SBOM -> ký -> đẩy lên kho -> kiểm ở cửa cụm
máy chủ -> CHO CHẠY hoặc TỪ CHỐI.

LƯU Ý: app/app.py CỐ Ý có lỗ hổng (SQL injection, thư viện cũ) để công
cụ quét phát hiện. Không chạy ứng dụng này ở nơi công khai.
Mã nguồn không chứa khóa hay mật khẩu nào. Người cài đặt tự sinh ở thư
mục ~/secrets (nằm ngoài mã nguồn); khóa ký nằm trong Vault.

1. CẤU TRÚC THƯ MỤC
---------------------------------------------------------------------
app/, Dockerfile, requirements.txt   Ứng dụng demo (Flask)
.github/workflows/, .github/scripts/ Dây chuyền dự phòng trên GitHub Actions
infra/                               Terraform cho AWS ECS
docs/                                Kết quả quét, lỗi được chấp nhận
onprem/up.sh, down.sh                Bật / tắt toàn bộ lab
onprem/compose/                      nginx, GitLab, Runner, Vault, DefectDojo
onprem/sonarqube/                    SonarQube
onprem/certs/                        Tạo CA nội bộ và chứng chỉ TLS
onprem/ci/                           Pipeline GitLab (.gitlab-ci.yml)
onprem/k8s/                          Luật Kyverno và manifest Kubernetes
onprem/vault/                        Cấu hình và quyền của Vault
onprem/scripts/                      Script cài đặt, vận hành
onprem/pfsense/, vlan-lab/           Tường lửa pfSense và 3 VLAN
onprem/multihost/                    Thêm máy thứ 2 vào cụm
onprem/console/, portal/, monitoring/, dashboard/   Giao diện theo dõi
onprem/demo.sh, demo/, tests/        Kịch bản demo và kiểm thử
onprem/docs/                         Kiến trúc, kịch bản demo, nhật ký

2. CHẠY NHANH (chỉ ứng dụng demo, không cần lab)
---------------------------------------------------------------------
Cần Docker:
    docker build -t securepipe-app .
    docker run --rm -p 127.0.0.1:5000:5000 securepipe-app
Mở http://127.0.0.1:5000 . Dừng bằng Ctrl+C.

3. YÊU CẦU ĐỂ DỰNG ĐẦY ĐỦ LAB
---------------------------------------------------------------------
Phần cứng: máy 64-bit (amd64), dành cho Linux khoảng 24 GB RAM,
ổ đĩa trống khoảng 60 GB (ước lượng), có hỗ trợ ảo hóa.
Hệ điều hành: Windows 11 + WSL2 Ubuntu 24.04 (bật systemd).

Bật systemd và cấp RAM cho WSL:
    /etc/wsl.conf (trong Ubuntu):          [boot]
                                           systemd=true
    %UserProfile%\.wslconfig (Windows):    [wsl2]
                                           memory=24GB
Sau đó chạy "wsl --shutdown" trong PowerShell rồi mở lại Ubuntu.

Phần mềm trong Ubuntu:
  - Docker Engine + Docker Compose plugin
    (theo https://docs.docker.com/engine/install/ubuntu/)
  - git, curl, python3, jq, openssl
  - Đặt trong ~/.local/bin:
      mkcert 1.4.4, helm 3.16.4        (tải từ trang phát hành chính thức)
      k3d 5.9.0, kubectl 1.35.10       (cài bằng script ở bước 4.7)
      cosign 3.1.4, gitleaks 8.30.1, trivy   (để chạy demo/kiểm thử)
  - Tùy chọn: pre-commit, gh (GitHub CLI), aws CLI, terraform

Không cần tải sẵn GitLab, Harbor, Vault...: Docker tự tải khi chạy.

4. CÀI ĐẶT LẦN ĐẦU (chạy trong Ubuntu, theo đúng thứ tự)
---------------------------------------------------------------------
4.1 Lấy mã nguồn. Các script giả định mã nằm ở ~/securepipe-demo và
    KHÔNG đặt dưới /mnt/c. Nên clone từ GitHub để có đủ lịch sử git
    (bước quét Gitleaks trong pipeline dựa vào mã commit):

    git clone https://github.com/zahardlazy/securepipe-demo.git ~/securepipe-demo
    cd ~/securepipe-demo
    git switch release/capstone-final

    Một số script ghi cứng đường dẫn /home/starfall. Nếu tên người dùng
    Linux khác, sửa một lần bằng:
    grep -rl /home/starfall onprem | xargs sed -i "s#/home/starfall#$HOME#g"
    Các file systemd còn ghi tên user "starfall" (dòng User=), sửa tay
    nếu dùng bước 4.12.

4.2 Tên miền nội bộ. Thêm dòng sau vào /etc/hosts (Ubuntu, cần sudo) và
    vào C:\Windows\System32\drivers\etc\hosts (nếu mở bằng trình duyệt
    Windows, cần quyền Administrator):

    127.0.0.1 gitlab.lab.local vault.lab.local harbor.lab.local sonarqube.lab.local defectdojo.lab.local app.lab.local

4.3 Tạo CA nội bộ, chứng chỉ TLS và mạng Docker:

    mkdir -p ~/secrets && chmod 700 ~/secrets
    bash onprem/certs/make-certs.sh
    docker network create lab

    Để trình duyệt Windows tin chứng chỉ: chép file
    ~/lab-certs/lab-rootCA.pem sang Windows, rồi chạy PowerShell
    (Administrator):  certutil -addstore -f Root <đường dẫn file>

4.4 Tạo file biến môi trường onprem/.env (không đưa lên git):

    cd ~/securepipe-demo/onprem
    DOJO_PW=$(openssl rand -hex 16)
    cat > .env <<EOF
    DD_PG_PASSWORD=$(openssl rand -hex 16)
    DD_ADMIN_USER=admin
    DD_ADMIN_PASSWORD=$DOJO_PW
    DD_ADMIN_MAIL=admin@lab.local
    DD_SECRET_KEY=$(openssl rand -hex 32)
    DD_CREDENTIAL_AES_KEY=$(openssl rand -hex 16)
    EOF
    echo "$DOJO_PW" > ~/secrets/defectdojo-admin-password
    chmod 600 .env ~/secrets/defectdojo-admin-password

    (Khi chép đoạn trên, bỏ 4 khoảng trắng đầu dòng, đặc biệt là dòng EOF.)

4.5 Bật nginx, GitLab, Vault, rồi khởi tạo Vault và Harbor:

    docker compose --env-file .env -f compose/compose.yaml up -d edge gitlab vault
    bash scripts/task4-vault-setup.sh
        -> khởi tạo Vault, lưu khóa mở và root token vào ~/secrets,
           tạo khóa ký "cosign" (ecdsa-p256).
    bash scripts/task3-harbor-setup.sh
    bash scripts/task3-harbor-init.sh
        -> cài Harbor vào ~/harbor, tạo project "securepipe" và robot CI.
    Lưu ý: script cài Harbor tải bản mới nhất; lab của nhóm chạy 2.14.6.

4.6 GitLab (lần đầu khởi động mất 5-10 phút):

    Mật khẩu root:
      docker exec gitlab grep 'Password:' /etc/gitlab/initial_root_password
    Tạo nhóm, project và trỏ file pipeline:
      bash scripts/gitlab-project-setup.sh
    Trên https://gitlab.lab.local : Admin -> CI/CD -> Runners ->
    New instance runner (chọn chạy job không gắn tag), chép token glrt-
    vào file ~/secrets/gitlab-runner-token, rồi:
      bash scripts/register-runner.sh
      docker rm -f gitlab-runner
      docker compose --env-file .env -f compose/compose.yaml up -d
        -> đăng ký Runner, sau đó bật lại bằng Compose kèm DefectDojo.
    Cho phép Vault tin token của GitLab và nạp tài khoản Harbor:
      bash scripts/task1-vault-jwt-setup.sh

4.7 Cụm Kubernetes (K3s chạy trong Docker bằng k3d):

      bash scripts/task1-k3d-install.sh
      export PATH="$HOME/.local/bin:$PATH"

    Tạo file ~/secrets/registries.yaml để cụm kéo được image từ Harbor:

      mirrors:
        harbor.lab.local:
          endpoint:
            - "https://harbor.lab.local"
      configs:
        harbor.lab.local:
          auth:
            username: "robot$securepipe+ci"
            password: "<nội dung file ~/secrets/harbor-robot-securepipe-ci.secret>"
          tls:
            ca_file: /etc/ssl/certs/lab-rootCA.pem

    Rồi tạo cụm:
      chmod 600 ~/secrets/registries.yaml
      bash scripts/task1-k3d-cluster.sh
      bash scripts/task1-k3d-agents.sh

4.8 Kyverno (luật chặn image):

      kubectl apply --server-side -f https://github.com/kyverno/kyverno/releases/download/v1.19.2/install.yaml
      kubectl -n kyverno wait --for=condition=Available deploy --all --timeout=300s
      kubectl create namespace securepipe-app

    BẮT BUỘC: mã nguồn không kèm khóa. Lấy khóa công khai từ Vault vừa
    tạo rồi điền vào luật (hai lệnh, chạy trong thư mục onprem):

      docker exec -e VAULT_ADDR=http://127.0.0.1:8200 -e VAULT_TOKEN="$(cat ~/secrets/vault-root-token)" vault vault read -format=json transit/keys/cosign | python3 -c 'import json,sys; k=json.load(sys.stdin)["data"]["keys"]; print(k[max(k,key=int)]["public_key"],end="")' > k8s/cosign.pub

      python3 -c 'import re,pathlib; p=pathlib.Path("k8s/verify-securepipe-images.yaml"); k=pathlib.Path("k8s/cosign.pub").read_text().strip().splitlines(); p.write_text(re.sub(r"(?m)^( *)__COSIGN_PUBLIC_KEY__$", lambda m: "\n".join(m[1]+l for l in k), p.read_text()))'

    Rồi chạy:
      cd ~/securepipe-demo && bash onprem/scripts/task2-kyverno-setup.sh
      cd onprem

4.9 Quyền deploy ngắn hạn, quyền kéo image, SonarQube, DefectDojo:

      python3 scripts/vault-k8s-engine.py
      python3 scripts/app-pull-secret.py
      bash scripts/sonarqube-init.sh
      bash scripts/defectdojo-init.sh

4.10 Xoay vòng tài khoản Harbor của CI (chạy tay một lần):

      python3 scripts/rotate-credentials.py bootstrap
      python3 scripts/rotate-credentials.py

4.11 Ký commit và đẩy mã lên GitLab của lab:

      python3 scripts/signing-setup.py
      cd ~/securepipe-demo
      python3 onprem/scripts/signing-setup.py baseline $(git rev-parse HEAD)
      git remote add gitlab https://gitlab.lab.local/securepipe/securepipe-demo.git
      git config http.https://gitlab.lab.local/.sslCAInfo ~/lab-certs/lab-rootCA.pem
      bash onprem/scripts/gitlab-push.sh HEAD:main
      bash onprem/scripts/install-signed-push-hook.sh

    Trên GitLab: Settings -> Repository -> Protected branches: nhánh main
    chỉ Maintainer được merge, cấm force push; Settings -> Merge requests:
    bật "Pipelines must succeed". Từ đây mọi commit mới phải được ký SSH
    bằng khóa ~/secrets/lab-signing (maintainer) hoặc dev1-signing.
    Kịch bản demo cần thêm 2 tài khoản: dev1 (Developer) và reviewer1
    (Maintainer) trong nhóm securepipe, token của họ lưu ở
    ~/secrets/gitlab-dev1-pat và ~/secrets/gitlab-reviewer1-pat.

4.12 Tùy chọn - tự bật lab khi khởi động máy (chạy bằng root):

      bash onprem/systemd/install-lab.sh && systemctl enable securepipe-lab

5. BẬT, TẮT HẰNG NGÀY
---------------------------------------------------------------------
    cd ~/securepipe-demo/onprem
    ./up.sh       bật mọi dịch vụ, tự mở khóa Vault, đợi đến khi sẵn sàng
    ./down.sh     tắt mọi dịch vụ, giữ nguyên dữ liệu
    ./vault-unseal.sh   mở khóa Vault nếu cần

Địa chỉ: https://gitlab.lab.local , https://harbor.lab.local ,
https://vault.lab.local , https://sonarqube.lab.local ,
https://defectdojo.lab.local . Mật khẩu nằm trong ~/secrets và các file
.env trên máy.

WSL tự tắt khi đóng hết cửa sổ Ubuntu, vì vậy giữ một cửa sổ mở khi dùng.

6. CHẠY VÀ KIỂM TRA HỆ THỐNG
---------------------------------------------------------------------
6.1 Pipeline: mỗi lần merge vào main, GitLab chạy: kiểm chữ ký commit ->
    Gitleaks -> Semgrep + Trivy -> SonarQube -> cổng chất lượng ->
    DefectDojo -> Kaniko build -> Syft SBOM -> quét image -> Cosign ký và
    chứng thực -> kiểm lại -> deploy vào K3s -> kiểm token Vault.
    Merge request chỉ chạy đến cổng chất lượng.

6.2 Kiểm luật chặn image (kết quả mong đợi 6/6 đạt):
      bash onprem/demo/demo-kyverno.sh

6.3 Demo từng bước (cần tài khoản dev1, reviewer1 và console ở mục 7):
      onprem/demo.sh          xem danh sách bước
      onprem/demo.sh check    kiểm tra trước khi demo
    Chi tiết: onprem/docs/demo-script.md

6.4 Kiểm thử:
      bash onprem/tests/run_all.sh
    Một số kiểm thử VLAN và pfSense cần quyền root.

6.5 Hook chặn lộ mật khẩu trên máy lập trình viên:
      pip install pre-commit && pre-commit install

7. THÀNH PHẦN MỞ RỘNG (không bắt buộc cho luồng chính)
---------------------------------------------------------------------
Giao diện Headlamp + Policy Reporter:
    bash onprem/scripts/task2-gui-install.sh
    bash onprem/demo/start-gui.sh
Ingress cho ứng dụng (app.lab.local):
    bash onprem/scripts/ingress-setup.sh
Console vận hành  http://127.0.0.1:18095
    xem onprem/console/README.md ; bash onprem/console/start.sh
Grafana/Prometheus  http://localhost:3000
    bash onprem/monitoring/monitoring.sh up
Portal Red Hat Developer Hub  http://localhost:7007
    xem onprem/portal/README.md ; bash onprem/portal/portal.sh up
Cảnh báo khi image bị từ chối (root):
    bash onprem/systemd/install-alert.sh

VLAN 10/100/200 và pfSense CE (cần root, QEMU/KVM):
    - Tải Netgate Installer tại https://shop.netgate.com/products/netgate-installer
      (tài khoản miễn phí); bộ cài này không kèm trong mã nguồn.
    - SP_PFSENSE_SRC=<file> SP_PFSENSE_SHA256=<mã> bash onprem/pfsense/get-image.sh
    - onprem/pfsense/setup-root.sh , vm.sh , apply-config.sh ,
      vlan-services.sh ; đọc chú thích đầu mỗi file trước khi chạy.
    - bash onprem/systemd/install-vlan.sh để tự bật khi khởi động.

Máy thứ 2 làm worker (Windows 11 hoặc Linux):
    bash onprem/multihost/invite.sh   (hướng dẫn: onprem/docs/multihost.md)

Mở rộng lên AWS ECS (cần tài khoản AWS, có thể phát sinh phí):
    infra/ và onprem/aws/ là Terraform;
    onprem/scripts/aws-demo.sh up | deploy | fake | sleep | destroy | status
    GitHub Actions cần các biến repo: AWS_REGION, AWS_LAB_ACCOUNT_ID,
    AWS_DEPLOY_ROLE_ARN, AWS_GITHUB_OIDC_PROVIDER_ARN.

8. LỖI HAY GẶP
---------------------------------------------------------------------
- GitLab báo 502: đang khởi động, đợi thêm vài phút.
- Vault "sealed": chạy onprem/vault-unseal.sh .
- curl báo lỗi chứng chỉ: dùng --cacert ~/lab-certs/lab-rootCA.pem ,
  kiểm lại dòng hosts ở bước 4.2.
- Kyverno từ chối cả image của pipeline: khóa công khai trong luật chưa
  được điền hoặc chưa khớp khóa Vault (bước 4.8).
- Harbor không lên sau khi khởi động lại: chạy lại onprem/up.sh .

9. TÀI LIỆU KÈM THEO
---------------------------------------------------------------------
onprem/docs/architecture.md   Kiến trúc đã triển khai và các giới hạn
onprem/docs/demo-script.md    Kịch bản demo
onprem/docs/multihost.md      Triển khai 2 máy
onprem/docs/RUNLOG.md         Nhật ký từng bước đã làm và cách kiểm

Các bước ở mục 4 được tổng hợp từ script và nhật ký triển khai của nhóm;
khi cài trên máy mới, một số phiên bản tải về có thể khác bản nhóm dùng.
