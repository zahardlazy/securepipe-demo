# Kế hoạch hoàn thiện đồ án (lập 06/12/2026)

## A. Đã xong trong ngày
- Bộ tài liệu v1.7 (9 Word + 9 PDF): `onprem/tmp/v1.7/C1NE.10_Submit_v1.7.zip`, script dựng lại cùng thư mục.
- Kiểm live: Kyverno 6/6, pipeline 190 15/15, fabric 17, VLAN services 26.

## B. Làm tiếp (không cần mua gì, kiểm được trên lab)
| # | Việc | Vì sao | Cách kiểm |
|---|---|---|---|
| 1 | GitHub `build-sign` phải chờ `quality-gate` | image vẫn được ký khi gate fail | Security Scan trên GitHub |
| 2 | Rà 5 finding quá hạn | gate cảnh báo, hội đồng có thể hỏi | quality gate không còn cảnh báo |
| 3 | Cảnh báo khi Kyverno DENY | đề C1NE10.docx yêu cầu | deploy image bị cấm, có cảnh báo trên GitLab |
| 4 | Giả lập khởi động nguội lần 2 | bản sửa K3s chưa được chứng minh | lab lên đủ, không pod kẹt |
| 5 | Hook server từ chối commit không ký | hiện chỉ chặn ở CI | push commit không ký bị từ chối |
| 6 | Cập nhật tài liệu, slide theo kết quả 3-5 | số liệu khớp nhau | so lại |

## C. Cần người dùng
- AWS: `aws login`, rồi mới thêm bước verify chữ ký vào `deploy.yml` (cần sửa quyền IAM, chưa kiểm được khi AWS ngủ).
- Slide: ảnh thành viên, ngày bảo vệ, burndown thật, quay video dự phòng.
- Chia phần nói, tập demo 2 lần; cấp quyền repo cho hội đồng (QR).
- Chốt với thầy "on Cloud" hay "On-Premise" trong mô tả (tên mới không còn nhắc).

## D. Không làm trước bảo vệ (ghi là hướng phát triển)
OIDC SSO cho developer, secret registry động theo job, Rekor/Fulcio, SLSA L2, lọc trong cùng VLAN
(rủi ro làm hỏng lab sát ngày), HA nhiều máy.

## E. Ngày bảo vệ
1. Bật lab sớm ít nhất 30 phút. 2. `bash onprem/demo/demo-kyverno.sh` phải 6/6. 3. Một pipeline main xanh.
4. `bash onprem/demo/start-gui.sh`. 5. Mở sẵn video dự phòng.
