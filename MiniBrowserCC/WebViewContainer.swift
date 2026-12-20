// MiniCC v0.2.5 — WebViewContainer.swift (patched on top of 45eb0c3)
// Changelog:
// - D3: Add "Mở bản sao" action in link long-press context menu (bypassDedup).
// - D5 (F-07): Expose `WebViewPool.liveTabIDs` so manual dedup preserves live WKWebView/PiP tabs.
// - v0.2.8 (Auto-PiP & Fullscreen): Enable `isElementFullscreenEnabled`, inject toggleable `forMainFrameOnly: false` WKUserScript listening for `webkitpresentationmodechanged` -> `'fullscreen'` to switch to PiP when supported, and add `WebViewPool.syncAutoPiP(enabled:)`.
// - v0.2.9 (PiP Handler, Diagnostics & Protection): Add `PiPMessageHandler` (`miniccPiP`, properly removed on close) so iframes & reloaded pages query live `autoPiPOnFullscreen` state without `removeAllUserScripts()`; track single `activePiPTabID` (cleared on `didCommit`, protected in `evictIfNeeded` and adblock reload); add `triggerPiP(for:)` targeting last video `WKFrameInfo`; activate `AVAudioSession(.playback)` only during PiP; honor `elementFullscreenEnabled` setting.
// - BUG-01: Add `hasLiveWebView(for:)` and `loadIfExists(tabID:urlString:)` so navigating from Home never hijacks another tab's WKWebView.
// - v0.2.6 (Image Search): Track long-pressed `<img>` URL via lightweight JS and add 1-level "Tìm ảnh bằng…" submenu (Yandex Images / Bing Visual Search).

import SwiftUI
import WebKit
import AVFoundation

final class PiPMessageHandler: NSObject, WKScriptMessageHandler {
    static let handlerName = "miniccPiP"
    let tabID: UUID
    weak var pool: WebViewPool?
    weak var store: BrowserStore?
    weak var webView: WKWebView?

