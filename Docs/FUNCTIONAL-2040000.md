# MiniCC 2.4.0 / 2040000 · Bàn giao Tuất

Candidate riêng `codex/minicc-2.4.0-qa` từ 2.3.1 / 2030100, `22a795bbfd366596734fd9e3d9fb27d03b31b6dc`. Đối chiếu LAB 102 `4bf272cd854c53383acc74d218807aaf570faba5` và capture LAB 666 `a593a09de8004322523118cd1bc5ed1c800b2e29`. SHA chốt nằm trong phiếu bàn giao kèm theo. Không merge main, publish Latest hoặc dùng container thật. Giữ bundle ID Astra và định dạng Kho.

## Trạng thái trước Apple QA

| Mục | Căn cứ và thay đổi | Cần kiểm trên Apple |
| --- | --- | --- |
| F01 | 8 lượt canvasAccess đã decode và verified. Chưa quy được hết cho CORS. Sau lỗi WebKit, NativeFrames tải HTTPS vào thư mục tạm, AVAssetImageGenerator lấy JPEG, worker offline chỉ ghép ảnh. Có hủy và dọn tệp. | So sánh 0/16 cũ với cả 12 và 16 ô. Tìm avFallback, avTiles, avFailed trong trace. Kiểm tra lưu, crop và sửa ô. |
| F02 | 3 mediaLoad, có HLS 404, khác 5 sourcePending. Nhận MOV/M4V và video không đuôi, dùng evidence mạng cho blob, thử lại qua Downloader sau các engine web. | Player đang phát, iframe, URL hết hạn, codec lạ. Nguồn mới phải chọn lại để tránh tải nhầm. |
| F03 | Bỏ yêu cầu cùng origin và fMP4 đơn. Master thử tối đa 4 variant từ bitrate cao, URI tương đối theo URL sau redirect, range 206, fMP4, TS H.264/AAC, audio riêng ghép passthrough. Giữ xác minh, nén và receipt. | Cả hai chế độ lưu. Kiểm dài, đầu/cuối, lệch tiếng, dung lượng, hủy giữa segment, variant hỏng, range sai. |
| F04 | Chưa biết mã HTTP từng ảnh cũ. Lấy UA và cookie theo host/domain, path, hạn dùng từ phiên WebKit đã xác nhận. Referer gốc và Origin cho CDN. Dựng lại request từng hop, giữ Range. 401/403/410 có thông báo riêng, mediaHTTPStatus chỉ ghi số. Dò lại khi lỗi nếu sheet còn mở. | Máy chủ TLS giả lập, token lặp và %2F, cookie sai path/domain, redirect và challenge. Xem TRACE không chứa dữ liệu bí mật. |
| F05 | Sheet dùng Bool có thể còn mở khi draft biến mất. Đổi sang item giữ draft, chỉ đóng giao diện nhập khớp ID sau commit thành công. | Trang mới, trang đã lưu, đóng rồi mở sheet khác trước hoàn tất, lỗi ghi và retry receipt. |
| F06 | LAB 666 có cùng cơ chế play trước callback. Chưa chứng minh nguyên nhân trôi. Đăng ký callback rồi seek khi pause, kiểm sai số 0,25 giây, seek lại khi trượt. Giữ mẫu 5–98%. | Video có timecode, lần lạnh, chế độ nguồn điện thấp, seek chậm. |
| F07 | Đối chứng owner là LAB với 2.1.0. Giữ Web · all, chấm điểm theo diện tích và trạng thái, xoay qua các frame báo video, hỗ trợ blob, dò lại khi đổi hoặc bị từ chối, WebKit và PiP chuẩn, 30 giây. | Giữ link từ reader, iframe thay player, quảng cáo ngắn, PiP khác, hủy, quay lại, hết video và owner thực. |
| F08 | Menu giữ trang, media và lưới. Dùng lại xem, quản lý, chuyển và xóa có xác nhận. | Thử trên bản sao. Xóa riêng giữ Resource và ghi chú. |
| F09 | Quét thụ động lúc mở công cụ từ web. Dùng lại yêu cầu và kết quả trong 30 giây. CCCLB mượn snapshot mạnh một lần rồi xác minh khi chọn. Dò chủ động và dò lại vẫn độc lập. | Get Media → Kho → CCCLB, chuyển tab, đổi URL, back, iframe mới. Mở Kho không phát hay tải video. |

## Đánh đổi và giới hạn

- Cookie đích và origin player được gửi rộng hơn, kể cả CDN/redirect. Bộ lọc thủ công không mô phỏng đầy đủ SameSite, phân vùng cookie và chính sách referrer của Safari. URL dán tay không nhận cookie phiên. Không ghi URL hay cookie vào TRACE. Cache trong RAM lâu hơn vòng đời sheet.
- Native có thể tải lại cả phim, cần mạng, pin, dung lượng và thời gian trong deadline cũ. iOS có thể dừng tác vụ. Offline vẫn dùng canvas cho JPEG local. Không phục hồi blob chỉ có dữ liệu trong bộ nhớ, DRM, HLS mã hóa, live, discontinuity, gap hoặc master lồng. TS tối đa 48 MiB mỗi đoạn. Không bù offset audio phức tạp. Mux.js v7.1.1 Apache-2.0 từ videojs/mux.js, entry lib/mp4/transmuxer.js, gói module CommonJS theo ID, kèm license. Không tải mã từ web khi chạy.
- Không khẳng định đã tái hiện lỗi thực trên iPhone. Không dùng URL riêng làm fixture.

## Tuất tiếp quản

1. Fetch branch, checkout detached SHA trong phiếu. Kiểm tra HEAD sạch, parent, version/build. Chạy lại harness riêng QA #82 với 33 ca cũ, cập nhật kỳ vọng cũ về redirect CDN, thêm các ca trên. Dùng số test đúng theo manifest sau khi bổ sung. Chạy Darwin strict, 6 bộ JS, Tests/MediaCompatibility.cjs (Node, Playwright, Chromium, ffmpeg), Tests/HostedGateRegression.sh. Dựng fixture theo Tests/MediaRuntime/README.md. Dùng bash Tools/hosted-qa.sh với số test và cờ xcodebuild của harness. Giữ xcresult, summary, log đã lọc. Không tính skip hoặc thiếu artifact là đạt.
2. Môi trường local đã qua 6 bộ JS, hosted gate giả lập, chuyển 3 đoạn TS tổng hợp thành MP4 H.264 6 s và AAC 6,097 s, ghép 16 JPEG offline. Tests/LabBrowser.cjs với MP4 tổng hợp và hai bản hls.js, 5 lượt 16/16 và 3 lỗi dự kiến. Tree-sitter không thêm lỗi cú pháp so với baseline. Chưa chạy compiler Swift, XCTest, TLS Apple, CI, IPA hoặc thiết bị.
3. Kiểm quota trước CI. Với Bitrise, pin SHA và khôi phục overlay trước Release. Nếu dùng GitHub Actions, kiểm tra head branch trùng SHA rồi chạy `gh workflow run build.yml --ref codex/minicc-2.4.0-qa -f runner=auto` nếu workflow khả dụng trên default branch. Không dùng publish-release. Đối chiếu head_sha, provenance.json, Info.plist, SHA-256 IPA unsigned, Xcode 16.4 / Swift 6.1.2 / SDK 18.5. Nếu build riêng chạy xcodegen generate và bash .github/scripts/build-ipa.sh trong checkout sạch với môi trường CI tương ứng. Chỉ chuyển IPA riêng đúng SHA sau QA. Gửi Codex mã lỗi, bước tái hiện, log và ca hồi quy nếu có lỗi logic.
