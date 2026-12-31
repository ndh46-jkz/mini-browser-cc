// MiniCC v0.2.5 — ContentView.swift (patched on top of 45eb0c3)
// Changelog:
// - D1 (F-02): Smart Back at page 1 of an adopted tab (`wasAdopted == true`) jumps back to parent WITHOUT closing it.
// - D3: Wire `onOpenDuplicate` from WebViewHost to `store.openChildTab(..., bypassDedup: true)`.
// - D4 (F-11): Blue toast for adoption with "Hoàn tác" button; neutral dark gray toast for duplicate jump.
// - D5 (F-07): Pass `webPool.liveTabIDs` into `store.removeDuplicateTabs(liveTabIDs:)`.
// - Rule #1/#2: Proactive dedup on open/URL input; clear adoption copy; fixed independent groupTag.
// - BUG-01: Load via `webPool.loadIfExists(tabID:urlString:)` in `navigateActiveTab` so navigating from Home never overwrites the previous tab's WebView.
// - v0.2.6 (TabsSheet): Default collapse all clusters except active parent; smooth staged tab close with non-timeout LIFO Undo bar, light haptic, and commit on dismiss/tab-switch/background.
// - v0.2.7 (Settings & Tier-2): Collapse `Đã check` in Settings into a NavigationLink (`CheckedListView`); add default-OFF toggle for minimal closed-link warning (`trackClosedHistory`); show soft `SeenLinkToast` on navigate (Open Tab > Đã check > Closed).
// - v0.2.8 (Banner, MRU & Auto-PiP): Enlarge the green `Đã check` banner & accent bar for visibility; add 2-phase Settings controls for post-close tab jump (`closeTabJumpMode`) and auto-PiP on native iOS fullscreen (`autoPiPOnFullscreen`).
// - v0.2.9 (PiP Controls & Diagnostics): Wire `webPool.onPiPDiagnostic` toast, pass `activePiPTabID` into `TabsSheet`, add 1-tap PiP button in URL contextMenu & Settings, and add `elementFullscreenEnabled` toggle.
// - v0.2.10 (Zero-URL PiP Dev Log): Add `PiPLogView` NavigationLink in SettingsSheet to inspect/copy/clear anonymous PiP diagnostic logs.
// - v0.2.12 (PiP Cleanup): Remove temporary `pipAudioSessionEnabled` A/B toggle from SettingsSheet.
// - v0.2.13 (Basecore Picker Fix, Safety & UI Polish): Fix double `.fileImporter` bug via `UIDocumentPickerViewController` sheet; guard `addressText` while typing; add confirmations for Clear All / Basecore unlink / empty API key wipe; allow Back from blank home child; distinguish adopted Smart Back icon; bookmark toggle; stack toasts; pass `liveTabIDs`/`activePiPTabID` into dedup; flush state on background.
// - v0.2.14 (PiP 2x, Standalone Parent Swipe & Media Sheet): Add 2-phase 1x/2x PiP speed Picker; enable swipeActions on standalone parent tabs in TabsSheet; open MediaListSheet from floating Media (N) button.
// - v0.3.0 (Modular File Split): Extract TabsSheet, BasecoreView, SettingsSheet, MediaListSheet, NetworkOverlayViews, AuthPopupSheet, URLStatusSheet, and BlacklistSettingsView into standalone .swift files (~950-line ContentView).
// - v0.2.17 (Bottom Pill, Media Quick Block, Gray Stall Dot, FB/Google OAuth Sheet): Move NetworkOverlayPillView to bottom-trailing near Media (N) as single-line dot + speed; gray URL dot on stall; quick-block action in MediaListSheet; present AuthPopupSheet for Google/Facebook OAuth.
// - v0.2.15 (Remove ×, Web Status UI, Network Pill & URL Close): Remove tab-row × button in TabsSheet; add flat 'Đóng' next to 'Đóng & Đã check' in URL contextMenu; add 2pt top progress bar on bottomBar, minimal URL status dot + popover, error/HTTP toast; add 3-phase ultra-compact NetworkOverlayPill + Chẩn đoán nhanh popover.
// - v0.2.16 (Local Blacklist UI): Add toggle (default OFF) for link contextMenu 'Chặn tên miền này' and BlacklistSettingsView for local ad domains & media path patterns.

import SwiftUI
import Combine
import WebKit
import UIKit
import UniformTypeIdentifiers

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct ToolbarSheetItem: Identifiable {
    enum Kind { case tabs, settings }
    let id = UUID()
    let kind: Kind
}

struct ToolbarSheetPresentation {
    private(set) var item: ToolbarSheetItem?
    private var dismissing: ToolbarSheetItem?

    var isActive: Bool { item != nil || dismissing != nil }

    mutating func present(_ item: ToolbarSheetItem) {
        guard !isActive else { return }
        self.item = item
    }

    mutating func dismiss() {
        guard let item else { return }
        dismissing = item
        self.item = nil
    }

    mutating func finishDismissal() -> ToolbarSheetItem? {
        let dismissed = dismissing ?? item
        dismissing = nil
        item = nil
        return dismissed
    }
}

struct ContentView: View {
    @EnvironmentObject var store: BrowserStore
    @StateObject private var webController = WebController()
    @StateObject private var shelfAction = ShelfShortcut()
    @StateObject private var webPool = WebViewPool()
    @State private var networkMonitor = NetworkMonitor()

    private struct ExtensionApproval: Identifiable {
        let tabID: UUID
        let document: ExtensionDocument
        var id: UUID { document.id }
    }

    @State private var extensionApproval: ExtensionApproval?

    @State private var addressDraftTabID: UUID?
    @State private var addressText: String = ""
    @State private var isURLEditing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var home: (id: UUID, intent: NativeHomeIntent, origin: UUID?)?
    @State private var focusHomeSearch = false
    @State private var focusBottomURL = false
    @State private var toolbarSheet = ToolbarSheetPresentation()
    @State private var tabsSelection: BrowserTab?
    @State private var tabsSheetTiming = SheetTiming()
    @State private var tabsContinuity = TabsSheetContinuity()

    private final class SheetTiming {
        var start: Diagnostics.Timing?
    }
    @State private var closeConfirmation: TabCloseConfirmation?
    @State private var showBasecore = false
    @State private var showMediaSheet = false
    @State private var authPopupWebView: WKWebView? = nil
    @State private var authOriginTabID: UUID?
    @State private var checkedPromptForDialog: CheckedOpenPrompt?
    private struct BackHistoryPresentation: Identifiable {
        let id = UUID()
        let context: ToolbarContext
        let entries: [HistoryEntry]
    }
    @State private var backHistory: BackHistoryPresentation?
    @State private var personalTools = PersonalToolsPresentation()

    // Toast "Đã check" 2s + nút bút chì ghi chú (gắn đúng entryID)
    @State private var editingCheckedEntryID: UUID?
    @State private var draftNote: String = ""

