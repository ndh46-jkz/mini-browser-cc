// MiniCC — TabWebCoordinator+UI.swift (WKUIDelegate split from TabWebCoordinator.swift)
import Foundation
import WebKit
import UIKit

extension TabWebCoordinator: WKUIDelegate {
    private static func baseDomain(for url: URL) -> String {
        guard let host = url.host?.lowercased() else { return "" }
        let stripped = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let parts = stripped.split(separator: ".")
        guard parts.count >= 2 else { return stripped }
        if parts.count >= 3 {
            let lastTwo = "\(parts[parts.count - 2]).\(parts[parts.count - 1])"
            let multiPartTLDs: Set<String> = ["com.vn", "net.vn", "org.vn", "edu.vn", "gov.vn", "co.uk", "com.au"]
            if multiPartTLDs.contains(lastTwo) {
                return parts.suffix(3).joined(separator: ".")
            }
        }
        return parts.suffix(2).joined(separator: ".")
    }

    private static func looksLikePopupRedirect(_ url: URL) -> Bool {
        let lower = url.absoluteString.lowercased()
        let markers = [
            "/sklnk/", "/opaanlp/", "popunder", "popads", "adclick", "clickid=",
            "enter_from=pc_redirect", "s.shopee.vn", "shope.ee", "accesstrade", "admitad"
        ]
        return markers.contains { lower.contains($0) }
    }

    /// Cho phép popup OAuth của Google & Facebook giữ nguyên `configuration` / `window.opener`.
    static func isOAuthPopupURL(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        let allowedHosts: [String] = [
            "accounts.google.com",
            "accounts.google.com.vn",
            "oauth.googleusercontent.com",
            "facebook.com",
            "www.facebook.com",
            "m.facebook.com",
            "web.facebook.com",
            "graph.facebook.com",
            "x.com",
            "api.x.com",
            "accounts.x.com",
            "twitter.com",
            "api.twitter.com"
        ]
        return allowedHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Chặn popup quảng cáo khác tên miền kiểu Cốc Cốc; thả cửa popup OAuth Google/Facebook; giữ nguyên link cùng tên miền.
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil, let url = navigationAction.request.url else {
            return nil
        }

        if Self.isOAuthPopupURL(url) {
            let popup = WKWebView(frame: .zero, configuration: configuration)
            popup.customUserAgent = webView.customUserAgent
            popup.uiDelegate = self
            let epoch = pageEpoch.value
            DispatchQueue.main.async { [weak self, weak webView] in
                guard let self, let webView, self.pageEpoch.value == epoch else { return }
                self.selectedController(for: webView)?.onAuthPopup?(popup)
            }
            return popup
        }

        let mode = controller?.currentMode ?? .light
        if mode != .off {
            let sourceDomain = webView.url.map(Self.baseDomain(for:)) ?? ""
            let targetDomain = Self.baseDomain(for: url)
            let isCrossDomain = !sourceDomain.isEmpty && !targetDomain.isEmpty && sourceDomain != targetDomain
            let isScriptOrRedirect = (navigationAction.navigationType != .linkActivated) || Self.looksLikePopupRedirect(url)

            if (isCrossDomain && isScriptOrRedirect) || (url.host != nil && Self.looksLikePopupRedirect(url)) {
                let blockedURL = url.absoluteString
                if selectedController(for: webView) != nil { onBlockPopup(blockedURL) }
                return nil
            }
        }

        onOpenInGroup(tab, url.absoluteString, true)
        return nil
    }

    func webViewDidClose(_ webView: WKWebView) {
        DispatchQueue.main.async { [weak self, weak webView] in
            if let webView { self?.controller?.onAuthPopupClosed?(webView) }
        }
    }

    private func makeImageSearchSubmenu(imageURLString: String, currentTab: BrowserTab) -> UIMenu {
        let encoded = imageURLString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? imageURLString
        let yandexURL = "https://yandex.com/images/search?rpt=imageview&url=\(encoded)"
        let bingURL = "https://www.bing.com/images/search?view=detailv2&iss=sbi&q=imgurl:\(encoded)"
        let searchYandex = UIAction(title: "Yandex Images", image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
            self?.onOpenInGroup(currentTab, yandexURL, true)
        }
        let searchBing = UIAction(title: "Bing Visual Search", image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
            self?.onOpenInGroup(currentTab, bingURL, true)
        }
        let copyImg = UIAction(title: "Copy link ảnh", image: UIImage(systemName: "doc.on.doc")) { _ in
            UIPasteboard.general.string = URLNormalizer.cleanURLForCopy(imageURLString)
        }
        return UIMenu(
            title: "Tìm ảnh bằng…",
            image: UIImage(systemName: "photo"),
            children: [searchYandex, searchBing, copyImg]
        )
    }

