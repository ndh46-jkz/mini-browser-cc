# MiniCC 1.4.0.3 — Tab interaction and rendering

Baseline 1.4.0.2/1040003 is commit b2ed4eaa9de776b3a27262756f4ac0006f87e0a6 on PR #7. The device evidence below is the owner's GPT extract from four logs, with overlapping LIGHT/TRACE windows. The original files were not accessed here. On iPhone 11 / iOS 18.7 / LiveContainer at roughly 1,400 tabs, tapping close/check was noticeably worse than scrolling and exposing swipe actions. The owner observed similar feel in all three diagnostic modes.

## Investigation before the change

| Confidence | Path and evidence | Scaling and action | Risk and device validation |
|---|---|---|---|
| Confirmed inefficiency | TabsSheet observes the entire BrowserStore. SwiftUI sees publications for unrelated settings, toasts and other browser state. Progress already has PageProgressBar and enters through separate WebController state; URL/title metadata enters BrowserStore through WebViewHost → coordinator → updateMetadata. | Scope sheet observation to list data, active selection and pending state. Combine nested list mutations into one synchronous notification. | Medium. Search/filter and modal actions need fresh state. SwiftUI view execution counts still need Darwin/iPhone. |
| Confirmed inefficiency | ContentView sheet builder constructs TabsSheet; its initializer eagerly maps all root clusters into the initial collapsed set even though SwiftUI retains installed state. Body and filter chips re-read the same store cache; row context menus re-read the child count already known to the section. | Prepare expansion once per installed sheet, pass one snapshot through header/rows, and keep IDs stable. Removes O(root count) init work on recreations and redundant lookups. | Low to medium. Verify reopening, promoted roots, scroll and nested List swipes. |
| Confirmed inefficiency, II-15 | BrowserStore invalidates tab snapshot on metadata and close staging. A miss rebuilds/sorts rows and roots, computes all domains and group options, even when metadata changes no tab order or the current filter needs neither option set. | Keep ordering independent of title/URL/tag, reuse it for metadata and staged filtering where safe, form filter options on demand. Preserve search text and cached results only within their original immutable snapshot. | Medium. Compare order and projection with a fresh recompute, including timestamp ties and promotion. |
| Confirmed structure; strong hypothesis for observed latency | Native SwiftUI List (.insetGrouped) has nested ForEach and Section, with UUID identity for root and child. Close and Undo assign a global animation transaction around list graph mutation. A single row is constructed with several labels, swipes and a context menu. | Keep List and native actions, isolate equatable rows and remove explicit animation around close/Undo publication. Group toggle has its own transaction. | Medium. Check anchoring, focus, swipe settling and native transitions on iPhone. |
| Strong hypothesis, causal inference unresolved | Device extract has 264,104 list hits/73 misses and 157 main stalls. Two close cases spent <0.5 ms in tabClose, 5.6–6.8 ms listBuild and ~1.1–1.2 s main queue delay. Opening could also queue long after the action. | Reduce work scheduled by presentation before considering a new renderer. | Logs do not locate the blocked main-thread stack or count visible/offscreen layout. The mutation can finish before reconciliation/layout. |
| Framework limitation / unverified | List lazily displays SwiftUI rows and underlying UIKit manages layout. Nested sections influence identity and diffing. Source cannot establish the actual offscreen initialization/layout count or animation cost for this device. Search/filter misses still read eligible rows. | Preserve List, sections, root/row UUIDs and existing scroll lifetime. No windowing, pagination, renderer rewrite or arbitrary viewport cap. | Verify SwiftUI evaluation and frame proxy on iPhone. |
| Unverified competing causes | Save snapshot ~0.048 ms, queue wait ~0.115 ms, encode ~28 ms and write ~21 ms, with encode/write on a utility queue. WebView callbacks, AdBlock/media and Diagnostics can overlap, but extracts show no direct mechanism proving them upstream of the worst stalls. | Keep persistence and WebKit behavior and measurement intact. Compare overlap windows on device. | Remaining long stalls may need Instruments or matched TRACE windows. |

Only the owner-supplied extract is used to describe existing iPhone stalls. Main queue delay, onAppear and CADisplayLink are separate proxies.

## Kết quả và lựa chọn

