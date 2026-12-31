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

        guard observes(webView) else { return nil }
        if bridge?.store?.transientSession?.tab.id == tab.id {
            followTransientPopup(navigationAction, in: webView)
            return nil
        }
        onOpenInGroup(tab, url.absoluteString, selectedController(for: webView) != nil)
        return nil
    }

    func webViewDidClose(_ webView: WKWebView) {
        DispatchQueue.main.async { [weak self, weak webView] in
            if let webView { self?.controller?.onAuthPopupClosed?(webView) }
        }
    }

    private func makeImageSearchSubmenu(imageURLString: String, currentTab: BrowserTab,
                                        isCurrent: @escaping () -> Bool) -> UIMenu {
        var yandex = URLComponents()
        yandex.scheme = "https"
        yandex.host = "yandex.com"
        yandex.path = "/images/search"
        yandex.queryItems = [URLQueryItem(name: "rpt", value: "imageview"), URLQueryItem(name: "url", value: imageURLString)]
        var bing = URLComponents()
        bing.scheme = "https"
        bing.host = "www.bing.com"
        bing.path = "/images/search"
        bing.queryItems = [URLQueryItem(name: "view", value: "detailv2"), URLQueryItem(name: "iss", value: "sbi"),
                           URLQueryItem(name: "q", value: "imgurl:" + imageURLString)]
        let searchYandex = UIAction(title: "Yandex Images", image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
            guard isCurrent(), let url = yandex.url else { return }
            self?.onOpenInGroup(currentTab, url.absoluteString, true)
        }
        let searchBing = UIAction(title: "Bing Visual Search", image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
            guard isCurrent(), let url = bing.url else { return }
            self?.onOpenInGroup(currentTab, url.absoluteString, true)
        }
        let copyImg = UIAction(title: "Copy link ảnh", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
            guard isCurrent() else { return }
            UIPasteboard.general.string = URLNormalizer.cleanURLForCopy(imageURLString)
            self?.controller?.poolRef?.onCopyLink?()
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

        guard let selection = selectedController(for: webView)?.selectionEpoch else {
            completionHandler(nil)
            return
        }
        let epoch = pageEpoch.value
        let gesture = imageGesture.flatMap {
            $0.epoch == epoch && $0.selection == selection &&
            ProcessInfo.processInfo.systemUptime - $0.time < 3 ? $0 : nil
        }
        let isCurrent = { [weak self, weak webView] in
            guard let self, let webView else { return false }
            return self.pageEpoch.value == epoch && self.selectedController(for: webView)?.selectionEpoch == selection
        }
        var delivered = false
        let deliver: (Result<Any, Error>) -> Void = { [weak self, weak webView] result in
            guard !delivered else { return }
            delivered = true
            guard let self, let webView, isCurrent() else {
                completionHandler(nil)
                return
            }
            var validImageURL: String?
            if case .success(let value) = result, let image = value as? [String: String],
               gesture.map({ $0.token == image["token"] && $0.token == self.imageGesture?.token }) ?? true,
               (image["link"] ?? "") == (linkURL?.absoluteString ?? ""),
               let source = image["src"], let url = URL(string: source), url.host != nil,
               ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                validImageURL = source
            }

            // Ảnh đứng riêng (không bọc trong link) — chỉ thay menu nếu bắt được link ảnh http(s) hợp lệ
            guard let linkURL = linkURL else {
                guard let imgStr = validImageURL else {
                    completionHandler(nil)
                    return
                }
                let config = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self, weak webView] suggested in
                    guard let self, let webView, self.pageEpoch.value == epoch, self.selectedController(for: webView) != nil else { return nil }
                    let searchMenu = self.makeImageSearchSubmenu(imageURLString: imgStr, currentTab: currentTab, isCurrent: isCurrent)
                    let openImg = UIAction(title: "Mở ảnh ở tab mới", image: UIImage(systemName: "arrow.up.right.square")) { [weak self] _ in
                        guard isCurrent() else { return }
                        self?.onOpenInGroup(currentTab, imgStr, true)
                    }
                    return UIMenu(title: URL(string: imgStr)?.host ?? "Ảnh", children: suggested + [searchMenu, openImg])
                }
                completionHandler(config)
                return
            }

            let urlStr = linkURL.absoluteString
            let config = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self, weak webView] _ in
                guard let webView, self?.pageEpoch.value == epoch, self?.selectedController(for: webView) != nil else { return nil }
                if self?.bridge?.store?.transientSession?.tab.id == currentTab.id {
                    let open = UIAction(title: "Mở liên kết", image: UIImage(systemName: "arrow.right.square")) { _ in
                        guard isCurrent() else { return }
                        self?.onOpenInGroup(currentTab, urlStr, true)
                    }
                    let copy = UIAction(title: "Copy link sạch", image: UIImage(systemName: "doc.on.doc")) { _ in
                        guard isCurrent() else { return }
                        UIPasteboard.general.string = URLNormalizer.cleanURLForCopy(urlStr)
                        self?.controller?.poolRef?.onCopyLink?()
                    }
                    let normal = UIAction(title: "Mở ở tab thường", image: UIImage(systemName: "plus.square")) { _ in
                        guard isCurrent(), let store = self?.bridge?.store, !store.interceptCheckedOpen(urlStr) else { return }
                        store.leaveTransient()
                        store.openNewTab(urlString: urlStr, title: "Đang tải…")
                    }
                    return UIMenu(title: linkURL.host ?? urlStr, children: [open, normal, copy])
                }
                var items: [UIMenuElement] = [
                    UIAction(title: "QuickPiP · giữ trang đang đọc", image: UIImage(systemName: "pip.enter")) { _ in
                        guard isCurrent(), let controller = self?.controller, let store = self?.bridge?.store else { return }
                        controller.poolRef?.startQuick(urlStr, store: store, controller: controller)
                    },
                    UIAction(title: "Mở trong nhóm (chuyển tới)", image: UIImage(systemName: "arrow.right.square")) { _ in
                        guard isCurrent() else { return }
                        self?.onOpenInGroup(currentTab, urlStr, true)
                    },
                    UIAction(title: "Mở trong nhóm (nền)", image: UIImage(systemName: "rectangle.stack.badge.plus")) { _ in
                        guard isCurrent() else { return }
                        self?.onOpenInGroup(currentTab, urlStr, false)
                    },
                    UIAction(title: "Mở tab ngoài (chuyển tới)", image: UIImage(systemName: "plus.square")) { _ in
                        guard isCurrent() else { return }
                        self?.onOpenOutside(urlStr, true)
                    },
                    UIAction(title: "Mở tab ngoài (nền)", image: UIImage(systemName: "plus.square.on.square")) { _ in
                        guard isCurrent() else { return }
                        self?.onOpenOutside(urlStr, false)
                    },
                    // D3: Cho phép mở bản sao bỏ qua luật chặn trùng khi người dùng chủ động muốn đối chiếu
                    UIAction(title: "Mở bản sao", image: UIImage(systemName: "doc.on.doc.fill")) { _ in
                        guard isCurrent() else { return }
                        self?.onOpenDuplicate(currentTab, urlStr)
                    },
                    UIAction(title: "Copy link sạch", image: UIImage(systemName: "doc.on.doc")) { _ in
                        guard isCurrent() else { return }
                        UIPasteboard.general.string = URLNormalizer.cleanURLForCopy(urlStr)
                        self?.controller?.poolRef?.onCopyLink?()
                    }
                ]
                if let imgStr = validImageURL, let self = self {
                    items.append(self.makeImageSearchSubmenu(imageURLString: imgStr, currentTab: currentTab, isCurrent: isCurrent))
                }
                if let store = self?.bridge?.store, store.showBlockDomainMenu {
                    let domain = BrowserStore.normalizeAdDomain(linkURL.absoluteString)
                    if !domain.isEmpty {
                        items.append(
                            UIAction(title: "Chặn tên miền này", image: UIImage(systemName: "hand.raised.slash"), attributes: .destructive) { [weak self] _ in
                                guard isCurrent(), let self, let store = self.bridge?.store else { return }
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
        if linkURL != nil {
            // A known native link must not wait indefinitely for optional JS.
            if gesture == nil { deliver(.success(NSNull())); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.075) { deliver(.success(NSNull())) }
        }
        webView.evaluateJavaScript("window.__miniccImageAtGesture?.() || null",
                                   in: gesture?.frame, in: Self.imageWorld, completionHandler: deliver)
    }
}
