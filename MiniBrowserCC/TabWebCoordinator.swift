// MiniCC — TabWebCoordinator.swift (split from WebViewContainer.swift)
import CryptoKit
import Foundation
import WebKit

final class TabWebCoordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    var tab: BrowserTab
    var initialChildNavigation: WKNavigation?
    // Prefer WebKit's native back/forward cache (including form state).
    // Keep only an offset for the immediately preceding document. Never
    // collect form values or replay state by URL across navigation entries.
    private var backItem: WKBackForwardListItem?
    private var backOffset: CGFloat = 0
    private var returning = false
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
    private weak var provisionalNavigation: WKNavigation?
    private var currentNavigation: WKNavigation?

    func hasProvisionalOverCurrentItem(_ view: WKWebView) -> Bool {
        observes(view) && provisionalNavigation != nil && provisionalNavigation === currentNavigation &&
            view.backForwardList.currentItem != nil
    }

    func cancelProvisional(_ view: WKWebView) {
        guard hasProvisionalOverCurrentItem(view), view.isLoading else { return }
        initialChildHistory.revoke()
        initialChildNavigation = nil
        promotion = nil
        pageEpoch.invalidate()
        selectedController(for: view)?.cancelStallTimer()
        // Keep the navigation identity until the matching delegate callback.
        // Only provisional failure may restore the previous bridge.
        view.stopLoading()
    }

    private(set) var pageEpoch = CallbackEpoch()
    private weak var committedNavigation: WKNavigation?
    private var finishedPageEpoch: UUID?
    private var mediaResponse: (epoch: UUID, location: SHA256.Digest, type: String)?
    private var committedPageEpoch: UUID?
    private var mediaHandoffEpoch: UUID?
    private var toolSourceWatch: (id: UUID, location: ToolSourceLocation)?

    private func responseLocation(_ url: URL) -> SHA256.Digest {
        // Scope MIME evidence to the response path and query. A fragment is not sent over HTTP.
        SHA256.hash(data: Data(url.absoluteString.prefix { $0 != "#" }.utf8))
    }

    func directMediaType(in view: WKWebView) -> String? {
        guard observes(view), provisionalNavigation == nil,
              let mediaResponse, mediaResponse.epoch == pageEpoch.value,
              let url = view.url, responseLocation(url) == mediaResponse.location else { return nil }
        if committedPageEpoch != pageEpoch.value {
            guard mediaHandoffEpoch == pageEpoch.value, currentNavigation == nil else { return nil }
            // A first native media load can have no history item yet. A
            // conflicting item means WK is still showing a different document.
            if let item = view.backForwardList.currentItem,
               ExactResourceURL(item.url.absoluteString) != ExactResourceURL(url.absoluteString) { return nil }
        }
        return mediaResponse.type
    }

    private var toolWatchers = Set<UUID>()
    private var toolObservation: NSKeyValueObservation?
    private weak var watchedToolView: WKWebView?

    func watchToolSource(in view: WKWebView) -> (() -> Void)? {
        guard observes(view) else { return nil }
        // A sheet, nested tool and detached job may overlap on one live document.
        if watchedToolView !== view || toolSourceWatch == nil {
            toolObservation?.invalidate()
            toolWatchers.removeAll()
            watchedToolView = view
            let id = UUID()
            toolSourceWatch = (id, ToolSourceLocation(view.url))
            toolObservation = view.observe(\.url, options: [.new]) { [weak self] view, change in
                guard let self, self.observes(view), self.toolSourceWatch?.id == id else { return }
                self.toolSourceWatch?.location.observe(change.newValue ?? nil)
            }
        }
        let lease = UUID()
        toolWatchers.insert(lease)
        return { [weak self] in
            guard let self, self.toolWatchers.remove(lease) != nil, self.toolWatchers.isEmpty else { return }
            self.toolObservation?.invalidate()
            self.toolObservation = nil
            self.toolSourceWatch = nil
            self.watchedToolView = nil
        }
    }

    func toolDocument(in view: WKWebView) -> (epoch: UUID, location: UUID, ready: Bool, mediaType: String?)? {
        guard observes(view), watchedToolView === view, let toolSourceWatch else { return nil }
        let finished = finishedPageEpoch == pageEpoch.value && currentNavigation == nil &&
            !view.isLoading && view.backForwardList.currentItem != nil
        let mediaType = directMediaType(in: view)
        let direct = mediaType != nil
        // Some generated media documents omit a usable main-frame MIME response.
        // Require a committed epoch and exact matching live/history URL before JS inspection.
        let committedMediaURL: Bool
        if committedPageEpoch == pageEpoch.value, let url = view.url,
           let item = view.backForwardList.currentItem,
           ExactResourceURL(item.url.absoluteString) == ExactResourceURL(url.absoluteString) {
            committedMediaURL = ["mp4", "m3u8"].contains(url.pathExtension.lowercased())
        } else {
            committedMediaURL = false
        }
        return (pageEpoch.value, toolSourceWatch.location.revision,
                provisionalNavigation == nil && (finished || direct || committedMediaURL), mediaType)
    }

    private var queuedSnapshot: (epoch: UUID, metadata: Bool)?
    private var observations: [NSKeyValueObservation] = []

    static let imageGestureHandler = "miniccImageGesture"
    static let imageWorld = WKContentWorld.world(name: "MiniCC.ImageGesture")
    private(set) var imageGesture: (frame: WKFrameInfo, token: String, epoch: UUID, selection: UUID, time: TimeInterval)?

    private var linkGesture: (url: URL, epoch: UUID, selection: UUID, time: TimeInterval)?
    private var proposedPromotion: TransientNavigationIntent?
    private var promotion: (intent: TransientNavigationIntent, navigation: WKNavigation, redirected: Bool)?
    private var explicitTarget: URL?
    private var restoredTarget: URL?

    private func takeTrustedLink(to url: URL, in view: WKWebView) -> Bool {
        defer { linkGesture = nil }
        guard let gesture = linkGesture, let controller = selectedController(for: view) else { return false }
        return gesture.url == url && gesture.epoch == pageEpoch.value &&
            gesture.selection == controller.selectionEpoch && ProcessInfo.processInfo.systemUptime - gesture.time < 1
    }

    func followTransientPopup(_ action: WKNavigationAction, in view: WKWebView) {
        guard let url = action.request.url, action.navigationType == .linkActivated,
              action.sourceFrame.isMainFrame, action.request.httpMethod == "GET",
              let store = bridge?.store, store.transientSession?.tab.id == tab.id,
              takeTrustedLink(to: url, in: view) else { return }
        if URLNormalizer.normalize(url.absoluteString) == store.transientSession?.initialKey ||
            !store.interceptCheckedOpen(url.absoluteString) {
            load(action.request, in: view, explicitTransientNavigation: true)
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.imageGestureHandler, let view = message.webView,
              view.configuration.userContentController === controller,
              let controller = selectedController(for: view) else { return }
        if message.frameInfo.isMainFrame,
           let href = (message.body as? [String: String])?["trustedLink"],
           let url = URL(string: href) {
            linkGesture = (url, pageEpoch.value, controller.selectionEpoch, ProcessInfo.processInfo.systemUptime)
            return
        }
        guard let token = message.body as? String, !token.isEmpty else { return }
        imageGesture = (message.frameInfo, token, pageEpoch.value, controller.selectionEpoch, ProcessInfo.processInfo.systemUptime)
    }

    deinit {
        invalidateObservers()
    }

    func invalidateObservers() {
        observedView = nil
        mediaResponse = nil
        committedPageEpoch = nil
        mediaHandoffEpoch = nil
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

    @discardableResult
    func load(_ request: URLRequest, in view: WKWebView, explicitTransientNavigation: Bool = false,
              restoring: Bool = false) -> WKNavigation? {
        guard observes(view) else { return nil }
        pageEpoch.invalidate()
        mediaResponse = nil
        committedPageEpoch = nil
        mediaHandoffEpoch = nil
        imageGesture = nil
        suppressMetadata = true
        provisionalNavigation = nil
        currentNavigation = nil
        promotion = nil
        proposedPromotion = nil
        explicitTarget = explicitTransientNavigation ? request.url : nil
        restoredTarget = restoring ? request.url : nil
        // Fresh normal initial loads call wv.load directly in WebViewPool, so coordinator.load
        // always represents a continuation or restore and must revoke auto-close before requesting.
        initialChildNavigation = nil
        initialChildHistory.revoke()
        requestedNavigation = view.load(request)
        currentNavigation = requestedNavigation
        if requestedNavigation == nil {
            suppressMetadata = false
            restoredTarget = nil
        }
        return requestedNavigation
    }

    func selectedController(for view: WKWebView) -> WebController? {
        guard observedView === view, let controller, controller.presents(view, tabID: tab.id) else { return nil }
        return controller
    }

    private func syncLiveMetadata(from view: WKWebView) {
        guard !suppressMetadata, provisionalNavigation == nil, let url = view.url?.absoluteString, !url.isEmpty, url != "about:blank" else { return }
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

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard observes(webView), action.targetFrame?.isMainFrame == true,
              let url = action.request.url, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", action.request.httpMethod == "GET",
              let store = bridge?.store else {
            decisionHandler(.allow)
            return
        }
        returning = action.navigationType == .backForward
        if !returning, action.navigationType != .reload, !webView.isLoading,
           let item = webView.backForwardList.currentItem, item.url != url {
            backItem = item
            backOffset = webView.scrollView.contentOffset.y
        }
        proposedPromotion = nil
        let isRestore = restoredTarget == url && action.navigationType == .other
        restoredTarget = nil
        if isRestore {
            decisionHandler(.allow)
            return
        }
        let fromAddressBar = explicitTarget == url
        explicitTarget = nil
        let link = action.navigationType == .linkActivated && action.sourceFrame.isMainFrame
        let trusted = takeTrustedLink(to: url, in: webView) && link
        let differentDocument = URLNormalizer.normalize(url.absoluteString) !=
            webView.backForwardList.currentItem.map { URLNormalizer.normalize($0.url.absoluteString) }
        if let session = store.transientSession, session.tab.id == tab.id {
            if let intent = TransientNavigationIntent(session: session, destination: url,
                                                       mainFrame: true, differentDocument: differentDocument,
                                                       explicit: fromAddressBar || trusted) {
                if store.interceptCheckedOpen(url.absoluteString) {
                    decisionHandler(.cancel)
                    return
                }
                proposedPromotion = intent
            }
        } else if differentDocument {
            if store.blockCheckedContent, store.checkedEntry(for: url.absoluteString) != nil {
                if selectedController(for: webView) != nil {
                    _ = store.interceptCheckedOpen(url.absoluteString)
                }
                decisionHandler(.cancel)
                return
            }
            if link, selectedController(for: webView) != nil { store.showSeenToastIfNeeded(for: url.absoluteString) }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard observedView === webView else { return }
        needsProcessRestore = false
        processRetry?.cancel()
        processRetry = nil
        if let requestedNavigation, requestedNavigation !== navigation { return }
        currentNavigation = navigation
        provisionalNavigation = navigation
        if let proposedPromotion, let navigation {
            promotion = (proposedPromotion, navigation, false)
        } else {
            promotion = nil
        }
        proposedPromotion = nil
        explicitTarget = nil
        restoredTarget = nil
        linkGesture = nil
        committedNavigation = nil
        mediaResponse = nil
        committedPageEpoch = nil
        mediaHandoffEpoch = nil
        navigationTiming = Diagnostics.shared.begin(operation: true)
        Diagnostics.shared.point(.navigationStart, in: navigationTiming)
        commitTiming = nil
        imageGesture = nil
        pageEpoch.invalidate()
        if initialChildNavigation !== navigation {
            initialChildNavigation = nil
            initialChildHistory.revoke()
        }
        extensionNavigation = navigation
        bridge?.beginNavigation()
        selectedController(for: webView)?.resetNavigationTelemetry()
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        guard let navigation, currentNavigation === navigation else { return }
        if promotion?.navigation === navigation { promotion?.redirected = true }
        guard let ctrl = selectedController(for: webView),
              let target = webView.url?.host, ctrl.redirectChain.last != target else { return }
        ctrl.redirectChain.append(target)
        if ctrl.redirectChain.count > 6 { ctrl.redirectChain.removeFirst() }
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if observedView === webView, currentNavigation != nil, navigationResponse.isForMainFrame,
           let http = navigationResponse.response as? HTTPURLResponse {
            mediaResponse = nil
            if MediaNavigationOutcome.responseIsMedia(http), let url = http.url, let mime = http.mimeType {
                mediaResponse = (pageEpoch.value, responseLocation(url), mime.lowercased())
            }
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

    private func retainMediaHandoff(_ error: Error) -> Bool {
        let error = error as NSError
        guard MediaNavigationOutcome.isMediaHandoff(error), let mediaResponse,
              mediaResponse.epoch == pageEpoch.value else { return false }
        if let failingURL = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL,
           responseLocation(failingURL) != mediaResponse.location { return false }
        mediaHandoffEpoch = pageEpoch.value
        Diagnostics.shared.count(.ccclbNativeMediaHandoff)
        return true
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard observedView === webView, let navigation, currentNavigation === navigation else { return }
        let failure = error as NSError
        let category = [NSURLErrorDomain, "WebKitErrorDomain", "WKErrorDomain", NSCocoaErrorDomain].firstIndex(of: failure.domain)
        Diagnostics.shared.quantity(.navigationErrorDomain, UInt64(category.map { $0 + 1 } ?? 0), in: navigationTiming)
        Diagnostics.shared.quantity(.navigationNegativeCode, failure.code < 0 ? 1 : 0, in: navigationTiming)
        Diagnostics.shared.quantity(.navigationProvisionalCode, UInt64(failure.code.magnitude), in: navigationTiming)
        let handoff = retainMediaHandoff(error)
        if !handoff {
            mediaResponse = nil
            committedPageEpoch = nil
        }
        provisionalNavigation = nil
        currentNavigation = nil
        promotion = nil
        if initialChildNavigation === navigation {
            initialChildNavigation = nil
            initialChildHistory.revoke()
        }
        if requestedNavigation === navigation { requestedNavigation = nil; suppressMetadata = false }
        Diagnostics.shared.end(.navigationFailure, navigationTiming)
        if extensionNavigation === navigation {
            extensionNavigation = nil
            // A failed provisional load leaves the previous document displayed.
            bridge?.resumePreviousPage()
            selectedController(for: webView)?.cancelStallTimer()
        }
        if handoff { scheduleSnapshot(webView, metadata: true) }
        else { handleNavigationError(error, in: webView) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard observedView === webView, let navigation, currentNavigation === navigation else { return }
        let failure = error as NSError
        let category = [NSURLErrorDomain, "WebKitErrorDomain", "WKErrorDomain", NSCocoaErrorDomain].firstIndex(of: failure.domain)
        Diagnostics.shared.quantity(.navigationErrorDomain, UInt64(category.map { $0 + 1 } ?? 0), in: navigationTiming)
        Diagnostics.shared.quantity(.navigationNegativeCode, failure.code < 0 ? 1 : 0, in: navigationTiming)
        Diagnostics.shared.quantity(.navigationCommittedCode, UInt64(failure.code.magnitude), in: navigationTiming)
        let handoff = retainMediaHandoff(error)
        if !handoff {
            mediaResponse = nil
            committedPageEpoch = nil
        }
        provisionalNavigation = nil
        currentNavigation = nil
        promotion = nil
        if initialChildNavigation === navigation {
            initialChildNavigation = nil
            initialChildHistory.revoke()
        }
        if requestedNavigation === navigation { requestedNavigation = nil; suppressMetadata = false }
        Diagnostics.shared.end(.navigationFailure, navigationTiming)
        if extensionNavigation === navigation {
            extensionNavigation = nil
            bridge?.invalidateDocument()
        }
        if handoff { scheduleSnapshot(webView, metadata: true) }
        else { handleNavigationError(error, in: webView) }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard observedView === webView, let navigation, currentNavigation === navigation else { return }
        if requestedNavigation === navigation { requestedNavigation = nil; suppressMetadata = false }
        provisionalNavigation = nil
        scheduleSnapshot(webView, metadata: true)
        Diagnostics.shared.end(.navigationCommit, navigationTiming)
        committedNavigation = navigation
        // URL KVO can arrive after didCommit. Keep the epoch-bound response
        // fingerprint and match the live URL when the tool reads it.
        committedPageEpoch = pageEpoch.value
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
        mediaResponse = nil
        committedPageEpoch = nil
        mediaHandoffEpoch = nil
        imageGesture = nil
        pageEpoch.invalidate()
        provisionalNavigation = nil
        currentNavigation = nil
        requestedNavigation = nil
        suppressMetadata = false
        selectedController(for: webView)?.resetNavigationTelemetry()
        extensionNavigation = nil
        initialChildNavigation = nil
        initialChildHistory.revoke()
        bridge?.invalidateDocument()
        controller?.poolRef?.clearNavigationState(for: tab.id)
        needsProcessRestore = true
        promotion = nil
        proposedPromotion = nil
        explicitTarget = nil
        linkGesture = nil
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
        provisionalNavigation = nil
        currentNavigation = nil
        if requestedNavigation === navigation { requestedNavigation = nil; suppressMetadata = false }
        restoreAttempts = 0
        let accepted = promotion
        promotion = nil
        if let accepted, accepted.navigation === navigation,
           let ctrl = selectedController(for: webView),
           accepted.intent.accepts(finalURL: webView.url, httpStatus: ctrl.lastHTTPStatus, redirected: accepted.redirected) {
            let target = accepted.intent.destination.absoluteString
            if let store = bridge?.store,
               store.promoteTransient(accepted.intent.sessionID, tabID: tab.id, url: target,
                                      title: webView.title ?? target) {
                store.showSeenToastIfNeeded(for: target)
            }
        }
        // Require a matching commit and finish. A provisional failure does not
        // grant tool access to the previous page under the new epoch.
        if committedNavigation === navigation {
            finishedPageEpoch = pageEpoch.value
        }
        committedNavigation = nil
        Diagnostics.shared.end(.navigationFinish, commitTiming)
        if initialChildNavigation === navigation {
            initialChildHistory.recordInitial(webView.backForwardList.currentItem)
            initialChildNavigation = nil
        }
        if returning, let item = backItem, webView.backForwardList.currentItem === item, backOffset > 0 {
            let epoch = pageEpoch.value
            let y = backOffset
            // A reloaded page can finish before WebKit lays out its images.
            // Stop as soon as native restoration or reader interaction wins.
            func restore(_ retry: Bool) {
                DispatchQueue.main.asyncAfter(deadline: .now() + (retry ? 0.35 : 0)) { [weak self, weak webView] in
                    guard let self, self.pageEpoch.value == epoch, let webView,
                          self.selectedController(for: webView) != nil,
                          webView.backForwardList.currentItem === item else { return }
                    let scroll = webView.scrollView
                    guard !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating,
                          scroll.contentOffset.y <= 0 else { return }
                    if scroll.contentSize.height - scroll.bounds.height >= y {
                        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
                    } else if !retry {
                        restore(true)
                    }
                }
            }
            restore(false)
        }
        returning = false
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
                ctrl.scanMedia(directType: directMediaType(in: webView), blockedPatterns: bridge?.store?.blockedMediaPatterns ?? [])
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
