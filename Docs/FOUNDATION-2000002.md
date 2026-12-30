# MiniCC 2.0.0.2 · 2000002 · Cụm A

Ứng viên riêng `candidate/astra-2-foundation` từ GE `c5775fb3a0c57a3c03b588981c589242dea8ee69`. Giữ bundle `local.minibrowser.cc.astra2`, iOS 16+, giao diện GE và toàn bộ định dạng browser/Kho. Chưa nghiệm thu Apple hoặc phát hành. Các số dưới đây chỉ mô tả Linux.

## Phạm vi và quyết định

| Mã | Trạng thái | Thay đổi và giới hạn |
|---|---|---|
| A01 | resolved ở source | Khi tắt nén, danh sách chỉ còn passthrough. Không xuất được thì báo lỗi và giữ bản gốc. Hosted test ép exporter không tạo được session. Cần chạy trên Apple. |
| A02 | partially resolved | Ghi theo ResourceID, so lại bản cha, hỗ trợ đổi URL, note, tag và tài sản khác. Lưu kết quả chờ, thử lại hoặc xuất riêng. Không tự chuyển chủ sau merge, xóa hay di chuyển bản cha. Còn cửa sổ trước khi ghi được biên nhận. |
| A03 | partially resolved | Kiểm kê khi mở Kho, báo các ID thiếu. Chỉ thao tác xóa đã xác nhận mới được bỏ bản ghi thiếu. Tệp sai checksum nhưng đủ byte vẫn cần xác minh sâu. Full backup từ chối thiếu/hỏng. |
| A04 | resolved trong phạm vi test | Fixture Unicode NFC/NFD, escape, thay note/title, prepend, empty catalog và đọc lại. Writer vẫn kiểm tra graph, membership, ID, owner, file drift và schema trước ghi. |
| A05 | partially resolved | SIGKILL thật trên Linux tại ready, install, retire trước ghi, durable trước ack, sau cleanup. Đã thử đọc lại hai lần, writer reject, file hỏng, hủy, restore và migration. Chưa chứng minh mất điện, ENOSPC ở mọi bước hay suspension iOS. |
| A06 | partially resolved | Đo thời gian giao dịch và commit tới ack riêng. Không bỏ gate với promotion, reservation hay backup đang chạy. Chỉ retry busy hai lần sau 150 và 350 ms mỗi lần người dùng yêu cầu ghi. |
| A07 | partially resolved | Đọc video qua hard link nội bộ, kiểm kích thước, header, playable và duration. Xuất bản sao độc lập có checksum. Edit dùng link với checksum và kiểm tra track đầy đủ. Cần đo khung hình đầu và nhiệt. |
| A08 | partially resolved | Cache shelves theo thay đổi dữ liệu, index ID media, lọc theo URL/note/tag không dấu, tách progress, thumbnail 80 ảnh và 8 MiB theo cost. Khi catalog đổi, lần đọc tiếp theo vẫn group/sort toàn tập. |
| A09 | partially resolved | Tái sử dụng block tab, giữ một snapshot nguyên tử. Chưa giảm số byte ghi mỗi flush hoặc so SQLite. |
| A10 | partially resolved | Tách biên nhận, đọc danh mục và cache encoder. Giữ MCV2 và giao dịch raw độc lập. |
| A11 | partially resolved | Hủy quyền mở một lần khi rời tab, khi không cần initial load hoặc planner skip. Đã kiểm mô hình, cần WKWebView thật. |
| A12 | partially resolved | Import ảnh cô lập lỗi theo vị trí, ghi chung các ảnh tốt, hủy giữ phần đã tạo khi producer trả về. Cần PhotosPicker và codec thật. |
| A13 | partially resolved | Tái dùng khóa dedup, bỏ tham chiếu cache trước prepend, dùng chung bảng root cho layout. Chưa kết luận nguyên nhân stall phiên dài. |
| A14 | partially resolved | Giữ logger hiện có, ghép timing job với download, encode, byte, tỉ lệ, lỗi và commit, đo validation, preview và Kho. Chưa có liên kết xuyên lần khởi động hay số đo overhead trên máy thật. |
| A15 | deferred | Giữ full backup, không thêm metadata-only. |

## Giao dịch, tương thích và rollback

Một producer dùng `Library/Application Support/MiniCC-PendingMedia`. Sau khi tạo file thành công, ghi nguyên tử `ready.json` gồm payload và SHA-256 phát hiện hỏng ngẫu nhiên. Chỉ nhận tên file UUID và đuôi cho phép. Dữ liệu nguồn chỉ lưu local. Đọc lại yêu cầu người dùng quyết định. Không tự replay biên nhận. Xác minh byte và checksum file khi install. Với draft đã được lưu trong lúc xử lý, chỉ thêm sau xác nhận đúng ResourceID và URL. Với trang đã lưu, lấy metadata hiện tại và giữ source lúc thu thập. Giao dịch thay thế phải còn đúng ID, nội dung và chủ của bản cha. Các thao tác xóa, merge, move vẫn kiểm lại ảnh chụp lúc xác nhận.

Bản ghi đã durable quyết định bên nào sống sau recovery .txn. Nếu chết trước ack, mở Kho cho recovery chạy rồi đối chiếu ID. Retry từ chối ID đã tồn tại. Khi đã thấy kết quả trong Kho, chỉ bỏ phần chờ. Nếu mất chủ, xuất riêng hoặc bỏ. Link nội bộ không được chia sẻ. Biên nhận và các file chờ không thuộc gói backup native. Nếu chưa ghi được biên nhận, retry trong phiên còn giữ được đối tượng đã tạo. Sau kill trước biên nhận hoặc khi biên nhận hỏng, UI chỉ báo gián đoạn và cho dọn thủ công. Không dọn khi chưa giữ bản sao cần thiết. Một kết quả chờ chặn producer tiếp theo. Thư mục có thể còn input và bản trung gian cho đến lúc dọn.

