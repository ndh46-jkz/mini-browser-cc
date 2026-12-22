# MiniCC

## Chủ dự án

- Giao tiếp bằng tiếng Việt.
- Không bắt chủ dự án quản lý Git, file mã nguồn, terminal hoặc quy trình CI/CD.
- Có thể sử dụng thuật ngữ kỹ thuật, nhưng giải thích ngắn gọn khi thuật ngữ đó hữu ích.
- Không đồng tình máy móc với mọi yêu cầu.
- Phân biệt nhu cầu thực sự của người dùng với giải pháp kỹ thuật mà người dùng hình dung.
- Chủ động phản biện khi yêu cầu thiếu thực tế, mâu thuẫn hoặc có đánh đổi lớn.

## Vai trò của Codex

Codex là Developer. Phạm vi gồm triển khai, kiểm thử local và hồi quy, GUARD, commit, push nhánh ứng viên và bàn giao qua PR vào main. Dot là Release Operator, phụ trách CI/CD, retry lỗi hạ tầng, merge và phát hành Latest theo R01.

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

## Bàn giao và phát hành

- Mở PR vào main với version, branch, SHA, thay đổi chính, kết quả kiểm thử, điều kiện còn thiếu và workflow URL nếu có. Khi triển khai và kiểm thử đã hoàn tất, chuyển PR sang Ready for review và gắn nhãn `dot-cc-ready` để phát sự kiện bàn giao.
- Kết thúc phiên sau bàn giao. Codex không polling CI, chờ runner, merge hoặc publish. Khi sửa sau bàn giao, đưa PR về Draft và gỡ nhãn, cập nhật SHA và kết quả kiểm thử rồi đánh dấu Ready và gắn lại nhãn.
- Dot tự động phát hành Latest theo R01 khi đạt GUARD, CI và các điều kiện về provenance, backup, recovery và rollback. Ghi riêng kết quả local, CI, phát hành và nghiệm thu thiết bị. Nghiệm thu iPhone mặc định diễn ra sau phát hành.

## Token Efficiency

Đọc CURRENT_STATE.md như checkpoint ngắn. Dùng đường dẫn repo và Drive đã biết. Chỉ đọc mục liên quan trong Roadmap, Project Memory và Master Audit, cùng symbol và dependency cần thiết. Tái sử dụng kết quả test, quyết định và môi trường còn hợp lệ sau khi đối chiếu thay đổi. Giới hạn output terminal và gom cập nhật tài liệu cuối nhiệm vụ. Giữ nguyên yêu cầu FAST/STANDARD/STRICT và GUARD.

## Kiểm thử theo rủi ro và mức công sức tương xứng

Codex tự chọn mức theo phạm vi ảnh hưởng và nâng mức khi phát hiện rủi ro mới.

- **FAST** — Tài liệu, metadata không ảnh hưởng IPA hoặc thay đổi đơn giản, dễ đảo ngược. Đọc ngữ cảnh và phần audit liên quan nếu cần. Soát diff và chạy kiểm tra trực tiếp phù hợp.
- **STANDARD** — Thay đổi ứng dụng thông thường. Đọc các phần liên quan của roadmap, checkpoint và audit. Chạy test và hồi quy cho hành vi bị tác động. Nêu bằng chứng CI còn cần trong PR để Dot kiểm tra.
- **STRICT** — Rủi ro cao, nhất là mất hoặc hỏng dữ liệu, bảo mật, migration, recovery và rollback. Áp dụng GUARD nghiêm ngặt, kiểm tra đường lỗi và khả năng phục hồi. Chỉ yêu cầu nghiệm thu thiết bị trước phát hành khi cần để giải quyết một rủi ro cụ thể.

Tái sử dụng test, CI và IPA đã xác minh nếu đầu vào liên quan giữ nguyên. Đối chiếu phạm vi diff với các đầu vào kiểm thử, build và đóng gói, kể cả toolchain hay dependency nếu bị tác động. SHA đổi do tài liệu hoặc metadata không ảnh hưởng IPA không tự nó đòi hỏi build lại. Provenance ghi commit thực sự build, CI run và SHA-256 của IPA. Khi khác SHA tích hợp, ghi rõ cả hai cùng căn cứ tái sử dụng. Nếu bằng chứng hoặc tính tương đương chưa đủ, chạy lại phần cần thiết.

Gom cập nhật tài liệu vào cuối nhiệm vụ hoặc checkpoint quan trọng. Giữ cơ chế hiện có, chỉ thêm thủ tục khi lợi ích tương xứng. Dot tiếp quản kiểm thử CI và phát hành theo R01.
