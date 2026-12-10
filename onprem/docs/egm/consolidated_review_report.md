# Báo cáo review gộp: `onprem/docs/multihost.md`

- **Bản được review:** `~/securepipe-demo/onprem/docs/multihost.md`, nhánh `onprem/shift`, commit `afe2246`. Đây là file ở checkout chính; worktree này đang ở commit cũ `1688a41`, chưa có file.
- **Ngày:** 2026-12-10.
- **Chế độ:** báo cáo gộp, chạy Stage 5 → 9 liền một lượt, không có vòng review lại.
- **Phạm vi:** FeatureRange là dòng 1..41, DetailedRange là dòng 42..125. Ranh giới đặt tại `## Các bước`.
- **Ngữ cảnh đối chiếu:** `onprem/multihost/*.sh`, `onprem/pfsense/apply-config.sh`, `onprem/vlan-lab/topology.py`, `onprem/tests/test_vlan_topology.py`, và mục RUNLOG ngày 2026-12-10.
- **Báo cáo từng stage:** [zoom_out_report.md](zoom_out_report.md), [comprehension_report.md](comprehension_report.md), [critic_report.md](critic_report.md), [intermediate_zoom_out_report.md](intermediate_zoom_out_report.md), [implementation_readiness_report.md](implementation_readiness_report.md).

## Kết luận

Tài liệu **nói quá** so với những gì đã kiểm. Nếu làm theo đúng tài liệu trên hai máy thật nối qua wifi, có **nhiều bước sẽ hỏng**.

- **Đã chứng minh:** kịch bản với máy 2 giả lập. Máy 2 giả lập là một container chạy chung kernel trên máy 1, nối bằng nhánh `docker` của `add-node.sh`, và đây là lần join lặp lại, không phải join lần đầu.
- **Chưa từng chạy:**
  - nhánh `ssh` của `add-node.sh`;
  - WSL mirrored trên máy 2;
  - đường wifi thật;
  - systemd và việc tự lên lại sau reboot.
- **Mục tiêu "image chưa ký vẫn bị chặn trên máy 2":** chỉ đúng với pod tạo qua Kubernetes API. Hai test DENY ra cùng kết quả dù máy 2 có mặt hay không.
- **Bảo mật đường hầm và token join:** có hai lỗ đã kiểm trên máy 1.
  - Token gửi sang máy 2 là **token server**, và nó nằm lại trên máy 2 vĩnh viễn.
  - Socket VXLAN nghe trên **`0.0.0.0:4789`**, không chỉ trong đường hầm.

## Sự kiện đã kiểm trên máy 1 (lệnh chỉ đọc, không in bí mật)

| Sự kiện | Kết quả |
|---|---|
| `server/node-token` và `agent-token` | Cả hai là symlink tới `server/token`, có dạng `K10…::server:…`. Không có agent token riêng. |
| Socket VXLAN | `ss -ulpn` cho thấy `0.0.0.0:4789`, dù interface được tạo với `local 10.77.0.1`. |
| Kyverno | admission-controller chạy trên `k3d-securepipe-agent-2-0`, background và cleanup chạy trên agent-3. Không node nào có taint. Webhook kiểm tài nguyên có `failurePolicy=Fail`. |
| `registries.yaml` | Có khóa `auth: username/password`. Chưa kiểm quyền của tài khoản này. |
| Node giả lập | `sp-node-m2` đang Ready, kernel `6.18.54.1-microsoft-standard-WSL2`, tức là dùng chung kernel với máy 1. |
| WSL máy 1 | `/etc/wsl.conf` có `generateHosts=false`, được đặt tay. Mặc định của WSL là `true`. |
| Dev `192.168.1.50` | Không thấy container nào giữ địa chỉ này. TCP 22 và ping từ máy 2 giả lập đều hết thời gian chờ. Chưa kết luận được, vì cách dò có thể bỏ sót container không có lệnh `ip`. |
| Kernel WSL máy 1 | `WIREGUARD=m`, `VXLAN=y`, `BRIDGE_VLAN_FILTERING=y`. |

## Hạng mục cần làm

Mỗi hạng mục ghi kèm chỗ trích trong `onprem/docs/multihost.md` (gọi tắt là "tài liệu") hoặc file code.

### 🔴 Blocker