- Giữ BrowserStore là nguồn có thẩm quyền. TabListChanges chỉ publish revision đồng bộ sau khi dữ liệu list và selection đã ổn định. Staged close/Undo không publish BrowserStore chỉ vì số pending thay đổi. Mutation ảnh hưởng toolbar/toast hoặc WebView vẫn theo đường cũ. Chỉ scope tín hiệu để sheet không làm việc vì thay đổi không liên quan.
- Layout lưu indices, giữ thứ tự gốc, cả khi timestamp bằng nhau. Metadata thay đổi tạo snapshot mới có giá trị mới nhưng dùng chung layout. Staged close/Undo dựng layout hiệu dụng từ raw recency đã cache và cùng close plan. Shape/membership hoặc timestamp thay đổi sẽ xóa layout phù hợp. Chip group/domain chuẩn bị khi được hỏi. Chỉ sở hữu một layout hiện hành và raw order trong store. Mỗi snapshot giữ giới hạn bốn search cũ như trước.
- TabSheetExpansion khởi tạo một lần trên sheet đã cài. Row equality dựa trên field dựng UI và UUID. Mỗi hành động có rủi ro dữ liệu tra tab còn sống. Bỏ animation bọc toàn transaction của close/check và Undo, giữ swipe và group toggle hiện có. Dùng List/Section cũ để giữ semantics và bổ sung giới hạn công việc qua scope cập nhật; viewport virtualization và thay renderer chưa có bằng chứng phù hợp.
- StateRegression đối chiếu root/child/search/domain với phép dựng lại từ fixture. Ở mỗi cỡ, settings/bookmarks không phát revision; chọn tab mới, stage, Undo và commit promotion phát một revision cho mỗi thao tác; chọn lại cùng tab và đổi title một tab đang ẩn không phát revision cho sheet. Ba thay đổi metadata trên tab hiển thị tái dùng layout và search nhìn thấy dữ liệu mới; layout nhận lại dữ liệu tab ẩn khi Undo. Có ca hàng xa viewport theo ID, promotion nhánh lớn, persistence/reopen, filter và nhập thêm 500 URL. Số revision là số tín hiệu model. Test Darwin còn đếm thông báo Combine; số pass body/layout trên thiết bị cần đo riêng.

## Benchmark model

Hai binary Swift 6.0.3 -O trên Linux dùng cùng harness, shim Apple, cùng fixture gồm một nhánh lớn, nhiều nhóm nhỏ, nhiều domain và timestamp trùng nhau. Mỗi mode chạy năm lượt và bỏ lượt đầu. Case model tạo projection mặc định, đổi title, chọn tab và dựng lại thứ tự active root, đóng chờ + domain/search + Undo, hoặc đóng & Đã check + group filter. Số mẫu mỗi cỡ/mode lần lượt 4, 48, 48, 48 và 24. P95 theo nearest rank; bốn mẫu cold-open chỉ mang tính định hướng. Logs của harness được drain sau phần đo. Không tính persistence flush, animation, SwiftUI diff/layout, render, WKWebView hoặc sampler iOS. Kết quả phản ánh chi phí đồng bộ và instrumentation của model.

| Tab | Workload OFF | 1.4.0.2 P50/P95 ms | 1.4.0.3 P50/P95 ms |
|---:|---|---:|---:|
| 800 | Mở projection mặc định | 4.652/4.855 | 0.452/0.633 |
| 800 | Đổi metadata + projection | 4.773/5.225 | 0.135/0.341 |
| 800 | Đóng chờ, filter/search, Undo | 10.806/11.836 | 5.005/6.371 |
| 800 | Đóng & Đã check + filter | 6.849/8.041 | 3.366/4.159 |
| 800 | Chọn tab + active root | 0.068/0.117 | 0.061/0.112 |
| 1400 | Mở projection mặc định | 8.025/11.358 | 0.926/1.412 |
| 1400 | Đổi metadata + projection | 8.702/9.861 | 0.248/0.638 |
| 1400 | Đóng chờ, filter/search, Undo | 20.264/23.566 | 9.306/15.115 |
| 1400 | Đóng & Đã check + filter | 13.034/15.623 | 6.035/7.202 |
| 1400 | Chọn tab + active root | 0.094/0.179 | 0.095/0.187 |
| 2000 | Mở projection mặc định | 12.187/12.648 | 1.163/1.343 |
| 2000 | Đổi metadata + projection | 12.566/16.695 | 0.386/0.637 |
| 2000 | Đóng chờ, filter/search, Undo | 28.960/38.155 | 13.691/23.158 |
| 2000 | Đóng & Đã check + filter | 17.112/21.161 | 9.057/12.660 |
| 2000 | Chọn tab + active root | 0.115/0.193 | 0.219/0.371 |
| 5000 | Mở projection mặc định | 28.504/35.703 | 3.134/4.642 |
| 5000 | Đổi metadata + projection | 32.140/49.855 | 0.865/1.231 |
| 5000 | Đóng chờ, filter/search, Undo | 79.007/124.911 | 33.819/45.054 |
| 5000 | Đóng & Đã check + filter | 50.818/70.614 | 24.842/37.541 |
| 5000 | Chọn tab + active root | 0.561/0.890 | 0.279/0.380 |

