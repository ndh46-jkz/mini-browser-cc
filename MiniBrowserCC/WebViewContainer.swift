// MiniCC v0.2.5 — WebViewContainer.swift (patched on top of 45eb0c3)
// Changelog:
// - D3: Add "Mở bản sao" action in link long-press context menu (bypassDedup).
// - D5 (F-07): Expose `WebViewPool.liveTabIDs` so manual dedup preserves live WKWebView/PiP tabs.
// - v0.2.8 (Auto-PiP & Fullscreen): Enable `isElementFullscreenEnabled`, inject toggleable `forMainFrameOnly: false` WKUserScript listening for `webkitpresentationmodechanged` -> `'fullscreen'` to switch to PiP when supported, and add `WebViewPool.syncAutoPiP(enabled:)`.
// - v0.2.9 (PiP Handler, Diagnostics & Protection): Add `PiPMessageHandler` (`miniccPiP`, properly removed on close) so iframes & reloaded pages query live `autoPiPOnFullscreen` state without `removeAllUserScripts()`; track single `activePiPTabID` (cleared on `didCommit`, protected in `evictIfNeeded` and adblock reload); add `triggerPiP(for:)` targeting last video `WKFrameInfo`; activate `AVAudioSession(.playback)` only during PiP; honor `elementFullscreenEnabled` setting.
// - v0.2.10 (PiP Polish & Zero-URL Dev Log): Add in-memory `PiPLogger` (120-entry ring buffer, zero URLs/hosts/titles); guard `AVAudioSession` with `isAudioSessionActive`; map fixed diagnostic codes in Swift; return `"ok"` from `__miniccTryPiP()`; verify PiP mode asynchronously after 600ms; faster retries (120/280/600ms); auto-resume playback when entering PiP from fullscreen if previously playing; throttle `frameReady` to once per frame + re-report on `play`.
// - v0.2.11 (PiP AudioSession A/B, Retry Window & Cleanup): Gate `AVAudioSession` activation behind `UserDefaults("pipAudioSessionEnabled")` (default `false` — avoids interrupting WebKit playback on PiP entry); shift Auto-PiP retries to 600/180/180/250/400ms and delay `auto_pip_failed` verification 600ms (log-only, no fullscreen toast); drop `queryState` log spam from iframes; remove `elementFullscreenEnabled` override.
// - v0.2.12 (PiP Cleanup): Remove `AVAudioSession` / `updateAudioSession` / `isAudioSessionActive` after verified A/B test (WebKit manages PiP audio cleanly even when switching apps).
// - v0.2.14 (PiP 2x Speed): Sync `pipSpeed2x` via `miniccPiP` `queryState`; apply `playbackRate = 2.0` on entering PiP and restore prior rate on exit.
// - v0.2.15 (Web Status & NetworkOverlay): Add KVO `estimatedProgress`/`isLoading`, main-frame HTTP status & error reporting, silent redirect chain tracking, lightweight `videoNet` event (play/pause/waiting/buffered), and isolated `NetworkMonitor` (physical `en0`/`pdp_ip0` only with `UInt32` wrapping subtraction `&-`).
// - v0.2.17 (AtDocStart CSS, Stall Detection, FB/Google OAuth Popup): Inject custom cosmetic CSS at .atDocumentStart; add 3.5s stalled-waiting flag for gray URL dot; allow Google & Facebook OAuth popups in a child WKWebView preserving window.opener.
// - v0.2.16 (Local Blacklist): Add `syncCustomBlockRules(for:)`, apply user cosmetic CSS & media pattern hiding on `didFinish`, filter `scanMedia(blockedPatterns:)`, and add toggle-gated flat "Chặn tên miền này" link contextMenu action.
// - BUG-01: Add `hasLiveWebView(for:)` and `loadIfExists(tabID:urlString:)` so navigating from Home never hijacks another tab's WKWebView.
// - v0.2.6 (Image Search): Track long-pressed `<img>` URL via lightweight JS and add 1-level "Tìm ảnh bằng…" submenu (Yandex Images / Bing Visual Search).

import SwiftUI
import WebKit
import Network
import Darwin


/// v0.2.15: Bộ đo lưu lượng tổng toàn máy tách biệt (tránh redraw cả ContentView).
/// Chỉ cộng interface vật lý (`en0` Wi-Fi, `pdp_ip0` 4G/5G), bỏ qua `utun*`/`lo0`/`awdl*`/`llw*`/`ap*`
/// để tránh cộng trùng khi bật 1.1.1.1 / WARP. Dùng phép trừ wrap-around `&-` trên `UInt32`.
final class NetworkMonitor: ObservableObject {
    @Published private(set) var downBytesPerSec: Double = 0
    @Published private(set) var upBytesPerSec: Double = 0
    @Published private(set) var lastEn0Delta: UInt32 = 0
    @Published private(set) var lastPdpDelta: UInt32 = 0
    @Published private(set) var en0HasData: Bool = false
    @Published private(set) var pdpHasData: Bool = false
    @Published private(set) var pathLabel: String = "Đang kiểm tra"
    @Published private(set) var isVisible: Bool = false

