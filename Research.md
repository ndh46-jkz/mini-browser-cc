# Hồ sơ kỹ thuật · Quick PiP

## Mức bằng chứng

- Đối chiếu [6060602](https://github.com/ndh46-jkz/mini-browser-cc/tree/a593a09de8004322523118cd1bc5ed1c800b2e29) trên lab/666-ccclb. project.yml ghi 6.6.6 và local.minibrowser.cc.lab666. WebViewPool đặt .all và cho PiP. WebViewScripts có đường chuyển presentation mode của player hiện có. PiPMessageHandler dùng world và frame. TabWebCoordinator+UI cung cấp link qua WKUIDelegate. CallbackEpoch gợi ý vô hiệu hóa callback theo đời đối tượng. CCCLBWorker dùng store tạm, [] và tắt PiP cho capture. Không chuyển cấu hình đó sang reader. MediaDiscovery, CCCLBDiscovery và Docs/LAB-666.md cho thấy cần phân biệt URL ứng viên với khả năng dùng nguồn. Con số capture và lỗi canvas trong tài liệu owner không đánh giá được PiP.
- Đã đọc upstream [WKWebView.mm](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebView.mm#L1314-L1326), [ScriptController.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/bindings/js/ScriptController.cpp) và [HTMLVideoElementPictureInPicture.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/Modules/pictureinpicture/HTMLVideoElementPictureInPicture.cpp). Hai overload evaluate và callAsync truyền forceUserGesture:YES. ScriptController lập UserGestureIndicator khi chạy script. Có nhánh removeTransientActivation phụ thuộc cấu hình. API PiP chuẩn kiểm tra transient activation khi chưa có PiP. Đường prefixed có thể khác. Không suy ra gesture đi qua await, timer, tải trang hay mọi phiên bản iOS. Vì thế Web mặc định gọi lại evaluate ở đúng frame khi player báo playing. Ưu tiên webkitSetPresentationMode nếu hỗ trợ, nếu không thử API chuẩn. Chỉ dùng API công khai.
- Đối chiếu hai tệp MINICC_MEDIA_LAB_CONTEXT.md và context-6.txt. Đề xuất GPT giữ context đáng thử cho blob, iframe, session. Tín hiệu upstream chưa chứng minh một chạm. Hướng Gemini giải phóng web sớm hữu ích khi URL dùng độc lập. Thất bại một cấu hình ẩn không loại trừ web hiện. Bug [303885](https://bugs.webkit.org/show_bug.cgi?id=303885) ở PWA không chứng minh hành vi WKWebView. Báo cáo cũ về pause khi override audio là lý do giữ audio WebKit tự quản, chưa tái hiện.
- Theo trích dẫn Apple trong hồ sơ, [custom PiP](https://developer.apple.com/documentation/avkit/adopting-picture-in-picture-in-a-custom-player) cần bắt nguồn từ tương tác người dùng. Lệnh menu rõ ý định, khoảng trễ có được chấp nhận hay không là câu hỏi thực nghiệm. Không tự kích hoạt từ nền hoặc chỉ do website phát. [Audio](https://developer.apple.com/documentation/avfoundation/configuring-your-app-for-media-playback), [cookies](https://developer.apple.com/documentation/avfoundation/avurlassethttpcookieskey), [cấu hình WebKit](https://developer.apple.com/documentation/webkit/wkwebviewconfiguration/allowspictureinpicturemediaplayback) là điểm kiểm tra SDK. Mạng phiên Linux trả 403 khi đọc trang Apple custom PiP. Chưa xác minh độc lập văn bản hiện tại.
- Linux kiểm tra syntax Swift, chạy Core, Probe trong VM Node với DOM giả, báo cáo Python và ffprobe. CI mới xác định khả năng biên dịch SDK. Cần đo trên iPhone 11 iOS 18.7 và phân biệt LiveContainer với bản ký chuẩn. Chưa kết luận đổi policy, engine thắng hoặc khả năng chạy nền.

## Ranh giới kiến trúc

Lab.swift giữ reader nguyên kích thước. Worker nổi che một phần trang, không tạo tab. Reader luôn .all, PiP tắt để giảm tranh chấp. Cùng store nonPersistent của riêng Lab giúp login nhưng website có thể thay session dùng chung. Reader vẫn có thể bị iOS thu hồi. Web · [] chỉ là đối chứng có rủi ro autoplay. Không có adblock hoặc bảo đảm chọn đúng video. Cho đến khi có dữ liệu, giữ .all cho đọc thông thường. Chỉ cân nhắc nới worker nếu nhiều lượt cùng đích cho thấy lợi ích mà không phát ngoài ý muốn.

Trial.swift là chủ sở hữu một lượt, callback yếu hoặc kiểm tra stopped, generation đổi khi commit trang chính. Probe.js chạy trong isolated world mọi frame, quét tối đa 32 video mỗi frame mỗi 400 ms trong khoảng 22 giây. Chọn điểm cao nhất trong 800 ms đầu có ứng viên theo diện tích, ready và trạng thái phát. Điểm có thể cũ. Token nội bộ theo document và ID theo node/nguồn, kiểm tra lại trước khi dùng. Không vét script, shadow DOM đóng, manifest trong fetch hoặc player cần click. iframe bị sandbox, thay document hay video đổi src có thể thất bại. Không chuyển blob, MediaStream hoặc nguồn chưa rõ sang AV. Dừng khi thấy dấu hiệu bảo vệ được theo dõi, không có license handler hay xử lý DRM.

AV tách worker trước khi tạo AVURLAsset. webReleased chỉ xác nhận tháo tham chiếu chủ động. Cookie tùy chọn từ store tạm, không sao chép về MiniCC. UA không thay thế Referer, Origin, IP, token, SameSite hoặc cookie từng host của playlist, segment, key và redirect. Không dùng key header không công khai. Không thử lách từ chối. Nguồn cần context nên thử lại bằng Web. AV bật playback/moviePlayback, quan sát AVPlayerLayer và controller mỗi 250 ms, dừng và deactivate khi cleanup. Category có thể còn thay đổi trong process host. Trả false cho yêu cầu khôi phục UI, kết thúc lượt khi thoát PiP. Chưa hỗ trợ chuyển tiếp về player toàn màn hình.

Tái dùng trước Core, từ vựng sự kiện, kiểm tra frame/node và ownership. Khi tích hợp tương lai phải nối epoch tab, kiểm tra PiP hiện hữu, audio focus, session store, hỗ trợ khôi phục UI và hủy chính xác. Không gắn lifecycle capture CCCLB với player sống lâu. GetMedia có thể nhận loại nguồn và độ tin cậy, External JS không được nhận bridge hoặc quyền player. Không merge nguyên cây này.

## Đọc TRACE

JSON schema 1 có batch UUID, build SHA, OS, run tăng dần, ms đơn điệu từ lúc khởi tạo, event và value số nguyên. Tối đa 2000 bản ghi, dropped đếm số đã loại. run 0 là trước thử. Không ghi URL, host, token, cookie, UA, nội dung hay error description. Dữ liệu nguồn tồn tại trong RAM khi xử lý. Chạy `python3 Tools/summary.py trace.json`. Dấu gạch là thiếu quan sát. manual chỉ thấy nút Lab, cần ghi riêng thao tác trong trang.

| Tín hiệu | Ý nghĩa |
|---|---|
| command, mounted, commit, loaded, frame, visibility | Đã nhận, gắn window, tiến trình tải, document.hidden. Hidden của UIView có thể khác DOM |
| found, selected, source, ready, muted | Điểm, ID cục bộ, loại, readyState, mute |
| sitePlaying | Media không phải node đã chọn phát trong worker, value là muted. Không xác định nguyên nhân hoặc âm thanh nghe được |
| evalReturned, playCall, pipCall | true chỉ cho biết probe nhận lệnh. Hai Call ghi userActivation.isActive, -1 nếu thiếu |
| playError, pipError | 1 NotAllowed, 2 NotSupported, 3 InvalidState, 4 Abort, 5 Security, 0 khác |
| playResolved, playing, advanced | Promise, sự kiện, clock tiến hơn 150 ms. Tua cũng có thể làm clock nhảy. Web ghi videoWidth |
| itemStatus, timeControl, firstFrame, transport | AV unknown/ready/failed 0/1/2, paused/waiting/playing 0/1/2, layer sẵn hình, mã status nếu có |
| webkitReturned, standardResolved, pip.request | Gọi API, chưa đủ kết luận |
| pip.active, scrollDelta, owner.correct/wrong | Web đọc mode hoặc element, AV callback didStart. Độ lệch cuộn theo điểm có thể gồm thao tác chủ động. Owner xác nhận bằng mắt |
| pip.unconfirmed, timeout, stop, cleanup | Sau 6 giây chưa thấy PiP, hạn 30 giây trước khi active, lý do, lệnh giải phóng đã thực hiện |

Có background, foreground, interruption, routeChange, memoryWarning và processLost. Không đo RSS, WebContent, GPU, network process hay xác nhận deinit. Không suy RAM từ số view. JS có thể bị treo khi xuống nền, process kill có thể mất TRACE. Không suy playback liên tục chỉ từ didStart.

## Nguồn kiểm soát

Fixtures/sample.mp4 là FFmpeg testsrc 320×180 15 fps H.264 với anullsrc AAC mono 45 giây. `bash Tools/hls.sh` tạo VOD và HTML dưới dist/hls, dùng trên origin HTTPS thử nghiệm được phép. Đặt MIME m3u8 application/vnd.apple.mpegurl và ts video/mp2t. Không dùng file:// HLS làm chuẩn mạng. So link trực tiếp với HTML cùng nguồn trước khi thử CDN hoặc login.
