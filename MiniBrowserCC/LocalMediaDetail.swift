import SwiftUI
import AVKit
import AVFoundation
import ImageIO

private actor VaultThumbnails {
    static let shared = VaultThumbnails()
    private let cache = NSCache<NSUUID, UIImage>()

    func image(_ item: VaultMedia, storage: VaultStorage) throws -> UIImage {
        if let image = cache.object(forKey: item.id as NSUUID) { return image }
        try Task.checkCancellation()
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(item.format.rawValue)
        try storage.previewLink(item, at: path)
        defer { try? FileManager.default.removeItem(at: path) }
        let frame: CGImage
        if item.video {
            try VaultEngine.requireMovieHeader(path)
            let generator = AVAssetImageGenerator(asset: VaultEngine.localAsset(path))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 192, height: 192)
            frame = try generator.copyCGImage(at: .zero, actualTime: nil)
        } else {
            guard let source = CGImageSourceCreateWithURL(path as CFURL, nil),
                  let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 192
                  ] as CFDictionary) else { throw VaultError.damaged }
            frame = thumb
        }
        let result = UIImage(cgImage: frame)
        cache.countLimit = 80
        cache.setObject(result, forKey: item.id as NSUUID)
        return result
    }
}

struct MediaThumb: View {
    let store: BrowserStore
    let item: VaultMedia
    var size: CGSize = CGSize(width: 72, height: 54)
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(UIColor.tertiarySystemFill))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else {
                Image(systemName: item.video ? "film" : "photo")
                    .foregroundStyle(.secondary)
            }
            if item.video && image != nil {
                Image(systemName: "play.fill")
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(Color.black.opacity(0.65), in: Circle())
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: item.id) {
            image = nil
            guard let storage = try? store.previewStorage(item) else { return }
            let result = try? await VaultThumbnails.shared.image(item, storage: storage)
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
    @State private var error = ""
    @State private var ranges = [ClipInterval]()
    @State private var remove = false
    @State private var split = false
    @State private var high = false
    @State private var keep = false
    @State private var compress = false
    @State private var showEditor = false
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

                VaultJobStatus()
                    .padding(.horizontal)

                if player != nil || photo != nil {
                    actionBar
                        .padding(.horizontal)
                }

                if showEditor, let duration = item.duration, player != nil {
                    VaultTimelineEditor(
                        duration: duration,
                        player: player,
                        ranges: $ranges,
                        remove: $remove,
                        split: $split,
                        high: $high,
                        compress: $compress,
                        keep: $keep,
                        running: jobs.running,
                        onPreviewRange: previewRange,
                        onPreviewSeam: previewSeam,
                        onSeekLive: seekLive,
                        onSeekExact: seekExact,
                        onCommit: save
                    )
                    .padding(.horizontal)
                    .padding(.top, 4)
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
                    if item.video, player != nil {
                        Button {
                            showFullscreen = true
                        } label: {
                            Label("Xem toàn màn hình", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                        Button {
                            showEditor.toggle()
                        } label: {
                            Label(showEditor ? "Ẩn công cụ cắt/ghép" : "Mở cắt/ghép video", systemImage: "scissors")
                        }
                    } else if photo != nil {
                        Button {
                            showFullImage = true
                        } label: {
                            Label("Xem toàn màn hình", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                    }
                    if let file {
                        ShareLink(item: file) {
                            Label("Chia sẻ / Xuất tệp", systemImage: "square.and.arrow.up")
                        }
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
        .fullScreenCover(isPresented: $showFullscreen) {
            if let player {
                FullScreenVideoSheet(player: player)
                    .ignoresSafeArea()
            }
        }
        .fullScreenCover(isPresented: $showFullImage) {
            if let photo {
                FullScreenImageSheet(image: photo)
            }
        }
        .task {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(item.format.rawValue)
            do {
                try await store.localCopy(item, to: url)
                try Task.checkCancellation()
                if let duration = item.duration {
                    let asset = try await Task.detached { try VaultEngine.video(url) }.value
                    try Task.checkCancellation()
                    let avPlayer = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                    player = avPlayer
                    ranges = [ClipInterval(start: 0, end: duration)]
                } else {
                    guard let image = UIImage(contentsOfFile: url.path) else { throw VaultError.damaged }
                    photo = image
                }
                file = url
            } catch {
                try? FileManager.default.removeItem(at: url)
                self.error = "Không thể đọc hoặc xác minh tệp. Kiểm tra dung lượng và bản sao lưu."
            }
        }
        .onDisappear {
            seamTask?.cancel()
            seamTask = nil
            player?.pause()
            player = nil
            if let file { try? FileManager.default.removeItem(at: file) }
            file = nil
        }
        .onChange(of: jobs.revision) { _ in
            if !store.shelves().contains(where: { $0.media.contains(item) }) { dismiss() }
        }
    }

    @ViewBuilder
    private var mediaStage: some View {
        if let player, let duration = item.duration {
            VStack(alignment: .leading, spacing: 6) {
                VideoPlayer(player: player)
                    .frame(height: 240)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal)

                HStack(spacing: 8) {
                    Text(VaultFormat.clock(duration))
                    Text("·")
                    Text(sizeText)
                    if duration > 0 {
                        Text("·")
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
            if let player {
                Button {
                    seamTask?.cancel()
                    if isPlaying {
                        player.pause()
                        isPlaying = false
                    } else {
                        player.currentItem?.forwardPlaybackEndTime = .invalid
                        player.play()
                        isPlaying = true
                    }
                } label: {
                    Label(isPlaying ? "Dừng" : "Phát", systemImage: isPlaying ? "pause.fill" : "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    showFullscreen = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, height: 40)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Toàn màn hình")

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
            }
        }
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
        player?.currentItem?.forwardPlaybackEndTime = .invalid
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func previewRange(_ start: Double, _ end: Double) {
        seamTask?.cancel()
        guard let player else { return }
        player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 60000)
        player.seek(to: CMTime(seconds: start, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            Task { @MainActor in
                player.play()
                isPlaying = true
            }
        }
    }

    private func previewSeam(_ first: ClipInterval, _ second: ClipInterval) {
        seamTask?.cancel()
        guard let player else { return }
        let leadStart = max(first.start, first.end - 3.0)
        let tailEnd = min(second.end, second.start + 3.0)
        let firstWait = max(0.3, first.end - leadStart)
        let secondWait = max(0.3, tailEnd - second.start)

        seamTask = Task {
            await MainActor.run {
                player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: first.end, preferredTimescale: 60000)
                player.seek(to: CMTime(seconds: leadStart, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero)
                player.play()
                isPlaying = true
            }
            try? await Task.sleep(nanoseconds: UInt64(firstWait * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: tailEnd, preferredTimescale: 60000)
                player.seek(to: CMTime(seconds: second.start, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero)
                player.play()
                isPlaying = true
            }
            try? await Task.sleep(nanoseconds: UInt64(secondWait * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                player.pause()
                player.currentItem?.forwardPlaybackEndTime = .invalid
                isPlaying = false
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
        controller.allowsPictureInPicturePlayback = false
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
    }
}

private struct FullScreenImageSheet: View {
    @Environment(\.dismiss) private var dismiss
    let image: UIImage

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title)
                    .foregroundStyle(.white)
                    .padding(16)
            }
            .accessibilityLabel("Đóng")
        }
    }
}
