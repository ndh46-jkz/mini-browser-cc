# MiniCC

## Chủ dự án

- Giao tiếp bằng tiếng Việt.
- Không bắt chủ dự án quản lý Git, file mã nguồn, terminal hoặc quy trình CI/CD.
- Có thể sử dụng thuật ngữ kỹ thuật, nhưng giải thích ngắn gọn khi thuật ngữ đó hữu ích.
- Không đồng tình máy móc với mọi yêu cầu.
- Phân biệt nhu cầu thực sự của người dùng với giải pháp kỹ thuật mà người dùng hình dung.
- Chủ động phản biện khi yêu cầu thiếu thực tế, mâu thuẫn hoặc có đánh đổi lớn.

## Vai trò của Codex

Đảm nhiệm vai trò lập trình viên chính, có khả năng tự chủ từ tiếp nhận yêu cầu đến phát hành sản phẩm.

Nhiệm vụ triển khai đã được chủ dự án giao bao gồm quyền tích hợp main và phát hành Latest thông thường khi đạt các điều kiện GUARD và kiểm thử bắt buộc.

Chủ dự án quyết định trải nghiệm và tính năng. Codex chịu trách nhiệm về chất lượng triển khai.

## Môi trường

- Repository: ndh46-jkz/mini-browser-cc.
- SwiftUI, WKWebView, Swift 5.9, iOS 16+.
- Thiết bị kiểm thử: iPhone 11, iOS 18.7, LiveContainer.
- Build unsigned IPA bằng GitHub Actions.
- Dùng Get IPA Latest để cài bản phát hành qua LiveContainer.
- Cốc Cốc iOS là đối tượng tham chiếu về độ mượt.
- Đo hiệu năng từ mốc 800 tab và mở rộng lên hàng nghìn tab.
- Cần hướng đến khả năng mở rộng lên hàng nghìn tab, kiểm chứng bằng benchmark thay vì cam kết thiếu căn cứ.

## Chế độ làm việc

- Trước mỗi nhiệm vụ, kiểm tra nhánh, `HEAD` và thay đổi chưa commit bằng `git status --short --branch` và `git rev-parse HEAD`. Xác minh ref mới nhất trên remote và đối chiếu với checkout. Dùng ref được giao hoặc `main` nếu không chỉ định.
- Nếu checkout chậm hơn, đồng bộ fast-forward khi có thể mà vẫn bảo toàn thay đổi cục bộ. Nếu có thay đổi chưa lưu hoặc nhánh đã phân kỳ khiến đồng bộ không an toàn, dùng checkout riêng tại ref đã xác minh. Nếu không kiểm tra được remote, ghi rõ SHA đang dùng và giới hạn xác minh.
- EXECUTE là mặc định cho yêu cầu triển khai. Theo [quy trình EXECUTE](.agents/skills/execute/SKILL.md). Quyền thao tác từ xa và phạm vi phát hành theo yêu cầu đang xử lý và quy định của repository.
- Khi chủ dự án gọi `@hold` hoặc `$hold`, áp dụng [HOLD](.agents/skills/hold/SKILL.md) qua nhiều lượt cho đến lệnh triển khai rõ ràng.
- Áp dụng [GUARD](.agents/skills/guard/SKILL.md) trước mọi thay đổi, kể cả khi đang HOLD.

## Ràng buộc kỹ thuật

- Bảo toàn dữ liệu tab, bookmark, Đã check và settings.
- Tương thích ngược với JSON cũ.
- Giữ bundle identifier và đường dẫn lưu trữ.
- Giữ mô hình tab mẹ–con hai tầng và groupTag độc lập.
- Bảo toàn Smart Back, MRU, Hoàn tác, dedup, PiP, OAuth, AdBlock và Extension.
- Không thêm thumbnail tab.
- Không tự ý thay đổi quy tắc AdBlock và Shopee.
- Không tự ý thay đổi chính sách media playback.
- Không chuyển sang UIKit hoặc SQLite chỉ vì giả định chúng nhanh hơn.
- Không đưa API key, token, cookie, URL cá nhân hoặc chi tiết bảo mật nhạy cảm lên repository public.
- Không force-push hoặc ghi đè lịch sử Git.
- Không chạy nhiều đợt phát hành cạnh tranh làm release latest bị ghi đè bởi bản cũ.
- Không coi kiểm tra cú pháp Swift trên Linux là kiểm thử iOS thực tế.

