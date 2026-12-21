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
// - v0.2.17 (Bottom Pill, Media Quick Block, Gray Stall Dot, FB/Google OAuth Sheet): Move NetworkOverlayPillView to bottom-trailing near Media (N) as single-line dot + speed; gray URL dot on stall; quick-block action in MediaListSheet; present AuthPopupSheet for Google/Facebook OAuth.
// - v0.2.15 (Remove ×, Web Status UI, Network Pill & URL Close): Remove tab-row × button in TabsSheet; add flat 'Đóng' next to 'Đóng & Đã check' in URL contextMenu; add 2pt top progress bar on bottomBar, minimal URL status dot + popover, error/HTTP toast; add 3-phase ultra-compact NetworkOverlayPill + Chẩn đoán nhanh popover.
// - v0.2.16 (Local Blacklist UI): Add toggle (default OFF) for link contextMenu 'Chặn tên miền này' and BlacklistSettingsView for local ad domains & media path patterns.

import SwiftUI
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

struct ContentView: View {
    @EnvironmentObject var store: BrowserStore
    @StateObject private var webController = WebController()
    @StateObject private var webPool = WebViewPool()
    @StateObject private var networkMonitor = NetworkMonitor()

    @Environment(\.scenePhase) private var scenePhase
    @State private var addressText: String = ""
    @State private var isURLEditing = false
    @State private var focusHomeSearch = false
    @State private var focusBottomURL = false
    @State private var showTabs = false
    @State private var showSettings = false
    @State private var showBasecore = false
    @State private var showMediaSheet = false
    @State private var authPopupWebView: WKWebView? = nil
    @State private var showBackHistory = false
    @State private var backHistorySnapshot: [HistoryEntry] = []

    // Toast "Đã check" 2s + nút bút chì ghi chú (gắn đúng entryID)
    @State private var editingCheckedEntryID: UUID?
    @State private var draftNote: String = ""

    @State private var shareFileURL: URL?
    @State private var blockedPopupURLs: [String] = []
    @State private var popupDismissWorkItem: DispatchWorkItem?
    @State private var groupPickerTabID: UUID?
    @State private var quickNotice: String?
    @State private var quickNoticeWorkItem: DispatchWorkItem?
    @State private var statusToast: (message: String, isSevere: Bool)?
    @State private var statusToastWorkItem: DispatchWorkItem?
    @State private var showURLStatusSheet = false
    @State private var showNetworkPopover = false

    private var activeTabIsHome: Bool {
        store.activeTab?.isHome ?? true
    }

    private var isSmartHomeFromHold: Bool {
        guard let tab = store.activeTab, tab.isHome else { return false }
        return tab.isHomeFromHold == true && tab.prevTabID != nil
    }

    /// True khi đang ở tab Trang chủ mở do nhấn giữ nút Tabs, hoặc ở trang đầu tiên của 1 Tab con.
    private var isSmartBackActive: Bool {
        guard let tab = store.activeTab else { return false }
        if isSmartHomeFromHold { return true }
        guard !tab.isHome else { return false }
        return tab.groupRootID != nil && !webController.canGoBack
    }

    /// Ưu tiên URL thật trực tiếp từ WKWebView để menu thanh URL không dùng nhầm link cũ.
    private func currentLiveURL() -> String {
        if !activeTabIsHome, let live = webController.webView?.url?.absoluteString, !live.isEmpty, live != "about:blank" {
            return live
        }
        return store.activeTab?.urlString ?? URLNormalizer.homeURL
    }

