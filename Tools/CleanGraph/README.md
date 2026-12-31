# MiniCC CleanGraph cho 2.3.1 / 2030100

**Cho người sử dụng** · Mở MiniCC-CleanGraph.html trong bộ bàn giao đã giải nén. Đọc [hướng dẫn chuyển nhà](HUONG-DAN.txt) trước khi chọn container đích. Xem [phát hiện từ bốn bản nguồn](LEGACY-REVIEW.md) để hiểu cách quyết định nhóm, nhánh và thứ tự.

**Phạm vi** · Chạy một lần ở PC. Không có dịch vụ mạng, kho lưu cục bộ của trang hay thao tác ghi vào tệp đã chọn. Chọn tệp bằng File API, xem trước trong bộ nhớ, tải bản báo cáo hoặc backup bằng nút riêng. Báo cáo và backup đều chứa thông tin riêng tư, kể cả URL có tham số truy cập. Không đưa dữ liệu thật vào Git, CI hoặc ticket. Tên tệp xuất có thời gian để dễ phân biệt. Tắt trang để xóa phiên làm việc.

## Kết quả đã kiểm chứng

Không có ba bộ dữ liệu cá nhân để kết luận số lượng, xung đột hoặc độ đầy đủ của dữ liệu thật. Các số dưới đây chỉ thuộc mẫu tổng hợp do chính ba bản Swift lịch sử ghi. Không đổi app, bundle, phiên bản hay cơ chế lưu. Mốc đích là 22a795bbfd366596734fd9e3d9fb27d03b31b6dc.

| Dữ liệu | Tab | Con | Thư mục | Dấu trang |
|---|---:|---:|---:|---:|
| 1.4.0.5 JSON | 3 | 1 | 0 | 1 |
| 6.6.6 gói v5 | 4 | 1 | 2 | 2 |
| 2.0.0.1 gói v6 | 4 | 2 | 2 | 2 |
| Sau gộp mặc định | 4 | 3 | 4 | 5 |
| Cho gộp thư mục cùng đường dẫn rõ ràng | 4 | 3 | 3 | 5 |

11 tab đầu vào trừ 3 Home và 4 bản trùng còn 4 tab. Một nhóm cũ còn tìm được. Hai thư mục Sách có ID khác nhau. Cùng một URL dấu trang ở gốc và hai nhánh con vẫn có ba vị trí. Gói từ LAB và Astra mỗi gói có một thành viên Kho. Kết quả có 0 Resource, 0 media và không mang ghi chú. Dùng JSON thô thay cả hai gói cho cùng số lượng.

- **Source** · Rà mã tạo tab, đóng, nhận nuôi, dọn trùng, tìm kiếm, xếp hạng, lưu, chuyển schema và restore tại bốn SHA trong LEGACY-REVIEW. Không thay đổi mã Swift sản phẩm.
- **Runtime Linux** · 10/10 ca Node 24.22.3 với Swift 6.1.2. Gồm URL có query lặp, chữ hoa, Unicode, credential, va chạm UUID giữa nguồn, chọn mẹ/nhóm, chu trình, đóng chờ, hạng trống và bằng nhau, thư mục đổi cha, dữ liệu hỏng, thứ tự mâu thuẫn và 5.000 tab với 4.500 con. Dùng model thật với shim Linux có sẵn cho observation, SHA-256 và API nền tảng. Cho file qua prepareDataRestore, commitDataRestore, khởi động, lưu và mở lại trong thư mục tạm. So trực tiếp UUID, tiêu đề, URL, quan hệ, ngày tạo, thứ tự, nhóm tìm được, cây dấu trang và Kho trống. Đây là bài kiểm tính đúng, không đo hiệu năng iPhone.
- **Chromium 156 Linux** · Đã chạy HTML đóng gói trong trình duyệt ngoại tuyến, thử đổi tệp hỏng sau khi duyệt, quyết định nhiều mẹ và nhóm, tiêu đề chứa HTML, tìm kiếm, báo cáo và tải backup. Chỉ có yêu cầu tải chính tài liệu, được Playwright trả từ đĩa tại localhost giả lập vì môi trường hạn chế điều hướng file. Chính tệp tải xuống của trình duyệt đã đi qua bộ restore Swift.
- **Chờ kiểm chứng** · Mở trực tiếp file trên Windows, dữ liệu cá nhân, LiveContainer tách biệt, giao diện và Smart Back trên iPhone 11. Apple QA #82 của app có trước CleanGraph. Chưa có kết quả QA Apple riêng cho tệp chuyển nhà.