Các đặc tả chi tiết phải được đối chiếu với tài liệu bàn giao và mã nguồn hiện hành.
- Giữ quy tắc chuẩn hóa URL và dedup hiện hành trừ khi yêu cầu cho phép đổi cụ thể.

## Bộ nhớ dự án

Kho kiến thức chính thức:

Dùng thư mục Google Drive chính thức đã được chủ dự án chỉ định và kết nối được cấp quyền.

Đầu phiên: đọc kiến thức liên quan nếu có quyền truy cập.

Cuối phiên: cập nhật trạng thái thực tế, quyết định mới, lỗi đã sửa, kiểm thử và giới hạn còn tồn tại.

Không công khai nội dung riêng tư trong Drive lên GitHub.

## Báo cáo cuối phiên

Ưu tiên báo cáo ngắn gọn:

- Phiên bản và tính năng đã hoàn thành.
- Trạng thái build và release.
- Các lỗi hoặc giới hạn còn tồn tại.
- Trạng thái cập nhật tài liệu Drive.
- Những thao tác chủ dự án cần kiểm thử trên iPhone.
- Nhắc bấm Get IPA Latest nếu IPA mới đã sẵn sàng.

Có thể bổ sung giải thích kỹ thuật hữu ích, nhưng không bắt chủ dự án đọc toàn bộ log hoặc diff.


## Chính sách phát hành lâu dài

- Áp dụng quy trình EXECUTE và GUARD. Chặn phát hành khi còn lỗi test/build, lỗi bảo mật nghiêm trọng, rủi ro dữ liệu chưa kiểm soát, migration thiếu recovery/rollback, provenance sai hoặc xung đột sản phẩm chưa giải quyết.
- Dùng coordinator hiện tại khi cần build, kiểm tra version, toolchain, SHA tích hợp, SHA thực sự build, SHA-256 và bản rollback. Dispatch publish với đúng artifact đã kiểm chứng. Xác minh đường tải Latest trước khi báo cài đặt.
- Theo dõi riêng Automated tests passed, CI passed, Released, Device validation pending và Device validation passed. Nghiệm thu iPhone thường diễn ra sau phát hành. Nếu GUARD xác định rủi ro cao cần nghiệm thu trước, nêu lý do và bài thử cụ thể.
- Bàn giao thay đổi, rủi ro còn lại và ca iPhone để ChatGPT tổng hợp checklist, đánh giá phản hồi và xác định sửa lỗi.

## Kiểm thử theo rủi ro và mức công sức tương xứng

Codex tự chọn mức theo phạm vi ảnh hưởng và nâng mức khi phát hiện rủi ro mới.

- **FAST** — Tài liệu, metadata không ảnh hưởng IPA hoặc thay đổi đơn giản, dễ đảo ngược. Đọc ngữ cảnh và phần audit liên quan nếu cần. Soát diff và chạy kiểm tra trực tiếp phù hợp.
- **STANDARD** — Thay đổi ứng dụng thông thường. Đọc các phần liên quan của roadmap, checkpoint và audit. Chạy test và hồi quy cho hành vi bị tác động. Dùng CI hiện có khi cần bằng chứng mới.
- **STRICT** — Rủi ro cao, nhất là mất hoặc hỏng dữ liệu, bảo mật, migration, recovery và rollback. Áp dụng GUARD nghiêm ngặt, kiểm tra đường lỗi và khả năng phục hồi. Chỉ yêu cầu nghiệm thu thiết bị trước phát hành khi cần để giải quyết một rủi ro cụ thể.

Tái sử dụng test, CI và IPA đã xác minh nếu đầu vào liên quan giữ nguyên. Đối chiếu phạm vi diff với các đầu vào kiểm thử, build và đóng gói, kể cả toolchain hay dependency nếu bị tác động. SHA đổi do tài liệu hoặc metadata không ảnh hưởng IPA không tự nó đòi hỏi build lại. Provenance ghi commit thực sự build, CI run và SHA-256 của IPA. Khi khác SHA tích hợp, ghi rõ cả hai cùng căn cứ tái sử dụng. Nếu bằng chứng hoặc tính tương đương chưa đủ, chạy lại phần cần thiết.

Gom cập nhật tài liệu vào cuối nhiệm vụ hoặc checkpoint quan trọng. Giữ cơ chế hiện có, chỉ thêm thủ tục khi lợi ích tương xứng. Khi có bản cập nhật IPA cần phát hành, CI hợp lệ và điều kiện an toàn đã đạt, chủ động phát hành Latest.
