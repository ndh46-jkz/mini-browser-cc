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
// - BUG-01: Add `hasLiveWebView(for:)` and `loadIfExists(tabID:urlString:)` so navigating from Home never hijacks another tab's WKWebView.
// - v0.2.6 (Image Search): Track long-pressed `<img>` URL via lightweight JS and add 1-level "Tìm ảnh bằng…" submenu (Yandex Images / Bing Visual Search).

import SwiftUI
import WebKit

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
                video.addEventListener('play', function() {
                    video.__miniccWasPlaying = true;
                    post({ type: 'frameReady', hasVideo: true, reason: 'play' });
                    logEv('play', 'mode=' + (video.webkitPresentationMode || 'inline'));
                }, { passive: true });
                video.addEventListener('playing', function() {
                    video.__miniccWasPlaying = true;
                }, { passive: true });
                video.addEventListener('pause', function() {
                    if (video.webkitPresentationMode === 'inline') {
                        video.__miniccWasPlaying = false;
                    }
                    logEv('pause', 'mode=' + (video.webkitPresentationMode || 'inline'));
                }, { passive: true });
                video.addEventListener('ended', function() {
                    video.__miniccWasPlaying = false;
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

    func scanMedia() {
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
                DispatchQueue.main.async {
                    if self?.detectedMediaURLs != list {
                        self?.detectedMediaURLs = list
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

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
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
            let nextBack = webView.canGoBack
            let nextForward = webView.canGoForward
            if ctrl.canGoBack != nextBack { ctrl.canGoBack = nextBack }
            if ctrl.canGoForward != nextForward { ctrl.canGoForward = nextForward }
            if bridge?.store?.showMediaFloatingButton == true {
                ctrl.scanMedia()
            }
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

    /// Chặn popup quảng cáo khác tên miền kiểu Cốc Cốc; giữ nguyên link cùng tên miền (vd: XamVN "Mở bài gốc").
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil, let url = navigationAction.request.url else {
            return nil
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
