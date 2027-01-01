import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers

// A sheet and an in-flight job can hold the same temporary file. Only the last
// reference removes it. Neither the Photos provider nor Files URL is retained.
final class StagedAsset: Identifiable {
    let id = UUID()
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let index: Int
    let locator: ExactResourceURL?
    private(set) var bytes = 0
    private(set) var pixels: CGSize?
    private(set) var type: String?
    var video: Bool { pixels == nil }
    init(index: Int, locator: ExactResourceURL? = nil) { self.index = index; self.locator = locator }
    deinit { try? FileManager.default.removeItem(at: file) }

    func inspect(allowVideo: Bool) throws {
        bytes = try VaultEngine.size(file)
        if let src = CGImageSourceCreateWithURL(file as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int {
            _ = try AlbumCodec.decode(file, limit: 192)
            pixels = CGSize(width: width, height: height)
            type = CGImageSourceGetType(src) as String?
        } else if allowVideo { try VaultEngine.requireMovieHeader(file) }
        else { throw MediaIssue.image }
    }
}

enum IntakeSource {
    case photo(PhotosPickerItem), file(URL), paste(NSItemProvider)

    func stage(_ index: Int, allowVideo: Bool) async throws -> StagedAsset {
        let item = StagedAsset(index: index)
        switch self {
        case .photo(let photo):
            guard let copy = try await photo.loadTransferable(type: ImportedPhoto.self) else { throw MediaIssue.image }
            defer { try? FileManager.default.removeItem(at: copy.url) }
            try FileManager.default.moveItem(at: copy.url, to: item.file)
        case .file(let url): try FileIntake.copy(url, to: item.file)
        case .paste(let provider):
            guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else { throw MediaIssue.image }
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                provider.loadFileRepresentation(forTypeIdentifier: type) { source, _ in
                    do {
                        guard let source else { throw MediaIssue.image }
                        try FileManager.default.copyItem(at: source, to: item.file)
                        done.resume()
                    } catch { done.resume(throwing: error) }
                }
            }
        }
        try Task.checkCancellation()
        try item.inspect(allowVideo: allowVideo)
        return item
    }
}

@MainActor
final class IntakePreview: ObservableObject {
    @Published private(set) var items = [StagedAsset]()
    @Published private(set) var skipped = [Int]()
    @Published private(set) var message = ""
    @Published private(set) var checking = false
    @Published private(set) var videoURL: String?
    private var task: Task<Void, Never>?
    private var generation = UUID()

    deinit { task?.cancel() }
    func clear() {
        task?.cancel()
        generation = UUID()
        items = []
        skipped = []
        videoURL = nil
        message = ""
        checking = false
    }

    func prepare(_ sources: [IntakeSource], videos: Bool) {
        guard !sources.isEmpty else { return }
        clear()
        checking = true
        task = Task { [weak self, generation] in
            var batch = [StagedAsset](), failed = [Int]()
            for (offset, source) in sources.enumerated() {
                guard !Task.isCancelled else { return }
                do { batch.append(try await source.stage(offset + 1, allowVideo: videos)) }
                catch { failed.append(offset + 1) }
            }
            guard let self, generation == self.generation else { return }
            items = batch
            skipped = failed
            message = failed.isEmpty ? "" : "Không đọc được mục " + failed.map(String.init).joined(separator: ", ")
            checking = false
        }
    }

    func probe(_ raw: String, videos: Bool, access: MediaAccess) {
        clear()
        let link = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else { return }
        checking = true
        task = Task { [weak self, generation] in
            do {
                try await Task.sleep(nanoseconds: 350_000_000)
                let image = try await DirectDownload.preview(link, access: access)
                guard let self, generation == self.generation else { return }
                if let image { items = [image] }
                else if videos { videoURL = link }
                else { message = MediaIssue.image.rawValue }
                checking = false
            } catch {
                guard let self, generation == self.generation else { return }
                message = (error as? MediaIssue)?.rawValue ?? MediaIssue.network.rawValue
                checking = false
            }
        }
    }
}

struct IntakePanel: View {
    @ObservedObject var preview: IntakePreview
    let videos: Bool
    let save: ([StagedAsset], [Int], Bool, Bool) -> Void
    @AppStorage("media.image.keep") private var original = false
    @AppStorage("media.video.keep") private var keepMovie = false
    @State private var photos = [PhotosPickerItem]()
    @State private var files = false
    @State private var zoom: StagedAsset?

    var body: some View {
        Section {
            PhotosPicker("Photos", selection: $photos, matching: .images, preferredItemEncoding: .current)
                .onChange(of: photos) { items in
                    photos = []
                    preview.prepare(items.map(IntakeSource.photo), videos: false)
                }
            Button("Tệp") { files = true }
            ImportInbox { preview.prepare([.file($0)], videos: videos) }
            PasteButton(supportedContentTypes: [.image]) { providers in
                preview.prepare(providers.map(IntakeSource.paste), videos: false)
            }
            if preview.checking { ProgressView("Đang kiểm tra…") }
            if !preview.message.isEmpty { Text(preview.message).foregroundStyle(.orange) }
            if !preview.items.isEmpty { selection }
        }
        .sheet(isPresented: $files) {
            FileIntake(multiple: true) { urls in
                files = false
                preview.prepare(urls.map(IntakeSource.file), videos: videos)
            }
        }
        .fullScreenCover(item: $zoom) { item in ZoomFile(url: item.file) }
    }

    private var selection: some View {
        Group {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3)) {
                ForEach(preview.items) { item in
                    if let size = item.pixels {
                        Button { zoom = item } label: {
                            VStack {
                                AlbumImage(file: item.file, limit: 384).frame(height: 90)
                                Text("\(item.type ?? "") · \(Int(size.width))×\(Int(size.height))").font(.caption2)
                            }
                        }.buttonStyle(.borderless)
                    } else { Label("Video", systemImage: "film") }
                }
            }
            Text("\(preview.items.count) mục · \(preview.items.reduce(0) { $0 + $1.bytes }) B")
            if preview.items.contains(where: { !$0.video }) {
                Picker("Ảnh", selection: $original) {
                    Text("Tự nén").tag(false)
                    Text("Giữ gốc").tag(true)
                }.pickerStyle(.segmented)
            }
            if preview.items.contains(where: { $0.video }) {
                Picker("Video", selection: $keepMovie) {
                    Text("Tự nén").tag(false)
                    Text("Giữ gốc").tag(true)
                }.pickerStyle(.segmented)
            }
            Button("Lưu \(preview.items.count) mục") { save(preview.items, preview.skipped, original, keepMovie) }
            Button("Bỏ lựa chọn", role: .cancel) { preview.clear() }
        }
    }
}

struct ZoomFile: View {
    let url: URL
    @State private var image: UIImage?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Group {
            if let image { ZoomPhoto(image: image) }
            else { Button("Đóng") { dismiss() } }
        }.task(id: url) {
            let value = await Task.detached { UIImage(contentsOfFile: url.path) }.value
            if !Task.isCancelled { image = value }
        }
    }
}