    @State private var shareFileURL: URL?
    @State private var blockedPopupURLs: [String] = []
    @State private var popupDismissWorkItem: DispatchWorkItem?
    @State private var groupPickerIntent: MetadataIntent?
    @State private var noteEditorIntent: MetadataIntent?
    @State private var quickNotice: (id: UUID, message: String)?
    @State private var quickNoticeWorkItem: DispatchWorkItem?
    @State private var statusToast: (id: UUID, message: String, isSevere: Bool, tabID: UUID?, url: String)?
    @State private var copyNoticeID: UUID?
    @State private var copyNoticeTask: Task<Void, Never>?
    @State private var statusToastWorkItem: DispatchWorkItem?
    @State private var showURLStatusSheet = false
    @State private var showNetworkPopover = false

    private var activeTabIsParentWithChildren: Bool {
        guard let active = store.presentedTab, active.groupRootID == nil else { return false }
        return store.hasChildren(active.id)
    }

    private var activeTabIsHome: Bool {
        home != nil || store.presentedTab?.isHome != false
    }

    private var homeMotion: Animation? {
        guard !reduceMotion, webPool.activePiPTabID == nil, !webController.video.snapshot.playing else { return nil }
        return .easeOut(duration: 0.20)
    }

    private var isSmartHomeFromHold: Bool {
        guard let tab = store.presentedTab, tab.isHome else { return false }
        return tab.isHomeFromHold == true && tab.prevTabID != nil
    }

    /// Smart Back vẫn thuộc browser và các tab Trang chủ cũ.
    private var isSmartBackActive: Bool {
        guard home == nil, let tab = store.presentedTab else { return false }
        if isSmartHomeFromHold { return true }
        guard !tab.isHome else { return false }
        guard store.smartBackParent(for: tab) != nil else { return false }
        return webPool.mountedWebView(for: tab.id)?.canGoBack != true
    }

    /// Ưu tiên URL thật trực tiếp từ WKWebView để menu thanh URL không dùng nhầm link cũ.
    private func currentLiveURL() -> String {
        if let tab = store.presentedTab, !tab.isHome, let live = webPool.mountedWebView(for: tab.id)?.url?.absoluteString, !live.isEmpty, live != "about:blank" {
            return live
        }
        return store.presentedTab?.urlString ?? URLNormalizer.homeURL
    }

    private func showQuickNotice(_ message: String) {
        quickNoticeWorkItem?.cancel()
        let id = UUID()
        quickNotice = (id, message)
        let work = DispatchWorkItem {
            if quickNotice?.id == id { quickNotice = nil }
        }
        quickNoticeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    private func showCopyNotice() {
        copyNoticeTask?.cancel()
        let id = UUID()
        copyNoticeID = id
        copyNoticeTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            if copyNoticeID == id { copyNoticeID = nil }
        }
    }

    private func clearStatusToast() {
        statusToastWorkItem?.cancel()
        statusToastWorkItem = nil
        statusToast = nil
    }

