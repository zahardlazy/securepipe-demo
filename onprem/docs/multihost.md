# Triển khai trên 2 máy (server + node nhỏ)

Mục tiêu: lab không còn bị giới hạn ở một máy.

- **Máy 1** (server) chạy toàn bộ dịch vụ bảo mật và pfSense.
- **Máy 2** (node nhỏ) chỉ chạy production.
- Máy 2 được thêm vào bằng một lệnh, nối qua wifi hoặc dây, không cần switch quản lý.

## Trạng thái kiểm tra (đọc trước)

| Hạng mục | Đã chạy thật | Chưa chạy |
|---|---|---|
| Máy 2 | Container Ubuntu 24.04 **làm mới hoàn toàn** (chưa có k3s, chưa có gói nào), trên mạng riêng 172.30.0.0/24, dùng chung kernel với máy 1 | Máy Windows thứ hai thật, WSL `mirrored` trên máy 2 |
| Kết nối | Nhánh `add-node.sh docker` | Nhánh `add-node.sh ssh` (ghim host key, SSH qua wifi) |
| Mạng | Đường hầm, VLAN 200, pfSense, MTU 1500 qua hầm | Wifi thật, hotspot |
| Khởi động lại | Máy 1: `link-server.sh reup` và `securepipe-link.service`. Máy 2: `node.sh up-net` khôi phục `/etc/hosts` và sysctl | Unit systemd `securepipe-node.service` trên máy 2 thật (container thử không có systemd), WSL máy 2 tự tắt khi rảnh |
| Bảo mật | Token join một lần (đã xóa sau khi join, agent vẫn khởi động lại được), tường lửa đường hầm, chặn dải mạng trùng | Thử tấn công từ máy 2 |

Mọi con số dưới đây đo trên container thử, không phải trên máy thật.

## Vai trò từng máy

| Máy | Vai trò | Chạy gì | RAM (đo trong container thử) |
|---|---|---|---|
| Máy 1 (server) | VLAN 10/100/200, pfSense | GitLab, Runner, Vault, Harbor, SonarQube, DefectDojo, K3s control plane + 3 worker, Kyverno | khoảng 11 GB |
| Máy 2 (node) | Chỉ VLAN 200 (Prod) | k3s agent + containerd, không cần Docker | khoảng 160 MB, chưa tính pod app |

Tên gọi: node máy 2 là `sp-node-m2` trong Kubernetes và `k3s-worker-m2` trong `vlan-lab/topology.py`, địa chỉ 192.168.20.104.

## Sơ đồ

```mermaid
flowchart LR
  subgraph M1["Máy 1 – server"]
    PF["pfSense<br/>192.168.1.1 / 192.168.10.1 / 192.168.20.1"]
    SW["sp-br-trunk<br/>switch 802.1Q (VLAN 10/100/200)"]
    SEC["VLAN 100: GitLab 192.168.10.10, Runner .15, Vault .20,<br/>SonarQube/DefectDojo .30, Harbor 192.168.10.40"]
    K3S["VLAN 200: K3s control 192.168.20.100, worker .101-.103<br/>(Kyverno chạy ở đây)"]
    WG1["sp-wg0 10.77.0.1"]
    VX1["sp-vx200 (cổng trunk, chỉ VLAN 200)"]
    PF --- SW
    SW --- SEC
    SW --- K3S
    SW --- VX1 --- WG1
  end
  subgraph M2["Máy 2 – node nhỏ"]
    WG2["sp-wg0 10.77.0.2"]
    VX2["sp-vx200"]
    BR2["sp-br-trunk (chỉ VLAN 200)"]
    N2["k3s agent sp-node-m2<br/>192.168.20.104 (taint m2)"]
    WG2 --- VX2 --- BR2 --- N2
  end
  WG1 <-. "WireGuard, UDP 51820<br/>wifi hoặc dây, mã hóa" .-> WG2
```

