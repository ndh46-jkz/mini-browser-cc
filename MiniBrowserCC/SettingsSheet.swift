// SettingsSheet.swift — MiniCC v0.3.0 (extracted from ContentView.swift)
import SwiftUI
import UniformTypeIdentifiers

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