    private func showStatusToast(_ message: String, isSevere: Bool) {
        guard isSevere || statusToast?.isSevere != true else { return }
        statusToastWorkItem?.cancel()
        let id = UUID()
        let currentTab = store.presentedTabID
        let currentURL = URLNormalizer.normalize(currentLiveURL())
        statusToast = (id, message, isSevere, currentTab, currentURL)
        let delay: TimeInterval = isSevere ? 6.0 : 3.2
        let work = DispatchWorkItem {
            if statusToast?.id == id { statusToast = nil }
        }
        statusToastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private var feedbackNoticeID: UUID? {
        if let statusToast, statusToast.isSevere { return statusToast.id }
        if let copyNoticeID { return copyNoticeID }
        if let seen = store.activeSeenToast { return seen.id }
        if let duplicate = store.activeDuplicateToast { return duplicate.id }
        if let checked = store.activeCheckedToast { return checked.id }
        if let opened = store.activeOpenedToast { return opened.id }
        return statusToast?.id ?? quickNotice?.id
    }

    private var urlStatusDotColor: Color {
        if webController.isLoadingPage {
            return webController.isStalledWaitingResponse ? .gray : .blue
        }
        if let err = webController.lastErrorText, !err.isEmpty {
            return err.contains("Quá thời gian") ? .orange : .red
        }
        if let code = webController.lastHTTPStatus {
            if code >= 500 { return .red }
            if code >= 400 { return .orange }
        }
        return .green
    }

    private var authPopupPresented: Binding<Bool> {
        Binding(
            get: { authPopupWebView != nil },
            set: { if !$0 { authPopupWebView = nil } }
        )
    }

    private func blockMediaPatternFromList(_ rawURL: String) {
        let candidate: String
        if let u = URL(string: rawURL) {
            let path = u.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let host = (u.host ?? "").lowercased()
            candidate = path.isEmpty ? host : "\(host)/\(path)"
        } else {
            candidate = rawURL.lowercased()
        }
        if store.addBlockedMediaPattern(candidate) {
            webPool.syncCustomBlockRules(for: store)
            webController.hideBlockedMedia { store.isBlockedMediaURL($0) }
            showQuickNotice("Đã chặn mẫu media")
        } else {
            showQuickNotice("Mẫu media đã có trong danh sách chặn")
        }
    }

    @ViewBuilder
    private var floatingBottomRightOverlay: some View {
        let showNetPill = store.networkOverlayMode != .off
        let showMediaBtn = store.showMediaFloatingButton && !activeTabIsHome
        if showNetPill || showMediaBtn {
            VStack(alignment: .trailing, spacing: 6) {
                if showNetPill {
                    NetworkOverlay(
                        monitor: networkMonitor,
                        controller: webController,
                        onTap: { Diagnostics.shared.usage(.networkSheetOpen, surface: .toolbar); showNetworkPopover = true }
                    )
                }
                if showMediaBtn {
                    Button {
                        Diagnostics.shared.usage(.mediaListOpen, surface: .mediaSheet)
                        scanGetVideo(detailed: true)
                        showMediaSheet = true
                    } label: {
                        Label(webController.detectedMediaCount > 0 ? "Media (\(webController.detectedMediaCount))" : "Get Video",
                              systemImage: "film.stack")
                            .font(.caption.bold())
                            .foregroundStyle(Color(red: 32 / 255, green: 32 / 255, blue: 36 / 255))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(red: 237 / 255, green: 237 / 255, blue: 239 / 255), in: RoundedRectangle(cornerRadius: 12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .strokeBorder(Color(red: 32 / 255, green: 32 / 255, blue: 36 / 255).opacity(0.24), lineWidth: 1)
                            )
                    }
                }
            }
            .padding(.trailing, 14)
            .padding(.bottom, (store.presentedTab.map { BridgeManager.isEligibleOriginURL($0.urlString) } == true) ? 68 : 14)
            .zIndex(25)
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if let active = store.presentedTab, !active.isHome,
                   store.transientSession?.tab.id != active.id,
                   let document = webPool.extensionTrustRequests[active.id] {
                    Button("Cho phép extension trên trang này") {
                        extensionApproval = ExtensionApproval(tabID: active.id, document: document)
                    }
                    .font(.footnote)
                    .padding(.vertical, 6)
                    .opacity(home == nil ? 1 : 0)
                    .accessibilityHidden(home != nil)
                    .allowsHitTesting(home == nil)
                }

                ZStack(alignment: .bottomTrailing) {
                    if let tab = store.presentedTab, !tab.isHome {
                        WebViewHost(
                            tab: tab,
                            adBlockMode: store.adBlockMode,
                            searchEngine: store.searchEngine,
                            store: store,
                            controller: webController,
                            pool: webPool,
                            onPageChange: { changedID, newURL, newTitle in
                                guard store.updateMetadata(tabID: changedID, url: newURL, title: newTitle) else { return }
                                if home == nil && store.presentedTabID == changedID && !isURLEditing && addressText != newURL {
                                    addressText = newURL
                                }
                                if let st = statusToast, st.tabID == changedID {
                                    let normalizedNew = URLNormalizer.normalize(newURL)
                                    if !normalizedNew.isEmpty && normalizedNew != st.url {
                                        clearStatusToast()
                                    }
                                }
                            },
                            onOpenInGroup: { [weak store, weak pool = webPool] srcTab, urlStr, activate in
                                guard let store, let pool else { return }
                                if store.transientSession?.tab.id == srcTab.id {
                                    if activate { Self.navigateTransient(store: store, pool: pool, url: urlStr) }
                                    return
                                }
                                guard !store.interceptCheckedOpen(urlStr) else { return }
                                store.openChildTab(urlString: urlStr, from: srcTab, activate: activate, liveTabIDs: pool.liveTabIDs, activePiPTabID: pool.activePiPTabID)
                            },
                            onOpenOutside: { [weak store, weak pool = webPool] urlStr, activate in
                                guard let store, let pool else { return }
                                if store.transientSession?.isPresented == true {
                                    if activate { Self.navigateTransient(store: store, pool: pool, url: urlStr) }
                                    return
                                }
                                guard !store.interceptCheckedOpen(urlStr) else { return }
                                store.openNewTab(urlString: urlStr, title: "Đang tải…", activate: activate, groupRootID: nil, liveTabIDs: pool.liveTabIDs, activePiPTabID: pool.activePiPTabID)
                            },
                            onOpenDuplicate: { [weak store] srcTab, urlStr in
                                guard let store, store.transientSession?.tab.id != srcTab.id,
                                      !store.interceptCheckedOpen(urlStr) else { return }
                                store.openChildTab(urlString: urlStr, from: srcTab, activate: true, bypassDedup: true)
                            },
                            onShareFile: { fileURL in
                                shareFileURL = fileURL
                            },
                            onBlockPopup: { popupURL in
                                if !blockedPopupURLs.contains(popupURL) {
                                    blockedPopupURLs.append(popupURL)
                                }
                                schedulePopupToastDismiss()
                            }
                        )
                        .id(tab.id)
                        .accessibilityHidden(home != nil)
                        .allowsHitTesting(home == nil)
                    }

                    ZStack {
                        if activeTabIsHome {
                            HomeView(
                                store: store,
                                focusSearch: $focusHomeSearch,
                                onNavigate: navigateActiveTab,
                                onOpenBasecore: { showBasecore = true },
                                onOpenPersonalTools: { openPersonalTools(fromHome: true) }
                            )
                            .transition(homeMotion == nil ? .identity : .move(edge: .bottom))
                        }
                    }
                    .animation(homeMotion, value: home != nil)
                    .allowsHitTesting(activeTabIsHome)
                    .zIndex(1)

                    // Thanh thông báo chặn cửa sổ bật lên kiểu Cốc Cốc (Mở lại / Đóng)
                    if !activeTabIsHome && !blockedPopupURLs.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "shield.slash.fill")
                                .font(.body.weight(.semibold))
                                .foregroundColor(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Đã chặn \(blockedPopupURLs.count) cửa sổ bật lên")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.primary)
                                Button {
                                    let urlsToOpen = blockedPopupURLs
                                    clearBlockedPopups()
                                    if let current = store.presentedTab, store.transientSession?.tab.id != current.id {
                                        for (idx, u) in urlsToOpen.enumerated() where !store.interceptCheckedOpen(u) {
                                            store.openChildTab(urlString: u, from: current, activate: idx == urlsToOpen.count - 1, liveTabIDs: webPool.liveTabIDs, activePiPTabID: webPool.activePiPTabID)
                                        }
                                    }
                                } label: {
                                    Text("Mở lại")
                                        .font(.caption.bold())
                                        .foregroundColor(.green)
                                }
                            }
                            Spacer(minLength: 4)
                            Button {
                                clearBlockedPopups()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption.bold())
                                    .foregroundColor(.secondary)
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.ultraThickMaterial)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    floatingBottomRightOverlay
                }

                PageProgressBar(progress: webController.progress, tabID: store.presentedTabID, isHome: activeTabIsHome)
                if let run = store.readingRun, !run.paused, !activeTabIsHome, !isURLEditing,
                   run.current == store.presentedTabID {
                    ReadingBar(store: store, run: run, revision: store.readingRevision,
                               context: toolbarContext, mayAdvance: canAdvanceReading, notice: showQuickNotice)
                }
                bottomBar
            }

