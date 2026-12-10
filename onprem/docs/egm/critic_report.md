# Stage 7: Critic Review (FeatureRange, dòng 1..41)

- Reviewer: `egm-design` (standard feature-spec), `egm-structural` (standard feature-spec) và `egm-style`.
- Chế độ: chạy một lượt, không có vòng lặp review lại (uninterrupted).
- Ngữ cảnh bổ sung chỉ đưa cho `egm-design`: các số đo trên máy 1 ở Stage 5 Phần C (token, socket 4789, vị trí Kyverno, máy 2 giả lập).

Kết quả từng reviewer:
- design: 3 Blocker, 7 Major, 3 Nit
- structural: 3 Blocker, 5 Major, 4 Nit
- style: 0 Blocker, 6 Major, 7 Nit

Bảng dưới đã gộp các phát hiện trùng nhau giữa ba reviewer.

## Blocker

| ID | Phát hiện | Trích trong tài liệu | Bằng chứng | Nguồn |
|---|---|---|---|---|
| C-B1 | Route `192.168.1.0/24 via 192.168.20.1` trên máy 2 sẽ cướp đường LAN thật nếu wifi nhà dùng 192.168.1.0/24. Khi đó gói WireGuard và SSH trả về máy 1 đi vào chính đường hầm. | dòng 37 "qua mạng LAN/wifi có sẵn" | `node.sh:92-94`, `topology.py` Dev=192.168.1.0/24. Chính ví dụ trong code dùng `root@192.168.1.23` (`add-node.sh:6`). | design |
| C-B2 | VXLAN nhận gói từ ngoài đường hầm, nên chữ "mã hoá" và câu "chỉ mang VLAN 200" không còn là ranh giới thật. | dòng 34 "mã hoá", dòng 38 | Đã đo trên máy 1: socket nghe `0.0.0.0:4789`. Máy 2 dùng cùng lệnh tạo VXLAN (`node.sh:74`), chưa đo trên máy 2. | design |
| C-B3 | Token join là token server đầy đủ, nằm lại vĩnh viễn trên máy 2, và đi qua SSH kiểu TOFU (tin host key lần đầu). | dòng 4 "một lệnh" | `add-node.sh:43`, `node-token` là symlink tới `server/token` (đã đo). `node.sh:140`, `add-node.sh:27` `accept-new`. | design |
| C-B4 | Không phân biệt được điều đã kiểm trên máy thật với điều mới là thiết kế. | dòng 6-9, 37-40 | RUNLOG: "Chưa làm: máy 2 thật". | structural, design M4 |
| C-B5 | Thiếu mục "Phương án đã cân nhắc", là mục bắt buộc của feature-spec-standard. Các phương án nên nêu: L3 routing qua pfSense, flannel `wireguard-native`, Tailscale, cluster riêng. | toàn bộ 1-41 | — | structural, design M7 |
| C-B6 | Thiếu mô hình bảo mật: máy 2 bị chiếm quyền thì kẻ tấn công lấy được gì. | dòng 39-40 | — | structural |

## Major

