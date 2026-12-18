# MiniBrowserCC (App phụ tối giản)

Khung app iOS SwiftUI + `WKWebView` tối giản, tích hợp bộ lọc AdBlock sạch từ Cốc Cốc iOS v146.0.208 (`light.txt`, `heavy.txt`, `extra.txt`), quản lý tab gom theo domain, dọn tab trùng, ấn giữ đóng tab để lưu **`"Đã check"` kèm note**, và hỗ trợ mở **`VideoGrid-Basecore`** cục bộ từ ứng dụng Tệp (không cần đẩy `Basecore` lên GitHub Public).

## Cách build `.ipa` miễn phí bằng GitHub Actions
1. Giải nén `mini-browser-cc-starter.zip` ra máy tính (hoặc Readdle Documents).
2. Trên repo GitHub `mini-browser-cc`, upload **toàn bộ nội dung bên trong** (nhớ đảm bảo có thư mục ẩn `.github/workflows/build.yml`).
3. Vào tab **Actions** → chọn workflow **Build Unsigned IPA** → chờ 3–5 phút → tải **MiniBrowserCC-ipa** ở mục **Artifacts**.
4. Giải nén lấy `MiniBrowserCC.ipa`, cài lên iPhone 11 qua **SideStore / LiveContainer**.

## Cách gắn `Basecore` kín đáo (offline)
Mở ứng dụng **Tệp (Files)** → **Trên iPhone của tôi** → **MiniCC** → tạo thư mục `Basecore` rồi chép `index.html`, `Basecore.js`, `ccclb.js` vào đó.