Cache tab nằm trên saveQueue. Từ 512 tab, chia khối 128 từ cuối để prepend giữ nguyên phần lớn khối. So sánh toàn bộ giá trị và UTF-8 các trường text trước khi tái sử dụng. Thay đổi BrowserTab có thêm text phải cập nhật so sánh này. Ghép vào đúng một trường tabs rỗng do encoder sinh, fallback Codable nếu không nhận được marker duy nhất. Cache mất khi thoát app, không cần migration. Writer vẫn ghi nguyên primary và xoay backup. Không giảm validation để đổi lấy thời gian.

Dùng bản sao dữ liệu trong container ứng viên. Giữ riêng IPA và dữ liệu trước nâng cấp. Trước rollback hãy xuất kết quả chờ, xác minh backup đầy đủ rồi khôi phục đúng cặp IPA và dữ liệu cũ. GE không biết về biên nhận. Không dùng 666 hay 1.4.0.5 mở ngược schema 6. Bài downgrade với 1.4.0.5 chứng minh app cũ có thể đọc thiếu rồi ghi đè v5.

## Đối chứng tái lập

Chạy `bash Tests/CorePerformance/vault-scale.sh foundation` từ repo có commit GE. Swift 6.0.3 -O trên Linux x86_64, shim Linux và OpenSSL, không WebKit. 5.000 tab, 1.000 Resource có ghi chú, 600 ảnh, 400 video, 200 lưới, cùng schema 6. Metadata tổng hợp, không đọc video. Ba lượt mỗi nhánh theo thứ tự GE/A/A/GE/GE/A. Mỗi lượt bỏ một lần warmup, 20 mẫu chọn tab và flush, 100 lần thêm tab con nền rồi 20 nhóm 10 tab con kèm flush và dựng lại danh sách. So sánh tabs và shelves sau mở lại. Các số là trung vị của ba p50 và ba p95, đơn vị ms. Bản đo trong quá trình triển khai, trước các chỉnh sửa xử lý thiếu tệp, receipt, gate và mở rộng cache sang schema cũ. Có tải nền và khác biệt UUID/thời điểm tạo.

| Phép đo | GE p50 / p95 | A p50 / p95 |
|---|---:|---:|
| Snapshot | 0,279 / 0,410 | 0,318 / 0,632 |
| Flush | 40,587 / 68,517 | 13,223 / 24,138 |
| Lookup 5.000 URL | 1,407 / 2,713 | 1,698 / 4,204 |
| Lấy lại shelves đã dựng | 2,276 / 3,169 | <0,001 / <0,001 |
| Thêm một tab con nền | 0,129 / 0,266 | 0,049 / 0,104 |
| 10 tab con + flush | 54,952 / 63,207 | 14,374 / 28,814 |
| Dựng tab list sau nhóm | 1,487 / 3,430 | 0,973 / 1,633 |

Mở lạnh GE 189/211/126 ms, A 213/212/177 ms. Primary cuối khoảng 1,26 MB hai bên. Không suy ra cải thiện mở lạnh, lookup hoặc snapshot. Cache hit shelves chỉ tính lấy mảng, chưa tính tìm kiếm hoặc vẽ. Chi phí thêm gồm bản sao giá trị tab và JSON khối gần nhất. Đo RSS, peak khi miss và thời gian main trên iPhone trước khi quyết định bước tiếp theo.

## Kiểm thử và QA tiếp theo

- `bash Tests/CorePerformance/vault-linux.sh`, `bash Tests/CorePerformance/upgrade-666.sh`, writer 1.4.0.5 tại `52880ce476f9cbdc13f93ad5c892d56b26d7aba2` với `VaultRegression --historical`, kiểm MCV2, portable backup hỏng, DiagnosticsRegression, CallbackEpochRegression, CCCLBLifecycleRegression và năm bộ JS. Xem thêm [quy trình lịch sử](ASTRA-2.md).
- Chạy Darwin STRICT, hosted MediaRuntimeTests với nguồn checkout nguyên vẹn, xác nhận version, build, bundle và LAB_SOURCE_SHA. Ca round-trip thêm ảnh hỏng ở giữa, ép writer reject, mở lại producer, retry và ép lỗi passthrough. Tách ca nhiều đoạn thành không nén thành công nếu codec hỗ trợ hoặc lỗi minh bạch khi không hỗ trợ. Kiểm hình/tiếng, vị trí cắt và bản gốc.
- Thử kill khi chưa đủ đĩa, file thay đổi cùng kích thước, Photos hủy, chuyển nền, pending sau ack, xuất bản sao, sửa note/tag/URL, thêm lưới, đổi chủ, xóa khi đang xem. Xác nhận không gửi đường dẫn, token hoặc note ra TRACE.
- So cùng workload GE/A với 800, 2.000, 5.000 tab, Home và web nhẹ, reload mẹ hoặc giữ nguyên, restart, mở từ Kho vào tab đã tải rồi đổi tab và evict. Đo p50/p95 theo tuổi phiên, stall, RSS, CPU, nhiệt, saveValidation, shelfTransaction/shelfAck, vaultBusyReject, mediaJob và mediaPreview. mediaPreview dừng khi chuẩn bị player, không đo frame hiển thị. Chưa có CI, IPA hay xác nhận thiết bị cho ứng viên này.