- **Đường hầm:** máy 1 chủ động gọi sang máy 2 bằng WireGuard. Máy 1 nằm sau NAT của WSL nên không cần mở cổng nào trên máy 1.
- **VLAN 200:** trong đường hầm có một cổng VXLAN gắn vào switch 802.1Q của máy 1, và cổng này chỉ mang VLAN 200. Máy 2 không thấy VLAN 10 hay VLAN 100 ở lớp 2.
- **Ra khỏi VLAN 200:** máy 2 chỉ đi tới Harbor:443, và phải qua pfSense `192.168.20.1`. Luật sinh ra từ `topology.py`. Internet và SSH của máy 2 vẫn đi bằng mạng LAN của nó, không qua lab.
- **Tường lửa đường hầm:** hai đầu chỉ nhận VXLAN và ICMP qua `sp-wg0`. Mọi TCP đi qua hầm bị bỏ ngay ở bảng `raw`, nên máy 2 không gọi được dịch vụ trên host máy 1, kể cả cổng Docker publish như `10.77.0.1:443`. VXLAN (UDP 4789) đến từ mạng khác cũng bị bỏ.
- **Kyverno:** là webhook của API server, chạy trên các node của máy 1. Mọi pod tạo qua API đều bị kiểm, dù được xếp lên node nào. Vì vậy image chưa ký không thể **được triển khai** lên máy 2 qua Kubernetes.
- **Taint:** máy 2 mang taint `securepipe.lab/machine=m2:NoSchedule`. Chỉ pod nào khai báo chấp nhận mới chạy ở đây. Kyverno và các pod hệ thống ở lại máy 1, nên máy 2 rớt mạng cũng không làm cả cluster mất admission.

## Các bước

Mỗi bước ghi rõ **máy / shell / user**. Đường dẫn tính từ thư mục repo `~/securepipe-demo` trên máy 1.

### Điều kiện

- **Máy 1:**
  - Lab đang chạy: `systemctl is-active securepipe-lab securepipe-vlan` trả về `active` hai lần.
  - Có `~/lab-certs/lab-rootCA.pem`, `~/secrets/registries.yaml` và `~/.local/bin/kubectl`.
  - Gọi được `wsl.exe` từ trong WSL.
  - `add-node.sh` tự kiểm các điều kiện này và dừng kèm thông báo nếu thiếu.
- **Máy 2:**
  - Windows 11 (22H2 trở lên, WSL 2.0.9 trở lên), hoặc Linux Ubuntu/Debian có apt và systemd.
  - CPU **amd64**.
  - RAM trống tối thiểu khoảng 2 GB. `memory=6GB` ở bước 2 để dư chỗ cho pod app.
- **Mạng:**
  - Hai máy cùng một mạng và gọi được nhau.
  - Mạng của máy 2 **không được** dùng các dải 192.168.1.0/24, 192.168.10.0/24, 192.168.20.0/24 hay 10.77.0.0/30. `node.sh` dừng nếu trùng.
  - Router nhà thường phát dải 192.168.1.x. Nếu trùng, đổi dải DHCP của router (ví dụ 192.168.50.x) hoặc dùng hotspot điện thoại.
  - Nên đặt IP cố định (DHCP reservation) cho máy 2, vì máy 1 lưu IP này để tự nối lại.

### Bước 1. Máy 1, bash trong WSL, user lab: tạo khóa SSH

```bash
[ -f ~/.ssh/securepipe_node2 ] || ssh-keygen -t ed25519 -N '' -f ~/.ssh/securepipe_node2
cat ~/.ssh/securepipe_node2.pub
```

### Bước 2. Máy 2 (khoảng 10–15 phút, chưa đo trên máy thật)

1. PowerShell (Run as Administrator):
   ```powershell
   wsl --install -d Ubuntu-24.04
   ```
   Khởi động lại Windows nếu được hỏi, rồi mở Ubuntu để tạo user.
2. Tạo `C:\Users\<user>\.wslconfig` với nội dung dưới, rồi chạy `wsl --shutdown` và mở lại Ubuntu:
   ```
   [wsl2]
   networkingMode=mirrored
   memory=6GB
   ```
   `mirrored` giúp WSL nhận gói đến cổng của Windows.
3. Mở cổng cho WSL. GUID `40E0AC32-…` là mã cố định của WSL trong Hyper-V firewall:
   ```powershell
   New-NetFirewallHyperVRule -Name SSH-WSL -DisplayName "SSH WSL" -Direction Inbound -VMCreatorId '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}' -Protocol TCP -LocalPorts 22
   ```
   ```powershell
   New-NetFirewallHyperVRule -Name WG-WSL -DisplayName "WireGuard WSL" -Direction Inbound -VMCreatorId '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}' -Protocol UDP -LocalPorts 51820
   ```
   Nếu Windows đã bật OpenSSH Server (dịch vụ `sshd`) thì cổng 22 bị chiếm. Tắt dịch vụ đó trước.
4. Trong Ubuntu của máy 2, cài SSH:
   ```bash
   sudo apt update && sudo apt install -y openssh-server && sudo systemctl enable --now ssh
   ```
   Thêm khóa của máy 1 vào tài khoản root. Dán nội dung đã in ở bước 1 vào chỗ `<…>`:
   ```bash
   sudo mkdir -p /root/.ssh && echo '<nội dung ~/.ssh/securepipe_node2.pub của máy 1>' | sudo tee -a /root/.ssh/authorized_keys
   ```
   Lấy dấu vân tay host key để ghim ở bước 4:
   ```bash
   sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
   ```
