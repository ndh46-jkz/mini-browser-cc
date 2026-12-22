// MiniCC — TabWebCoordinator.swift (split from WebViewContainer.swift)
import Foundation
import WebKit

final class TabWebCoordinator: NSObject, WKNavigationDelegate {
    var tab: BrowserTab
    var initialChildNavigation: WKNavigation?
    private var initialChildItem: WKBackForwardListItem?

    func isAtInitialChildItem(_ view: WKWebView) -> Bool {
        guard !view.isLoading, let initialChildItem else { return false }
        return view.backForwardList.currentItem === initialChildItem
    }

    weak var bridge: BridgeManager?
    private weak var extensionNavigation: WKNavigation?
    weak var controller: WebController?
    var onPageChange: (UUID, String, String) -> Void
    var onOpenInGroup: (BrowserTab, String, Bool) -> Void
    var onOpenOutside: (String, Bool) -> Void
    var onOpenDuplicate: (BrowserTab, String) -> Void
    var onShareFile: (URL) -> Void
    var onBlockPopup: (String) -> Void
    private var observations: [NSKeyValueObservation] = []

    deinit {
        invalidateObservers()
    }

    func invalidateObservers() {
        observations.forEach { $0.invalidate() }
        observations.removeAll()
    }

    /// Theo dõi trực tiếp `url`, `title`, `canGoBack`, `canGoForward` bằng KVO để bắt kịp redirect & SPA.
    func attachObservers(to webView: WKWebView) {
        invalidateObservers()
        observations = [
            webView.observe(\.url, options: [.new]) { [weak self, weak webView] _, _ in
                guard let self = self, let wv = webView else { return }
                self.syncLiveMetadata(from: wv)
            },
            webView.observe(\.title, options: [.new]) { [weak self, weak webView] _, _ in
                guard let self = self, let wv = webView else { return }
                self.syncLiveMetadata(from: wv)
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self, weak webView] _, _ in
                guard let self = self, let wv = webView else { return }
                DispatchQueue.main.async {
                    if let ctrl = self.controller, ctrl.activeTabID == self.tab.id, ctrl.canGoBack != wv.canGoBack {
                        ctrl.canGoBack = wv.canGoBack
                    }
                }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self, weak webView] _, _ in
                guard let self = self, let wv = webView else { return }
                DispatchQueue.main.async {
                    if let ctrl = self.controller, ctrl.activeTabID == self.tab.id, ctrl.canGoForward != wv.canGoForward {
                        ctrl.canGoForward = wv.canGoForward
                    }
                }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self, weak webView] _, _ in
                guard let self = self, let wv = webView else { return }
                let p = wv.estimatedProgress
                DispatchQueue.main.async {
                    if let ctrl = self.controller, ctrl.activeTabID == self.tab.id, abs(ctrl.loadProgress - p) > 0.01 || p == 0 || p >= 1 {
                        ctrl.loadProgress = p
                    }
                }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self, weak webView] _, _ in
                guard let self = self, let wv = webView else { return }
                let loading = wv.isLoading
                DispatchQueue.main.async {
                    if let ctrl = self.controller, ctrl.activeTabID == self.tab.id, ctrl.isLoadingPage != loading {
                        ctrl.isLoadingPage = loading
                    }
                }
            }
        ]
    }

    private func syncLiveMetadata(from webView: WKWebView) {
        guard let url = webView.url else { return }
        let urlStr = url.absoluteString
        guard !urlStr.isEmpty, urlStr != "about:blank" else { return }
        let nextTitle = (webView.title?.isEmpty == false) ? (webView.title ?? urlStr) : (tab.title.isEmpty ? urlStr : tab.title)
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.onPageChange(self.tab.id, urlStr, nextTitle)
        }
    }

    init(tab: BrowserTab,
         bridge: BridgeManager,
         controller: WebController,
         onPageChange: @escaping (UUID, String, String) -> Void,
         onOpenInGroup: @escaping (BrowserTab, String, Bool) -> Void,
         onOpenOutside: @escaping (String, Bool) -> Void,
                 onOpenDuplicate: @escaping (BrowserTab, String) -> Void,
         onShareFile: @escaping (URL) -> Void,
         onBlockPopup: @escaping (String) -> Void) {
        self.tab = tab
        self.bridge = bridge
        self.controller = controller
        self.onPageChange = onPageChange
        self.onOpenInGroup = onOpenInGroup
        self.onOpenOutside = onOpenOutside
        self.onOpenDuplicate = onOpenDuplicate
        self.onShareFile = onShareFile
        self.onBlockPopup = onBlockPopup
    }

    func updateCallbacks(tab: BrowserTab,
                         onPageChange: @escaping (UUID, String, String) -> Void,
                         onOpenInGroup: @escaping (BrowserTab, String, Bool) -> Void,
                         onOpenOutside: @escaping (String, Bool) -> Void,
                 onOpenDuplicate: @escaping (BrowserTab, String) -> Void,
                         onShareFile: @escaping (URL) -> Void,
                         onBlockPopup: @escaping (String) -> Void) {
        self.tab = tab
        self.onPageChange = onPageChange
        self.onOpenInGroup = onOpenInGroup
        self.onOpenOutside = onOpenOutside
        self.onOpenDuplicate = onOpenDuplicate
        self.onShareFile = onShareFile
        self.onBlockPopup = onBlockPopup
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if initialChildNavigation !== navigation { initialChildNavigation = nil }
        extensionNavigation = navigation
        bridge?.beginNavigation()
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let ctrl = self.controller, ctrl.activeTabID == self.tab.id else { return }
            ctrl.resetNavigationTelemetry()
        }
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        let target = webView.url?.host ?? webView.url?.absoluteString ?? ""
        guard !target.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let ctrl = self.controller, ctrl.activeTabID == self.tab.id else { return }
            if ctrl.redirectChain.last != target {
                ctrl.redirectChain.append(target)
                if ctrl.redirectChain.count > 6 { ctrl.redirectChain.removeFirst() }
            }
        }
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
            let code = http.statusCode
            DispatchQueue.main.async { [weak self] in
                guard let self = self, let ctrl = self.controller, ctrl.activeTabID == self.tab.id else { return }
                ctrl.lastHTTPStatus = code
            }
        }
        decisionHandler(.allow)
    }

    private func handleNavigationError(_ error: Error) {
        let nsErr = error as NSError
        // Bỏ qua hủy có chủ đích (-999) và WebKit policy-change interruption (102)
        guard nsErr.code != NSURLErrorCancelled,
              !(nsErr.domain == "WebKitErrorDomain" && nsErr.code == 102),
              nsErr.code != 102 else { return }
        let msg: String
        let isSevere: Bool
        switch nsErr.code {
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            msg = "Lỗi DNS — thử bật 1.1.1.1"
            isSevere = true
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
            msg = "Mất kết nối mạng"
            isSevere = true
        case NSURLErrorTimedOut:
            msg = "Quá thời gian chờ"
            isSevere = false
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted,
             NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateHasUnknownRoot:
            msg = "Lỗi chứng chỉ SSL"
            isSevere = true
        default:
            msg = "Không tải được (\(nsErr.code))"
            isSevere = true
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let ctrl = self.controller, ctrl.activeTabID == self.tab.id else { return }
            ctrl.cancelStallTimer()
            ctrl.lastErrorText = msg
            ctrl.onStatusToast?(msg, isSevere)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if extensionNavigation === navigation {
            extensionNavigation = nil
            // A failed provisional load leaves the previous document displayed.
            bridge?.resumePreviousPage()
        }
        handleNavigationError(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if extensionNavigation === navigation {
            extensionNavigation = nil
            bridge?.invalidateDocument()
        }
        handleNavigationError(error)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        bridge?.invalidateDocument()
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let ctrl = self.controller, ctrl.activeTabID == self.tab.id else { return }
            ctrl.cancelStallTimer()
        }
        if let pool = controller?.poolRef {
            pool.clearNavigationState(for: tab.id)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        extensionNavigation = nil
        initialChildNavigation = nil
        initialChildItem = nil
        bridge?.invalidateDocument()
        controller?.poolRef?.clearNavigationState(for: tab.id)
        webView.reload()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let navigation, initialChildNavigation === navigation {
            initialChildItem = webView.backForwardList.currentItem
            initialChildNavigation = nil
        }
        let finalURL = webView.url?.absoluteString ?? tab.urlString
        let title = (webView.title?.isEmpty == false) ? (webView.title ?? finalURL) : finalURL
        if let ctrl = controller, ctrl.activeTabID == tab.id {
            ctrl.cancelStallTimer()
            if let code = ctrl.lastHTTPStatus, code >= 400 {
                let msg: String
                switch code {
                case 403: msg = "HTTP 403 — Bị chặn truy cập"
                case 404: msg = "HTTP 404 — Không tìm thấy trang"
                case 429: msg = "HTTP 429 — Quá nhiều yêu cầu"
                case 502: msg = "HTTP 502 — Lỗi máy chủ"
                case 503: msg = "HTTP 503 — Máy chủ bảo trì"
                default: msg = "HTTP \(code)"
                }
                ctrl.onStatusToast?(msg, code >= 500)
            }
            let nextBack = webView.canGoBack
            let nextForward = webView.canGoForward
            if ctrl.canGoBack != nextBack { ctrl.canGoBack = nextBack }
            if ctrl.canGoForward != nextForward { ctrl.canGoForward = nextForward }
            if let start = ctrl.lastNavStartAt {
                ctrl.lastLoadDuration = Date().timeIntervalSince(start)
                ctrl.lastNavStartAt = nil
            }
            if bridge?.store?.showMediaFloatingButton == true {
                ctrl.scanMedia(blockedPatterns: bridge?.store?.blockedMediaPatterns ?? [])
            }
        }
        if let store = bridge?.store, (!store.blockedAdDomains.isEmpty || !store.blockedMediaPatterns.isEmpty) {
            webView.evaluateJavaScript(store.buildCustomCosmeticScript(), completionHandler: nil)
        }
        onPageChange(tab.id, finalURL, title)

        if let navigation, extensionNavigation === navigation {
            extensionNavigation = nil
            bridge?.pageDidFinish()
        }
    }
}