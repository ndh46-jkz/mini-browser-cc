---
name: execute
description: Triển khai MiniCC, kiểm thử local và bàn giao PR cho Dot.
---

# EXECUTE

1. Đọc checkpoint CURRENT_STATE và kiểm tra nhánh, HEAD, thay đổi cục bộ, ref GitHub. Chọn FAST, STANDARD hoặc STRICT theo AGENTS.md. Áp dụng GUARD trước khi sửa.
2. Chỉ đọc yêu cầu, symbol và dependency liên quan. Triển khai trên nhánh ứng viên. Kiểm tra diff, tương thích dữ liệu, lỗi và hồi quy theo rủi ro. Tái sử dụng bằng chứng còn hợp lệ. Với thay đổi thuần tài liệu, soát diff và phạm vi thay đổi.
3. Cập nhật version khi thay đổi yêu cầu, commit và push nhánh ứng viên. Mở PR vào main ở trạng thái Draft trong khi chuẩn bị bàn giao.
4. Ghi trong PR version, branch, SHA ứng viên, thay đổi chính, mức rủi ro, kết quả kiểm thử, điều kiện còn thiếu và workflow URL nếu đã có. Ghi rõ bằng chứng tái sử dụng và căn cứ. Gom cập nhật Drive ở cuối nhiệm vụ.
5. Khi đã hoàn tất triển khai, kiểm thử và bàn giao, chuyển PR sang Ready for review rồi gắn nhãn `dot-cc-ready`. Nếu còn blocker thuộc phần Developer, giữ Draft và ghi rõ blocker.
6. Kết thúc phiên ngay sau bàn giao. Dot nhận sự kiện PR và tiếp quản CI/CD, retry lỗi hạ tầng, merge và phát hành Latest theo R01. Codex không polling, chờ runner, merge hoặc publish.
7. Nếu cần sửa sau bàn giao, đưa PR về Draft và gỡ nhãn trước khi push thay đổi. Kiểm thử lại theo phạm vi ảnh hưởng, cập nhật SHA và bằng chứng trong PR, rồi chuyển Ready và gắn lại nhãn để bàn giao SHA mới.

HOLD và GUARD tiếp tục áp dụng. Dot giữ kiểm tra kỹ thuật và an toàn dữ liệu trước phát hành. Nghiệm thu iPhone mặc định diễn ra sau phát hành.
