# Stage 9: Implementation Readiness (DetailedRange, dòng 42..125)

- Reviewer: `egm-implementation-readiness` (IR), `egm-codebase-details` (CD), `egm-style` (ST). Hai reviewer IR và CD dùng implementation-readiness-standard.
- Chạy một lượt, không có vòng review lại.
- Kết luận của cả ba reviewer: **CHƯA SẴN SÀNG**. Một người vận hành trên phần cứng thật không thể làm theo dòng 42..125 mà không phải đoán.

## Blocker

| ID | Phát hiện | Trích trong tài liệu | Bằng chứng trong code | Nguồn |
|---|---|---|---|---|
| R-B1 | Log trong tài liệu đã bị cắt bớt, và là log của lần join **lặp lại** ở chế độ `docker`, không phải lần join đầu. Thiếu các dòng `[link] tunnel up`, `waiting for … Ready`, `get node -o wide`, `k3s … installed (checksum verified)`. | "## Kết quả đã chạy…", dòng 95-116 | `link-server.sh:44`, `add-node.sh:63,68`, `node.sh:129,136`. RUNLOG ghi lệnh đã chạy là `add-node.sh docker sp-m2sim 172.30.0.2` | CD B1, IR M9 |
| R-B2 | Câu "Token bị xóa khỏi thư mục tạm sau khi join" sai so với code. Token server vẫn nằm lại ở `/var/lib/securepipe-node/token`. Credential Harbor nằm ở `/etc/rancher/k3s/registries.yaml`. Khi join hỏng, token còn lại ở `/root/securepipe-node`. | dòng 85 | `add-node.sh:43,59,61`, `node.sh:122,140,151`. `node-token` là symlink tới `server/token` (đo trên máy 1). | CD B2, IR N1 |
| R-B3 | Hai kết quả PASS DENIED không chứng minh gì về máy 2: webhook từ chối pod trước khi lập lịch, nên `nodeSelector` không có tác dụng. Lệnh grep chấp nhận mọi kiểu "admission webhook" từ chối, kể cả khi image không tồn tại. Thông báo lỗi bị cắt ở dấu chấm. | dòng 113-114 | `verify-node.sh:23,49,50` | CD B3 |
| R-B4 | "~20 giây" không đo thời gian join. Node đã Ready từ giây thứ 2 vì trạng thái `Ready=True` còn lại từ lần trước. Phần lớn thời gian còn lại là 4 lần `timeout 4` của bước `check`. | dòng 82, 118, 124 | `add-node.sh:64-65`, `node.sh:182-184,220` | CD B4, ST M7 |
| R-B5 | Không có bước tạo khóa `~/.ssh/securepipe_node2`. `BatchMode=yes` nên lệnh dừng ngay với lỗi "cannot reach". | dòng 61 | `add-node.sh:27,39` | IR B1, CD M2, ST M2 |
| R-B6 | Không cảnh báo khi dải lab trùng với LAN/wifi. Route `192.168.1.0/24` sẽ thay route LAN. Chính ví dụ trong code dùng `192.168.1.23`. | dòng 76 | `node.sh:92-94`, `add-node.sh:6` | IR B2 (trùng với C-B1) |
| R-B7 | Không nói phải chạy `apply-config.sh` **trước** `add-node.sh`. Nếu bỏ bước này, Harbor bị BLOCKED, `check` trả về 1, và `set -e` làm `add-node` thất bại. | dòng 68-71 | `topology.py:58,73-74`, `node.sh:224`, `apply-config.sh:7,21` | IR B3, CD M3 |
| R-B8 | Không nói chạy ở máy nào, trong shell nào, thư mục nào, bằng user nào. Đường dẫn tương đối và `~` chỉ đúng khi chạy trong bash WSL của user lab. | dòng 58, 70, 76, 90 | `add-node.sh:4,15,22`, `apply-config.sh:11` | IR B4, CD M4, ST M1/M3/M4/M5 |

## Major

