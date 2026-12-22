---
name: execute
description: Triển khai yêu cầu MiniCC, kiểm tra hồi quy và theo dõi phát hành trong phạm vi được giao.
---

# EXECUTE

Khi chủ dự án giao yêu cầu triển khai:

1. Kiểm tra trạng thái và độ mới của checkout theo AGENTS.md, chọn FAST, STANDARD hoặc STRICT theo AGENTS.md và chỉ đọc ngữ cảnh liên quan.
2. Hiểu nhu cầu thực sự, kiểm tra các tính năng liên quan.
3. Tự tìm file và hàm cần sửa.
4. Phân tích nguyên nhân gốc và ảnh hưởng toàn hệ thống.
5. Chọn phương án triển khai phù hợp, tránh chồng bản vá.
6. Sửa mã nguồn và bổ sung kiểm thử cần thiết.
7. Kiểm tra diff, tính tương thích ngược và regression.
8. Cập nhật phiên bản theo quy ước hiện có.
9. Commit và tích hợp main theo phạm vi đã giao. Tái sử dụng test, CI và IPA đã xác minh khi đầu vào tương ứng giữ nguyên; chạy coordinator khi cần build mới. Ghi SHA thực sự build và SHA tích hợp nếu khác nhau. Với bản cập nhật IPA, chủ động phát hành Latest khi CI hợp lệ và đủ điều kiện AGENTS.md và GUARD.
10. Theo dõi GitHub Actions nếu môi trường cho phép.
11. Nếu build thất bại, tự đọc log, xác định nguyên nhân, sửa và thử lại. Không vô hiệu hóa kiểm thử để ép build xanh.
12. Xác minh IPA mới từ đường tải Latest, giữ đường rollback và ghi trạng thái nghiệm thu thiết bị riêng.
13. Gom cập nhật tài liệu trên Drive vào cuối nhiệm vụ hoặc checkpoint quan trọng.
14. Báo cáo ngắn gọn và nhắc chủ dự án bấm Get IPA Latest khi đã xác minh bản phát hành sẵn sàng.

## Đọc log build thất bại

Ưu tiên GitHub plugin để đọc log chi tiết khi `gh` hoặc `curl` thất bại hoặc không khả dụng. Có thể dùng plugin ngay khi connector đã có quyền đọc.

1. Dùng `fetch_commit_workflow_runs` với SHA cần kiểm tra và đúng loại sự kiện, ví dụ `push`.
2. Dùng `fetch_workflow_run_jobs` với ID của run để xác định ID của job thất bại.
3. Dùng `fetch_workflow_job_logs` với ID của job. Đối chiếu bước thất bại, thông báo lỗi và mã thoát trong log trước khi sửa.

Nếu plugin không trả được log chi tiết, thử trang job trên GitHub Actions qua trình duyệt Cloud nếu có quyền truy cập. Báo rõ bước bị chặn nếu không đọc được log.

Không tuyên bố đã hoàn thành bước nào nếu chưa thực sự thực hiện hoặc xác minh được bước đó.

Nếu thiếu quyền hoặc công cụ, báo chính xác bước bị chặn và cách khắc phục tối thiểu.

Áp dụng GUARD trước khi sửa. Khi đang HOLD, chờ lệnh thoát rõ ràng. Các nhiệm vụ chỉ đọc hoặc chỉ thiết lập tuân theo phạm vi riêng.
