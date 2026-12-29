# MiniCC Media Lab · 0.1.0 (102)

Ứng dụng iPhone độc lập cho thí nghiệm Quick PiP. Chỉ dùng nhánh `lab/media-pip-v1`. Cây tệp thay thế toàn bộ dự án ở nhánh này. **Không merge nhánh vào MiniCC.** Bundle ID `local.minicc.research.medialab`. Không có Kho, app group, import, đồng bộ, lịch sử tab hay release Latest.

## Thử trong 3 phút

1. Dùng **MediaLab.ipa** do Tuất lấy từ artifact đúng SHA. Import như ứng dụng mới, container mới trong LiveContainer. Không chọn container MiniCC. Bật PiP hệ thống. Giảm âm lượng trước khi thử web thật.
2. Giữ **Web · all**. Từ màn hình Mẫu cuộn đến mốc cuối, nhấn giữ liên kết, chọn **Mở PiP nhanh** một lần. Không chạm player. Xem clip có chuyển động trong cửa sổ nổi, trang đọc còn nguyên và không có tiếng lạ. Clip màu 45 giây có track âm thanh im lặng.
3. Nếu đúng cả ba, bấm **Đúng**. Nếu sai video, mất vị trí, không phát hoặc thiếu PiP, bấm **Sai**. Đây là ghi chú cho lượt gần nhất. Thử về Home 5 giây khi PiP đã hiện, quay lại, đóng PiP. Bấm **Hủy** để dừng nếu cần. Lượt chưa có PiP tự dừng sau 30 giây, có thể trễ nếu hệ thống treo app.
4. Chọn **AV · sạch** rồi **Lại** cho cùng link. Thử thêm **Player xuất hiện sau 3 giây**, iframe và trang trống. Nếu menu file cục bộ không xuất hiện, thử trang HTTPS. **Mẫu** đưa trang đọc về bộ thử. **Mở** duyệt URL, **PiP** bên phải địa chỉ chạy trực tiếp URL nhập. Chỉ dùng HTTPS có quyền xem. Lượt mới tạm dừng media trang đọc, không tự phát lại.
5. **TRACE → Xuất → Lưu vào Tệp** trước khi thoát. Gửi JSON sau khi xem lại. Ghi riêng số lượt, loại trang (MP4, HLS, iframe), LiveContainer hay cài chuẩn và quan sát nghe/nhìn. Tránh ảnh chụp thanh địa chỉ. Không có bản lưu tự động. File chia sẻ tạm được xóa sau khi đóng bảng chia sẻ nếu app còn chạy.

## Phép so sánh

Chọn mode chỉ ảnh hưởng lệnh kế tiếp. **Lại** nạp lại đích, có thể gặp URL hết hạn. Đang có PiP thì từ chối lượt mới cho đến khi đóng hoặc Hủy. Lượt chuẩn bị cũ bị hủy khi bắt đầu lượt mới. Nút dưới cùng **Phát** và **↗ PiP** là đối chứng thủ công, dùng trước khi hết hạn. Có thể chạm trực tiếp control trong khung web khi website yêu cầu. Ghi riêng thao tác đó vì TRACE không nhận biết mọi chạm HTML.

| Mode | Phép thử |
|---|---|
| Web · all | Mặc định, giữ chính sách chặt, native gọi JS riêng cho play rồi PiP khi có playing hoặc tiến thời gian |
| Web · timer | Cùng policy, trì hoãn từng lệnh JS 1,1 giây bằng timer. Xem activation đo được, không mặc định nó đã mất |
| Web · [] ⚠︎ | Chỉ worker nới autoplay. Có thể phát quảng cáo hoặc âm thanh. Bắt đầu bằng trang tự phát mẫu |
| Web · ẩn | Vẫn gắn vào cây view, isHidden bật. So với Web · all. Không đại diện view tháo khỏi cây |
| Web · chạm | Đợi awaitingTap, bấm Phát rồi ↗ PiP. Thử control HTML trong lượt khác |
| AV · sạch | Không truyền cookie từ WebKit. MP4/M4V/M3U8 trực tiếp theo đuôi URL bỏ qua discovery |
| AV · cookie | Chỉ truyền cookie Lab khớp chính xác host, path và hạn. Bỏ qua domain cha, có thể thiếu cookie hợp lệ |
| AV · cookie + UA | Qua worker để đọc UA, dùng thêm AVURLAssetHTTPUserAgentKey nếu có uaApplied. So sánh trên cùng trang HTML để giữ đường dò giống nhau |
| AV · chạm | Như AV sạch, đợi hình chuyển động và pip.possible=1 rồi bấm ↗ PiP |

Thử từng cặp ba lần trên cùng trang. Đảo thứ tự để phát hiện ảnh hưởng cache. Phiên WebKit tạm dùng chung trong Lab, khởi động lại tiến trình để làm mới. Dùng trang tự phát với all và [] để so sitePlaying trước playCall. Soát riêng player thật có tiếng, login, iframe khác origin, quảng cáo, signed URL hết hạn, blob và live. Kiểm tra hủy lúc tải, hủy khi phát, Lại nhanh 5 lượt, đổi trang đọc, Home lúc chuẩn bị và khi đã nổi, khóa máy, gián đoạn audio, kết thúc clip và đóng PiP. Ghi mọi lần chạm thêm. Không xem trạng thái API là nghiệm thu bằng mắt.

## Bàn giao CI cho Tuất

Workflow **Media Lab unsigned** chạy push riêng nhánh này trên macos-15, quyền contents read. Chọn run khớp HEAD, kiểm tra job ipa success, tải artifact **MediaLab-<SHA>** trước 30 ngày. Giải nén ZIP ngoài, đối chiếu SOURCE.txt với SHA run và chạy `shasum -a 256 -c SHA256.txt` trong thư mục chứa IPA. Lưu IPA, checksum, SOURCE, URL run và phiên bản Xcode vào khu vực riêng của Lab. Không publish Latest. Khi runner chậm xem hàng đợi, không dispatch workflow MiniCC. Nếu lỗi xem bước build, sửa nhánh Lab và kiểm lại SHA mới. Re-run cùng SHA khi lỗi hạ tầng.

Mac có Xcode, XcodeGen, Node và Python 3 chạy `bash build.sh` từ checkout sạch. Mở project bằng `xcodegen generate`. Build unsigned cần LiveContainer hoặc ký riêng. Linux có Swift, Node và Python chạy `bash test.sh`. Xem [hồ sơ kỹ thuật](Research.md).
