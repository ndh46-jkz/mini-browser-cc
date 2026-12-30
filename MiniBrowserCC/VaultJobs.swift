import Foundation
import PhotosUI
import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers

private struct ImportedPhoto: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { source in
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.copyItem(at: source.file, to: copy)
            return ImportedPhoto(url: copy)
        }
    }
}

// One active foreground producer across sheet presentations. No URL, path or
// system error description is sent to diagnostics.
@MainActor
final class VaultJobs: ObservableObject {
    static let shared = VaultJobs()
    @Published var status = ""
    @Published var progress = 0.0
    @Published var running = false
    @Published var revision = 0
    private var task: Task<Void, Never>?
    private var token: DataOperationCancellation?
    private var operation: UUID?

    func cancel() {
        token?.cancel()
        task?.cancel()
    }

    enum Input {
        case files([URL]), photos([PhotosPickerItem]), web(String, Bool, Bool)
        case edit(VaultMedia, [ClipInterval], remove: Bool, split: Bool, high: Bool, compress: Bool, keep: Bool)

        func produce(_ engine: VaultEngine, store: BrowserStore) async throws -> ([VaultEngine.Output], UUID?) {
            var outputs = [VaultEngine.Output]()
            switch self {
            case .web(let raw, let video, let original):
                let patterns = await MainActor.run { store.blockedMediaPatterns }
                outputs.append(try await engine.download(raw, video: video, original: original, patterns: patterns))
            case .files(let urls):
                for (index,url) in urls.enumerated() {
                    try Task.checkCancellation()
                    engine.progress("Ảnh \(index + 1)/\(urls.count)", Double(index) / Double(urls.count))
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    outputs.append(try DataBackup.coordinatedRead(url) { try engine.image($0) })
                }
            case .photos(let photos):
                for (index,photo) in photos.enumerated() {
                    try Task.checkCancellation()
                    engine.progress("Ảnh \(index + 1)/\(photos.count)", Double(index) / Double(photos.count))
                    guard let copy = try await photo.loadTransferable(type: ImportedPhoto.self) else { throw MediaIssue.image }
                    defer { try? FileManager.default.removeItem(at: copy.url) }
                    outputs.append(try engine.image(copy.url))
                }
            case .edit(let item, let ranges, let remove, let split, let high, let compress, let keep):
                let url = engine.path(item.format.rawValue)
                try DataBackup.enoughSpace(UInt64(item.bytes), at: engine.folder)
                try await store.localCopy(item, to: url)
                outputs = try await engine.edit(url, item: item, ranges: ranges, remove: remove, split: split,
                                                high: high, compress: compress)
                return (outputs, keep ? nil : item.id)
            }
            return (outputs, nil)
        }
    }

    func start(_ input: Input, row: BrowserStore.Shelf, store: BrowserStore) {
        guard !running else { return }
        let id = UUID()
        operation = id
        running = true
        progress = 0
        status = "Đang chuẩn bị…"
        let cancel = DataOperationCancellation()
        token = cancel
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vault-" + id.uuidString)
        let engine = VaultEngine(folder: folder, row: row) { [weak self] label, value in
            Task { @MainActor in
                guard self?.operation == id else { return }
                self?.status = label
                self?.progress = value
            }
        }
        store.beginMetadataDraft(for: row.url)
        task = Task {
            let timing = Diagnostics.shared.begin(operation: true)
            defer {
                Diagnostics.shared.end(.mediaJob, timing)
                store.endMetadataDraft(for: row.url)
                operation = nil
                token = nil
                task = nil
                running = false
                revision += 1
                try? FileManager.default.removeItem(at: folder)
            }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                let (outputs, replaced) = try await input.produce(engine, store: store)
                try Task.checkCancellation()
                operation = nil
                status = "Kiểm tra và ghi Kho…"
                progress = 1
                let result: Result<Void, VaultError> = await withCheckedContinuation { continuation in
                    store.changeShelf(row, .add(outputs, replacing: replaced), cancellation: cancel) { continuation.resume(returning: $0) }
                }
                try result.get()
                status = "Đã lưu \(outputs.count) mục."
                if let item = outputs.first?.0, item.video && item.bytes == item.originalBytes {
                    status += " Giữ video gốc. Có thể nén sau."
                }
            } catch {
                Diagnostics.shared.count(Task.isCancelled ? .mediaCancel : .mediaFailure)
                status = Task.isCancelled ? "Đã hủy. Kiểm tra danh sách trước khi thử lại." :
                    (error as? MediaIssue)?.rawValue ?? (error as? VaultError)?.message ??
                    "Không hoàn tất. Kiểm tra quyền đọc, kết nối, dung lượng và thử lại."
            }
        }
    }
}

