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
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else { Image(systemName: item.video ? "film" : "photo") }
        }.frame(width: 64, height: 48)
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
    @State private var confirm = false

    var body: some View {
        List {
            if let player, let duration = item.duration {
                VideoPlayer(player: player).frame(height: 230)
                Text(String(format: "%.1f giây · %.2f MB/phút", duration, Double(item.bytes) * 60 / duration / 1e6))
                timeline(duration)
            } else if let photo {
                Image(uiImage: photo).resizable().scaledToFit()
            } else if error.isEmpty { ProgressView("Xác minh tệp…") }
            if !error.isEmpty { Text(error).foregroundColor(.red) }
            VaultJobStatus()
            Section("Nguồn lúc lưu") {
                Text(verbatim: item.source.rawValue).textSelection(.enabled)
                if let locator = item.locator { Text(verbatim: locator.rawValue).textSelection(.enabled) }
                Text(item.created, style: .date)
                Text(String(format: "%.2f → %.2f MB", Double(item.originalBytes) / 1e6, Double(item.bytes) / 1e6))
                if let file { ShareLink(item: file) { Label("Xuất tệp", systemImage: "square.and.arrow.up") } }
            }
        }
        .navigationTitle(item.video ? "Video" : "Ảnh")
        .task {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(item.format.rawValue)
            do {
                try await store.localCopy(item, to: url)
                try Task.checkCancellation()
                if let duration = item.duration {
                    let asset = try await Task.detached { try VaultEngine.video(url) }.value
                    try Task.checkCancellation()
                    player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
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
            player?.pause()
            player = nil
            if let file { try? FileManager.default.removeItem(at: file) }
            file = nil
        }
        .onChange(of: jobs.revision) { _ in
            if !store.shelves().contains(where: { $0.media.contains(item) }) { dismiss() }
        }
    }

    private func timeline(_ duration: Double) -> some View {
        Section("Cắt và ghép theo thời gian") {
            Toggle("Bỏ các khoảng đã chọn", isOn: $remove)
            ForEach($ranges) { $range in
                VStack {
                    Text(String(format: "%.2f – %.2f giây", range.start, range.end))
                    Slider(value: $range.start, in: 0...duration) { editing in
                        if !editing { seek(range.start) }
                    }
                    Slider(value: $range.end, in: 0...duration) { editing in
                        if !editing { seek(range.end) }
                    }
                    HStack {
                        Button("Xem đoạn") {
                            seek(range.start)
                            player?.currentItem?.forwardPlaybackEndTime = CMTime(seconds: range.end, preferredTimescale: 60000)
                            player?.play()
                        }
                        Spacer()
                        Button("Bỏ chọn") {
                            let id = range.id
                            ranges.removeAll { $0.id == id }
                        }
                    }.buttonStyle(.borderless)
                }
            }
            Button("Thêm khoảng") {
                let start = ranges.last?.end ?? 0
                ranges.append(ClipInterval(start: start, end: duration))
            }.disabled(ranges.last?.end == duration)
            if ranges.last?.end == duration { Text("Kéo điểm cuối sang trái để thêm khoảng tiếp theo.").font(.caption) }
            Toggle("Tách riêng từng đoạn giữ lại", isOn: $split)
            Toggle("Nén lại", isOn: $compress)
            Toggle("Ưu tiên chất lượng khi mã hóa", isOn: $high)
            Toggle("Giữ cả bản cũ", isOn: $keep)
            if let parts = try? ClipInterval.timeline(ranges, duration: duration, removing: remove) {
                Text(String(format: "Giữ %d đoạn · %.2f giây", parts.count, parts.reduce(0) { $0 + $1.end - $1.start }))
                Button(keep ? "Lưu bản mới" : "Thay video…") {
                    if keep { save() } else { confirm = true }
                }
            } else { Text("Các khoảng phải có độ dài dương, không chồng nhau và còn nội dung.") }
        }
        .disabled(jobs.running)
        .confirmationDialog("Thay video sau khi xác minh toàn bộ kết quả? Không thể hoàn tác.",
                            isPresented: $confirm, titleVisibility: .visible) {
            Button("Lưu và thay bản cũ", role: .destructive) { save() }
        }
    }

    private func seek(_ seconds: Double) {
        player?.currentItem?.forwardPlaybackEndTime = .invalid
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func save() {
        player?.pause()
        jobs.start(.edit(item, ranges, remove: remove, split: split, high: high, compress: compress, keep: keep),
                   row: row, store: store)
    }
}
