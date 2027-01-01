import SwiftUI
import AVKit
import AVFoundation
import ImageIO

// These are process-local, disposable links only. A kill can leave a
// reference to retired bytes until the next preview or system cleanup.
private enum PreviewFiles {
    static let directory: URL = {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("MiniCC-PreviewLinks", isDirectory: true)
        try? fm.removeItem(at: root)
        return root
    }()

    static func destination(_ item: VaultMedia) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(item.format.rawValue)
    }
}

private final class VaultThumbCache {
    static let shared = VaultThumbCache()
    private let cache = NSCache<NSString, UIImage>()
    private var memoryObserver: NSObjectProtocol?

    private init() {
        cache.countLimit = 80
        cache.totalCostLimit = 12 * 1024 * 1024
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.cache.removeAllObjects()
        }
    }

    deinit {
        if let memoryObserver {
            NotificationCenter.default.removeObserver(memoryObserver)
        }
    }

    private func key(_ id: UUID, maxPixelSize: Int) -> NSString {
        "\(id.uuidString)_\(maxPixelSize)" as NSString
    }

    func image(id: UUID, maxPixelSize: Int) -> UIImage? {
        cache.object(forKey: key(id, maxPixelSize: maxPixelSize))
    }

    func store(_ image: UIImage, id: UUID, maxPixelSize: Int, cost: Int) {
        cache.setObject(image, forKey: key(id, maxPixelSize: maxPixelSize), cost: max(1, cost))
    }
}

private actor VaultThumbnails {
    static let shared = VaultThumbnails()

    func image(_ item: VaultMedia, storage: VaultStorage, maxPixelSize: Int = 192) throws -> UIImage {
        let maxPixel = max(32, min(512, maxPixelSize))
        if let cached = VaultThumbCache.shared.image(id: item.id, maxPixelSize: maxPixel) { return cached }
        try Task.checkCancellation()
        let path = try PreviewFiles.destination(item)
        try storage.previewLink(item, at: path)
        defer { try? FileManager.default.removeItem(at: path) }
        try Task.checkCancellation()
        let frame: CGImage
        if item.video {
            try VaultEngine.requireMovieHeader(path)
            let generator = AVAssetImageGenerator(asset: VaultEngine.localAsset(path))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
            frame = try generator.copyCGImage(at: .zero, actualTime: nil)
        } else {
            guard let source = CGImageSourceCreateWithURL(path as CFURL, nil),
                  let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixel
                  ] as CFDictionary) else { throw VaultError.damaged }
            frame = thumb
        }
        try Task.checkCancellation()
        let result = UIImage(cgImage: frame)
        VaultThumbCache.shared.store(result, id: item.id, maxPixelSize: maxPixel, cost: frame.bytesPerRow * frame.height)
        return result
    }
}

struct MediaThumb: View {
    let store: BrowserStore
    let item: VaultMedia
    var size: CGSize = CGSize(width: 72, height: 54)
    var fit: Bool = false
    var cornerRadius: CGFloat = 8
    var showPlayOverlay: Bool = true
    var maxPixelSize: Int = 192
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(Color(UIColor.tertiarySystemFill))
            if let image {
                if fit {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: size.width, height: size.height)
                } else {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                }
            } else {
                Image(systemName: item.video ? "film" : "photo")
                    .foregroundStyle(.secondary)
            }
            if showPlayOverlay && item.video && image != nil {
                Image(systemName: "play.fill")
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(Color.black.opacity(0.65), in: Circle())
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .task(id: "\(item.id.uuidString)_\(maxPixelSize)") {
            image = nil
            guard let storage = try? store.previewStorage(item) else { return }
            let result = try? await VaultThumbnails.shared.image(item, storage: storage, maxPixelSize: maxPixelSize)
            if !Task.isCancelled { image = result }
        }
    }
}

struct LocalMediaDetail: View {
    @Environment(\.dismiss) private var dismiss
    let store: BrowserStore
    let row: BrowserStore.Shelf
    let item: VaultMedia
    var openSource: ((ExactResourceURL) -> Void)? = nil

