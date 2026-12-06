# Slide v5: chỗ lệch với hệ thống sau đêm 06/12

Đã áp dụng vào bản v6 (`onprem/tmp/v6/`, script `v5-to-v6.py`); v5 giữ nguyên. Các chỗ đã đổi:

| Slide | Đang ghi | Nên ghi |
|---|---|---|
| 16 (Testing) | `5 planted flaws await re-review` | `5 planted flaws, re-reviewed 6 December` |
| 16 notes | `Still open: 5 accepted code findings are past their review date...` | `The 5 accepted code findings are the flaws we planted in the demo app. We reviewed them again on 6 December; next review 15 January 2027.` |
| 16 notes | `Numbers are from the runs up to 5 December 2026` | `... up to 6 December 2026` |
| 20, hàng 3, cột "Today's limit" | `Unsigned commits can be pushed` | `Only main rejects unsigned pushes` |
| 20, hàng 3, cột "Next step" | `Reject them on the Git server` | `Extend the server hook to all branches` |

Nên nói thêm (không bắt buộc sửa slide):

- Slide 14 (demo): mở GitLab → Issues, nhãn `admission-deny`: mỗi lần bị DENY có một
  issue tự mở sau khoảng 1 phút. Đề (C1NE10.docx) yêu cầu cảnh báo khi DENY.
- Slide 20, nếu bị hỏi giới hạn: chưa có SSO OIDC cho developer; cảnh báo DENY chỉ
  vào GitLab, chưa có chat/email.
