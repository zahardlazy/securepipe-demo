# Xử lý báo cáo EGM cho `multihost.md`

- **Báo cáo gốc:** [consolidated_review_report.md](consolidated_review_report.md). Báo cáo do một phiên riêng sinh ra bằng plugin Elephant-Goldfish Model, với các reviewer không đọc hội thoại lúc làm. Bản được review là commit `afe2246`.
- **Kiểm lại:** sau khi sửa, chạy lại toàn bộ trên một container máy 2 tạo mới hoàn toàn, chưa cài gói và chưa có k3s.
- **Kết quả kiểm lại:** `add-node.sh` xong trong 49 giây; `verify-node.sh` cho 5 PASS / 0 FAIL. Log nằm trong [../multihost.md](../multihost.md).

| Mục | Mức | Đã sửa | Bằng chứng |
|---|---|---|---|
| T1 tài liệu nói quá | Blocker | Thêm bảng "Trạng thái kiểm tra" chia đã chạy / chưa chạy. Dán log nguyên văn của lần join đầu trên máy trống. Ghi rõ con số đo trong container. | `multihost.md`, mục đầu và mục "Kết quả" |
| T2 dải lab đè LAN | Blocker | `node.sh` có thêm `preflight_ranges`: dừng nếu interface hoặc route không phải `sp-*` trùng 192.168.1/10/20.0/24 hoặc 10.77.0.0/30. Đổi IP ví dụ sang 192.168.50.x. | Thử interface 192.168.1.23/24: dừng, exit 1, không đổi gì |
| T3 thiếu bước | Blocker | Viết lại thành 5 bước, ghi máy, shell và user cho từng bước. Thêm bước tạo khóa SSH. `apply-config.sh` thành bước 3. `add-node.sh` tự kiểm điều kiện: khóa, cluster, fabric, luật pfSense. | `add-node.sh` dừng với "pfSense has no rules for machine 2" nếu bỏ bước 3 |
| T4 token server | Major | Dùng bootstrap token một lần (`k3s token create --ttl 30m`) và xóa ngay khi node Ready. Token server không rời máy 1. `trap` luôn xóa `/root/securepipe-node`. Ghim host key qua `HOSTKEY=` cộng `StrictHostKeyChecking=yes`. | Thử: xóa token rồi khởi động lại agent, node vẫn Ready và lease được gia hạn. Log "join token deleted on the server" |
| T5 đường hầm mở | Major | Thêm chain `SP-WG-IN` ở cả hai đầu: qua `sp-wg0` chỉ nhận VXLAN, ICMP và gói ESTABLISHED; UDP 4789 từ ngoài hầm bị DROP; FORWARD từ hầm bị DROP. Thêm `raw PREROUTING` DROP mọi TCP từ hầm, để Docker DNAT không đi vòng qua được. | `machine-1-host 10.77.0.1:443 BLOCKED`. Trước khi sửa, cổng 0.0.0.0:443 của máy 1 gọi được |
| T6 câu Kyverno sai | Major | Sửa câu trong tài liệu: Kyverno là webhook của API server. Thêm taint `m2:NoSchedule` cho node và toleration trong test. DENY chỉ tính khi đúng policy và lý do "no matching signatures". Thêm vào Giới hạn: root trên máy 2 vẫn chạy được `ctr`. | Image không tồn tại cho lý do "failed to fetch", nay bị tính FAIL |
| T7 không tự lên lại | Major | `up-net` chạy lại sysctl và dòng hosts. Tự đặt `generateHosts=false` trên WSL. Tài liệu có thêm IP cố định cho máy 2 và việc WSL tự tắt. | Thử `up-net` sau khi xóa hosts và hạ sysctl: cả hai được khôi phục |
| T8 khôi phục máy 1 | Major | `link-server.sh install` tạo `securepipe-link.service`, chạy `reup` sau khi fabric lên. `add-node.sh` gọi bước này ở nhánh ssh. Sysctl chuyển vào `link-server.sh up`. | `systemctl restart securepipe-link`: máy 2 lại ping được pfSense |
| T9 điều kiện tiên quyết | Major | Thêm mục "Điều kiện": phiên bản Windows/WSL, amd64 (`node.sh` dừng nếu không đúng), cổng 22 bị OpenSSH chiếm, ufw, dữ liệu demo cho verify, cách lấy `<IP máy 2>`. | `multihost.md` |
| T10 MTU | Major | Giữ MTU 1600. `node.sh check` thêm `ping -M do -s 1472` tới pfSense. | "1500-byte frames … OK" |
| T11 cách ly yếu | Major | Kiểm từ trong VLAN 100 trước để chứng minh dịch vụ đang nghe, rồi mới kiểm từ máy 2. Bỏ ca Dev 192.168.1.50 vì không có gì nghe ở đó. Pod đặt `imagePullPolicy: Always` và kiểm event `Pulled`. | Có các dòng "baseline … listening" và "Successfully pulled" |
| T12 xử lý lỗi | Major | Thêm bảng 10 thông báo lỗi kèm cách xử lý, và mục gỡ node. Khi lỗi, in output của máy 2 thay vì xóa. | `multihost.md` |
| T13 thay đổi hệ thống | Major | Thêm bảng liệt kê mọi thay đổi trên máy 1 và máy 2. Ghi rõ sha256 không xác thực nguồn. | `multihost.md`, bước 4 |
| T14 tên gọi | Major | Thống nhất tên `sp-node-m2` / `k3s-worker-m2`. Sơ đồ ghi địa chỉ đầy đủ, có thêm Runner và DefectDojo. | `multihost.md` |
| Nit | Nit | Thêm cách đọc log, giải thích GUID, `memory=6GB`, thời gian chờ 300 giây, các tùy chọn `ENDPOINT`/`NODE_NAME`/`KUBECTL`, "phần lớn router", và ca kiểm `.104` trong `test_vlan_topology.py`. | Unit test 23 OK |

## Chưa xử lý

- Máy 2 thật (Windows, nối bằng SSH qua wifi), cùng systemd trên máy 2 thật: đang chờ người dùng chuẩn bị máy 2.
- Thử tấn công từ máy 2.
- Không có vòng review EGM thứ hai.