    private var mode: NetworkOverlayMode = .off
    private var isVideoPlaying: Bool = false
    private var timer: Timer?
    private var stopWorkItem: DispatchWorkItem?
    private var pathMonitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "minicc.network.monitor", qos: .utility)

    private var prevEn0In: UInt32?
    private var prevEn0Out: UInt32?
    private var prevPdpIn: UInt32?
    private var prevPdpOut: UInt32?
    private var lastSampleTime: TimeInterval?

    deinit {
        stopEverything()
    }

    func update(mode newMode: NetworkOverlayMode, isVideoPlaying playing: Bool) {
        let modeChanged = (mode != newMode)
        mode = newMode
        isVideoPlaying = playing

        switch mode {
        case .off:
            stopWorkItem?.cancel()
            stopWorkItem = nil
            stopEverything()
            if isVisible { isVisible = false }
        case .always:
            stopWorkItem?.cancel()
            stopWorkItem = nil
            if !isVisible { isVisible = true }
            startIfNeeded()
        case .video:
            if playing {
                stopWorkItem?.cancel()
                stopWorkItem = nil
                if !isVisible { isVisible = true }
                startIfNeeded()
            } else if modeChanged && !playing {
                stopEverything()
                if isVisible { isVisible = false }
            } else if timer != nil && stopWorkItem == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self = self, self.mode == .video, !self.isVideoPlaying else { return }
                    self.stopEverything()
                    if self.isVisible { self.isVisible = false }
                }
                stopWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: work)
            }
        }
    }

    private func startIfNeeded() {
        if pathMonitor == nil {
            let pm = NWPathMonitor()
            pm.pathUpdateHandler = { [weak self] path in
                let isWifi = path.usesInterfaceType(.wifi)
                let isCell = path.usesInterfaceType(.cellular)
                let hasVPN = path.availableInterfaces.contains(where: { $0.name.hasPrefix("utun") && path.usesInterfaceType(.other) })
                let base: String
                if path.status != .satisfied {
                    base = "Mất mạng"
                } else if isWifi {
                    base = "Wi-Fi (en0)"
                } else if isCell {
                    base = "4G/5G (pdp_ip0)"
                } else {
                    base = "Khác"
                }
                let label = hasVPN ? "\(base) + VPN" : base
                DispatchQueue.main.async {
                    if self?.pathLabel != label { self?.pathLabel = label }
                }
            }
            pm.start(queue: monitorQueue)
            pathMonitor = pm
        }

        guard timer == nil else { return }
        resetBaseline()
        sample()
        let t = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.sample()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopEverything() {
        timer?.invalidate()
        timer = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        resetBaseline()
        downBytesPerSec = 0
        upBytesPerSec = 0
    }

    private func resetBaseline() {
        prevEn0In = nil
        prevEn0Out = nil
        prevPdpIn = nil
        prevPdpOut = nil
        lastSampleTime = nil
    }

    private func sample() {
        let now = ProcessInfo.processInfo.systemUptime
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return }
        defer { freeifaddrs(ifaddr) }

        var en0In: UInt32 = 0
        var en0Out: UInt32 = 0
        var pdpIn: UInt32 = 0
        var pdpOut: UInt32 = 0
        var sawEn0 = false
        var sawPdp = false

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let curr = ptr {
            let name = String(cString: curr.pointee.ifa_name)
            let flags = Int32(curr.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let dataPtr = curr.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                let addrFamily = curr.pointee.ifa_addr?.pointee.sa_family
                if addrFamily == UInt8(AF_LINK) {
                    if name == "en0" {
                        en0In = dataPtr.pointee.ifi_ibytes
                        en0Out = dataPtr.pointee.ifi_obytes
                        sawEn0 = true
                    } else if name == "pdp_ip0" {
                        pdpIn = dataPtr.pointee.ifi_ibytes
                        pdpOut = dataPtr.pointee.ifi_obytes
                        sawPdp = true
                    }
                }
            }
            ptr = curr.pointee.ifa_next
        }

        if let lastTime = lastSampleTime,
           let pEn0In = prevEn0In, let pEn0Out = prevEn0Out,
           let pPdpIn = prevPdpIn, let pPdpOut = prevPdpOut {
            let dt = max(0.25, now - lastTime)
            let dEn0In = sawEn0 ? (en0In &- pEn0In) : 0
            let dEn0Out = sawEn0 ? (en0Out &- pEn0Out) : 0
            let dPdpIn = sawPdp ? (pdpIn &- pPdpIn) : 0
            let dPdpOut = sawPdp ? (pdpOut &- pPdpOut) : 0
            let totalIn = Double(dEn0In) + Double(dPdpIn)
            let totalOut = Double(dEn0Out) + Double(dPdpOut)

            downBytesPerSec = totalIn / dt
            upBytesPerSec = totalOut / dt
            lastEn0Delta = dEn0In &+ dEn0Out
            lastPdpDelta = dPdpIn &+ dPdpOut
            en0HasData = sawEn0 && (en0In > 0 || en0Out > 0)
            pdpHasData = sawPdp && (pdpIn > 0 || pdpOut > 0)
        }

        prevEn0In = en0In
        prevEn0Out = en0Out
        prevPdpIn = pdpIn
        prevPdpOut = pdpOut
        lastSampleTime = now
    }

    static func formatSpeed(_ bytesPerSec: Double) -> String {
        let kb = bytesPerSec / 1024.0
        if kb >= 1024.0 {
            return String(format: "%.1f MB/s", kb / 1024.0)
        }
        return String(format: "%.0f KB/s", max(0, kb))
    }
}

private final class LatencyMetricsDelegate: NSObject, URLSessionDataDelegate {
    var metrics: URLSessionTaskMetrics?
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        self.metrics = metrics
    }
}