**T1. Tài liệu ghi những điều chưa kiểm như đã kiểm.**
- Trích từ tài liệu:
  - "Image chưa ký sẽ không bao giờ chạy được trên máy 2"
  - "Các lần sau chỉ khoảng 20 giây"
  - "Máy 2 có systemd thì tự lên lại"
  - "khoảng 10 phút"
  - cột "RAM đo được"
- Bằng chứng:
  - RUNLOG ghi "Chưa làm: máy 2 thật".
  - Log trong tài liệu (dòng 95-116) thiếu các dòng `k3s … installed (checksum verified)` (`node.sh:136`), `[link] tunnel up` (`link-server.sh:44`), `waiting for … Ready` và `get node -o wide` (`add-node.sh:63,68`). Nghĩa là log đã bị cắt, và đây là lần join lặp lại.
  - Con số "~20 giây" không đo thời gian join. Node báo Ready từ giây thứ 2 vì trạng thái `Ready=True` còn lại từ lần trước. Thời gian còn lại chủ yếu là 4 lần `timeout 4` trong bước `check` (`node.sh:220`).
- Sửa:
  - Thêm khối "Trạng thái kiểm chứng" ở đầu tài liệu, chia hai phần "đã chạy" và "chưa chạy".
  - Dán log nguyên văn và ghi rõ lệnh đã chạy (`add-node.sh docker sp-m2sim 172.30.0.2`).
  - Ghi các con số thời gian và RAM là "ước lượng" hoặc "đo trong container".

**T2. Route lab đè lên LAN/wifi thật.**
- Code: `node.sh:92-94` chạy `ip route replace 192.168.1.0/24 via 192.168.20.1`. Chính ví dụ trong `add-node.sh:6` là `root@192.168.1.23`.
- Dải `192.168.1.0/24` rất phổ biến trên wifi nhà. Khi trùng, gói WireGuard và SSH trả về máy 1 sẽ đi vào chính đường hầm, và đường hầm sập.
- Máy 2 không đặt `endpoint` (`node.sh:67-68`).
- Cơ chế này rõ từ code, nhưng chưa thử trên máy 2.
- Sửa:
  - `node.sh` dừng (`die`) nếu dải 192.168.1, 10 hoặc 20.0/24, hoặc 10.77.0.0/30, đang đi qua một interface không phải `sp-*`.
  - Tài liệu ghi rõ ràng buộc về dải mạng.
  - Đổi ví dụ `192.168.1.23`.

**T3. Thiếu bước bắt buộc và thứ tự bước, nên người mới không chạy được.**
- Không có bước tạo khóa `~/.ssh/securepipe_node2`. Vì `BatchMode=yes`, `add-node.sh` dừng với lỗi "cannot reach" (`add-node.sh:27,39`).
- Không nói phải chạy `apply-config.sh` **trước** `add-node.sh`. Nếu bỏ bước này, Harbor bị BLOCKED, `check` trả về 1, và `set -e` làm `add-node` thất bại (`node.sh:224`, `topology.py:58,73-74`).
- Không nói chạy ở máy nào, trong shell nào, thư mục nào, bằng user nào:
  - dòng 76 và 90 dùng đường dẫn tương đối;
  - dòng 70 dùng `~`, chỉ đúng khi gọi từ bash của user lab;
  - `apply-config.sh:11` đặt cứng `/home/starfall`.
- Sửa: viết lại thành 6 bước đánh số, mỗi bước ghi "máy / shell / thư mục / user":
  1. Máy 1: kiểm điều kiện tiên quyết, chạy `ssh-keygen`.
  2. Máy 2: cài và cấu hình.
  3. Máy 1: `apply-config.sh --dry-run`, rồi `apply-config.sh`.
  4. Máy 1: `add-node.sh`.
  5. `verify-node.sh`, kết quả phải là `4 PASS / 0 FAIL`.
  6. Xử lý lỗi và gỡ node.

### 🟡 Major

