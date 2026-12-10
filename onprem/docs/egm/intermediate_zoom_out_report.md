# Stage 8: Intermediate Zoom Out

- Reviewer: `egm-zoom-out` (zoom-out-standard).
- Phạm vi: đọc toàn bộ tài liệu, 6 file code, và kiểm lại kết quả của 3 báo cáo Stage 5, 6, 7.
- Tài liệu không thay đổi từ Stage 5.
- Reviewer không được đưa RUNLOG, nên mọi trích dẫn RUNLOG đều ghi "chưa kiểm chứng". Người điều phối đã đọc mục RUNLOG ngày 2026-12-10. Mục đó ghi "Chưa làm: máy 2 thật" và "RAM node khoảng 162 MB".

## 1. Hiệu chỉnh mức độ các phát hiện cũ

| Phát hiện cũ | Mức mới | Lý do |
|---|---|---|
| C-B1 (route 192.168.1.0/24) | **giữ Blocker** | `node.sh:92-94` thêm route. Phía máy 2 không đặt `endpoint` (`node.sh:67-68`), nên gói trả lời quay vào chính đường hầm. Chưa kiểm chứng việc WSL mirrored có ghi đè route này không. |
| C-B4 (chưa kiểm mà ghi như sự thật) | **giữ Blocker** | Log ở dòng 96-108 thiếu dòng `k3s … installed (checksum verified)` (`node.sh:136`), nên đây là lần join lặp lại, không phải join lần đầu. Log cũng thiếu `waiting for … Ready` và kết quả `get node -o wide` (`add-node.sh:63,68`), tức là đã bị cắt bớt. Lần chạy dùng nhánh `docker)`. |
| C-B2 (VXLAN 4789) | hạ xuống **Major** | Socket nghe trên `0.0.0.0` là có thật. Tuy vậy, Hyper-V firewall chỉ mở 22 và 51820. Rủi ro còn lại ở hai chỗ: máy 2 chạy Linux thật không có firewall, và container trên máy 1 gửi vào host:4789 (chưa kiểm chứng). |
| C-B3 (token server) | hạ xuống **Major, sửa bằng tài liệu** | Sự việc đúng. Đổi sang `k3s token create --ttl` thì chưa kiểm chứng được việc agent khởi động lại sau khi token hết hạn, nên không đề xuất. |
| C-B5, C-B6, C-M6 (các mục của feature-spec) | **bác bỏ ở mức Blocker** | Đây là runbook của lab. Chỉ cần thêm khối "Trạng thái kiểm chứng" và 3 dòng "máy 2 bị chiếm thì lộ gì". |
| C-M2 (toàn quyền L2 trong VLAN 200) | hạ xuống **Nit** | Thiết kế cố ý như vậy: agent phải gọi được 6443. Sửa câu thành "ra khỏi VLAN 200 chỉ Harbor:443". |
| C-M9 (cách ly L2 chưa thử) | hạ xuống **Nit** | Code ở `link-server.sh:40-41` và `node.sh:81-82` thực hiện đúng ý này. Chỉ cần ghi "(theo cấu hình, chưa thử)". |
| C-M7 (hai tên node) | hạ xuống **Nit** | Thêm một câu ánh xạ tên. |
| S5-M4 (đặt MTU 1420/1370) | **cách sửa sai** | Bridge L2 không phân mảnh frame. Hạ MTU của `sp-vx200` thì frame 1500 từ máy 1 sẽ bị bỏ. Nên giữ 1600 và thêm phép thử `ping -M do -s 1472 -I sp-v200 192.168.20.1` cùng một lần pull image lớn trên máy thật. |
| Catalyst M3/N7, S5 Nit 1, C-B5 alternatives, robot Harbor, nftables | **bác bỏ (YAGNI)** | Vượt mục tiêu "2 máy". Chỉ ghi vào mục Giới hạn. |
| S5-M5 (WSL máy 2 tự tắt) | **giữ Major** | Chưa kiểm chứng trên bản WSL của máy 2. |

