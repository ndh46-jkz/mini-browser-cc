// MiniCC — WebController.swift (split from WebViewContainer.swift)
import Foundation
import WebKit
import Combine

private final class LatencyMetricsDelegate: NSObject, URLSessionDataDelegate {
    var metrics: URLSessionTaskMetrics?
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        self.metrics = metrics
    }
}

struct HistoryEntry: Identifiable {
    let id = UUID()
    let title: String
    let urlString: String
    let item: WKBackForwardListItem
}

final class WebController: ObservableObject {
    weak var webView: WKWebView?
    weak var poolRef: WebViewPool?
    private(set) var activeTabID: UUID?
    private var selection = CallbackEpoch()
    private var navigation = CallbackEpoch()
    private var stall = CallbackEpoch()
    var isSelected: ((UUID) -> Bool)?

    func presents(_ view: WKWebView, tabID: UUID) -> Bool {
        webView === view && activeTabID == tabID && isSelected?(tabID) == true
    }

    func detach() {
        webView = nil
        activeTabID = nil
        selection.invalidate()
        clearPresentation()
        canGoBack = false
        canGoForward = false
        loadProgress = 0
        isLoadingPage = false
    }

    private func clearPresentation() {
        navigation.invalidate()
        cancelStallTimer()
        detectedMediaURLs = []
        lastHTTPStatus = nil
        lastErrorText = nil
        redirectChain = []
        lastLoadDuration = nil
        lastNavStartAt = nil
        isVideoPlaying = false
        lastVideoWaiting = false
        lastVideoBuffered = nil
        lastVideoHost = ""
    }

    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var detectedMediaURLs: [String] = []
    @Published var currentMode: AdBlockMode = .light
    // v0.2.15: Trạng thái tải & HTTP cho thanh 2pt, chấm màu URL và popover Chẩn đoán nhanh
    @Published var loadProgress: Double = 0
    @Published var isLoadingPage: Bool = false
    @Published var isStalledWaitingResponse: Bool = false
    @Published var lastHTTPStatus: Int? = nil
    @Published var lastErrorText: String? = nil
    @Published var lastLoadDuration: Double? = nil
    @Published var redirectChain: [String] = []
    @Published var lastVideoWaiting: Bool = false
    @Published var lastVideoBuffered: Double? = nil
    @Published var isVideoPlaying: Bool = false
    @Published var lastVideoHost: String = ""
    var lastNavStartAt: Date? = nil
    var onStatusToast: ((String, Bool) -> Void)?
    var onAuthPopup: ((WKWebView?) -> Void)?
    private var lastDiagnoseAt: [String: Date] = [:]
    private var stallWorkItem: DispatchWorkItem? = nil

    func resetNavigationTelemetry() {
        clearPresentation()
        lastNavStartAt = Date()
        startStallTimer()
    }

