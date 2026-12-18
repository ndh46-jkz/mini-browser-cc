import SwiftUI
import WebKit

struct ContentView: View {
    @EnvironmentObject var store: BrowserStore
    @StateObject private var webController = WebController()

    @State private var addressText: String = ""
    @State private var showTabs = false
    @State private var showSettings = false
    @State private var showBasecore = false
    @State private var notePromptTab: BrowserTab?
    @State private var draftNote: String = ""

    private var activeChecked: CheckedEntry? {
        guard let url = store.activeTab?.urlString else { return nil }
        return store.checkedEntry(for: url)
    }

    var body: some View {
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
                    WebViewContainer(
                        urlString: tab.urlString,
                        adBlockMode: store.adBlockMode,
                        controller: webController
                    ) { newURL, newTitle in
                        var updated = tab
                        updated.urlString = newURL
                        updated.title = newTitle
                        store.activeTab = updated
                        addressText = newURL
                    }
                    .id(tab.id)
                }

                if !webController.detectedMediaURLs.isEmpty {
                    Button {
                        store.pendingMediaURLs.append(contentsOf: webController.detectedMediaURLs)
                        showBasecore = true
                    } label: {
                        Label("Gửi media (\(webController.detectedMediaURLs.count))", systemImage: "film.stack")
                            .font(.caption.bold())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial)
                            .clipShape(Capsule())
                            .shadow(radius: 4)
                    }
                    .padding(14)
                }
            }

            Divider()
            bottomBar
        }
        .onAppear {
            addressText = store.activeTab?.urlString ?? ""
        }
        .onChange(of: store.activeTabID) { _ in
            addressText = store.activeTab?.urlString ?? ""
            webController.detectedMediaURLs = []
        }
        .sheet(isPresented: $showTabs) {
            TabsSheet(
                store: store,
                notePromptTab: $notePromptTab,
                draftNote: $draftNote
            )
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(store: store)
        }
        .sheet(isPresented: $showBasecore) {
            BasecoreView(store: store)
        }
        .alert("Đóng & thêm vào Đã check", isPresented: Binding(
            get: { notePromptTab != nil },
            set: { if !$0 { notePromptTab = nil } }
        )) {
            TextField("Ghi chú ngắn (tùy chọn)", text: $draftNote)
            Button("Lưu & đóng") {
                if let tab = notePromptTab {
                    store.closeAndMarkChecked(tab, note: draftNote)
                }
                draftNote = ""
                notePromptTab = nil
            }
            Button("Hủy", role: .cancel) {
                draftNote = ""
                notePromptTab = nil
            }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Button {
                webController.goBack()
            } label: {
                Image(systemName: "chevron.left")
                    .frame(width: 30, height: 34)
            }

            TextField("Nhập URL hoặc tìm kiếm", text: $addressText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .keyboardType(.URL)
                .submitLabel(.go)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(10)
                .onSubmit {
                    guard var tab = store.activeTab else { return }
                    let target = URLNormalizer.coerceInputToURL(addressText)
                    tab.urlString = target
                    store.activeTab = tab
                    webController.load(urlString: target)
                }

            Button {
                showTabs = true
            } label: {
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

struct TabsSheet: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) var dismiss
    @Binding var notePromptTab: BrowserTab?
    @Binding var draftNote: String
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

                ForEach(store.tabsGroupedByDomain, id: \.domain) { group in
                    let filtered = searchText.isEmpty ? group.tabs : group.tabs.filter {
                        $0.title.localizedCaseInsensitiveContains(searchText) ||
                        $0.urlString.localizedCaseInsensitiveContains(searchText)
                    }
                    if !filtered.isEmpty {
                        Section(header: Text("\(group.domain) (\(filtered.count))")) {
                            ForEach(filtered) { tab in
                                HStack {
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

                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundColor(.secondary)
                                        .font(.title3)
                                        .onTapGesture {
                                            store.closeTab(tab.id)
                                        }
                                        .onLongPressGesture(minimumDuration: 0.4) {
                                            draftNote = store.checkedEntry(for: tab.urlString)?.note ?? ""
                                            notePromptTab = tab
                                        }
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
                    Button("Tab mới") {
                        store.openNewTab(urlString: "https://duckduckgo.com", title: "Trang mới")
                        dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Xong") { dismiss() }
                }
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
                        Text("Chưa thấy Basecore cục bộ")
                            .font(.headline)
                        Text("Chép thư mục Basecore (chứa index.html, Basecore.js, ccclb.js) vào ứng dụng Tệp → MiniCC → Basecore để mở trực tiếp mà không cần tải lên GitHub.")
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .foregroundColor(.secondary)
                            .padding(.horizontal)
                    }
                }
            }
            .navigationTitle("Basecore")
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

    var body: some View {
        NavigationView {
            Form {
                Section("Chặn quảng cáo (từ Cốc Cốc sạch)") {
                    Picker("Chế độ", selection: $store.adBlockMode) {
                        ForEach(AdBlockMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("Danh sách Đã check (\(store.checkedEntries.count))") {
                    if store.checkedEntries.isEmpty {
                        Text("Ấn giữ nút đóng tab để lưu nhanh vào đây.")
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
        }
    }
}
