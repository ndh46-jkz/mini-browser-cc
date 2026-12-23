// MiniCC — TabWebCoordinator.swift (split from WebViewContainer.swift)
import Foundation
import WebKit

final class TabWebCoordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    var tab: BrowserTab
    var initialChildNavigation: WKNavigation?
    private var initialChildHistory = InitialChildHistory<WKBackForwardListItem>()

    func isAtInitialChildItem(_ view: WKWebView) -> Bool {
        initialChildHistory.contains(view.backForwardList.currentItem, isLoading: view.isLoading)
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
    private weak var observedView: WKWebView?
    private var needsProcessRestore = false
    private var lastProcessRestore: TimeInterval?
    private var processRetry: DispatchWorkItem?
    private var restoreAttempts = 0
    private weak var requestedNavigation: WKNavigation?
    private var suppressMetadata = false
    private var navigationTiming: Diagnostics.Timing?
    private var commitTiming: Diagnostics.Timing?
    private var currentNavigation: WKNavigation?
    private(set) var pageEpoch = CallbackEpoch()
    private var queuedSnapshot: (epoch: UUID, metadata: Bool)?
    private var observations: [NSKeyValueObservation] = []

    static let imageGestureHandler = "miniccImageGesture"
    static let imageWorld = WKContentWorld.world(name: "MiniCC.ImageGesture")
    private(set) var imageGesture: (frame: WKFrameInfo, token: String, epoch: UUID, selection: UUID, time: TimeInterval)?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.imageGestureHandler, let view = message.webView,
              view.configuration.userContentController === controller,
              let controller = selectedController(for: view),
              let token = message.body as? String, !token.isEmpty else { return }
        imageGesture = (message.frameInfo, token, pageEpoch.value, controller.selectionEpoch, ProcessInfo.processInfo.systemUptime)
    }

    deinit {
        invalidateObservers()
    }

    func invalidateObservers() {
        observedView = nil
        processRetry?.cancel()
        processRetry = nil
        imageGesture = nil
        pageEpoch.invalidate()
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        queuedSnapshot = nil
    }

    /// Coalesce KVO reads and keep URL/title updates for redirects and SPA navigation.
    func attachObservers(to webView: WKWebView) {
        invalidateObservers()
        observedView = webView
        observations = [
            webView.observe(\.url) { [weak self] view, _ in self?.scheduleSnapshot(view, metadata: true) },
            webView.observe(\.title) { [weak self] view, _ in self?.scheduleSnapshot(view, metadata: true) },
            webView.observe(\.canGoBack) { [weak self] view, _ in self?.scheduleSnapshot(view) },
            webView.observe(\.estimatedProgress) { [weak self] view, _ in self?.scheduleSnapshot(view) },
            webView.observe(\.isLoading) { [weak self] view, _ in self?.scheduleSnapshot(view) }
        ]
    }

    private func scheduleSnapshot(_ view: WKWebView, metadata: Bool = false) {
        let epoch = pageEpoch.value
        if queuedSnapshot?.epoch == epoch {
            if metadata { queuedSnapshot?.metadata = true }
            return
        }
        queuedSnapshot = (epoch, metadata)
        let queuedAt = Diagnostics.shared.begin()
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, let queued = self.queuedSnapshot, queued.epoch == epoch else { return }
            self.queuedSnapshot = nil
            Diagnostics.shared.end(.mainCallbackDelay, queuedAt)
            guard let view, self.observedView === view, self.pageEpoch.value == epoch else {
                Diagnostics.shared.count(.staleCallback)
                return
            }
            self.selectedController(for: view)?.refreshPresentation(from: view)
            if queued.metadata { self.syncLiveMetadata(from: view) }
        }
    }

    func observes(_ view: WKWebView) -> Bool { observedView === view }

    func load(_ request: URLRequest, in view: WKWebView) {
        guard observes(view) else { return }
        pageEpoch.invalidate()
        imageGesture = nil
        suppressMetadata = true
        currentNavigation = nil
        requestedNavigation = view.load(request)
        currentNavigation = requestedNavigation
        if requestedNavigation == nil { suppressMetadata = false }
    }

    func selectedController(for view: WKWebView) -> WebController? {
        guard observedView === view, let controller, controller.presents(view, tabID: tab.id) else { return nil }
        return controller
    }

    private func syncLiveMetadata(from view: WKWebView) {
        guard !suppressMetadata, let url = view.url?.absoluteString, !url.isEmpty, url != "about:blank" else { return }
        let title = (view.title?.isEmpty == false) ? (view.title ?? url) : url
        onPageChange(tab.id, url, title)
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
        guard observedView === webView else { return }
        needsProcessRestore = false
        processRetry?.cancel()
        processRetry = nil
        if let requestedNavigation, requestedNavigation !== navigation { return }
        currentNavigation = navigation
        navigationTiming = Diagnostics.shared.begin(operation: true)
        Diagnostics.shared.point(.navigationStart, in: navigationTiming)
        commitTiming = nil
        imageGesture = nil
        pageEpoch.invalidate()
        if initialChildNavigation !== navigation { initialChildNavigation = nil }
        extensionNavigation = navigation
        bridge?.beginNavigation()
        selectedController(for: webView)?.resetNavigationTelemetry()
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        guard let navigation, currentNavigation === navigation,
              let ctrl = selectedController(for: webView),
              let target = webView.url?.host, ctrl.redirectChain.last != target else { return }
        ctrl.redirectChain.append(target)
        if ctrl.redirectChain.count > 6 { ctrl.redirectChain.removeFirst() }
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if currentNavigation != nil, navigationResponse.isForMainFrame,
           let http = navigationResponse.response as? HTTPURLResponse {
            if let ctrl = selectedController(for: webView), ctrl.lastHTTPStatus != http.statusCode {
                ctrl.lastHTTPStatus = http.statusCode
            }
        }
        decisionHandler(.allow)
    }

    private func handleNavigationError(_ error: Error, in view: WKWebView) {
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
        guard let ctrl = selectedController(for: view) else { return }
        ctrl.cancelStallTimer()
        ctrl.lastErrorText = msg
        ctrl.onStatusToast?(msg, isSevere)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard observedView === webView, let navigation, currentNavigation === navigation else { return }
        currentNavigation = nil
        if requestedNavigation === navigation { requestedNavigation = nil; suppressMetadata = false }
        Diagnostics.shared.end(.navigationFailure, navigationTiming)
        if extensionNavigation === navigation {
            extensionNavigation = nil
            // A failed provisional load leaves the previous document displayed.
            bridge?.resumePreviousPage()
        }
        handleNavigationError(error, in: webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard observedView === webView, let navigation, currentNavigation === navigation else { return }
        currentNavigation = nil
        if requestedNavigation === navigation { requestedNavigation = nil; suppressMetadata = false }
        Diagnostics.shared.end(.navigationFailure, navigationTiming)
        if extensionNavigation === navigation {
            extensionNavigation = nil
            bridge?.invalidateDocument()
        }
        handleNavigationError(error, in: webView)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard observedView === webView, let navigation, currentNavigation === navigation else { return }
        if requestedNavigation === navigation { requestedNavigation = nil; suppressMetadata = false }
        Diagnostics.shared.end(.navigationCommit, navigationTiming)
        commitTiming = Diagnostics.shared.begin(in: navigationTiming)
        bridge?.invalidateDocument()
        selectedController(for: webView)?.cancelStallTimer()
        if let pool = controller?.poolRef {
            pool.clearNavigationState(for: tab.id)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard observedView === webView else { return }
        Diagnostics.shared.count(.webContentTermination)
        imageGesture = nil
        pageEpoch.invalidate()
        currentNavigation = nil
        requestedNavigation = nil
        suppressMetadata = false
        selectedController(for: webView)?.resetNavigationTelemetry()
        extensionNavigation = nil
        initialChildNavigation = nil
        initialChildHistory.item = nil
        bridge?.invalidateDocument()
        controller?.poolRef?.clearNavigationState(for: tab.id)
        needsProcessRestore = true
        restoreAfterTermination(webView)
    }

    func restoreAfterTermination(_ webView: WKWebView) {
        guard needsProcessRestore, selectedController(for: webView) != nil, restoreAttempts < 2 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let previous = lastProcessRestore, now - previous < 30 {
            guard processRetry == nil else { return }
            let retry = DispatchWorkItem { [weak self, weak webView] in
                guard let self, let webView else { return }
                self.processRetry = nil
                self.restoreAfterTermination(webView)
            }
            processRetry = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + (30 - (now - previous)) + 0.01, execute: retry)
            return
        }
        processRetry?.cancel()
        processRetry = nil
        needsProcessRestore = false
        restoreAttempts += 1
        lastProcessRestore = now
        Diagnostics.shared.count(.webRestore)
        webView.reload()
    }

    private func captureNavigationTiming(_ view: WKWebView) {
        guard let timing = navigationTiming, Diagnostics.shared.shouldTrace(timing) else { return }
        let epoch = pageEpoch.value
        // The isolated script returns only two numeric intervals. Zero/absent WebKit timestamps
        // are unavailable (for example a response supplied without a network request).
        let script = """
        (() => {
            const t = performance.getEntriesByType('navigation')[0];
            if (!t || !(t.requestStart > 0 && t.responseStart >= t.requestStart)) return [];
            return [t.responseStart - t.requestStart,
                    t.responseEnd >= t.responseStart ? t.responseEnd - t.responseStart : -1];
        })();
        """
        view.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self, weak view] result in
            guard let self, let view, self.observes(view), self.pageEpoch.value == epoch,
                  case .success(let value) = result, let measurements = value as? [Double],
                  measurements.count == 2 else { return }
            let events: [Diagnostics.Event] = [.navigationRequestToResponse, .navigationResponseTransfer]
            for (event, duration) in zip(events, measurements) where duration.isFinite && (0...300_000).contains(duration) {
                Diagnostics.shared.webTiming(event, microseconds: UInt64(duration * 1000), navigation: timing)
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard observedView === webView, let navigation, currentNavigation === navigation else { return }
        currentNavigation = nil
        if requestedNavigation === navigation { requestedNavigation = nil; suppressMetadata = false }
        restoreAttempts = 0
        Diagnostics.shared.end(.navigationFinish, commitTiming)
        if initialChildNavigation === navigation {
            initialChildHistory.item = webView.backForwardList.currentItem
            initialChildNavigation = nil
        }
        if let ctrl = selectedController(for: webView) {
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
            ctrl.refreshPresentation(from: webView)
            if let start = ctrl.lastNavStartAt {
                ctrl.lastLoadDuration = Date().timeIntervalSince(start)
                ctrl.lastNavStartAt = nil
            }
            if bridge?.store?.showMediaFloatingButton == true {
                ctrl.scanMedia(blockedPatterns: bridge?.store?.blockedMediaPatterns ?? [])
            }
        }
        if let store = bridge?.store, (!store.blockedAdDomains.isEmpty || !store.blockedMediaPatterns.isEmpty) {
            let metric = Diagnostics.shared.begin(in: navigationTiming)
            if let metric {
                webView.evaluateJavaScript(store.customCosmeticScript()) { _, _ in
                    Diagnostics.shared.end(.cosmeticInjection, metric)
                }
            } else {
                webView.evaluateJavaScript(store.customCosmeticScript(), completionHandler: nil)
            }
        }
        syncLiveMetadata(from: webView)

        if extensionNavigation === navigation {
            extensionNavigation = nil
            bridge?.pageDidFinish()
        }
        captureNavigationTiming(webView)
    }
}