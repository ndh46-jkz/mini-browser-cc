import Foundation
import PhotosUI
import WebKit
import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers
import UIKit

struct ImportedPhoto: Transferable {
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
    final class Activity: ObservableObject {
        @Published var status = ""
        @Published var progress = 0.0
    }
    let activity = Activity()
    var status: String {
        get { activity.status }
        set { activity.status = newValue }
    }
    private var progress: Double {
        get { activity.progress }
        set { activity.progress = newValue }
    }
    @Published var running = false
    @Published var revision = 0
    @Published private(set) var completedImport: UUID?
    @Published private(set) var staleImport: UUID?
    private var task: Task<Void, Never>?
    private var token: DataOperationCancellation?
    private var operation: UUID?

    func cancel() {
        token?.cancel()
        task?.cancel()
    }

    enum Input {
        case files([URL]), photos([PhotosPickerItem]), web(String, Bool, Bool, MediaAccess = MediaAccess())
        case edit(VaultMedia, [ClipInterval], remove: Bool, split: Bool, high: Bool, compress: Bool, keep: Bool)

        func produce(_ engine: VaultEngine, store: BrowserStore) async throws -> ([VaultEngine.Output], UUID?, [Int]) {
            var outputs = [VaultEngine.Output]()
            var skipped = [Int]()
            switch self {
            case .web(let raw, let video, let original, let access):
                let patterns = await MainActor.run { store.blockedMediaPatterns }
                outputs.append(try await engine.download(raw, video: video, original: original, patterns: patterns, context: access))
            case .files(let urls):
                for (index, url) in urls.enumerated() {
                    if Task.isCancelled && !outputs.isEmpty { break }
                    try Task.checkCancellation()
                    engine.progress("Ảnh \(index + 1)/\(urls.count)", Double(index) / Double(urls.count))
                    do {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        outputs.append(try DataBackup.coordinatedRead(url) { try engine.image($0) })
                    } catch {
                        if Task.isCancelled && !outputs.isEmpty { break }
                        try Task.checkCancellation()
                        skipped.append(index + 1)
                        Diagnostics.shared.point(.mediaItemFailure, in: engine.operation)
                    }
                }
            case .photos(let photos):
                for (index, photo) in photos.enumerated() {
                    if Task.isCancelled && !outputs.isEmpty { break }
                    try Task.checkCancellation()
                    engine.progress("Ảnh \(index + 1)/\(photos.count)", Double(index) / Double(photos.count))
                    do {
                        guard let copy = try await photo.loadTransferable(type: ImportedPhoto.self) else { throw MediaIssue.image }
                        defer { try? FileManager.default.removeItem(at: copy.url) }
                        outputs.append(try engine.image(copy.url))
                    } catch {
                        if Task.isCancelled && !outputs.isEmpty { break }
                        try Task.checkCancellation()
                        skipped.append(index + 1)
                        Diagnostics.shared.point(.mediaItemFailure, in: engine.operation)
                    }
                }
            case .edit(let item, let ranges, let remove, let split, let high, let compress, let keep):
                let url = engine.path(item.format.rawValue)
                let storage = try await store.previewStorage(item)
                try storage.previewLink(item, at: url)
                defer { try? FileManager.default.removeItem(at: url) }
                let handle = try DataBackup.regularFile(url)
                defer { try? handle.close() }
                try VaultStorage.transfer(handle, item, nil, nil)
                outputs = try await engine.edit(url, item: item, ranges: ranges, remove: remove, split: split,
                                                high: high, compress: compress)
                return (outputs, keep ? nil : item.id, [])
            }
            guard !outputs.isEmpty else { throw MediaIssue.image }
            return (outputs, nil, skipped)
        }
    }

    private let folder: URL
    @Published private(set) var pending: PendingMedia?
    @Published private(set) var occupied = false