**T4. Token join là token server và nằm lại trên máy 2.**
- Tài liệu viết: "Token bị xóa khỏi thư mục tạm sau khi join."
- Thực tế:
  - `add-node.sh:43` lấy `node-token`. Đã kiểm: đó là symlink tới token server.
  - `node.sh:140` lưu token vào `/var/lib/securepipe-node/token`, và giữ vĩnh viễn.
  - `node.sh:122` đặt credential Harbor vào `/etc/rancher/k3s/registries.yaml`.
  - Khi join hỏng, token còn lại trong `/root/securepipe-node` (`add-node.sh:59`).
  - `accept-new` nghĩa là tin host key ở lần kết nối đầu (TOFU) qua wifi (`add-node.sh:27`).
- Theo tài liệu k3s, token server cho phép join làm server và đọc bootstrap data. Vì vậy root trên máy 2 coi như kiểm soát được cluster, và vượt được Kyverno. Điểm này chưa thử tấn công trên lab.
- Sửa, mức tối thiểu (Stage 8 đề xuất):
  - Sửa câu trong tài liệu cho đúng.
  - Thêm vào mục Giới hạn: "máy 2 bị chiếm thì coi như cluster bị chiếm".
  - Thêm `trap` để xóa `/root/securepipe-node` cả khi script lỗi.
  - Ghim host key trước khi chạy.
- Sửa, mức đầy đủ: dùng `--agent-token` riêng trên server. Điểm này chưa kiểm chứng: đổi token trên cụm k3d đang chạy có làm các agent hiện tại join lại không.

**T5. Đường hầm không phải ranh giới duy nhất.**
- Đã kiểm trên máy 1: VXLAN nghe trên `0.0.0.0:4789`. Máy 2 dùng cùng lệnh tạo VXLAN (`node.sh:74`).
- `sp-wg0` (10.77.0.1) là cửa lớp 3 vào thẳng host máy 1, không qua pfSense. Không có lọc INPUT hay FORWARD nào (`link-server.sh:33-41`).
- Câu "Máy 2 muốn sang vùng khác thì phải qua pfSense" vì vậy không đúng. Default route của máy 2 vẫn là wifi, và `cmd_check` không thử 10.77.0.1 hay 172.18.x.
- Sửa: thêm khoảng 4 dòng iptables ở cả hai đầu:
  - INPUT từ `sp-wg0`: chỉ cho ESTABLISHED, ICMP và UDP 4789.
  - DROP UDP 4789 nếu đến từ interface khác `sp-wg0`.
  - FORWARD `-i sp-wg0`: DROP.
- Đồng thời thêm các ca deny cho 10.77.0.1 vào `cmd_check`, và sửa câu ở dòng 39 thành "ra khỏi VLAN 200 chỉ được Harbor:443".

**T6. Câu về Kyverno sai, và lời hứa "không bao giờ" quá rộng.**
- Tài liệu viết: "Kyverno chạy trên control plane nên áp cho cả node mới."
- Thực tế (đã kiểm):
  - Kyverno chạy trên agent-2, không phải control plane.
  - Chính sách áp lên mọi node vì Kyverno là webhook của API server, không phụ thuộc pod Kyverno nằm ở đâu.
  - Root trên máy 2 vẫn chạy được image chưa ký bằng `ctr run` hoặc static pod.
- `verify-node.sh` có hai vấn đề:
  - Hai test DENY bị webhook từ chối trước khi xếp lịch, nên không liên quan gì đến máy 2.
  - `grep "admission webhook"` chấp nhận mọi kiểu từ chối, kể cả khi image không tồn tại (`verify-node.sh:23,49-50`).
- Không node nào có taint, nên Kyverno có thể bị xếp lên máy 2. Khi đó, với `failurePolicy=Fail`, nếu máy 2 rớt mạng thì cả cluster không tạo được pod mới.
- Sửa:
  - Viết lại câu ở dòng 40.
  - Thêm `--node-taint securepipe.lab/machine=m2:NoSchedule` (`node.sh:141-143`) và toleration trong `verify-node.sh`.
  - Chỉ khớp lỗi theo tên policy `verify-securepipe-images`.
  - Thêm một test có ý nghĩa với máy 2: pod đã ký, ghim vào máy 2, phải chạy được. Test này đã có.