## Cách kiểm tra báo cáo

So inputs và summary. Với tab, tổng đầu vào bằng số còn lại cộng collapsedTabs, pendingClosed và số tab/Home trong excluded. Với dấu trang, cộng collapsedLinks và số dấu trang bị loại. groups đếm tên nhóm còn gắn trực tiếp. folders cho biết các nguồn khớp từng thư mục. tabs, bookmarks và folders cho phép đối chiếu ngay cả khi trùng đường dẫn hiển thị. Id trong kết quả được tạo lại khi tính lại bản xem trước. Lưu báo cáo sau khi chốt lựa chọn cuối.

choices chứa phương án, bằng chứng theo nguồn và lựa chọn đã chốt. unresolved phải trống mới xuất được. titles cho đổi tiêu đề. lostEdges, orderChanges, differentPaths, sameNames, similarURLs giúp kiểm tra đánh đổi. Ưu tiên nguồn chỉ để phá hòa và chọn thời điểm trong số bằng chứng phù hợp. Không có quy tắc xóa theo bản mới nhất. Báo cáo không dùng làm file nhập lại.

Công cụ nhận JSON UTF-8 hoặc MINICCB1. Giới hạn snapshot 64 MiB, manifest 4 MiB, gói 32 GiB. Đọc độ dài, inventory, SHA-256 của manifest và thành viên browser. Bỏ qua byte media, không chứng nhận tính toàn vẹn cả Kho. JSON rời không có mã băm tin cậy đi kèm. Không sửa tự động cây thiếu cha, chu trình hay UUID trùng trong một danh sách. Chỉ nhận URL web HTTP(S) có host, không có userinfo, ký tự điều khiển hay dấu gạch chéo ngược. Bộ phân tích URL của trình duyệt và Foundation có thể khác nhau. Cần ít nhất một tab hợp lệ, tối đa 100.000 tab và 100.000 mục dấu trang kể cả thư mục, độ sâu tối đa 128. Nếu bị chặn, giữ bản gốc và đối chiếu bản sao khác. Không sửa tệp đang chạy để vượt kiểm tra.

## Tái lập dành cho người phát triển

Từ gốc repo có đủ bốn commit, trên Linux với Swift, libcrypto, Node 22+, Python 3 và Playwright với Chromium. Các phụ thuộc này chỉ dùng cho phát triển. Người sử dụng chỉ cần trình duyệt.

~~~bash
scratch=$(mktemp -d)
bash Tests/CleanGraph/build-models.sh "$scratch/models"
node Tests/CleanGraph/regression.js "$scratch/models"
python3 Tools/CleanGraph/build.py "$scratch/MiniCC-CleanGraph.html"
python3 Tests/CleanGraph/browser.py "$scratch/MiniCC-CleanGraph.html" "$scratch/models"
~~~

build-models.sh lấy từng file bằng git show, biên dịch trong thư mục mới. Historical.swift tạo mẫu bằng writer gốc. Restore.swift dùng bộ đọc của SHA đã chốt. Chạy riêng Node khi thiếu Swift sẽ bỏ qua bài tích hợp. build.py nhúng core.js và ui.js vào index.html, từ chối ghi đè. Gói Windows gồm HTML này, HUONG-DAN.txt, LEGACY-REVIEW.md và README.md.
