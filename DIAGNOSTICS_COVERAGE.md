# MiniCC 1.4.0.1 — Ma trận Diagnostics

Ma trận đối chiếu yêu cầu ban đầu của MiniCC 1.4.0 và phạm vi Diagnostics Completion 1.4.0.1.

| Yêu cầu | Trạng thái | Phạm vi đo và cách đọc |
|---|---|---|
| OFF mặc định, LIGHT và TRACE | Implemented | OFF không thu thập, không chạy timer chẩn đoán, không tạo hoặc xóa tệp. Batch đã nhận trước khi tắt được hoàn tất. TRACE tự trở về LIGHT sau 5 phút. Khi mở lại ứng dụng, lựa chọn TRACE trước đó chỉ khôi phục LIGHT. |
| Tệp TXT riêng, không upload, không export | Implemented | `Documents/Diagnostics/MiniCC-Light.txt`, `MiniCC-Trace.txt`, `MiniCC-Health.txt`. Health đi cùng LIGHT hoặc TRACE. Thư mục được đánh dấu loại khỏi backup trên iOS trước khi ghi. Log cũ trong Caches không được chuyển sang Documents. |
| Rotation và giới hạn tài nguyên | Implemented | Tối đa 256 KiB mỗi tệp. Khi thêm batch vượt trần, thay tệp bằng batch đầy đủ có header qua atomic write. Bộ đệm TRACE tối đa 256 sự kiện/batch, Health tối đa 16 mẫu/batch, hàng chờ writer tối đa 4 batch ngoài batch đang ghi. Khi quá tải, số bỏ được báo trong Health. Writer riêng và ưu tiên nền. |
| Bảo mật dữ liệu | Implemented | Dòng log dùng mã sự kiện cố định, số đo, metadata phiên bản/hệ điều hành và mã dòng phần cứng. Không có URL, domain, title, query, nội dung, cookie, token, Keychain, ID thiết bị cá nhân, UUID tab hoặc lỗi thô. Không đụng JSON của trình duyệt. |
| Header và thời gian | Implemented | Mỗi batch có version/build, phiên bản OS, mã máy của hệ thống, số tab ban đầu, số thứ tự phiên trong tiến trình, mode, thời gian tương đối. TRACE có thời gian tương đối cho từng sự kiện, tính bằng µs. Số tab trong header là ảnh chụp đầu phiên. |
| Count, Average, Min, Max, P50/P95/P99 | Implemented | LIGHT ghi count cho sự kiện đếm. Với metric có giá trị, ghi count, số mẫu, avg/min/max và `p50_est/p95_est/p99_est`. Histogram 65 bucket theo lũy thừa hai. Percentile là cận trên bucket chứa thứ hạng, chặn bởi max đã đo. |
| Thao tác tab, danh sách và tìm kiếm | Implemented | Ghi thời lượng nội bộ của chọn/mở/đóng/chốt/Undo/dedup, close plan, list/search build và số cache hit/miss. Sheet đo từ yêu cầu mở đến `onAppear`. |
| UI responsiveness và main thread stall | Limited | LIGHT thăm dò main queue mỗi 1 giây, TRACE mỗi 250 ms, tối đa một callback chờ. Độ trễ ≥100 ms được đếm như tín hiệu stall theo mẫu. Mốc sheet là SwiftUI `onAppear`. Hai số đo không phản ánh tap-to-photon, FPS hay từng lần hệ thống chặn main. Có thể bỏ sót các stall ngắn giữa hai mẫu. |
| Persistence | Implemented | Mutation, snapshot, encode, ghi/kiểm tra tệp, flush, queue wait, retry, failure, backlog revision và revision gộp lúc submit. Queue wait của writer ứng dụng đo riêng với thao tác ghi. Cùng thời điểm TRACE có thể đối chiếu các công việc chồng lấn. |
| WebView, AdBlock, media và PiP | Implemented | Create/reuse/remove/evict, số WebView trong pool, process termination, mốc navigation, media scan, PiP request/verification/ownership, AdBlock apply/failure. Số pool thuộc WebView do pool quản lý. Auth và Basecore có lifecycle riêng. |
| Tách xử lý máy với mạng/server | Limited | Các mốc delegate WebKit là thời lượng kết hợp. TRACE dùng Navigation Timing trong world riêng để lấy hai khoảng số từ request đến response start và response start đến response end nếu WebKit công bố mốc hợp lệ. Khoảng đầu vẫn gộp transit, chờ server và đường cache/proxy. Không lấy nội dung, host hoặc URL. |
| CPU, footprint, nhiệt, Low Power Mode, memory warning | Implemented | Health ghi bộ nhớ vật lý của tiến trình app qua Mach, CPU tiến trình theo khoảng mẫu (`100000 = 100%` của một core), trạng thái nhiệt, Low Power Mode và số memory warning. Nhịp Health là 30 giây LIGHT, 5 giây TRACE. CPU chưa có ở mẫu đầu nếu thiếu baseline, API lỗi thì trường bị bỏ. |
| NetworkMonitor | Limited | Tái sử dụng bộ đếm interface và phép tính delta của NetworkMonitor. Các mức byte/s thuộc tổng interface vật lý được hỗ trợ của thiết bị, gồm lưu lượng app khác. Mẫu đầu, interface đổi hoặc API thiếu giá trị thì bỏ trường. Không suy độ trễ server từ throughput. |
| Diagnostics self-metrics | Implemented | Health ghi TRACE buffer peak, mẫu TRACE/Health bị bỏ, batch bị bỏ khi writer chậm và tổng lỗi writer đã gặp. Producer overhead đo qua probe mỗi 256 lần gọi khi bật, tính bằng ns trung bình trong batch. Probe đo công của collector sau khi giữ lock, không gồm chờ lock, I/O hoặc chi phí sampler. |
| Final batch khi đổi mode hoặc vào nền | Implemented | Batch được tách theo mode. Vào nền dừng lấy mẫu, ghi batch cuối sau callback lưu browser và dùng thời gian background task còn lại để drain. iOS có thể thu hồi tiến trình trước khi ghi xong. |
| Tổng RAM WebKit, CPU/energy từng tab, FPS và thời gian riêng của server | Unsupported | API hiện tại không cung cấp các số đo này một cách đáng tin cậy. Các số liệu riêng của tiến trình và các mốc điều hướng không thay thế được chúng. |
| Rollback với 1.4.0 | Implemented | Không sửa định dạng trạng thái trình duyệt hay preferences cũ. App cũ bỏ qua thư mục Diagnostics, dữ liệu đã ghi vẫn giữ nguyên. Decoder 0.3.5 và hồi quy dữ liệu vẫn nằm trong gate. |

