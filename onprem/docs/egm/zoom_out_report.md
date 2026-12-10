# Stage 5: Initial Zoom Out Review

- Tài liệu được review: `~/securepipe-demo/onprem/docs/multihost.md`, nhánh `onprem/shift`, commit `afe2246`.
- Ngữ cảnh đối chiếu (Goldfish context): `onprem/multihost/{add-node,link-server,node,verify-node}.sh`, `onprem/pfsense/apply-config.sh`, `onprem/vlan-lab/topology.py`, `onprem/tests/test_vlan_topology.py`, và mục RUNLOG ngày 2026-12-10.
- Reviewer: `egm-zoom-out` (standard `zoom-out-standard`) và `egm-inventive-catalyst` (Mode REVIEW). Hai reviewer chạy song song và độc lập với nhau.

## Phần A: egm-zoom-out

Kết luận: chưa đạt. 2 Blocker, 9 Major, 5 Nit.

### Blocker
1. **Route Dev `192.168.1.0/24` trên máy 2 có thể đè lên mạng LAN/wifi thật.**
   - Code: `node.sh:92-94` chạy `ip route replace 192.168.1.0/24 via 192.168.20.1`.
   - Chính ví dụ trong `add-node.sh:6` dùng `root@192.168.1.23`.
   - Khi WSL chạy chế độ mirrored, WSL dùng chung bảng route với LAN, nên route này thay mất route LAN. Hậu quả là gói WireGuard và phiên SSH bị đẩy vào chính đường hầm.
   - Bài thử chạy trên mạng `172.30.0.0/24` nên không gặp lỗi này.
   - Sửa: dừng script khi subnet trùng; chỉ route `/32` tới đích thật sự cần; ghi ràng buộc này vào mục "Giới hạn".
2. **Tài liệu ghi các kết quả chưa kiểm như sự thật**: RAM, câu "không bao giờ chạy được", "một lệnh", "wifi hoặc dây", "10 phút".
   - RUNLOG ghi rõ "Chưa làm: máy 2 thật".
   - Nhánh `ssh)` trong `add-node.sh`, WSL mirrored, wifi và systemd đều chưa từng chạy.
   - Sửa: thêm dòng trạng thái ở đầu tài liệu và đánh dấu "(chưa kiểm)" cho từng mục trên.

### Major
1. **"Image chưa ký sẽ không bao giờ chạy được trên máy 2" là nói quá.**
   - Kyverno chỉ chặn pod tạo qua API server.
   - Root trên máy 2 vẫn chạy được container bằng `k3s ctr run` hoặc bằng static pod.
2. **Token join là token server, và vẫn nằm lại trên máy 2.**
   - `add-node.sh:43` lấy file `node-token`.
   - `node.sh:140` chép nó vào `/var/lib/securepipe-node/token`.
   - Credential Harbor nằm trong `/etc/rancher/k3s/registries.yaml`.
   - Khi script lỗi ở `add-node.sh:53` hoặc `:59`, token còn lại trong `/root/securepipe-node`.
3. **Cổng VXLAN 4789 có thể nhận gói từ LAN mà không đi qua WireGuard.** Sửa: thêm iptables chỉ cho UDP 4789 vào từ `sp-wg0`.
4. **MTU WireGuard 1600 dựa vào phân mảnh gói UDP lớp ngoài.** Gói phân mảnh dễ bị rớt khi qua NAT của WSL, router wifi hay hotspot. Sửa: đặt MTU 1420/1370, hoặc ít nhất kiểm bằng `ping -M do` và pull một image lớn.
5. **WSL trên máy 2 tự tắt khi rảnh, và không tự bật lại sau khi Windows khởi động lại.** Câu "tự lên lại nhờ securepipe-node.service" vì vậy chưa có cơ sở.
6. **"Phải qua pfSense" chỉ đúng với địa chỉ VLAN.** Route mặc định của máy 2 vẫn đi qua wifi, nên máy 2 có thể gọi thẳng IP LAN của máy 1. `cmd_check` không kiểm hướng này.
7. **Tài liệu thiếu bước tạo khóa `~/.ssh/securepipe_node2`.** Ngoài ra `StrictHostKeyChecking=accept-new` tin host key ở lần kết nối đầu (TOFU) trên wifi chung.
8. **IP máy 2 đổi theo DHCP, hoặc máy 1 khởi động lại, thì đường hầm không tự lên lại.**
   - `node.sh:67-68` không đặt `endpoint`.
   - `link-server.sh reup` có sẵn nhưng không có gì gọi nó.
   - `ExecStartPre` gặp lỗi rồi restart lặp lại khoảng mỗi 65 giây.
9. **Thiếu điều kiện tiên quyết.**
   - Kernel WSL phải có WireGuard, VXLAN và vlan_filtering.
   - Chế độ mirrored cần Windows 11 22H2 trở lên.
   - `wsl --install` thường phải khởi động lại máy.
   - Cổng 22 có thể đụng với OpenSSH của Windows.
   - `modprobe ... || true` nuốt mất lỗi.