    private func showQuickNotice(_ message: String) {
        quickNoticeWorkItem?.cancel()
        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            quickNotice = message
        }
        let work = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.2)) {
                quickNotice = nil
            }
        }
        quickNoticeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    private func showStatusToast(_ message: String, isSevere: Bool) {
        statusToastWorkItem?.cancel()
        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            statusToast = (message, isSevere)
        }
        let work = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.2)) {
                statusToast = nil
            }
        }
        statusToastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: work)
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

    private var activeChecked: CheckedEntry? {
        guard let url = store.activeTab?.urlString else { return nil }
        return store.checkedEntry(for: url)
    }

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                // Giữ biểu ngữ banner xanh "Đã check" nổi bật (v0.2.8: phóng to cho dễ thấy)
                if let checked = activeChecked {
                    VStack(spacing: 0) {
                        HStack(spacing: 12) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title2.weight(.bold))
                                .foregroundColor(.green)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("ĐÃ CHECK")
                                    .font(.headline.weight(.bold))
                                    .foregroundColor(.primary)
                                if !checked.note.isEmpty {
                                    Text(checked.note)
                                        .font(.subheadline)
                                        .foregroundColor(.primary.opacity(0.85))
                                        .lineLimit(2)
                                }
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(Color.green.opacity(0.22))
                        Rectangle()
                            .fill(Color.green)
                            .frame(height: 3)
                    }
                }

                ZStack(alignment: .bottomTrailing) {
                    if let tab = store.activeTab {
                        if tab.isHome {
                            HomeView(
                                store: store,
                                focusSearch: $focusHomeSearch,
                                onNavigate: { target in
                                    navigateActiveTab(to: target)
                                },
                                onOpenBasecore: {
                                    showBasecore = true
                                }
                            )
                            .id(tab.id)
                        } else {
                            WebViewHost(
                                tab: tab,
                                adBlockMode: store.adBlockMode,
                                searchEngine: store.searchEngine,
                                store: store,
                                controller: webController,
                                pool: webPool,
                                onPageChange: { changedID, newURL, newTitle in
                                    if let idx = store.tabs.firstIndex(where: { $0.id == changedID }) {
                                        if store.tabs[idx].urlString != newURL || store.tabs[idx].title != newTitle {
                                            store.tabs[idx].urlString = newURL
                                            store.tabs[idx].title = newTitle
                                            store.saveState()
                                        }
                                    }
                                    if store.activeTabID == changedID && !isURLEditing && addressText != newURL {
                                        addressText = newURL
                                    }
                                },
                                onOpenInGroup: { srcTab, urlStr, activate in
                                    store.openChildTab(urlString: urlStr, from: srcTab, activate: activate, liveTabIDs: webPool.liveTabIDs, activePiPTabID: webPool.activePiPTabID)
                                },
                                onOpenOutside: { urlStr, activate in
                                    store.openNewTab(urlString: urlStr, title: "Đang tải…", activate: activate, groupRootID: nil, liveTabIDs: webPool.liveTabIDs, activePiPTabID: webPool.activePiPTabID)
                                },
                                onOpenDuplicate: { srcTab, urlStr in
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
                        }
                    }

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
                                    if let current = store.activeTab {
                                        for (idx, u) in urlsToOpen.enumerated() {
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

                    // v0.2.17: Dời pill mạng xuống góc dưới phải cạnh khu Media (N) để không che nút X của web
                    let showMediaBtn = store.showMediaFloatingButton && !activeTabIsHome && !webController.detectedMediaURLs.isEmpty
                    let showNetPill = store.networkOverlayMode != .off && networkMonitor.isVisible
                    if showMediaBtn || showNetPill {
                        VStack(alignment: .trailing, spacing: 6) {
                            if showNetPill {
                                NetworkOverlayPillView(
                                    monitor: networkMonitor,
                                    controller: webController,
                                    onTap: { showNetworkPopover = true }
                                )
                            }
                            if showMediaBtn {
                                Button {
                                    showMediaSheet = true
                                } label: {
                                    Label("Media (\(webController.detectedMediaURLs.count))", systemImage: "film.stack")
                                        .font(.caption.bold())
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(.ultraThinMaterial)
                                        .clipShape(Capsule())
                                        .shadow(radius: 4)
                                }
                            }
                        }
                        .padding(.trailing, 14)
                        .padding(.bottom, (store.activeTab?.isXamVN == true) ? 68 : 14)
                        .zIndex(25)
                    }
                }

                ZStack(alignment: .leading) {
                    Divider()
                    if !activeTabIsHome && webController.isLoadingPage && webController.loadProgress > 0 && webController.loadProgress < 1 {
                        GeometryReader { geo in
                            Rectangle()
                                .fill(Color.blue)
                                .frame(width: max(8, geo.size.width * webController.loadProgress), height: 2)
                                .animation(.easeOut(duration: 0.18), value: webController.loadProgress)
                        }
                        .frame(height: 2)
                    }
                }
                .frame(height: 2)
                bottomBar
            }

            // Toast nổi trên cao — xếp dọc để thông báo nhóm không che mất nút Ghi chú của "Đã check"
            VStack(spacing: 8) {
            if let dup = store.activeDuplicateToast {
                HStack(spacing: 10) {
                    Image(systemName: dup.isAdoption ? "folder.badge.plus" : "arrow.uturn.right.circle.fill")
                        .font(.body.weight(.bold))
                        .foregroundColor(.white)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(dup.message)
                            .font(.caption.bold())
                            .foregroundColor(.white)
                            .lineLimit(2)
                        Text(dup.title)
                            .font(.caption2)
                            .foregroundColor(.white.opacity(0.88))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if dup.canUndo {
                        Button("Hoàn tác") {
                            store.undoAdoption(tabID: dup.tabID)
                        }
                        .font(.caption.bold())
                        .foregroundColor(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.22))
                        .clipShape(Capsule())
                    }
                    Button {
                        store.dismissDuplicateToast()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.bold())
                            .foregroundColor(.white.opacity(0.9))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background((dup.isAdoption ? Color.blue : Color(white: 0.22)).opacity(0.96))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: .black.opacity(0.28), radius: 12, y: 5)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(55)
            }
            if let toast = store.activeCheckedToast {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text("Đã check")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                    Button {
                        let targetID = toast.entryID
                        let existingNote = store.checkedEntries.first(where: { $0.id == targetID })?.note ?? ""
                        draftNote = existingNote
                        editingCheckedEntryID = targetID
                        store.dismissCheckedToast()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "pencil")
                                .font(.caption.weight(.bold))
                            Text("Ghi chú")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundColor(.blue)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.blue.opacity(0.14))
                        .clipShape(Capsule())
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, 8)
                .padding(.vertical, 8)
                .background(.ultraThickMaterial)
                .clipShape(Capsule())
                .shadow(color: .black.opacity(0.16), radius: 12, y: 5)
                .padding(.horizontal, 24)
                .padding(.top, 10)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(50)
            }
            if let opened = store.activeOpenedToast {
                HStack(spacing: 10) {
                    Image(systemName: "plus.square.on.square")
                        .foregroundColor(.blue)
                    Text(opened.label)
                        .font(.subheadline.weight(.medium))
                    Spacer(minLength: 4)
                    Button("Chuyển tới") {
                        store.activeTabID = opened.tabID
                        store.dismissOpenedToast()
                    }
                    .font(.subheadline.bold())
                    .foregroundColor(.blue)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.ultraThickMaterial)
                .clipShape(Capsule())
                .shadow(color: .black.opacity(0.16), radius: 12, y: 5)
                .padding(.horizontal, 24)
                .padding(.top, 10)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(49)
            } else if let seen = store.activeSeenToast {
                HStack(spacing: 10) {
                    Image(systemName: seen.isChecked ? "checkmark.circle.fill" : "clock.arrow.circlepath")
                        .font(.body.weight(.semibold))
                        .foregroundColor(.white)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(seen.title)
                            .font(.caption.bold())
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text(seen.subtitle)
                            .font(.caption2)
                            .foregroundColor(.white.opacity(0.88))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button {
                        store.dismissSeenToast()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.bold())
                            .foregroundColor(.white.opacity(0.9))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background((seen.isChecked ? Color.green.opacity(0.9) : Color(white: 0.25).opacity(0.94)))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(48)
            } else if let st = statusToast {
                HStack(spacing: 8) {
                    Image(systemName: st.isSevere ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill")
                        .foregroundColor(st.isSevere ? .red : .orange)
                    Text(st.message)
                        .font(.caption.weight(.semibold))
                        .lineLimit(2)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.ultraThickMaterial)
                .clipShape(Capsule())
                .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(52)
            } else if let notice = quickNotice {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(notice)
                        .font(.subheadline.weight(.medium))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.ultraThickMaterial)
                .clipShape(Capsule())
                .shadow(color: .black.opacity(0.16), radius: 12, y: 5)
                .padding(.horizontal, 24)
                .padding(.top, 10)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(48)
            }
            }
        }
        .onAppear {
            addressText = store.activeTab?.urlString ?? URLNormalizer.homeURL
            store.onTabClosed = { closedID in
                webPool.remove(tabID: closedID)
            }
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
                guard tabID == store.activeTabID else { return }
                webController.isVideoPlaying = playing
                webController.lastVideoWaiting = waiting
                webController.lastVideoBuffered = buffered
                if !host.isEmpty { webController.lastVideoHost = host }
                networkMonitor.update(mode: store.networkOverlayMode, isVideoPlaying: playing)
            }
            networkMonitor.update(mode: store.networkOverlayMode, isVideoPlaying: webController.isVideoPlaying)
        }
        .onChange(of: store.activeTabID) { _ in
            if !isURLEditing {
                URLTextField.dismissKeyboard()
                addressText = store.activeTab?.urlString ?? URLNormalizer.homeURL
            }
            webController.detectedMediaURLs = []
            webController.lastHTTPStatus = nil
            webController.lastErrorText = nil
            webController.redirectChain = []
            webController.lastLoadDuration = nil
            webController.isVideoPlaying = false
            webController.lastVideoWaiting = false
            webController.lastVideoBuffered = nil
            webController.lastVideoHost = ""
            networkMonitor.update(mode: store.networkOverlayMode, isVideoPlaying: false)
            clearBlockedPopups()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                store.flushSaveState()
            }
        }
        .onChange(of: store.autoPiPOnFullscreen) { enabled in
            webPool.syncAutoPiP(enabled: enabled)
        }
        .onChange(of: store.networkOverlayMode) { mode in
            networkMonitor.update(mode: mode, isVideoPlaying: webController.isVideoPlaying)
        }
        .onChange(of: store.blockedAdDomains) { _ in
            webPool.syncCustomBlockRules(for: store)
        }
        .onChange(of: store.blockedMediaPatterns) { patterns in
            webPool.syncCustomBlockRules(for: store)
            if store.showMediaFloatingButton && !activeTabIsHome {
                webController.scanMedia(blockedPatterns: patterns)
            }
        }
        .sheet(isPresented: Binding(
            get: { groupPickerTabID != nil },
            set: { if !$0 { groupPickerTabID = nil } }
        )) {
            if let tabID = groupPickerTabID, let tab = store.tabs.first(where: { $0.id == tabID }) {
                GroupPickerSheet(store: store, tab: tab) { message in
                    showQuickNotice(message)
                }
            }
        }
        .sheet(isPresented: $showTabs) {
            TabsSheet(store: store, liveTabIDs: webPool.liveTabIDs, activePiPTabID: webPool.activePiPTabID)
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(store: store, onTriggerPiP: {
                if let activeID = store.activeTabID {
                    webPool.triggerPiP(for: activeID)
                }
            })
        }
        .sheet(isPresented: $showBasecore) {
            BasecoreView(store: store)
        }
        .sheet(isPresented: $showMediaSheet) {
            MediaListSheet(
                urls: webController.detectedMediaURLs,
                onCopy: { msg in showQuickNotice(msg) },
                onBlockPattern: { rawURL in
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
                        webController.detectedMediaURLs.removeAll { store.matchesBlockedMediaPattern($0) }
                        showQuickNotice("Đã chặn mẫu media")
                    } else {
                        showQuickNotice("Mẫu media đã có trong danh sách chặn")
                    }
                },
                onOpenBasecore: {
                    store.pendingMediaURLs.append(contentsOf: webController.detectedMediaURLs)
                    showBasecore = true
                }
            )
        }
        .sheet(isPresented: Binding(
            get: { authPopupWebView != nil },
            set: { if !$0 { authPopupWebView = nil } }
        )) {
            if let popupWV = authPopupWebView {
                AuthPopupSheet(webView: popupWV) {
                    authPopupWebView = nil
                }
            }
        }
        .onAppear {
            webController.onAuthPopup = { popupWV in
                authPopupWebView = popupWV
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
                controller: webController
            )
        }
        .sheet(isPresented: $showBackHistory) {
            BackHistorySheet(entries: backHistorySnapshot) { item in
                webController.go(to: item.item)
            }
        }
        .sheet(isPresented: Binding(
            get: { shareFileURL != nil },
            set: { if !$0 { shareFileURL = nil } }
        )) {
            if let url = shareFileURL {
                ShareSheet(items: [url])
            }
        }
        .alert("Ghi chú lý do Đã check", isPresented: Binding(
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

    private func navigateActiveTab(to raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var tab = store.activeTab else { return }
        URLTextField.dismissKeyboard()
        let target = URLNormalizer.coerceInputToURL(trimmed, engine: store.searchEngine)
        if target.lowercased() != URLNormalizer.homeURL,
           let existing = store.bestExistingTab(matching: target, excluding: tab.id, liveTabIDs: webPool.liveTabIDs, activePiPTabID: webPool.activePiPTabID) {
            let currentHasChildren = !store.childTabs(of: tab.id).isEmpty
            let currentHasGroup = !(tab.groupTag?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            // Nếu đang ở tab con trống (vd: mở từ "Mở tab con mới") và gõ/dán link trùng tab lẻ,
            // kéo tab lẻ đó vào nhánh của tab mẹ rồi đóng tab trống này.
            if tab.isHome, let parentRootID = tab.groupRootID, !currentHasChildren, !currentHasGroup {
                let blankID = tab.id
                if let adopted = store.adoptStandaloneTab(existing, into: parentRootID) {
                    store.activeTabID = adopted.id
                    store.closeTab(blankID)
                    store.showDuplicateToast(for: adopted, customMessage: "Đã đưa vào nhóm", isAdoption: true, canUndo: true)
                    return
                }
                store.activeTabID = existing.id
                store.closeTab(blankID)
                store.showDuplicateToast(for: existing)
                return
            }
            if tab.isHomeFromHold == true && !currentHasChildren && !currentHasGroup {
                let holdID = tab.id
                store.activeTabID = existing.id
                store.closeTab(holdID)
            } else {
                store.activeTabID = existing.id
            }
            store.showDuplicateToast(for: existing)
            return
        }
        tab.urlString = target
        tab.title = target == URLNormalizer.homeURL ? "Trang chủ" : "Đang tải…"
        tab.isHomeFromHold = nil
        tab.prevTabID = nil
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

    private func handleBackTap() {
        URLTextField.dismissKeyboard()
        guard let tab = store.activeTab else { return }
        if tab.isHome {
            if tab.isHomeFromHold == true, let prevID = tab.prevTabID {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                let holdID = tab.id
                if store.tabs.contains(where: { $0.id == prevID }) {
                    store.activeTabID = prevID
                }
                store.closeTab(holdID)
            } else if let parentID = tab.groupRootID, store.childTabs(of: tab.id).isEmpty {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                let childID = tab.id
                if store.tabs.contains(where: { $0.id == parentID }) {
                    store.activeTabID = parentID
                }
                store.closeTab(childID)
            }
            return
        }
        if webController.canGoBack {
            webController.goBack()
        } else if let parentID = tab.groupRootID {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if tab.wasAdopted == true {
                // D1 (F-02): Tab được đưa vào từ tab lẻ -> chỉ quay về tab mẹ, KHÔNG đóng tab
                if store.tabs.contains(where: { $0.id == parentID }) {
                    store.activeTabID = parentID
                }
            } else {
                // Smart Back: ở trang đầu của tab con mới -> đóng tab con và quay về đúng tab mẹ
                let childID = tab.id
                if store.tabs.contains(where: { $0.id == parentID }) {
                    store.activeTabID = parentID
                }
                store.closeTab(childID)
            }
        }
    }

    private var bottomBar: some View {
        HStack(alignment: .center, spacing: 10) {
            // Nút Quay lại dùng UIKit Tap+LongPress (tự đổi sang Smart Back ↩ xanh khi ở đầu Tab con)
            TapAndLongPressButton(
                minimumDuration: 0.38,
                onTap: handleBackTap,
                onLongPress: {
                    guard !activeTabIsHome else { return }
                    let items = webController.backHistoryItems
                    if !items.isEmpty {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        backHistorySnapshot = items
                        showBackHistory = true
                    }
                }
            ) {
                Image(systemName: isSmartBackActive ? (store.activeTab?.wasAdopted == true ? "arrow.uturn.backward.circle" : "arrow.uturn.left") : "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(isSmartBackActive ? .blue : (activeTabIsHome ? .secondary : .primary))
                    .frame(width: 34, height: 34)
                    .background(isSmartBackActive ? Color.blue.opacity(0.14) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .frame(width: 34, height: 36)

            HStack(spacing: 4) {
                if !activeTabIsHome {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        showURLStatusSheet = true
                    } label: {
                        Circle()
                            .fill(urlStatusDotColor)
                            .frame(width: 7, height: 7)
                            .frame(width: 18, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                URLTextField(
                    placeholder: "URL / tìm kiếm",
                    text: $addressText,
                    requestFocus: $focusBottomURL,
                    textAlignment: .center,
                    onEditingChanged: { editing in
                        isURLEditing = editing
                    }
                ) {
                    navigateActiveTab(to: addressText)
                }
            }
            .padding(.leading, activeTabIsHome ? 10 : 4)
            .padding(.trailing, 10)
            .frame(height: 36)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(11)
            .contextMenu {
                Button("Dán & mở", systemImage: "doc.on.clipboard") {
                    if let pasted = UIPasteboard.general.string, !pasted.isEmpty {
                        navigateActiveTab(to: pasted)
                    }
                }
                if !activeTabIsHome {
                    Button("Bật PiP", systemImage: "pip.enter") {
                        if let activeID = store.activeTabID {
                            webPool.triggerPiP(for: activeID)
                        }
                    }
                    Button("Copy link sạch", systemImage: "link") {
                        let live = currentLiveURL()
                        UIPasteboard.general.string = URLNormalizer.cleanURLForCopy(live)
                        showQuickNotice("Đã copy link sạch")
                    }
                    Button("Thêm vào nhóm", systemImage: "folder.badge.plus") {
                        if let tab = store.activeTab {
                            groupPickerTabID = tab.id
                        }
                    }
                    if store.containsBookmark(urlString: currentLiveURL()) {
                        Button("Xóa dấu trang", systemImage: "star.slash") {
                            let norm = URLNormalizer.normalize(currentLiveURL())
                            if let item = store.bookmarks.first(where: { URLNormalizer.normalize($0.urlString) == norm }) {
                                store.removeBookmark(item.id)
                                showQuickNotice("Đã xóa khỏi dấu trang")
                            }
                        }
                    } else {
                        Button("Thêm dấu trang", systemImage: "star") {
                            let live = currentLiveURL()
                            let title = store.activeTab?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            let fallback = store.activeTab?.domain ?? live
                            store.addBookmark(title: (title.isEmpty || title == "Đang tải…") ? fallback : title, urlString: live)
                            showQuickNotice("Đã thêm dấu trang")
                        }
                    }
                    Button("Đóng", systemImage: "xmark.circle", role: .destructive) {
                        if let tab = store.activeTab {
                            store.closeTab(tab.id)
                        }
                    }
                    Button("Đóng & Đã check", systemImage: "checkmark.circle") {
                        if var tab = store.activeTab {
                            let live = currentLiveURL()
                            tab.urlString = live
                            store.closeAndMarkCheckedImmediate(tab)
                        }
                    }
                }
            }

            // Nút Tabs vuông dùng UIKit Tap+LongPress (cố định khung 34x36 để không nhô khi bật phím)
            TapAndLongPressButton(
                minimumDuration: 0.38,
                onTap: {
                    URLTextField.dismissKeyboard()
                    showTabs = true
                },
                onLongPress: {
                    guard !activeTabIsHome, let current = store.activeTab else { return }
                    URLTextField.dismissKeyboard()
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    store.openNewTab(
                        urlString: URLNormalizer.homeURL,
                        title: "Trang chủ",
                        activate: true,
                        isHomeFromHold: true,
                        prevTabID: current.id
                    )
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                        focusHomeSearch = true
                    }
                }
            ) {
                ZStack(alignment: .topTrailing) {
                    Text("\(store.tabs.count)")
                        .font(.caption.bold())
                        .frame(width: 28, height: 28)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary, lineWidth: 1.5))
                    if store.duplicateTabCount > 0 {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 9, height: 9)
                            .offset(x: 3, y: -3)
                    }
                }
                .frame(width: 34, height: 36)
            }
            .frame(width: 34, height: 36)

            Button {
                showSettings = true
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 18))
                    .frame(width: 32, height: 36)
            }
        }
        .frame(height: 52)
        .padding(.horizontal, 10)
        .background(Color(.systemBackground))
    }
}

struct BackHistorySheet: View {
    let entries: [HistoryEntry]
    var onSelect: (HistoryEntry) -> Void
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationView {
            List(entries) { entry in
                Button {
                    onSelect(entry)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title).font(.subheadline).lineLimit(1)
                        Text(entry.urlString).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                    }
                }
            }
            .navigationTitle("Lịch sử tab")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}

enum TabFilterSection: String, CaseIterable, Identifiable {
    case all = "Tất cả"
    case group = "Nhóm thẻ"
    case domain = "Domain"
    var id: String { rawValue }
}

/// Bảng chọn nhóm thẻ tùy chỉnh (dùng chung cho nhấn giữ thanh URL & nhấn giữ thẻ tab).
struct GroupPickerSheet: View {
    @ObservedObject var store: BrowserStore
    let tab: BrowserTab
    var onDone: ((String) -> Void)? = nil
    @Environment(\.dismiss) var dismiss
    @State private var newGroupName = ""

    private var currentGroup: String? {
        store.tabs.first(where: { $0.id == tab.id })?.groupTag
    }

    var body: some View {
        NavigationView {
            List {
                Section("Tạo nhóm mới") {
                    HStack(spacing: 8) {
                        TextField("Nhập tên nhóm…", text: $newGroupName)
                            .submitLabel(.done)
                            .onSubmit { saveNewGroup() }
                        Button("Thêm") {
                            saveNewGroup()
                        }
                        .disabled(newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if !store.availableGroups.isEmpty {
                    Section("Nhóm có sẵn") {
                        ForEach(store.availableGroups, id: \.self) { group in
                            Button {
                                store.assignGroup(group, to: tab.id)
                                onDone?("Đã thêm vào \"\(group)\"")
                                dismiss()
                            } label: {
                                HStack {
                                    Text(group)
                                        .foregroundColor(.primary)
                                    Spacer()
                                    if currentGroup?.caseInsensitiveCompare(group) == .orderedSame {
                                        Image(systemName: "checkmark")
                                            .foregroundColor(.blue)
                                            .font(.subheadline.bold())
                                    }
                                }
                            }
                        }
                    }
                }

                if let existing = currentGroup, !existing.isEmpty {
                    Section {
                        Button("Bỏ khỏi nhóm \"\(existing)\"", role: .destructive) {
                            store.assignGroup(nil, to: tab.id)
                            onDone?("Đã bỏ khỏi nhóm")
                            dismiss()
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Thêm vào nhóm thẻ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }

    private func saveNewGroup() {
        let trimmed = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.assignGroup(trimmed, to: tab.id)
        onDone?("Đã thêm vào \"\(trimmed)\"")
        dismiss()
    }
}

/// Trình quản lý Tab v0.2.4:
/// - Giữ giao diện `.insetGrouped` gốc của iOS.
/// - Mặc định sắp theo thời gian mới mở (`createdAt`) lên đầu; tab con luôn đi cùng tab mẹ.
/// - Nhóm chứa tab đang mở tự bung ra, kéo lên đầu và đánh dấu bằng chấm xanh (không hiện chữ "Đang mở").
/// - Thanh lọc gom 2 mục lớn: Nhóm thẻ | Domain (kèm Tất cả).
/// - Không có `#id`, không có trái tim Yêu thích, không có nút `⋯` trên thẻ tab (chỉ nhấn giữ).
/// - Tên nhóm nằm ở cuối bên phải (trước mũi tên gập / nút `×`); tiêu đề & URL dài tự cắt `…` cách một khoảng.
struct TabsSheet: View {
    @ObservedObject var store: BrowserStore
    var liveTabIDs: Set<UUID> = []
    var activePiPTabID: UUID? = nil
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var scenePhase
    @State private var searchText = ""
    @State private var filterSection: TabFilterSection = .all
    @State private var selectedChip: String = ""
    @State private var collapsedParents: Set<UUID> = []
    @State private var groupTargetTab: BrowserTab?
    @State private var confirmCloseParent: BrowserTab?
    @State private var didInitExpand = false
    /// Hàng đợi ẩn tạm tab (LIFO batch để Hoàn tác cả nhánh hoặc từng thẻ mà không bị khựng WKWebView giữa chừng)
    @State private var pendingDeleteBatches: [[UUID]] = []

    private var pendingDeletedIDs: Set<UUID> {
        Set(pendingDeleteBatches.flatMap { $0 })
    }

    private func stageDelete(_ ids: [UUID]) {
        let filtered = ids.filter { !pendingDeletedIDs.contains($0) }
        guard !filtered.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.easeOut(duration: 0.16)) {
            pendingDeleteBatches.append(filtered)
        }
    }

    private func undoLastDelete() {
        guard !pendingDeleteBatches.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
            _ = pendingDeleteBatches.removeLast()
        }
    }

    private func commitPendingDeletes() {
        let allIDs = pendingDeleteBatches.flatMap { $0 }
        guard !allIDs.isEmpty else { return }
        pendingDeleteBatches.removeAll()
        store.closeTabsBatch(allIDs)
    }

    private func visibleChildren(of parentID: UUID) -> [BrowserTab] {
        let hidden = pendingDeletedIDs
        return store.childTabs(of: parentID)
            .filter { !hidden.contains($0.id) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private struct TabCluster: Identifiable {
        let root: BrowserTab
        let children: [BrowserTab]
        let latestAt: Date
        let hasActive: Bool
        var id: UUID { root.id }
    }

    private var activeRootID: UUID? {
        guard let active = store.activeTab else { return nil }
        return store.groupRootID(for: active)
    }

    private var openDomains: [String] {
        var result: [String] = []
        var seen = Set<String>()
        let hidden = pendingDeletedIDs
        for tab in store.tabs where !tab.isHome && !hidden.contains(tab.id) {
            let d = tab.domain
            if seen.insert(d).inserted {
                result.append(d)
            }
        }
        return result.sorted()
    }

    private var chipOptions: [String] {
        switch filterSection {
        case .all: return []
        case .group: return store.activeTabGroups
        case .domain: return openDomains
        }
    }

    private var sortedClusters: [TabCluster] {
        let hidden = pendingDeletedIDs
        let visibleTabs = store.tabs.filter { !hidden.contains($0.id) }
        let tabIDs = Set(visibleTabs.map { $0.id })
        let roots = visibleTabs.filter { tab in
            guard let rootID = tab.groupRootID else { return true }
            return !tabIDs.contains(rootID)
        }
        let activeID = store.activeTabID
        let currentRootID = activeRootID

        var clusters = roots.map { root -> TabCluster in
            let children = visibleTabs.filter { $0.groupRootID == root.id }.sorted { $0.createdAt > $1.createdAt }
            let latestAt = children.reduce(root.createdAt) { max($0, $1.createdAt) }
            let hasActive = (root.id == currentRootID) || (root.id == activeID) || children.contains(where: { $0.id == activeID })
            return TabCluster(root: root, children: children, latestAt: latestAt, hasActive: hasActive)
        }

        if filterSection == .group, !selectedChip.isEmpty {
            clusters = clusters.filter { cluster in
                let rootMatch = cluster.root.groupTag?.caseInsensitiveCompare(selectedChip) == .orderedSame
                let childMatch = cluster.children.contains { $0.groupTag?.caseInsensitiveCompare(selectedChip) == .orderedSame }
                return rootMatch || childMatch
            }
        } else if filterSection == .domain, !selectedChip.isEmpty {
            clusters = clusters.filter { cluster in
                cluster.root.domain == selectedChip || cluster.children.contains { $0.domain == selectedChip }
            }
        }

        return clusters.sorted { lhs, rhs in
            if lhs.hasActive != rhs.hasActive { return lhs.hasActive }
            return lhs.latestAt > rhs.latestAt
        }
    }

    var body: some View {
        NavigationView {
            List {
                if store.duplicateTabCount > 0 {
                    Button {
                        commitPendingDeletes()
                        _ = store.removeDuplicateTabs(liveTabIDs: liveTabIDs, activePiPTabID: activePiPTabID)
                    } label: {
                        Label("Dọn \(store.duplicateTabCount) tab trùng (ưu tiên giữ PiP & trong hệ thống)", systemImage: "sparkles")
                            .foregroundColor(.orange)
                            .font(.subheadline.weight(.semibold))
                    }
                }

                if searchText.isEmpty {
                    filterHeaderSection
                }

                if !searchText.isEmpty {
                    let hidden = pendingDeletedIDs
                    let matched = store.tabs
                        .filter {
                            !hidden.contains($0.id) && (
                                $0.title.localizedCaseInsensitiveContains(searchText) ||
                                $0.urlString.localizedCaseInsensitiveContains(searchText) ||
                                ($0.groupTag?.localizedCaseInsensitiveContains(searchText) == true)
                            )
                        }
                        .sorted { $0.createdAt > $1.createdAt }
                    Section("Kết quả tìm kiếm (\(matched.count))") {
                        ForEach(matched) { tab in
                            tabRow(tab, isChild: tab.groupRootID != nil, childCount: 0, isExpanded: false)
                        }
                    }
                } else if sortedClusters.isEmpty {
                    Text(filterSection == .group ? "Chưa có thẻ nào trong nhóm này." : "Không có thẻ nào khớp.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 20)
                } else {
                    ForEach(sortedClusters) { cluster in
                        let isExpanded = !collapsedParents.contains(cluster.root.id)
                        Section {
                            tabRow(cluster.root, isChild: false, childCount: cluster.children.count, isExpanded: isExpanded)
                            if isExpanded {
                                ForEach(cluster.children) { child in
                                    tabRow(child, isChild: true, childCount: 0, isExpanded: false)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .compactSectionSpacing()
            .searchable(text: $searchText, prompt: "Tìm tab…")
            .onAppear {
                if !didInitExpand {
                    didInitExpand = true
                    // Mặc định thu gọn tất cả cụm, CHỈ bung cụm tab mẹ đang mở
                    collapsedParents = Set(sortedClusters.filter { !$0.hasActive }.map { $0.root.id })
                }
            }
            .onDisappear {
                commitPendingDeletes()
            }
            .onChange(of: scenePhase) { phase in
                if phase == .background {
                    commitPendingDeletes()
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !pendingDeleteBatches.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "trash.slash")
                            .foregroundColor(.white.opacity(0.9))
                        Text("Đã ẩn \(pendingDeletedIDs.count) thẻ")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                        Spacer()
                        Button("Hoàn tác") {
                            undoLastDelete()
                        }
                        .font(.subheadline.bold())
                        .foregroundColor(.yellow)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Color(white: 0.16).opacity(0.96))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .confirmationDialog(
                "Đóng tab mẹ này?",
                isPresented: Binding(
                    get: { confirmCloseParent != nil },
                    set: { if !$0 { confirmCloseParent = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let parent = confirmCloseParent {
                    let children = visibleChildren(of: parent.id)
                    let count = children.count
                    Button("Đóng cả nhánh (\(count + 1))", role: .destructive) {
                        stageDelete([parent.id] + children.map { $0.id })
                        confirmCloseParent = nil
                    }
                    Button("Đóng & đánh dấu cả nhánh Đã check") {
                        commitPendingDeletes()
                        store.closeGroup(rootID: parent.id, markChecked: true)
                        confirmCloseParent = nil
                    }
                    Button("Chỉ đóng tab mẹ (đôn tab con lên)") {
                        stageDelete([parent.id])
                        confirmCloseParent = nil
                    }
                    Button("Hủy", role: .cancel) {
                        confirmCloseParent = nil
                    }
                }
            } message: {
                if let parent = confirmCloseParent {
                    let count = visibleChildren(of: parent.id).count
                    Text("Tab mẹ đang chứa \(count) tab con. Chọn cách đóng để tránh xóa nhầm.")
                }
            }
            .navigationTitle("Tab (\(max(0, store.tabs.count - pendingDeletedIDs.count)))")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Tab mới") {
                        commitPendingDeletes()
                        store.openNewTab(urlString: URLNormalizer.homeURL, title: "Trang chủ", activate: true, groupRootID: nil)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Xong") {
                        commitPendingDeletes()
                        dismiss()
                    }
                }
            }
            .sheet(item: $groupTargetTab) { tab in
                GroupPickerSheet(store: store, tab: tab)
            }
        }
    }

    private var filterHeaderSection: some View {
        Section {
            Picker("Bộ lọc", selection: $filterSection) {
                ForEach(TabFilterSection.allCases) { sec in
                    Text(sec.rawValue).tag(sec)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: filterSection) { newSection in
                if newSection == .all {
                    selectedChip = ""
                } else {
                    selectedChip = chipOptions.first ?? ""
                }
            }

            if filterSection != .all {
                if chipOptions.isEmpty {
                    Text(filterSection == .group ? "Nhấn giữ thẻ tab hoặc thanh URL để tạo nhóm thẻ đầu tiên." : "Chưa có tên miền nào đang mở.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(chipOptions, id: \.self) { option in
                                let isSelected = (selectedChip == option)
                                Button {
                                    selectedChip = option
                                } label: {
                                    Text(option)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(isSelected ? Color.blue : Color(.tertiarySystemFill))
                                        .foregroundColor(isSelected ? .white : .primary)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private func tabRow(_ tab: BrowserTab, isChild: Bool, childCount: Int, isExpanded: Bool) -> some View {
        let isActive = store.activeTabID == tab.id
        return HStack(spacing: 8) {
            if isChild {
                Image(systemName: "arrow.turn.down.right")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.leading, 10)
            }
            if isActive {
                Circle()
                    .fill(Color.blue)
                    .frame(width: 7, height: 7)
            }

            Button {
                commitPendingDeletes()
                store.activeTabID = tab.id
                dismiss()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tab.title.isEmpty ? tab.domain : tab.title)
                        .font(isActive ? .subheadline.bold() : .subheadline)
                        .foregroundColor(isActive ? .blue : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(tab.urlString)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let group = tab.groupTag, !group.isEmpty {
                Text(group)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.orange)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .lineLimit(1)
                    .frame(maxWidth: 100, alignment: .trailing)
            }

            if !isChild && childCount > 0 {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        if collapsedParents.contains(tab.id) {
                            collapsedParents.remove(tab.id)
                        } else {
                            collapsedParents.insert(tab.id)
                        }
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.bold())
                        .foregroundColor(.secondary)
                        .frame(width: 30, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }

            // v0.2.15: Đã bỏ nút × trên dòng tab (dùng vuốt trái để đóng tab lẻ/con, hoặc menu nhấn giữ cho nhóm có tab con).
        }
        .listRowInsets(EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 10))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if isChild || childCount == 0 {
                Button(role: .destructive) {
                    stageDelete([tab.id])
                } label: {
                    Label("Đóng", systemImage: "xmark.circle.fill")
                }
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if (isChild || childCount == 0) && !tab.isHome {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    store.closeAndMarkCheckedImmediate(tab)
                } label: {
                    Label("Đã check", systemImage: "checkmark.circle.fill")
                }
                .tint(.green)
            }
        }
        .contextMenu {
            Button("Thêm vào nhóm thẻ", systemImage: "folder.badge.plus") {
                groupTargetTab = tab
            }
            if !tab.isHome {
                Button("Đóng & Đã check", systemImage: "checkmark.circle") {
                    store.closeAndMarkCheckedImmediate(tab)
                    dismiss()
                }
                Button("Copy link sạch", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = URLNormalizer.cleanURLForCopy(tab.urlString)
                }
            }
            if isChild {
                Button("Tách khỏi tab mẹ", systemImage: "arrow.up.right.square") {
                    store.detachChildTab(tab.id)
                }
            } else {
                let childrenCount = store.childTabs(of: tab.id).count
                Button("Mở tab con mới", systemImage: "plus.rectangle.on.rectangle") {
                    store.openNewTab(urlString: URLNormalizer.homeURL, title: "Trang chủ", activate: true, groupRootID: tab.id)
                    dismiss()
                }
                if childrenCount > 0 {
                    Button("Copy toàn bộ URL của nhánh", systemImage: "doc.on.doc.fill") {
                        UIPasteboard.general.string = store.exportGroupURLs(rootID: tab.id)
                    }
                    Button("Đánh dấu cả nhánh Đã check", systemImage: "checkmark.circle.fill") {
                        store.closeGroup(rootID: tab.id, markChecked: true)
                    }
                    Button("Đóng cả nhánh (\(childrenCount + 1))", systemImage: "trash", role: .destructive) {
                        store.closeGroup(rootID: tab.id, markChecked: false)
                    }
                }
            }
        }
    }
}

struct BasecoreView: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) var dismiss

    private var linkedIndexURL: URL? {
        guard let folder = store.resolveBasecoreFolderURL() else { return nil }
        let candidate = folder.appendingPathComponent("index.html")
        let accessing = folder.startAccessingSecurityScopedResource()
        let exists = FileManager.default.fileExists(atPath: candidate.path)
        if accessing { folder.stopAccessingSecurityScopedResource() }
        return exists ? folder : nil
    }

    private var localIndexURL: URL? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let candidate = docs.appendingPathComponent("Basecore/index.html")
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    var body: some View {
        NavigationView {
            VStack {
                if let folder = linkedIndexURL {
                    ScopedLocalFileWebView(folderURL: folder, fileName: "index.html")
                } else if let url = localIndexURL {
                    LocalFileWebView(fileURL: url)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "folder.badge.plus")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Text("Basecore (Chỉ đọc)")
                            .font(.headline)
                        Text("Vào Cài đặt → Liên kết thư mục Basecore để trỏ thẳng vào vault-secure của Scriptable (không cần chép tay), hoặc chép bản backup vào Documents/Basecore.")
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .foregroundColor(.secondary)
                            .padding(.horizontal)
                    }
                }
            }
            .navigationTitle("Basecore (Chỉ đọc)")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}

struct LocalFileWebView: UIViewRepresentable {
    let fileURL: URL
    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView()
        wv.loadFileURL(fileURL, allowingReadAccessTo: fileURL.deletingLastPathComponent())
        return wv
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct ScopedLocalFileWebView: UIViewRepresentable {
    let folderURL: URL
    let fileName: String

    func makeCoordinator() -> Coordinator { Coordinator(folderURL: folderURL) }

    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView()
        let started = folderURL.startAccessingSecurityScopedResource()
        context.coordinator.didStartAccessing = started
        let indexURL = folderURL.appendingPathComponent(fileName)
        wv.loadFileURL(indexURL, allowingReadAccessTo: folderURL)
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        if coordinator.didStartAccessing {
            coordinator.folderURL.stopAccessingSecurityScopedResource()
            coordinator.didStartAccessing = false
        }
    }

    final class Coordinator {
        let folderURL: URL
        var didStartAccessing = false
        init(folderURL: URL) { self.folderURL = folderURL }
    }
}

struct SettingsSheet: View {
    @ObservedObject var store: BrowserStore
    var onTriggerPiP: (() -> Void)? = nil
    @Environment(\.dismiss) var dismiss
    @State private var importText = ""
    @State private var statusMsg = ""
    @State private var openRouterKey = ""
    @State private var aiStudioKey = ""
    @State private var aiStatusMsg = ""

    @State private var extStatusMsg = ""
    @State private var installedExtInfo = BridgeManager.installedXamvnInfo() ?? "Chưa cài"

    enum ActivePicker: Identifiable {
        case extJS
        case basecoreFolder
        var id: Int { self == .extJS ? 1 : 2 }
    }
    @State private var activePicker: ActivePicker?
    @State private var basecoreStatusMsg = ""
    @State private var showClearAllConfirm = false
    @State private var showUnlinkBasecoreConfirm = false
    @State private var showClearKeysConfirm = false

    var body: some View {
        NavigationView {
            Form {
                Section("Tìm kiếm") {
                    Picker("Tìm kiếm chữ", selection: $store.searchEngine) {
                        ForEach(SearchEngine.allCases) { engine in
                            Text(engine.rawValue).tag(engine)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text("Mặc định Google. Tìm hình ảnh (Yandex Images / Bing Visual) nằm ở nút Camera cạnh thanh search trang chủ.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                Section("Chặn quảng cáo") {
                    Picker("Chế độ", selection: $store.adBlockMode) {
                        ForEach(AdBlockMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle("Hiện nút chặn tên miền khi nhấn giữ", isOn: $store.showBlockDomainMenu)

                    NavigationLink {
                        BlacklistSettingsView(store: store)
                    } label: {
                        HStack {
                            Text("Danh sách chặn riêng")
                            Spacer()
                            Text("\(store.blockedAdDomains.count + store.blockedMediaPatterns.count)")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Section("Extension (XamVN)") {
                    HStack {
                        Text("Trạng thái")
                        Spacer()
                        Text(installedExtInfo)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Button("Nhập Extension (.js)") {
                        activePicker = .extJS
                    }
                    if !extStatusMsg.isEmpty {
                        Text(extStatusMsg).font(.caption).foregroundColor(.green)
                    }
                }

                Section("Basecore / Scriptable (Chỉ đọc)") {
                    HStack {
                        Text("Thư mục liên kết")
                        Spacer()
                        Text(store.basecoreBookmarkName ?? "Chưa liên kết")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Button("Liên kết thư mục Basecore (chỉ đọc)") {
                        activePicker = .basecoreFolder
                    }
                    if store.basecoreBookmarkName != nil {
                        Button("Hủy liên kết thư mục", role: .destructive) {
                            showUnlinkBasecoreConfirm = true
                        }
                    }
                    Toggle("Hiện nút nổi Media (cho v0.3)", isOn: $store.showMediaFloatingButton)
                    if !basecoreStatusMsg.isEmpty {
                        Text(basecoreStatusMsg).font(.caption).foregroundColor(.green)
                    }
                }

                Section("AI cho Extension (lưu iOS Keychain)") {
                    SecureField("OpenRouter API Key (sk-or-...)", text: $openRouterKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    SecureField("Google AI Studio Key (AIza...)", text: $aiStudioKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    Button("Lưu API key") {
                        let bothEmpty = openRouterKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                                        aiStudioKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        if bothEmpty && !KeychainStore.shared.activeProviders().isEmpty {
                            showClearKeysConfirm = true
                        } else {
                            KeychainStore.shared.saveKey(openRouterKey, for: .openrouter)
                            KeychainStore.shared.saveKey(aiStudioKey, for: .googleAIStudio)
                            let active = KeychainStore.shared.activeProviders()
                            aiStatusMsg = active.isEmpty ? "Đã xóa hết API key." : "Đã lưu cục bộ: \(active.joined(separator: ", "))."
                        }
                    }
                    if !aiStatusMsg.isEmpty {
                        Text(aiStatusMsg).font(.caption).foregroundColor(.green)
                    }
                    Text("API key chỉ giữ trong Keychain trên máy, không bao giờ truyền sang JS và không đưa lên GitHub.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                Section("Hành vi tab & Video") {
                    Picker("Đóng tab đang mở", selection: $store.closeTabJumpMode) {
                        ForEach(CloseTabJumpMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(store.closeTabJumpMode == .recent
                         ? "Đóng tab đang mở (hoặc Đóng & Đã check) sẽ nhảy về tab bạn vừa xem gần đây nhất."
                         : "Ưu tiên nhảy về tab mẹ của tab con đang đóng; nếu tab mẹ đã đóng sẽ quay về tab vừa xem gần đây.")
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    Toggle("Tự chuyển PiP khi vào toàn màn hình", isOn: $store.autoPiPOnFullscreen)
                    Text("Mặc định tắt. Hỗ trợ cả iframe; kết quả thử nghiệm được ghi vào nhật ký chẩn đoán PiP.")
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    Picker("Tốc độ PiP", selection: $store.pipSpeed2x) {
                        Text("1x").tag(false)
                        Text("2x").tag(true)
                    }
                    .pickerStyle(.segmented)

                    Picker("Chỉ báo mạng", selection: $store.networkOverlayMode) {
                        ForEach(NetworkOverlayMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    if let trigger = onTriggerPiP {
                        Button("Thử bật PiP cho tab hiện tại") {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                trigger()
                            }
                        }
                    }

                    NavigationLink {
                        PiPLogView()
                    } label: {
                        Label("Nhật ký chẩn đoán PiP", systemImage: "ladybug")
                    }
                }

                Section("Đã check & cảnh báo trùng") {
                    NavigationLink {
                        CheckedListView(store: store)
                    } label: {
                        HStack {
                            Label("Đã check", systemImage: "checkmark.circle.fill")
                                .foregroundColor(.primary)
                            Spacer()
                            Text("\(store.checkedEntries.count)")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                    }

                    Toggle("Nhắc link đã từng đóng", isOn: $store.trackClosedHistory)
                    Text("Mặc định tắt trong lúc xếp lại URL từ Cốc Cốc/Safari. Khi tắt sẽ ngừng ghi luôn vào kho phụ; mục Đã check vẫn hoạt động bình thường.")
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    if store.trackClosedHistory || store.closedHistoryCount > 0 {
                        HStack {
                            Text("Kho phụ đã đóng")
                            Spacer()
                            Text("\(store.closedHistoryCount) link")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    if store.closedHistoryCount > 0 {
                        Button("Xóa lịch sử đã đóng", role: .destructive) {
                            store.clearClosedHistory()
                            statusMsg = "Đã xóa lịch sử link đã đóng."
                        }
                    }
                }

                Section("Nhập / Xuất danh sách URL (.txt)") {
                    TextField("Dán danh sách link vào đây…", text: $importText, axis: .vertical)
                        .lineLimit(3...6)
                    Button("Nhập & tự lọc trùng") {
                        let count = store.importURLsFromText(importText)
                        statusMsg = "Đã thêm \(count) tab mới."
                        importText = ""
                    }
                    Button("Copy toàn bộ tab đang mở") {
                        UIPasteboard.general.string = store.exportTabsAsText()
                        statusMsg = "Đã copy \(store.tabs.count) link."
                    }
                    Button("Copy danh sách Đã check") {
                        UIPasteboard.general.string = store.exportCheckedAsText()
                        statusMsg = "Đã copy \(store.checkedEntries.count) mục Đã check."
                    }
                    if !statusMsg.isEmpty {
                        Text(statusMsg).font(.caption).foregroundColor(.green)
                    }
                }

                Section {
                    Button("Xóa toàn bộ tab & Đã check", role: .destructive) {
                        showClearAllConfirm = true
                    }
                }
            }
            .navigationTitle("Cài đặt")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Xong") { dismiss() }
                }
            }
            .onAppear {
                openRouterKey = KeychainStore.shared.getKey(for: .openrouter) ?? ""
                aiStudioKey = KeychainStore.shared.getKey(for: .googleAIStudio) ?? ""
                installedExtInfo = BridgeManager.installedXamvnInfo() ?? "Chưa cài"
            }
            .sheet(item: $activePicker) { picker in
                DocumentPickerSheet(
                    contentTypes: picker == .extJS ? [.javaScript, .sourceCode, .plainText] : [.folder]
                ) { url in
                    switch picker {
                    case .extJS:
                        switch BridgeManager.importXamvnBundle(from: url) {
                        case .success(let msg):
                            extStatusMsg = msg
                            installedExtInfo = BridgeManager.installedXamvnInfo() ?? "Đã cài"
                        case .failure(let err):
                            extStatusMsg = "Lỗi nhập file: \(err.localizedDescription)"
                        }
                    case .basecoreFolder:
                        let accessing = url.startAccessingSecurityScopedResource()
                        let hasIndex = FileManager.default.fileExists(atPath: url.appendingPathComponent("index.html").path)
                        if accessing { url.stopAccessingSecurityScopedResource() }
                        if store.saveBasecoreFolderBookmark(url: url) {
                            basecoreStatusMsg = hasIndex
                                ? "Đã liên kết chỉ đọc: \(url.lastPathComponent) (có index.html)."
                                : "Đã liên kết: \(url.lastPathComponent) (chưa thấy index.html bên trong)."
                        } else {
                            basecoreStatusMsg = "Không lưu được quyền truy cập thư mục."
                        }
                    }
                }
            }
            .confirmationDialog("Xóa toàn bộ dữ liệu?", isPresented: $showClearAllConfirm, titleVisibility: .visible) {
                Button("Xóa toàn bộ", role: .destructive) {
                    store.clearAllData()
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("Thao tác này xóa hết tab đang mở và danh sách Đã check.")
            }
            .confirmationDialog("Hủy liên kết thư mục Basecore?", isPresented: $showUnlinkBasecoreConfirm, titleVisibility: .visible) {
                Button("Hủy liên kết", role: .destructive) {
                    store.clearBasecoreFolderBookmark()
                    basecoreStatusMsg = "Đã hủy liên kết (sẽ quay về Documents/Basecore nếu có)."
                }
                Button("Giữ lại", role: .cancel) {}
            }
            .confirmationDialog("Xóa toàn bộ API key đã lưu?", isPresented: $showClearKeysConfirm, titleVisibility: .visible) {
                Button("Xóa hết key", role: .destructive) {
                    KeychainStore.shared.saveKey("", for: .openrouter)
                    KeychainStore.shared.saveKey("", for: .googleAIStudio)
                    aiStatusMsg = "Đã xóa hết API key."
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("Cả 2 ô API key đang trống. Bấm Lưu sẽ xóa key trong Keychain.")
            }
        }
    }
}

private struct CheckedListView: View {
    @ObservedObject var store: BrowserStore
    @State private var copiedNotice = false

    private var dateFormatter: DateFormatter {
        let df = DateFormatter()
        df.dateFormat = "dd/MM/yyyy"
        return df
    }

    var body: some View {
        List {
            if store.checkedEntries.isEmpty {
                Text("Chưa có link Đã check nào. Nhấn giữ dòng tab trong trình quản lý Tab để Đóng & Đã check (toast bút chì 2s trên cao).")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } else {
                ForEach(store.checkedEntries) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.displayURL)
                            .font(.subheadline)
                            .lineLimit(2)
                        HStack(spacing: 6) {
                            Text(dateFormatter.string(from: entry.checkedAt))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            if !entry.note.isEmpty {
                                Text("· \(entry.note)")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onDelete { offsets in
                    store.checkedEntries.remove(atOffsets: offsets)
                    store.saveState()
                }
            }
        }
        .navigationTitle("Đã check (\(store.checkedEntries.count))")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    UIPasteboard.general.string = store.exportCheckedAsText()
                    copiedNotice = true
                } label: {
                    Image(systemName: copiedNotice ? "checkmark" : "doc.on.doc")
                }
                .disabled(store.checkedEntries.isEmpty)
            }
        }
    }
}


private struct PiPLogView: View {
    @ObservedObject private var logger = PiPLogger.shared
    @State private var copiedNotice = false

    var body: some View {
        List {
            Section {
                Text("Chỉ ghi sự kiện kỹ thuật & mã tab ẩn danh (tab#XXXX). Không ghi URL, tên miền hay tiêu đề web.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Section("Sự kiện gần nhất (\(logger.entries.count))") {
                if logger.entries.isEmpty {
                    Text("Chưa có sự kiện PiP nào.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(Array(logger.entries.reversed().enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(.vertical, 1)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Log PiP")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button("Xóa", role: .destructive) {
                    logger.clear()
                    copiedNotice = false
                }
                .disabled(logger.entries.isEmpty)

                Button {
                    UIPasteboard.general.string = logger.exportText()
                    copiedNotice = true
                } label: {
                    Image(systemName: copiedNotice ? "checkmark" : "doc.on.doc")
                }
            }
        }
    }
}

extension View {
    @ViewBuilder
    func compactSectionSpacing() -> some View {
        if #available(iOS 17.0, *) {
            self.listSectionSpacing(6)
        } else {
            self
        }
    }
}


/// UIKit document picker wrapper (tránh lỗi SwiftUI bỏ qua .fileImporter thứ 2 trên cùng Form).
private struct DocumentPickerSheet: UIViewControllerRepresentable {
    var contentTypes: [UTType]
    var onPick: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: DocumentPickerSheet
        init(_ parent: DocumentPickerSheet) {
            self.parent = parent
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first {
                parent.onPick(url)
            }
            parent.dismiss()
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.dismiss()
        }
    }
}


private struct MediaListSheet: View {
    let urls: [String]
    var onCopy: (String) -> Void
    var onBlockPattern: (String) -> Void
    var onOpenBasecore: () -> Void
    @Environment(\.dismiss) private var dismiss

    private func hostLabel(for urlString: String) -> String {
        URL(string: urlString)?.host ?? "stream"
    }

    var body: some View {
        NavigationView {
            List {
                if urls.isEmpty {
                    Text("Chưa bắt được URL stream nào trên trang hiện tại.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(Array(urls.enumerated()), id: \.offset) { _, urlString in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(hostLabel(for: urlString))
                                    .font(.caption.bold())
                                    .foregroundColor(.blue)
                                Text(urlString)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.primary)
                                    .textSelection(.enabled)
                                    .lineLimit(4)
                            }
                            Spacer(minLength: 4)
                            Button {
                                UIPasteboard.general.string = urlString
                                onCopy("Đã copy link stream")
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.subheadline)
                                    .frame(width: 30, height: 30)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            Button(role: .destructive) {
                                onBlockPattern(urlString)
                            } label: {
                                Image(systemName: "hand.raised.slash")
                                    .font(.subheadline)
                                    .frame(width: 30, height: 30)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Media (\(urls.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarLeading) {
                    if !urls.isEmpty {
                        Button("Copy hết") {
                            UIPasteboard.general.string = urls.joined(separator: "\n")
                            onCopy("Đã copy \(urls.count) link")
                        }
                    }
                    Button("Basecore") {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                            onOpenBasecore()
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}


/// v0.2.17: Pill lưu lượng mạng tối giản 1 dòng (chấm trạng thái + tốc độ tải xuống).
struct NetworkOverlayPillView: View {
    @ObservedObject var monitor: NetworkMonitor
    @ObservedObject var controller: WebController
    let onTap: () -> Void

    private var statusColor: Color {
        if controller.isLoadingPage && controller.isStalledWaitingResponse {
            return .gray
        }
        if let err = controller.lastErrorText, !err.isEmpty {
            return .red
        }
        if controller.lastVideoWaiting {
            let buffered = controller.lastVideoBuffered ?? 0
            if buffered < 5.0 {
                return monitor.downBytesPerSec < 1024 ? .red : .orange
            }
        }
        return .green
    }

    var body: some View {
        Button(action: {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onTap()
        }) {
            HStack(spacing: 5) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6, height: 6)
                Text("↓ \(NetworkMonitor.formatSpeed(monitor.downBytesPerSec))")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(.primary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
    }
}

/// v0.2.17: Sheet WKWebView tạm cho popup OAuth (Google / Facebook) giữ nguyên window.opener.
private struct AuthPopupSheet: View {
    let webView: WKWebView
    let onClose: () -> Void

    var body: some View {
        NavigationView {
            AuthPopupRepresentable(webView: webView)
                .navigationTitle("Đăng nhập")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Đóng") { onClose() }
                    }
                }
        }
    }
}

private struct AuthPopupRepresentable: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// v0.2.15: Sheet chi tiết trạng thái URL khi nhấn chấm màu trong ô URL.
struct URLStatusSheet: View {
    let urlString: String
    @ObservedObject var controller: WebController
    @Environment(\.dismiss) private var dismiss

    private var statusText: String {
        if controller.isLoadingPage { return "Đang tải…" }
        if let err = controller.lastErrorText, !err.isEmpty { return err }
        if let code = controller.lastHTTPStatus { return "HTTP \(code)" }
        return "Bình thường"
    }

    var body: some View {
        NavigationView {
            List {
                Section("Trang hiện tại") {
                    Text(urlString)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                    HStack {
                        Text("Trạng thái")
                        Spacer()
                        Text(statusText)
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundColor((controller.lastErrorText != nil || (controller.lastHTTPStatus ?? 200) >= 400) ? .orange : .green)
                    }
                    if let dur = controller.lastLoadDuration {
                        HStack {
                            Text("Thời gian tải")
                            Spacer()
                            Text(String(format: "%.2fs", dur))
                                .font(.system(size: 13, design: .monospaced))
                        }
                    }
                }
                if !controller.redirectChain.isEmpty {
                    Section("Chuỗi chuyển hướng") {
                        ForEach(Array(controller.redirectChain.enumerated()), id: \.offset) { idx, item in
                            Text("\(idx + 1). \(item)")
                                .font(.system(size: 12, design: .monospaced))
                        }
                    }
                }
            }
            .navigationTitle("Trạng thái URL")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// v0.2.15: Popover Chẩn đoán nhanh khi bấm vào pill lưu lượng mạng.
struct NetworkDiagnoseSheet: View {
    @ObservedObject var monitor: NetworkMonitor
    @ObservedObject var controller: WebController
    @Environment(\.dismiss) private var dismiss
    @State private var diagnoseText: String?
    @State private var isDiagnosing = false

    private var videoSummary: String {
        if !controller.isVideoPlaying { return "Không phát" }
        let buf = controller.lastVideoBuffered.map { String(format: "%.1fs", $0) } ?? "—"
        return controller.lastVideoWaiting ? "Waiting · Đệm \(buf)" : "Playing · Đệm \(buf)"
    }

    var body: some View {
        NavigationView {
            List {
                Section {
                    HStack {
                        Text("Đường mạng")
                        Spacer()
                        Text(monitor.pathLabel)
                            .font(.system(size: 13, design: .monospaced))
                    }
                    HStack {
                        Text("Tải xuống / Tải lên")
                        Spacer()
                        Text("↓ \(NetworkMonitor.formatSpeed(monitor.downBytesPerSec))  ↑ \(NetworkMonitor.formatSpeed(monitor.upBytesPerSec))")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    }
                    HStack {
                        Text("Counter en0")
                        Spacer()
                        Text(monitor.en0HasData ? "OK (+\(NetworkMonitor.formatSpeed(Double(monitor.lastEn0Delta) / 1.5)))" : "0 (chưa có)")
                            .font(.system(size: 12, design: .monospaced))
                    }
                    HStack {
                        Text("Counter pdp_ip0")
                        Spacer()
                        Text(monitor.pdpHasData ? "OK (+\(NetworkMonitor.formatSpeed(Double(monitor.lastPdpDelta) / 1.5)))" : "0 (không active)")
                            .font(.system(size: 12, design: .monospaced))
                    }
                    if let dur = controller.lastLoadDuration {
                        HStack {
                            Text("Thời gian tải trang")
                            Spacer()
                            Text(String(format: "%.2fs", dur))
                                .font(.system(size: 12, design: .monospaced))
                        }
                    }
                    HStack {
                        Text("Video hiện tại")
                        Spacer()
                        Text(videoSummary)
                            .font(.system(size: 12, design: .monospaced))
                    }
                }
                if controller.lastVideoWaiting {
                    Section {
                        Button {
                            guard !isDiagnosing else { return }
                            isDiagnosing = true
                            diagnoseText = nil
                            controller.diagnoseVideoLatency { text in
                                diagnoseText = text
                                isDiagnosing = false
                            }
                        } label: {
                            HStack {
                                Spacer()
                                Text(isDiagnosing ? "Đang đo…" : "Bắn 1 lần đo độ trễ (on-demand)")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                            }
                        }
                        if let res = diagnoseText {
                            Text(res)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Chẩn đoán nhanh")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}


/// v0.2.16: Quản lý danh sách đen cục bộ (tên miền banner & mẫu đường dẫn media rác).
private struct BlacklistSettingsView: View {
    @ObservedObject var store: BrowserStore
    @State private var newDomain = ""
    @State private var newPattern = ""
    @State private var notice = ""

    var body: some View {
        List {
            Section {
                Text("Danh sách chỉ lưu cục bộ trên máy, dùng để ẩn banner theo link đích và lọc bỏ video banner khỏi Media (N).")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section("Tên miền banner bị chặn (\(store.blockedAdDomains.count))") {
                HStack(spacing: 8) {
                    TextField("vd: banner-example.com", text: $newDomain)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .submitLabel(.done)
                        .onSubmit { addDomain() }
                    Button("Thêm") { addDomain() }
                        .disabled(newDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if store.blockedAdDomains.isEmpty {
                    Text("Chưa có tên miền nào.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(store.blockedAdDomains, id: \.self) { domain in
                        Text(domain)
                            .font(.system(size: 13, design: .monospaced))
                    }
                    .onDelete { offsets in
                        let targets = offsets.map { store.blockedAdDomains[$0] }
                        targets.forEach { store.removeBlockedAdDomain($0) }
                    }
                }
            }

            Section("Mẫu đường dẫn media rác (\(store.blockedMediaPatterns.count))") {
                HStack(spacing: 8) {
                    TextField("vd: /static/media/banner-", text: $newPattern)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .submitLabel(.done)
                        .onSubmit { addPattern() }
                    Button("Thêm") { addPattern() }
                        .disabled(newPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if store.blockedMediaPatterns.isEmpty {
                    Text("Chưa có mẫu đường dẫn nào.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(store.blockedMediaPatterns, id: \.self) { pattern in
                        Text(pattern)
                            .font(.system(size: 13, design: .monospaced))
                    }
                    .onDelete { offsets in
                        let targets = offsets.map { store.blockedMediaPatterns[$0] }
                        targets.forEach { store.removeBlockedMediaPattern($0) }
                    }
                }
            }

            if !notice.isEmpty {
                Section {
                    Text(notice)
                        .font(.caption)
                        .foregroundColor(.green)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Danh sách chặn riêng")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func addDomain() {
        if let added = store.addBlockedAdDomain(newDomain) {
            notice = "Đã thêm tên miền: \(added)"
            newDomain = ""
        } else {
            notice = "Tên miền không hợp lệ hoặc đã có."
        }
    }

    private func addPattern() {
        if store.addBlockedMediaPattern(newPattern) {
            notice = "Đã thêm mẫu đường dẫn."
            newPattern = ""
        } else {
            notice = "Mẫu trống hoặc đã có."
        }
    }
}