    @ObservedObject private var jobs = VaultJobs.shared
    @State private var player: AVPlayer?
    @State private var photo: UIImage?
    @State private var file: URL?
    @State private var lease: URL?
    @State private var preparing = false
    @State private var error = ""
    @State private var ranges = [ClipInterval]()
    @State private var remove = false
    @State private var split = false
    @State private var high = false
    @State private var keep = false
    @State private var compress = false
    @State private var showEditor = false
    @State private var moving = false
    @State private var deleting = false
    @State private var showFullscreen = false
    @State private var showFullImage = false
    @State private var showProvenance = false
    @State private var seamTask: Task<Void, Never>?
    @State private var isPlaying = false

    private var sizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(item.bytes), countStyle: .file)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                mediaStage

                if !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .padding(.horizontal)
                }

                VaultJobStatus(store: store)
                    .padding(.horizontal)

                if player != nil || photo != nil {
                    actionBar
                        .padding(.horizontal)
                }

                provenanceCard
                    .padding(.horizontal)
            }
            .padding(.vertical, 12)
        }
        .background(Color(UIColor.systemGroupedBackground))
        .navigationTitle(item.video ? "Video" : "Ảnh")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button("Chuyển media sang trang khác") { moving = true }
                    if let link = item.locator { Button("Sao chép URL media") { UIPasteboard.general.string = link.rawValue } }
                    Button("Xóa media", role: .destructive) { deleting = true }
                    if let file {
                        ShareLink(item: file) {
                            Label("Chia sẻ / Xuất tệp", systemImage: "square.and.arrow.up")
                        }
                    } else if lease != nil {
                        prepareExport
                    }
                    if let openSource {
                        Button {
                            openSource(item.source)
                        } label: {
                            Label("Về trang nguồn", systemImage: "safari")
                        }
                    }
                    Button {
                        showProvenance.toggle()
                    } label: {
                        Label("Thông tin & nguồn lưu", systemImage: "info.circle")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Tùy chọn media")
            }
        }
        .sheet(isPresented: $moving) {
            TargetResourcePickerSheet(title: "Chuyển media", targets: store.shelves().filter { $0.id != row.id }) { target in
                moving = false
                change(.move([item.id], target))
            }
        }
        .confirmationDialog("Xóa vĩnh viễn media này? Giữ URL, ghi chú và thẻ.", isPresented: $deleting, titleVisibility: .visible) {
            Button("Xóa media", role: .destructive) { change(.remove([item.id])) }
        }
        .fullScreenCover(isPresented: $showEditor) {
            editor.interactiveDismissDisabled()
        }
        .fullScreenCover(isPresented: Binding(get: { showFullscreen && !showEditor }, set: { showFullscreen = $0 })) { fullscreen }
        .fullScreenCover(isPresented: $showFullImage) {
            if let photo {
                ZoomPhoto(image: photo)
            }
        }
        .task {
            guard lease == nil, file == nil else { return }
            let url: URL
            do { url = try PreviewFiles.destination(item) }
            catch { self.error = VaultError.storage.message; return }
            do {
                if let duration = item.duration {
                    let timing = Diagnostics.shared.begin()
                    defer { Diagnostics.shared.end(.mediaPreview, timing) }
                    let storage = try store.previewStorage(item)
                    let asset = try await Task.detached {
                        do { try storage.previewLink(item, at: url) }
                        catch VaultError.missing {
                            // An unavailable hard-link operation can look like
                            // ENOENT on a provider. Fall back to a verified copy.
                            let output = try DataBackup.exclusiveFile(url)
                            defer { try? output.close() }
                            try storage.copyMedia(item, to: output)
                        }
                        try VaultEngine.requireMovieHeader(url)
                        return VaultEngine.localAsset(url)
                    }.value
                    guard try await asset.load(.isPlayable),
                          abs(try await asset.load(.duration).seconds - duration) < 0.12 else { throw VaultError.damaged }
                    try Task.checkCancellation()
                    lease = url
                    let avPlayer = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                    player = avPlayer
                    ranges = [ClipInterval(start: 0, end: duration)]
                } else {
                    try await store.localCopy(item, to: url)
                    try Task.checkCancellation()
                    guard let image = UIImage(contentsOfFile: url.path) else { throw VaultError.damaged }
                    photo = image
                    file = url
                }
            } catch {
                try? FileManager.default.removeItem(at: url)
                self.error = "Không thể đọc hoặc xác minh tệp. Kiểm tra dung lượng và bản sao lưu."
            }
        }
        .onDisappear {
            guard !showEditor && !showFullscreen && !showFullImage else { return }
            seamTask?.cancel()
            seamTask = nil
            player?.pause()
            player = nil
            if let file { try? FileManager.default.removeItem(at: file) }
            file = nil
            preparing = false
            if let lease { try? FileManager.default.removeItem(at: lease) }
            lease = nil
        }
        .task(id: preparing) {
            guard preparing else { return }
            defer { preparing = false }
            // Sharing always gets an independent, verified export.
            let export = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(item.format.rawValue)
            do {
                try await store.localCopy(item, to: export)
                try Task.checkCancellation()
                file = export
            } catch {
                try? FileManager.default.removeItem(at: export)
                if !Task.isCancelled { self.error = "Không thể xác minh bản xuất. Kiểm tra tệp và dung lượng." }
            }
        }
        .onChange(of: jobs.revision) { _ in
            if !store.containsMedia(item) { showEditor = false; dismiss() }
        }
    }

    private func change(_ action: BrowserStore.ShelfAction) {
        store.changeShelf(row, action) { response in
            switch response {
            case .success: jobs.revision += 1; dismiss()
            case .failure(let issue): error = issue.message
            }
        }
    }

    private func inlinePlayer(_ player: AVPlayer) -> some View {
        FullScreenVideoSheet(player: player)
            .background(Color.black)
            .overlay(alignment: .topLeading) {
                Button { showFullscreen = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").padding(12)
                }.foregroundStyle(.white).background(.black.opacity(0.55), in: Circle())
                .accessibilityLabel("Toàn màn hình")
            }
    }

    @ViewBuilder private var fullscreen: some View {
        if let player {
            FullScreenVideoSheet(player: player).ignoresSafeArea()
                .overlay(alignment: .topTrailing) {
                    Button("Đóng") { showFullscreen = false }.buttonStyle(.borderedProminent).padding()
                }
        }
    }

    @ViewBuilder private var editor: some View {
        if let player, let duration = item.duration {
            VStack {
                HStack {
                    Button("Đóng") { showEditor = false }
                    Spacer()
                    Button("Đặt lại") {
                        ranges = [ClipInterval(start: 0, end: duration)]
                        remove = false; split = false; high = false; compress = false; keep = false
                        seekExact(0)
                    }
                }
                inlinePlayer(player).frame(height: 175)
                ScrollView {
                    VaultTimelineEditor(duration: duration, sourceBytes: item.bytes, player: player,
                        ranges: $ranges, remove: $remove, split: $split, high: $high,
                        compress: $compress, keep: $keep, running: jobs.running,
                        onPreviewRange: previewRange, onPreviewSeam: previewSeam,
                        onSeekLive: seekLive, onSeekExact: seekExact, onCommit: save)
                    VaultJobStatus(store: store)
                }
            }
            .padding(.horizontal)
            .fullScreenCover(isPresented: $showFullscreen) { fullscreen }
        }
    }

    @ViewBuilder
    private var mediaStage: some View {
        if let player, let duration = item.duration {
            VStack(alignment: .leading, spacing: 6) {
                inlinePlayer(player)
                    .frame(height: 240)
                    .padding(.horizontal)

                HStack(spacing: 8) {
                    Text(VaultFormat.clock(duration))
                    Text("·")
                    Text(sizeText)
                    if duration > 0 {
                        Text("·")
                        if let status = item.compression { Text(status.label) }
                        Text(String(format: "%.2f MB/phút", Double(item.bytes) * 60 / duration / 1e6))
                    }
                    Spacer()
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal)
            }
        } else if let photo {
            Image(uiImage: photo)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)
                .onTapGesture { showFullImage = true }
        } else if error.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                Text("Đang xác minh tệp…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 220)
        }
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            if player != nil {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { showEditor.toggle() }
                } label: {
                    Label("Cắt", systemImage: "scissors")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .tint(showEditor ? .orange : .accentColor)
            } else if photo != nil {
                Button {
                    showFullImage = true
                } label: {
                    Label("Toàn màn hình", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
            }

            if let file {
                ShareLink(item: file) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, height: 40)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Chia sẻ tệp")
            } else if lease != nil {
                prepareExport
            }
        }
    }

    private var prepareExport: some View {
        Button { preparing = true } label: {
            Label(preparing ? "Đang xác minh…" : "Chuẩn bị xuất", systemImage: "square.and.arrow.up")
        }.disabled(preparing)
    }

    private var provenanceCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup("Thông tin & nguồn lưu", isExpanded: $showProvenance) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Ngày lưu")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(item.created, style: .date)
                    }
                    .font(.caption)

                    HStack {
                        Text("Dung lượng")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "%.2f → %.2f MB", Double(item.originalBytes) / 1e6, Double(item.bytes) / 1e6))
                            .monospacedDigit()
                    }
                    .font(.caption)

                    if item.parent == nil, item.compression != nil, item.originalBytes > 0 {
                        Text(String(format: "Tiết kiệm %.1f%%", Double(item.originalBytes - item.bytes) * 100 / Double(item.originalBytes)))
                            .font(.caption)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Trang nguồn lúc lưu")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(verbatim: item.source.rawValue)
                            .font(.caption2)
                            .textSelection(.enabled)
                    }

                    if let locator = item.locator {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Liên kết media gốc")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(verbatim: locator.rawValue)
                                .font(.caption2)
                                .textSelection(.enabled)
                        }
                    }

                    if let openSource {
                        Button {
                            openSource(item.source)
                        } label: {
                            Label("Về trang nguồn", systemImage: "safari")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .padding(.top, 4)
                    }
                }
                .padding(.top, 8)
            }
            .font(.subheadline.weight(.semibold))
            .padding(12)
            .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func seekLive(_ seconds: Double) {
        seamTask?.cancel()
        player?.pause()
        isPlaying = false
        player?.currentItem?.forwardPlaybackEndTime = .invalid
        let tol = CMTime(seconds: 0.15, preferredTimescale: 600)
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol)
    }

    private func seekExact(_ seconds: Double) {
        seamTask?.cancel()
        player?.pause()
        isPlaying = false
        player?.currentItem?.forwardPlaybackEndTime = .invalid
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func previewRange(_ start: Double, _ end: Double) {
        playPreview([(start, end)])
    }

    private func previewSeam(_ first: ClipInterval, _ second: ClipInterval) {
        playPreview([(max(first.start, first.end - 3), first.end),
                     (second.start, min(second.end, second.start + 3))])
    }

    private func playPreview(_ parts: [(Double, Double)]) {
        seamTask?.cancel()
        guard let player, let item = player.currentItem else { return }
        player.pause()
        isPlaying = false
        seamTask = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    player.pause()
                    item.forwardPlaybackEndTime = .invalid
                    isPlaying = false
                }
            }
            for (start, end) in parts {
                guard !Task.isCancelled, player.currentItem === item else { return }
                item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 60000)
                let ready = await player.seek(to: CMTime(seconds: start, preferredTimescale: 60000),
                                              toleranceBefore: .zero, toleranceAfter: .zero)
                guard ready, !Task.isCancelled, player.currentItem === item else { return }
                player.play()
                isPlaying = true
                // A stalled decoder must not advance to the next cut by wall time.
                while player.currentTime().seconds < end - 0.025 {
                    guard !Task.isCancelled, player.currentItem === item,
                          item.status != .failed, player.timeControlStatus != .paused else { return }
                    do { try await Task.sleep(nanoseconds: 25_000_000) } catch { return }
                }
                player.pause()
            }
        }
    }

    private func save() {
        seamTask?.cancel()
        player?.pause()
        isPlaying = false
        jobs.start(.edit(item, ranges, remove: remove, split: split, high: high, compress: compress, keep: keep),
                   row: row, store: store)
    }
}

private struct FullScreenVideoSheet: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.speeds = [0.5, 1, 1.25, 1.5, 2].map { AVPlaybackSpeed(rate: Float($0), localizedName: "\($0)×") }
        controller.allowsPictureInPicturePlayback = false
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
    }
}