            FeedbackSurface(store: store, state: store.contentFeedback,
                            importantMessage: statusToast?.isSevere == true ? statusToast?.message : nil,
                            dismissImportant: { statusToast = nil },
                            contextMessage: store.activeSeenToast?.title,
                            noticeID: feedbackNoticeID) {
                if let st = statusToast, st.isSevere {
                    FeedbackBanner(message: st.message) { if statusToast?.id == st.id { statusToast = nil } }
                } else if copyNoticeID != nil {
                    CopyFeedback()
                } else if let seen = store.activeSeenToast {
                    FeedbackBanner(message: seen.title, detail: seen.subtitle,
                                   icon: seen.isChecked ? "checkmark.circle" : "clock.arrow.circlepath") {
                        store.dismissSeenToast(id: seen.id)
                    }
                } else if let dup = store.activeDuplicateToast {
                    FeedbackBanner(message: dup.message, detail: dup.title, icon: "arrow.turn.up.right") {
                        store.dismissDuplicateToast(id: dup.id)
                    }
                } else if let toast = store.activeCheckedToast {
                    FeedbackBanner(message: "Đã kiểm tra", actionTitle: "Ghi chú", action: {
                        guard store.activeCheckedToast?.id == toast.id else { return }
                        draftNote = store.checkedEntries.first(where: { $0.id == toast.entryID })?.note ?? ""
                        editingCheckedEntryID = toast.entryID
                        store.dismissCheckedToast(id: toast.id)
                    }) { store.dismissCheckedToast(id: toast.id) }
                } else if let opened = store.activeOpenedToast {
                    FeedbackBanner(message: opened.label, actionTitle: "Chuyển tới",
                                   action: { store.selectOpenedToast(opened) }) { store.dismissOpenedToast(id: opened.id) }
                } else if let st = statusToast {
                    FeedbackBanner(message: st.message) { if statusToast?.id == st.id { statusToast = nil } }
                } else if let notice = quickNotice {
                    FeedbackBanner(message: notice.message) { if quickNotice?.id == notice.id { quickNotice = nil } }
                }
            }

        }
        .modifier(ShelfShortcutPresenter(action: shelfAction, store: store))
        .background(QuickStage(pool: webPool).allowsHitTesting(false).accessibilityHidden(true))
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            webPool.shedBackground(except: store.presentedTabID)
        }
        .onAppear {
            webController.isSelected = { [weak store] id in
                store?.presentedTabID == id && store?.presentedTab?.isHome == false
            }
            addressText = activeTabIsHome ? "" : currentLiveURL()
            store.onTabClosed = { [weak pool = webPool] closedID in
                pool?.remove(tabID: closedID)
            }
            webPool.onCopyLink = showCopyNotice
            webPool.onPiPDiagnostic = { msg in
                showQuickNotice(msg)
            }
            webPool.onBlockDomainNotice = { msg in
                showQuickNotice(msg)
            }
            webController.onStatusToast = { msg, isSevere in
                showStatusToast(msg, isSevere: isSevere)
            }
            webPool.onVideoNetState = { tabID, playing, waiting, buffered, host in
                guard tabID == store.presentedTabID, let view = webPool.mountedWebView(for: tabID),
                      webController.presents(view, tabID: tabID) else { return }
                let last = webController.video.snapshot
                webController.video.update(.init(playing: playing, waiting: waiting, buffered: buffered,
                                                 host: host.isEmpty ? last.host : host))
                Diagnostics.shared.configure([.video: playing ? 1 : 0])
                networkMonitor.update(mode: store.networkOverlayMode, isVideoPlaying: playing)
            }
            networkMonitor.update(mode: store.networkOverlayMode, isVideoPlaying: webController.video.snapshot.playing)
        }
        .onChange(of: store.presentedTabID) { id in
            if id == webPool.quickTarget { webPool.cancelQuick(keepView: true) }
            if let home, home.origin != id { self.home = nil }
            cleanTransientIfNeeded()
            addressDraftTabID = nil
            isURLEditing = false
            addressText = activeTabIsHome ? "" : currentLiveURL()
            if home == nil { URLTextField.dismissKeyboard() }
            if store.presentedTab?.isHome != false { webController.detach() }
            Diagnostics.shared.configure([.video: 0])
            networkMonitor.update(mode: store.networkOverlayMode, isVideoPlaying: false)
            clearBlockedPopups()
            clearStatusToast()
        }
        .onChange(of: webPool.activePiPTabID) { _ in cleanTransientIfNeeded() }
        .onChange(of: store.checkedOpenPrompt) { checkedPromptForDialog = $0 }
        .confirmationDialog("Nội dung đã kiểm tra", isPresented: Binding(
            get: { checkedPromptForDialog != nil },
            set: { if !$0 { checkedPromptForDialog = nil } }
        ), titleVisibility: .visible, presenting: checkedPromptForDialog) { prompt in
            Button("Xem tạm") {
                Diagnostics.shared.usage(.transientOpen, surface: .banner)
                if store.openTransient(prompt) {
                    home = nil
                } else {
                    showQuickNotice("Đang có phiên xem tạm hoặc yêu cầu đã thay đổi.")
                    store.dismissCheckedOpenPrompt(prompt.id)
                }
            }
            Button("Hủy", role: .cancel) {
                Diagnostics.shared.usage(.checkedOpenIntercept, surface: .banner, outcome: .cancel)
                store.dismissCheckedOpenPrompt(prompt.id)
            }
        }
        .onChange(of: store.presentedTab?.isHome) { legacyHome in
            if legacyHome == true, let tab = store.presentedTab, tab.isHome {
                webPool.remove(tabID: tab.id)
                webController.detach()
            }
        }
        .tabCloseDialog($closeConfirmation, store: store, onStale: {
            showQuickNotice("Nhánh đã thay đổi. Chưa đóng tab nào.")
        })
        .onChange(of: store.autoPiPOnFullscreen) { _ in
            webPool.syncMediaPreferences(for: store)
        }
        .onReceive(VaultJobs.shared.$revision.dropFirst()) { _ in
            showQuickNotice(VaultJobs.shared.status)
        }
        .onAppear { VaultJobs.shared.reconcile(store: store) }
        .onChange(of: store.pipSpeed2x) { _ in
            webPool.syncMediaPreferences(for: store)
        }
        .onChange(of: store.networkOverlayMode) { mode in
            networkMonitor.update(mode: mode, isVideoPlaying: webController.video.snapshot.playing)
        }
        .onChange(of: store.blockedAdDomains) { _ in
            webPool.syncCustomBlockRules(for: store)
        }
        .onChange(of: store.blockedMediaPatterns) { _ in
            webPool.syncCustomBlockRules(for: store)
            if store.showMediaFloatingButton && !activeTabIsHome {
                scanGetVideo(detailed: showMediaSheet)
            }
        }
        .sheet(item: $groupPickerIntent) { intent in
            GroupPickerSheet(store: store, intent: intent) { message in
                showQuickNotice(message)
            }
        }
        .sheet(item: $noteEditorIntent) { intent in
            TabNoteSheet(store: store, intent: intent)
        }
        .sheet(item: Binding(get: { toolbarSheet.item }, set: { item in
            if item == nil { toolbarSheet.dismiss() }
        }), onDismiss: finishToolbarSheet) { item in
            switch item.kind {
            case .tabs:
                TabsSheet(store: store, webPool: webPool, feedbackID: item.id, continuity: tabsContinuity,
                          onSelect: {
                              home = nil
                              addressText = $0.urlString
                              tabsSelection = $0
                          },
                          onResumeTransient: { home = nil },
                          onOpenHome: { presentHome($0, focusSearch: false) })
                    .onAppear {
                        Diagnostics.shared.end(.tabsSheet, tabsSheetTiming.start)
                        tabsSheetTiming.start = nil
                    }
            case .settings:
                SettingsSheet(store: store, feedbackID: item.id, onTriggerPiP: {
                    if let activeID = store.presentedTabID {
                        Diagnostics.shared.usage(.pipTrigger, surface: .settings)
                        webPool.triggerPiP(for: activeID)
                    }
                })
            }
        }
        .sheet(isPresented: $showBasecore) {
            BasecoreView(store: store)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            if showMediaSheet { webController.endMediaDiscovery() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            if showMediaSheet { webController.endMediaDiscovery() }
        }
        .sheet(isPresented: $showMediaSheet, onDismiss: { webController.endMediaDiscovery() }) {
            MediaListSheet(
                urls: webController.detectedMediaURLs,
                status: webController.mediaStatus,
                onRefresh: { scanGetVideo(detailed: true) },
                onCopy: { msg in showQuickNotice(msg) },
                onBlockPattern: blockMediaPatternFromList,
                onOpenBasecore: { showBasecore = true }
            )
        }
        .sheet(isPresented: authPopupPresented, onDismiss: {
            authOriginTabID = nil
            cleanTransientIfNeeded()
        }) {
            if let popupWV = authPopupWebView {
                AuthPopupSheet(webView: popupWV) {
                    authPopupWebView = nil
                }
            }
        }
        .onAppear {
            webController.onAuthPopup = { popupWV in
                authOriginTabID = store.presentedTabID
                authPopupWebView = popupWV
            }
            webController.onAuthPopupClosed = { popup in
                if authPopupWebView === popup { authPopupWebView = nil }
            }
        }
        .sheet(isPresented: $showURLStatusSheet) {
            URLStatusSheet(
                urlString: currentLiveURL(),
                controller: webController
            )
        }
        .sheet(isPresented: $showNetworkPopover) {
            NetworkDiagnoseSheet(
                monitor: networkMonitor,
                controller: webController,
                video: webController.video
            )
        }
        .sheet(item: $backHistory) { history in
            BackHistorySheet(entries: history.entries) { entry in
                guard backHistory?.id == history.id else { return }
                backHistory = nil
                guard history.context == toolbarContext(),
                      webController.webView?.backForwardList.backList.contains(where: { $0 === entry.item }) == true else {
                    showStaleToolbarContext()
                    return
                }
                webController.go(to: entry.item)
            }
        }
        .background {
            PersonalToolsSheetHost(presentation: personalTools,
                                   currentSource: currentPersonalToolsSource,
                                   mountedView: webPool.mountedWebView(for:),
                                   mediaFrame: { id, view in webPool.mediaDiscoveryFrame(for: id, in: view) },
                                   vaultDiscovery: webController,
                                   store: store,
                                   openVaultSource: { source in
                                       if store.openVaultSource(source) { home = nil }
                                   })
        }
        .sheet(isPresented: Binding(
            get: { shareFileURL != nil },
            set: { if !$0 { shareFileURL = nil } }
        )) {
            if let url = shareFileURL {
                ShareSheet(items: [url])
            }
        }
        .alert(item: $extensionApproval) { approval in
            Alert(
                title: Text("Cho phép extension?"),
                message: Text("Cho phép \(approval.document.origin.address) dùng AI và bộ nhớ extension. Quyền áp dụng cho mã chạy trên địa chỉ này và được lưu trên máy."),
                primaryButton: .default(Text("Cho phép")) {
                    webPool.approveExtension(approval.document, tabID: approval.tabID)
                },
                secondaryButton: .cancel(Text("Hủy"))
            )
        }
        .alert("Ghi chú lý do Đã kiểm tra", isPresented: Binding(
            get: { editingCheckedEntryID != nil },
            set: { if !$0 { editingCheckedEntryID = nil } }
        )) {
            TextField("Lý do ngắn (tùy chọn)", text: $draftNote)
            Button("Lưu") {
                if let entryID = editingCheckedEntryID {
                    store.updateCheckedNote(entryID: entryID, note: draftNote)
                }
                draftNote = ""
                editingCheckedEntryID = nil
            }
            Button("Bỏ qua", role: .cancel) {
                draftNote = ""
                editingCheckedEntryID = nil
            }
        }
    }

    private func cleanTransientIfNeeded() {
        guard let id = store.transientSession?.id else { return }
        store.cleanTransient(id, pipTabID: webPool.activePiPTabID, authTabID: authOriginTabID)
    }

    private static func navigateTransient(store: BrowserStore, pool: WebViewPool, url: String) {
        guard let session = store.transientSession, session.isPresented,
              let scheme = URL(string: url)?.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else { return }
        if URLNormalizer.normalize(url) != session.initialKey, store.interceptCheckedOpen(url) { return }
        pool.loadIfExists(tabID: session.tab.id, urlString: url, explicitTransientNavigation: true)
    }

    private func navigateActiveTab(to raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        URLTextField.dismissKeyboard()
        let target = URLNormalizer.coerceInputToURL(trimmed, engine: store.searchEngine)
        if target == URLNormalizer.homeURL {
            if home == nil, store.presentedTab?.isHome != true { presentHome(.newTab, focusSearch: false) }
            return
        }
        if let intent = home?.intent {
            guard !store.interceptCheckedOpen(target) else { return }
            guard intent.open(target, in: store, liveTabIDs: webPool.liveTabIDs,
                              activePiPTabID: webPool.activePiPTabID) else {
                showQuickNotice("Tab gốc đã đóng.")
                return
            }
            home = nil
            addressText = currentLiveURL()
            return
        }
        guard var tab = store.presentedTab else { return }
        if store.transientSession?.tab.id == tab.id {
            Self.navigateTransient(store: store, pool: webPool, url: target)
            return
        }
        if store.interceptCheckedOpen(target) { return }
        if target.lowercased() != URLNormalizer.homeURL,
           let existing = store.bestExistingTab(matching: target, excluding: tab.id, liveTabIDs: webPool.liveTabIDs, activePiPTabID: webPool.activePiPTabID) {
            let currentHasChildren = store.hasChildren(tab.id)
            let currentHasGroup = tab.hasTags
            // Nếu đang ở tab con trống (vd: mở từ "Mở tab con mới") và gõ/dán link trùng tab lẻ,
            // kéo tab lẻ đó vào nhánh của tab mẹ rồi đóng tab trống này.
            if tab.isHome, let parentRootID = tab.groupRootID, !currentHasChildren, !currentHasGroup {
                let blankID = tab.id
                if let adopted = store.adoptStandaloneTab(existing, into: parentRootID) {
                    store.selectTab(adopted.id)
                    store.closeTransientTab(blankID)
                    if !store.showSeenToastIfNeeded(for: target) {
                        store.showDuplicateToast(for: adopted, customMessage: "Đã thêm vào nhóm")
                    }
                    return
                }
                store.selectTab(existing.id)
                store.closeTransientTab(blankID)
                if !store.showSeenToastIfNeeded(for: target) { store.showDuplicateToast(for: existing) }
                return
            }
            if tab.isHomeFromHold == true && !currentHasChildren && !currentHasGroup {
                let holdID = tab.id
                store.selectTab(existing.id)
                store.closeTransientTab(holdID)
            } else {
                store.selectTab(existing.id)
            }
            if !store.showSeenToastIfNeeded(for: target) { store.showDuplicateToast(for: existing) }
            return
        }
        tab.urlString = target
        tab.title = target == URLNormalizer.homeURL ? "Trang chủ" : "Đang tải…"
        tab.isHomeFromHold = nil
        tab.prevTabID = nil
        if tab.isHome { webPool.remove(tabID: tab.id) }
        store.activeTab = tab
        addressText = target
        clearBlockedPopups()
        if target != URLNormalizer.homeURL {
            // BUG-01: Chỉ load trực tiếp khi tab hiện tại đã có WKWebView sống.
            // Nếu đi từ Trang chủ (HomeView), để WebViewHost tự mount & load từ tab.urlString.
            if webPool.hasLiveWebView(for: tab.id) {
                webPool.loadIfExists(tabID: tab.id, urlString: target)
            }
            store.showSeenToastIfNeeded(for: target)
        }
    }

    private func schedulePopupToastDismiss() {
        popupDismissWorkItem?.cancel()
        let work = DispatchWorkItem {
            blockedPopupURLs = []
        }
        popupDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    private func clearBlockedPopups() {
        popupDismissWorkItem?.cancel()
        popupDismissWorkItem = nil
        blockedPopupURLs = []
    }

    private func openTabsSheet() {
        guard !toolbarSheet.isActive, !personalTools.isPresented else { return }
        let operation = Diagnostics.shared.begin(operation: true)
        tabsSheetTiming.start = operation
        Diagnostics.shared.point(.tabsToolbar, in: operation)
        Diagnostics.shared.configure([.tabSheet: 1])
        let item = ToolbarSheetItem(kind: .tabs)
        tabsSelection = nil
        Diagnostics.shared.usage(.tabsOpen, surface: .toolbar, operation: operation)
        store.setFeedbackSurface(.tabs(item.id))
        toolbarSheet.present(item)
    }

    private func presentHome(_ intent: NativeHomeIntent, focusSearch: Bool) {
        URLTextField.dismissKeyboard()
        addressDraftTabID = nil
        isURLEditing = false
        addressText = ""
        home = (UUID(), intent, store.presentedTabID)
        focusHomeSearch = focusSearch
    }

    private func performSmartBack(from tab: BrowserTab, to destinationID: UUID, closeTab: Bool) {
        guard store.selectTab(destinationID) else {
            Diagnostics.shared.usage(.homeOpen, surface: .toolbar)
            presentHome(.newTab, focusSearch: false)
            return
        }
        Diagnostics.shared.usage(.smartBack, surface: .toolbar)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if closeTab {
            store.closeSmartBackChild(tab.id)
        }
    }

    private func handleBackTap() {
        URLTextField.dismissKeyboard()
        let tab = store.presentedTab
        let mountedView = tab.flatMap { $0.isHome ? nil : webPool.mountedWebView(for: $0.id) }
        let parentID = tab.flatMap { store.smartBackParent(for: $0) }
        let action = BackNavigationPlanner.decide(
            hasHomeOverlay: home != nil,
            tabIsHome: tab?.isHome ?? true,
            isHomeFromHold: tab?.isHomeFromHold == true,
            prevTabID: tab?.prevTabID,
            smartBackParentID: parentID,
            isNewChild: tab.map { store.isNewChild($0.id) } ?? false,
            wasAdopted: tab?.wasAdopted == true,
            hasMountedWebView: mountedView != nil,
            canGoBack: mountedView?.canGoBack ?? false,
            isLoading: mountedView?.isLoading ?? false,
            isAtInitialChildItem: tab.map { webPool.isAtInitialChildItem(for: $0.id) } ?? false,
            hasProvisionalOverCurrentItem: tab.map { webPool.hasProvisionalOverCurrentItem(for: $0.id) } ?? false
        )
        switch action {
        case .dismissHomeOverlay:
            Diagnostics.shared.usage(.homeReturn, surface: .toolbar)
            home = nil
            addressText = store.presentedTab?.isHome == false ? currentLiveURL() : ""
        case .smartBackToHoldPrev(let prevID, let closeTab):
            guard let tab else { return }
            performSmartBack(from: tab, to: prevID, closeTab: closeTab)
        case .smartBackToParent(let targetParentID, let closeTab):
            guard let tab else { return }
            performSmartBack(from: tab, to: targetParentID, closeTab: closeTab)
        case .cancelProvisional:
            guard let tab else { return }
            Diagnostics.shared.usage(.back, surface: .toolbar)
            webPool.cancelProvisional(for: tab.id)
        case .webGoBack:
            guard let mountedView else { return }
            Diagnostics.shared.usage(.back, surface: .toolbar)
            if mountedView.goBack() == nil {
                switch BackNavigationPlanner.fallbackAfterGoBackNil(smartBackParentID: parentID) {
                case .smartBackToParent(let targetParentID, _):
                    if let tab { performSmartBack(from: tab, to: targetParentID, closeTab: false) }
                default:
                    Diagnostics.shared.usage(.homeOpen, surface: .toolbar)
                    presentHome(.newTab, focusSearch: false)
                }
            }
        case .openHome:
            guard tab != nil else { return }
            Diagnostics.shared.usage(.homeOpen, surface: .toolbar)
            presentHome(.newTab, focusSearch: false)
        case .none:
            break
        }
    }

    private func scanGetVideo(detailed: Bool) {
        let directType = store.presentedTabID.flatMap { tabID in
            webController.webView.flatMap { webPool.directMediaType(for: tabID, in: $0) }
        }
        webController.scanMedia(directType: directType, blockedPatterns: store.blockedMediaPatterns, detailed: detailed)
    }

    private func openPersonalTools(fromHome: Bool) {
        guard !toolbarSheet.isActive, !personalTools.isPresented else { return }
        let stopWatch = fromHome || activeTabIsHome ? nil : store.presentedTabID.flatMap(webPool.watchToolSource(for:))
        let source = fromHome ? nil : currentPersonalToolsSource()
        Diagnostics.shared.usage(.personalToolsOpen, surface: fromHome ? .home : .toolbar)
        personalTools.open(source: source, stopSourceWatch: stopWatch)
    }

    private func currentPersonalToolsSource() -> PersonalToolsWorkspace.Source? {
        guard !activeTabIsHome, let tab = store.presentedTab else { return nil }
        let view = webPool.mountedWebView(for: tab.id)
        let presentedView = view.flatMap { webController.presents($0, tabID: tab.id) ? $0 : nil }
        let liveURL = presentedView?.url
        let http = ["http", "https"].contains(liveURL?.scheme?.lowercased() ?? "")
        let document = http ? presentedView.flatMap { webPool.toolDocument(for: tab.id, in: $0) } : nil
        let readiness: PersonalToolsWorkspace.Readiness = document?.mediaType == nil && (webController.lastHTTPStatus ?? 200) >= 400
            ? .httpFailure : document?.ready == true ? .ready : .navigation
        return store.personalToolsSource(tabID: tab.id,
                                         livePageURL: http ? liveURL?.absoluteString : nil,
                                         documentEpoch: document?.epoch, webLocationRevision: document?.location,
                                         selectionRevision: webController.selectionEpoch,
                                         directMediaType: document?.mediaType,
                                         webReadiness: readiness)
    }

    private func openSettings() {
        guard !toolbarSheet.isActive, !personalTools.isPresented else { return }
        let item = ToolbarSheetItem(kind: .settings)
        Diagnostics.shared.usage(.settingsOpen, surface: .toolbar)
        store.setFeedbackSurface(.settings(item.id))
        toolbarSheet.present(item)
    }

    private func finishToolbarSheet() {
        guard let item = toolbarSheet.finishDismissal() else { return }
        switch item.kind {
        case .tabs:
            Diagnostics.shared.count(.tabsSheetClose)
            Diagnostics.shared.configure([.tabSheet: 0, .searchActive: 0])
            tabsSheetTiming.start = nil
            store.endFeedbackSurface(.tabs(item.id))
            store.finishTabClosesAndSave()
            if let tab = tabsSelection, store.presentedTabID == tab.id {
                store.showSeenToastIfNeeded(for: tab.urlString)
            }
            tabsSelection = nil
        case .settings:
            store.endFeedbackSurface(.settings(item.id))
        }
    }

    private func canAdvanceReading() -> Bool {
        !toolbarSheet.isActive && !personalTools.isPresented && !isURLEditing &&
        !showBasecore && !showMediaSheet && authPopupWebView == nil && backHistory == nil &&
        noteEditorIntent == nil && groupPickerIntent == nil && closeConfirmation == nil &&
        !showURLStatusSheet && shareFileURL == nil && checkedPromptForDialog == nil
    }

    private func toolbarContext() -> ToolbarContext {
        let tabID = store.presentedTabID
        let isHome = activeTabIsHome
        return ToolbarContext(tabID: tabID, homeID: home?.id,
                              documentID: isHome ? nil : tabID.flatMap(webPool.navigationEpoch(for:)),
                              selectionID: webController.selectionEpoch,
                              isHome: isHome, isTemporary: store.transientSession?.isPresented == true,
                              location: isHome ? nil : currentLiveURL())
    }

    private func showStaleToolbarContext() {
        showQuickNotice("Trang vừa thay đổi. Hãy mở lại menu.")
    }

    private func openBackHistory(for tabID: UUID?, selectionID: UUID) {
        guard !activeTabIsHome, let tabID, store.presentedTabID == tabID,
              webController.selectionEpoch == selectionID,
              let view = webController.webView, webController.presents(view, tabID: tabID) else { return }
        let entries = webController.backHistoryItems
        guard !entries.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Diagnostics.shared.usage(.backHistoryOpen, surface: .backHistory)
        backHistory = BackHistoryPresentation(context: toolbarContext(), entries: entries)
    }

    private func canTriggerToolbarPiP(for tabID: UUID) -> Bool {
        webPool.activePiPTabID == nil && webPool.hasKnownVideo(for: tabID)
            && webPool.hasLiveWebView(for: tabID)
    }

    @ViewBuilder private var urlActions: some View {
        let context = toolbarContext()
        if webPool.quickTarget != nil {
            Button("Hủy QuickPiP") { webPool.cancelQuick() }
        }
        if let id = webPool.activePiPTabID, id != store.presentedTabID {
            Button("Về tab đang phát PiP") {
                if let session = store.transientSession, session.tab.id == id { _ = store.resumeTransient(session.id) }
                else { store.leaveTransient(); _ = store.selectTab(id) }
                home = nil
            }
        }
        Button("Dán & mở", systemImage: "doc.on.clipboard") {
            runURLAction(context, action: .urlPasteGo) {
                if let pasted = UIPasteboard.general.string, !pasted.isEmpty {
                    navigateActiveTab(to: pasted)
                }
            }
        }
        if !context.isHome, let tabID = context.tabID, let location = context.location {
            if canTriggerToolbarPiP(for: tabID) {
                Button("Bật PiP", systemImage: "pip.enter") {
                    runURLAction(context, action: .pipTrigger) {
                        guard canTriggerToolbarPiP(for: tabID) else {
                            showQuickNotice("PiP hiện không khả dụng cho tab này.")
                            return
                        }
                        webPool.triggerPiP(for: tabID)
                    }
                }
            }
            Button("Copy link sạch", systemImage: "link") {
                runURLAction(context, action: .urlCopyClean) {
                    UIPasteboard.general.string = URLNormalizer.cleanURLForCopy(location)
                    showCopyNotice()
                }
            }
            if !context.isTemporary {
                let exact = ExactResourceURL(location)
                let saved = store.resourceReference(for: exact) != nil
                let checked = store.checkedEntry(for: location)?.id
                Button(checked == nil ? "Đánh dấu đã kiểm tra" : "Bỏ đánh dấu đã kiểm tra") {
                    runURLAction(context) {
                        if !store.toggleChecked(tabID, expected: exact, previous: checked) { showStaleToolbarContext() }
                    }
                }
                Button(saved ? "Xóa khỏi Kho" : "Lưu URL vào Kho") {
                    runURLAction(context) { shelfAction.toggle(tabID, expected: exact, saved: saved, store: store) }
                }
                Button("Thêm vào nhóm", systemImage: "folder.badge.plus") {
                    runURLAction(context, action: .urlGroupOpen) { groupPickerIntent = MetadataIntent(id: tabID, revision: store.organizerRevision) }
                }
                Button("Ghi chú thẻ", systemImage: "note.text") {
                    runURLAction(context, action: .urlNoteOpen) {
                        guard store.tab(withID: tabID) != nil, !store.pendingDeletedIDs.contains(tabID) else {
                            showStaleToolbarContext()
                            return
                        }
                        noteEditorIntent = MetadataIntent(id: tabID, revision: store.organizerRevision)
                    }
                }
            }
            let key = URLNormalizer.normalize(location)
            if let bookmark = store.bookmarks.first(where: { URLNormalizer.normalize($0.urlString) == key }) {
                Button("Xóa dấu trang", systemImage: "star.slash", role: .destructive) {
                    runURLAction(context, action: .urlBookmarkRemove) {
                        guard store.bookmarks.contains(where: { $0.id == bookmark.id && $0.urlString == bookmark.urlString }) else {
                            showQuickNotice("Dấu trang đã thay đổi.")
                            return
                        }
                        store.removeBookmark(bookmark.id)
                        showQuickNotice("Đã xóa khỏi dấu trang")
                    }
                }
            } else {
                Button("Thêm dấu trang", systemImage: "star") {
                    runURLAction(context, action: .urlBookmarkAdd) {
                        guard !store.containsBookmark(urlString: location) else { return }
                        let tab = store.presentedTab
                        let title = tab?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let fallback = tab?.domain ?? location
                        store.addBookmark(title: (title.isEmpty || title == "Đang tải…") ? fallback : title, urlString: location)
                        showQuickNotice("Đã thêm dấu trang")
                    }
                }
            }
            Button("Đóng", systemImage: "xmark.circle", role: .destructive) {
                runURLAction(context, action: .urlClose, outcome: .attempted) {
                    if context.isTemporary {
                        store.leaveTransient()
                        cleanTransientIfNeeded()
                    } else {
                        closeConfirmation = store.requestTabClose(tabID, undoable: true)
                    }
                }
            }
            if !context.isTemporary {
                Button("Đóng & Đã kiểm tra", systemImage: "checkmark.circle", role: .destructive) {
                    runURLAction(context, action: .urlCloseChecked, outcome: .attempted) {
                        guard store.tab(withID: tabID)?.normalizedKey == URLNormalizer.normalize(location) else {
                            showStaleToolbarContext()
                            return
                        }
                        closeConfirmation = store.requestTabClose(tabID, checkedURL: location, undoable: true)
                    }
                }
            }
        }
    }

    private func runURLAction(_ context: ToolbarContext, action: Diagnostics.UsageAction? = nil,
                              outcome: Diagnostics.UsageOutcome = .done, perform: () -> Void) {
        guard context.permits(toolbarContext(), in: store) else {
            if let action { Diagnostics.shared.usage(action, surface: .urlMenu, outcome: .stale) }
            showStaleToolbarContext()
            return
        }
        if let action { Diagnostics.shared.usage(action, surface: .urlMenu, outcome: outcome) }
        perform()
    }

    private enum ToolbarAppearance: Equatable {
        case back(icon: String, smart: Bool, home: Bool)
        case tabs(count: Int, duplicates: Bool)
        case menu
    }

    private var bottomBar: some View {
        let smartBack = isSmartBackActive
        let backIcon = smartBack ? (store.presentedTab?.wasAdopted == true ? "arrow.uturn.backward.circle" : "arrow.uturn.left") : "chevron.left"
        let canReturnToBrowser = home != nil && store.presentedTab?.isHome == false
        let tabID = store.presentedTabID
        let selectionID = webController.selectionEpoch
        let tabCount = store.tabs.count
        let hasDuplicates = store.duplicateTabCount > 0
        return HStack(alignment: .center, spacing: 6) {
            // Nút Quay lại dùng UIKit Tap+LongPress (tự đổi sang Smart Back ↩ xanh khi ở đầu Tab con)
            TapAndLongPressButton(
                appearance: ToolbarAppearance.back(icon: backIcon, smart: smartBack, home: activeTabIsHome && !canReturnToBrowser),
                label: "Quay lại",
                onTap: handleBackTap,
                longPressLabel: "Lịch sử tab",
                onLongPress: !activeTabIsHome && webController.canGoBack
                    ? { openBackHistory(for: tabID, selectionID: selectionID) } : nil
            ) {
                Image(systemName: backIcon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(smartBack ? .blue : (activeTabIsHome && !canReturnToBrowser ? .secondary : .primary))
                    .frame(width: 34, height: 34)
                    .background(smartBack ? Color.blue.opacity(0.14) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .frame(width: 44, height: 44)

            HStack(spacing: 4) {
                Button {
                    guard !activeTabIsHome else { return }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    Diagnostics.shared.usage(.urlStatusOpen, surface: .toolbar)
                    showURLStatusSheet = true
                } label: {
                    Circle()
                        .fill(urlStatusDotColor)
                        .frame(width: 7, height: 7)
                        .frame(width: 34, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Trạng thái trang")
                .opacity(activeTabIsHome ? 0 : 1)
                .disabled(activeTabIsHome)
                .accessibilityHidden(activeTabIsHome)
                URLTextField(
                    placeholder: "URL / tìm kiếm",
                    text: $addressText,
                    requestFocus: $focusBottomURL,
                    textAlignment: .center,
                    isSaved: !isURLEditing && store.resourceReference(for: ExactResourceURL(currentLiveURL())) != nil,
                    onEditingChanged: { editing in
                        isURLEditing = editing
                        if editing { addressDraftTabID = store.presentedTabID }
                    }
                ) {
                    guard home != nil || (addressDraftTabID != nil && addressDraftTabID == store.presentedTabID) else {
                        addressText = activeTabIsHome ? "" : currentLiveURL()
                        return
                    }
                    addressDraftTabID = nil
                    Diagnostics.shared.usage(.urlEditSubmit, surface: .toolbar)
                    navigateActiveTab(to: addressText)
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .frame(height: 36)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(11)
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(
                        activeTabIsParentWithChildren ? Color.primary.opacity(0.28) : Color.clear,
                        lineWidth: 1
                    )
            )
            .modifier(ToolbarURLContextMenu(videoAvailability: webPool.videoAvailability) { urlActions })

            // Nút Tabs vuông dùng UIKit Tap+LongPress (cố định khung 34x36 để không nhô khi bật phím)
            TapAndLongPressButton(
                appearance: ToolbarAppearance.tabs(count: tabCount, duplicates: hasDuplicates),
                label: "Tab (\(tabCount))",
                onTap: {
                    guard !personalTools.isPresented else { return }
                    URLTextField.dismissKeyboard()
                    openTabsSheet()
                },
                longPressLabel: "Trang chủ",
                onLongPress: activeTabIsHome ? nil : {
                    guard !activeTabIsHome, store.presentedTabID == tabID, webController.selectionEpoch == selectionID,
                          !personalTools.isPresented else { return }
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    Diagnostics.shared.usage(.homeOpen, surface: .toolbar)
                    presentHome(.newTab, focusSearch: true)
                }
            ) {
                ZStack(alignment: .topTrailing) {
                    Text("\(tabCount)")
                        .font(.caption.bold())
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .padding(.horizontal, 3)
                        .frame(width: tabCount > 999 ? 38 : 28, height: 28)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary, lineWidth: 1.5))
                    if hasDuplicates {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 9, height: 9)
                            .offset(x: 3, y: -3)
                    }
                }
                .frame(width: 44, height: 44)
            }
            .frame(width: 44, height: 44)

            TapAndLongPressButton(
                appearance: ToolbarAppearance.menu,
                label: "Cài đặt",
                onTap: openSettings,
                longPressLabel: "Công cụ cá nhân",
                onLongPress: { openPersonalTools(fromHome: false) }
            ) {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 18))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .frame(width: 44, height: 44)
        }
        .frame(height: 52)
        .padding(.horizontal, 10)
        .background(Color(.systemBackground))
    }
}


private struct ToolbarURLContextMenu<MenuItems: View>: ViewModifier {
    @ObservedObject var videoAvailability: ToolbarVideoAvailability
    @ViewBuilder var menuItems: () -> MenuItems

    func body(content: Content) -> some View {
        content.contextMenu { menuItems() }
    }
}

private struct PageProgressBar: View {
    @ObservedObject var progress: LoadProgressState
    let tabID: UUID?
    let isHome: Bool

    var body: some View {
        let state = progress.snapshot
        ZStack(alignment: .leading) {
            Divider()
            if !isHome && state.tabID == tabID && state.loading && state.fraction > 0 && state.fraction < 1 {
                GeometryReader { geometry in
                    Rectangle()
                        .fill(Color.blue)
                        .frame(width: min(geometry.size.width, max(8, geometry.size.width * state.fraction)), height: 2)
                        .animation(.easeOut(duration: 0.12), value: state.fraction)
                }
            }
        }
        .frame(height: 2)
        .accessibilityHidden(true)
    }
}