### Nit
1. Máy 2 chỉ có một VLAN, nên bridge và veth là thừa. Thay bằng `ip link add ... type vlan id 200` trên `sp-vx200`.
2. Timer cập nhật route mỗi 30 giây chỉ là cách chữa tạm. Gốc của vấn đề là flannel lấy public-ip từ địa chỉ Docker.
3. `apply-config.sh` có đường dẫn cứng `HASH=/home/starfall/...`. Ngoài ra `~` không được bung ra khi chạy từ PowerShell.
4. `test_vlan_topology.py` chưa có ca kiểm luồng của `.104`.
5. k3s bị cố định amd64, và phiên bản chưa được đối chiếu với server.

## Phần B: egm-inventive-catalyst

Kết luận: **có thỏa hiệp sai**. 4 Major, 4 Nit.

1. **[Major] Lời hứa cách ly mâu thuẫn với những gì đường hầm mang.**
   - `sp-wg0` là giao diện lớp 3 trên host máy 1 (10.77.0.1), không đi qua pfSense.
   - `cmd_routes` cố ý mở route từ máy 2 tới `172.18.x` (mạng Docker `lab`).
   - `cmd_check` không thử 10.77.0.1 hay 172.18.x.
   - Cách giải: dùng nftables để `sp-wg0` chỉ nhận UDP 4789, thêm các ca deny tương ứng vào `cmd_check`, và sửa câu trong tài liệu.
2. **[Major] Bí mật đổi lấy tiện lợi.** Token server, token để lại lâu dài, credential Harbor, và tin host key lần đầu. Cách giải: `k3s token create --ttl`, robot account Harbor chỉ pull, và tài liệu ghi rõ những gì nằm lại trên máy 2.
3. **[Major] "Một lệnh" đổi lấy 6 bước làm tay trên máy 2 và hướng gọi ngược.**
   - Server chủ động gọi sang máy 2, nên máy 2 phải mở SSH root và UDP inbound.
   - IP DHCP đổi thì đường hầm chết.
   - Cách giải: sinh script `join-m2.ps1` để node tự gọi về server.
4. **[Major] Tài liệu chọn cách "chạy lại add-node.sh" trong khi code đã có `link-server.sh reup`.**
   - Sysctl inotify trên máy 1 mất sau khi khởi động lại (RUNLOG).
   - Cách giải: thêm unit systemd trên máy 1 chạy `reup`, và ghi sysctl vào `/etc/sysctl.d/`.
5. **[Nit]** Gói bị bọc 4 lớp và dựa vào phân mảnh, trong khi tài liệu lại khuyên dùng hotspot. Cách giải: MTU khoảng 1420 kèm MSS clamp, hoặc chuyển sang lớp 3.
6. **[Nit]** Câu tuyệt đối về Kyverno. Cách giải: viết "mọi pod tạo qua Kubernetes API", và đặt taint hoặc affinity để Kyverno chỉ chạy trên máy 1.
7. **[Nit]** "Một lệnh" chỉ đúng cho một máy đã đăng ký trước: IP `.104` và `/30` bị ghi cứng, và luật pfSense phải sửa tay.
8. **[Nit]** Bằng chứng không khớp phạm vi lời hứa: lần chạy dùng chế độ docker trên cùng máy vật lý, không có systemd, và chỉ có bản amd64.

## Phần C: Đối chiếu của người điều phối (lệnh chỉ đọc trên máy 1, 2026-12-10)

| Điểm reviewer để "chưa kiểm chứng" | Kết quả kiểm |
|---|---|
| `node-token` có trùng token server không | **Trùng.** `node-token` và `agent-token` đều là symlink tới `server/token`, dạng `K10…::server:…`. Không có `--agent-token` riêng. |
| VXLAN có bind wildcard không | **Có.** Trên máy 1, `ss -ulpn` cho thấy `0.0.0.0:4789`, dù `sp-vx200` được tạo với `local 10.77.0.1`. |
| `failurePolicy` của Kyverno | `Fail` cho resource-validating webhook, nên khi Kyverno sập thì hệ thống đóng lại (fail-closed), không cho pod qua. |
| "Kyverno chạy trên control plane" (tài liệu, dòng 40) | **Sai.** admission-controller chạy trên `k3d-securepipe-agent-2-0`, background và cleanup chạy trên agent-3. Không node nào có taint, nên các pod này có thể bị xếp lên `sp-node-m2`. |
| `registries.yaml` có credential không | Có các khóa `auth: username/password`. Chưa kiểm quyền của tài khoản này. |
| Kernel WSL | `CONFIG_WIREGUARD=m`, `CONFIG_VXLAN=y`, `CONFIG_BRIDGE_VLAN_FILTERING=y` trên kernel `6.18.54.1-microsoft-standard-WSL2` của máy 1. Máy 2 chưa kiểm. |
| SonarQube, DefectDojo có chạy không | Có container `sonarqube` và `dojo-*`. Con số RAM ~11 GB chưa kiểm. |
| Node giả lập | `sp-node-m2` có kernel `…-microsoft-standard-WSL2`, tức là dùng chung kernel với máy 1. |

Ghi chú quy trình: Stage 6 được khởi chạy trước khi Stage 5 xong. Stage 6 chỉ đọc tài liệu và không dùng kết quả của Stage 5, nên nội dung không bị ảnh hưởng.