    init(tabID: UUID, pool: WebViewPool, store: BrowserStore) {
        self.tabID = tabID
        self.pool = pool
        self.store = store
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }
        switch type {
        case "queryState":
            let enabled = store?.autoPiPOnFullscreen ?? false
            let js = "window.__miniccAutoPiP = \(enabled ? "true" : "false");"
            message.webView?.evaluateJavaScript(js, in: message.frameInfo, in: .page, completionHandler: nil)
        case "frameReady":
            if let hasVideo = body["hasVideo"] as? Bool, hasVideo {
                pool?.recordVideoFrame(message.frameInfo, for: tabID)
            }
        case "pipState":
            let active = (body["active"] as? Bool) ?? false
            pool?.setPiPActive(active, for: tabID)
        case "diag":
            if let msg = body["message"] as? String, !msg.isEmpty {
                pool?.emitDiagnostic(msg, for: tabID)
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
        config.preferences.isElementFullscreenEnabled = store.elementFullscreenEnabled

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
            var lastDiagTs = 0;
            function post(obj) {
                try {
                    window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.miniccPiP && window.webkit.messageHandlers.miniccPiP.postMessage(obj);
                } catch (_) {}
            }
            function diag(msg) {
                var now = Date.now();
                if (now - lastDiagTs < 2000) return;
                lastDiagTs = now;
                post({ type: 'diag', message: msg });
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
                if (!video) { if (fromManual) diag('Không tìm thấy video trong khung này'); return false; }
                try {
                    if (typeof video.webkitSupportsPresentationMode !== 'function' ||
                        !video.webkitSupportsPresentationMode('picture-in-picture')) {
                        if (fromManual) diag('Web/video này không hỗ trợ PiP');
                        return false;
                    }
                    video.webkitSetPresentationMode('picture-in-picture');
                    if (video.webkitPresentationMode === 'picture-in-picture') {
                        if (fromManual) diag('Đã bật PiP');
                        return true;
                    }
                    return false;
                } catch (e) {
                    if (fromManual) diag('iOS từ chối bật PiP');
                    return false;
                }
            }
            window.__miniccTryPiP = function() {
                var v = pickBestVideo();
                attemptPiP(v, true);
            };
            function bindVideo(video) {
                if (!video || video.__miniccPiPBound) return;
                video.__miniccPiPBound = true;
                post({ type: 'frameReady', hasVideo: true });
                video.addEventListener('webkitpresentationmodechanged', function() {
                    try {
                        var mode = video.webkitPresentationMode;
                        post({ type: 'pipState', active: mode === 'picture-in-picture' });
                        if (mode === 'fullscreen' && window.__miniccAutoPiP) {
                            if (attemptPiP(video, false)) return;
                            setTimeout(function() {
                                if (window.__miniccAutoPiP && video.webkitPresentationMode === 'fullscreen') {
                                    if (!attemptPiP(video, false)) {
                                        setTimeout(function() {
                                            if (window.__miniccAutoPiP && video.webkitPresentationMode === 'fullscreen') {
                                                if (!attemptPiP(video, false)) {
                                                    diag('iOS không cho tự chuyển PiP từ toàn màn hình');
                                                }
                                            }
                                        }, 500);
                                    }
                                }
                            }, 400);
                        }
                    } catch (_) {}
                }, { passive: true });
            }
            function scan() {
                try {
                    var list = document.querySelectorAll('video');
                    if (list.length > 0) post({ type: 'frameReady', hasVideo: true });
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

    /// v0.2.9: Đồng bộ tức thời công tắc Auto-PiP xuống mọi WKWebView đang sống (cả main frame lẫn frame video gần nhất).
    func syncAutoPiP(enabled: Bool) {
        let js = "window.__miniccAutoPiP = \(enabled ? "true" : "false");"
        for (tabID, wv) in entries {
            wv.evaluateJavaScript(js, completionHandler: nil)
            if let frame = videoFrames[tabID] {
                wv.evaluateJavaScript(js, in: frame, in: .page, completionHandler: nil)
            }
        }
    }

    func recordVideoFrame(_ frame: WKFrameInfo, for tabID: UUID) {
        DispatchQueue.main.async { [weak self] in
            self?.videoFrames[tabID] = frame
        }
    }

    func clearNavigationState(for tabID: UUID) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.videoFrames.removeValue(forKey: tabID)
            if self.activePiPTabID == tabID {
                self.activePiPTabID = nil
                self.updateAudioSession(active: false)
            }
        }
    }

    func setPiPActive(_ active: Bool, for tabID: UUID) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if active {
                self.activePiPTabID = tabID
                self.updateAudioSession(active: true)
            } else if self.activePiPTabID == tabID {
                self.activePiPTabID = nil
                self.updateAudioSession(active: false)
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

    /// v0.2.9: Nút bật PiP 1 chạm từ app — ưu tiên nhắm vào frame chứa video gần nhất (kể cả iframe).
    func triggerPiP(for tabID: UUID) {
        guard let wv = entries[tabID] else {
            onPiPDiagnostic?("Tab này chưa tải trang web")
            return
        }
        let js = "typeof window.__miniccTryPiP === 'function' ? window.__miniccTryPiP() : null;"
        if let frame = videoFrames[tabID] {
            wv.evaluateJavaScript(js, in: frame, in: .page) { [weak self] result in
                if case .failure = result {
                    wv.evaluateJavaScript(js, completionHandler: nil)
                    self?.emitDiagnostic("Đang thử bật PiP ở khung chính…", for: tabID)
                }
            }
        } else {
            wv.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func updateAudioSession(active: Bool) {
        let session = AVAudioSession.sharedInstance()
        if active {
            try? session.setCategory(.playback, mode: .moviePlayback, options: [])
            try? session.setActive(true, options: [])
        } else {
            try? session.setActive(false, options: [.notifyOthersOnDeactivation])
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
            updateAudioSession(active: false)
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
