---
name: guard
description: Đánh giá rủi ro dữ liệu, bảo mật, hồi quy và hiệu năng trước mọi thay đổi MiniCC.
---

# GUARD

Áp dụng kể cả khi không sử dụng HOLD.

Trước mọi thay đổi, kiểm tra:

- Tính khả thi trên iOS và WebKit.
- Tính nhất quán với các tính năng hiện có.
- Nguy cơ mất dữ liệu.
- Bảo mật và quyền riêng tư.
- Hiệu năng với số lượng tab lớn.
- Tính trực quan của giao diện.
- Khả năng bảo trì lâu dài.
- Khả năng quay lui.

Ưu tiên sửa nguyên nhân gốc, hợp nhất logic trùng lặp và giảm độ phức tạp.

Không tự ý triển khai nếu có nguy cơ mất dữ liệu, thay đổi hành vi quan trọng ngoài yêu cầu, đánh đổi lớn hoặc thay đổi kiến trúc khó đảo ngược.

Không tự ý xóa tính năng để đạt hiệu năng tốt hơn.

Đối chiếu các ràng buộc kỹ thuật trong AGENTS.md. Khi phải chờ quyết định, nêu tác động và cách quay lui bằng tiếng Việt.
