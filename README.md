# MiniCC (MiniBrowserCC)

> **2.4.0 / 2040000 · candidate QA riêng** · [Bàn giao media F01–F09](Docs/FUNCTIONAL-2040000.md)

> Nhánh ứng viên **2.0.0 Astra** có container riêng. Chưa phát hành. [Bàn giao kỹ thuật và kiểm thử Kho](Docs/ASTRA-2.md) · [Định dạng dữ liệu](Docs/STORAGE_FORMAT.md).

Trình duyệt iOS tối giản viết bằng **SwiftUI + WKWebView**, tối ưu cho iPhone 11 (iOS 18.7) và build tự động thành file `.ipa` unsigned qua GitHub Actions (cài bằng LiveContainer / SideStore).

## Tính năng chính

- **Chặn quảng cáo 4 mức** với cache 2 tầng (RAM + `WKContentRuleListStore`):
  - `Tắt` — không nạp rule
  - `Nhẹ` (`light.txt` + `extra.txt`, ~1.099 rule)
  - `Vừa` (`medium.txt` + `extra.txt`, ~4.662 rule)
  - `Mạnh` (`heavy.txt` + `extra.txt`, ~36.659 rule)
- **Chặn cửa sổ bật lên (popup) kiểu Cốc Cốc:** chặn popup khác tên miền và link chuyển hướng quảng cáo, giữ nguyên link cùng tên miền; hiện thanh thông báo *Đã chặn N cửa sổ bật lên · Mở lại* tự ẩn sau 2 giây.
- **Tối ưu hiệu năng & tab:** LRU pool giữ tối đa 3 `WKWebView` sống trong RAM, chặn tự phát media ở tab nền (`.all`), quản lý tab 3 tầng (`Tên miền → Tab mẹ → Tab con`) kèm thu gọn/mở rộng và Smart Back (`↩`) cho tab con quay về tab mẹ.
- **Trang chủ Native (`minicc://home`):** thanh tìm kiếm mặc định Google (tùy chọn DuckDuckGo), tìm kiếm bằng ảnh nhanh (Yandex Images / Bing Visual), dấu trang truy cập nhanh.
- **Hỗ trợ extension JS qua `miniCCBridge`:** nhập file `.js` trực tiếp trong Cài đặt, lưu API key (OpenRouter / Google AI Studio) cục bộ bằng iOS Keychain.
- **Liên kết thư mục chỉ đọc** bằng Security-Scoped Bookmark.

## Cấu trúc thư mục

- `MiniBrowserCC/` — mã nguồn SwiftUI & `WKWebView`
- `MiniBrowserCC/Resources/` — các bộ lọc `WKContentRuleList` (`light.txt`, `medium.txt`, `heavy.txt`, `extra.txt`)
- `project.yml` — cấu hình XcodeGen
- `.github/workflows/build.yml` — workflow build unsigned `.ipa` trên GitHub Actions

## Build & cài đặt

1. Push thay đổi lên nhánh `main` để GitHub Actions tự build.
2. Vào tab **Actions** → chọn lần chạy mới nhất → tải file artifact `.ipa`.
3. Cài vào LiveContainer / SideStore trên iPhone.

## Lưu ý bảo mật

Không commit API key, mật khẩu, PIN hay dữ liệu cá nhân vào repository.
