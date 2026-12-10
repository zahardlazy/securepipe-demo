# Stage 6: Comprehension Test

- Reviewer: `egm-comprehension`. Reviewer chỉ đọc tài liệu, không dùng document standard và không đọc code.
- Phạm vi: FeatureRange gồm dòng 1..41, DetailedRange gồm dòng 42..125 của `onprem/docs/multihost.md` (commit `afe2246`).

## Paraphrase: FeatureRange

Lab SecurePipe trước đây chạy trên một máy, nay chia ra hai máy.

Máy 1 là máy lớn. Nó chạy pfSense, một switch Linux 802.1Q có ba VLAN 10/100/200, các dịch vụ bảo mật và CI (GitLab, Runner, Vault, Harbor, SonarQube, DefectDojo), cụm K3s gồm control plane và 3 worker, và Kyverno. Tổng RAM khoảng 11 GB.

Máy 2 là máy nhỏ, chỉ chạy k3s agent cùng containerd. Nó tốn khoảng 160 MB RAM khi chưa có pod app, chỉ thuộc VLAN 200 (Prod), và được thêm vào bằng "một lệnh".

Hai máy nối nhau bằng WireGuard (UDP 51820) qua LAN hoặc wifi sẵn có. Bên trong đường hầm có một cổng VXLAN gắn vào switch của máy 1. Cổng này chỉ mang VLAN 200, nên ở lớp 2 máy 2 không thấy VLAN 10 hay VLAN 100. Muốn sang vùng khác, máy 2 phải đi qua pfSense (192.168.20.1). Luật pfSense sinh ra từ `vlan-lab/topology.py` và chỉ cho node mới tới Harbor:443. Kyverno chạy trên control plane nên áp dụng cho cả node mới. Tài liệu cam kết image chưa ký "không bao giờ" chạy được trên máy 2.

## Paraphrase: DetailedRange

**Trên máy 2** (Windows, làm một lần, khoảng 10 phút), người vận hành làm các việc sau:
- Cài WSL Ubuntu 24.04.
- Mở firewall Hyper-V cho TCP 22 và UDP 51820.
- Đặt `.wslconfig` ở chế độ mirrored, cấp 6 GB RAM.
- Khởi động lại WSL.
- Cài và bật openssh-server.
- Dán public key `securepipe_node2.pub` của máy 1 vào `/root/.ssh/authorized_keys`.

Nếu máy 2 chạy Linux thật thì chỉ cần hai lệnh cuối.

**Trên máy 1**, người vận hành chạy `install-lab.sh` và `install-vlan.sh` một lần. Từ đó các dịch vụ tự lên khi máy khởi động. Khi topology đổi thì chạy `apply-config.sh` để nạp lại luật pfSense.

Sau đó chạy `add-node.sh ssh root@<IP máy 2>`. Lệnh này làm các việc sau:
- Chép token join, CA và cấu hình registry sang máy 2.
- Trao đổi khóa và dựng WireGuard.
- Dựng VLAN 200.
- Tải k3s, có kiểm sha256.
- Chờ node Ready.
- Kiểm cách ly vùng.

Bí mật không được in ra, và token bị xóa sau khi join. Cuối cùng, `verify-node.sh` kiểm tra kết quả.

**Lần chạy 2026-12-10** dùng máy 2 giả lập bằng container Ubuntu trên mạng 172.30.0.0/24. Tài liệu nói lần chạy này chứng minh được:
- Node join và Ready.
- Chỉ Harbor:443 mở; Vault, GitLab, SonarQube và Dev đều bị chặn.
- Image đã ký chạy được trên máy 2.
- Máy 1 gọi được pod trên máy 2.
- Image chưa ký và image có tag trỏ lại digest khác đều bị từ chối. Kết quả 4 PASS / 0 FAIL.

Lần join đầu mất vài phút vì phải tải k3s; các lần sau khoảng 20 giây.

**Giới hạn:**
- VLAN 802.1Q thật chỉ có trong máy 1.
- Đường hầm và luật trên máy 1 không tự dựng lại khi WSL khởi động lại; phải chạy lại `add-node.sh`.
- Wifi có client isolation thì dùng hotspot điện thoại.

## Findings

Không có Blocker vì lý do không hiểu được: reviewer viết được paraphrase cho cả hai phạm vi.