/// v0.2.10: Bộ ghi log kỹ thuật cục bộ trong RAM (tối đa 120 dòng).
/// Tuyệt đối KHÔNG ghi URL, tên miền hay tiêu đề web.
final class PiPLogger: ObservableObject {
    static let shared = PiPLogger()
    private let maxEntries = 120
    @Published private(set) var entries: [String] = []

    private let formatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()

    private func shortTag(for tabID: UUID?) -> String {
        guard let id = tabID else { return "app" }
        return "tab#\(id.uuidString.suffix(4))"
    }

    func log(_ event: String, tabID: UUID? = nil, detail: String = "") {
        let ts = formatter.string(from: Date())
        let tag = shortTag(for: tabID)
        let line = detail.isEmpty ? "[\(ts)] [\(tag)] \(event)" : "[\(ts)] [\(tag)] \(event) | \(detail)"
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.entries.append(line)
            if self.entries.count > self.maxEntries {
                self.entries.removeFirst(self.entries.count - self.maxEntries)
            }
        }
    }

    func clear() {
        DispatchQueue.main.async { [weak self] in
            self?.entries.removeAll()
        }
    }

    func exportText() -> String {
        let ios = UIDevice.current.systemVersion
        let header = "MiniCC v0.2.12 | iOS \(ios) | \(entries.count) dòng (không chứa URL/tên miền)"
        if entries.isEmpty { return header + "\n(chưa có sự kiện nào)" }
        return header + "\n" + entries.joined(separator: "\n")
    }
}

final class PiPMessageHandler: NSObject, WKScriptMessageHandler {
    static let handlerName = "miniccPiP"
    let tabID: UUID
    weak var pool: WebViewPool?
    weak var store: BrowserStore?
    weak var webView: WKWebView?

    private static let diagMessages: [String: String] = [
        "no_video": "Không tìm thấy video trong khung này",
        "unsupported": "Web/video này không hỗ trợ PiP",
        "ios_denied": "iOS từ chối bật PiP",
        "pip_started": "Đã bật PiP",
        "auto_pip_failed": "iOS không cho tự chuyển PiP từ toàn màn hình"
    ]

    init(tabID: UUID, pool: WebViewPool, store: BrowserStore) {
        self.tabID = tabID
        self.pool = pool
        self.store = store
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }
        let frameType = message.frameInfo.isMainFrame ? "main" : "iframe"
        switch type {
        case "queryState":
            let enabled = store?.autoPiPOnFullscreen ?? false
            let speed2x = store?.pipSpeed2x ?? false
            let js = "window.__miniccAutoPiP = \(enabled ? "true" : "false"); window.__miniccPiPSpeed2x = \(speed2x ? "true" : "false");"
            message.webView?.evaluateJavaScript(js, in: message.frameInfo, in: .page, completionHandler: nil)
            if message.frameInfo.isMainFrame {
                PiPLogger.shared.log("queryState", tabID: tabID, detail: "frame=main auto=\(enabled) pip2x=\(speed2x)")
            }
        case "frameReady":
            if let hasVideo = body["hasVideo"] as? Bool, hasVideo {
                let reason = (body["reason"] as? String) ?? "scan"
                let safeReason = (reason == "play" || reason == "scan") ? reason : "scan"
                pool?.recordVideoFrame(message.frameInfo, for: tabID, reason: safeReason)
            }
        case "pipState":
            let active = (body["active"] as? Bool) ?? false
            let mode = (body["mode"] as? String) ?? ""
            let safeMode = ["inline", "fullscreen", "picture-in-picture"].contains(mode) ? mode : "unknown"
            let paused = (body["paused"] as? Bool)
            let detail = paused.map { "frame=\(frameType) mode=\(safeMode) paused=\($0)" } ?? "frame=\(frameType) mode=\(safeMode)"
            PiPLogger.shared.log("pipState", tabID: tabID, detail: detail)
            pool?.setPiPActive(active, for: tabID)
        case "log":
            if let event = body["event"] as? String {
                let allowed: Set<String> = ["play", "pause", "auto_retry", "auto_resume", "manual_try", "mode_change"]
                if allowed.contains(event) {
                    let info = (body["info"] as? String) ?? ""
                    let sanitized = String(info.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "=" || $0 == "-" || $0 == " " }.prefix(48))
                    PiPLogger.shared.log(event, tabID: tabID, detail: "frame=\(frameType) \(sanitized)".trimmingCharacters(in: .whitespaces))
                }
            }
        case "videoNet":
            let playing = (body["playing"] as? Bool) ?? false
            let waiting = (body["waiting"] as? Bool) ?? false
            let buffered = body["buffered"] as? Double
            let host = (body["host"] as? String) ?? ""
            DispatchQueue.main.async { [weak self] in
                guard let self = self, let pool = self.pool else { return }
                pool.onVideoNetState?(self.tabID, playing, waiting, buffered, host)
            }
        case "diag":
            if let code = body["code"] as? String,
               let msg = Self.diagMessages[code] {
                PiPLogger.shared.log("diag", tabID: tabID, detail: "frame=\(frameType) code=\(code)")
                if code != "auto_pip_failed" {
                    pool?.emitDiagnostic(msg, for: tabID)
                }
            }
        default:
            break
        }
    }
}

struct HistoryEntry: Identifiable {
    let id = UUID()
    let title: String
    let urlString: String
    let item: WKBackForwardListItem
}

/// LRU pool giữ tối đa 3 WKWebView sống trong RAM để xem PiP không bị ngắt khi đổi qua lại giữa 2-3 tab.
final class WebViewPool: ObservableObject {
    static let maxLiveWebViews = 3

