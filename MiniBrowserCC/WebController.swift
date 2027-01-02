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

final class LoadProgressState: ObservableObject {
    struct Snapshot: Equatable {
        var tabID: UUID? = nil
        var fraction: Double = 0
        var loading = false
    }

    @Published private(set) var snapshot = Snapshot()

    func update(tabID: UUID? = nil, fraction: Double = 0, loading: Bool = false) {
        let next = Snapshot(tabID: tabID, fraction: fraction, loading: loading)
        guard next != snapshot else { return }
        guard next.tabID != snapshot.tabID || next.loading != snapshot.loading
                || fraction == 0 || fraction == 1 || abs(fraction - snapshot.fraction) >= 0.01 else { return }
        snapshot = next
    }
}

final class VideoTelemetry: ObservableObject {
    struct Snapshot: Equatable {
        var playing = false
        var waiting = false
        var buffered: Double? = nil
        var host = ""
    }

    @Published private(set) var snapshot = Snapshot()

    func update(_ next: Snapshot = Snapshot()) {
        if next != snapshot { snapshot = next }
    }
}

final class WebController: ObservableObject {
    weak var webView: WKWebView?
    weak var poolRef: WebViewPool?
    private(set) var activeTabID: UUID?
    private var selection = CallbackEpoch()
    var selectionEpoch: UUID { selection.value }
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
        if canGoBack { canGoBack = false }
        if isLoadingPage { isLoadingPage = false }
        progress.update()
    }

    private func clearPresentation() {
        navigation.invalidate()
        cancelStallTimer()
        let sourceChanged = mediaRequestID != nil
        endMediaDiscovery()
        if sourceChanged { mediaStatus = .stale }
        if detectedMediaCount != 0 { detectedMediaCount = 0 }
        if lastHTTPStatus != nil { lastHTTPStatus = nil }
        if lastErrorText != nil { lastErrorText = nil }
        if !redirectChain.isEmpty { redirectChain = [] }
        if lastLoadDuration != nil { lastLoadDuration = nil }
        lastNavStartAt = nil
        video.update()
    }

    let progress = LoadProgressState()
    let video = VideoTelemetry()
    @Published private(set) var canGoBack = false
    @Published private(set) var detectedMediaCount = 0
    @Published private(set) var detectedMediaURLs: [String] = []
    @Published private(set) var mediaStatus = GetVideoStatus.idle
    struct MediaHint {
        let kind: String
        let duration: Double?
        let playing: Bool
        let embedded: Bool
        let width: Int?
        let height: Int?
    }

    func hint(for link: String) -> MediaHint? { evidence[ExactResourceURL(link)]?.hint }

    private struct Evidence {
        let hint: MediaHint?
        let index: Int
        let score: Int
        let frame: WKFrameInfo?
    }
    private var evidence = [ExactResourceURL: Evidence]()

    private func remember(_ urls: [String], _ response: [String: Any], frame: WKFrameInfo?) {
        guard let scores = response["scores"] as? [Int], scores.count == urls.count else { return }
        for (index, url) in urls.enumerated() {
            let key = ExactResourceURL(url)
            if let old = evidence[key], old.score >= scores[index] { continue }
            var hint: MediaHint?
            if let kinds = response["kinds"] as? [String], kinds.indices.contains(index),
               let durations = response["durations"] as? [Double], durations.indices.contains(index),
               let playing = response["playing"] as? [Int], playing.indices.contains(index) {
                let seconds = durations[index]
                hint = MediaHint(kind: kinds[index], duration: seconds.isFinite && seconds > 0 ? seconds : nil,
                                 playing: playing[index] == 1, embedded: frame != nil,
                                 width: (response["widths"] as? [Int]).flatMap { $0.indices.contains(index) ? $0[index] : nil },
                                 height: (response["heights"] as? [Int]).flatMap { $0.indices.contains(index) ? $0[index] : nil })
            }
            evidence[key] = Evidence(hint: hint, index: index, score: scores[index], frame: frame)
        }
    }

    func confirmDownload(_ link: String, completion: @escaping (URL?, URL?) -> Void) {
        let key = ExactResourceURL(link)
        guard let id = mediaRequestID, let view = mediaRequestView, let hit = evidence[key] else {
            completion(nil, nil); return
        }
        MediaDiscovery.read(in: view, mode: "download", frame: hit.frame,
                            token: id.uuidString, selection: hit.index) { [weak self] result in
            guard self?.mediaRequestID == id, case .success(let raw) = result,
                  let answer = raw as? [String: Any], let exact = answer["url"] as? String,
                  ExactResourceURL(exact) == key else { completion(nil, nil); return }
            let document = (answer["documentURL"] as? String).flatMap { URL(string: $0) }
            completion(URL(string: exact), document)
        }
    }

    private var mediaPatterns = [String]()
    private var mediaEpoch: (UUID, UUID, ExactResourceURL, String?)?
    private var mediaStarted: TimeInterval = 0
    private var mediaResults = GetVideoResults()
    private var mediaRequestFrame: WKFrameInfo?
    private weak var mediaRequestView: WKWebView?
    private var mediaRequestID: UUID?
    private var mediaLocationWatch: NSKeyValueObservation?
    private var mediaDeadline: DispatchWorkItem?
    private(set) var currentMode: AdBlockMode = .light
    @Published private(set) var isLoadingPage: Bool = false
    @Published var isStalledWaitingResponse: Bool = false
    @Published var lastHTTPStatus: Int? = nil
    @Published var lastErrorText: String? = nil
    @Published var lastLoadDuration: Double? = nil
    @Published var redirectChain: [String] = []
    var lastNavStartAt: Date? = nil
    var onStatusToast: ((String, Bool) -> Void)?
    var onAuthPopupClosed: ((WKWebView) -> Void)?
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
        let videoHost = video.snapshot.host
        let host = videoHost.isEmpty ? (webView?.url?.host ?? "") : videoHost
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
        currentMode = mode
        guard changed else { return }
        selection.invalidate()
        let epoch = selection.value
        let navigationAtAttach = navigation.value
        DispatchQueue.main.async { [weak self, weak webView] in
            guard let self, let webView, self.selection.value == epoch,
                  self.presents(webView, tabID: tabID) else { return }
            if self.navigation.value == navigationAtAttach {
                self.clearPresentation()
                if webView.isLoading { self.startStallTimer() }
            }
            self.refreshPresentation(from: webView)
        }
    }

    func refreshPresentation(from view: WKWebView) {
        if canGoBack != view.canGoBack { canGoBack = view.canGoBack }
        if isLoadingPage != view.isLoading { isLoadingPage = view.isLoading }
        progress.update(tabID: activeTabID, fraction: view.estimatedProgress, loading: view.isLoading)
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

    func endMediaDiscovery() {
        mediaDeadline?.cancel()
        mediaDeadline = nil
        mediaLocationWatch?.invalidate()
        mediaLocationWatch = nil
        if let request = mediaRequestID, let view = mediaRequestView {
            clearMediaProbe(in: view, token: request)
        }
        evidence.removeAll()
        mediaRequestID = nil
        mediaRequestView = nil
        mediaRequestFrame = nil
        mediaResults = GetVideoResults()
        if mediaStatus != .idle { mediaStatus = .idle }
        if !detectedMediaURLs.isEmpty { detectedMediaURLs = [] }
    }

    func scanMedia(directType: String? = nil, blockedPatterns: [String] = [], detailed: Bool = false, refresh: Bool = false) {
        guard let webView, let tabID = activeTabID, presents(webView, tabID: tabID),
              let url = webView.url.map({ ExactResourceURL($0.absoluteString) }) else {
            if detailed { endMediaDiscovery(); mediaStatus = .stale }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if detailed, !refresh, let stamp = mediaEpoch, stamp.0 == selection.value, stamp.1 == navigation.value,
           stamp.2 == url, stamp.3 == directType, mediaRequestView === webView, mediaPatterns == blockedPatterns,
           now - mediaStarted < 30, [.searching, .found, .partial].contains(mediaStatus) { return }
        let epoch = selection.value
        let page = navigation.value
        let timing = Diagnostics.shared.begin()
        let isCurrent = { [weak self, weak webView] in
            guard let self, let webView else { return false }
            return self.selection.value == epoch && self.navigation.value == page &&
                self.presents(webView, tabID: tabID) &&
                webView.url.map({ ExactResourceURL($0.absoluteString) }) == url
        }
        if !detailed {
            webView.evaluateJavaScript(MediaDiscovery.lightweightDOM) { [weak self] result, error in
                DispatchQueue.main.async {
                    defer { Diagnostics.shared.end(.mediaScan, timing) }
                    guard let self, self.mediaRequestID == nil, isCurrent(),
                          error == nil, let links = result as? [String], links.count <= 64 else { return }
                    let count = GetVideoResults(dom: links, expanded: []).filtered(using: blockedPatterns).urls.count
                    if self.detectedMediaCount != count { self.detectedMediaCount = count }
                }
            }
            return
        }

        endMediaDiscovery()
        let request = UUID()
        mediaEpoch = (epoch, page, url, directType)
        mediaStarted = now
        mediaPatterns = blockedPatterns
        mediaRequestID = request
        mediaRequestView = webView
        let frame = poolRef?.mediaDiscoveryFrame(for: tabID, in: webView)
        mediaRequestFrame = frame
        let expectedResponses = frame == nil ? 2 : 3
        mediaStatus = .searching
        mediaLocationWatch = webView.observe(\.url, options: [.old, .new]) { [weak self] _, change in
            guard let self, self.mediaRequestID == request else { return }
            let previous = (change.oldValue ?? nil)?.absoluteString ?? ""
            let current = (change.newValue ?? nil)?.absoluteString ?? ""
            if !previous.utf8.elementsEqual(current.utf8) { self.invalidateMediaScan() }
        }
        let cutoff = DispatchWorkItem { [weak self] in
            guard let self, self.mediaRequestID == request, self.mediaStatus == .searching else { return }
            guard isCurrent() else { self.invalidateMediaScan(); return }
            self.finishMediaScan(patterns: blockedPatterns, timing: timing, timedOut: true)
        }
        mediaDeadline = cutoff
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(5), execute: cutoff)

        let receive = { [weak self] (urls: [String]?, isDOM: Bool, embedded: Bool) in
            guard let self, self.mediaRequestID == request, self.mediaStatus == .searching else { return }
            guard isCurrent() else { self.invalidateMediaScan(); return }
            if isDOM {
                self.mediaResults.dom = urls
                if let urls { Diagnostics.shared.quantity(.mediaDOM, UInt64(urls.count)) }
            } else if embedded {
                self.mediaResults.embedded = urls ?? []
            } else {
                self.mediaResults.expanded = urls
            }
            self.mediaResults.completed += 1
            if self.mediaResults.completed == expectedResponses {
                self.finishMediaScan(patterns: blockedPatterns, timing: timing)
            }
        }
        webView.evaluateJavaScript(MediaDiscovery.lightweightDOM) { result, error in
            DispatchQueue.main.async {
                let links = result as? [String]
                receive(error == nil && (links?.count ?? 65) <= 64 ? links : nil, true, false)
            }
        }
        MediaDiscovery.read(in: webView, mode: "links", directType: directType,
                            token: request.uuidString, blockedPatterns: blockedPatterns) { [weak self] result in
            guard let self, self.mediaRequestID == request, self.mediaStatus == .searching else { return }
            guard isCurrent() else { self.invalidateMediaScan(); return }
            guard case .success(let value) = result, let response = value as? [String: Any],
                  let href = response["href"] as? String,
                  let urls = response["urls"] as? [String], urls.count <= 16 else {
                receive(nil, false, false)
                return
            }
            guard ExactResourceURL(href) == url else {
                Diagnostics.shared.count(.getVideoStale)
                receive(nil, false, false)
                return
            }
            Diagnostics.shared.recordMediaCounts(response["counts"] as? [String: Int])
            self.remember(urls, response, frame: nil)
            receive(urls, false, false)
        }
        if let frame {
            MediaDiscovery.read(in: webView, mode: "links", frame: frame, token: request.uuidString, blockedPatterns: blockedPatterns) { [weak self] result in
                guard let self, self.mediaRequestID == request, self.mediaStatus == .searching else { return }
                guard isCurrent() else { self.invalidateMediaScan(); return }
                guard case .success(let value) = result, let response = value as? [String: Any],
                      let href = response["href"] as? String, MediaDiscovery.httpURL(href) != nil,
                      let urls = response["urls"] as? [String], urls.count <= 16 else {
                    receive(nil, false, true)
                    return
                }
                Diagnostics.shared.recordMediaCounts(response["counts"] as? [String: Int])
                self.remember(urls, response, frame: frame)
                receive(urls, false, true)
            }
        }
    }

    private func clearMediaProbe(in view: WKWebView, token: UUID) {
        MediaDiscovery.read(in: view, mode: "clear", token: token.uuidString) { _ in }
        if let mediaRequestFrame {
            MediaDiscovery.read(in: view, mode: "clear", frame: mediaRequestFrame, token: token.uuidString) { _ in }
        }
    }

    private func invalidateMediaScan() {
        endMediaDiscovery()
        detectedMediaCount = 0
        mediaStatus = .stale
        Diagnostics.shared.count(.getVideoStale)
    }

    private func finishMediaScan(patterns: [String], timing: Diagnostics.Timing?, timedOut: Bool = false) {
        mediaDeadline?.cancel()
        mediaDeadline = nil
        if timedOut, evidence.isEmpty, let view = mediaRequestView, let request = mediaRequestID {
            clearMediaProbe(in: view, token: request)
        }
        let result = mediaResults.filtered(using: patterns, timedOut: timedOut)
        mediaResults = GetVideoResults()
        detectedMediaURLs = result.urls.sorted {
            (evidence[ExactResourceURL($0)]?.score ?? -1) > (evidence[ExactResourceURL($1)]?.score ?? -1)
        }
        detectedMediaCount = result.urls.count
        mediaStatus = result.status
        let diagnostics = Diagnostics.shared
        diagnostics.end(.mediaScan, timing)
        switch result.status {
        case .found: diagnostics.count(.getVideoSuccess)
        case .empty: diagnostics.count(.getVideoEmpty)
        case .filtered: diagnostics.count(.getVideoFiltered)
        case .partial: diagnostics.count(.getVideoPartial)
        case .partialTimeout: diagnostics.count(.getVideoTimeout)
        case .failed: diagnostics.count(.getVideoFailed)
        case .timedOut: diagnostics.count(.getVideoTimeout)
        default: break
        }
    }

    func hideBlockedMedia(_ isBlocked: (String) -> Bool) {
        detectedMediaURLs.removeAll(where: isBlocked)
        detectedMediaCount = detectedMediaURLs.count
    }
}