**T7. Máy 2 không tự lên lại như tài liệu hứa.**
- Tài liệu viết: "Máy 2 có systemd thì tự lên lại nhờ `securepipe-node.service`."
- Thực tế: `up-net` (`node.sh:150,248`) không chạy lại `sysctl` inotify (`node.sh:55-56`, comment nói containerd sẽ lỗi nếu thiếu) và không chạy lại `hosts_entry`.
- Trên WSL mặc định `generateHosts=true`, nên dòng `harbor.lab.local` mất sau mỗi lần khởi động. Đã kiểm: máy 1 phải tự đặt `false`.
- WSL trên máy 2 tự tắt khi rảnh và không tự bật cùng Windows (chưa kiểm chứng).
- Không có `endpoint` phía máy 2, và IP DHCP của máy 2 có thể đổi.
- Sửa:
  - Thêm khoảng 2 dòng vào `up-net`.
  - Thêm bước đặt `generateHosts=false` trên máy 2.
  - Ghi cách giữ WSL máy 2 luôn chạy (chưa kiểm chứng).
  - Đặt IP tĩnh hoặc DHCP reservation cho máy 2.

**T8. Cách khôi phục phía máy 1 bỏ qua code đã có sẵn.**
- Tài liệu chỉ nói "chạy lại `add-node.sh`", trong khi `link-server.sh reup` đã có (`link-server.sh:64`).
- Sysctl trên máy 1 mất sau khi WSL khởi động lại (RUNLOG).
- Không có unit nào tự chạy `reup` khi máy 1 khởi động.
- Sửa: ghi lệnh `reup` vào tài liệu, và cân nhắc thêm vào `systemd/install-vlan.sh`. Chưa đọc file này.

**T9. Thiếu điều kiện tiên quyết.**
- Máy 1: container `k3d-securepipe-server-0`, `lab-certs`, `secrets/registries.yaml`, kubectl, `sp-br-trunk`, VM pfSense, WSL interop.
- Máy 2:
  - Windows 11 22H2 trở lên, WSL 2.0.9 trở lên;
  - khởi động lại sau `wsl --install`;
  - **chỉ amd64** (`node.sh:132`);
  - cổng 22 không bị Windows OpenSSH chiếm;
  - với Linux thật: mở ufw 22/51820, có apt và systemd.
- `verify-node.sh` cần deployment `securepipe-app`, secret `harbor-pull`, và các image `task3-*` (`verify-node.sh:16,24,44-45`).
- Tài liệu không giải thích `<IP máy 2>` là gì.

**T10. MTU 1600 qua wifi chưa được thử.**
- `node.sh:70-72` và `link-server.sh:37` đặt MTU 1600, dựa vào việc phân mảnh gói UDP lớp ngoài.
- **Không** nên hạ MTU của `sp-vx200`: bridge L2 sẽ bỏ frame 1500 byte từ máy 1 (Stage 8 đã bác cách sửa của Stage 5).
- Sửa: giữ 1600, và thêm phép thử trên máy thật: `ping -M do -s 1472 -I sp-v200 192.168.20.1` cùng một lần pull image lớn.

**T11. Kết quả kiểm cách ly chưa đủ sức chứng minh.**
- Câu "Image app được kéo từ Harbor qua pfSense" không có bằng chứng: vì là lần join lặp lại, image có thể đã nằm sẵn trong cache.
- `BLOCKED` không phân biệt được "pfSense chặn" với "không có máy nào nghe" (`node.sh:220`). Đã kiểm: không thấy host nào ở `192.168.1.50`.
- Sửa: kiểm cùng cổng từ một host được phép để đối chiếu, và kiểm event `Pulled`.

**T12. Thiếu bảng xử lý lỗi và hướng dẫn gỡ node.**
- Không có tài liệu cho 6 thông báo lỗi trong code: `add-node.sh:39,53,69`, `link-server.sh:47`, `node.sh:106,224`.
- Khi `link-server` hỏng, `node.log` bị trap xóa mất (`add-node.sh:42,58`).
- Không nhắc `node.sh down`, `link-server.sh down`, `kubectl delete node`.

**T13. Danh sách "Lệnh này tự làm" bỏ sót các thay đổi hệ thống.**
- Bỏ sót: cài gói apt, thêm CA vào trust store, sửa `/etc/hosts`, thêm iptables, thêm route, tạo unit systemd, gắn label (`node.sh:42-56,92-98,117-124,143-178`).
- "kiểm sha256" chỉ phát hiện file tải hỏng, không xác thực nguồn. Bước này bị bỏ qua khi k3s đã có sẵn (`node.sh:129-133`).