    private var entries: [UUID: WKWebView] = [:]
    private var bridges: [UUID: BridgeManager] = [:]
    private var pipHandlers: [UUID: PiPMessageHandler] = [:]
    private var coordinators: [UUID: TabWebCoordinator] = [:]
    private var lruOrder: [UUID] = []
    private var appliedModes: [UUID: AdBlockMode] = [:]
    private var videoFrames: [UUID: WKFrameInfo] = [:]
    private var lastDiagAt: [UUID: Date] = [:]
    @Published private(set) var activePiPTabID: UUID? = nil
    var onPiPDiagnostic: ((String) -> Void)?
    var onBlockDomainNotice: ((String) -> Void)?
    var onVideoNetState: ((UUID, Bool, Bool, Double?, String) -> Void)?

    /// D5 (F-07): Danh sách tabID đang có WKWebView sống trong RAM (tránh tắt PiP khi dọn trùng thủ công).
    var liveTabIDs: Set<UUID> {
        Set(entries.keys)
    }

    /// BUG-01: Kiểm tra tab đã có WKWebView sống trong pool chưa.
    func hasLiveWebView(for tabID: UUID) -> Bool {
        entries[tabID] != nil
    }

    /// BUG-01: Load URL trực tiếp vào đúng WKWebView của tabID (tránh load nhầm vào tab cũ khi đi từ HomeView).
    func loadIfExists(tabID: UUID, urlString: String) {
        guard let wv = entries[tabID], let url = URL(string: urlString) else { return }
        touch(tabID)
        wv.load(URLRequest(url: url))
    }

    func setAppliedMode(tabID: UUID, mode: AdBlockMode) {
        appliedModes[tabID] = mode
    }

