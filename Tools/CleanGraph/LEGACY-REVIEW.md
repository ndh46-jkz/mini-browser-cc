# MiniCC CleanGraph · Đọc lại bốn đời mã nguồn

**Kết luận.** Có thể chuyển bằng công cụ trên PC và đường khôi phục sẵn có của 2.3.1. Không cần đổi app, schema trên iPhone hay IPA để thử chuyển. Hai điểm dễ gây hiểu nhầm nhất là tên nhóm và thứ tự. Một tên nhóm có thể còn tìm được dù không hiện ở bộ lọc. Mảng tab giữ đúng thứ tự vẫn có thể hiển thị khác nếu tạo lại ngày sinh của tab.

## Mốc đối chiếu

Đã đối chiếu project.yml, mã tạo dữ liệu và mã đọc lại theo từng commit. Số dòng bên dưới thuộc MiniBrowserCC/Models.swift ở chính commit đó, trừ khi có tên tệp khác.

| Phiên bản | Build | Commit | Bundle |
|---|---|---|---|
| 1.4.0.5 | 1040006 | 52880ce476f9cbdc13f93ad5c892d56b26d7aba2 | local.minibrowser.cc |
| 6.6.6 | 6060602 | a593a09de8004322523118cd1bc5ed1c800b2e29 | local.minibrowser.cc.lab666 |
| 2.0.0.1 | 2000001 | c5775fb3a0c57a3c03b588981c589242dea8ee69 | local.minibrowser.cc.astra2 |
| 2.3.1 | 2030100 | 22a795bbfd366596734fd9e3d9fb27d03b31b6dc | local.minibrowser.cc.astra2 |

Hai bản Astra trùng bundle. Phải kiểm tra đúng container tách biệt trước khi chạy app đích. Build từ source xác định cách đọc, còn JSON thô không tự chứng minh nó đến từ đúng bản nào. Một app mới có thể vẫn lưu schema cũ.

## Các cơ chế đáng giữ

**1.4.0.5** · BrowserTab, assignGroup, openChildTab, makeClosePlan và tabListSnapshot ở dòng 136, 900, 1095, 1238 và 1331. Tab có UUID riêng. groupRootID nối con với một mẹ ở cấp gốc. groupTag thuộc từng tab. Đổi mẹ không đồng nghĩa đổi nhóm. prevTabID phục vụ quay lại. wasAdopted cho biết một tab lẻ đã được nhận vào nhánh và ảnh hưởng Smart Back ở trang đầu. Đây là lý do giữ dấu nhận nuôi trên đúng liên kết có bằng chứng. Không chuyển MRU, tab trước, WebView, trạng thái Home hay lịch sử sử dụng.

Trong dữ liệu chờ đóng, danh sách con đã xác nhận có ý nghĩa. Nếu tập con đã thay đổi thì lệnh cũ không còn hợp lệ. Nếu đóng mẹ và giữ con, app đưa con tạo sớm nhất lên thay, dùng UUID để phá hòa. Công cụ mô phỏng kết quả ấy trước khi gộp, kèm tùy chọn giữ lại cả tab chờ đóng. Tab đóng ở một nguồn có thể còn mở hợp lệ ở nguồn khác. Ba ảnh chụp không cho biết ý định xóa toàn cục.

Dấu trang đời này thêm vào cuối mảng và HomeView.swift dòng 174 duyệt mảng trực tiếp. Không có bằng chứng thư mục để chuyển một dấu trang gốc vào thư mục cùng URL ở bản sau. Snapshot, validate, saveState và loadState ở dòng 1800, 1851, 1885, 2058 ghi một JSON, giữ bản trước ở .bak và có đường cứu khi đọc lỗi. Bản .bak không phải nguồn thứ tư. Tests/Historical1405.swift còn mô tả trường hợp app cũ đọc được một phần v5 rồi ghi mất trường mới. Không hạ cấp tại chỗ.