    init(support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) {
        folder = support.appendingPathComponent("MiniCC-PendingMedia", isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        occupied = true
        pending = try? PendingMedia.read(in: folder)
        status = pending == nil ? "Phiên xử lý bị gián đoạn. Không đọc được danh sách kết quả." :
            "Còn kết quả chờ ghi. Kiểm tra Kho trước khi thử lại."
    }

    @Published private(set) var prepared = [URL]()

    // Even after an ambiguous acknowledgment a pending file can share
    // its inode with a committed asset. Never hand that link to a provider.
    func prepareExports() {
        guard !running, let pending, prepared.isEmpty else { return }
        running = true
        status = "Đang xác minh bản xuất…"
        let source = folder
        task = Task {
            defer { running = false; task = nil }
            do {
                let copies = try await Self.exportCopies(pending, from: source)
                prepared = copies
                status = "Chọn tệp để chia sẻ. Kết quả vẫn chờ ghi vào Kho."
            } catch {
                status = Task.isCancelled ? "Đã hủy xuất." : "Không thể xác minh bản xuất. Kiểm tra tệp và dung lượng."
            }
        }
    }

    private nonisolated static func exportCopies(_ receipt: PendingMedia, from folder: URL) async throws -> [URL] {
        var copies = [URL]()
        do {
            for (item, source) in try receipt.outputs(in: folder) {
                try Task.checkCancellation()
                let input = try DataBackup.regularFile(source)
                defer { try? input.close() }
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(item.format.rawValue)
                let output = try DataBackup.exclusiveFile(url)
                copies.append(url)
                defer { try? output.close() }
                try VaultStorage.transfer(input, item, output, nil)
                try output.synchronize()
            }
            return copies
        } catch {
            for url in copies { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    private func clean() {
        for url in prepared { try? FileManager.default.removeItem(at: url) }
        prepared = []
        do {
            try FileManager.default.removeItem(at: folder)
            occupied = false
            pending = nil
        } catch {
            pending = nil
            occupied = true
            status += " Chưa dọn được thư mục xử lý."
        }
    }

    func discard() {
        guard occupied, !running else { return }
        Diagnostics.shared.count(.mediaDiscard)
        status = "Đã bỏ kết quả chờ."
        clean()
    }

    private func commit(_ receipt: PendingMedia, store: BrowserStore, owner: ResourceID?,
                        timing: Diagnostics.Timing?) async throws {
        status = "Đang xác minh và ghi Kho…"
        progress = 1
        let stage = Diagnostics.shared.begin(in: timing)
        defer { Diagnostics.shared.end(.mediaCommit, stage) }
        // Retry only transient gate contention. Never repeat production,
        // retry ambiguous I/O or change owners on a timer.
        for attempt in 0...2 {
            try Task.checkCancellation()
            let result: Result<Void, VaultError> = await withCheckedContinuation { continuation in
                store.commitPending(receipt, folder: folder, confirmedDraftOwner: owner, cancellation: token) {
                    continuation.resume(returning: $0)
                }
            }
            if case .failure(.busy) = result, attempt < 2 {
                Diagnostics.shared.point(.mediaRetry, in: timing)
                try await Task.sleep(nanoseconds: attempt == 0 ? 150_000_000 : 350_000_000)
                continue
            }
            try result.get()
            break
        }
        status = "Đã lưu \(receipt.items.count) mục."
        if let reason = receipt.items.first?.compression { status += " " + reason.label + "." }
        else if let item = receipt.items.first, item.video && item.bytes == item.originalBytes {
            status += " Giữ video gốc. Có thể nén sau."
        }
        if !receipt.skipped.isEmpty {
            status += " Lỗi ảnh số " + receipt.skipped.map { String($0) }.joined(separator: ", ")
        }
        clean()
        revision += 1
    }

    func reconcile(store: BrowserStore) {
        guard !running, occupied else { return }
        if pending == nil, let recovered = try? PendingMedia.read(in: folder) {
            pending = recovered
            status = "Đã đọc lại kết quả chờ. Kiểm tra Kho trước khi thử lại."
        }
        guard let pending else { return }
        running = true
        store.acknowledgeInstalled(pending) { [self] installed in
            if installed {
                status = "Đã xác minh kết quả đã lưu."
                clean()
                revision += 1
            }
            running = false
        }
    }

    func retry(store: BrowserStore, owner: ResourceID?) {
        guard !running, let pending else { return }
        let id = pending.draft ? owner ?? pending.owner : pending.owner
        guard store.beginProduction(id) else { status = VaultError.busy.message; return }
        run(store: store, draft: nil) { timing in
            defer { store.finishProduction(id) }
            Diagnostics.shared.point(.mediaRetry, in: timing)
            if pending.draft, let owner {
                let bound = try store.bindDraft(pending, to: owner, in: self.folder)
                self.pending = bound
                try await self.commit(bound, store: store, owner: nil, timing: timing)
            } else {
                try await self.commit(pending, store: store, owner: nil, timing: timing)
            }
        }
    }

    private func run(store: BrowserStore, draft: ExactResourceURL?,
                     work: @escaping @MainActor (Diagnostics.Timing?) async throws -> Void) {
        running = true
        progress = 0
        token = DataOperationCancellation()
        if let draft { store.beginMetadataDraft(for: draft) }
        task = Task {
            let timing = Diagnostics.shared.begin(operation: true)
            defer {
                Diagnostics.shared.end(.mediaJob, timing)
                if let draft { store.endMetadataDraft(for: draft) }
                operation = nil
                token = nil
                task = nil
                running = false
            }
            do { try await work(timing) }
            catch {
                Diagnostics.shared.point(Task.isCancelled ? .mediaCancel : .mediaFailure, in: timing)
                status = Task.isCancelled ? "Đã hủy." :
                    (error as? MediaIssue)?.rawValue ?? (error as? VaultError)?.message ??
                    "Không hoàn tất. Kiểm tra quyền đọc, kết nối và dung lượng."
                if occupied && pending == nil { pending = try? PendingMedia.read(in: folder) }
                if pending != nil {
                    status += " Đã giữ kết quả. Kiểm tra Kho trước khi ghi lại."
                    revision += 1
                } else if occupied {
                    // A failed read does not establish that no checkpoint exists.
                    let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
                    if files?.contains("ready.json") == false { clean() }
                    else { status += " Chưa đọc được kết quả. Đã giữ tệp để kiểm tra lại khi mở Kho." }
                }
            }
        }
    }

    func start(_ input: Input, row: BrowserStore.Shelf, store: BrowserStore, presentation: UUID? = nil) {
        guard !running else { return }
        guard !occupied else { status = "Cần xử lý kết quả đang chờ trong Kho."; return }
        guard store.beginProduction(row.id) else { status = VaultError.busy.message; return }
        let id = UUID()
        operation = id
        status = "Đang chuẩn bị…"
        run(store: store, draft: row.url) { [self] timing in
            defer { store.finishProduction(row.id) }
            let fm = FileManager.default
            try fm.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            occupied = true
            let engine = VaultEngine(folder: folder, row: row, operation: timing, coordinator: store) { [weak self] label, value in
                Task { @MainActor in
                    guard self?.operation == id else { return }
                    if self?.status != label { self?.status = label }
                    self?.progress = value
                }
            }
            let produced: ([VaultEngine.Output], UUID?, [Int])
            do { produced = try await input.produce(engine, store: store) }
            catch {
                if let issue = error as? MediaIssue, [.unauthorized, .forbidden, .expired].contains(issue) {
                    staleImport = presentation
                }
                throw error
            }
            let (outputs, replaced, skipped) = produced
            operation = nil
            let receipt = PendingMedia(row: row, outputs: outputs, replacing: replaced, skipped: skipped)
            pending = receipt
            try receipt.persist(in: folder)
            try Task.checkCancellation()
            try await commit(receipt, store: store, owner: nil, timing: timing)
            completedImport = presentation
        }
    }
}

struct VaultJobStatus: View {
    let store: BrowserStore
    @ObservedObject private var activity = VaultJobs.shared.activity
    @State private var confirmDiscard = false
    @State private var confirmRetry = false
    @State private var target: ResourceID?
    @ObservedObject private var jobs = VaultJobs.shared

    var body: some View {
        if !activity.status.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        if jobs.running {
                            ProgressView()
                        } else {
                            Image(systemName: activity.status.hasPrefix("Đã lưu") ? "checkmark.circle.fill" : "info.circle")
                                .foregroundStyle(activity.status.hasPrefix("Đã lưu") ? Color.green : Color.orange)
                        }
                        Text(activity.status)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if jobs.running && activity.progress > 0 {
                            Text("\(Int(min(max(activity.progress, 0), 1) * 100))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    if jobs.occupied && !jobs.running {
                        if let receipt = jobs.pending {
                            Text(verbatim: receipt.source.rawValue).font(.caption).lineLimit(3)
                            if jobs.prepared.isEmpty {
                                Button("Chuẩn bị xuất riêng") { jobs.prepareExports() }.buttonStyle(.bordered)
                            } else {
                                ForEach(jobs.prepared, id: \.self) { url in
                                    ShareLink(item: url) {
                                        Label("Xuất tệp \((jobs.prepared.firstIndex(of: url) ?? 0) + 1)", systemImage: "square.and.arrow.up")
                                    }.buttonStyle(.bordered)
                                }
                            }
                            Button("Ghi lại kết quả (\(receipt.items.count))") {
                                target = receipt.draft ? store.resourceReference(for: receipt.source)?.id : nil
                                confirmRetry = true
                            }
                            .buttonStyle(.bordered)
                            .confirmationDialog("Ghi kết quả vào Kho?", isPresented: $confirmRetry, titleVisibility: .visible) {
                                Button(receipt.draft ? (target == nil ? "Tạo trang từ bản nháp" : "Thêm vào trang đã lưu cùng URL") :
                                        (receipt.replacing == nil ? "Thêm vào trang ban đầu" : "Thay video ban đầu")) {
                                    jobs.retry(store: store, owner: target)
                                }
                            }
                        }
                        Button("Bỏ kết quả chờ", role: .destructive) { confirmDiscard = true }
                            .buttonStyle(.bordered)
                            .confirmationDialog("Xóa vĩnh viễn kết quả chờ? Giữ nguyên dữ liệu đã ghi vào Kho.",
                                                isPresented: $confirmDiscard, titleVisibility: .visible) {
                                Button("Xóa kết quả chờ", role: .destructive) { jobs.discard() }
                            }
                    }
                    if jobs.running {
                        ProgressView(value: min(max(activity.progress, 0), 1))
                        HStack {
                            Text("Giữ app mở khi xử lý. Có thể đóng Kho để duyệt web.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Hủy", role: .cancel) { jobs.cancel() }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.bordered)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

struct VaultImportView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var presentation = UUID()
    let store: BrowserStore
    let row: BrowserStore.Shelf
    var authorized: () -> Bool = { true }
    let discovery: WebController?
    let canScan: () -> Bool

    @State private var detected: ExactResourceURL?
    @ObservedObject private var jobs = VaultJobs.shared
    @State private var photos = [PhotosPickerItem]()
    @State private var raw = ""
    @State private var original = false
    @State private var video = true
    @State private var confirmedLinks = Set<String>()
    @State private var showManualURL = false

    private var selectedInfo: (host: String, tail: String, ext: String, isHLS: Bool, isHTTPS: Bool)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return VaultFormat.hostAndTail(for: trimmed)
    }

    var body: some View {
        Group {
            Section("Nhập ảnh") {
                PhotosPicker(selection: $photos, matching: .images) {
                    HStack(spacing: 12) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.title3)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Nhập ảnh từ Photos")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("Chọn một hoặc nhiều ảnh tĩnh từ thư viện máy.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 3)
                }
                .onChange(of: photos) { items in
                    guard !items.isEmpty else { return }
                    photos = []
                    start(.photos(items))
                }

                Text("Lưu ảnh từ web: dán URL ảnh trực tiếp (HTTPS) ở mục tải bên dưới, hoặc lưu ảnh về Photos rồi nhập vào Kho.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let discovery, canScan() {
                Section {
                    VaultDiscoveryPicker(
                        controller: discovery,
                        store: store,
                        canScan: canScan,
                        confirmedLinks: $confirmedLinks
                    ) { link in
                        raw = link
                        detected = ExactResourceURL(link)
                        video = true
                        confirmedLinks.insert(link)
                        showManualURL = false
                    }
                } header: {
                    Text("Dò video trên trang hiện tại")
                } footer: {
                    Text("Ưu tiên video đang phát. Hãy kiểm tra nguồn trước khi tải.")
                }
            }

            Section("Tải media trực tiếp (HTTPS)") {
                if let info = selectedInfo {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(info.ext.isEmpty ? "MEDIA" : info.ext)
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(info.isHLS ? Color.orange.opacity(0.2) : Color.accentColor.opacity(0.16), in: Capsule())
                                .foregroundStyle(info.isHLS ? Color.orange : Color.accentColor)
                            Text(info.host)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Button("Xóa") {
                                raw = ""
                                detected = nil
                            }
                            .font(.caption)
                            .buttonStyle(.borderless)
                        }
                        Text(verbatim: raw).font(.caption).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        if info.isHLS {
                            Label("HLS VOD · fMP4 hoặc TS H.264/AAC, không mã hóa.", systemImage: "exclamationmark.triangle")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(.vertical, 2)

                    DisclosureGroup("Xem hoặc sửa URL đầy đủ", isExpanded: $showManualURL) {
                        TextField("Liên kết HTTPS trực tiếp", text: $raw, axis: .vertical)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.caption)
                            .textSelection(.enabled)
                    }
                    .font(.caption)
                } else {
                    TextField("Dán liên kết HTTPS trực tiếp (MP4 / ảnh)", text: $raw)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Picker("Loại tệp", selection: $video) {
                    Text("Video").tag(true)
                    Text("Ảnh").tag(false)
                }
                .pickerStyle(.segmented)

                if video {
                    Picker("Chất lượng lưu", selection: $original) {
                        Text("Tự nén (~35 MB)").tag(false)
                        Text("Giữ gốc").tag(true)
                    }
                    .pickerStyle(.segmented)

                    Text(original
                         ? "Lưu nguyên bản sau khi tải và xác minh xong (tốn dung lượng hơn)."
                         : "Tải đủ trước khi tự nén. Mục tiêu mềm khoảng 35 MB (video dài có thể cao hơn). Nếu nén không nhẹ hơn hoặc máy nóng sẽ tự giữ bản tải gốc.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button {
                    start(.web(raw, video, original))
                } label: {
                    Text("Tải và lưu vào Kho")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Text("HTTPS · ảnh tĩnh, MP4, HLS VOD. Dùng cookie phù hợp với từng máy chủ khi chọn từ trang.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(jobs.running || jobs.occupied)
        .onChange(of: jobs.completedImport) { if $0 == presentation { dismiss() } }
        .onChange(of: jobs.staleImport) { id in
            guard id == presentation, detected != nil, canScan() else { return }
            presentation = UUID()
            discovery?.scanMedia(blockedPatterns: store.blockedMediaPatterns, detailed: true, refresh: true)
        }
    }

    private func start(_ input: VaultJobs.Input) {
        guard authorized() else { jobs.status = VaultError.stale.message; return }
        if case .web(let link, let video, let original, _) = input {
            guard !row.isDraft || ExactResourceURL(link) != row.url,
                  detected != ExactResourceURL(link) || canScan() else {
                jobs.status = "Trang đã đổi hoặc liên kết trùng với URL trang. Hãy dò lại."
                return
            }
            if detected == ExactResourceURL(link), let discovery {
                discovery.confirmDownload(link) { url, document in
                    guard url != nil, let view = discovery.webView, canScan(), authorized(),
                          ExactResourceURL(raw) == ExactResourceURL(link) else {
                        if canScan(), authorized() {
                            discovery.scanMedia(blockedPatterns: store.blockedMediaPatterns, detailed: true, refresh: true)
                        }
                        jobs.status = "Nguồn đã thay đổi hoặc không hỗ trợ tải. Chọn lại video."; return
                    }
                    let page = view.url
                    Task { @MainActor in
                        var access = MediaAccess()
                        if let document {
                            access = await MediaDiscovery.access(in: view, page: document, patterns: store.blockedMediaPatterns)
                        }
                        guard canScan(), authorized(), view.url == page, discovery.webView === view,
                              ExactResourceURL(raw) == ExactResourceURL(link) else { return }
                        jobs.start(.web(link, video, original, access), row: row, store: store, presentation: presentation)
                    }
                }
                return
            }
        }
        jobs.start(input, row: row, store: store, presentation: presentation)
    }
}

private struct VaultDiscoveryPicker: View {
    @ObservedObject var controller: WebController
    let store: BrowserStore
    let canScan: () -> Bool
    @Binding var confirmedLinks: Set<String>
    let select: (String) -> Void

    @State private var active = false
    @State private var expandedURLs = Set<Int>()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                guard canScan() else { return }
                active = true
                controller.scanMedia(blockedPatterns: store.blockedMediaPatterns, detailed: true, refresh: true)
            } label: {
                Label(active ? "Dò lại video trên trang này" : "Dò video trên trang này", systemImage: "magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.bordered)
            .onAppear {
                guard canScan() else { return }
                active = true
                controller.scanMedia(blockedPatterns: store.blockedMediaPatterns, detailed: true)
            }

            if active && canScan() {
                if controller.mediaStatus == .searching {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Đang dò ứng viên video…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let message = controller.mediaStatus.message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !controller.detectedMediaURLs.isEmpty {
                    Text("Tìm thấy \(controller.detectedMediaURLs.count) ứng viên · chưa xác minh quảng cáo")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ForEach(Array(controller.detectedMediaURLs.enumerated()), id: \.offset) { index, link in
                        candidateCard(index: index, link: link)
                    }
                }
            }
        }
    }

    private func candidateCard(index: Int, link: String) -> some View {
        let info = VaultFormat.hostAndTail(for: link)
        let isConfirmed = confirmedLinks.contains(link)
        let isExpanded = expandedURLs.contains(index)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("#\(index + 1)")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(.secondary)

                        Text(info.ext.isEmpty ? "KHÁC" : info.ext)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(badgeColor(for: info).opacity(0.18), in: Capsule())
                            .foregroundStyle(badgeColor(for: info))

                        if isConfirmed {
                            Label("Đã chọn", systemImage: "checkmark.circle.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.green)
                        }
                    }

                    Text(verbatim: link)
                        .font(.caption).foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(info.host)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Text(classificationText(for: info))
                        .font(.caption2)
                        .foregroundStyle(info.isHLS ? .orange : .secondary)
                }

                Spacer(minLength: 4)

                if !info.isHTTPS {
                    Text("Cần HTTPS")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    Button {
                        if canScan() { select(link) }
                    } label: {
                        Text(isConfirmed ? "Đã chọn" : "Chọn")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isConfirmed ? .green : .accentColor)
                }
            }

            DisclosureGroup(
                "Sao chép URL",
                isExpanded: Binding(
                    get: { isExpanded },
                    set: { open in
                        if open { expandedURLs.insert(index) }
                        else { expandedURLs.remove(index) }
                    }
                )
            ) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: link)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(.top, 2)
                    Button {
                        UIPasteboard.general.string = link
                    } label: {
                        Label("Sao chép URL", systemImage: "doc.on.doc")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(Color(UIColor.secondarySystemFill), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isConfirmed ? Color.green.opacity(0.7) : Color.secondary.opacity(0.18), lineWidth: 1)
        )
    }

    private func badgeColor(for info: (host: String, tail: String, ext: String, isHLS: Bool, isHTTPS: Bool)) -> Color {
        if info.isHLS { return .orange }
        if info.ext == "MP4" || info.ext == "M4V" || info.ext == "MOV" { return .accentColor }
        if ["JPG", "JPEG", "PNG", "HEIC", "WEBP"].contains(info.ext) { return .teal }
        return .secondary
    }

    private func classificationText(for info: (host: String, tail: String, ext: String, isHLS: Bool, isHTTPS: Bool)) -> String {
        if info.isHLS { return "HLS · VOD" }
        if !info.isHTTPS { return "Không phải HTTPS · không tải trực tiếp được" }
        if ["JPG", "JPEG", "PNG", "HEIC", "WEBP"].contains(info.ext) { return "Ứng viên ảnh · kiểm tra trước khi tải" }
        if info.ext == "MP4" || info.ext == "M4V" || info.ext == "MOV" { return "Ứng viên video trực tiếp · chưa xác minh quảng cáo" }
        return "Ứng viên chưa xác minh · kiểm tra tên tệp và host"
    }
}