    func webView(for tab: BrowserTab,
                 adBlockMode: AdBlockMode,
                 searchEngine: SearchEngine,
                 store: BrowserStore,
                 controller: WebController,
                 onPageChange: @escaping (UUID, String, String) -> Void,
                 onOpenInGroup: @escaping (BrowserTab, String, Bool) -> Void,
                 onOpenOutside: @escaping (String, Bool) -> Void,
                 onOpenDuplicate: @escaping (BrowserTab, String) -> Void,
                 onShareFile: @escaping (URL) -> Void,
                 onBlockPopup: @escaping (String) -> Void) -> WKWebView {
        touch(tab.id)

        if let existing = entries[tab.id] {
            if let bridge = bridges[tab.id] {
                bridge.store = store
                bridge.webView = existing
            }
            if let coord = coordinators[tab.id] {
                coord.updateCallbacks(
                    tab: tab,
                    onPageChange: onPageChange,
                    onOpenInGroup: onOpenInGroup,
                    onOpenOutside: onOpenOutside,
                onOpenDuplicate: onOpenDuplicate,
                    onShareFile: onShareFile,
                    onBlockPopup: onBlockPopup
                )
            }
            controller.attachIfNeeded(webView: existing, tabID: tab.id, mode: adBlockMode)
            if appliedModes[tab.id] != adBlockMode && activePiPTabID != tab.id {
                appliedModes[tab.id] = adBlockMode
                AdBlockManager.shared.apply(mode: adBlockMode, to: existing.configuration.userContentController) { [weak existing] in
                    existing?.reload()
                }
            }
            return existing
        }

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all

        let bridge = BridgeManager()
        bridge.store = store
        bridge.onOpenExternal = { url, newTab in
            if newTab {
                if let active = store.activeTab {
                    store.openChildTab(urlString: url, from: active, activate: true)
                } else {
                    store.openNewTab(urlString: url, title: "Đang tải…", activate: true)
                }
            } else {
                controller.load(urlString: url, searchEngine: store.searchEngine)
            }
        }
        bridge.onShareFile = { fileURL in
            DispatchQueue.main.async {
                onShareFile(fileURL)
            }
        }
        config.userContentController.add(bridge, name: BridgeManager.handlerName)
        let imgTrackerJS = """
        (function() {
            if (window.__miniccImgTrackerInstalled) return;
            window.__miniccImgTrackerInstalled = true;
            window.__miniccLastImageURL = "";
            function captureImage(ev) {
                try {
                    var el = ev.target;
                    if (!el || !el.closest) { window.__miniccLastImageURL = ""; return; }
                    var img = el.closest('img');
                    if (!img) {
                        var t = ev.touches && ev.touches[0];
                        if (t) {
                            var hit = document.elementFromPoint(t.clientX, t.clientY);
                            img = hit && hit.closest ? hit.closest('img') : null;
                        }
                    }
                    var src = img ? (img.currentSrc || img.src || "") : "";
                    if (src && (src.indexOf("http://") === 0 || src.indexOf("https://") === 0)) {
                        window.__miniccLastImageURL = src;
                    } else {
                        window.__miniccLastImageURL = "";
                    }
                } catch (_) {
                    window.__miniccLastImageURL = "";
                }
            }
            document.addEventListener('touchstart', captureImage, { passive: true, capture: true });
            document.addEventListener('contextmenu', captureImage, { passive: true, capture: true });
        })();
        """
        let imgTrackerScript = WKUserScript(source: imgTrackerJS, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        config.userContentController.addUserScript(imgTrackerScript)

        // v0.2.17: Chèn CSS chặn cục bộ ngay từ .atDocumentStart để không thoáng hiện ~1s khi tải trang / F5
        if !store.blockedAdDomains.isEmpty || !store.blockedMediaPatterns.isEmpty {
            let customRuleJS = store.buildCustomCosmeticScript()
            let customRuleScript = WKUserScript(source: customRuleJS, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            config.userContentController.addUserScript(customRuleScript)
        }

        // v0.2.9: Handler PiP riêng (không removeAllUserScripts để giữ imgTrackerScript; gỡ sạch ở remove(tabID:))
        let pipHandler = PiPMessageHandler(tabID: tab.id, pool: self, store: store)
        config.userContentController.add(pipHandler, name: PiPMessageHandler.handlerName)
        let autoPiPJS = """
        (function() {
            if (window.__miniccAutoPiPInstalled) return;
            window.__miniccAutoPiPInstalled = true;
            window.__miniccAutoPiP = false;
            window.__miniccPiPSpeed2x = false;
            var lastDiagTs = 0;
            var frameReported = false;
            function post(obj) {
                try {
                    window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.miniccPiP && window.webkit.messageHandlers.miniccPiP.postMessage(obj);
                } catch (_) {}
            }
            function diag(code) {
                var now = Date.now();
                if (now - lastDiagTs < 1500) return;
                lastDiagTs = now;
                post({ type: 'diag', code: code });
            }
            function logEv(ev, info) {
                post({ type: 'log', event: ev, info: info || '' });
            }
            function pickBestVideo() {
                var vids = Array.prototype.slice.call(document.querySelectorAll('video'));
                if (!vids.length) return null;
                var playing = vids.find(function(v) { return !v.paused && !v.ended; });
                if (playing) return playing;
                vids.sort(function(a, b) {
                    var ra = a.getBoundingClientRect(), rb = b.getBoundingClientRect();
                    return (rb.width * rb.height) - (ra.width * ra.height);
                });
                return vids[0];
            }
            function attemptPiP(video, fromManual) {
                if (!video) { if (fromManual) diag('no_video'); return false; }
                try {
                    if (typeof video.webkitSupportsPresentationMode !== 'function' ||
                        !video.webkitSupportsPresentationMode('picture-in-picture')) {
                        if (fromManual) diag('unsupported');
                        return false;
                    }
                    video.webkitSetPresentationMode('picture-in-picture');
                    if (fromManual) {
                        logEv('manual_try', 'paused=' + (video.paused ? '1' : '0'));
                        setTimeout(function() {
                            try {
                                if (video.webkitPresentationMode === 'picture-in-picture') {
                                    diag('pip_started');
                                } else {
                                    diag('ios_denied');
                                }
                            } catch (_) {}
                        }, 600);
                    }
                    return true;
                } catch (e) {
                    if (fromManual) diag('ios_denied');
                    return false;
                }
            }
            window.__miniccTryPiP = function() {
                var v = pickBestVideo();
                attemptPiP(v, true);
                return "ok";
            };
            function bindVideo(video) {
                if (!video || video.__miniccPiPBound) return;
                video.__miniccPiPBound = true;
                video.__miniccWasPlaying = !video.paused && !video.ended;
                video.__miniccLastMode = video.webkitPresentationMode || 'inline';
                function reportVideoNet(isPlaying, isWaiting) {
                    try {
                        var buf = -1;
                        if (video.buffered && video.buffered.length > 0) {
                            var end = video.buffered.end(video.buffered.length - 1);
                            buf = Math.max(0, end - (video.currentTime || 0));
                        }
                        var host = '';
                        var s = video.currentSrc || video.src || '';
                        if (s && s.indexOf('http') === 0) {
                            try { host = new URL(s).host || ''; } catch (_) {}
                        }
                        if (!host) {
                            try { host = location.host || ''; } catch (_) {}
                        }
                        post({ type: 'videoNet', playing: !!isPlaying, waiting: !!isWaiting, buffered: buf >= 0 ? Math.round(buf * 10) / 10 : null, host: host });
                    } catch (_) {}
                }
                video.addEventListener('play', function() {
                    video.__miniccWasPlaying = true;
                    post({ type: 'frameReady', hasVideo: true, reason: 'play' });
                    reportVideoNet(true, false);
                    logEv('play', 'mode=' + (video.webkitPresentationMode || 'inline'));
                }, { passive: true });
                video.addEventListener('playing', function() {
                    video.__miniccWasPlaying = true;
                    reportVideoNet(true, false);
                }, { passive: true });
                video.addEventListener('waiting', function() {
                    if (!video.paused && !video.ended) {
                        reportVideoNet(true, true);
                    }
                }, { passive: true });
                video.addEventListener('stalled', function() {
                    if (!video.paused && !video.ended) {
                        reportVideoNet(true, true);
                    }
                }, { passive: true });
                video.addEventListener('pause', function() {
                    if (video.webkitPresentationMode === 'inline') {
                        video.__miniccWasPlaying = false;
                    }
                    reportVideoNet(false, false);
                    logEv('pause', 'mode=' + (video.webkitPresentationMode || 'inline'));
                }, { passive: true });
                video.addEventListener('ended', function() {
                    video.__miniccWasPlaying = false;
                    reportVideoNet(false, false);
                }, { passive: true });
                video.addEventListener('webkitpresentationmodechanged', function() {
                    try {
                        var prevMode = video.__miniccLastMode || 'inline';
                        var mode = video.webkitPresentationMode || 'inline';
                        video.__miniccLastMode = mode;
                        post({ type: 'pipState', active: mode === 'picture-in-picture', mode: mode, paused: !!video.paused });
                        if (mode === 'picture-in-picture' && window.__miniccPiPSpeed2x) {
                            try {
                                if (video.__miniccPrevRate === undefined) {
                                    video.__miniccPrevRate = video.playbackRate;
                                }
                                video.defaultPlaybackRate = 2.0;
                                video.playbackRate = 2.0;
                                logEv('pip_rate', 'rate=2.0');
                            } catch (_) {}
                        } else if (prevMode === 'picture-in-picture' && mode !== 'picture-in-picture' && video.__miniccPrevRate !== undefined) {
                            try {
                                var prevRate = video.__miniccPrevRate;
                                video.__miniccPrevRate = undefined;
                                video.defaultPlaybackRate = prevRate;
                                video.playbackRate = prevRate;
                                logEv('pip_rate', 'restore=' + prevRate);
                            } catch (_) {}
                        }
                        if (mode === 'picture-in-picture' && prevMode === 'fullscreen' && video.__miniccWasPlaying && video.paused && !video.ended) {
                            logEv('auto_resume', 'from=fullscreen');
                            try {
                                var p = video.play();
                                if (p && typeof p.catch === 'function') p.catch(function() {});
                            } catch (_) {}
                        }
                        if (mode === 'fullscreen' && window.__miniccAutoPiP) {
                            var delays = [600, 180, 180, 250, 400];
                            attemptPiP(video, false);
                            var tryStep = function(idx) {
                                if (idx >= delays.length) {
                                    setTimeout(function() {
                                        try {
                                            if (window.__miniccAutoPiP && video.webkitPresentationMode === 'fullscreen') {
                                                diag('auto_pip_failed');
                                            }
                                        } catch (_) {}
                                    }, 600);
                                    return;
                                }
                                setTimeout(function() {
                                    try {
                                        if (!window.__miniccAutoPiP || video.webkitPresentationMode !== 'fullscreen') return;
                                        logEv('auto_retry', 'ms=' + delays[idx]);
                                        attemptPiP(video, false);
                                        tryStep(idx + 1);
                                    } catch (_) {}
                                }, delays[idx]);
                            };
                            tryStep(0);
                        }
                    } catch (_) {}
                }, { passive: true });
            }
            function scan() {
                try {
                    var list = document.querySelectorAll('video');
                    if (list.length > 0 && !frameReported) {
                        frameReported = true;
                        post({ type: 'frameReady', hasVideo: true, reason: 'scan' });
                    }
                    list.forEach(bindVideo);
                } catch (_) {}
            }
            post({ type: 'queryState' });
            scan();
            try {
                new MutationObserver(scan).observe(document.documentElement || document, { childList: true, subtree: true });
            } catch (_) {}
        })();
        """
        let autoPiPScript = WKUserScript(source: autoPiPJS, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        config.userContentController.addUserScript(autoPiPScript)

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.allowsBackForwardNavigationGestures = true
        let coord = TabWebCoordinator(
            tab: tab,
            bridge: bridge,
            controller: controller,
            onPageChange: onPageChange,
            onOpenInGroup: onOpenInGroup,
            onOpenOutside: onOpenOutside,
                onOpenDuplicate: onOpenDuplicate,
            onShareFile: onShareFile,
            onBlockPopup: onBlockPopup
        )
        wv.navigationDelegate = coord
        wv.uiDelegate = coord
        coord.attachObservers(to: wv)
        bridge.webView = wv

        pipHandler.webView = wv
        entries[tab.id] = wv
        bridges[tab.id] = bridge
        pipHandlers[tab.id] = pipHandler
        coordinators[tab.id] = coord

        evictIfNeeded(excluding: tab.id)
        appliedModes[tab.id] = adBlockMode
        controller.attachIfNeeded(webView: wv, tabID: tab.id, mode: adBlockMode)

        AdBlockManager.shared.apply(mode: adBlockMode, to: config.userContentController) {
            let resolved = URLNormalizer.coerceInputToURL(tab.urlString, engine: searchEngine)
            if resolved != URLNormalizer.homeURL, let url = URL(string: resolved) {
                wv.load(URLRequest(url: url))
            }
        }
        return wv
    }

    func updateCallbacksIfMounted(tab: BrowserTab,
                                  onPageChange: @escaping (UUID, String, String) -> Void,
                                  onOpenInGroup: @escaping (BrowserTab, String, Bool) -> Void,
                                  onOpenOutside: @escaping (String, Bool) -> Void,
                 onOpenDuplicate: @escaping (BrowserTab, String) -> Void,
                                  onShareFile: @escaping (URL) -> Void,
                                  onBlockPopup: @escaping (String) -> Void) {
        if let coord = coordinators[tab.id] {
            coord.updateCallbacks(
                tab: tab,
                onPageChange: onPageChange,
                onOpenInGroup: onOpenInGroup,
                onOpenOutside: onOpenOutside,
                onOpenDuplicate: onOpenDuplicate,
                onShareFile: onShareFile,
                onBlockPopup: onBlockPopup
            )
        }
    }

    /// v0.2.16/v0.2.17: Áp ngay danh sách chặn cục bộ xuống mọi WKWebView đang sống và cập nhật script `.atDocumentStart` cho các lần tải/F5 sau.
    func syncCustomBlockRules(for store: BrowserStore) {
        let js = store.buildCustomCosmeticScript()
        let hasRules = !store.blockedAdDomains.isEmpty || !store.blockedMediaPatterns.isEmpty
        for (_, wv) in entries {
            wv.evaluateJavaScript(js, completionHandler: nil)
            let ucc = wv.configuration.userContentController
            let kept = ucc.userScripts.filter { !$0.source.contains("minicc-custom-adblock") }
            ucc.removeAllUserScripts()
            for s in kept {
                ucc.addUserScript(s)
            }
            if hasRules {
                ucc.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            }
        }
    }

        /// v0.2.10: Đồng bộ tức thời công tắc Auto-PiP xuống mọi WKWebView đang sống (cả main frame lẫn frame video gần nhất).
    func syncAutoPiP(enabled: Bool) {
        PiPLogger.shared.log("syncAutoPiP", detail: "enabled=\(enabled)")
        let js = "window.__miniccAutoPiP = \(enabled ? "true" : "false");"
        for (tabID, wv) in entries {
            wv.evaluateJavaScript(js, completionHandler: nil)
            if let frame = videoFrames[tabID] {
                wv.evaluateJavaScript(js, in: frame, in: .page, completionHandler: nil)
            }
        }
    }

    func recordVideoFrame(_ frame: WKFrameInfo, for tabID: UUID, reason: String = "scan") {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if reason == "play" || self.videoFrames[tabID] == nil {
                self.videoFrames[tabID] = frame
                let fType = frame.isMainFrame ? "main" : "iframe"
                PiPLogger.shared.log("frameReady", tabID: tabID, detail: "frame=\(fType) reason=\(reason)")
            }
        }
    }

    func clearNavigationState(for tabID: UUID) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.videoFrames.removeValue(forKey: tabID)
            if self.activePiPTabID == tabID {
                self.activePiPTabID = nil
            }
        }
    }

