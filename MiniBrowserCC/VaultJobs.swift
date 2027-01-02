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
    var librarySeed = UUID()
    final class Activity: ObservableObject {
        enum Kind { case image, video, batch, edit }
        @Published var jobID: UUID?
        @Published var kind: Kind?
        @Published var phase = VaultEngine.Phase.preparing
        @Published var transfer: TransferSample?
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
    @Published private(set) var result: PendingMedia?
    @Published private(set) var activeOwner: ResourceID?
    @Published private(set) var interrupted = false
    var backgroundAt: TimeInterval?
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
        case files([URL]), web(String, Bool, Bool, MediaAccess = MediaAccess())
        case staged([StagedAsset], [Int], Bool, Bool)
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
            case .staged(let items, let prior, let keepImage, let keepMovie):
                skipped = prior
                for (i, item) in items.enumerated() {
                    if Task.isCancelled && !outputs.isEmpty {
                        skipped += items.dropFirst(i).map(\.index)
                        break
                    }
                    try Task.checkCancellation()
                    engine.progress("Đang xử lý \(i + 1)/\(items.count)", Double(i) / Double(items.count))
                    do {
                        if item.video {
                            let file = engine.path("mp4")
                            try FileManager.default.copyItem(at: item.file, to: file)
                            outputs.append(try await engine.processMovie(file, original: keepMovie, locator: nil, checkpoint: items.count == 1))
                        } else {
                            outputs.append(try engine.image(item.file, locator: item.locator, original: keepImage))
                        }
                    } catch {
                        if Task.isCancelled && !outputs.isEmpty {
                            skipped += items.dropFirst(i).map(\.index)
                            break
                        }
                        try Task.checkCancellation()
                        if items.count == 1 { throw error }
                        skipped.append(item.index)
                        Diagnostics.shared.point(.mediaItemFailure, in: engine.operation)
                    }
                }
            case .edit(let item, let ranges, let remove, let split, let high, let compress, let keep):
                engine.phase(.editing)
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
        interrupted = pending == nil
        activity.phase = pending == nil ? .interrupted : .pending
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
        activeOwner = owner ?? receipt.owner
        progress = 0
        activity.phase = .committing
        status = "Đang xác minh và ghi Kho…"
        progress = 0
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
        Diagnostics.shared.point(.mediaCommitted, in: timing)
        activity.phase = .completed
        result = receipt
        status = "Đã lưu \(receipt.items.count) mục."
        if receipt.items.count > 1 {
            let compressed = receipt.items.filter { $0.compression == .compressed }.count
            status += " Đã nén \(compressed)/\(receipt.items.count)."
        } else if let reason = receipt.items.first?.compression { status += " " + reason.label + "." }
        else if let item = receipt.items.first, item.video && item.bytes == item.originalBytes {
            status += " Giữ video gốc. Có thể nén sau."
        }
        if !receipt.skipped.isEmpty {
            status += " Bỏ qua mục số " + receipt.skipped.map { String($0) }.joined(separator: ", ")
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
        interrupted = false
        activity.phase = .preparing
        activity.transfer = nil
        result = nil
        token = DataOperationCancellation()
        if let draft { store.beginMetadataDraft(for: draft) }
        task = Task {
            let timing = Diagnostics.shared.begin(operation: true)
            defer {
                Diagnostics.shared.end(.mediaJob, timing)
                if let draft { store.endMetadataDraft(for: draft) }
                operation = nil
                activeOwner = nil
                token = nil
                task = nil
                running = false
            }
            do { try await work(timing) }
            catch {
                if !Task.isCancelled, let backgroundAt, ProcessInfo.processInfo.systemUptime - backgroundAt > 5 {
                    interrupted = true
                }
                progress = 0
                activity.phase = interrupted ? .interrupted : (Task.isCancelled ? .cancelled : .failed)
                Diagnostics.shared.point(Task.isCancelled ? .mediaCancel : .mediaFailure, in: timing)
                status = Task.isCancelled ? "Đã hủy." :
                    (error as? MediaIssue)?.rawValue ?? (error as? VaultError)?.message ??
                    "Không hoàn tất. Kiểm tra quyền đọc, kết nối và dung lượng."
                if occupied && pending == nil { pending = try? PendingMedia.read(in: folder) }
                if pending != nil {
                    activity.phase = .pending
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
        activity.jobID = id
        switch input {
        case .web(_, let movie, _, _): activity.kind = movie ? .video : .image
        case .edit: activity.kind = .edit
        case .files, .staged: activity.kind = .batch
        }
        activeOwner = row.id
        status = "Đang chuẩn bị…"
        run(store: store, draft: row.url) { [self] timing in
            defer { store.finishProduction(row.id) }
            let fm = FileManager.default
            try fm.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            occupied = true
            let engine = VaultEngine(folder: folder, row: row, operation: timing, phase: { [weak self] phase in
                Task { @MainActor in
                    guard self?.operation == id else { return }
                    if self?.activity.phase != phase {
                        self?.progress = 0
                        self?.activity.phase = phase
                    }
                }
            }, transferUpdate: { [weak self] sample in
                Task { @MainActor in
                    guard self?.operation == id else { return }
                    self?.activity.transfer = sample
                }
            }, coordinator: store) { [weak self] label, value in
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
    @ObservedObject private var jobs = VaultJobs.shared
    @State private var viewing: VaultMedia?
    @State private var confirmDiscard = false
    @State private var confirmRetry = false
    @State private var target: ResourceID?
    @State private var showMediaInfo = false

    private var activePercent: Int? {
        switch activity.phase {
        case .downloading:
            guard let sample = activity.transfer, let total = sample.total, total > 0 else { return nil }
            let ratio = Double(min(max(sample.bytes, 0), total)) / Double(total)
            return Int(ratio * 100)
        case .compressing:
            guard activity.progress > 0 else { return nil }
            return Int(min(max(activity.progress, 0), 1) * 100)
        default:
            return nil
        }
    }

    private var activeFraction: Double? {
        switch activity.phase {
        case .downloading:
            guard let sample = activity.transfer, let total = sample.total, total > 0 else { return nil }
            return Double(min(max(sample.bytes, 0), total)) / Double(total)
        case .compressing:
            guard activity.progress > 0 else { return nil }
            return min(max(activity.progress, 0), 1)
        default:
            return nil
        }
    }

    var body: some View {
        Group {
            if jobs.running {
                runningSection
            } else if jobs.occupied {
                pendingSection
            } else if let receipt = jobs.result {
                completedSection(receipt)
            } else if !activity.status.isEmpty {
                statusBannerSection
            }
        }
        .sheet(item: $viewing) { item in
            NavigationStack {
                if let owner = store.shelves().first(where: { $0.media.contains(item) }) {
                    LocalMediaDetail(store: store, row: owner, item: item)
                } else {
                    Text("Kết quả đã thay đổi. Xem lại trong Kho.")
                }
            }
        }
    }

    @ViewBuilder
    private var runningSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: runningIconName)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(runningTitle)
                            .font(.subheadline.weight(.semibold))
                        Text(activity.status.isEmpty ? "Đang xử lý…" : activity.status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(phaseHeadline)
                            .font(.headline)
                        Spacer()
                        if let pct = activePercent {
                            Text("\(pct)%")
                                .font(.title2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Color.indigo)
                        }
                    }

                    if let fraction = activeFraction {
                        ProgressView(value: fraction)
                            .tint(Color.indigo)
                    } else {
                        ProgressView()
                            .tint(Color.indigo)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if activity.phase == .downloading, let sample = activity.transfer {
                        downloadMetrics(sample)
                    }
                }

                activePhaseIndicator

                Text("Có thể thu nhỏ và tiếp tục duyệt web.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)

                Button(role: .destructive) {
                    jobs.cancel()
                } label: {
                    Text("Dừng tác vụ")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.red)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderless)
            }
            .padding(.vertical, 4)
        }
    }

    private var runningIconName: String {
        switch activity.phase {
        case .compressing: return "slider.horizontal.3"
        case .committing: return "archivebox"
        case .downloading: return "arrow.down.circle"
        default: return "arrow.triangle.2.circlepath"
        }
    }

    private var runningTitle: String {
        switch activity.phase {
        case .preparing: return "Chuẩn bị tác vụ"
        case .downloading: return "Đang tải xuống"
        case .verifying: return "Đang xác minh media"
        case .compressing:
            if activity.kind == .image { return "Đang nén ảnh" }
            if activity.kind == .video || activity.kind == .edit { return "Đang nén video" }
            return "Đang nén media"
        case .committing: return "Đang lưu vào Kho"
        case .editing, .exporting: return "Đang xử lý video"
        default: return "Đang xử lý"
        }
    }

    private var phaseHeadline: String {
        switch activity.phase {
        case .downloading: return "Đang tải media"
        case .compressing: return "Đang nén media"
        case .committing: return "Đang lưu vào Kho"
        case .verifying: return "Đang xác minh"
        default: return "Đang chuẩn bị"
        }
    }

    private var currentPhaseLabel: String {
        switch activity.phase {
        case .preparing: return "Chuẩn bị"
        case .downloading: return "Tải"
        case .verifying: return "Xác minh"
        case .compressing: return "Nén"
        case .editing, .exporting: return "Xử lý"
        case .committing: return "Lưu Kho"
        default: return "Đang xử lý"
        }
    }

    @ViewBuilder
    private func downloadMetrics(_ sample: TransferSample) -> some View {
        let downloaded = ByteCountFormatter.string(fromByteCount: sample.bytes, countStyle: .file)
        HStack {
            if let total = sample.total, total > 0 {
                let totalText = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                Text("\(downloaded) / ~\(totalText)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                Text("\(downloaded) · Chưa xác định tổng")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let speed = sample.speed, speed.isFinite, speed > 0 {
                Text(String(format: "%.1f MB/s", speed / 1e6))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        if let eta = sample.eta, let text = etaLabel(eta) {
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func etaLabel(_ seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max / 2) else { return nil }
        let s = Int(seconds.rounded())
        if s < 60 { return "Còn khoảng \(s) giây" }
        let m = s / 60
        let r = s % 60
        return r == 0 ? "Còn khoảng \(m) phút" : "Còn khoảng \(m) phút \(r) giây"
    }

    @ViewBuilder
    private var activePhaseIndicator: some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.mini)
                .tint(Color.indigo)
            Text("Giai đoạn hiện tại: \(currentPhaseLabel)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func completedSection(_ receipt: PendingMedia) -> some View {
        let inputBytes = receipt.items.reduce(Int64(0)) { $0 + Int64($1.originalBytes) }
        let outputBytes = receipt.items.reduce(Int64(0)) { $0 + Int64($1.bytes) }
        let compressedCount = receipt.items.filter { $0.compression == .compressed }.count
        let savedBytes = max(Int64(0), inputBytes - outputBytes)
        let savedPct = inputBytes > 0 ? (Double(savedBytes) * 100.0 / Double(inputBytes)) : 0
        let remainingRatio = inputBytes > 0 ? min(1.0, max(0.0, Double(outputBytes) / Double(inputBytes))) : 1.0
        let isPartial = !receipt.skipped.isEmpty
        let didCompress = receipt.parent == nil && compressedCount > 0 && savedBytes > 0
        let isSingle = receipt.items.count == 1

        Section {
            VStack(alignment: .leading, spacing: 14) {
                VStack(spacing: 8) {
                    Image(systemName: isPartial ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(isPartial ? Color.orange : Color.green)
                    Text(isPartial ? "Đã lưu một phần vào Kho" : "Đã lưu vào Kho")
                        .font(.title3.weight(.bold))
                    Text(completedSummaryText(receipt))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)

                if inputBytes > 0 && outputBytes > 0 {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(didCompress ? "Ban đầu" : "Dung lượng gốc")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(ByteCountFormatter.string(fromByteCount: inputBytes, countStyle: .file))
                                    .font(.title3.weight(.semibold).monospacedDigit())
                            }
                            Spacer()
                            Image(systemName: "arrow.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(didCompress ? "Sau nén" : "Đã lưu")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(ByteCountFormatter.string(fromByteCount: outputBytes, countStyle: .file))
                                    .font(.title3.weight(.semibold).monospacedDigit())
                            }
                        }

                        if didCompress {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.secondary.opacity(0.22))
                                    Capsule()
                                        .fill(Color.green)
                                        .frame(width: max(8, geo.size.width * remainingRatio))
                                }
                            }
                            .frame(height: 8)

                            Text(String(format: "Tiết kiệm %@ · %.1f%%",
                                        ByteCountFormatter.string(fromByteCount: savedBytes, countStyle: .file),
                                        savedPct))
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Color.green)
                                .frame(maxWidth: .infinity, alignment: .center)
                        } else if isSingle, let reason = receipt.items.first?.compression {
                            Text(reason.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                        }
                    }
                    .padding(12)
                    .background(Color(UIColor.secondarySystemFill), in: RoundedRectangle(cornerRadius: 12))
                }

                if isPartial {
                    Text("Bỏ qua mục số: " + receipt.skipped.map(String.init).joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if isSingle, let item = receipt.items.first {
                    Button {
                        viewing = item
                    } label: {
                        Label("Xem trong Kho", systemImage: "archivebox.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.green)
                } else {
                    ForEach(Array(receipt.items.enumerated()), id: \.element.id) { index, item in
                        Button {
                            viewing = item
                        } label: {
                            HStack {
                                Label("Xem mục \(index + 1)", systemImage: item.video ? "film" : "photo")
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: Int64(item.bytes), countStyle: .file))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }

                DisclosureGroup("Thông tin media", isExpanded: $showMediaInfo) {
                    VStack(alignment: .leading, spacing: 10) {
                        if isSingle, let first = receipt.items.first {
                            infoRow(label: "Định dạng", value: first.format.rawValue.uppercased())
                            if let duration = first.duration {
                                infoRow(label: "Thời lượng", value: VaultFormat.clock(duration))
                            }
                            if let reason = first.compression {
                                infoRow(label: "Trạng thái nén", value: reason.label)
                            }
                            if let locator = first.locator {
                                urlCopyRow(label: "URL stream", url: locator.rawValue)
                            }
                        } else {
                            infoRow(label: "Số mục đã lưu", value: "\(receipt.items.count) (đã nén \(compressedCount))")
                            ForEach(Array(receipt.items.enumerated()), id: \.element.id) { index, item in
                                Divider()
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text("Mục \(index + 1) · \(item.format.rawValue.uppercased())")
                                            .font(.caption.weight(.semibold))
                                        if let duration = item.duration {
                                            Text("· \(VaultFormat.clock(duration))")
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text(
                                            ByteCountFormatter.string(fromByteCount: Int64(item.originalBytes), countStyle: .file)
                                            + " → "
                                            + ByteCountFormatter.string(fromByteCount: Int64(item.bytes), countStyle: .file)
                                        )
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    }
                                    if let reason = item.compression {
                                        Text(reason.label)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    if let locator = item.locator {
                                        urlCopyRow(label: "URL stream mục \(index + 1)", url: locator.rawValue)
                                    }
                                }
                            }
                        }
                        Divider()
                        urlCopyRow(label: "URL web", url: receipt.source.rawValue)
                    }
                    .padding(.top, 6)
                }
                .font(.subheadline.weight(.medium))
            }
            .padding(.vertical, 4)
        }
    }

    private func completedSummaryText(_ receipt: PendingMedia) -> String {
        if receipt.items.count > 1 {
            let compressed = receipt.items.filter { $0.compression == .compressed }.count
            if compressed > 0 {
                return "\(receipt.items.count) mục · Đã nén \(compressed)/\(receipt.items.count)"
            }
            return "\(receipt.items.count) mục"
        }
        guard let item = receipt.items.first else { return "" }
        if let duration = item.duration {
            return "Video · \(VaultFormat.clock(duration))"
        }
        return "Ảnh · \(item.format.rawValue.uppercased())"
    }

    @ViewBuilder
    private func infoRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.weight(.medium).monospacedDigit())
        }
    }

    @ViewBuilder
    private func urlCopyRow(label: String, url: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = url
                } label: {
                    Label("Sao chép", systemImage: "doc.on.doc")
                        .font(.caption2)
                }
                .buttonStyle(.borderless)
            }
            Text(verbatim: url)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var pendingSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                    Text(activity.status.isEmpty ? "Còn kết quả chờ ghi." : activity.status)
                        .font(.subheadline.weight(.semibold))
                }
                if let receipt = jobs.pending {
                    Text(verbatim: receipt.source.rawValue)
                        .font(.caption)
                        .lineLimit(3)
                        .foregroundStyle(.secondary)
                    if jobs.prepared.isEmpty {
                        Button("Chuẩn bị xuất riêng") { jobs.prepareExports() }
                            .buttonStyle(.bordered)
                    } else {
                        ForEach(jobs.prepared, id: \.self) { url in
                            ShareLink(item: url) {
                                Label("Xuất tệp \((jobs.prepared.firstIndex(of: url) ?? 0) + 1)", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(.bordered)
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
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var statusBannerSection: some View {
        Section {
            HStack(spacing: 8) {
                Image(systemName: activity.status.hasPrefix("Đã lưu") ? "checkmark.circle.fill" : "info.circle")
                    .foregroundStyle(activity.status.hasPrefix("Đã lưu") ? Color.green : Color.orange)
                Text(activity.status)
                    .font(.subheadline)
            }
            .padding(.vertical, 2)
        }
    }
}

struct VaultImportView: View {
    @State private var presentation = UUID()
    let store: BrowserStore
    let row: BrowserStore.Shelf
    var authorized: () -> Bool = { true }
    let discovery: WebController?
    let canScan: () -> Bool

    var directType: String? = nil
    var rebind: (() -> Void)? = nil
    private var directMovie: Bool { row.directKind != nil || (directType != nil && canScan()) }
    private var manualLink: Binding<String> {
        Binding(get: { manualRaw }, set: { value in
            detected = nil
            manualRaw = value
            intake.probe(value, videos: true, access: MediaAccess(patterns: store.blockedMediaPatterns))
        })
    }

    private enum SourceTab: String, CaseIterable {
        case detected = "Đã phát hiện"
        case direct = "Link trực tiếp"
    }

    @State private var sourceTab: SourceTab = .detected
    @State private var detected: ExactResourceURL?
    @ObservedObject private var jobs = VaultJobs.shared
    @StateObject private var intake = IntakePreview()
    @State private var manualRaw = ""
    @AppStorage("media.video.keep") private var original = false
    @AppStorage("media.image.keep") private var keepImage = false
    @State private var zoomPreview: StagedAsset?
    @State private var didInitializeTab = false
    @State private var completedHere = false

    private var selectedLink: Binding<String?> {
        Binding(
            get: { detected?.rawValue },
            set: { next in
                detected = next.map { ExactResourceURL($0) }
            }
        )
    }

    private var directPreviewImage: StagedAsset? {
        guard sourceTab == .direct, intake.items.count == 1,
              let item = intake.items.first, !item.video, item.locator != nil else { return nil }
        return item
    }

    private var hasPhotosBatch: Bool {
        intake.items.contains(where: { $0.locator == nil })
    }

    private var canRescanPage: Bool {
        discovery != nil && canScan()
    }

    private var directVideoTarget: String? {
        guard sourceTab == .direct else { return nil }
        if let probed = intake.videoURL { return probed }
        if directMovie, let prefilled = detected, prefilled == row.url,
           manualRaw.trimmingCharacters(in: .whitespacesAndNewlines) == row.url.rawValue {
            return prefilled.rawValue
        }
        return nil
    }

    var body: some View {
        Group {
            if completedHere {
                Section {
                    Button {
                        presentation = UUID()
                        completedHere = false
                    } label: {
                        Label("Tải thêm mục khác", systemImage: "plus.circle")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            } else if !jobs.running && !jobs.occupied {
                if !hasPhotosBatch {
                    sourceCardSection
                    saveActionSection
                }
                IntakePanel(preview: intake, videos: true, downloaderLayout: true) { items, failed, keep, movie in
                    start(.staged(items, failed, keep, movie))
                }
            }
        }
        .onAppear {
            if !didInitializeTab {
                didInitializeTab = true
                if directMovie || row.directImage || !canRescanPage {
                    sourceTab = .direct
                } else {
                    sourceTab = .detected
                }
            }
            if manualRaw.isEmpty && directMovie && directType != nil && canScan() {
                detected = row.url
                manualRaw = row.url.rawValue
            } else if manualRaw.isEmpty && (row.directImage || directMovie) {
                manualLink.wrappedValue = row.url.rawValue
            }
        }
        .onChange(of: directType) { _ in
            if manualRaw.isEmpty && directType != nil && canScan() {
                sourceTab = .direct
                detected = row.url
                manualRaw = row.url.rawValue
            }
        }
        .fullScreenCover(item: $zoomPreview) { item in
            ZoomFile(url: item.file)
        }
        .disabled(jobs.running || jobs.occupied)
        .onChange(of: jobs.completedImport) { id in
            guard id == presentation else { return }
            intake.clear()
            detected = nil
            manualRaw = ""
            completedHere = true
        }
        .onChange(of: jobs.staleImport) { id in
            guard id == presentation, detected != nil, canScan() else { return }
            presentation = UUID()
            detected = nil
            discovery?.scanMedia(blockedPatterns: store.blockedMediaPatterns, detailed: true, refresh: true)
        }
    }

    @ViewBuilder
    private var sourceCardSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Nguồn media")
                        .font(.headline)
                    Spacer()
                    if let discovery, canScan() || rebind != nil {
                        Button("Dò lại") {
                            guard canScan() else { rebind?(); return }
                            detected = nil
                            discovery.scanMedia(
                                directType: directType,
                                blockedPatterns: store.blockedMediaPatterns,
                                detailed: true,
                                refresh: true
                            )
                        }
                        .font(.subheadline.weight(.medium))
                        .buttonStyle(.borderless)
                    }
                }

                Picker("Nguồn", selection: $sourceTab) {
                    Text(SourceTab.detected.rawValue).tag(SourceTab.detected)
                    Text(SourceTab.direct.rawValue).tag(SourceTab.direct)
                }
                .pickerStyle(.segmented)

                if sourceTab == .detected {
                    detectedSourceContent
                } else {
                    directSourceContent
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var detectedSourceContent: some View {
        if let discovery, canScan() {
            VaultDiscoveryPicker(
                controller: discovery,
                store: store,
                canScan: canScan,
                directType: directType,
                selectedLink: selectedLink
            ) { link in
                intake.clear()
                detected = ExactResourceURL(link)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Trang hiện tại chưa sẵn sàng để dò video.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Dán link trực tiếp") {
                    sourceTab = .direct
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderless)
            }
        }
    }

    @ViewBuilder
    private var directSourceContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                TextField("https://…", text: manualLink, axis: .vertical)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.subheadline)
                    .textSelection(.enabled)
                    .lineLimit(1...3)

                if !manualRaw.isEmpty {
                    Button {
                        manualLink.wrappedValue = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Xóa liên kết")
                }

                Button {
                    let board = UIPasteboard.general
                    if let pasted = board.url?.absoluteString ?? board.string {
                        manualLink.wrappedValue = pasted
                    }
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dán liên kết từ bộ nhớ tạm")
            }
            .padding(10)
            .background(Color(UIColor.secondarySystemFill), in: RoundedRectangle(cornerRadius: 10))

            if intake.checking {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Đang kiểm tra liên kết…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !intake.message.isEmpty {
                Text(intake.message)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if let image = directPreviewImage {
                directImagePreviewCard(image)
            } else if let target = directVideoTarget {
                let info = VaultFormat.hostAndTail(for: target)
                HStack(spacing: 8) {
                    Image(systemName: "film")
                        .font(.title3)
                        .foregroundStyle(Color.indigo)
                        .frame(width: 36, height: 36)
                        .background(Color(UIColor.secondarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(intake.videoKind ?? (info.isHLS ? "HLS" : (info.ext.isEmpty ? "Liên kết đã lưu" : info.ext)))
                            .font(.subheadline.weight(.semibold))
                        Text(info.host)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
            } else if manualRaw.isEmpty {
                Text("HTTPS · tự nhận diện ảnh tĩnh, MP4, HLS.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func directImagePreviewCard(_ image: StagedAsset) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                zoomPreview = image
            } label: {
                AlbumImage(file: image.file, limit: 768)
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)

            HStack {
                if let size = image.pixels {
                    Text("\(image.displayFormat) · \(Int(size.width)) × \(Int(size.height))")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.green)
                } else {
                    Text(image.displayFormat)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.green)
                }
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: Int64(image.bytes), countStyle: .file))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.primary)
            }

            Text("Chạm ảnh để xem toàn màn hình")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    @ViewBuilder
    private var saveActionSection: some View {
        if let image = directPreviewImage {
            Section("Chế độ lưu") {
                Picker("Chất lượng lưu ảnh", selection: $keepImage) {
                    Text("Tự nén").tag(false)
                    Text("Giữ gốc").tag(true)
                }
                .pickerStyle(.segmented)

                Text(keepImage
                     ? "Giữ nguyên dữ liệu ảnh nhận được."
                     : "Sử dụng cấu hình nén ảnh chung của MiniCC.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    start(.staged([image], intake.skipped, keepImage, original))
                } label: {
                    Label("Lưu ảnh vào Kho", systemImage: "archivebox.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            let activeVideoTarget: String? = (sourceTab == .detected)
                ? (canScan() ? detected?.rawValue : nil)
                : directVideoTarget
            Section("Chế độ lưu") {
                Picker("Chất lượng lưu", selection: $original) {
                    Text("Tự nén (~35 MB)").tag(false)
                    Text("Giữ gốc").tag(true)
                }
                .pickerStyle(.segmented)

                Text(original
                     ? "Lưu nguyên bản sau khi tải và xác minh xong."
                     : "Tải đầy đủ trước khi nén. Mục tiêu dung lượng mềm.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    guard let target = activeVideoTarget else { return }
                    start(.web(target, true, original))
                } label: {
                    Label("Tải và lưu vào Kho", systemImage: "arrow.down")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .disabled(activeVideoTarget == nil)
            }
        }
    }

    private func start(_ input: VaultJobs.Input) {
        guard authorized() else { jobs.status = VaultError.stale.message; return }
        if case .web(let link, let video, let original, _) = input {
            let expectedTab = sourceTab
            let expectedRaw = expectedTab == .direct ? manualRaw : (detected?.rawValue ?? "")
            if directMovie, ExactResourceURL(link) == row.url, detected == row.url {
                if let view = discovery?.webView, canScan(), let page = view.url, ExactResourceURL(page.absoluteString) == row.url {
                    Task { @MainActor in
                        let access = await MediaDiscovery.access(in: view, page: page, patterns: store.blockedMediaPatterns)
                        guard canScan(), authorized(), view.url == page, discovery?.webView === view, detected == row.url else { return }
                        jobs.start(.web(link, true, original, access), row: row, store: store, presentation: presentation)
                    }
                } else { jobs.start(input, row: row, store: store, presentation: presentation) }
                return
            }
            guard detected != ExactResourceURL(link) || canScan() else {
                jobs.status = "Trang đã đổi hoặc liên kết trùng với URL trang. Hãy dò lại."
                return
            }
            if detected == ExactResourceURL(link), let discovery {
                discovery.confirmDownload(link) { url, document in
                    let currentMatch = (expectedTab == .direct) ? (manualRaw == expectedRaw) : (detected == ExactResourceURL(link))
                    guard url != nil, let view = discovery.webView, canScan(), authorized(), currentMatch else {
                        if canScan(), authorized() {
                            detected = nil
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
                        let stillMatch = (expectedTab == .direct) ? (manualRaw == expectedRaw) : (detected == ExactResourceURL(link))
                        guard canScan(), authorized(), view.url == page, discovery.webView === view, stillMatch else { return }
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
    let directType: String?
    @Binding var selectedLink: String?
    let select: (String) -> Void

    @State private var active = false
    @State private var showAll = false
    @State private var expandedURLs = Set<Int>()

    private var orderedCandidates: [(offset: Int, link: String)] {
        let items = Array(controller.detectedMediaURLs.enumerated()).map { (offset: $0.offset, link: $0.element) }
        return items.sorted { lhs, rhs in
            let lHint = controller.hint(for: lhs.link)
            let rHint = controller.hint(for: rhs.link)
            let lPlaying = lHint?.playing == true
            let rPlaying = rHint?.playing == true
            if lPlaying != rPlaying { return lPlaying }
            return lhs.offset < rhs.offset
        }
    }

    private var primaryCandidate: (offset: Int, link: String)? {
        if let activeLink = selectedLink,
           let match = orderedCandidates.first(where: { $0.link == activeLink }) {
            return match
        }
        return orderedCandidates.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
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

            if !orderedCandidates.isEmpty {
                if showAll || orderedCandidates.count == 1 {
                    ForEach(orderedCandidates, id: \.offset) { item in
                        candidateCard(index: item.offset, link: item.link)
                    }
                } else if let primary = primaryCandidate {
                    candidateCard(index: primary.offset, link: primary.link, showExpandToggle: true)
                }

                Text("\(orderedCandidates.count) ứng viên · Chưa xác minh quảng cáo")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if active && controller.mediaStatus != .searching {
                Text("Chưa phát hiện nguồn trên trang này. Nhấn Dò lại hoặc chuyển sang Link trực tiếp.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear {
            guard canScan(), !active else { return }
            active = true
            controller.scanMedia(directType: directType, blockedPatterns: store.blockedMediaPatterns, detailed: true)
            fillCandidate()
        }
        .onChange(of: controller.detectedMediaURLs) { _ in fillCandidate() }
    }

    private func fillCandidate() {
        guard canScan() else { return }
        if let selectedLink, controller.detectedMediaURLs.contains(selectedLink) { return }
        selectedLink = orderedCandidates.first?.link
    }

    @ViewBuilder
    private func candidateCard(index: Int, link: String, showExpandToggle: Bool = false) -> some View {
        let info = VaultFormat.hostAndTail(for: link)
        let hint = controller.hint(for: link)
        let isSelected = (selectedLink == link)
        let isExpanded = expandedURLs.contains(index)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color(UIColor.tertiarySystemFill))
                        .frame(width: 48, height: 48)
                    Image(systemName: iconName(for: info, hint: hint))
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.green : badgeColor(for: info))
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("Video \(index + 1)")
                            .font(.subheadline.weight(.semibold))
                        if hint?.playing == true {
                            Text("Đang phát")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.18), in: Capsule())
                                .foregroundStyle(.green)
                        }
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                    }

                    Text(candidateMetaLine(info: info, hint: hint))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Text(info.host)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if showExpandToggle && orderedCandidates.count > 1 {
                    Button {
                        showAll.toggle()
                    } label: {
                        Image(systemName: showAll ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(6)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Xem danh sách ứng viên")
                } else if !info.isHTTPS {
                    Text("Cần HTTPS")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                } else {
                    Button {
                        if canScan() { select(link) }
                    } label: {
                        Text(isSelected ? "Đã chọn" : "Chọn")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isSelected ? .green : .indigo)
                    .controlSize(.small)
                }
            }

            if showExpandToggle && info.isHTTPS && !isSelected {
                Button {
                    if canScan() { select(link) }
                } label: {
                    Text("Chọn ứng viên này")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            DisclosureGroup(
                "Xem / sao chép URL",
                isExpanded: Binding(
                    get: { isExpanded },
                    set: { open in
                        if open { expandedURLs.insert(index) }
                        else { expandedURLs.remove(index) }
                    }
                )
            ) {
                VStack(alignment: .leading, spacing: 6) {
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
        .background(Color(UIColor.secondarySystemFill), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(isSelected ? Color.green.opacity(0.75) : Color.clear, lineWidth: 1.5)
        )
    }

    private func iconName(for info: (host: String, tail: String, ext: String, isHLS: Bool, isHTTPS: Bool),
                          hint: WebController.MediaHint?) -> String {
        if ["JPG", "JPEG", "PNG", "HEIC", "WEBP"].contains(info.ext) { return "photo" }
        return "film"
    }

    private func candidateMetaLine(info: (host: String, tail: String, ext: String, isHLS: Bool, isHTTPS: Bool),
                                   hint: WebController.MediaHint?) -> String {
        var parts = [String]()
        if info.isHLS {
            parts.append("HLS")
        } else if !info.ext.isEmpty {
            parts.append(info.ext)
        } else if let kind = hint?.kind, !kind.isEmpty {
            parts.append(kind)
        } else {
            parts.append("MEDIA")
        }
        if let w = hint?.width, let h = hint?.height, w > 0, h > 0 { parts.append("\(w)×\(h)") }
        if let duration = hint?.duration, duration.isFinite, duration > 0 {
            parts.append(VaultFormat.clock(duration))
        }
        return parts.joined(separator: " · ")
    }

    private func badgeColor(for info: (host: String, tail: String, ext: String, isHLS: Bool, isHTTPS: Bool)) -> Color {
        if info.isHLS { return .orange }
        if info.ext == "MP4" || info.ext == "M4V" || info.ext == "MOV" { return .indigo }
        if ["JPG", "JPEG", "PNG", "HEIC", "WEBP"].contains(info.ext) { return .teal }
        return .secondary
    }
}