## 2. Phát hiện mới mà các stage trước bỏ sót

1. **[Major] Máy 2 không tự lên lại như dòng 124 hứa.**
   - `ExecStartPre` gọi `up-net`, lệnh này chỉ chạy `fabric` và `wait_gateway` (`node.sh:150,248`). Nó không chạy lại `sysctl` inotify (`node.sh:56`; comment ở `:55` nói containerd sẽ lỗi nếu thiếu).
   - Nó cũng không ghi lại `/etc/hosts`. WSL sinh lại `/etc/hosts` mỗi lần khởi động (mặc định `generateHosts=true`; chưa kiểm chứng trên máy 2).
   - Sửa: thêm khoảng 2 dòng vào `up-net`.
2. **[Major] Kyverno có thể bị xếp lên máy 2.**
   - Không node nào có taint, và `failurePolicy=Fail`. Nếu pod Kyverno nằm trên máy 2 và đường hầm rớt, cả cụm không tạo được pod mới.
   - Sửa: thêm `--node-taint securepipe.lab/machine=m2:NoSchedule` vào `node.sh:141-143`, và thêm toleration vào `verify-node.sh:17-26`.
3. **[Major] `sp-wg0` là cửa lớp 3 vào host máy 1.**
   - `link-server.sh:33-37` không có lọc INPUT hay FORWARD. Vì vậy câu "phải qua pfSense" ở dòng 39 không đúng.
   - Catalyst M1 đã nêu điểm này, nhưng Stage 7 không gộp vào.
4. **[Nit] `cmd_check` có thể báo PASS sai.**
   - `node.sh:220` coi mọi lỗi kết nối là BLOCKED.
   - Host `dev` không có trong `PROBE_PORTS` (`topology.py:77-83`). Nếu không có gì nghe ở 192.168.1.50:22 thì dòng "BLOCKED" không chứng minh được gì về luật pfSense. Chưa kiểm chứng.
5. **[Nit]** Dòng 70 của tài liệu: chạy từ PowerShell thì `~` không bung ra. `apply-config.sh:11` dùng đường dẫn cứng. Tài liệu không nói phải chạy `apply-config.sh` trước `add-node.sh`.

## 3. Bộ thay đổi tối thiểu (reviewer đề xuất)

- **A [Blocker].** `node.sh` gọi `die` nếu 192.168.1, 10 hoặc 20.0/24 đang đi qua một interface không phải `sp-*`. Tài liệu ghi ràng buộc về subnet. Đổi ví dụ `192.168.1.23` trong `add-node.sh:6`.
- **B [Major].** Thêm khoảng 4 dòng iptables cho `sp-wg0` ở cả hai đầu: INPUT chỉ cho ESTABLISHED, ICMP và UDP 4789 đi vào từ `sp-wg0`; DROP 4789 đến từ interface khác; FORWARD `-i sp-wg0` thì DROP.
- **C [Major].** `up-net` chạy lại `sysctl` và `hosts_entry add`.
- **D [Major, rẻ].** Taint máy 2 và thêm toleration trong `verify-node.sh`.
- **E. Sửa tài liệu:**
  - [Blocker] Thêm khối "Trạng thái kiểm chứng".
  - [Major] Sửa dòng 40 (Kyverno) và dòng 39 (pfSense, tên node).
  - [Major] Thêm mục "Yêu cầu": ssh-keygen, amd64, Windows 11 22H2 trở lên, cổng 22, chạy `apply-config.sh` trước, chạy từ bash trong WSL máy 1.
  - [Major] Bổ sung Giới hạn: token và credential nằm lại trên máy 2, TOFU, IP DHCP, WSL tự tắt, chỉ hỗ trợ 1 máy, MTU 1600.
  - [Nit] Ghi địa chỉ đầy đủ.
- **Tùy chọn.** Đặt `endpoint` phía máy 2 trỏ về IP LAN của máy 1. Cách này cần mở UDP 51820 trên máy 1 (chưa kiểm chứng).