## Cách xác minh

- `Tests/DiagnosticsRegression.swift` điều phối batch và clock tường minh cho percentile, expiry, mode transition, concurrency, cap, rotation, writer failure và schema. Ca writer mặc định chờ tệp thật xuất hiện. Lỗi in mã ca riêng ra stderr.
- `Tests/StateRegression.swift --diagnostics-benchmark` chạy cùng fixture và chuỗi chọn tab, snapshot, tìm kiếm, cache hit, đóng chờ và Undo ở 800, 2.000 và 5.000 tab. Báo trung vị 7 lượt, đảo thứ tự mode và bỏ lượt làm nóng. Mốc thời gian gồm producer trên model, loại writer nền và samplers của iOS.
- Trên iPhone, kiểm vị trí TXT, backup exclusion, mã máy, CPU/footprint/nhiệt, các trường mạng và Navigation Timing trên một trang thử, main queue khi cuộn hoặc tác vụ nặng, và flush khi xuống nền. Dùng cùng workload OFF/LIGHT/TRACE trước khi kết luận về pin hoặc độ mượt.

### Kết quả Linux

Swift 6.0.3 `-O`, model có shim cho API Apple. Trung vị ms cho 64 vòng thao tác trên mỗi fixture.

| Tab | OFF | LIGHT | TRACE |
|---:|---:|---:|---:|
| 800 | 402,857 | 397,825 (−1,25%) | 360,203 (−10,59%) |
| 2.000 | 907,508 | 968,696 (+6,74%) | 919,392 (+1,31%) |
| 5.000 | 2.485,264 | 2.662,161 (+7,12%) | 2.652,526 (+6,73%) |

Chênh lệch âm và sự đổi thứ tự giữa các mode cho thấy nhiễu môi trường. Các tỷ lệ là chênh lệch quan sát của toàn workload/model, không tách được phần CPU riêng của collector. Phép đo loại I/O chẩn đoán nền, lấy mẫu tài nguyên thiết bị, WebKit và thời gian render.
