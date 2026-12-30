# MiniCC 2.0.0 Astra · bàn giao ứng viên

> Cập nhật từ GE cho [ứng viên 2.0.0.2](FOUNDATION-2000002.md), gồm chính sách không nén lại, kết quả chờ ghi, recovery và số đo mới. Phần dưới mô tả 2.0.0.

Nhánh `candidate/astra-2-vault` tách từ `lab/666-ccclb` tại `a593a09de8004322523118cd1bc5ed1c800b2e29`, tree `3b8755b977d5d72207f4b39d93637461d418d434`, LAB 6.6.6/6060602. Bản ứng viên dùng `local.minibrowser.cc.astra2`, build `2000000`, deployment iOS 16. Lấy SHA và tree ứng viên từ commit chứa tài liệu này và đối chiếu với SHA bàn giao. Không dùng lại kết quả CI53 cho ứng viên.

**Trạng thái** · Kiểm thử lõi trên Linux. Chưa có kết quả Xcode, CI ứng viên, IPA, SHA-256 IPA hay nghiệm thu máy thật. Không phát hành. Chủ dự án tiếp tục dùng 666.

## Lựa chọn dữ liệu

Giữ một snapshot JSON nguyên tử cho browser và Kho, một writer theo revision, các index tab có sẵn và các file media bất biến. Phương án A có cache, với mô hình sở hữu thống nhất như mục tiêu C+. Việc tách cơ sở dữ liệu media sẽ đòi hỏi xử lý promotion và recovery giữa hai nơi. SQLite chung có lợi thế cập nhật từng bản ghi, nhưng vẫn phải bảo vệ file ngoài DB, port quá trình khôi phục theo generation và chứng minh tương thích với dữ liệu lịch sử. Bộ đo bên dưới cho thấy có thể giảm phần việc lặp lại mà giữ nguyên đường rollback. Chưa benchmark SQLite và không kết luận tốc độ SQLite trên A13.

Snapshot tái sử dụng thứ tự catalog khi không có sửa đổi, chỉ sao chép mảng tab để loại metadata khi thực sự có projection. Trên schema 6 writer tái sử dụng phần JSON đã encode khi Resource, media và lưới bằng nhau, vẫn validate toàn snapshot, so byte và ghi file nguyên tử. Chi phí ghi đầy đủ, mức RAM cho cache và phạm vi lỗi metadata chung vẫn là đánh đổi. Xem [hợp đồng lưu trữ](STORAGE_FORMAT.md).

## Sử dụng và giới hạn

- Công cụ cá nhân → Kho. Lưu URL hoặc xác nhận nhập media ở trang đã được xác minh. Mở tab đơn thuần không thêm Resource. URL hiện tại được tô xanh, kể cả khi không còn media. Mở chủ động từ Kho cấp ngoại lệ Đã check cho lần tải đầu tại đúng tab và URL. Giữ chính sách điều hướng sau đó.
- Tìm và lọc theo URL, ghi chú, thẻ, ảnh, lưới hoặc video. Trật tự dựa trên lần lưu trang hoặc media mới nhất còn lại. URL cũ thiếu thời điểm lưu được xếp theo byte URL khi không có ngày khác. Đổi URL có kiểm va chạm. Gộp giữ ID đích, hợp thẻ và giữ các ghi chú khác. Có thể chuyển nhiều mục, xóa nhiều mục trong một trang hoặc xóa toàn trang. Xóa có xác nhận, không Undo Kho. Backup lịch sử và tab vẫn độc lập.
- Ảnh tĩnh từ Photos, Tệp hoặc HTTPS dùng chung ImageIO. Chính sách đầu tiên dùng HEIC 0,36, cạnh dài tối đa 1920, PNG cho alpha và giữ file nhỏ hơn khi phù hợp. Đây là tham số thử nghiệm, chưa có đánh giá cảm nhận trên thiết bị. Lưới CCCLB giữ đường MCV2 và 14 mode. TRACE Astra có namespace riêng.
- Có thể dò video bằng đường Get Video sẵn có khi trang còn hợp lệ hoặc nhập URL trực tiếp. Chỉ tải HTTPS trực tiếp, không gửi cookie WebKit, không theo redirect hay đăng nhập, không hỗ trợ HLS offline, blob hoặc DRM. HLS của CCCLB vẫn độc lập. Tải đủ rồi kiểm tra file cục bộ, track hình, khả năng xuất, đọc sample, giải mã khung hình và audio PCM. Kiểm thời lượng, khung hình và thời gian các track sau export. Các phép kiểm chưa chứng minh đồng bộ cảm nhận hay độ chính xác mọi điểm cắt.
- Nén qua AVAssetExportSession. Mục tiêu dung lượng mềm 35 MB có điều chỉnh theo thời lượng khoảng 3,6–7,5 MB/phút. Preset có thể bỏ qua giới hạn hoặc không xuất được. Giữ bản tải hợp lệ nếu không tiết kiệm, máy nóng hoặc nén lỗi. Có tùy chọn giữ nguyên. Chọn giữ/bỏ các đoạn, xem từng đoạn, ghép theo thời gian hoặc tách thành từng tệp. Ưu tiên passthrough nếu không yêu cầu nén. Thay thế chỉ sau xác nhận, kiểm tất cả đầu ra và commit. Có thể giữ cả bản cũ.
- Một tác vụ tạo media ở tiền cảnh, có tiến độ và hủy. Có thể đóng Kho để duyệt. Không đảm bảo chạy nền hoặc tiếp tục tải sau kill. Cần chỗ cho tệp tạm, bản xem và các đầu ra. Tệp tạm trước giao dịch có thể chờ hệ điều hành dọn sau kill. Nếu chưa dọn được giao dịch hãy chạy phục hồi Kho. Dữ liệu nguồn, kể cả token trong URL, có thể đọc được trong backup. Không chia sẻ bản thật để debug.