    func startStallTimer() {
        cancelStallTimer()
        let epoch = stall.value
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.stall.value == epoch, let view = self.webView,
                  let tabID = self.activeTabID, self.presents(view, tabID: tabID),
                  view.isLoading, self.lastHTTPStatus == nil else { return }
            self.isStalledWaitingResponse = true
        }
        stallWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
    }

    func cancelStallTimer() {
        stall.invalidate()
        stallWorkItem?.cancel()
        stallWorkItem = nil
        if isStalledWaitingResponse {
            isStalledWaitingResponse = false
        }
    }

    func diagnoseVideoLatency(completion: @escaping (String) -> Void) {
        let epoch = selection.value
        let page = navigation.value
        let host = lastVideoHost.isEmpty ? (webView?.url?.host ?? "") : lastVideoHost
        guard !host.isEmpty, let url = URL(string: "https://\(host)/") else {
            completion("Không có host để đo")
            return
        }
        if let last = lastDiagnoseAt[host], Date().timeIntervalSince(last) < 5.0 {
            completion("Vui lòng chờ 5s giữa các lần đo")
            return
        }
        lastDiagnoseAt[host] = Date()

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3.0)
        req.httpMethod = "GET"
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let delegate = LatencyMetricsDelegate()
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        let start = Date()
        session.dataTask(with: req) { [weak self] _, resp, err in
            defer { session.finishTasksAndInvalidate() }
            let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
            let code = (resp as? HTTPURLResponse)?.statusCode
            var result: String
            if let nsErr = err as NSError? {
                result = "Không đo được (lỗi \(nsErr.code))"
            } else if let tx = delegate.metrics?.transactionMetrics.last,
                      let reqStart = tx.requestStartDate,
                      let respStart = tx.responseStartDate {
                let ttfb = max(0, Int(respStart.timeIntervalSince(reqStart) * 1000))
                if let c = code, c == 403 || c == 405 {
                    result = "Bị chặn (\(c)) · \(ttfb) ms"
                } else if let connStart = tx.connectStartDate, let connEnd = tx.connectEndDate {
                    let conn = max(0, Int(connEnd.timeIntervalSince(connStart) * 1000))
                    result = "TTFB \(ttfb)ms · Conn \(conn)ms"
                } else {
                    result = "TTFB \(ttfb)ms"
                }
            } else if let c = code, c == 403 || c == 405 {
                result = "Bị chặn (\(c)) · \(elapsedMs)ms"
            } else {
                result = "Phản hồi ~\(elapsedMs)ms"
            }
            DispatchQueue.main.async {
                guard let self, self.selection.value == epoch, self.navigation.value == page,
                      let view = self.webView, let id = self.activeTabID, self.presents(view, tabID: id) else { return }
                completion(result)
            }
        }.resume()
    }

    /// CHỈ cập nhật @Published khi giá trị thực sự thay đổi và luôn chạy async để cắt đứt vòng lặp render SwiftUI.
    func attachIfNeeded(webView: WKWebView, tabID: UUID, mode: AdBlockMode) {
        let changed = self.webView !== webView || activeTabID != tabID
        self.webView = webView
        activeTabID = tabID
        if changed { selection.invalidate() }
        let epoch = selection.value
        DispatchQueue.main.async { [weak self, weak webView] in
            guard let self, let webView, self.selection.value == epoch,
                  self.presents(webView, tabID: tabID) else { return }
            if changed { self.clearPresentation() }
            if self.currentMode != mode { self.currentMode = mode }
            self.refreshPresentation(from: webView)
            if changed && webView.isLoading { self.startStallTimer() }
        }
    }

    func refreshPresentation(from view: WKWebView) {
        if canGoBack != view.canGoBack { canGoBack = view.canGoBack }
        if canGoForward != view.canGoForward { canGoForward = view.canGoForward }
        if loadProgress != view.estimatedProgress { loadProgress = view.estimatedProgress }
        if isLoadingPage != view.isLoading { isLoadingPage = view.isLoading }
    }

    func load(urlString: String, searchEngine: SearchEngine = .google) {
        let resolved = URLNormalizer.coerceInputToURL(urlString, engine: searchEngine)
        guard resolved != URLNormalizer.homeURL, let url = URL(string: resolved) else { return }
        webView?.load(URLRequest(url: url))
    }

    func goBack() {
        guard let wv = webView, wv.canGoBack else { return }
        wv.goBack()
    }

    func reload() { webView?.reload() }

    func go(to historyItem: WKBackForwardListItem) {
        webView?.go(to: historyItem)
    }

    var backHistoryItems: [HistoryEntry] {
        guard let list = webView?.backForwardList.backList else { return [] }
        return list.reversed().map { item in
            let title = (item.title?.isEmpty == false) ? item.title! : item.url.absoluteString
            return HistoryEntry(title: title, urlString: item.url.absoluteString, item: item)
        }
    }

    func applyAdBlock(mode: AdBlockMode) {
        guard let wv = webView else { return }
        if currentMode != mode {
            currentMode = mode
        }
        AdBlockManager.shared.apply(mode: mode, to: wv.configuration.userContentController) { [weak wv] in
            wv?.reload()
        }
    }

    func scanMedia(blockedPatterns: [String] = []) {
        let js = """
        (() => {
            const urls = new Set();
            document.querySelectorAll('video, audio, source').forEach(el => {
                const s = el.currentSrc || el.src;
                if (s && s.startsWith('http')) urls.add(s);
            });
            return Array.from(urls);
        })();
        """
        guard let webView, let tabID = activeTabID, presents(webView, tabID: tabID) else { return }
        let epoch = selection.value
        let page = navigation.value
        let url = webView.url
        webView.evaluateJavaScript(js) { [weak self, weak webView] result, _ in
            if let list = result as? [String] {
                let lowerPatterns = blockedPatterns.map { $0.lowercased() }.filter { !$0.isEmpty }
                let filtered = lowerPatterns.isEmpty ? list : list.filter { url in
                    let lower = url.lowercased()
                    return !lowerPatterns.contains { lower.contains($0) }
                }
                DispatchQueue.main.async {
                    guard let self, let webView, self.selection.value == epoch,
                          self.navigation.value == page, webView.url == url,
                          self.presents(webView, tabID: tabID) else { return }
                    if self.detectedMediaURLs != filtered {
                        self.detectedMediaURLs = filtered
                    }
                }
            }
        }
    }
}