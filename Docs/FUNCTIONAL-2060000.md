# MiniCC 2.6.0 · 2060000 · bàn giao mini Tuất

Candidate local, DEVICE_PENDING. Bản 250 đối chiếu 0e4b5cf3d77454364934690d1ff605832f92a1de. Nền GE07 257 / 2050700 là 08852889fde5d1bb2de328fd5b77cabee6acdf87, tree c44d49c39f7afc85e52c14576624b979f44ecc7b. Snapshot local 4c47a4fbdcf841bb79daac54a0db782ba46ad9ae cùng tree, khác lịch sử. Main bc42f04 không phải nền. Theo hồ sơ #99, IPA 257 có 7.508.132 byte, SHA256 a4e3565664ee66fbd85815842521a7953b37757777c8032e5d5e099f7d64aad6. Chưa đối chiếu trực tiếp file IPA.

## Roadmap và bàn giao

1. Đã đối chiếu mã GE, SCTB, deep và bản tổng hợp log. Đã sửa trong một batch, giữ bundle local.minibrowser.cc.astra2, giữ quy trình phát hành. Các mục dưới đây là thay đổi source hoặc giả thuyết cần kiểm chứng.
2. Mini Tuất dùng nhánh riêng từ 08852889, kiểm tra tree trên, chạy `git apply --check MiniCC-260.patch` rồi `git apply --index MiniCC-260.patch`. Đối chiếu `git write-tree` với manifest. Không áp thêm patch nếu đã dùng ZIP nguồn mới. Không đưa commit snapshot vào lịch sử upstream.
3. Mini Tuất phụ trách generate project, typecheck, XCTest, CI, build và ký. Kiểm tra target có FrameRanges.swift và tài nguyên JS. Chưa merge Main, chưa publish Latest. Chỉ chốt sau ma trận thiết bị bên dưới. Nếu cần quay lui, dùng nhánh nền và bản sao dữ liệu trước thử nghiệm.

## Bằng chứng và quyết định kiến trúc