struct VaultJobStatus: View {
    @ObservedObject private var jobs = VaultJobs.shared
    var body: some View {
        if !jobs.status.isEmpty {
            Section {
                Text(jobs.status)
                if jobs.running {
                    ProgressView(value: jobs.progress)
                    Button("Hủy tác vụ", role: .cancel) { jobs.cancel() }
                    Text("Giữ ứng dụng ở tiền cảnh. Có thể đóng Kho để duyệt web.").font(.caption)
                }
            }
        }
    }
}

struct VaultImportView: View {
    let store: BrowserStore
    let row: BrowserStore.Shelf
    var authorized: () -> Bool = { true }
    let discovery: WebController?
    let canScan: () -> Bool
    @State private var detected: ExactResourceURL?
    @ObservedObject private var jobs = VaultJobs.shared
    @State private var files = false
    @State private var photos = [PhotosPickerItem]()
    @State private var raw = ""
    @State private var original = false
    @State private var video = true

    var body: some View {
        Section("Thêm media") {
            PhotosPicker(selection: $photos, matching: .images) { Label("Nhập và lưu ảnh từ Photos", systemImage: "photo") }
                .onChange(of: photos) { items in
                    guard !items.isEmpty else { return }
                    photos = []
                    start(.photos(items))
                }
            Button("Nhập và lưu ảnh từ Tệp") { files = true }
                .fileImporter(isPresented: $files, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
                    if case .success(let urls) = result { start(.files(urls)) }
                    else { jobs.status = "Không đọc được tệp đã chọn." }
                }
            if let discovery, canScan() {
                VaultDiscoveryPicker(controller: discovery, store: store, canScan: canScan) { link in
                    raw = link
                    detected = ExactResourceURL(link)
                    video = true
                }
            }
            TextField("Liên kết HTTPS trực tiếp", text: $raw)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            Picker("Loại", selection: $video) {
                Text("Video").tag(true)
                Text("Ảnh").tag(false)
            }.pickerStyle(.segmented)
            if video {
                Toggle("Giữ chất lượng gốc", isOn: $original)
                if !original {
                    Text("Tải đủ trước khi nén. Mục tiêu khoảng 35 MB, có thể cao hơn với video dài. Giữ bản tải nếu nén không hiệu quả.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Button("Tải và lưu vào Kho") { start(.web(raw, video, original)) }.disabled(raw.isEmpty)
            Text("Chỉ dùng nguồn được phép. Không gửi cookie. Hỗ trợ ảnh tĩnh và MP4 trực tiếp, chưa hỗ trợ HLS. Liên kết được giữ trong bản sao lưu cục bộ.")
                .font(.caption).foregroundStyle(.secondary)
        }.disabled(jobs.running)
    }

    private func start(_ input: VaultJobs.Input) {
        guard authorized() else { jobs.status = VaultError.stale.message; return }
        if case .web(let link, _, _) = input {
            guard !row.isDraft || ExactResourceURL(link) != row.url,
                  detected != ExactResourceURL(link) || canScan() else {
                jobs.status = "Trang đã đổi hoặc liên kết trùng với URL trang. Hãy dò lại."
                return
            }
        }
        jobs.start(input, row: row, store: store)
    }
}

private struct VaultDiscoveryPicker: View {
    @ObservedObject var controller: WebController
    let store: BrowserStore
    let canScan: () -> Bool
    let select: (String) -> Void
    @State private var active = false

    var body: some View {
        Button("Dò video trên trang này") {
            guard canScan() else { return }
            active = true
            controller.scanMedia(blockedPatterns: store.blockedMediaPatterns, detailed: true)
        }
        .onDisappear { if active { controller.endMediaDiscovery() } }
        if active && canScan() {
            if controller.mediaStatus == .searching { ProgressView() }
            if let message = controller.mediaStatus.message { Text(message).font(.caption) }
            if !controller.detectedMediaURLs.isEmpty {
                Menu("Chọn liên kết đã dò") {
                    ForEach(Array(controller.detectedMediaURLs.enumerated()), id: \.offset) { index, link in
                        Button("\(index + 1) · \(URL(string: link)?.host ?? "Video")") {
                            if canScan() { select(link) }
                        }
                    }
                }
            }
        }
    }
}
