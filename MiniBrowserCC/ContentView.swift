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

    private var activeTabIsHome: Bool {
        store.activeTab?.isHome ?? true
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
                                        store.tabs[idx].urlString = newURL
                                        store.tabs[idx].title = newTitle
                                        store.saveState()
                                    }
                                    if store.activeTabID == changedID {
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
                                }
                            )
                            .id(tab.id)
                        }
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
        if target != URLNormalizer.homeURL {
            webController.load(urlString: target, searchEngine: store.searchEngine)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            // Nút Quay lại dùng UIKit Tap+LongPress ổn định trên iOS 18
            TapAndLongPressButton(
                minimumDuration: 0.38,
                onTap: {
                    if !activeTabIsHome {
                        webController.goBack()
                    }
                },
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
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(activeTabIsHome ? .secondary : .primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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

            // Nút Tabs vuông dùng UIKit Tap+LongPress (vô hiệu hóa long-press khi đang ở Trang chủ)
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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: 34, height: 36)

            // Đã bỏ nút lưới 2×2 lặp với thẻ VideoGrid Basecore ở Trang chủ
            Button {
                showSettings = true
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 18))
                    .frame(width: 32, height: 36)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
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
/// Bấm X xóa mượt không đụng gesture; nhấn giữ cả dòng (contextMenu) để Đóng & Đã check / Tách khỏi tab tổng / Copy link sạch.
struct TabsSheet: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) var dismiss
    @State private var searchText = ""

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
                    ForEach(store.parentTabsGroupedByDomain, id: \.domain) { group in
                        Section(header: Text("\(group.domain) (\(group.roots.count))")) {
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

            // Nút X thuần Button -> phản hồi ngay, không bị khựng hay xóa nhầm 2 tab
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