**T14. Thuật ngữ và tên gọi không nhất quán.**
- `k3s-worker-m2` (`topology.py:58`) và `sp-node-m2` (`node.sh:33`) là cùng một node.
- "192.168.x.1" và ".10.40" là địa chỉ viết tắt.
- Runner và DefectDojo có trong bảng nhưng không có trong sơ đồ.

### 🟢 Nit

- Viết thêm một dòng tiếng Việt giải thích cách đọc log. Ghi chú khi digest hoặc thông báo lỗi bị cắt.
- Giải thích GUID VMCreatorId. Nêu lý do chọn `memory=6GB` và mức RAM tối thiểu.
- "Kiểm" sửa thành "Kiểm tra". "Yêu cầu" sửa thành "Mục tiêu". Cột "Vai" sửa thành "Vai trò".
- Câu "Router wifi gia đình không hỗ trợ 802.1Q" sửa thành "phần lớn router…".
- Thêm ca kiểm cho `.104` vào `test_vlan_topology.py`.
- Nêu thời gian chờ tối đa 300 giây, và các tùy chọn `ENDPOINT`, `NODE_NAME`, `KUBECTL`.
- Khi đổi sang hotspot, IP máy 2 đổi. Cần nhắc kiểm lại dải mạng (xem T2).

## Đề xuất đã bác bỏ (quá phạm vi mục tiêu 2 máy)

Stage 8 xếp các đề xuất sau vào nhóm YAGNI:
- áp đủ khung feature-spec 8 mục;
- đảo chiều join qua `join-m2.ps1`;
- chuyển sang L3, Tailscale hoặc flannel wireguard-native;
- thay bridge bằng vlan subif;
- tổng quát hóa cho N node;
- chuyển sang nftables;
- hạ MTU xuống 1420/1370 (bác vì sai về kỹ thuật).

Bác bỏ thêm: `k3s token create --ttl`, vì chưa kiểm chứng được agent có khởi động lại được sau khi token hết hạn hay không.

## Ma trận truy vết

| Hạng mục | Phát hiện gốc |
|---|---|
| T1 | S5 Blocker 2; S6 #2, #3; S7 C-B4, C-M8, C-M9; S8 C-B4 giữ Blocker; S9 R-B1, R-B4, R-M14; Catalyst #8 |
| T2 | S5 Blocker 1; S7 C-B1; S8 3-A; S9 R-B6 |
| T3 | S5 Major 7, Nit 3; S6 #7; S7 Nit (apply-config); S8 2-5; S9 R-B5, R-B7, R-B8 |
| T4 | S5 Major 2; Catalyst #2; S6 #12; S7 C-B3; S8 hạ xuống Major; S9 R-B2 |
| T5 | S5 Major 3, Major 6; Catalyst #1; S7 C-B2, C-M3; S8 2-3, 3-B |
| T6 | S5 Major 1; Catalyst #6; S6 #5; S7 C-M1; S8 2-2; S9 R-B3 |
| T7 | S5 Major 5, Major 8; S6 #8; S8 2-1; S9 R-M3, R-M11 |
| T8 | Catalyst #4; S7 C-M5; S9 R-M11 |
| T9 | S5 Major 9, Nit 5; S7 C-M4; S9 R-M1, R-M2, R-M4, R-M8 |
| T10 | S5 Major 4; Catalyst #5; S8 (bác cách sửa); S9 R-M5 |
| T11 | S6 #6; S8 2-4; S9 R-M12, R-M13 |
| T12 | S9 R-M6, R-M7 |
| T13 | S9 R-M9, R-M10 |
| T14 | S6 #4, #9, #10; S7 C-M7, Nit; S9 Nit |

## Ghi chú về quy trình

- Stage 6 được khởi chạy trước khi Stage 5 xong. Stage 6 chỉ đọc tài liệu nên nội dung không bị ảnh hưởng.
- Reviewer design ở Stage 7 được đưa thêm các số đo trên máy 1 (token, 4789, Kyverno). Các stage còn lại không được đưa.
- Không có vòng review lại, và tài liệu chưa được sửa.
- Toàn bộ thao tác trên lab là lệnh chỉ đọc. Không đổi file, cấu hình hay dịch vụ nào.