    /// Menu nhấn giữ link/ảnh trong trang web (có submenu 1 lớp "Tìm ảnh bằng…" cho Yandex / Bing).
    func webView(_ webView: WKWebView,
                 contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
                 completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) {
        let currentTab = self.tab
        let linkURL = elementInfo.linkURL

        let epoch = pageEpoch.value
        webView.evaluateJavaScript("Date.now() - (window.__miniccLastImageAt || 0) < 2500 ? window.__miniccLastImageURL || '' : ''") { [weak self, weak webView] result, _ in
            guard let self, let webView, self.pageEpoch.value == epoch,
                  self.selectedController(for: webView) != nil else {
                completionHandler(nil)
                return
            }
            let rawImg = (result as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let validImageURL: String? = (rawImg.hasPrefix("http://") || rawImg.hasPrefix("https://")) ? rawImg : nil

            // Ảnh đứng riêng (không bọc trong link) — chỉ thay menu nếu bắt được link ảnh http(s) hợp lệ
            guard let linkURL = linkURL else {
                guard let imgStr = validImageURL else {
                    completionHandler(nil)
                    return
                }
                let config = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self, weak webView] _ in
                    guard let self, let webView, self.pageEpoch.value == epoch, self.selectedController(for: webView) != nil else { return nil }
                    let searchMenu = self.makeImageSearchSubmenu(imageURLString: imgStr, currentTab: currentTab)
                    let openImg = UIAction(title: "Mở ảnh ở tab mới", image: UIImage(systemName: "arrow.up.right.square")) { [weak self] _ in
                        self?.onOpenInGroup(currentTab, imgStr, true)
                    }
                    return UIMenu(title: URL(string: imgStr)?.host ?? "Ảnh", children: [searchMenu, openImg])
                }
                completionHandler(config)
                return
            }

            let urlStr = linkURL.absoluteString
            let config = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self, weak webView] _ in
                guard let webView, self?.pageEpoch.value == epoch, self?.selectedController(for: webView) != nil else { return nil }
                var items: [UIMenuElement] = [
                    UIAction(title: "Mở trong nhóm (chuyển tới)", image: UIImage(systemName: "arrow.right.square")) { _ in
                        self?.onOpenInGroup(currentTab, urlStr, true)
                    },
                    UIAction(title: "Mở trong nhóm (nền)", image: UIImage(systemName: "rectangle.stack.badge.plus")) { _ in
                        self?.onOpenInGroup(currentTab, urlStr, false)
                    },
                    UIAction(title: "Mở tab ngoài (chuyển tới)", image: UIImage(systemName: "plus.square")) { _ in
                        self?.onOpenOutside(urlStr, true)
                    },
                    UIAction(title: "Mở tab ngoài (nền)", image: UIImage(systemName: "plus.square.on.square")) { _ in
                        self?.onOpenOutside(urlStr, false)
                    },
                    // D3: Cho phép mở bản sao bỏ qua luật chặn trùng khi người dùng chủ động muốn đối chiếu
                    UIAction(title: "Mở bản sao", image: UIImage(systemName: "doc.on.doc.fill")) { _ in
                        self?.onOpenDuplicate(currentTab, urlStr)
                    },
                    UIAction(title: "Copy link sạch", image: UIImage(systemName: "doc.on.doc")) { _ in
                        UIPasteboard.general.string = URLNormalizer.cleanURLForCopy(urlStr)
                    }
                ]
                if let imgStr = validImageURL, let self = self {
                    items.append(self.makeImageSearchSubmenu(imageURLString: imgStr, currentTab: currentTab))
                }
                if let store = self?.bridge?.store, store.showBlockDomainMenu {
                    let domain = BrowserStore.normalizeAdDomain(linkURL.absoluteString)
                    if !domain.isEmpty {
                        items.append(
                            UIAction(title: "Chặn tên miền này", image: UIImage(systemName: "hand.raised.slash"), attributes: .destructive) { [weak self] _ in
                                guard let self = self, let store = self.bridge?.store else { return }
                                if let added = store.addBlockedAdDomain(domain) {
                                    self.controller?.poolRef?.onBlockDomainNotice?("Đã chặn \(added)")
                                } else {
                                    self.controller?.poolRef?.onBlockDomainNotice?("Tên miền đã có trong danh sách chặn")
                                }
                            }
                        )
                    }
                }
                return UIMenu(title: linkURL.host ?? urlStr, children: items)
            }
            completionHandler(config)
        }
    }
}