| ID | Phát hiện | Bằng chứng | Nguồn |
|---|---|---|---|
| R-M1 | Máy 1 thiếu checklist điều kiện tiên quyết: container `k3d-securepipe-server-0`, `lab-certs`, `secrets/registries.yaml`, kubectl, bridge `sp-br-trunk`, VM pfSense, WSL interop. | `add-node.sh:15,22,43-45`, `link-server.sh:31`, `apply-config.sh:13` | IR M1, CD M2 |
| R-M2 | Không giải thích `<IP máy 2>` là gì và lấy ở đâu. IP do DHCP cấp có thể đổi. | `add-node.sh:26`, `link-server.sh:42` | IR M2, ST M6 |
| R-M3 | WSL trên máy 2 tự tắt khi rảnh và không tự khởi động lại (chưa kiểm chứng). `/etc/hosts` bị sinh lại: máy 1 phải tự đặt `generateHosts=false`, đã kiểm. Trên máy 2 mới cài, giá trị mặc định là `true`, và tài liệu không có bước tắt. | `/etc/wsl.conf` máy 1, `node.sh:110-124` | IR M3, Stage 8 |
| R-M4 | Máy 2 thiếu điều kiện tiên quyết: Windows 11 22H2 trở lên, WSL 2.0.9 trở lên, phải khởi động lại sau `wsl --install`, chỉ chạy được amd64, cổng 22 không bị Windows OpenSSH chiếm. Với Linux thật thì cần mở ufw và có apt + systemd. | `node.sh:50-51,132` | IR M4/N4, CD N3, ST N5 |
| R-M5 | MTU 1600 dựa vào việc phân mảnh gói UDP lớp ngoài, chưa thử qua wifi thật. | `node.sh:70-72`, `link-server.sh:37` | IR M5 |
| R-M6 | Không có bảng "thông báo lỗi → nguyên nhân → lệnh xử lý". Khi `link-server` hỏng, file `node.log` bị trap xóa mất. | `add-node.sh:39,42,53,58,69`, `link-server.sh:47`, `node.sh:106,224` | IR M6 |
| R-M7 | Không có hướng dẫn gỡ node hoặc làm lại. Code đã có `node.sh status/down` và `link-server.sh status/down/reup` nhưng tài liệu không dùng tới. | `link-server.sh:61-67`, `node.sh:245-254` | IR M7, CD M6 |
| R-M8 | Thiếu điều kiện tiên quyết và tiêu chí đạt cho `verify-node.sh`: deployment `securepipe-app`, secret `harbor-pull`, có sẵn các image `task3-*`, và kết quả phải là `4 PASS / 0 FAIL`. | `verify-node.sh:16,24,39,44-45,57` | IR M8 |
| R-M9 | Danh sách "Lệnh này tự làm" bỏ sót nhiều thay đổi hệ thống: cài apt, thêm CA vào trust store, sửa `/etc/hosts`, thêm iptables, thêm route, tạo unit systemd, gắn label. | `node.sh:42-56,92-98,117-124,143-178`, `link-server.sh:23,33-42` | CD M1 |
| R-M10 | "kiểm sha256" chỉ phát hiện file tải hỏng, không xác thực nguồn. Bước này bị bỏ qua nếu k3s đã có sẵn. Chỉ hỗ trợ amd64. | `node.sh:26,129-133` | CD M5 |
| R-M11 | Cách khôi phục ở dòng 124 chưa đủ và chưa từng chạy. `link-server.sh reup` có sẵn nhưng tài liệu không nhắc. Sysctl trên máy 1 mất sau reboot. `up-net` không chạy lại sysctl và `hosts_entry`. Không có `endpoint` phía máy 2. | `link-server.sh:64`, `node.sh:67-68,248`, RUNLOG | CD M6/M7, ST M9 |
| R-M12 | "Image app được kéo từ Harbor qua pfSense" không có bằng chứng: vì là lần chạy lặp lại, image có thể đã có trong cache. | `verify-node.sh:32` | CD M8 |
| R-M13 | Kết quả BLOCKED không phân biệt được "pfSense chặn" với "không có ai nghe ở đó". Người điều phối đã kiểm: không thấy container nào giữ `192.168.1.50`. | `node.sh:220` | CD M9, Stage 8 |
| R-M14 | Tiêu đề kết quả và các con số thời gian (10 phút, vài phút, 20 giây) được viết như sự thật đã đo. | dòng 44, 93, 118, 124 | ST M7/M8 |

## Nit

- Không nêu thời gian chờ tối đa 300 giây; không nhắc các tùy chọn `ENDPOINT`, `NODE_NAME`, `KUBECTL` (CD N1/N2).
- Test HTTP đặt cứng cổng 5000 và phụ thuộc vào timer cập nhật route (CD N4).
- Thiếu một dòng tiếng Việt hướng dẫn cách đọc log. Digest và thông báo lỗi bị cắt mà không ghi chú. "Kiểm" nên viết là "Kiểm tra". GUID và `memory=6GB` không được giải thích. Câu "Router wifi gia đình không hỗ trợ 802.1Q" nên viết "phần lớn" (ST N1-N8).
- Khi đổi sang hotspot, IP máy 2 đổi và có thể trùng dải lab (IR N6).

## Thứ tự bước tối thiểu (IR đề xuất)

1. Trên máy 1: kiểm checklist điều kiện tiên quyết, tạo khóa SSH.
2. Trên máy 2: làm các bước WSL hoặc Linux, kiểm dải mạng không trùng.
3. Trên máy 1: chạy `apply-config.sh --dry-run`, rồi `apply-config.sh`.
4. Trên máy 1, trong `~/securepipe-demo`: chạy `add-node.sh ssh root@<IP>`.
5. Chạy `verify-node.sh`, kết quả phải là `4 PASS / 0 FAIL`.
6. Thêm bảng xử lý lỗi và mục gỡ/làm lại.
