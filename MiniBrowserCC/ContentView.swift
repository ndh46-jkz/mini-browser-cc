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
    @State private var focusHomeSearch = false
    @State private var focusBottomURL = false
    @State private var showTabs = false
    @State private var tabsSheetTiming = SheetTiming()

    private final class SheetTiming {
        var start: Diagnostics.Timing?
    }
    @State private var closeConfirmation: TabCloseConfirmation?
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

    private var activeTabIsParentWithChildren: Bool {
        guard let active = store.activeTab, active.groupRootID == nil else { return false }
        return store.hasChildren(active.id)
    }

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
        guard store.smartBackParent(for: tab) != nil else { return false }
        return webPool.mountedWebView(for: tab.id)?.canGoBack != true
    }

    /// Ưu tiên URL thật trực tiếp từ WKWebView để menu thanh URL không dùng nhầm link cũ.
    private func currentLiveURL() -> String {
        if let tab = store.activeTab, !tab.isHome, let live = webPool.mountedWebView(for: tab.id)?.url?.absoluteString, !live.isEmpty, live != "about:blank" {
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
            webController.detectedMediaURLs.removeAll { store.isBlockedMediaURL($0) }
            showQuickNotice("Đã chặn mẫu media")
        } else {
            showQuickNotice("Mẫu media đã có trong danh sách chặn")
        }
    }

    @ViewBuilder
    private var floatingBottomRightOverlay: some View {
        let showNetPill = store.networkOverlayMode != .off
        let showMediaBtn = store.showMediaFloatingButton && !activeTabIsHome && !webController.detectedMediaURLs.isEmpty
        if showNetPill || showMediaBtn {
            VStack(alignment: .trailing, spacing: 6) {
                if showNetPill {
                    NetworkOverlay(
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

                if let active = store.activeTab, !active.isHome,
                   let document = webPool.extensionTrustRequests[active.id] {
                    Button("Cho phép extension trên trang này") {
                        extensionApproval = ExtensionApproval(tabID: active.id, document: document)
                    }
                    .font(.footnote)
                    .padding(.vertical, 6)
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
                                    guard store.updateMetadata(tabID: changedID, url: newURL, title: newTitle) else { return }
                                    if store.activeTabID == changedID && !isURLEditing && addressText != newURL {
                                        addressText = newURL
                                    }
                                },
                                onOpenInGroup: { [weak store, weak pool = webPool] srcTab, urlStr, activate in
                                    guard let pool else { return }
                                    store?.openChildTab(urlString: urlStr, from: srcTab, activate: activate, liveTabIDs: pool.liveTabIDs, activePiPTabID: pool.activePiPTabID)
                                },
                                onOpenOutside: { [weak store, weak pool = webPool] urlStr, activate in
                                    guard let pool else { return }
                                    store?.openNewTab(urlString: urlStr, title: "Đang tải…", activate: activate, groupRootID: nil, liveTabIDs: pool.liveTabIDs, activePiPTabID: pool.activePiPTabID)
                                },
                                onOpenDuplicate: { [weak store] srcTab, urlStr in
                                    store?.openChildTab(urlString: urlStr, from: srcTab, activate: true, bypassDedup: true)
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

                    floatingBottomRightOverlay
                }

                PageProgressBar(progress: webController.progress, tabID: store.activeTabID, isHome: activeTabIsHome)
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
                    Text("Đã kiểm tra")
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
                        store.selectOpenedToast(opened)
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
            webController.isSelected = { [weak store] id in
                store?.activeTabID == id && store?.activeTab?.isHome == false
            }
            addressText = store.activeTab?.urlString ?? URLNormalizer.homeURL
            store.onTabClosed = { [weak pool = webPool] closedID in
                pool?.remove(tabID: closedID)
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
                guard tabID == store.activeTabID, let view = webPool.mountedWebView(for: tabID),
                      webController.presents(view, tabID: tabID) else { return }
                let last = webController.video.snapshot
                webController.video.update(.init(playing: playing, waiting: waiting, buffered: buffered,
                                                 host: host.isEmpty ? last.host : host))
                Diagnostics.shared.configure([.video: playing ? 1 : 0])
                networkMonitor.update(mode: store.networkOverlayMode, isVideoPlaying: playing)
            }
            networkMonitor.update(mode: store.networkOverlayMode, isVideoPlaying: webController.video.snapshot.playing)
        }
        .onChange(of: store.activeTabID) { _ in
            addressDraftTabID = nil
            isURLEditing = false
            addressText = currentLiveURL()
            URLTextField.dismissKeyboard()
            if store.activeTab?.isHome != false { webController.detach() }
            Diagnostics.shared.configure([.video: 0])
            networkMonitor.update(mode: store.networkOverlayMode, isVideoPlaying: false)
            clearBlockedPopups()
        }
        .onChange(of: activeTabIsHome) { home in
            if home {
                if let id = store.activeTabID { webPool.remove(tabID: id) }
                webController.detach()
            }
        }
        .tabCloseDialog($closeConfirmation, store: store) { choice in
            if choice == .promote { openTabsSheet() }
        }
        .onChange(of: store.autoPiPOnFullscreen) { _ in
            webPool.syncMediaPreferences(for: store)
        }
        .onChange(of: store.pipSpeed2x) { _ in
            webPool.syncMediaPreferences(for: store)
        }
        .onChange(of: store.networkOverlayMode) { mode in
            networkMonitor.update(mode: mode, isVideoPlaying: webController.video.snapshot.playing)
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
            if let tabID = groupPickerTabID, let tab = store.tab(withID: tabID) {
                GroupPickerSheet(store: store, tab: tab) { message in
                    showQuickNotice(message)
                }
            }
        }
        .sheet(isPresented: $showTabs, onDismiss: {
            Diagnostics.shared.count(.tabsSheetClose)
            Diagnostics.shared.configure([.tabSheet: 0, .searchActive: 0])
            store.finishTabClosesAndSave()
        }) {
            TabsSheet(store: store, webPool: webPool)
                .onAppear {
                    Diagnostics.shared.end(.tabsSheet, tabsSheetTiming.start)
                    tabsSheetTiming.start = nil
                }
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
                onBlockPattern: blockMediaPatternFromList,
                onOpenBasecore: {
                    store.pendingMediaURLs.append(contentsOf: webController.detectedMediaURLs)
                    showBasecore = true
                }
            )
        }
        .sheet(isPresented: authPopupPresented) {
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

    private func navigateActiveTab(to raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var tab = store.activeTab else { return }
        URLTextField.dismissKeyboard()
        let target = URLNormalizer.coerceInputToURL(trimmed, engine: store.searchEngine)
        if target.lowercased() != URLNormalizer.homeURL,
           let existing = store.bestExistingTab(matching: target, excluding: tab.id, liveTabIDs: webPool.liveTabIDs, activePiPTabID: webPool.activePiPTabID) {
            let currentHasChildren = store.hasChildren(tab.id)
            let currentHasGroup = !(tab.groupTag?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            // Nếu đang ở tab con trống (vd: mở từ "Mở tab con mới") và gõ/dán link trùng tab lẻ,
            // kéo tab lẻ đó vào nhánh của tab mẹ rồi đóng tab trống này.
            if tab.isHome, let parentRootID = tab.groupRootID, !currentHasChildren, !currentHasGroup {
                let blankID = tab.id
                if let adopted = store.adoptStandaloneTab(existing, into: parentRootID) {
                    store.selectTab(adopted.id)
                    store.closeTransientTab(blankID)
                    store.showDuplicateToast(for: adopted, customMessage: "Đã thêm vào nhóm", isAdoption: true, canUndo: true)
                    return
                }
                store.selectTab(existing.id)
                store.closeTransientTab(blankID)
                store.showDuplicateToast(for: existing)
                return
            }
            if tab.isHomeFromHold == true && !currentHasChildren && !currentHasGroup {
                let holdID = tab.id
                store.selectTab(existing.id)
                store.closeTransientTab(holdID)
            } else {
                store.selectTab(existing.id)
            }
            store.showDuplicateToast(for: existing)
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
        let operation = Diagnostics.shared.begin(operation: true)
        tabsSheetTiming.start = operation
        Diagnostics.shared.point(.tabsToolbar, in: operation)
        Diagnostics.shared.configure([.tabSheet: 1])
        showTabs = true
    }

    private func handleBackTap() {
        URLTextField.dismissKeyboard()
        guard let tab = store.activeTab else { return }
        if tab.isHome {
            if tab.isHomeFromHold == true, let prevID = tab.prevTabID {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                let holdID = tab.id
                if store.tab(withID: prevID) != nil {
                    store.selectTab(prevID)
                }
                store.closeTransientTab(holdID)
            } else if let parentID = store.smartBackParent(for: tab) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                store.selectTab(parentID)
                if store.isNewChild(tab.id) && tab.wasAdopted != true { store.closeTransientTab(tab.id) }
            }
            return
        }
        guard let view = webPool.mountedWebView(for: tab.id) else { return }
        if view.canGoBack {
            view.goBack()
        } else if !view.isLoading, let parentID = store.smartBackParent(for: tab) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            let mayClose = tab.wasAdopted != true && webPool.isAtInitialChildItem(for: tab.id)
            store.selectTab(parentID)
            if mayClose { store.closeTransientTab(tab.id) }
        }
    }

    private enum ToolbarAppearance: Equatable {
        case back(icon: String, smart: Bool, home: Bool)
        case tabs(count: Int, duplicates: Bool)
    }

    private var bottomBar: some View {
        let smartBack = isSmartBackActive
        let backIcon = smartBack ? (store.activeTab?.wasAdopted == true ? "arrow.uturn.backward.circle" : "arrow.uturn.left") : "chevron.left"
        let tabCount = store.tabs.count
        let hasDuplicates = store.duplicateTabCount > 0
        return HStack(alignment: .center, spacing: 6) {
            // Nút Quay lại dùng UIKit Tap+LongPress (tự đổi sang Smart Back ↩ xanh khi ở đầu Tab con)
            TapAndLongPressButton(
                appearance: ToolbarAppearance.back(icon: backIcon, smart: smartBack, home: activeTabIsHome),
                label: "Quay lại",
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
                Image(systemName: backIcon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(smartBack ? .blue : (activeTabIsHome ? .secondary : .primary))
                    .frame(width: 34, height: 34)
                    .background(smartBack ? Color.blue.opacity(0.14) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .frame(width: 44, height: 44)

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
                        if editing { addressDraftTabID = store.activeTabID }
                    }
                ) {
                    guard let draftID = addressDraftTabID, draftID == store.activeTabID else {
                        addressText = currentLiveURL()
                        return
                    }
                    addressDraftTabID = nil
                    navigateActiveTab(to: addressText)
                }
            }
            .padding(.leading, activeTabIsHome ? 10 : 4)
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
                            closeConfirmation = store.requestTabClose(tab.id)
                        }
                    }
                    Button("Đóng & Đã kiểm tra", systemImage: "checkmark.circle") {
                        if let tab = store.activeTab {
                            let live = webController.activeTabID == tab.id ? currentLiveURL() : tab.urlString
                            closeConfirmation = store.requestTabClose(tab.id, checkedURL: live)
                        }
                    }
                }
            }

            // Nút Tabs vuông dùng UIKit Tap+LongPress (cố định khung 34x36 để không nhô khi bật phím)
            TapAndLongPressButton(
                appearance: ToolbarAppearance.tabs(count: tabCount, duplicates: hasDuplicates),
                label: "Tab (\(tabCount))",
                onTap: {
                    URLTextField.dismissKeyboard()
                    openTabsSheet()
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

            Button {
                showSettings = true
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 18))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
        }
        .frame(height: 52)
        .padding(.horizontal, 10)
        .background(Color(.systemBackground))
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