- 70 lượt rolling gồm 37/33 trên 250/257. staleSource 17/18, cả 18 lượt trên 257 có attempt 0. Crop, hủy, retry có trong mẫu nên không chia ra tỷ lệ video lỗi. Thiếu TRACE/LIGHT/HEALTH và HTML gốc trong bộ slim. Theo bản tổng hợp, 64 scan trung bình 259,7 ms, median 11,8, 20 từ 100 ms. Trong 81 stall chỉ 7 giao scan, 3 giao CCCLB. Chưa đủ gán nguyên nhân cho persistence, catalog hay WebKit. Peak app 131,53 MiB không bao gồm WebKit. Không cộng các luồng log, không suy byte video từ Health.
- 427 mất 35.856 ms đến kết thúc, preview 36.812, chờ xác nhận 4.370. Native document lỗi mediaLoad ở 5.773, opaque tiếp tục lỗi, avFallback 6.394 đến avTiles 35.125 gồm tải và lấy mẫu. Offline capture chỉ 171 ms. Mã cũ gọi DirectDownload.fetch về file trước sample. 250 có 4153 mất 131.168 ms trong AV, 6041 mất 154.398 ms. Không có byte thực từng lượt.
- HLS 1612, 1760, 2193, 3345 có 14/14/26/17 segmentTiming với tổng lần lượt 7.768/7.178/36.893/48.950 ms. Có chồng lấn. 3345 load 2.358, capture 51.692, compose 160 ms. Ưu tiên giảm chờ seek và tải thừa.
- SCTB dò trang, network và video, tạo video anonymous, chọn Hls.js nếu hỗ trợ (buffer 1/2 s, back 0), play đến readyState 2, gán currentTime, poll 100 ms, dùng callback frame, nudge, nhảy buffered, play/pause 150 ms, so chữ ký, reload sau lỗi lặp rồi ghép. MiniCC còn xác minh document, xác nhận nguồn, dựng WK riêng, kiểm tra frame, giữ tile để sửa, từng thử nhiều context rồi tải local. Đây là các khả năng giải thích chênh lệch. Chưa đo riêng chi phí từng bước trên máy.
- MP4 remote Auto đi thẳng AVAssetResourceLoader qua scheme riêng, probe 2 byte, đòi 206 đúng khoảng, kích thước và validator khi có, kiểm tra redirect theo MediaAccess. Cache 12 khối, đọc 64/128 đến 256 KiB, trần mỗi lượt 384 request và min(48 MiB, xấp xỉ 2/3 file). Hủy response bỏ qua Range tại header. Chấp nhận partial hoặc báo không tua được khi không đáp ứng. Trần áp dụng cho payload được nhận, không phải toàn bộ byte trên dây, không cộng gộp các lượt thử của người dùng. Có thể hụt khung trên file ngắn/GOP dài. Offline dùng để ghép/crop và xử lý file local. JS MP4 loopback dành cho fixture.
- HLS giữ một worker, bỏ chờ cố định ở Auto, dùng sự kiện và tiến triển dữ liệu, giới hạn rendition theo kích thước, tránh reload cuối, phân biệt HTTP và không fallback tải file. Giữ kiểm chứng khung và phục hồi. Không thêm player/prefetch song song hay can thiệp player trang. Hls.js chỉ đếm phần quan sát được, native WebKit có thể thiếu byte.
- GetMedia chỉ sau long press thành công. Dùng chung scan còn hiệu lực, ưu tiên video đang phát, vẫn kiểm tra lại khi chọn. Không gắn thêm scan vào chuyển tab. So sánh nguồn chỉ đọc, chuyển tại chỗ sau xác nhận, hủy quyền của phiên cũ, lưu thành công kết thúc phiên. Giữ JPEG để so sánh, giảm tile phụ khi vượt ngân sách, có thể mất khả năng crop lưới cũ. Mốc mặc định 5–98%, lệch nửa bước, giữa 25–75%, cuối 55–98% theo quyết định người dùng.
- Auto học theo nhóm nguồn và context, tách family, ba ca độc lập đủ hiệu quả để ưu tiên mode HLS hoặc tăng kích thước đọc MP4 nhiều request. Lỗi tương thích tạm tránh một ngày, hết hạn sau 14 ngày, có reset. Không tính crop, stale, hủy hay retry thành nhiều phiếu. Chưa chứng minh lợi ích dài hạn. Deep giữ một file 70 lượt, thêm thời gian chờ, native load/sample, HTTP, byte khi biết, lý do chọn và gián đoạn. Không thêm UI diagnostics.

## HOLD và kiểm thử Apple còn thiếu

Tất cả mục chạy app dưới đây là DEVICE_PENDING. Dùng iPhone 11 iOS 18.7 LiveContainer, bản sao hồ sơ 2.300+ tab. Đo cả launch, chuyển tab, đóng/mở, khôi phục sau kill, migration Kho và archive cũ, stalls, CPU, RAM app và WebKit, thermal. So sánh cùng thao tác trên 257.

- CCCLB kiểm tra engine thật, web/media, capture/repair, lý do partial. Thử short tap, giữ chưa đủ, long press, mở hai công cụ, đổi tab/SPA/iframe khi ẩn và đang chạy, giữ hoặc đổi nguồn, callback muộn, nguồn rỗng, hủy retry, chọn lưới, crop, lưu đúng một ảnh, mở lại. Kiểm tra ba family, retry một family, 403/410, offline, reset, expiry và log rolling.
- MP4 dùng Tests/MediaRuntime/serve.py với flower.mp4 bình thường và query range=ignore, range=wrong, status=403, status=410. Thử trực tiếp FrameRanges và HTTPS ngoài loopback. Kiểm tra probe, tổng payload, moov đầu/cuối, redirect đổi origin, cookie, ETag thay đổi, không tạo file tải tự động. HLS thử VOD master, TS, fMP4, byte range, discontinuity, thiếu segment, slow progress, CORS và cancel. Xác minh chất lượng bằng mắt.
- Viewer 250 dùng NavigationLink closure, GE chuyển sang value ở cha và link con trong grid. Giả thuyết selection mất khi grid cập nhật. Chuyển sang sheet do cha giữ. Kiểm tra mở liên tiếp ảnh/video khi catalog đổi, zoom, fullscreen giữ rate, vào cutter và quay lại vị trí Kho. Cutter thử cả giữ/loại, kéo thân qua hai phía, thả chồng, gap, thêm đoạn, chọn theo ID, xem nối và đối chiếu dung lượng xuất.
- Downloader kiểm tra metadata, từng job tải/nén, direct link giả HTML, URL trang và media lưu Kho. Ảnh riêng thử cover thư mục con, lịch sử nén, ảnh lỗi xen giữa, hủy sau ảnh hiện tại, cuộn Viewer ảnh lớn. TabsSheet thử title inline với Dynamic Type.
- QMEN và QZO còn HOLD. Đã chỉnh phạm vi Referer và parser playlist, chưa có log gốc và phiên tái hiện để xác định 403 hoặc lỗi cụ thể. X tiếp tục HOLD.

