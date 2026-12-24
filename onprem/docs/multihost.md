# Triển khai trên 2 máy (server + node nhỏ)

Mục tiêu: lab không còn bị giới hạn ở một máy.

- **Máy 1** (server) chạy toàn bộ dịch vụ bảo mật và pfSense.
- **Máy 2** (node nhỏ) chỉ chạy production.
- Máy 2 được thêm vào bằng một lệnh, nối qua wifi hoặc dây, không cần switch quản lý.

## Trạng thái kiểm tra (đọc trước)

| Hạng mục | Đã chạy thật | Chưa chạy |
|---|---|---|
| Máy 2 | **Máy Windows thứ hai thật** (WSL2 Ubuntu 24.04, `mirrored`, kernel 6.18.58.1, IP wifi 192.168.1.29). Thêm container Ubuntu làm mới hoàn toàn để thử cài từ đầu | Cài từ đầu hoàn toàn trên máy thật (máy thật đã có sẵn k3s từ lần chạy trước) |
| Kết nối | `add-node.sh ssh` qua wifi thật (ghim host key), `add-node.sh docker`. Quy trình 3 lần dán (`invite.sh` → `join-windows.ps1` → dòng máy 2 in ra) chạy trên máy 2 đã có WSL: 21 giây, verify 5/5 PASS | Hotspot. `join-windows.ps1` trên Windows chưa từng cài WSL |
| Mạng | Đường hầm userspace `wireguard-go` trên WSL, VLAN 200, pfSense, MTU 1370 qua wifi, dải wifi trùng Dev 192.168.1.0/24 | Dây mạng |
| Khởi động lại | Máy 1: `link-server.sh reup` và `securepipe-link.service`. Máy 2 thật: tắt agent và `wireguard-go`, mất `sp-wg0`/`sp-vx200`, rồi `systemctl start securepipe-node` tự dựng lại hầm và VLAN (MTU 1370), verify lại 5/5 PASS | Tắt hẳn máy 2 hoặc `wsl --shutdown` |
| Bảo mật | Token join một lần, tường lửa đường hầm, chặn dải mạng trùng | Thử tấn công từ máy 2 |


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
  - Mạng của máy 2 **không được** dùng các dải 192.168.10.0/24, 192.168.20.0/24 hay 10.77.0.0/30. `node.sh` dừng nếu trùng.
  - Router nhà thường phát 192.168.1.x, trùng dải Dev của lab. Trường hợp này được chấp nhận: máy 2 chỉ đưa riêng 192.168.1.50 (máy Dev) qua pfSense, phần còn lại của wifi vẫn đi bình thường. `node.sh` chỉ dừng nếu chính máy 2 hoặc máy 1 có IP 192.168.1.50.
  - Nên đặt IP cố định (DHCP reservation) cho máy 2, vì máy 1 lưu IP này để tự nối lại.

### Cách nhanh nhất: từ portal (GUI tổng)

1. Máy 1: `bash ~/securepipe-demo/onprem/portal/portal.sh up`, mở **http://localhost:7007**, bấm **Enter**.
2. **Self-service → Thêm máy vào lab** → chọn Windows hoặc Linux → **Create**. Portal hiện đúng 1 dòng.
3. Máy mới: dán dòng đó (Windows: PowerShell *Run as administrator*; Linux: terminal có sudo). Xong.

Máy 1 tự tìm máy mới (mã mời một lần), nối vào cụm và chạy 5 kiểm tra. Từng bước báo ở chuông 🔔. Máy hiện ở **Catalog → Resource → machine**. Muốn kiểm lại thì dùng template **Kiểm tra máy 2**. Dùng dòng lệnh thì vẫn như dưới: `invite.sh` in cả dòng Windows lẫn Linux rồi tự đợi.

### Tóm tắt: 3 lần dán (cách cũ, vẫn chạy được)

| # | Máy | Ở đâu | Dán gì |
|---|---|---|---|
| 1 | Máy 1 | Ubuntu (WSL), user lab | `bash ~/securepipe-demo/onprem/multihost/invite.sh` |
| 2 | Máy 2 | PowerShell **Run as administrator** | Dòng mà bước 1 in ra |
| 3 | Máy 1 | Ubuntu (WSL), user lab | Dòng mà bước 2 in ra (máy 2 đã chép sẵn vào clipboard) |