| ID | Phát hiện | Trích | Bằng chứng | Nguồn |
|---|---|---|---|---|
| C-M1 | Câu "Kyverno chạy trên control plane" sai. Lý do nêu ra cũng sai: chính sách áp lên mọi node vì đó là webhook của API server, không phải vì vị trí của pod Kyverno. Câu "không bao giờ chạy được" nói quá: root trên máy 2 vẫn chạy được `ctr run` hoặc static pod. | dòng 19, 40 | Đã đo: admission-controller chạy trên agent-2, không node nào có taint, failurePolicy=Fail. | design, style M1/M2, structural B3 |
| C-M2 | Câu "chỉ được mở Harbor:443" chỉ đúng với lưu lượng liên vùng và chiều ra. Trong VLAN 200, máy 2 có toàn quyền L2 tới .100 (6443/10250) và .1, và không có lọc MAC/ARP. Chiều vào Dev→.104:80/443 cũng đang mở. | dòng 39 | `topology.py:73`, luật same-zone. `link-server.sh:39-41` chỉ lọc VLAN. | design, structural M5 |
| C-M3 | Câu "Phải qua pfSense" chỉ đúng với các dải lab. Default route của máy 2 và pod trên máy 2 vẫn đi thẳng ra wifi. | dòng 39 | `node.sh:92-94` | design |
| C-M4 | "Một lệnh" che đi các điều kiện tiên quyết: khóa SSH, root, apt, amd64, Internet, UDP 51820 vào được, chế độ mirrored. | dòng 4 | `add-node.sh:27`, `node.sh:50-51,131-132` | design, structural M2/M3, style N4 |
| C-M5 | Máy 1 không tự bền qua khởi động lại. `wait_gateway` thoát sau 60 giây. IP DHCP của máy 2 bị lưu cứng. Sysctl mất khi khởi động lại. | dòng 37 | `link-server.sh:42,64`, `node.sh:101-106`, RUNLOG | design, structural M4 |
| C-M6 | Thiếu các mục Mục tiêu, Ngoài phạm vi, Giả định, Hành vi khi lỗi. | dòng 3-4 | Chỉ một node, IP `.104` và `/30` cứng (`node.sh:27,30`) | structural M1/M3/M4 |
| C-M7 | Cùng một node có hai tên `k3s-worker-m2` và `sp-node-m2` mà không có giải thích. | dòng 31 và 39 | `topology.py:58`, `node.sh:33` | style M3, structural M5 |
| C-M8 | Số đo RAM không có nguồn và điều kiện đo. Con số 160 MB đo trong container. Con số 11 GB không có trong RUNLOG. | dòng 8-9 | RUNLOG chỉ ghi "RAM node khoảng 162 MB". | style M6, structural N4, design M4 |
| C-M9 | Câu "Không thấy VLAN 10/100 ở lớp 2" và "không cần…" là ý đồ thiết kế viết như đã kiểm. | dòng 37-38, 9 | Không có phép thử L2 nào. | style M4/M5 |

## Nit

- Dòng 16: "192.168.x.1" là placeholder. Dòng 18-19: ".10.40", ".20.100" là địa chỉ viết tắt. Nên ghi địa chỉ đầy đủ. (cả 3 reviewer)
- Dòng 39: tài liệu không nói cần chạy `apply-config.sh` trước khi `add-node.sh`. Nếu bỏ bước này, `node.sh check` sẽ fail. (design N2)
- Dòng 9: "không cần Docker", nhưng `node.sh:95-98` vẫn xử lý trường hợp máy có Docker. (design N3)
- Dòng 3: chữ "Yêu cầu" nên là "Mục tiêu". Dòng 6: cột "Vai" đang chứa danh sách VLAN. Có thuật ngữ Anh–Việt chưa định nghĩa (trunk, VXLAN, control plane). Dòng 21: "cổng trunk" nhưng chỉ mang một VLAN. (style)
- Cấu trúc tiêu đề: các khẳng định bảo mật đang nằm dưới H2 "Sơ đồ". (structural N1)

## Thứ tự H2 đề xuất (structural)

Mục tiêu → Ngoài phạm vi → Trạng thái kiểm chứng → Kiến trúc → Phương án đã cân nhắc → Mô hình bảo mật → Hành vi khi lỗi → Giả định.

## Chưa kiểm chứng (reviewer nêu)

- Socket 4789 và flannel 8472 trên máy 2 có nghe trên card wifi không.
- Container trên máy 1 có gửi được UDP tới host:4789 không.
- Quyền của tài khoản trong `registries.yaml`.
- Gói phân mảnh và AP isolation trên wifi thật.
- Đường đi ra ngoài (egress) của các worker trên máy 1.
