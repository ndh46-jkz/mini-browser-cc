// MiniCC — WebViewPool.swift (split from WebViewContainer.swift; PiPLogger removed)
import Foundation
import UIKit
import WebKit
import Combine

// Only the URL menu watches video presence, independently of playback telemetry.
final class ToolbarVideoAvailability: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()

    func refresh() {
        // Eviction can occur during WebViewHost's updateUIView.
        DispatchQueue.main.async { [weak self] in self?.objectWillChange.send() }
    }
}

/// LRU pool giữ tối đa 3 WKWebView sống trong RAM để xem PiP không bị ngắt khi đổi qua lại giữa 2-3 tab.
final class WebViewPool: ObservableObject {
    static let maxLiveWebViews = 3
    weak var quickStage: UIView?
    @Published private(set) var quickTarget: UUID?
    private var quickGeneration = UUID()
    // nil means the main frame, so keep selection separate from frame identity.
    private var quickFrame: WKFrameInfo?
    private var quickPlaying = false
    private var quickIndex = 0
    private struct CandidateFrame {
        let document: String
        let frame: WKFrameInfo
        let score: Int
    }
    private var quickCandidates = [UUID: [CandidateFrame]]()
    private var quickTimer: DispatchWorkItem?
    private var quickCreated = false

    func startQuick(_ raw: String, store: BrowserStore, controller: WebController) {
        guard let stage = quickStage, stage.window != nil, let reader = store.presentedTabID,
              MediaDiscovery.httpURL(raw) != nil, !store.interceptCheckedOpen(raw) else { return }
        cancelQuick()
        touch(reader)
        let tab = store.openNewTab(urlString: raw, title: "QuickPiP", activate: false,
                                   liveTabIDs: liveTabIDs, activePiPTabID: activePiPTabID)
        guard tab.id != reader, tab.id != activePiPTabID else {
            onPiPDiagnostic?("Nguồn đã mở. Bật PiP trực tiếp trên tab này."); return
        }
        guard tab.exactResourceURL == ExactResourceURL(raw),
              entries[tab.id]?.url.map({ ExactResourceURL($0.absoluteString) == tab.exactResourceURL }) ?? true else {
            onPiPDiagnostic?("Tab trùng có URL khác. Hãy chọn lại đúng nguồn."); return
        }
        quickTarget = tab.id
        quickCreated = entries[tab.id] == nil
        let generation = UUID()
        quickGeneration = generation
        let view = webView(for: tab, adBlockMode: store.adBlockMode, searchEngine: store.searchEngine,
                           store: store, controller: controller,
                           onPageChange: { [weak store] id, url, title in
                               _ = store?.updateMetadata(tabID: id, url: url, title: title)
                           }, onOpenInGroup: { _,_,_ in }, onOpenOutside: { _,_ in },
                           onOpenDuplicate: { _,_ in }, onShareFile: { _ in }, onBlockPopup: { _ in })
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = stage.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        stage.addSubview(view)
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, self.quickGeneration == generation else { return }
            self.cancelQuick()
            self.onPiPDiagnostic?("Không bật được PiP. Mở tab nguồn để phát thủ công.")
        }
        quickTimer = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: deadline)
        pollQuick(tab.id, generation, store)
    }

    private func pollQuick(_ id: UUID, _ generation: UUID, _ store: BrowserStore) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak store] in
            guard let self, self.quickGeneration == generation, let store, let view = self.entries[id] else { return }
            guard store.presentedTabID != id, view.window != nil, !store.pendingDeletedIDs.contains(id) else {
                self.cancelQuick(keepView: store.presentedTabID == id); return
            }
            guard view.url != nil else {
                self.pollQuick(id, generation, store); return
            }
            let candidates = (self.quickCandidates[id] ?? []).filter { $0.frame.webView === view }
            var frames: [WKFrameInfo?] = candidates.map { $0.frame.isMainFrame ? nil : $0.frame }
            if !frames.contains(where: { $0 == nil }) { frames.append(nil) }
            let frame = self.quickPlaying ? self.quickFrame : frames[self.quickIndex % frames.count]
            self.quickFrame = frame
            let epoch = self.navigationEpoch(for: id)
            MediaDiscovery.read(in: view, mode: "quick", frame: frame, token: generation.uuidString,
                                blockedPatterns: store.blockedMediaPatterns) { [weak self, weak store] result in
                guard let self, self.quickGeneration == generation, let store else { return }
                if self.navigationEpoch(for: id) == epoch, case .success(let response) = result, let code = response as? String {
                    if code == "play" || code == "sent" { self.quickPlaying = true }
                    if code == "changed" || code == "denied" {
                        MediaDiscovery.read(in: view, mode: "stopQuick", frame: frame, token: generation.uuidString) { _ in }
                        self.quickPlaying = false
                        self.quickIndex += 1
                    } else if code == "wait" && !self.quickPlaying {
                        self.quickIndex += 1
                    }
                } else {
                    self.quickPlaying = false
                    self.quickIndex += 1
                }
                self.pollQuick(id, generation, store)
            }
        }
    }

    func cancelQuick(keepView: Bool = false) {
        guard let id = quickTarget else { return }
        quickTimer?.cancel()
        quickTimer = nil
        let generation = quickGeneration
        quickGeneration = UUID()
        quickTarget = nil
        if let view = entries[id], activePiPTabID != id {
            MediaDiscovery.read(in: view, mode: "stopQuick", frame: quickFrame, token: generation.uuidString) { _ in }
            if !keepView && view.superview === quickStage {
                view.removeFromSuperview()
                if quickCreated { remove(tabID: id) }
            }
        }
        quickFrame = nil
        quickIndex = 0
        quickPlaying = false
    }

    func shedBackground(except reader: UUID?) {
        cancelQuick(keepView: reader == quickTarget)
        for id in Array(entries.keys) where id != reader && id != activePiPTabID { remove(tabID: id) }
    }

    private var entries: [UUID: WKWebView] = [:]
    private var bridges: [UUID: BridgeManager] = [:]
    private var pipHandlers: [UUID: PiPMessageHandler] = [:]
    private var coordinators: [UUID: TabWebCoordinator] = [:]
    private var lruOrder: [UUID] = []
    private var pendingInitialLoads: [UUID: PendingInitialLoad] = [:]
    private var initialLoads: [UUID: () -> Void] = [:]
    private struct RuleRequest {
        let mode: AdBlockMode
        let id = UUID()
    }
    private var appliedModes: [UUID: AdBlockMode] = [:]
    private var ruleRequests: [UUID: RuleRequest] = [:]
    private var failedModes: [UUID: AdBlockMode] = [:]
    private var videoFrames: [UUID: WKFrameInfo] = [:]
    let videoAvailability = ToolbarVideoAvailability()
    private var lastDiagAt: [UUID: Date] = [:]
    private var pipOwnership = PiPOwnership()
    @Published private(set) var activePiPTabID: UUID? = nil
    @Published private(set) var extensionTrustRequests: [UUID: ExtensionDocument] = [:]

    func approveExtension(_ document: ExtensionDocument, tabID: UUID) {
        guard bridges[tabID]?.approve(document) == true else { return }
        for bridge in bridges.values {
            bridge.applyTrust(for: document.origin)
        }
    }

    var onCopyLink: (() -> Void)?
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

    private func isBlank(_ webView: WKWebView) -> Bool {
        guard let raw = webView.url?.absoluteString else { return true }
        return raw.isEmpty || raw == "about:blank"
    }

    private func isRulesReady(for tabID: UUID, mode: AdBlockMode) -> Bool {
        ruleRequests[tabID] == nil && (appliedModes[tabID] == mode || failedModes[tabID] == mode)
    }

    private func runPendingInitialLoad(tabID: UUID,
                                       wv: WKWebView,
                                       coord: TabWebCoordinator?,
                                       store: BrowserStore,
                                       searchEngine: SearchEngine,
                                       rulesReady: Bool) {
        // An obsolete callback must not clear a replacement view's pending load.
        guard entries[tabID] === wv else { return }
        guard let current = store.tabForRendering(tabID) else {
            pendingInitialLoads.removeValue(forKey: tabID)
            initialLoads.removeValue(forKey: tabID)
            return
        }
        let hasRestore = store.hasRestoredPage(for: current.id, url: current.urlString)
        let pending = pendingInitialLoads[tabID] ?? (
            hasRestore
                ? PendingInitialLoad(tabID: tabID, expectedURL: current.urlString, newChild: false, restoreIntent: true)
                : nil
        )
        let decision = InitialLoadPlanner.decide(
            pending: pending,
            currentURL: current.urlString,
            isHome: current.isHome,
            isPendingDeleted: store.pendingDeletedIDs.contains(tabID),
            isPresented: store.presentedTabID == current.id || quickTarget == current.id,
            isLoading: wv.isLoading,
            isBlank: isBlank(wv),
            rulesReady: rulesReady,
            hasRestoredPage: hasRestore
        )
        switch decision {
        case .waitForForeground, .waitForRules:
            if let pending { pendingInitialLoads[tabID] = pending }
            return
        case .skip:
            _ = store.consumeVaultOpening(current.id, url: current.urlString)
            pendingInitialLoads.removeValue(forKey: tabID)
            initialLoads.removeValue(forKey: tabID)
            return
        case let .load(restoring, markInitialChild):
            pendingInitialLoads.removeValue(forKey: tabID)
            initialLoads.removeValue(forKey: tabID)
            let resolved = URLNormalizer.coerceInputToURL(current.urlString, engine: searchEngine)
            guard let url = URL(string: resolved) else { return }
            let request = URLRequest(url: url)
            let navigation: WKNavigation?
            let fromVault = store.consumeVaultOpening(current.id, url: current.urlString)
            if let coord, (restoring && store.takeRestoredPage(for: current.id, url: current.urlString) != nil) || fromVault {
                navigation = coord.load(request, in: wv, restoring: true)
            } else {
                navigation = wv.load(request)
            }
            if markInitialChild { coord?.initialChildNavigation = navigation }
        }
    }

    /// BUG-01: Load URL trực tiếp vào đúng WKWebView của tabID (tránh load nhầm vào tab cũ khi đi từ HomeView).
    func loadIfExists(tabID: UUID, urlString: String, explicitTransientNavigation: Bool = false) {
        guard let wv = entries[tabID], let url = URL(string: urlString) else { return }
        touch(tabID)
        // The initial callback reads the current store URL after rules are installed.
        guard pendingInitialLoads[tabID] == nil, initialLoads[tabID] == nil else { return }
        coordinators[tabID]?.load(URLRequest(url: url), in: wv, explicitTransientNavigation: explicitTransientNavigation)
    }

    func hasKnownVideo(for tabID: UUID) -> Bool {
        videoFrames[tabID] != nil
    }

    func hasProvisionalOverCurrentItem(for tabID: UUID) -> Bool {
        guard let view = entries[tabID] else { return false }
        return coordinators[tabID]?.hasProvisionalOverCurrentItem(view) == true
    }

    func cancelProvisional(for tabID: UUID) {
        guard let view = entries[tabID] else { return }
        coordinators[tabID]?.cancelProvisional(view)
    }

    func mountedWebView(for tabID: UUID) -> WKWebView? { entries[tabID] }

    func isAtInitialChildItem(for tabID: UUID) -> Bool {
        guard let view = entries[tabID] else { return false }
        return coordinators[tabID]?.isAtInitialChildItem(view) == true
    }

    func updateAdBlock(tabID: UUID, mode: AdBlockMode) {
        guard entries[tabID] != nil, ruleRequests[tabID]?.mode != mode, failedModes[tabID] != mode else { return }
        if ruleRequests[tabID] == nil, appliedModes[tabID] == mode {
            failedModes[tabID] = nil
            return
        }
        applyAdBlock(tabID: tabID, mode: mode, canRetry: true)
    }

    private func applyAdBlock(tabID: UUID, mode: AdBlockMode, canRetry: Bool) {
        guard let view = entries[tabID] else { return }
        let request = RuleRequest(mode: mode)
        ruleRequests[tabID] = request
        failedModes[tabID] = nil
        let metric = Diagnostics.shared.begin(operation: true)
        Diagnostics.shared.operationValue(.adBlockDesired, value: mode.diagnosticsLevel, unit: .count, operation: metric)
        AdBlockManager.shared.apply(mode: mode, to: view.configuration.userContentController, metric: metric) { [weak self, weak view] complete in
            Diagnostics.shared.end(.adBlockApply, metric)
            guard let self, let view, self.entries[tabID] === view,
                  self.ruleRequests[tabID]?.id == request.id else { return }
            if complete {
                self.appliedModes[tabID] = mode
                Diagnostics.shared.operationValue(.adBlockApplied, value: mode.diagnosticsLevel, unit: .count, operation: metric)
            } else {
                self.failedModes[tabID] = mode
                Diagnostics.shared.count(.adBlockFailure)
            }
            if let initial = self.initialLoads[tabID] {
                initial()
            } else if self.pendingInitialLoads[tabID] == nil,
                      complete, self.activePiPTabID != tabID,
                      let controller = self.coordinators[tabID]?.selectedController(for: view),
                      !controller.video.snapshot.playing {
                view.reload()
            }
            if !complete, canRetry {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    guard let self, self.ruleRequests[tabID]?.id == request.id else { return }
                    self.applyAdBlock(tabID: tabID, mode: mode, canRetry: false)
                }
            } else {
                self.ruleRequests[tabID] = nil
            }
        }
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
            Diagnostics.shared.count(.webViewHit)
            if let bridge = bridges[tab.id] {
                bridge.onShareFile = onShareFile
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
            if quickTarget != tab.id || store.presentedTabID == tab.id { controller.attachIfNeeded(webView: existing, tabID: tab.id, mode: adBlockMode) }
            updateAdBlock(tabID: tab.id, mode: adBlockMode)
            coordinators[tab.id]?.restoreAfterTermination(existing)
            if pendingInitialLoads[tab.id] != nil || store.hasRestoredPage(for: tab.id, url: tab.urlString) {
                let rulesReady = isRulesReady(for: tab.id, mode: adBlockMode)
                if !rulesReady && initialLoads[tab.id] == nil {
                    initialLoads[tab.id] = { [weak self, weak existing, weak store] in
                        guard let self, let existing, let store else { return }
                        self.runPendingInitialLoad(tabID: tab.id, wv: existing, coord: self.coordinators[tab.id],
                                                   store: store, searchEngine: searchEngine, rulesReady: true)
                    }
                }
                runPendingInitialLoad(tabID: tab.id, wv: existing, coord: coordinators[tab.id],
                                      store: store, searchEngine: searchEngine, rulesReady: rulesReady)
            } else {
                // A live page needs no initial navigation. Never carry its
                // exception into a later WebView eviction and cold reload.
                _ = store.consumeVaultOpening(tab.id, url: tab.urlString)
            }
            return existing
        }

        let timing = Diagnostics.shared.begin()
        defer { Diagnostics.shared.end(.webViewCreate, timing) }
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all

        let tabID = tab.id
        let bridge = BridgeManager(tabID: tabID)
        bridge.store = store
        bridge.onTrustRequest = { [weak self, weak bridge] request in
            guard let self, let bridge, self.bridges[tabID] === bridge else { return }
            if self.extensionTrustRequests[tabID] != request {
                self.extensionTrustRequests[tabID] = request
            }
        }
        bridge.onOpenExternal = { [weak self, weak store] url, newTab in
            guard let self, let store, store.activeTabID == tabID, store.presentedTabID == tabID,
                  let source = store.tab(withID: tabID), !source.isHome,
                  let sourceWebView = self.entries[tabID] else { return }
            guard !store.interceptCheckedOpen(url.absoluteString) else { return }
            if newTab {
                store.openChildTab(urlString: url.absoluteString, from: source, activate: true,
                                   liveTabIDs: self.liveTabIDs, activePiPTabID: self.activePiPTabID)
            } else {
                store.showSeenToastIfNeeded(for: url.absoluteString)
                sourceWebView.load(URLRequest(url: url))
            }
        }
        bridge.onShareFile = onShareFile
        config.userContentController.add(bridge, name: BridgeManager.handlerName)
        let imgTrackerScript = WKUserScript(source: WebViewScripts.imgTrackerJS, injectionTime: .atDocumentStart,
                                            forMainFrameOnly: false, in: TabWebCoordinator.imageWorld)
        config.userContentController.addUserScript(imgTrackerScript)
        if store.transientSession?.tab.id == tabID {
            let linkIntent = WKUserScript(source: WebViewScripts.transientLinkIntentJS, injectionTime: .atDocumentStart,
                                          forMainFrameOnly: true, in: TabWebCoordinator.imageWorld)
            config.userContentController.addUserScript(linkIntent)
        }

        // v0.2.17: Chèn CSS chặn cục bộ ngay từ .atDocumentStart để không thoáng hiện ~1s khi tải trang / F5
        if !store.blockedAdDomains.isEmpty || !store.blockedMediaPatterns.isEmpty {
            let customRuleJS = store.customCosmeticScript()
            let customRuleScript = WKUserScript(source: customRuleJS, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            config.userContentController.addUserScript(customRuleScript)
        }

        // v0.2.9: Handler PiP riêng (không removeAllUserScripts để giữ imgTrackerScript; gỡ sạch ở remove(tabID:))
        let pipHandler = PiPMessageHandler(tabID: tab.id, pool: self, store: store)
        config.userContentController.add(pipHandler, contentWorld: PiPMessageHandler.world, name: PiPMessageHandler.handlerName)
        let autoPiPScript = WKUserScript(source: WebViewScripts.autoPiPJS, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: PiPMessageHandler.world)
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
        config.userContentController.add(coord, contentWorld: TabWebCoordinator.imageWorld,
                                         name: TabWebCoordinator.imageGestureHandler)
        wv.navigationDelegate = coord
        wv.uiDelegate = coord
        coord.attachObservers(to: wv)
        bridge.webView = wv

        entries[tab.id] = wv
        Diagnostics.shared.quantity(.poolSize, UInt64(entries.count))
        Diagnostics.shared.configure([.webViews: UInt64(entries.count)])
        bridges[tab.id] = bridge
        pipHandlers[tab.id] = pipHandler
        coordinators[tab.id] = coord

        evictIfNeeded(excluding: tab.id)
        if quickTarget != tab.id || store.presentedTabID == tab.id { controller.attachIfNeeded(webView: wv, tabID: tab.id, mode: adBlockMode) }

        let newChild = store.consumeNewChild(tab.id)
        let hasRestore = store.hasRestoredPage(for: tab.id, url: tab.urlString)
        pendingInitialLoads[tabID] = PendingInitialLoad(
            tabID: tabID,
            expectedURL: tab.urlString,
            newChild: newChild && !hasRestore,
            restoreIntent: hasRestore
        )
        initialLoads[tabID] = { [weak self, weak wv, weak coord, weak store] in
            guard let self, let wv, let store else { return }
            self.runPendingInitialLoad(tabID: tabID, wv: wv, coord: coord, store: store,
                                       searchEngine: searchEngine, rulesReady: true)
        }
        updateAdBlock(tabID: tabID, mode: adBlockMode)
        return wv
    }

    func updateCallbacksIfMounted(tab: BrowserTab,
                                  onPageChange: @escaping (UUID, String, String) -> Void,
                                  onOpenInGroup: @escaping (BrowserTab, String, Bool) -> Void,
                                  onOpenOutside: @escaping (String, Bool) -> Void,
                 onOpenDuplicate: @escaping (BrowserTab, String) -> Void,
                                  onShareFile: @escaping (URL) -> Void,
                                  onBlockPopup: @escaping (String) -> Void) {
        bridges[tab.id]?.onShareFile = onShareFile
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
    private var lastSyncedCosmeticScript: String?

    func syncCustomBlockRules(for store: BrowserStore) {
        let js = store.customCosmeticScript()
        guard lastSyncedCosmeticScript != js else { return }
        lastSyncedCosmeticScript = js
        let hasRules = !store.blockedAdDomains.isEmpty || !store.blockedMediaPatterns.isEmpty
        for (id, wv) in entries {
            wv.evaluateJavaScript(js, completionHandler: nil)
            if let frame = mediaDiscoveryFrame(for: id, in: wv) {
                wv.evaluateJavaScript(js, in: frame, in: .page, completionHandler: nil)
            }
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
    func syncMediaPreferences(for store: BrowserStore) {
        let js = PiPMessageHandler.preferences(store)
        for (tabID, wv) in entries {
            wv.evaluateJavaScript(js, in: nil, in: PiPMessageHandler.world, completionHandler: nil)
            if let frame = videoFrames[tabID] {
                wv.evaluateJavaScript(js, in: frame, in: PiPMessageHandler.world, completionHandler: nil)
            }
        }
    }

    func recordVideoFrame(_ frame: WKFrameInfo, for tabID: UUID, reason: String = "scan", document: String? = nil, score: Int = 0) {
        if let document {
            var frames = quickCandidates[tabID] ?? []
            let prior = frames.first { $0.document == document }?.score ?? 0
            frames.removeAll { $0.document == document || ($0.frame.isMainFrame && frame.isMainFrame) }
            frames.append(CandidateFrame(document: document, frame: frame, score: max(score, prior)))
            quickCandidates[tabID] = Array(frames.sorted { $0.score > $1.score }.prefix(12))
        }
        let firstFrame = videoFrames[tabID] == nil
        if reason == "play" || firstFrame {
            videoFrames[tabID] = frame
        }
        if firstFrame { videoAvailability.refresh() }
    }

    func clearNavigationState(for tabID: UUID) {
        quickCandidates[tabID] = nil
        if videoFrames.removeValue(forKey: tabID) != nil { videoAvailability.refresh() }
        pipOwnership.clear(tabID: tabID)
        publishPiPOwner()
    }

    func mediaDiscoveryFrame(for tabID: UUID, in view: WKWebView) -> WKFrameInfo? {
        guard mountedWebView(for: tabID) === view, let frame = videoFrames[tabID], !frame.isMainFrame,
              frame.webView === view, let url = frame.request.url,
              MediaDiscovery.httpURL(url.absoluteString) != nil else { return nil }
        return frame
    }

    func directMediaType(for tabID: UUID, in view: WKWebView) -> String? {
        guard mountedWebView(for: tabID) === view else { return nil }
        return coordinators[tabID]?.directMediaType(in: view)
    }

    func watchToolSource(for tabID: UUID) -> (() -> Void)? {
        guard let view = entries[tabID] else { return nil }
        return coordinators[tabID]?.watchToolSource(in: view)
    }

    func toolDocument(for tabID: UUID, in view: WKWebView) -> (epoch: UUID, location: UUID, ready: Bool, mediaType: String?)? {
        guard entries[tabID] === view else { return nil }
        return coordinators[tabID]?.toolDocument(in: view)
    }

    func navigationEpoch(for tabID: UUID) -> UUID? { coordinators[tabID]?.pageEpoch.value }

    func beginPiPVerification() -> UInt64 { pipOwnership.beginVerification() }

    func acceptPiPOwner(_ source: PiPSource, request: UInt64) {
        pipOwnership.accept(source, request: request)
        publishPiPOwner()
    }

    func leavePiP(_ source: PiPSource) {
        pipOwnership.leave(source)
        publishPiPOwner()
    }

    private func publishPiPOwner() {
        let tabID = pipOwnership.source?.tabID
        if activePiPTabID != tabID {
            Diagnostics.shared.count(.pipOwnershipChange)
            Diagnostics.shared.configure([.pip: tabID == nil ? 0 : 1])
            let old = activePiPTabID
            activePiPTabID = tabID
            if let tabID, quickTarget == tabID { cancelQuick(keepView: true) }
            if let old, let previous = entries[old], previous.superview === quickStage {
                previous.removeFromSuperview()
                previous.pauseAllMediaPlayback()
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
        Diagnostics.shared.count(.pipRequest)
        guard let wv = entries[tabID] else {
            onPiPDiagnostic?("Tab này chưa tải trang web")
            return
        }
        let js = "typeof window.__miniccTryPiP === 'function' ? window.__miniccTryPiP() : 'missing';"
        let epoch = coordinators[tabID]?.pageEpoch.value
        if let frame = videoFrames[tabID] {
            wv.evaluateJavaScript(js, in: frame, in: PiPMessageHandler.world) { [weak self, weak wv] result in
                if case .failure = result, let self, let wv, self.entries[tabID] === wv,
                   self.coordinators[tabID]?.pageEpoch.value == epoch {
                    wv.evaluateJavaScript(js, in: nil, in: PiPMessageHandler.world, completionHandler: nil)
                    self.emitDiagnostic("Đang thử bật PiP ở khung chính…", for: tabID)
                }
            }
        } else {
            wv.evaluateJavaScript(js, in: nil, in: PiPMessageHandler.world, completionHandler: nil)
        }
    }

    func remove(tabID: UUID) {
        if quickTarget == tabID { cancelQuick(keepView: true) }
        lruOrder.removeAll { $0 == tabID }
        coordinators[tabID]?.invalidateObservers()
        if let bridge = bridges.removeValue(forKey: tabID) {
            bridge.invalidateDocument()
            bridge.webView = nil
        }
        // Most batch closes never mounted a WebView. Avoid queuing an empty
        // main-thread callback for each tab. Keep deferred publication on eviction.
        if extensionTrustRequests[tabID] != nil {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.bridges[tabID] == nil,
                      self.extensionTrustRequests[tabID] != nil else { return }
                self.extensionTrustRequests.removeValue(forKey: tabID)
            }
        }
        if let wv = entries.removeValue(forKey: tabID) {
            Diagnostics.shared.count(.webViewRemove)
            Diagnostics.shared.quantity(.poolSize, UInt64(entries.count))
            Diagnostics.shared.configure([.webViews: UInt64(entries.count)])
            wv.stopLoading()
            wv.configuration.userContentController.removeScriptMessageHandler(forName: BridgeManager.handlerName)
            wv.configuration.userContentController.removeScriptMessageHandler(forName: PiPMessageHandler.handlerName, contentWorld: PiPMessageHandler.world)
            wv.configuration.userContentController.removeScriptMessageHandler(
                forName: TabWebCoordinator.imageGestureHandler, contentWorld: TabWebCoordinator.imageWorld)
            wv.navigationDelegate = nil
            wv.uiDelegate = nil
            wv.removeFromSuperview()
        }
        pipHandlers.removeValue(forKey: tabID)
        coordinators.removeValue(forKey: tabID)
        appliedModes.removeValue(forKey: tabID)
        ruleRequests.removeValue(forKey: tabID)
        failedModes.removeValue(forKey: tabID)
        quickCandidates[tabID] = nil
        if videoFrames.removeValue(forKey: tabID) != nil { videoAvailability.refresh() }
        lastDiagAt.removeValue(forKey: tabID)
        pendingInitialLoads.removeValue(forKey: tabID)
        initialLoads.removeValue(forKey: tabID)
        pipOwnership.clear(tabID: tabID)
        publishPiPOwner()
    }

    private func touch(_ id: UUID) {
        lruOrder.removeAll { $0 == id }
        lruOrder.append(id)
    }

    private func evictIfNeeded(excluding activeID: UUID) {
        while lruOrder.count > Self.maxLiveWebViews {
            guard let victim = lruOrder.first(where: { $0 != activeID && $0 != activePiPTabID }) else { break }
            Diagnostics.shared.count(.webViewEvict)
            remove(tabID: victim)
        }
    }
}