    func setPiPActive(_ active: Bool, for tabID: UUID) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if active {
                self.activePiPTabID = tabID
            } else if self.activePiPTabID == tabID {
                self.activePiPTabID = nil
            }
        }
    }

    func emitDiagnostic(_ message: String, for tabID: UUID) {
        let now = Date()
        if let last = lastDiagAt[tabID], now.timeIntervalSince(last) < 2.0 { return }
        lastDiagAt[tabID] = now
        DispatchQueue.main.async { [weak self] in
            self?.onPiPDiagnostic?(message)
        }
    }

    /// v0.2.10: Nút bật PiP 1 chạm từ app — ưu tiên nhắm vào frame chứa video đang phát gần nhất (kể cả iframe).
    func triggerPiP(for tabID: UUID) {
        guard let wv = entries[tabID] else {
            PiPLogger.shared.log("trigger_no_wv", tabID: tabID)
            onPiPDiagnostic?("Tab này chưa tải trang web")
            return
        }
        let hasFrame = (videoFrames[tabID] != nil)
        PiPLogger.shared.log("triggerPiP", tabID: tabID, detail: "hasFrame=\(hasFrame)")
        let js = "typeof window.__miniccTryPiP === 'function' ? window.__miniccTryPiP() : 'missing';"
        if let frame = videoFrames[tabID] {
            wv.evaluateJavaScript(js, in: frame, in: .page) { [weak self] result in
                if case .failure = result {
                    PiPLogger.shared.log("trigger_fallback_main", tabID: tabID)
                    wv.evaluateJavaScript(js, completionHandler: nil)
                    self?.emitDiagnostic("Đang thử bật PiP ở khung chính…", for: tabID)
                }
            }
        } else {
            wv.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    func remove(tabID: UUID) {
        lruOrder.removeAll { $0 == tabID }
        coordinators[tabID]?.invalidateObservers()
        if let wv = entries.removeValue(forKey: tabID) {
            wv.stopLoading()
            wv.configuration.userContentController.removeScriptMessageHandler(forName: BridgeManager.handlerName)
            wv.configuration.userContentController.removeScriptMessageHandler(forName: PiPMessageHandler.handlerName)
            wv.navigationDelegate = nil
            wv.uiDelegate = nil
            wv.removeFromSuperview()
        }
        bridges.removeValue(forKey: tabID)
        pipHandlers.removeValue(forKey: tabID)
        coordinators.removeValue(forKey: tabID)
        appliedModes.removeValue(forKey: tabID)
        videoFrames.removeValue(forKey: tabID)
        lastDiagAt.removeValue(forKey: tabID)
        if activePiPTabID == tabID {
            activePiPTabID = nil
        }
    }

    private func touch(_ id: UUID) {
        lruOrder.removeAll { $0 == id }
        lruOrder.append(id)
    }

    private func evictIfNeeded(excluding activeID: UUID) {
        while lruOrder.count > Self.maxLiveWebViews {
            guard let victim = lruOrder.first(where: { $0 != activeID && $0 != activePiPTabID }) else { break }
            remove(tabID: victim)
        }
    }
}

final class WebController: ObservableObject {
    weak var webView: WKWebView?
    weak var poolRef: WebViewPool?
    var activeTabID: UUID?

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
        lastHTTPStatus = nil
        lastErrorText = nil
        redirectChain = []
        lastLoadDuration = nil
        lastNavStartAt = Date()
        startStallTimer()
    }

    func startStallTimer() {
        stallWorkItem?.cancel()
        isStalledWaitingResponse = false
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.isLoadingPage, self.lastHTTPStatus == nil else { return }
            self.isStalledWaitingResponse = true
        }
        stallWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
    }

    func cancelStallTimer() {
        stallWorkItem?.cancel()
        stallWorkItem = nil
        if isStalledWaitingResponse {
            isStalledWaitingResponse = false
        }
    }

    func diagnoseVideoLatency(completion: @escaping (String) -> Void) {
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
        session.dataTask(with: req) { _, resp, err in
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
                completion(result)
            }
        }.resume()
    }

    /// CHỈ cập nhật @Published khi giá trị thực sự thay đổi và luôn chạy async để cắt đứt vòng lặp render SwiftUI.
    func attachIfNeeded(webView: WKWebView, tabID: UUID, mode: AdBlockMode) {
        let alreadyAttached = (self.webView === webView && self.activeTabID == tabID)
        self.webView = webView
        self.activeTabID = tabID

        let nextBack = webView.canGoBack
        let nextForward = webView.canGoForward
        if alreadyAttached && self.currentMode == mode && self.canGoBack == nextBack && self.canGoForward == nextForward {
            return
        }

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.currentMode != mode { self.currentMode = mode }
            if self.canGoBack != nextBack { self.canGoBack = nextBack }
            if self.canGoForward != nextForward { self.canGoForward = nextForward }
        }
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
        webView?.evaluateJavaScript(js) { [weak self] result, _ in
            if let list = result as? [String] {
                let lowerPatterns = blockedPatterns.map { $0.lowercased() }.filter { !$0.isEmpty }
                let filtered = lowerPatterns.isEmpty ? list : list.filter { url in
                    let lower = url.lowercased()
                    return !lowerPatterns.contains { lower.contains($0) }
                }
                DispatchQueue.main.async {
                    if self?.detectedMediaURLs != filtered {
                        self?.detectedMediaURLs = filtered
                    }
                }
            }
        }
    }
}