Không phải sửa file, gõ IP hay mở cổng bằng tay. Mỗi bước dán lại bao nhiêu lần cũng được: việc đã làm rồi thì bỏ qua.

### Bước 1. Máy 1: tạo lời mời

```bash
bash ~/securepipe-demo/onprem/multihost/invite.sh
```

Lệnh này tạo khóa SSH `~/.ssh/securepipe_node2` nếu chưa có, rồi in **một dòng PowerShell**. Dòng đó:
- tải `onprem/multihost/join-windows.ps1` từ GitHub, ghim theo commit;
- từ chối chạy nếu SHA-256 khác bản trên máy 1;
- truyền khóa công khai SSH của máy 1 (không có bí mật nào trong dòng này).

### Bước 2. Máy 2: dán dòng đó vào PowerShell (Run as administrator)

`join-windows.ps1` làm lần lượt:
1. Cài WSL và Ubuntu-24.04 nếu chưa có (chỉ dùng root, không phải tạo user). Lần cài WSL đầu tiên có thể đòi khởi động lại: khởi động lại rồi dán lại đúng dòng cũ.
2. Đặt `networkingMode=mirrored` trong `%USERPROFILE%\.wslconfig`. Các dòng khác giữ nguyên; `memory=6GB` chỉ thêm khi chưa đặt.
3. Mở tường lửa cho WSL: TCP 22 và UDP 51820 (luật Hyper-V), UDP 51820 cho mọi loại mạng (wifi nhà hay bị đặt là Public).
4. Tắt OpenSSH Server của Windows nếu đang chạy, để cổng 22 vào Ubuntu.
5. Trong Ubuntu: bật systemd, cài `openssh-server`, thêm khóa của máy 1 cho root.
6. Tạo scheduled task `SecurePipe node keepalive`: giữ Ubuntu chạy sau mỗi lần đăng nhập. Không cần để cửa sổ Ubuntu mở.
7. Kiểm Ubuntu thấy đúng IP wifi (mirrored đã có hiệu lực), rồi in và chép vào clipboard dòng cho máy 1:
   ```
   cd ~/securepipe-demo/onprem && HOSTKEY=SHA256:… bash multihost/add-node.sh ssh root@<IP> && bash multihost/verify-node.sh
   ```

Nếu máy 2 là Linux thật: mở ufw cho 22/tcp và 51820/udp, cài `openssh-server`, thêm nội dung `~/.ssh/securepipe_node2.pub` của máy 1 vào `/root/.ssh/authorized_keys`, rồi dùng dòng ở bước 3 với IP và dấu vân tay của `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`.

### Bước 3. Máy 1: dán dòng máy 2 vừa in

`add-node.sh` nối máy 2 vào cluster, rồi `verify-node.sh` kiểm. Kết quả phải là `5 PASS / 0 FAIL`.

