# Triển khai trên 2 máy (server + node nhỏ)

Yêu cầu: lab không còn bị giới hạn ở một máy. Máy lớn chạy toàn bộ dịch vụ bảo mật
và pfSense; máy nhỏ chỉ chạy production và được thêm vào bằng **một lệnh**.

| Máy | Vai | Chạy gì | RAM đo được |
|---|---|---|---|
| Máy 1 (server) | VLAN 10/100/200, pfSense | GitLab, Runner, Vault, Harbor, SonarQube, DefectDojo, K3s control plane + 3 worker, Kyverno | ~11 GB |
| Máy 2 (node) | chỉ VLAN 200 (Prod) | k3s agent + containerd, không cần Docker | ~160 MB (chưa tính pod app) |

## Sơ đồ

```mermaid
flowchart LR
  subgraph M1["Máy 1 – server"]
    PF["pfSense<br/>192.168.x.1"]
    SW["sp-br-trunk<br/>switch 802.1Q (10/100/200)"]
    SEC["VLAN 100: GitLab, Vault, Harbor .10.40, SonarQube"]
    K3S["VLAN 200: K3s control .20.100 + Kyverno, worker .101-.103"]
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
    N2["k3s agent sp-node-m2<br/>192.168.20.104"]
    WG2 --- VX2 --- BR2 --- N2
  end
  WG1 <-. "WireGuard, UDP 51820<br/>wifi hoặc dây, mã hoá" .-> WG2
```

- Hai máy nối bằng WireGuard qua mạng LAN/wifi có sẵn: không cần switch quản lý, không cần dây riêng.
- Trong đường hầm có một cổng VXLAN gắn vào switch 802.1Q của máy 1 và chỉ mang VLAN 200. Máy 2 không thấy được VLAN 10 hay VLAN 100 ở lớp 2.
- Máy 2 muốn sang vùng khác thì phải qua pfSense `192.168.20.1`. Luật sinh ra từ `vlan-lab/topology.py`, node `k3s-worker-m2` chỉ được mở Harbor:443.
- Kyverno chạy trên control plane nên áp cho cả node mới. Image chưa ký sẽ không bao giờ chạy được trên máy 2.

## Các bước

### Máy 2 (Windows, làm 1 lần, khoảng 10 phút)

PowerShell (Admin):
```powershell
wsl --install -d Ubuntu-24.04
New-NetFirewallHyperVRule -Name SSH-WSL -DisplayName "SSH WSL" -Direction Inbound -VMCreatorId '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}' -Protocol TCP -LocalPorts 22
New-NetFirewallHyperVRule -Name WG-WSL -DisplayName "WireGuard WSL" -Direction Inbound -VMCreatorId '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}' -Protocol UDP -LocalPorts 51820
```
`C:\Users\<user>\.wslconfig`:
```
[wsl2]
networkingMode=mirrored
memory=6GB
```
Chạy `wsl --shutdown`, mở lại Ubuntu, rồi chạy:
```bash
sudo apt update && sudo apt install -y openssh-server && sudo systemctl enable --now ssh
sudo mkdir -p /root/.ssh && echo '<public key ~/.ssh/securepipe_node2.pub của máy 1>' | sudo tee -a /root/.ssh/authorized_keys
```
Máy 2 là Linux thật thì bỏ phần WSL, chỉ làm hai dòng cuối.

### Máy 1 (server)

Dịch vụ: `systemd/install-lab.sh`, `systemd/install-vlan.sh` (một lần), sau đó tự lên khi boot.
Khi topology đổi, nạp lại luật pfSense:
```bash
wsl.exe -d Ubuntu-24.04 -u root -- bash ~/securepipe-demo/onprem/pfsense/apply-config.sh
```

### Thêm máy 2: một lệnh

```bash
bash onprem/multihost/add-node.sh ssh root@<IP máy 2>
```
Lệnh này tự làm các bước sau:
- Đóng gói token join, CA của lab và cấu hình registry, chép sang máy 2.
- Trao đổi khóa WireGuard rồi dựng đường hầm.
- Dựng VLAN 200 trên máy 2.
- Tải k3s (kiểm sha256), khởi động agent, chờ node Ready.
- Kiểm cách ly vùng từ phía máy 2.

Bí mật đi trong kênh SSH, không được in ra. Token bị xóa khỏi thư mục tạm sau khi join.

### Kiểm

```bash
bash onprem/multihost/verify-node.sh
```

## Kết quả đã chạy (2026-12-10, máy 2 giả lập bằng container Ubuntu 24.04 trên mạng riêng 172.30.0.0/24)

```
[add-node   0s] connected to sp-m2sim (endpoint 172.30.0.2)
[add-node   1s] bundle copied (node.sh, join token, lab CA, registry config)
[add-node   1s] WireGuard keys exchanged
    [node] VLAN 200 reachable: 192.168.20.104 -> pfSense 192.168.20.1
    [node] k3s agent started as sp-node-m2
[add-node   2s] zone isolation from the node (pfSense):
  Harbor     192.168.10.40:443 OPEN
  Vault      192.168.10.20:8200 BLOCKED
  GitLab     192.168.10.10:443 BLOCKED
  SonarQube  192.168.10.30:8080 BLOCKED
  Dev        192.168.1.50:22 BLOCKED
  zone isolation as designed
[add-node  18s] DONE: sp-node-m2 joined VLAN 200 and the cluster

node: sp-node-m2 192.168.20.104 Ready=True
PASS  signed harbor.lab.local/securepipe/app@sha256:e2efeca0… -> ALLOWED, Running on sp-node-m2
PASS  machine 1 -> pod 10.42.4.2 on machine 2: HTTP OK
PASS  harbor.lab.local/securepipe/task3-unsigned:test -> DENIED: failed to verify image harbor
PASS  harbor.lab.local/securepipe/app:task3-repoint -> DENIED: failed to verify image harbor
result: 4 PASS / 0 FAIL
```

- Join lần đầu trên máy trống phải tải thêm k3s (75 MB) nên mất vài phút. Các lần sau chỉ khoảng 20 giây.
- Image app được kéo từ Harbor qua pfSense (VLAN 200 → 100).

## Giới hạn

- Đây là VLAN ảo trên switch Linux: VLAN 802.1Q thật nằm trong máy 1, còn giữa hai máy chỉ có đường hầm mang VLAN 200. Router wifi gia đình không hỗ trợ 802.1Q.
- Đường hầm và luật trên máy 1 chưa tự dựng lại sau khi WSL khởi động lại. Chạy lại `add-node.sh` (khoảng 20 giây) là đủ. Máy 2 có systemd thì tự lên lại nhờ `securepipe-node.service`.
- Wifi trường hoặc công ty có thể chặn các máy gọi nhau (client isolation). Khi đó cho hai máy dùng chung hotspot điện thoại.