## Xác minh cho Tuất

Dùng ref ứng viên cố định, so `git rev-parse HEAD HEAD^{tree} HEAD^` với bàn giao. Build riêng, truyền `LAB_SOURCE_SHA` bằng SHA đã checkout để TRACE ghi đúng nguồn. Kiểm XcodeGen, Swift 5 language mode, bản Xcode/SDK, target Release arm64 unsigned, bundle, version và build trong Info.plist của IPA. Lưu run ID, SHA build và SHA-256 của IPA riêng. Không gắn nhãn release, dispatch publish, cập nhật Latest hoặc merge main.

Chạy bộ Darwin hiện hành bao gồm readers lịch sử, LabHistory, LabTrace, CCCLB, kiểm MCV2 và [hosted runtime](../Tests/MediaRuntime/README.md). Thử tệp hỏng, lỗi dung lượng, hủy, kill khi thay và tách file, restore thiếu member, phát trực tiếp từ kho khi offline. Đo lại đường tải, nhiệt, RSS, UI, scroll, thời gian treo và độ chính xác A/V khi có môi trường Apple. Chưa yêu cầu owner cài ứng viên.

**Rollback** · Giữ nguyên container và IPA 666. Chỉ nhập bản sao native đã xác minh vào container riêng. Quay lại bản cũ bằng đúng IPA và bộ dữ liệu nguyên vẹn trước nâng cấp. Không mở schema 6 bằng app cũ, không copy ngược vào LAB. Dữ liệu tạo sau nâng cấp cần giữ cùng ứng viên hoặc xuất ra Tệp. JSON trước migration không thay cho bản sao đầy đủ của media.

## Bằng chứng local

Linux x86_64, Swift 6.0.3, OpenSSL cho shim SHA-256, mô phỏng observation và security scope. Các lệnh từ gốc repo.