final class TabWebCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    var tab: BrowserTab
    weak var bridge: BridgeManager?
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
        handleNavigationError(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleNavigationError(error)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let ctrl = self.controller, ctrl.activeTabID == self.tab.id else { return }
            ctrl.cancelStallTimer()
        }
        if let pool = controller?.poolRef {
            pool.clearNavigationState(for: tab.id)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        controller?.poolRef?.clearNavigationState(for: tab.id)
        webView.reload()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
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

        if let url = webView.url {
            bridge?.injectExtensionsIfNeeded(into: webView, for: url)
        }
    }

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
            DispatchQueue.main.async { [weak self] in
                self?.controller?.onAuthPopup?(popup)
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
                DispatchQueue.main.async { [weak self] in
                    self?.onBlockPopup(blockedURL)
                }
                return nil
            }
        }

        onOpenInGroup(tab, url.absoluteString, true)
        return nil
    }

    func webViewDidClose(_ webView: WKWebView) {
        DispatchQueue.main.async { [weak self] in
            self?.controller?.onAuthPopup?(nil)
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

        webView.evaluateJavaScript("window.__miniccLastImageURL || ''") { [weak self] result, _ in
            let rawImg = (result as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let validImageURL: String? = (rawImg.hasPrefix("http://") || rawImg.hasPrefix("https://")) ? rawImg : nil

            // Ảnh đứng riêng (không bọc trong link) — chỉ thay menu nếu bắt được link ảnh http(s) hợp lệ
            guard let linkURL = linkURL else {
                guard let imgStr = validImageURL, let self = self else {
                    completionHandler(nil)
                    return
                }
                let config = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                    guard let self = self else { return nil }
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
            let config = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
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
                                    self.controller?.poolRef?.syncCustomBlockRules(for: store)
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

struct WebViewHost: UIViewRepresentable {
    let tab: BrowserTab
    let adBlockMode: AdBlockMode
    let searchEngine: SearchEngine
    @ObservedObject var store: BrowserStore
    @ObservedObject var controller: WebController
    @ObservedObject var pool: WebViewPool
    var onPageChange: (UUID, String, String) -> Void
    var onOpenInGroup: (BrowserTab, String, Bool) -> Void
    var onOpenOutside: (String, Bool) -> Void
    var onOpenDuplicate: (BrowserTab, String) -> Void
    var onShareFile: (URL) -> Void
    var onBlockPopup: (String) -> Void

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .systemBackground
        mountWebView(into: container)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if controller.activeTabID != tab.id || uiView.subviews.isEmpty {
            mountWebView(into: uiView)
        } else {
            pool.updateCallbacksIfMounted(
                tab: tab,
                onPageChange: onPageChange,
                onOpenInGroup: onOpenInGroup,
                onOpenOutside: onOpenOutside,
                onOpenDuplicate: onOpenDuplicate,
                onShareFile: onShareFile,
                onBlockPopup: onBlockPopup
            )
            if controller.currentMode != adBlockMode {
                pool.setAppliedMode(tabID: tab.id, mode: adBlockMode)
                controller.applyAdBlock(mode: adBlockMode)
            }
        }
    }

    private func mountWebView(into container: UIView) {
        controller.poolRef = pool
        let wv = pool.webView(
            for: tab,
            adBlockMode: adBlockMode,
            searchEngine: searchEngine,
            store: store,
            controller: controller,
            onPageChange: onPageChange,
            onOpenInGroup: onOpenInGroup,
            onOpenOutside: onOpenOutside,
                onOpenDuplicate: onOpenDuplicate,
            onShareFile: onShareFile,
            onBlockPopup: onBlockPopup
        )
        if wv.superview !== container {
            container.subviews.forEach { $0.removeFromSuperview() }
            wv.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(wv)
            NSLayoutConstraint.activate([
                wv.topAnchor.constraint(equalTo: container.topAnchor),
                wv.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                wv.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                wv.trailingAnchor.constraint(equalTo: container.trailingAnchor)
            ])
        }
    }
}