**6.6.6** · Dòng 213, 233, 2589, 2843, 2982, 3175, 3510 và 3691. Cùng mô hình nhánh, thêm thư mục theo parentID và dấu trang theo folderID. BookmarkIndex chia hai danh sách riêng cho từng cha. Mỗi danh sách xếp theo sortOrder, thiếu hạng thì lấy vị trí cục bộ và dùng chính vị trí ấy để phá hòa. Vì thế không thể sắp toàn cây theo một cột số. sanitizeBookmarkTree có thể sửa mục mồ côi về gốc khi nạp thông thường. Đường nhập backup kiểm cây chặt hơn. CleanGraph dừng ở nguồn hỏng thay vì tự đổi vị trí.

Khi nạp dữ liệu chưa có phiên bản metadata, migrateTabMetadata lưu bản trước chuyển đổi, biến customGroups và groupTag thành danh mục tag cùng liên kết rồi xóa groupTag. Các schema sau còn tách metadata khỏi tab, gắn theo URL chính xác, với ResourceID cho mục lưu trong Kho. Không có cờ đáng tin phân biệt một tag tự tạo và một tag có gốc từ nhóm. CleanGraph chỉ lấy groupTag thực sự còn trên tab. Tên nhóm trống không còn thành viên, tag, ghi chú và mục Kho đứng riêng đều không đi theo. Nếu chỉ còn tag ở cả ba bản thì không thể dựng lại nhóm cũ một cách có căn cứ.

**2.0.0.1** · Dòng 2071, 2230, 2610, 2864, 3003, 3196, 3543, 3727, 4133, 5961 và 6040. Quan hệ tab, quy tắc ưu tiên, chỉ mục dấu trang và cách chuyển nhóm vẫn theo dòng LAB. Schema 6 mở rộng catalog media. Một file từ Astra có thể vẫn thuộc 1, 2, 3 hoặc 5. Có thể đổi URL Resource mà giữ tab cũ. Không dùng ngày lưu Kho, URL Resource, parent của media hay địa chỉ trùng nhau để đặt mẹ hoặc suy ra dấu trang.

**2.3.1** · Dòng 775, 928, 2264, 2653, 2907, 3239, 3586, 3770, 5810, 6105, 6184 và 6637. DataBackup.swift giống hệt ở 2.0.0.1 và 2.3.1. Một file MINICCB1 có snapshot trước, tiếp theo là các thành viên Kho rồi manifest, mã băm và độ dài. Nhập vào thế hệ riêng, kiểm lại trước xác nhận, ghi selector nguyên tử và kiểm seal khi khởi động lại là phần đáng giữ. Không cần thêm bộ nhập lịch sử vào app. Selector, receipt và seal bảo vệ các bước khác nhau. Bỏ chúng để đơn giản hóa công cụ sẽ đánh mất đường phục hồi.

## Những lựa chọn có ảnh hưởng trực tiếp

