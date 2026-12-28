import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct DataManagementView: View {
    @ObservedObject var store: BrowserStore
    @State private var operation: DataOperationCancellation?
    @State private var checkingRecovery = false
    @State private var inspection: BrowserStore.DataInspection?
    @State private var result = "Chưa kiểm tra toàn vẹn trong phiên này."
    @State private var prepared: DataBackup.Prepared?
    @State private var picker: PickerMode?
    @State private var localBackups: [URL] = []

    private enum PickerMode: Identifiable {
        case open, export(URL)
        var id: String {
            switch self {
            case .open: return "open"
            case .export: return "export"
            }
        }
    }

    private var busy: Bool { operation != nil || prepared != nil || checkingRecovery }

    var body: some View {
        let summary = store.dataSummary()
        Form {
            Section("Dữ liệu trên thiết bị") {
                LabeledContent("Tab", value: String(summary.tabs))
                LabeledContent("Dấu trang", value: String(summary.bookmarks))
                LabeledContent("Resource", value: String(summary.resources))
                LabeledContent("Ảnh trong Kho", value: String(summary.assets))
                LabeledContent("Dung lượng JPEG trong Kho", value: ByteCountFormatter.string(
                    fromByteCount: Int64(summary.jpegBytes), countStyle: .file))
                LabeledContent("Lượt lưu đã xác nhận cần xử lý", value: String(summary.reservations))
                if let inspection {
                    Text(inspection.browser.message)
                    Text(inspection.writer.message)
                    if let pending = inspection.pending {
                        LabeledContent("Giao dịch Kho tại lần kiểm tra cuối", value: String(pending))
                    }
                    Text(inspection.vaultProblem.map(message) ?? "Tệp ảnh Kho khớp với danh mục MiniCC đang mở.")
                }
                Button("Kiểm tra dữ liệu") { inspect() }.disabled(busy)
                Button("Thử phục hồi giao dịch Kho") {
                    checkingRecovery = true
                    store.recoverVault { response in
                        checkingRecovery = false
                        inspection = nil
                        show(response, success: "Đã kiểm tra và phục hồi giao dịch Kho.")
                    }
                }.disabled(busy)
            }

            Section("Sao lưu & khôi phục") {
                Button("Tạo bản sao lưu") { createBackup() }.disabled(busy)
                Button("Chọn bản sao lưu trong Tệp") { picker = .open }.disabled(busy)
                Text("Bản sao lưu gồm tab, dấu trang, Đã kiểm tra, Đã mở, cài đặt trình duyệt, ghi chú, thẻ, Resource và ảnh Kho.")
                Text("Extension, dữ liệu trang web, khóa đăng nhập, liên kết Basecore và chẩn đoán nằm ngoài bản sao lưu. URL và ghi chú có thể đọc được. Ảnh được che khi duyệt tệp, bản sao lưu không được mã hóa.")
            }.font(.body)

            if !localBackups.isEmpty {
                Section("Bản sao lưu cục bộ") {
                    ForEach(localBackups, id: \.self) { url in
                        Menu(url.lastPathComponent) {
                            Button("Xuất sang Tệp") { picker = .export(url) }
                            Button("Kiểm tra để khôi phục") { prepare(url) }
                        }.disabled(busy)
                    }
                }
            }

            if let prepared {
                Section("Xác nhận khôi phục") {
                    Text(prepared.manifest.created.formatted(date: .abbreviated, time: .shortened))
                    Text("MiniCC \(prepared.manifest.appVersion) · \(prepared.manifest.appBuild)")
                    Text("\(prepared.catalog.tabs) tab · \(prepared.catalog.bookmarks) dấu trang · \(prepared.catalog.resources) Resource · \(prepared.catalog.assets.count) ảnh")
                    Text("Thay toàn bộ dữ liệu trong phạm vi sao lưu. MiniCC giữ bộ dữ liệu hiện tại riêng. Sau khi xác nhận, hãy đóng hẳn MiniCC rồi mở lại.")
                    if prepared.damagedPreimage {
                        Text("Dữ liệu hiện tại có lỗi. MiniCC giữ riêng các tệp hiện có để cứu dữ liệu.")
                    }
                    Button("Thay thế dữ liệu MiniCC", role: .destructive) {
                        confirm(prepared)
                    }.disabled(operation != nil)
                    Button("Hủy khôi phục", role: .cancel) {
                        store.discardDataRestore()
                        self.prepared = nil
                        result = "Đã hủy khôi phục."
                    }.disabled(operation != nil)
                }
            }

            if let operation {
                Button("Hủy tác vụ") { operation.cancel() }
            }
            if !result.isEmpty { Text(result).accessibilityAddTraits(.updatesFrequently) }
        }
        .navigationTitle("Quản lý dữ liệu")
        .onAppear { localBackups = store.localDataBackups() }
        .onDisappear {
            operation?.cancel()
            if prepared != nil {
                store.discardDataRestore()
                prepared = nil
            }
        }
        .sheet(item: $picker) { mode in
            switch mode {
            case .open:
                BackupFilePicker(source: nil) { url in
                    picker = nil
                    if let url { prepare(url) }
                }
            case .export(let url):
                BackupFilePicker(source: url) { destination in
                    picker = nil
                    result = destination == nil ? "Bản sao lưu vẫn nằm trên thiết bị." : "Đã xuất bản sao lưu."
                }
            }
        }
    }

    private func message(_ error: Error) -> String {
        if error is CancellationError { return "Đã hủy tác vụ." }
        if let vault = error as? VaultError { return vault.message }
        if let dataError = error as? DataManagementError { return dataError.localizedDescription }
        if error is DecodingError { return DataManagementError.invalid.localizedDescription }
        return DataManagementError.storage.localizedDescription
    }

    private func show<T, Failure: Error>(_ response: Result<T, Failure>, success: String) {
        switch response {
        case .success: result = success
        case .failure(let error): result = message(error)
        }
    }

    private func inspect() {
        do {
            operation = try store.inspectData { response in
                operation = nil
                switch response {
                case .success(let report):
                    inspection = report
                    result = ""
                case .failure(let error):
                    inspection = nil
                    result = message(error)
                }
            }
            result = "Đang kiểm tra dữ liệu…"
        } catch { result = message(error) }
    }

    private func createBackup() {
        do {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
            operation = try store.createDataBackup(version: version, build: build) { response in
                operation = nil
                if case .success(let url) = response { localBackups.insert(url, at: 0) }
                show(response, success: "Đã xác minh và lưu bản sao trên thiết bị. Chọn bản sao để xuất sang Tệp.")
            }
            result = "Đang tạo bản sao lưu…"
        } catch { result = message(error) }
    }

    private func confirm(_ prepared: DataBackup.Prepared) {
        do {
            operation = try store.commitDataRestore(prepared.id, completion: { response in
                operation = nil
                self.prepared = nil
                show(response, success: DataManagementError.restart.localizedDescription)
            })
            result = "Đang kiểm tra lại dữ liệu trước khi khôi phục…"
        } catch {
            store.discardDataRestore()
            self.prepared = nil
            result = message(error)
        }
    }

    private func prepare(_ url: URL) {
        do {
            operation = try store.prepareDataRestore(from: url) { response in
                operation = nil
                if case .success(let value) = response { prepared = value }
                show(response, success: "Đã kiểm tra bản sao lưu. Xem dữ liệu và xác nhận bên trên.")
            }
            result = "Đang kiểm tra bản sao lưu…"
        } catch { result = message(error) }
    }
}

private struct BackupFilePicker: UIViewControllerRepresentable {
    let source: URL?
    let finished: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let controller: UIDocumentPickerViewController
        if let source {
            controller = UIDocumentPickerViewController(forExporting: [source], asCopy: true)
        } else {
            controller = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: false)
        }
        controller.delegate = context.coordinator
        controller.allowsMultipleSelection = false
        return controller
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finished: (URL?) -> Void

        init(finished: @escaping (URL?) -> Void) { self.finished = finished }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finished(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finished(nil)
        }
    }
}