Luật pfSense cho máy 2 được nạp tự động nếu chưa có (`pfsense/apply-config.sh`). Muốn xem trước thay đổi:
```bash
wsl.exe -d Ubuntu-24.04 -u root -- bash ~/securepipe-demo/onprem/pfsense/apply-config.sh --dry-run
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

### Kiểm tra lại bất cứ lúc nào (máy 1)

```bash
cd ~/securepipe-demo && bash onprem/multihost/verify-node.sh
```
Kết quả phải là `5 PASS / 0 FAIL`.

Lệnh này cần dữ liệu demo của lab:
- deployment `securepipe-app`;
- secret `harbor-pull`;
- các image `task3-unsigned:test` và `app:task3-repoint` trong Harbor.

## Kết quả trên máy 2 thật (2026-12-10, wifi, 192.168.1.29)

Máy 1, user lab: `HOSTKEY=SHA256:crFm… bash multihost/add-node.sh ssh root@192.168.1.29`, rồi `bash multihost/verify-node.sh`. Log nguyên văn:

```
[add-node   1s] preflight OK; connected to root@192.168.1.29 (tunnel endpoint 192.168.1.29)
[add-node   2s] bundle copied (node.sh, one-time join token nyrak1, lab CA, registry config)
[add-node   2s] WireGuard keys exchanged
[link] tunnel up: 10.77.0.1 <-> 10.77.0.2 (192.168.1.29)
    [node] this LAN uses 192.168.1.0/24 (the lab's Dev range): routing only 192.168.1.50/32 through pfSense
    [node] VLAN 200 reachable: 192.168.20.104 -> pfSense 192.168.20.1
    [node] k3s v1.35.5+k3s1 already present
    [node] k3s agent started as sp-node-m2 (taint securepipe.lab/machine=m2:NoSchedule)
[add-node   4s] waiting for sp-node-m2 to be Ready (up to 300 s; the first join downloads k3s, 75 MB)
NAME         STATUS   ROLES    AGE   VERSION        INTERNAL-IP      EXTERNAL-IP   OS-IMAGE             KERNEL-VERSION                      CONTAINER-RUNTIME
sp-node-m2   Ready    <none>   4s    v1.35.5+k3s1   192.168.20.104   <none>        Ubuntu 24.04.5 LTS   6.18.58.1-microsoft-standard-WSL2   containerd://2.2.3-k3s1
[add-node  10s] join token deleted on the server
[add-node  10s] isolation from machine 2 (baseline first: each denied service answers inside its own zone):
  baseline 192.168.10.20:8200 listening (from VLAN 100)
  baseline 192.168.10.10:443 listening (from VLAN 100)
  baseline 192.168.10.30:8080 listening (from VLAN 100)
  Harbor          192.168.10.40:443 OPEN
  Vault           192.168.10.20:8200 BLOCKED
  GitLab          192.168.10.10:443 BLOCKED
  SonarQube       192.168.10.30:8080 BLOCKED
  machine-1-host  10.77.0.1:443 BLOCKED
  MTU            1370-byte packets to the K3s API across the tunnel: OK
  isolation and MTU as designed
[link] securepipe-link.service enabled: the tunnel comes back after a restart
[add-node  30s] DONE: sp-node-m2 joined VLAN 200 and the cluster. Next: bash multihost/verify-node.sh

node: sp-node-m2 192.168.20.104 Ready=True taints=securepipe.lab/machine
PASS  signed harbor.lab.local/securepipe/app@…5727bfb1bd06 -> ALLOWED, Running on sp-node-m2
PASS  image pulled from Harbor 192.168.10.40 through pfSense: Successfully pulled image "harbor.lab.local/securepipe/app@sha256:e2efeca0555215c0c594844e641f527a0ce24de04c8b
PASS  machine 1 -> pod 10.42.8.3 on machine 2: HTTP OK
PASS  harbor.lab.local/securepipe/task3-unsigned:test -> DENIED by verify-securepipe-images: no matching signatures
PASS  harbor.lab.local/securepipe/app:task3-repoint -> DENIED by verify-securepipe-images: no matching signatures
result: 5 PASS / 0 FAIL
```

Join mất 30 giây vì máy 2 đã có k3s từ lần thử trước. Kernel trong dòng `sp-node-m2` là của máy 2 (6.18.58.1), khác máy 1 (6.18.54.1).

Ba lỗi chỉ lộ ra trên máy thật, đã sửa trong `node.sh`:

| Lỗi | Nguyên nhân (đã đo) | Sửa |
|---|---|---|
| Máy 1 gửi WireGuard, máy 2 nhận 0 byte | WSL `mirrored` chỉ chuyển UDP vào socket do tiến trình Linux mở. Socket WireGuard của kernel không nhận được gì; một socket Python trên cùng cổng 51820 thì nhận được | Trên WSL dùng `wireguard-go` (WireGuard chạy userspace, cùng giao thức, cùng khóa). Linux thường vẫn dùng module kernel |
| k3s agent treo ở `failed to get CA certs` | Ping tới pfSense được, nhưng gói 1400 byte qua wifi bị mất (1300 qua được): wifi không chuyển gói UDP phân mảnh | Card VLAN 200 của máy 2 đặt MTU 1370, để gói sau khi bọc VXLAN và WireGuard vẫn dưới 1500. `node.sh check` kiểm gói 1370 byte tới API |
| Dải wifi 192.168.1.0/24 trùng Dev | Router nhà phát 192.168.1.x | Chỉ đi riêng 192.168.1.50/32 qua pfSense |

## Kết quả đã chạy (2026-12-10, container thử làm mới hoàn toàn)

Chạy trước bản sửa MTU, nên dòng MTU còn kiểm 1500 byte. Lệnh: `bash onprem/multihost/add-node.sh docker sp-m2sim 172.30.0.2`, rồi `verify-node.sh`. Log nguyên văn (đã bỏ dòng cảnh báo `debconf` của apt):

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
- **Mạng trùng:** cho container thử một interface 192.168.1.23/24. Bản lúc đó dừng với "a lab address range overlaps…", chưa đổi gì trên máy. Bản hiện tại chấp nhận riêng dải Dev 192.168.1.0/24 (đã chạy trên máy 2 thật); trùng 192.168.10/20.x vẫn dừng theo cùng đoạn mã, nhưng chưa chạy lại.
- **Token:** sau khi xóa bootstrap token trên server, khởi động lại agent máy 2 thì node vẫn Ready (lease được gia hạn).
- **Khởi động lại máy 1:** `link-server.sh down`, rồi `reup`, và qua `systemctl restart securepipe-link.service`: máy 2 lại ping được pfSense, node vẫn Ready.
- **Khởi động lại máy 2:** xóa dòng hosts và hạ sysctl, rồi chạy `node.sh up-net`: cả hai được khôi phục.
- **Mô hình mạng:** `tests/test_vlan_topology.py` có ca kiểm riêng cho 192.168.20.104 (chỉ Harbor:443 ra ngoài; Dev chỉ vào 80/443).

## Xử lý lỗi

| Thông báo | Nguyên nhân thường gặp | Cách xử lý |
|---|---|---|
| `[machine 2] ERROR: open PowerShell with "Run as administrator"` | PowerShell thường | Mở lại PowerShell bằng Run as administrator |
| `Restart Windows, … paste the same line again` | WSL vừa được cài lần đầu | Khởi động lại máy 2, dán lại dòng cũ |
| `checksum mismatch: not running` | File tải về khác bản đã ghim | Chạy lại `invite.sh` trên máy 1 để lấy dòng mới |
| `mirrored networking is not active` | Windows cũ hơn 11 22H2 | Cập nhật Windows hoặc dùng máy 2 Linux |
| `host key is not pinned yet` | Chạy `add-node.sh` không qua dòng của máy 2 | Dùng đúng dòng máy 2 in ra ở bước 2 (có sẵn `HOSTKEY=`) |
| `no SSH answer from …:22` | Máy 2 chưa chạy bước 2, sai IP, Windows tắt hoặc ngủ | Dán lại dòng bước 2 trên máy 2 (dán lại không hại gì) |
| `host key of … is X, expected Y` | Sai dấu vân tay, hoặc có máy khác ở IP đó | Lấy lại dấu vân tay trên máy 2. Không chạy tiếp nếu không giải thích được |
| `pfSense rules for machine 2 did not load` | pfSense VM tắt hoặc console bận | `systemctl status securepipe-pfsense`, rồi chạy lại bước 3 |
| `VLAN fabric is down` / `cluster not reachable` | Lab trên máy 1 chưa lên | `systemctl start securepipe-lab securepipe-vlan` (root) |
| `a lab address range overlaps…` | Mạng máy 2 dùng 192.168.10/20.x, hoặc có máy mang IP 192.168.1.50 | Đổi dải router hoặc dùng hotspot |
| `no answer from 10.77.0.2 over the tunnel` | UDP 51820 bị chặn, sai IP, wifi chặn các máy gọi nhau, hoặc máy 2 còn chạy WireGuard kernel trên WSL | Kiểm luật `WG-WSL`. Máy 2: `ip -d link show sp-wg0` phải có `tun` (wireguard-go). Thử hotspot |
| `pfSense 192.168.20.1 does not answer on VLAN 200` | Đường hầm lên nhưng VLAN chưa nối, hoặc pfSense tắt | Máy 1: `link-server.sh status`, `systemctl status securepipe-pfsense` |
| `not Ready after 300 s` | k3s không gọi được API. `failed to get CA certs` là lỗi MTU | Máy 2: `journalctl -u securepipe-node -n 50`, `ip link show sp-v200` phải có `mtu 1370` |
| `isolation or MTU NOT as designed` | Luật pfSense cũ, hoặc wifi làm hỏng gói | `apply-config.sh` (root) rồi chạy lại bước 3. Thử dây hoặc hotspot |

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