- `bash Tests/CorePerformance/upgrade-666.sh` biên dịch writer LAB từ đúng commit, tạo fixture và mở bản sao trong ứng viên. So ID, tag/note liên quan, URL gốc, setting, byte lưới và preimage. Fixture lịch sử từ `52880ce476f9cbdc13f93ad5c892d56b26d7aba2` cũng qua `VaultRegression --historical`.
- `bash Tests/CorePerformance/vault-linux.sh` chạy VaultRegression, PersonalToolsRegression và StateRegression. Có kiểm snapshot/recovery, SIGKILL cho journal cũ và restore, lỗi writer, thử giới hạn ghi, promotion, stale, trùng URL, chuyển/gộp, Đã check, hủy, thay và tách nhiều file. Schema 6 mô phỏng gián đoạn bằng các link tồn tại trước recovery. Media 5.000.001 byte trong test là payload tổng hợp, không phải bằng chứng codec. Kiểm cả giải nén portable và từ chối member hỏng.
- DiagnosticsRegression, CCCLBLifecycleRegression, LabTraceRegression và LabHistoryRegression qua trên Linux. LabHistory dùng Swift Crypto 3.3.0 trong package thử ngoài repo. Năm bộ JavaScript dùng Node bao gồm CCCLB, gesture, media, bridge và Personal Tools.
- `python3 Tests/CorePerformance/run.py a593a09 WORKTREE` trên mốc phát triển trước cache JSON cuối, không catalog, 5.000 tab. Median selectRows 0,048 → 0,048 ms, childFirst 0,091 → 0,096, standalone 0,077 → 0,083, closeUndo 8,25 → 7,68, searchFilter 19,73 → 21,89. Đây là số đo model. Không có căn cứ suy ra cuộn SwiftUI hay WebKit trên iPhone nhanh hơn.

### Benchmark catalog

`bash Tests/CorePerformance/vault-scale.sh`, Swift -O, mỗi cấu hình bỏ một lượt đầu, 20 lần đổi tab, snapshot và flush ghi đĩa. Số dưới là ms p50/p95, riêng mở lạnh là một lần khởi tạo store. Lookup quét exact URL của tất cả tab. Harness tạo 1.000 Resource và 1.200 bản ghi asset tổng hợp. So LAB và v6 lưới theo cùng cấu trúc nội dung, giữ thêm đối chứng v5 trên mã mới. Hỗn hợp v6 dùng 600 ảnh, 400 video, 200 lưới. Không đọc file video trong benchmark này.

| Tab | Cấu hình | Mở lạnh | Snapshot | Flush | Lookup |
|---:|---|---:|---:|---:|---:|
| 800 | LAB v5 | 54 | 2.564/9.302 | 78.638/160.334 | 0.544/1.749 |
| 2000 | LAB v5 | 103 | 2.028/4.668 | 64.779/87.306 | 0.799/1.704 |
| 5000 | LAB v5 | 187 | 2.514/4.433 | 101.960/214.484 | 1.540/3.897 |
| 800 | Astra v5 | 181 | 0.046/0.176 | 54.702/81.889 | 0.586/1.193 |
| 800 | Astra v6 lưới | 47 | 0.044/0.068 | 10.620/12.177 | 0.418/0.907 |
| 800 | Astra v6 hỗn hợp | 52 | 0.047/0.213 | 14.951/22.591 | 0.583/1.300 |
| 2000 | Astra v5 | 81 | 0.098/0.813 | 62.858/113.790 | 0.842/1.591 |
| 2000 | Astra v6 lưới | 99 | 0.110/0.284 | 23.425/29.672 | 0.949/1.857 |
| 2000 | Astra v6 hỗn hợp | 103 | 0.113/0.277 | 21.834/29.017 | 0.950/1.400 |
| 5000 | Astra v5 | 167 | 0.386/0.640 | 90.653/108.282 | 1.903/2.476 |
| 5000 | Astra v6 lưới | 252 | 0.357/0.703 | 53.529/68.254 | 2.094/2.447 |
| 5000 | Astra v6 hỗn hợp | 210 | 0.478/1.961 | 69.116/94.177 | 2.575/3.787 |

Ở 5.000 tab, v6 lưới giảm median snapshot từ 2,514 xuống 0,357 ms, flush từ 101,960 xuống 53,529 ms. Mở lạnh trong lượt này tăng 187 → 252 ms, lookup toàn bộ tăng 1,540 → 2,094 ms. Peak RSS quan sát qua VmHWM cho cả tiến trình LAB 56.156 KiB và Astra 58.252 KiB. Tiến trình Astra chạy nhiều cấu hình hơn. Không quy chênh lệch RAM cho riêng cache. Số đo có nhiễu do môi trường dùng chung, thứ tự chạy và cache hệ thống. Không dùng làm ngưỡng pass/fail, suy ra tốc độ render hoặc kết luận JSON là nguyên nhân stall.