Mức giảm rõ ở projection và metadata. Stage/Undo và check vẫn còn lượt duyệt theo số tab. Ở 1.400 tab, selection OFF gần như ngang nhau. Có dao động, đặc biệt selection ở 2.000 tab, nên không coi đây là bằng chứng cải thiện UI cho thao tác chuyển tab. Mở projection mặc định chỉ tính phần model mà màn hình mặc định yêu cầu; kiểu lazy để domain/group options sang lúc người dùng mở filter. Mọi số được tính bằng ms, dấu chấm biểu thị thập phân.

<details>
<summary>OFF/LIGHT/TRACE, cỡ mẫu và khoảng biến thiên</summary>

| Tab | Mode | Workload | n | 1.4.0.2 P50/P95 (min–max) ms | 1.4.0.3 P50/P95 (min–max) ms |
|---:|---|---|---:|---:|---:|
| 800 | OFF | Mở projection mặc định | 4 | 4.652/4.855 (4.528–4.855) | 0.452/0.633 (0.401–0.633) |
| 800 | OFF | Đổi metadata + projection | 48 | 4.773/5.225 (4.341–5.259) | 0.135/0.341 (0.081–1.028) |
| 800 | OFF | Đóng chờ, filter/search, Undo | 48 | 10.806/11.836 (10.153–12.441) | 5.005/6.371 (4.540–17.878) |
| 800 | OFF | Đóng & Đã check + filter | 24 | 6.849/8.041 (6.251–8.280) | 3.366/4.159 (3.033–4.483) |
| 800 | OFF | Chọn tab + active root | 48 | 0.068/0.117 (0.043–0.194) | 0.061/0.112 (0.046–0.548) |
| 800 | LIGHT | Mở projection mặc định | 4 | 4.938/5.791 (4.804–5.791) | 0.463/0.541 (0.446–0.541) |
| 800 | LIGHT | Đổi metadata + projection | 48 | 4.995/6.464 (4.372–10.542) | 0.145/0.235 (0.103–0.510) |
| 800 | LIGHT | Đóng chờ, filter/search, Undo | 48 | 11.436/14.632 (10.316–18.780) | 5.131/6.858 (4.465–7.176) |
| 800 | LIGHT | Đóng & Đã check + filter | 24 | 7.244/11.025 (6.231–11.065) | 3.375/5.291 (3.022–6.924) |
| 800 | LIGHT | Chọn tab + active root | 48 | 0.066/0.127 (0.045–0.580) | 0.051/0.096 (0.041–0.227) |
| 800 | TRACE | Mở projection mặc định | 4 | 4.670/5.064 (4.318–5.064) | 0.464/0.515 (0.456–0.515) |
| 800 | TRACE | Đổi metadata + projection | 48 | 4.787/5.738 (4.313–6.061) | 0.123/0.218 (0.097–0.236) |
| 800 | TRACE | Đóng chờ, filter/search, Undo | 48 | 11.093/13.066 (10.159–15.281) | 4.938/7.215 (4.519–19.806) |
| 800 | TRACE | Đóng & Đã check + filter | 24 | 6.851/9.825 (6.049–12.485) | 3.547/6.773 (3.096–6.778) |
| 800 | TRACE | Chọn tab + active root | 48 | 0.060/0.106 (0.046–0.133) | 0.052/0.095 (0.040–0.162) |
| 1400 | OFF | Mở projection mặc định | 4 | 8.025/11.358 (7.844–11.358) | 0.926/1.412 (0.886–1.412) |
| 1400 | OFF | Đổi metadata + projection | 48 | 8.702/9.861 (7.798–15.734) | 0.248/0.638 (0.160–1.028) |
| 1400 | OFF | Đóng chờ, filter/search, Undo | 48 | 20.264/23.566 (18.472–24.917) | 9.306/15.115 (8.008–30.185) |
| 1400 | OFF | Đóng & Đã check + filter | 24 | 13.034/15.623 (11.669–15.657) | 6.035/7.202 (5.200–8.227) |
| 1400 | OFF | Chọn tab + active root | 48 | 0.094/0.179 (0.076–0.250) | 0.095/0.187 (0.074–0.262) |
| 1400 | LIGHT | Mở projection mặc định | 4 | 7.981/8.912 (7.937–8.912) | 0.963/1.410 (0.922–1.410) |
| 1400 | LIGHT | Đổi metadata + projection | 48 | 8.734/14.921 (7.687–17.890) | 0.230/0.414 (0.162–0.767) |
| 1400 | LIGHT | Đóng chờ, filter/search, Undo | 48 | 19.981/28.732 (17.810–38.202) | 9.171/13.101 (8.150–16.940) |
| 1400 | LIGHT | Đóng & Đã check + filter | 24 | 12.062/16.515 (10.553–28.168) | 5.722/6.804 (5.176–7.030) |
| 1400 | LIGHT | Chọn tab + active root | 48 | 0.126/0.234 (0.097–0.267) | 0.082/0.297 (0.072–1.468) |
| 1400 | TRACE | Mở projection mặc định | 4 | 8.744/16.278 (8.695–16.278) | 0.809/1.513 (0.763–1.513) |
| 1400 | TRACE | Đổi metadata + projection | 48 | 8.521/9.650 (7.554–11.055) | 0.222/0.353 (0.162–0.684) |
| 1400 | TRACE | Đóng chờ, filter/search, Undo | 48 | 19.486/21.075 (17.827–27.313) | 9.006/10.387 (8.216–11.332) |
| 1400 | TRACE | Đóng & Đã check + filter | 24 | 11.418/12.956 (10.299–17.414) | 6.124/7.524 (5.338–8.035) |
| 1400 | TRACE | Chọn tab + active root | 48 | 0.116/0.196 (0.090–0.564) | 0.083/0.182 (0.076–0.461) |
| 2000 | OFF | Mở projection mặc định | 4 | 12.187/12.648 (11.747–12.648) | 1.163/1.343 (1.132–1.343) |
| 2000 | OFF | Đổi metadata + projection | 48 | 12.566/16.695 (11.409–21.032) | 0.386/0.637 (0.231–1.583) |
| 2000 | OFF | Đóng chờ, filter/search, Undo | 48 | 28.960/38.155 (26.667–46.904) | 13.691/23.158 (12.080–52.312) |
| 2000 | OFF | Đóng & Đã check + filter | 24 | 17.112/21.161 (16.297–22.630) | 9.057/12.660 (8.035–13.084) |
| 2000 | OFF | Chọn tab + active root | 48 | 0.115/0.193 (0.098–0.318) | 0.219/0.371 (0.108–1.112) |
| 2000 | LIGHT | Mở projection mặc định | 4 | 12.252/12.557 (11.609–12.557) | 1.336/2.995 (1.259–2.995) |
| 2000 | LIGHT | Đổi metadata + projection | 48 | 12.009/14.813 (11.135–16.628) | 0.358/0.522 (0.308–0.773) |
| 2000 | LIGHT | Đóng chờ, filter/search, Undo | 48 | 28.079/32.793 (25.807–35.305) | 12.661/15.840 (11.648–18.795) |
| 2000 | LIGHT | Đóng & Đã check + filter | 24 | 18.268/22.359 (15.505–23.524) | 8.625/10.384 (8.043–12.354) |
| 2000 | LIGHT | Chọn tab + active root | 48 | 0.125/0.207 (0.100–0.281) | 0.200/0.330 (0.143–0.344) |
| 2000 | TRACE | Mở projection mặc định | 4 | 12.364/12.564 (12.281–12.564) | 1.136/1.913 (1.098–1.913) |
| 2000 | TRACE | Đổi metadata + projection | 48 | 11.810/13.856 (11.021–16.049) | 0.362/0.465 (0.212–0.665) |
| 2000 | TRACE | Đóng chờ, filter/search, Undo | 48 | 27.324/31.992 (25.390–35.897) | 12.532/15.574 (11.753–16.048) |
| 2000 | TRACE | Đóng & Đã check + filter | 24 | 17.433/25.027 (16.269–27.859) | 8.133/9.323 (7.359–9.381) |
| 2000 | TRACE | Chọn tab + active root | 48 | 0.113/0.189 (0.103–0.227) | 0.179/0.298 (0.118–0.498) |
| 5000 | OFF | Mở projection mặc định | 4 | 28.504/35.703 (28.346–35.703) | 3.134/4.642 (3.105–4.642) |
| 5000 | OFF | Đổi metadata + projection | 48 | 32.140/49.855 (27.823–50.205) | 0.865/1.231 (0.593–3.423) |
| 5000 | OFF | Đóng chờ, filter/search, Undo | 48 | 79.007/124.911 (65.246–144.676) | 33.819/45.054 (30.005–56.551) |
| 5000 | OFF | Đóng & Đã check + filter | 24 | 50.818/70.614 (44.020–78.105) | 24.842/37.541 (20.774–40.267) |
| 5000 | OFF | Chọn tab + active root | 48 | 0.561/0.890 (0.413–0.929) | 0.279/0.380 (0.239–0.421) |
| 5000 | LIGHT | Mở projection mặc định | 4 | 28.073/40.085 (27.973–40.085) | 3.891/6.509 (3.069–6.509) |
| 5000 | LIGHT | Đổi metadata + projection | 48 | 30.325/37.207 (27.734–49.115) | 0.910/1.222 (0.604–1.330) |
| 5000 | LIGHT | Đóng chờ, filter/search, Undo | 48 | 69.106/83.014 (64.839–86.441) | 33.721/46.496 (30.605–48.019) |
| 5000 | LIGHT | Đóng & Đã check + filter | 24 | 44.585/49.895 (39.978–53.348) | 24.154/28.978 (21.126–29.939) |
| 5000 | LIGHT | Chọn tab + active root | 48 | 0.466/0.648 (0.279–0.816) | 0.288/0.420 (0.237–0.736) |
| 5000 | TRACE | Mở projection mặc định | 4 | 30.197/31.802 (29.752–31.802) | 3.158/3.844 (3.065–3.844) |
| 5000 | TRACE | Đổi metadata + projection | 48 | 31.674/40.090 (28.926–43.327) | 0.946/1.350 (0.525–4.905) |
| 5000 | TRACE | Đóng chờ, filter/search, Undo | 48 | 72.903/85.696 (67.750–88.954) | 33.557/49.391 (30.819–50.233) |
| 5000 | TRACE | Đóng & Đã check + filter | 24 | 50.729/68.016 (41.840–86.944) | 22.777/29.750 (20.604–30.336) |
| 5000 | TRACE | Chọn tab + active root | 48 | 0.525/0.696 (0.324–0.856) | 0.284/0.443 (0.241–2.270) |