5. Lấy IP của máy 2: chạy `ipconfig` trên Windows, xem dòng IPv4 của card wifi. Đây là `<IP máy 2>`.

Nếu máy 2 là Linux thật: bỏ bước 1–3, mở ufw cho 22/tcp và 51820/udp, rồi làm bước 4–5.

### Bước 3. Máy 1, bash trong WSL: nạp luật pfSense (một lần, hoặc khi topology đổi)

```bash
wsl.exe -d Ubuntu-24.04 -u root -- bash ~/securepipe-demo/onprem/pfsense/apply-config.sh --dry-run
```
```bash
wsl.exe -d Ubuntu-24.04 -u root -- bash ~/securepipe-demo/onprem/pfsense/apply-config.sh
```
Bản `--dry-run` phải liệt kê 3 luật mới cho machine 2. Nếu thiếu bước này, `add-node.sh` dừng ngay ở phần kiểm điều kiện.

### Bước 4. Máy 1, bash trong WSL, user lab: thêm máy 2

```bash
cd ~/securepipe-demo && HOSTKEY=SHA256:<dấu vân tay ở bước 2.4> bash onprem/multihost/add-node.sh ssh root@<IP máy 2>
```

`HOSTKEY` chỉ cần ở lần đầu. Sau đó host key được ghim trong `~/.ssh/securepipe_known_hosts`. Tùy chọn khác:
- `ENDPOINT=<ip>`: địa chỉ đường hầm, nếu khác địa chỉ SSH.
- `NODE_NAME`: tên node, mặc định `sp-node-m2`.
- `KUBECTL`: đường dẫn kubectl.

Lệnh này làm và thay đổi những thứ sau:

| Nơi | Thay đổi |
|---|---|
| Máy 1 | Tạo bootstrap token một lần (TTL 30 phút, **xóa ngay khi node Ready**). Token server không bao giờ rời máy 1. |
| Máy 1 (root) | Interface `sp-wg0`, `sp-vx200`. Chain iptables `SP-WG-IN`, luật FORWARD và `raw`. `/var/lib/securepipe-multihost`. Unit `securepipe-link.service` (chỉ nhánh ssh). |
| Máy 2 (root) | Cài gói apt: `wireguard-tools iproute2 curl iptables python3 iputils-ping procps ca-certificates`. |
| Máy 2 | Interface `sp-wg0`, `sp-vx200`, `sp-br-trunk`, `sp-t-node`/`sp-v200`, route tới 192.168.1.0/24 và 192.168.10.0/24 qua pfSense, iptables như máy 1. |
| Máy 2 | Thêm CA của lab vào kho tin cậy hệ thống, `/etc/rancher/k3s/registries.yaml` (tài khoản kéo image Harbor), dòng `harbor.lab.local` trong `/etc/hosts`. |
| Máy 2 | Trên WSL: `generateHosts=false` trong `/etc/wsl.conf`. `fs.inotify.max_user_instances=1024`. |
| Máy 2 | `/usr/local/bin/k3s`: tải từ GitHub release. Kiểm sha256 chỉ phát hiện file tải hỏng, không xác thực nhà phát hành. Nếu đã có đúng phiên bản thì không tải lại. |
| Máy 2 | Unit `securepipe-node.service`, `securepipe-node-routes.timer`. Node có label `securepipe.lab/machine=m2` và taint tương ứng. |

Thư mục tạm `/root/securepipe-node` trên máy 2 luôn bị xóa khi lệnh kết thúc, kể cả khi lỗi.

### Bước 5. Máy 1: kiểm tra

```bash
cd ~/securepipe-demo && bash onprem/multihost/verify-node.sh
```
Kết quả phải là `5 PASS / 0 FAIL`.

Lệnh này cần dữ liệu demo của lab:
- deployment `securepipe-app`;
- secret `harbor-pull`;
- các image `task3-unsigned:test` và `app:task3-repoint` trong Harbor.

## Kết quả đã chạy (2026-12-10, container thử làm mới hoàn toàn)

Lệnh: `bash onprem/multihost/add-node.sh docker sp-m2sim 172.30.0.2`, rồi `verify-node.sh`. Log nguyên văn (đã bỏ dòng cảnh báo `debconf` của apt):

