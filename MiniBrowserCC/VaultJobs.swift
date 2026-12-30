import Foundation
import PhotosUI
import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers
import UIKit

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
                for (index, url) in urls.enumerated() {
                    try Task.checkCancellation()
                    engine.progress("Ảnh \(index + 1)/\(urls.count)", Double(index) / Double(urls.count))
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    outputs.append(try DataBackup.coordinatedRead(url) { try engine.image($0) })
                }
            case .photos(let photos):
                for (index, photo) in photos.enumerated() {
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
                status = "Đang xác minh và ghi Kho…"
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
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        if jobs.running {
                            ProgressView()
                        } else {
                            Image(systemName: jobs.status.hasPrefix("Đã lưu") ? "checkmark.circle.fill" : "info.circle")
                                .foregroundStyle(jobs.status.hasPrefix("Đã lưu") ? Color.green : Color.orange)
                        }
                        Text(jobs.status)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if jobs.running && jobs.progress > 0 {
                            Text("\(Int(min(max(jobs.progress, 0), 1) * 100))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    if jobs.running {
                        ProgressView(value: min(max(jobs.progress, 0), 1))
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
                    Text("Chưa tự lọc quảng cáo. Hãy kiểm tra tên tệp, đuôi và host trước khi chọn tải.")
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
                        Text(info.tail)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                        if info.isHLS {
                            Label("HLS (.m3u8) hiện chưa hỗ trợ tải offline.", systemImage: "exclamationmark.triangle")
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
                .disabled(raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (selectedInfo?.isHLS == true))

                Text("Chỉ hỗ trợ HTTPS trực tiếp (ảnh tĩnh, MP4). Chưa hỗ trợ HLS offline, redirect hoặc cookie đăng nhập.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(jobs.running)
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
    @Binding var confirmedLinks: Set<String>
    let select: (String) -> Void

    @State private var active = false
    @State private var expandedURLs = Set<Int>()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                guard canScan() else { return }
                active = true
                controller.scanMedia(blockedPatterns: store.blockedMediaPatterns, detailed: true)
            } label: {
                Label(active ? "Dò lại video trên trang này" : "Dò video trên trang này", systemImage: "magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.bordered)
            .onDisappear { if active { controller.endMediaDiscovery() } }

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

                    Text(info.tail)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)

                    Text(info.host)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Text(classificationText(for: info))
                        .font(.caption2)
                        .foregroundStyle(info.isHLS ? .orange : .secondary)
                }

                Spacer(minLength: 4)

                if info.isHLS {
                    Text("Chưa hỗ trợ")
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
                "Xem URL đầy đủ",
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
        if info.isHLS { return "Luồng HLS (.m3u8) · chưa hỗ trợ tải offline" }
        if !info.isHTTPS { return "Không phải HTTPS · không tải trực tiếp được" }
        if ["JPG", "JPEG", "PNG", "HEIC", "WEBP"].contains(info.ext) { return "Ứng viên ảnh · kiểm tra trước khi tải" }
        if info.ext == "MP4" || info.ext == "M4V" || info.ext == "MOV" { return "Ứng viên video trực tiếp · chưa xác minh quảng cáo" }
        return "Ứng viên chưa xác minh · kiểm tra tên tệp và host"
    }
}