</details>

Các lần gọi lookup chủ động giống nhau giữa hai binary. Mở projection mặc định vẫn lặp lại theo cùng workload, mỗi lần đổi metadata vẫn nhận snapshot mới. Khác biệt là phần layout không bị tái dựng khi chỉ đổi metadata và các chip chưa yêu cầu chưa được duyệt. Scope UI dự kiến cắt lần lookup từ header/row và init của sheet; không khả dụng phép đếm thực tế SwiftUI hoặc allocation trên Linux. LIGHT/TRACE có biến thiên, không suy ra một mức overhead cố định.

## Ca nghiệm thu iPhone

- Giữ bản sao log 1.4.0.2 trong thư mục con, cùng container dữ liệu khoảng 1.400 tab, cấu hình AdBlock, LPM và điều kiện tải tương đương. Chạy cùng thứ tự ở OFF rồi TRACE trên cả hai bản. Thử lần mở đầu và lần mở lại.
- Mở/đóng list, vuốt rồi bấm X ở hai hướng, đóng & Đã check liên tiếp, đổi tab, Undo, bung/gập và chuyển filter/search. Thử một tab ngoài vùng đang cuộn và một mẹ có nhiều con. Kiểm scroll/jump, swipe, vòng đời sheet, menu, nội dung title và highlight trong khi tab chạy nền đổi metadata. Kiểm PiP, ownership, Smart Back và save/restore sau về nền.
- Đối chiếu mainQueueDelay, phân phối mainStall, frameInterval proxy, tabsBody, listHit/Miss, layout input và persistence/resource windows. listBuild bản mới tách phần materialize row/chip như ghi trong DIAGNOSTICS_COVERAGE. Ưu tiên cảm nhận sau thao tác, không dùng riêng tabClose hoặc listBuild làm xác nhận. Nếu không thấy cải thiện, giữ baseline 1.4.0.2 hoặc cân nhắc từng thay đổi theo kết quả. Chưa chốt Pre-UI Performance Baseline.
