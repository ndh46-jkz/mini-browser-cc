import SwiftUI
import WebKit
import UIKit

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
                            WebViewContainer(
                                urlString: tab.urlString,
                                adBlockMode: store.adBlockMode,
                                searchEngine: store.searchEngine,
                                store: store,
                                controller: webController,
                                onPageChange: { newURL, newTitle in
                                    guard var current = store.activeTab, current.id == tab.id else { return }
                                    current.urlString = newURL
                                    current.title = newTitle
                                    store.activeTab = current
                                    addressText = newURL
                                },
                                onOpenInGroup: { urlStr in
                                    store.openChildTab(urlString: urlStr, from: tab, activate: false)
                                },
                                onOpenOutside: { urlStr in
                                    store.openNewTab(urlString: urlStr, title: "Đang tải…", activate: false, groupRootID: nil)
                                },
                                onShareFile: { fileURL in
                                    shareFileURL = fileURL
                                }
                            )
                            .id(tab.id)
                        }
                    }

                    if !activeTabIsHome && !webController.detectedMediaURLs.isEmpty {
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
            }
        }
        .onAppear {
            addressText = store.activeTab?.urlString ?? URLNormalizer.homeURL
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
            Image(systemName: "chevron.left")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(activeTabIsHome ? .secondary : .primary)
                .frame(width: 32, height: 34)
                .contentShape(Rectangle())
                .onTapGesture {
                    if !activeTabIsHome {
                        webController.goBack()
                    }
                }
                .onLongPressGesture(minimumDuration: 0.4) {
                    guard !activeTabIsHome else { return }
                    let items = webController.backHistoryItems
                    if !items.isEmpty {
                        backHistorySnapshot = items
                        showBackHistory = true
                    }
                }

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

            // Nút Tabs vuông: bấm mở trình quản lý thẻ; giữ lâu mở tab mới trống + focus ô nhập (chặn khi đang ở Trang chủ)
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
            .frame(width: 32, height: 34)
            .contentShape(Rectangle())
            .onTapGesture {
                showTabs = true
            }
            .onLongPressGesture(minimumDuration: 0.4) {
                // Vô hiệu hóa khi đang ở trang chủ để tránh mở trùng nhiều tab trang chủ
                guard !activeTabIsHome else { return }
                let impact = UIImpactFeedbackGenerator(style: .medium)
                impact.impactOccurred()
                store.openNewTab(urlString: URLNormalizer.homeURL, title: "Trang chủ", activate: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    focusHomeSearch = true
                }
            }

            Button {
                showBasecore = true
            } label: {
                Image(systemName: "square.grid.2x2")
                    .frame(width: 28, height: 34)
            }

            Button {
                showSettings = true
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(width: 28, height: 34)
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

struct TabsSheet: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) var dismiss
    @State private var selectedRootID: UUID?
    @State private var searchText = ""

    private var activeRoot: BrowserTab? {
        if let id = selectedRootID, let tab = store.parentTabs.first(where: { $0.id == id }) {
            return tab
        }
        if let current = store.activeTab {
            let rootID = store.groupRootID(for: current)
            if let root = store.parentTabs.first(where: { $0.id == rootID }) {
                return root
            }
        }
        return store.parentTabs.first
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // Hàng ngang Tab tổng (cấp 1)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(store.parentTabs) { root in
                            let childCount = store.childTabs(of: root.id).count
                            let isSelected = activeRoot?.id == root.id
                            Button {
                                selectedRootID = root.id
                            } label: {
                                HStack(spacing: 5) {
                                    Text(root.title.isEmpty ? root.domain : root.title)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                        .frame(maxWidth: 110, alignment: .leading)
                                    if childCount > 0 {
                                        Text("\(childCount + 1)")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(isSelected ? Color.white.opacity(0.25) : Color.secondary.opacity(0.18))
                                            .clipShape(Capsule())
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(isSelected ? Color.blue : Color(.secondarySystemBackground))
                                .foregroundColor(isSelected ? .white : .primary)
                                .clipShape(Capsule())
                            }
                            .contextMenu {
                                Button("Copy toàn bộ URL của nhánh", systemImage: "doc.on.doc") {
                                    UIPasteboard.general.string = store.exportGroupURLs(rootID: root.id)
                                }
                                Button("Đánh dấu cả nhánh Đã check", systemImage: "checkmark.circle") {
                                    store.closeGroup(rootID: root.id, markChecked: true)
                                }
                                Button("Đóng cả nhánh", systemImage: "trash", role: .destructive) {
                                    store.closeGroup(rootID: root.id, markChecked: false)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
                .background(Color(.systemGroupedBackground))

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
                    } else if let root = activeRoot {
                        Section("Tab tổng") {
                            tabRow(root, isChild: false)
                        }
                        let children = store.childTabs(of: root.id)
                        if !children.isEmpty {
                            Section("Tab con (\(children.count))") {
                                ForEach(children) { child in
                                    tabRow(child, isChild: true)
                                }
                            }
                        }
                        Section {
                            Button("Mở tab con mới trong nhánh này") {
                                store.openNewTab(urlString: URLNormalizer.homeURL, title: "Trang chủ", activate: true, groupRootID: root.id)
                                dismiss()
                            }
                            if !children.isEmpty {
                                Button("Đóng cả nhánh", role: .destructive) {
                                    store.closeGroup(rootID: root.id, markChecked: false)
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Tìm tab…")
            .navigationTitle("Tab (\(store.tabs.count))")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Tab tổng mới") {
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
        HStack {
            if isChild {
                Image(systemName: "arrow.turn.down.right")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Button {
                store.activeTabID = tab.id
                dismiss()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tab.title).font(.subheadline).lineLimit(1)
                    Text(tab.urlString).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                }
            }
            .buttonStyle(.plain)

            Spacer()

            // Bấm thường: đóng. Giữ lâu: đóng & đánh dấu Đã check NGAY + hiện toast bút chì 2s trên cao
            Image(systemName: "xmark.circle.fill")
                .foregroundColor(.secondary)
                .font(.title3)
                .onTapGesture {
                    store.closeTab(tab.id)
                }
                .onLongPressGesture(minimumDuration: 0.35) {
                    let impact = UIImpactFeedbackGenerator(style: .light)
                    impact.impactOccurred()
                    store.closeAndMarkCheckedImmediate(tab)
                    dismiss()
                }
        }
    }
}

struct BasecoreView: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) var dismiss

    private var localIndexURL: URL? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let candidate = docs.appendingPathComponent("Basecore/index.html")
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    var body: some View {
        NavigationView {
            VStack {
                if let url = localIndexURL {
                    LocalFileWebView(fileURL: url)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "folder.badge.plus")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Text("Basecore (Chỉ đọc)")
                            .font(.headline)
                        Text("Chép bản backup thư mục Basecore vào Tệp → Trên iPhone của tôi → LiveContainer → Data → Application → <MiniCC> → Documents → Basecore.\n\nMiniCC chỉ đọc ở v0.2 để tránh xung đột với Scriptable.")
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

struct SettingsSheet: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) var dismiss
    @State private var importText = ""
    @State private var statusMsg = ""
    @State private var openRouterKey = ""
    @State private var aiStudioKey = ""
    @State private var aiStatusMsg = ""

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
                        Text("Ấn giữ nút đóng tab để lưu nhanh vào đây (toast bút chì 2s trên cao).")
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
            }
        }
    }
}
