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

    @State private var addressText: String = ""
    @State private var focusHomeSearch = false
    @State private var focusBottomURL = false
    @State private var showTabs = false
    @State private var showSettings = false
    @State private var showBasecore = false
    @State private var showBackHistory = false
    @State private var backHistorySnapshot: [HistoryEntry] = []

    // Toast "Đã check" 2s + nút bút chì ghi chú (gắn đúng entryID)
    @State private var editingCheckedEntryID: UUID?
    @State private var draftNote: String = ""

    @State private var shareFileURL: URL?
    @State private var blockedPopupURLs: [String] = []
    @State private var popupDismissWorkItem: DispatchWorkItem?
    
    private var activeTabIsHome: Bool {
        store.activeTab?.isHome ?? true
    }

    /// True khi đang ở trang đầu tiên của 1 Tab con -> nút Back chuyển thành Smart Back (đóng tab con & về Tab mẹ).
    private var isSmartBackActive: Bool {
        guard let tab = store.activeTab, !tab.isHome else { return false }
        return tab.groupRootID != nil && !webController.canGoBack
    }

    private var activeChecked: CheckedEntry? {
        guard let url = store.activeTab?.urlString else { return nil }
        return store.checkedEntry(for: url)
    }

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                // Giữ biểu ngữ banner xanh "Đã check" theo yêu cầu
                if let checked = activeChecked {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Đã check")
                                .font(.caption.bold())
                            if !checked.note.isEmpty {
                                Text(checked.note)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.green.opacity(0.12))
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
                                    if store.activeTabID == changedID && addressText != newURL {
                                        addressText = newURL
                                    }
                                },
                                onOpenInGroup: { srcTab, urlStr, activate in
                                    store.openChildTab(urlString: urlStr, from: srcTab, activate: activate)
                                },
                                onOpenOutside: { urlStr, activate in
                                    store.openNewTab(urlString: urlStr, title: "Đang tải…", activate: activate, groupRootID: nil)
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
                                            store.openChildTab(urlString: u, from: current, activate: idx == urlsToOpen.count - 1)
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

                    // Giữ tính năng Media (N) cho tương lai v0.3 nhưng mặc định TẮT trong Cài đặt
                    if store.showMediaFloatingButton && !activeTabIsHome && !webController.detectedMediaURLs.isEmpty {
                        Button {
                            store.pendingMediaURLs.append(contentsOf: webController.detectedMediaURLs)
                            showBasecore = true
                        } label: {
                            Label("Media (\(webController.detectedMediaURLs.count))", systemImage: "film.stack")
                                .font(.caption.bold())
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(.ultraThinMaterial)
                                .clipShape(Capsule())
                                .shadow(radius: 4)
                        }
                        .padding(.trailing, 14)
                        .padding(.bottom, (store.activeTab?.isXamVN == true) ? 68 : 14)
                    }
                }

                Divider()
                bottomBar
            }

            // Toast nổi 2 giây trên cao — không bị tắt bởi chạm chỗ khác, chạm bút chì mới mở nhập lý do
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
                        Image(systemName: "pencil")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(.blue)
                            .frame(width: 30, height: 30)
                            .background(Color.blue.opacity(0.14))
                            .clipShape(Circle())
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
            } else if let opened = store.activeOpenedToast {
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
            }
        }
        .onAppear {
            addressText = store.activeTab?.urlString ?? URLNormalizer.homeURL
            store.onTabClosed = { closedID in
                webPool.remove(tabID: closedID)
            }
        }
        .onChange(of: store.activeTabID) { _ in
            addressText = store.activeTab?.urlString ?? URLNormalizer.homeURL
            webController.detectedMediaURLs = []
            clearBlockedPopups()
        }
        .sheet(isPresented: $showTabs) {
            TabsSheet(store: store)
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(store: store)
        }
        .sheet(isPresented: $showBasecore) {
            BasecoreView(store: store)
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
        guard var tab = store.activeTab else { return }
        let target = URLNormalizer.coerceInputToURL(raw, engine: store.searchEngine)
        tab.urlString = target
        tab.title = target == URLNormalizer.homeURL ? "Trang chủ" : "Đang tải…"
        store.activeTab = tab
        addressText = target
        clearBlockedPopups()
        if target != URLNormalizer.homeURL {
            webController.load(urlString: target, searchEngine: store.searchEngine)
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
        guard let tab = store.activeTab, !tab.isHome else { return }
        if webController.canGoBack {
            webController.goBack()
        } else if let parentID = tab.groupRootID {
            // Smart Back: ở trang đầu của tab con -> đóng tab con và quay về đúng tab mẹ
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            let childID = tab.id
            if store.tabs.contains(where: { $0.id == parentID }) {
                store.activeTabID = parentID
            }
            store.closeTab(childID)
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
                Image(systemName: isSmartBackActive ? "arrow.uturn.left" : "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(isSmartBackActive ? .blue : (activeTabIsHome ? .secondary : .primary))
                    .frame(width: 34, height: 34)
                    .background(isSmartBackActive ? Color.blue.opacity(0.14) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .frame(width: 34, height: 36)

            URLTextField(
                placeholder: "Nhập URL hoặc tìm kiếm",
                text: $addressText,
                requestFocus: $focusBottomURL,
                textAlignment: .center
            ) {
                navigateActiveTab(to: addressText)
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(11)
            .contextMenu {
                Button("Dán & mở ngay", systemImage: "doc.on.clipboard") {
                    if let pasted = UIPasteboard.general.string, !pasted.isEmpty {
                        navigateActiveTab(to: pasted)
                    }
                }
                if !activeTabIsHome {
                    Button("Copy link sạch", systemImage: "link") {
                        UIPasteboard.general.string = URLNormalizer.cleanURLForCopy(addressText)
                    }
                    Button("Về trang chủ", systemImage: "house") {
                        navigateActiveTab(to: URLNormalizer.homeURL)
                    }
                }
            }

            // Nút Tabs vuông dùng UIKit Tap+LongPress (cố định khung 34x36 để không nhô khi bật phím)
            TapAndLongPressButton(
                minimumDuration: 0.38,
                onTap: {
                    showTabs = true
                },
                onLongPress: {
                    guard !activeTabIsHome else { return }
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    store.openNewTab(urlString: URLNormalizer.homeURL, title: "Trang chủ", activate: true)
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

/// Trình quản lý Tab 3 tầng: Tên miền -> Tab mẹ -> Tab con.
/// - Tên miền của tab đang mở luôn tự đưa lên đầu danh sách.
/// - Mỗi tên miền có nút thu gọn / bung ra ngay cạnh tên.
struct TabsSheet: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) var dismiss
    @State private var searchText = ""
    @State private var collapsedDomains: Set<String> = []

    private var activeDomain: String {
        guard let current = store.activeTab else { return "" }
        let rootID = store.groupRootID(for: current)
        if let root = store.tabs.first(where: { $0.id == rootID }) {
            return root.domain
        }
        return current.domain
    }

    private var sortedDomainGroups: [(domain: String, roots: [BrowserTab])] {
        let currentDomain = activeDomain
        return store.parentTabsGroupedByDomain.sorted { lhs, rhs in
            if lhs.domain == currentDomain && rhs.domain != currentDomain { return true }
            if rhs.domain == currentDomain && lhs.domain != currentDomain { return false }
            return lhs.domain < rhs.domain
        }
    }

    var body: some View {
        NavigationView {
            List {
                if store.duplicateTabCount > 0 {
                    Button {
                        store.removeDuplicateTabs()
                    } label: {
                        Label("Dọn \(store.duplicateTabCount) tab trùng", systemImage: "sparkles")
                            .foregroundColor(.orange)
                    }
                }

                if !searchText.isEmpty {
                    let matched = store.tabs.filter {
                        $0.title.localizedCaseInsensitiveContains(searchText) ||
                        $0.urlString.localizedCaseInsensitiveContains(searchText)
                    }
                    Section("Kết quả tìm kiếm (\(matched.count))") {
                        ForEach(matched) { tab in
                            tabRow(tab, isChild: tab.groupRootID != nil)
                        }
                    }
                } else {
                    ForEach(sortedDomainGroups, id: \.domain) { group in
                        let isCollapsed = collapsedDomains.contains(group.domain)
                        let isCurrentDomain = (group.domain == activeDomain)
                        let totalInDomain = group.roots.reduce(0) { $0 + 1 + store.childTabs(of: $1.id).count }

                        Section(header: domainHeader(domain: group.domain, count: totalInDomain, isCollapsed: isCollapsed, isActive: isCurrentDomain)) {
                            if !isCollapsed {
                                ForEach(group.roots) { root in
                                    tabRow(root, isChild: false)
                                    let children = store.childTabs(of: root.id)
                                    ForEach(children) { child in
                                        tabRow(child, isChild: true)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $searchText, prompt: "Tìm tab…")
            .navigationTitle("Tab (\(store.tabs.count))")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Tab mới") {
                        store.openNewTab(urlString: URLNormalizer.homeURL, title: "Trang chủ", activate: true, groupRootID: nil)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Xong") { dismiss() }
                }
            }
        }
    }

    private func domainHeader(domain: String, count: Int, isCollapsed: Bool, isActive: Bool) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                if collapsedDomains.contains(domain) {
                    collapsedDomains.remove(domain)
                } else {
                    collapsedDomains.insert(domain)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.caption2.bold())
                    .foregroundColor(.secondary)
                    .frame(width: 14)
                Text(domain)
                    .font(.caption.bold())
                    .foregroundColor(isActive ? .blue : .secondary)
                    .textCase(nil)
                if isActive {
                    Text("Đang mở")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.blue)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.14))
                        .clipShape(Capsule())
                        .textCase(nil)
                }
                Spacer()
                Text("\(count)")
                    .font(.caption2.bold())
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(Capsule())
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func tabRow(_ tab: BrowserTab, isChild: Bool) -> some View {
        let isActive = store.activeTabID == tab.id
        return HStack(spacing: 8) {
            if isChild {
                Image(systemName: "arrow.turn.down.right")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.leading, 10)
            }
            Button {
                store.activeTabID = tab.id
                dismiss()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tab.title.isEmpty ? tab.domain : tab.title)
                        .font(isActive ? .subheadline.bold() : .subheadline)
                        .foregroundColor(isActive ? .blue : .primary)
                        .lineLimit(1)
                    Text(tab.urlString)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                store.closeTab(tab.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(.secondary.opacity(0.75))
                    .font(.title3)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
        }
        .contextMenu {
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
                Button("Tách khỏi tab tổng", systemImage: "arrow.up.right.square") {
                    store.detachChildTab(tab.id)
                }
            } else {
                let childrenCount = store.childTabs(of: tab.id).count
                Button("Mở tab con mới trong nhánh", systemImage: "plus.rectangle.on.rectangle") {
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
    @Environment(\.dismiss) var dismiss
    @State private var importText = ""
    @State private var statusMsg = ""
    @State private var openRouterKey = ""
    @State private var aiStudioKey = ""
    @State private var aiStatusMsg = ""

    @State private var showExtImporter = false
    @State private var extStatusMsg = ""
    @State private var installedExtInfo = BridgeManager.installedXamvnInfo() ?? "Chưa cài"

    @State private var showBasecorePicker = false
    @State private var basecoreStatusMsg = ""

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
                        showExtImporter = true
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
                        showBasecorePicker = true
                    }
                    if store.basecoreBookmarkName != nil {
                        Button("Hủy liên kết thư mục", role: .destructive) {
                            store.clearBasecoreFolderBookmark()
                            basecoreStatusMsg = "Đã hủy liên kết (sẽ quay về Documents/Basecore nếu có)."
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
                    Button("Lưu API key vào Keychain") {
                        KeychainStore.shared.saveKey(openRouterKey, for: .openrouter)
                        KeychainStore.shared.saveKey(aiStudioKey, for: .googleAIStudio)
                        let active = KeychainStore.shared.activeProviders()
                        aiStatusMsg = active.isEmpty ? "Đã xóa hết API key." : "Đã lưu cục bộ: \(active.joined(separator: ", "))."
                    }
                    if !aiStatusMsg.isEmpty {
                        Text(aiStatusMsg).font(.caption).foregroundColor(.green)
                    }
                    Text("API key chỉ giữ trong Keychain trên máy, không bao giờ truyền sang JS và không đưa lên GitHub.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                Section("Danh sách Đã check (\(store.checkedEntries.count))") {
                    if store.checkedEntries.isEmpty {
                        Text("Nhấn giữ dòng tab trong trình quản lý Tab để Đóng & Đã check (toast bút chì 2s trên cao).")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(store.checkedEntries) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.displayURL).font(.caption).lineLimit(1)
                                if !entry.note.isEmpty {
                                    Text(entry.note).font(.caption2).foregroundColor(.secondary)
                                }
                            }
                        }
                        .onDelete { offsets in
                            store.checkedEntries.remove(atOffsets: offsets)
                            store.saveState()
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
                        store.clearAllData()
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
            .fileImporter(
                isPresented: $showExtImporter,
                allowedContentTypes: [.javaScript, .sourceCode, .plainText],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        switch BridgeManager.importXamvnBundle(from: url) {
                        case .success(let msg):
                            extStatusMsg = msg
                            installedExtInfo = BridgeManager.installedXamvnInfo() ?? "Đã cài"
                        case .failure(let err):
                            extStatusMsg = "Lỗi nhập file: \(err.localizedDescription)"
                        }
                    }
                case .failure(let err):
                    extStatusMsg = "Không mở được trình chọn file: \(err.localizedDescription)"
                }
            }
            .fileImporter(
                isPresented: $showBasecorePicker,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        if store.saveBasecoreFolderBookmark(url: url) {
                            basecoreStatusMsg = "Đã liên kết chỉ đọc: \(url.lastPathComponent)."
                        } else {
                            basecoreStatusMsg = "Không lưu được quyền truy cập thư mục."
                        }
                    }
                case .failure(let err):
                    basecoreStatusMsg = "Lỗi chọn thư mục: \(err.localizedDescription)"
                }
            }
        }
    }
}