- **Thứ tự.** Khi nhận nuôi, vị trí trong mảng có thể không thay đổi. Trong danh sách, con mới tạo đứng trước. Nhánh có thời điểm mới nhất giữa mẹ và các con đứng trước. createdAt dùng giây tính từ 01/01/2001 theo Foundation. lastAccessedAt không quyết định thứ tự ấy. Công cụ kết hợp ràng buộc đứng trước của các mảng, bỏ cạnh yếu hơn khi có vòng và báo cặp bị đảo. Chọn thời điểm tạo từ nguồn ưu tiên có đúng liên kết, lấy lần sớm nhất trong nguồn đó nếu có nhiều bản. Bản hiển thị được so riêng theo thời gian. Không thể cam kết một thứ tự duy nhất thỏa cả ba nếu chúng mâu thuẫn.
- **Nhận dạng.** UUID dùng để giải liên kết trong từng bản. Cùng UUID tab có thể đã điều hướng sang hai URL. Giữ cả hai. Chỉ gộp tab với chuỗi URL HTTP(S) giống hệt, giữ nguyên chữ hoa, mã hóa, query, fragment và cách viết Unicode. Một tab độc lập không phủ định liên kết có thật ở nguồn khác. Hai mẹ hoặc vai trò mẹ–con chồng nhau cần chọn. Không tự nối cháu sang bà. Liên kết không giữ được có trong Lưu ý hoặc danh sách phương án đã chọn. Đầu ra cấp UUID mới.
- **Dọn trùng.** URLNormalizer và isHigherPriority (2.3.1 dòng 527, 1937) hữu ích cho điều hướng. Chúng có thể coi http và https như nhau, bỏ www, fragment và tham số theo dõi, chuyển cả đường dẫn và query thành chữ thường. Có ngoại lệ tìm kiếm. removeDuplicateTabs còn xét PiP, nhánh, nhãn, số con, tab sống, tuổi tab và đổi liên kết sang bản thắng. Từ LAB, metadata có thể bảo vệ một URL chính xác. Dữ liệu sạch đã loại metadata nên dọn trùng lại có thể làm mất URL muốn giữ. CleanGraph dùng phép so gần giống để gợi ý, không ghi lại URL theo khóa ấy. Gợi ý dùng trình phân tích URL của trình duyệt nên có thể khác Foundation. Kể cả trang tìm kiếm, hai bản có URL giống hệt sẽ thành một tab như hợp đồng CleanGraph của app.
- **Dấu trang và nhãn.** Giữ cùng URL ở nhiều nơi. Chỉ gộp dấu trang trùng chính xác trong cùng thư mục. Mặc định khớp thư mục khi cùng UUID, tên và cha đã khớp. Nếu cùng ID đổi tên hoặc di chuyển thì giữ cả đường dẫn. Gộp theo đường dẫn là tùy chọn và bỏ qua tên nhập nhằng giữa anh em trong cùng nguồn. Ưu tiên tiêu đề có nội dung trước tiêu đề tạm, cho phép đổi. Khi ngang nhau, mặc định 1.4.0.5 rồi LAB rồi Astra, có thể đưa bất cứ nguồn nào lên đầu. Đây là cách phá hòa để xem thử.
- **Đầu ra.** BrowserStore.makeCleanBackup nhận đối tượng Swift đã được giải quyết xung đột. Màn hình khôi phục chỉ nhận file native. Hàm dựng BrowserTab mới với ngày hiện tại và không nhận wasAdopted. Dùng nguyên hàm ấy có thể đảo vị trí nhánh và đổi Smart Back. Công cụ ghi cùng định dạng schema 1 với tagCatalog rỗng, giữ createdAt và dấu nhận nuôi có bằng chứng. Chọn tab đầu và AdBlock mức Vừa như bộ tạo sẵn. Không chép cài đặt nguồn. Không tự sửa tên hay gán tag để ép hiện nhóm.

## Gợi ý cho C

1. Tên nhóm còn tìm được qua TabListSnapshot.search. TabsSheet.swift, chipOptions, lấy chip từ tags. Có thể hiện tên nhóm cũ ở chế độ chỉ đọc trên tab để không mất ngữ cảnh. Chỉ chuyển sang tag khi người dùng thực sự chọn.
2. Nếu sau này tái dùng bộ tạo CleanGraph trong app, cho phép nhận thời điểm tạo và dấu nhận nuôi. Trước mắt giữ một đường xác nhận và kích hoạt dữ liệu. Tránh thêm mô hình đồng bộ ba nguồn hoặc thay cơ chế lưu chỉ vì thao tác chuyển một lần.
3. Nếu cần tách Models.swift, phần xếp nhánh và BookmarkIndex có đầu vào/đầu ra rõ ràng, phù hợp tách và kiểm độc lập. Giữ luồng sở hữu Resource và giao dịch với writer cho đến khi có lý do thực tế để tách. Đợt này không sửa bất cứ tệp ứng dụng nào.