```
[add-node   0s] preflight OK; connected to sp-m2sim (tunnel endpoint 172.30.0.2)
[add-node   1s] bundle copied (node.sh, one-time join token pay90g, lab CA, registry config)
[add-node  20s] WireGuard keys exchanged
[link] tunnel up: 10.77.0.1 <-> 10.77.0.2 (172.30.0.2)
    [node] VLAN 200 reachable: 192.168.20.104 -> pfSense 192.168.20.1
    [node] WSL: generateHosts=false set in /etc/wsl.conf
    [node] k3s v1.35.5+k3s1 downloaded (checksum verified)
    [node] k3s agent started as sp-node-m2 (taint securepipe.lab/machine=m2:NoSchedule)
[add-node  23s] waiting for sp-node-m2 to be Ready (up to 300 s; the first join downloads k3s, 75 MB)
NAME         STATUS   ROLES    AGE   VERSION        INTERNAL-IP      EXTERNAL-IP   OS-IMAGE             KERNEL-VERSION                      CONTAINER-RUNTIME
sp-node-m2   Ready    <none>   2s    v1.35.5+k3s1   192.168.20.104   <none>        Ubuntu 24.04.5 LTS   6.18.54.1-microsoft-standard-WSL2   containerd://2.2.3-k3s1
[add-node  29s] join token deleted on the server
[add-node  29s] isolation from machine 2 (baseline first: each denied service answers inside its own zone):
  baseline 192.168.10.20:8200 listening (from VLAN 100)
  baseline 192.168.10.10:443 listening (from VLAN 100)
  baseline 192.168.10.30:8080 listening (from VLAN 100)
  Harbor          192.168.10.40:443 OPEN
  Vault           192.168.10.20:8200 BLOCKED
  GitLab          192.168.10.10:443 BLOCKED
  SonarQube       192.168.10.30:8080 BLOCKED
  machine-1-host  10.77.0.1:443 BLOCKED
  MTU            1500-byte frames to pfSense across the tunnel: OK
  isolation and MTU as designed
[add-node  49s] DONE: sp-node-m2 joined VLAN 200 and the cluster.

node: sp-node-m2 192.168.20.104 Ready=True taints=securepipe.lab/machine
PASS  signed harbor.lab.local/securepipe/app@…5727bfb1bd06 -> ALLOWED, Running on sp-node-m2
PASS  image pulled from Harbor 192.168.10.40 through pfSense: Successfully pulled image "harbor.lab.local/securepipe/app@sha256:e2efeca0555215c0c594844e641f527a0ce24de04c8b
PASS  machine 1 -> pod 10.42.7.2 on machine 2: HTTP OK
PASS  harbor.lab.local/securepipe/task3-unsigned:test -> DENIED by verify-securepipe-images: no matching signatures
PASS  harbor.lab.local/securepipe/app:task3-repoint -> DENIED by verify-securepipe-images: no matching signatures
result: 5 PASS / 0 FAIL
```

Cách đọc:
- `baseline … listening` chứng minh dịch vụ đang chạy. Nhờ vậy `BLOCKED` từ máy 2 nghĩa là bị pfSense hoặc tường lửa chặn, không phải "không có ai nghe".
- `Successfully pulled` (pod đặt `imagePullPolicy: Always`, máy trống không có cache) chứng minh image đi thật từ Harbor qua pfSense.
- Hai dòng DENY khớp đúng tên policy và lý do "no matching signatures". Image không tồn tại sẽ ra lý do khác và bị tính FAIL.
- Thời gian 49 giây gồm khoảng 19 giây cài gói apt và vài giây tải k3s trên mạng của máy 1. Qua wifi thật sẽ chậm hơn, chưa đo.

Các phép thử khác đã chạy:
- **Mạng trùng:** cho container thử một interface 192.168.1.23/24. `node.sh up` dừng với "a lab address range overlaps…", chưa đổi gì trên máy.
- **Token:** sau khi xóa bootstrap token trên server, khởi động lại agent máy 2 thì node vẫn Ready (lease được gia hạn).
- **Khởi động lại máy 1:** `link-server.sh down`, rồi `reup`, và qua `systemctl restart securepipe-link.service`: máy 2 lại ping được pfSense, node vẫn Ready.
- **Khởi động lại máy 2:** xóa dòng hosts và hạ sysctl, rồi chạy `node.sh up-net`: cả hai được khôi phục.
- **Mô hình mạng:** `tests/test_vlan_topology.py` có ca kiểm riêng cho 192.168.20.104 (chỉ Harbor:443 ra ngoài; Dev chỉ vào 80/443).

## Xử lý lỗi

