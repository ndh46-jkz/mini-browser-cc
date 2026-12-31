// SettingsSheet.swift — MiniCC v0.3.5
import SwiftUI
import Security
import UniformTypeIdentifiers
import WebKit

struct SettingsSheet: View {
    @ObservedObject var store: BrowserStore
    let feedbackID: UUID
    @State private var confirmClearVisited = false
    var onTriggerPiP: (() -> Void)? = nil
    @Environment(\.dismiss) var dismiss
    @State private var importText = ""
    @State private var importPreview: ImportPreview?
    @State private var statusMsg = ""
    @State private var showChecked = false
    @State private var checkedQuery = ""
    @State private var showOrganizer = false
    @State private var editingChecked: CheckedEntry?
    @State private var checkedNote = ""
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
    @State private var showClearWebDataConfirm = false
    @State private var showUnlinkBasecoreConfirm = false
    @State private var showClearKeysConfirm = false

    var body: some View {
        NavigationView {
            Form {
                Section("Tab") {
                    Toggle("Hiển thị chỉ báo ghi chú và nhóm thẻ", isOn: $store.showTabMetadataIndicators)
                    Button("Tổ chức tab") {
                        Diagnostics.shared.usage(.organizerOpen, surface: .settings)
                        showOrganizer = true
                    }
                }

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

                Section("Chẩn đoán hiệu năng") {
                    #if MMS_DEVICE_DIAGNOSTIC
                    NavigationLink {
                        MMSDiagnosticPanel(selectedMode: store.diagnosticsMode)
                    } label: {
                        Text("Chạy MMS DEVICE DIAGNOSTIC")
                    }
                    #endif
                    Picker("Chế độ", selection: Binding(get: { store.diagnosticsMode },
                                                        set: { store.setDiagnosticsMode($0) })) {
                        ForEach(DiagnosticsMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text("OFF tắt ghi log. LIGHT ghi thống kê tổng hợp. TRACE ghi chi tiết. Lựa chọn được nhớ sau khi khởi động lại ứng dụng. Các tệp TXT chỉ lưu trong Documents/Diagnostics trên thiết bị.")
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

                Section("Extension (XenForo)") {
                    HStack {
                        Text("Trạng thái")
                        Spacer()
                        Text(installedExtInfo)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Button("Nhập xenforo.js") {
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
                        if bothEmpty {
                            showClearKeysConfirm = true
                        } else {
                            let edits: [(AIProvider, String)] = [
                                (.openrouter, openRouterKey), (.googleAIStudio, aiStudioKey)
                            ]
                            aiStatusMsg = edits.compactMap { provider, value in
                                guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                                let status = KeychainStore.shared.saveKey(value, for: provider)
                                return status == errSecSuccess
                                    ? "\(provider.displayName): đã lưu."
                                    : "\(provider.displayName): lỗi lưu (\(status))."
                            }.joined(separator: " ")
                        }
                    }
                    if !aiStatusMsg.isEmpty {
                        Text(aiStatusMsg).font(.caption).foregroundColor(.secondary)
                    }
                    Text("Ô để trống giữ nguyên key khi lưu key còn lại. API key chỉ giữ trong Keychain trên máy, không bao giờ truyền sang JS và không đưa lên GitHub.")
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
                         ? "Đóng tab đang mở (hoặc Đóng & Đã kiểm tra) sẽ nhảy về tab bạn vừa xem gần đây nhất."
                         : "Ưu tiên nhảy về tab chính của tab phụ đang đóng; nếu tab chính đã đóng sẽ quay về tab vừa xem gần đây.")
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    Toggle("Tự chuyển PiP khi vào toàn màn hình", isOn: $store.autoPiPOnFullscreen)
                    Text("Mặc định tắt. Hỗ trợ cả iframe.")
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
                }

                contentStatusSection

                Section("Nhập / Xuất danh sách URL (.txt)") {
                    TextField("Dán danh sách link vào đây…", text: $importText, axis: .vertical)
                        .lineLimit(3...6)
                    Button("Kiểm tra & nhập danh sách URL") {
                        importPreview = ImportPreview(text: importText)
                    }
                    .disabled(importText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Copy toàn bộ tab đang mở") {
                        Diagnostics.shared.usage(.dataExport, surface: .settings)
                        UIPasteboard.general.string = store.exportTabsAsText()
                        statusMsg = "Đã copy \(store.tabs.count) link."
                    }
                    Button("Copy danh sách Đã kiểm tra") {
                        Diagnostics.shared.usage(.checkedExport, surface: .settings)
                        UIPasteboard.general.string = store.exportCheckedAsText()
                        statusMsg = "Đã copy \(store.checkedEntries.count) mục Đã kiểm tra."
                    }
                    if !statusMsg.isEmpty {
                        Text(statusMsg).font(.caption).foregroundColor(.green)
                    }
                }

                Section {
                    NavigationLink("Quản lý dữ liệu") { DataManagementView(store: store) }
                    if store.clearNeedsVaultRecovery {
                        Text("Chưa xóa tab. Kho còn giao dịch đang xử lý hoặc cần phục hồi.")
                            .foregroundColor(.red)
                        Button("Thử phục hồi Kho") {
                            store.recoverVault { result in
                                switch result {
                                case .success: statusMsg = "Đã kiểm tra và phục hồi giao dịch Kho."
                                case .failure(let error): statusMsg = error.message
                                }
                            }
                        }
                    }
                    Button("Xóa cache & dữ liệu web", role: .destructive) {
                        showClearWebDataConfirm = true
                    }
                    if store.clearBackupFailed {
                        Text("Không thể tạo bản dự phòng. Chưa xóa dữ liệu.").foregroundColor(.red)
                    }
                    Button("Xóa toàn bộ tab & Đã kiểm tra", role: .destructive) {
                        showClearAllConfirm = true
                    }
                }
            }
            .sheet(isPresented: $showOrganizer) {
                NavigationStack {
                    TabOrganizer(store: store)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Đóng") { showOrganizer = false }
                            }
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
                        Diagnostics.shared.usage(.extensionImport, surface: .settings)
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
            .confirmationDialog("Xóa sạch cache & dữ liệu web?", isPresented: $showClearWebDataConfirm, titleVisibility: .visible) {
                Button("Xóa toàn bộ dữ liệu web", role: .destructive) {
                    let types = WKWebsiteDataStore.allWebsiteDataTypes()
                    WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {
                        DispatchQueue.main.async {
                            statusMsg = "Đã xóa cache, cookie & phiên đăng nhập (giữ nguyên URL và danh sách chặn)."
                        }
                    }
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("Xóa toàn bộ cache, cookie, bộ nhớ trang và phiên đăng nhập. Các URL/tab hiện có và danh sách chặn vẫn được giữ nguyên.")
            }
            .confirmationDialog("Xóa toàn bộ dữ liệu?", isPresented: $showClearAllConfirm, titleVisibility: .visible) {
                Button("Xóa toàn bộ", role: .destructive) {
                    store.clearAllData()
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("MiniCC giữ một bản dự phòng cục bộ trước khi xóa hết tab và danh sách Đã kiểm tra. Lần xóa tiếp theo sẽ thay bản này.")
            }
            .confirmationDialog("Hủy liên kết thư mục Basecore?", isPresented: $showUnlinkBasecoreConfirm, titleVisibility: .visible) {
                Button("Hủy liên kết", role: .destructive) {
                    store.clearBasecoreFolderBookmark()
                    basecoreStatusMsg = "Đã hủy liên kết (sẽ quay về Documents/Basecore nếu có)."
                }
                Button("Giữ lại", role: .cancel) {}
            }
            .overlay(alignment: .bottom) {
                UndoFeedback(store: store, state: store.contentFeedback, surface: .settings(feedbackID))
            }
            .confirmationDialog("Xóa toàn bộ Đã mở?", isPresented: $confirmClearVisited, titleVisibility: .visible) {
                Button("Xóa toàn bộ", role: .destructive) { store.clearClosedHistory() }
                Button("Hủy", role: .cancel) {}
            }
            .alert("Ghi chú Đã kiểm tra", isPresented: Binding(
                get: { editingChecked != nil },
                set: { if !$0 { editingChecked = nil } }
            )) {
                TextField("Ghi chú", text: $checkedNote)
                Button("Lưu") {
                    if let entry = editingChecked { store.updateCheckedNote(entryID: entry.id, note: checkedNote) }
                    editingChecked = nil
                }
                Button("Hủy", role: .cancel) { editingChecked = nil }
            }
            .confirmationDialog("Xóa toàn bộ API key đã lưu?", isPresented: $showClearKeysConfirm, titleVisibility: .visible) {
                Button("Xóa hết key", role: .destructive) {
                    aiStatusMsg = AIProvider.allCases.map { provider in
                        let status = KeychainStore.shared.deleteKey(for: provider)
                        return status == errSecSuccess
                            ? "\(provider.displayName): đã xóa."
                            : "\(provider.displayName): lỗi xóa (\(status))."
                    }.joined(separator: " ")
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("Cả 2 ô API key đang trống. Chọn Xóa hết key để xác nhận.")
            }
        }
        .sheet(item: $importPreview) { preview in
            BulkImportPreviewSheet(preview: preview, onCancel: {
                importPreview = nil
            }, onImport: {
                Diagnostics.shared.usage(.dataImport, surface: .settings)
                let count = store.importURLsFromText(preview.text)
                statusMsg = "Đã thêm \(count) tab mới."
                importText = ""
                importPreview = nil
            })
        }
    }

    private var contentStatusSection: some View {
        Section("Trạng thái nội dung") {
            Toggle("Chặn mở link đã kiểm tra", isOn: $store.blockCheckedContent)
            Toggle("Theo dõi Đã mở", isOn: $store.trackClosedHistory)
            if store.closedHistoryReadFailed {
                Text("Không đọc được dữ liệu Đã mở. Tệp gốc vẫn còn.")
                    .foregroundColor(.red)
            }
            contentStatusHeader
            if showChecked {
                if store.checkedEntries.isEmpty { Text("Chưa có mục đã kiểm tra.").foregroundColor(.secondary) }
                TextField("Tìm URL hoặc ghi chú", text: $checkedQuery)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                ForEach(sortedChecked) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.displayURL).lineLimit(2)
                        if let date = entry.checkedAt { Text(date, style: .date).font(.caption) }
                        if !entry.note.isEmpty { Text(entry.note).font(.caption).lineLimit(2) }
                    }
                    .contextMenu {
                        Button("Sửa ghi chú") { checkedNote = entry.note; editingChecked = entry }
                    }
                    .swipeActions {
                        Button("Xóa", role: .destructive) {
                            withAnimation(.easeOut(duration: 0.16)) { store.deleteCheckedEntry(entry.id) }
                        }
                    }
                }
            }
            LabeledContent("Đã mở", value: "\(store.recordedVisitedCount)")
            if store.closedHistoryCount > 0 {
                Button("Xóa toàn bộ Đã mở", role: .destructive) { confirmClearVisited = true }
            }
        }
    }

    private var sortedChecked: [CheckedEntry] {
        let query = BrowserStore.Shelf.fold(checkedQuery.trimmingCharacters(in: .whitespacesAndNewlines))
        return store.checkedEntries.filter {
            query.isEmpty || BrowserStore.Shelf.fold($0.displayURL + "\n" + $0.note).contains(query)
        }.sorted {
            ($0.checkedAt ?? .distantPast) > ($1.checkedAt ?? .distantPast)
        }
    }

    private var contentStatusHeader: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                showChecked.toggle()
            }
        } label: {
            HStack {
                Text("Đã kiểm tra")
                Spacer()
                Text("\(store.checkedEntries.count)").foregroundColor(.secondary)
                Image(systemName: showChecked ? "chevron.down" : "chevron.right")
            }
        }
    }

    private struct ImportPreview: Identifiable {
        let id = UUID()
        let text: String
        let lines: [String]

        init(text: String) {
            self.text = text
            lines = Array(BrowserStore.importCandidateLines(in: text))
        }
    }

    private struct BulkImportPreviewSheet: View {
        let preview: ImportPreview
        let onCancel: () -> Void
        let onImport: () -> Void

        @State private var showDetails = false
        @State private var visibleLimit = 200

        var body: some View {
            NavigationView {
                List {
                    Section {
                        if preview.lines.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "link.badge.plus")
                                    .font(.largeTitle)
                                    .foregroundColor(.secondary)
                                Text("Chưa có URL HTTP hoặc HTTPS hợp lệ.")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 10) {
                                    Text("\(preview.lines.count)")
                                        .font(.title.weight(.bold).monospacedDigit())
                                        .foregroundColor(.accentColor)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("URL hợp lệ đã nhận diện")
                                            .font(.subheadline.weight(.semibold))
                                        Text("Sẽ tự lọc trùng và bỏ qua link đã kiểm tra khi nhập.")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }

                                Button(action: onImport) {
                                    Text("Nhập ngay \(preview.lines.count) URL")
                                        .font(.headline)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            .padding(.vertical, 6)
                        }
                    }

                    if !preview.lines.isEmpty {
                        Section {
                            DisclosureGroup("Xem danh sách chi tiết (\(preview.lines.count) link)", isExpanded: $showDetails) {
                                let shownCount = min(visibleLimit, preview.lines.count)
                                ForEach(0..<shownCount, id: \.self) { index in
                                    Text(preview.lines[index])
                                        .font(.caption)
                                        .lineLimit(2)
                                        .padding(.vertical, 2)
                                }
                                if shownCount < preview.lines.count {
                                    Button("Hiển thị thêm (\(preview.lines.count - shownCount) còn lại)") {
                                        visibleLimit = min(visibleLimit + 200, preview.lines.count)
                                    }
                                    .font(.caption.weight(.semibold))
                                }
                            }
                        } footer: {
                            Text("Danh sách mặc định thu gọn để bạn nhập nhanh mà không cần cuộn.")
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .navigationTitle("Nhập URL hàng loạt")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Hủy", action: onCancel)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Nhập", action: onImport)
                            .disabled(preview.lines.isEmpty)
                    }
                }
            }
            .navigationViewStyle(.stack)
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