## Đối chứng cục bộ

[24 dòng kết quả](benchmark-2060000.jsonl) từ Tests/CaptureBench.cjs trong đợt triển khai trước chỉnh cuối. Chromium, Hls.js 1.5.20, H.264 640×360 24 fps 42 s GOP 48, TS 2 s, 12 mốc, tile 320 JPEG 0,60. Một mẫu mỗi ô, lần đầu và lặp cùng context, độ trễ thêm mỗi request 0/200 ms. Cả 24 trả 12/12. Thời gian JS tính bằng ms.

|Nguồn, delay, lượt|257|260|SCTB|
|---|---:|---:|---:|
|HLS 0 đầu|9156|7507|9489|
|HLS 0 lặp|8939|7363|9323|
|HLS 200 đầu|11217|10037|11600|
|HLS 200 lặp|8938|7383|9176|
|MP4 JS 0 đầu|2602|2385|3013|
|MP4 JS 0 lặp|2595|1624|2890|
|MP4 JS 200 đầu|2980|1130|3301|
|MP4 JS 200 lặp|2901|1410|3275|

Các trường first, ms là thời gian trong harness. bytes là body server đưa ra, có thể gồm phần bị hủy. MP4 JS có thể yêu cầu tương đương cả file, không đại diện cho AV Range sản xuất. Không đo discovery, xác nhận, WK boot, Swift, fallback ngoài JS hay tài nguyên iOS. Chưa kết luận nhanh hơn SCTB.

Tái lập bằng Node với Playwright, Chromium và Hls.js theo harness, truyền source SCTB tin cậy riêng.

```sh
D=$(mktemp -d)
ffmpeg -loglevel error -f lavfi -i testsrc2=size=640x360:rate=24 -t 42 -c:v libx264 -threads 3 -preset veryfast -g 48 -sc_threshold 0 -movflags +faststart "$D/flower.mp4"
ffmpeg -loglevel error -i "$D/flower.mp4" -c copy -hls_time 2 -hls_list_size 0 "$D/fixture.m3u8"
git show 08852889fde5d1bb2de328fd5b77cabee6acdf87:MiniBrowserCC/CCCLBCapture.js > "$D/257.js"
node Tests/CaptureBench.cjs "$D" "$D/257.js" "$SCTB_SOURCE"
```

Trên máy chạy luân phiên 257/260/SCTB ít nhất ba lần mỗi nguồn, cùng chất lượng, mốc, server và mạng. Tách MP4/HLS, nhanh/khó, cache lạnh/nóng, đủ/thiếu/lỗi. Ghi từ yêu cầu đến preview, riêng discovery, chờ người dùng, boot, load, first valid, capture, recovery, fallback, compose, byte từ server/proxy khi có, request và tài nguyên. Báo từng lượt và median, giữ cả lỗi và dữ liệu thiếu.

## Trạng thái test local

Bảy bộ Node qua ở lượt cuối gồm BridgeDocumentRegression, CCCLBRegression, FunctionalRegression, ImageGestureRegression, MediaScriptRegression, PersonalToolsRoutingRegression và MediaCompatibility. LabRecovery và LabBrowser qua ở lượt trước, chưa chạy lại sau chỉnh cuối. Tree-sitter đọc được các tệp Swift đã đổi. Chưa chạy compiler Swift, XCTest, simulator, device hay CI cho candidate.