| Thông báo | Nguyên nhân thường gặp | Cách xử lý |
|---|---|---|
| `host key is not pinned yet` | Lần đầu chạy | Làm bước 2.4 rồi chạy lại với `HOSTKEY=` |
| `no SSH answer from …:22` | sshd chưa chạy, thiếu luật firewall cổng 22, sai IP | Kiểm bước 2.3–2.5. Trên máy 2: `systemctl status ssh` |
| `host key of … is X, expected Y` | Sai dấu vân tay, hoặc có máy khác ở IP đó | Lấy lại dấu vân tay trên máy 2. Không chạy tiếp nếu không giải thích được |
| `pfSense has no rules for machine 2` | Chưa làm bước 3 | Làm bước 3 |
| `VLAN fabric is down` / `cluster not reachable` | Lab trên máy 1 chưa lên | `systemctl start securepipe-lab securepipe-vlan` (root) |
| `a lab address range overlaps…` | Mạng máy 2 dùng 192.168.1/10/20.x | Đổi dải router hoặc dùng hotspot |
| `no answer from 10.77.0.2 over the tunnel` | UDP 51820 bị chặn, sai IP, wifi chặn các máy gọi nhau | Kiểm luật `WG-WSL`. Thử hotspot |
| `pfSense 192.168.20.1 does not answer on VLAN 200` | Đường hầm lên nhưng VLAN chưa nối, hoặc pfSense tắt | Máy 1: `link-server.sh status`, `systemctl status securepipe-pfsense` |
| `not Ready after 300 s` | k3s không gọi được API | Máy 2: `journalctl -u securepipe-node -n 50` |
| `isolation or MTU NOT as designed` | Luật pfSense cũ, hoặc wifi làm hỏng gói phân mảnh | Chạy lại bước 3. Thử dây hoặc hotspot |

Khi máy 2 báo lỗi, `add-node.sh` in toàn bộ output của máy 2 dưới dòng `--- machine 2 output ---`.

## Vận hành

- **Khởi động lại máy 1:** `securepipe-link.service` tự chạy `link-server.sh reup` sau khi VLAN fabric lên. Làm tay thì chạy:
  ```bash
  wsl.exe -d Ubuntu-24.04 -u root -- bash ~/securepipe-demo/onprem/multihost/link-server.sh reup
  ```
- **Khởi động lại máy 2:** `securepipe-node.service` chạy `node.sh up-net`. Lệnh này dựng lại mạng, `/etc/hosts` và sysctl, rồi khởi động agent. Điểm này chưa thử trên máy thật.
- **WSL máy 2 tự tắt khi không có cửa sổ nào mở:** để một cửa sổ Ubuntu mở trong lúc demo. Chưa kiểm chứng cách giữ WSL chạy nền.
- **IP máy 2 đổi** (ví dụ khi chuyển sang hotspot): chạy lại bước 4 với IP mới. Kiểm lại xem dải mạng mới có trùng không.
- **Gỡ máy 2:**
  - máy 2: `sudo bash /var/lib/securepipe-node/node.sh down`;
  - máy 1: `wsl.exe -d Ubuntu-24.04 -u root -- bash ~/securepipe-demo/onprem/multihost/link-server.sh down`;
  - máy 1: `~/.local/bin/kubectl delete node sp-node-m2`;
  - máy 1, nếu không dùng nữa: `systemctl disable securepipe-link` (root).

## Giới hạn

- **VLAN ảo:** 802.1Q thật chỉ nằm trên switch Linux của máy 1. Giữa hai máy là đường hầm mang VLAN 200. Phần lớn router wifi gia đình không hỗ trợ 802.1Q.
- **Máy 2 bị chiếm nghĩa là production bị chiếm:**
  - Root trên máy 2 tự chạy được container bằng `ctr` mà không qua Kubernetes, nên Kyverno không chặn được.
  - Root trên máy 2 đọc được tài khoản kéo image Harbor trong `registries.yaml`.
  - Root trên máy 2 có quyền của kubelet. Quyền này bị giới hạn bởi NodeRestriction: chỉ sửa được node và pod của chính nó.
  - Root trên máy 2 **không** có token server: token join đã bị xóa.
  - Kyverno bảo vệ đường triển khai qua Kubernetes. Nó không bảo vệ một máy đã bị chiếm.
- **Tường lửa đường hầm không chặn ping:** cho phép ICMP để kiểm tra kết nối.
- **WSL dùng chung kernel:** máy thử dùng chung kernel với máy 1, nên các khác biệt của kernel trên máy thật chưa được kiểm.
- **Wifi có thể chặn các máy gọi nhau:** wifi trường hoặc công ty thường bật client isolation. Khi đó dùng hotspot điện thoại.
- **Đường hầm chỉ cho 2 máy:** dùng dải 10.77.0.0/30. Thêm máy thứ 3 cần sửa script.