| # | Mức | Phạm vi / trích dẫn | Vấn đề |
|---|---|---|---|
| 1 | Major | dòng 4 so với 44-71: "được thêm vào bằng **một lệnh**" và "làm 1 lần, khoảng 10 phút" | Phải làm khoảng 7 lệnh cộng một file cấu hình trên máy 2, chép key bằng tay, và chạy 2 script trên máy 1. FeatureRange không nói "một lệnh" không tính những việc này. |
| 2 | Major | dòng 93, 96: "máy 2 giả lập bằng container…", "endpoint 172.30.0.2" | Bằng chứng lấy từ container trên mạng riêng, không phải Windows/WSL mirrored qua wifi. Các con số 160 MB và 10 phút không có bằng chứng. Tài liệu không nói máy 1 trong lần chạy là máy nào. |
| 3 | Major | dòng 108 so với 118: "[add-node  18s] DONE" và "Join lần đầu… mất vài phút" | Log không có dòng tải k3s hay kiểm sha256. Không rõ log này là join lần đầu hay join lại. |
| 4 | Major | dòng 39 so với 31/100/110: `k3s-worker-m2` và `sp-node-m2` | Hai tên cho cùng một node, không có câu giải thích. |
| 5 | Major | dòng 40: "Image chưa ký sẽ không bao giờ chạy được trên máy 2." | Chỉ có 2 ca DENIED. Không nói gì về fail-open hay fail-closed, về việc chạy container trực tiếp bằng containerd, hay về nghĩa của "repoint". |
| 6 | Major | dòng 38: "Máy 2 không thấy được VLAN 10 hay VLAN 100 ở lớp 2." | Không có phép thử lớp 2 nào. Các phép thử chỉ là TCP ở lớp 3. |
| 7 | Major | dòng 61, 65-71, 75-76 | Thiếu các thông tin sau: tạo khóa `securepipe_node2` thế nào; chạy install script bằng lệnh gì; máy 1 cũng là WSL; chạy add-node từ đâu; nghĩa của đối số `ssh`; "IP máy 2" là IP nào. |
| 8 | Major | dòng 67 so với 124: "tự lên khi boot" và "chưa tự dựng lại" | Không rõ thứ gì tự lên lại. Không rõ trạng thái node trước khi chạy lại `add-node.sh`, và việc chạy lại có join lại node hay không. |
| 9 | Nit | dòng 17-31, 39, 66-67, 97, 106, 124 | Các tên `sp-*`, lab CA, `securepipe-node.service` và vùng Dev không được định nghĩa. Không có bảng ánh xạ VLAN sang subnet. "192.168.x.1" và ".10.40" là cách viết tắt. |
| 10 | Nit | dòng 4, 8, 18 | Runner và DefectDojo có trong bảng nhưng không có trong sơ đồ. |
| 11 | Nit | dòng 111-119 | Không nói máy 2 phân giải `harbor.lab.local` bằng gì. Digest bị cắt ngắn. |
| 12 | Nit | dòng 85: "Token bị xóa khỏi thư mục tạm sau khi join." | Không nói thư mục tạm nằm trên máy nào, token có hết hạn không, và không có bước kiểm nào. |
| 13 | Nit | dòng 63: "Máy 2 là Linux thật thì… chỉ làm hai dòng cuối." | Thiếu firewall, thiếu yêu cầu về hệ điều hành và systemd. |
| 14 | Nit | dòng 49-50, 56 | GUID VMCreatorId không được giải thích. Mức 6 GB RAM không có lý do. |

## Ghi chú của người điều phối

Có 3 điểm đã đối chiếu với code. Code nằm ngoài phạm vi của reviewer Stage 6.

- **Finding 12.** Token được chép vào `/var/lib/securepipe-node/token` (`node.sh:140`) và nằm lại vĩnh viễn trên máy. Đó chính là token server: `node-token` là symlink tới `server/token`.
- **Finding 11.** `node.sh:112` ghi `192.168.10.40 harbor.lab.local` vào `/etc/hosts`.
- **Finding 4.** `k3s-worker-m2` là tên host trong `topology.py:58`. `sp-node-m2` là `NODE_NAME` trong k3s (`node.sh:33`).
