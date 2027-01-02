import Foundation

// No page, locator, browser object or shared vault inode in this catalog.
// Only catalog UUIDs are used for disk names, never folder names.
struct ImageLibrary: Codable {
    struct Folder: Codable, Identifiable, Equatable {
        let id: UUID
        var parent: UUID?
        var name: String
        var cover: UUID? = nil
    }
    struct Picture: Codable, Identifiable, Equatable {
        let id: UUID
        var parent: UUID?
        let bytes: Int
        // Old readers still open the inode named by id. logicalID survives replacement.
        var logicalID: UUID? = nil
        var compressed: Bool? = nil
        var originalBytes: Int? = nil
        var compressionReason: String? = nil
        var compressionCount: Int? = nil
        var mediaID: UUID { logicalID ?? id }
    }
    var folders = [Folder]()
    var pictures = [Picture]()
    // Confirmed retirements only. Never sweep a directory for unknown files.
    var retired: Set<UUID>? = nil
    enum Issue: Error { case invalid, missing }

    func validate() throws {
        let ids = folders.map(\.id) + pictures.map(\.id)
        guard Set(pictures.map(\.mediaID)).count == pictures.count, Set(ids).count == ids.count, Set(ids).isDisjoint(with: retired ?? []) else { throw Issue.invalid }
        let parents = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.parent) })
        for folder in folders {
            var seen = Set<UUID>()
            var id: UUID? = folder.id
            while let current = id {
                guard let parent = parents[current], seen.insert(current).inserted, seen.count <= 64 else { throw Issue.invalid }
                id = parent
            }
        }
        for picture in pictures {
            guard picture.bytes > 0, picture.parent.map({ parents.keys.contains($0) }) ?? true else { throw Issue.invalid }
        }
    }

    struct FolderSummary {
        var count = 0
        var bytes = 0
        var covers = [Picture]()
    }

    // Run once per catalog revision. Input is newest first. No disk reads.
    func contains(_ picture: Picture, in folder: UUID) -> Bool {
        let parents = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.parent) })
        return Self.contains(picture, in: folder, parents: parents)
    }

    private static func contains(_ picture: Picture, in folder: UUID, parents: [UUID: UUID?]) -> Bool {
        var cursor = picture.parent
        for _ in 0..<64 {
            guard let id = cursor else { break }
            if id == folder { return true }
            cursor = parents[id] ?? nil
        }
        return false
    }

    func summaries() -> [UUID: FolderSummary] {
        let parents = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.parent) })
        var result = [UUID: FolderSummary]()
        var picturesByID = [UUID: Picture]()
        for picture in pictures {
            picturesByID[picture.mediaID] = picture
            var parent = picture.parent
            while let id = parent {
                result[id, default: FolderSummary()].count += 1
                result[id, default: FolderSummary()].bytes += picture.bytes
                if (result[id]?.covers.count ?? 0) < 4 { result[id]?.covers.append(picture) }
                parent = parents[id] ?? nil
            }
        }
        for folder in folders {
            if let id = folder.cover, let cover = picturesByID[id], Self.contains(cover, in: folder.id, parents: parents) {
                result[folder.id]?.covers = [cover]
            }
        }
        return result
    }

    mutating func normalizeCovers() {
        let owners = Dictionary(uniqueKeysWithValues: pictures.map { ($0.mediaID, $0) })
        let parents = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.parent) })
        for i in folders.indices {
            guard let cover = folders[i].cover else { continue }
            let folder = folders[i].id
            if owners[cover].map({ Self.contains($0, in: folder, parents: parents) }) != true { folders[i].cover = nil }
        }
    }

    func query(parent: UUID?, recursive: Bool, uncompressed: Bool, sort: String, seed: UUID) -> [Picture] {
        let children = Dictionary(grouping: folders, by: \.parent)
        var scope: Set<UUID?> = [parent]
        var stack: [UUID?] = [parent]
        if recursive {
            while let next = stack.popLast() {
                for child in children[next] ?? [] where scope.insert(child.id).inserted { stack.append(child.id) }
            }
        }
        let items = pictures.filter { scope.contains($0.parent) && (!uncompressed || $0.compressed == false) }
        switch sort {
        case "Dung lượng": return items.sorted { $0.bytes > $1.bytes }
        case "Ngẫu nhiên": return items.sorted { sessionRank($0.mediaID, seed) < sessionRank($1.mediaID, seed) }
        default: return items
        }
    }

    mutating func removeFolder(_ folder: Folder, dissolve: Bool) throws {
        guard folders.contains(folder) else { throw Issue.missing }
        defer { normalizeCovers() }
        if dissolve {
            for i in pictures.indices where pictures[i].parent == folder.id { pictures[i].parent = folder.parent }
            for i in folders.indices where folders[i].parent == folder.id { folders[i].parent = folder.parent }
            folders.removeAll { $0.id == folder.id }
        } else {
            var subtree: Set<UUID> = [folder.id]
            var count = 0
            while count != subtree.count {
                count = subtree.count
                for child in folders where child.parent.map(subtree.contains) == true { subtree.insert(child.id) }
            }
            pictures.removeAll { $0.parent.map(subtree.contains) == true }
            folders.removeAll { subtree.contains($0.id) }
        }
    }

    static func load(_ directory: URL) throws -> ImageLibrary {
        let file = directory.appendingPathComponent("album.json")
        if !FileManager.default.fileExists(atPath: file.path) {
            guard try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty else { throw Issue.missing }
            return ImageLibrary()
        }
        let library = try JSONDecoder().decode(ImageLibrary.self, from: Data(contentsOf: file))
        try library.validate()
        return library
    }

    func save(_ directory: URL) throws {
        try validate()
        try JSONEncoder().encode(self).write(to: directory.appendingPathComponent("album.json"), options: .atomic)
    }
}

private func sessionRank(_ id: UUID, _ seed: UUID) -> Int {
    var h = Hasher()
    h.combine(seed)
    h.combine(id)
    return h.finalize()
}

#if canImport(UIKit)
import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers

enum AlbumCodec {
    static func decode(_ url: URL, limit: Int) throws -> CGImage {
        guard try VaultEngine.size(url) <= 100_000_000,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let type = CGImageSourceGetType(source) as String?, UTType(type)?.conforms(to: .image) == true,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 120_000_000 / h,
              let frame = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: limit
              ] as CFDictionary) else { throw MediaIssue.image }
        return frame
    }

    static func format(_ file: URL) -> VaultMedia.Format? {
        guard let input = CGImageSourceCreateWithURL(file as CFURL, nil),
              let type = CGImageSourceGetType(input) as String? else { return nil }
        return [UTType.jpeg.identifier: VaultMedia.Format.jpg, UTType.heic.identifier: .heic, UTType.png.identifier: .png][type]
    }

    static func write(_ file: URL, to dest: URL, original: Bool, vault: Bool) throws -> VaultMedia.Compression {
        _ = try decode(file, limit: 256)
        let size = try VaultEngine.size(file)
        let canKeep = !vault || format(file) != nil
        var reason: VaultMedia.Compression = .requested
        if !original {
            do {
                let data = try compress(file)
                if data.count < size || !canKeep {
                    try data.write(to: dest, options: .withoutOverwriting)
                    do {
                        _ = try decode(dest, limit: 1920)
                        return .compressed
                    } catch {
                        try FileManager.default.removeItem(at: dest)
                        throw error
                    }
                }
                reason = .larger
            } catch { reason = .failed }
        }
        guard canKeep else { throw original ? MediaIssue.imageOriginal : MediaIssue.image }
        try FileManager.default.copyItem(at: file, to: dest)
        return reason
    }

    static func compress(_ file: URL) throws -> Data {
        let frame = try decode(file, limit: 1920)
        let alpha = [.first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly].contains(frame.alphaInfo)
        func encode(_ type: UTType, _ quality: Double) throws -> Data {
            let bytes = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil) else { throw MediaIssue.image }
            CGImageDestinationAddImage(writer, frame, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(writer) else { throw MediaIssue.image }
            return bytes as Data
        }
        guard let input = CGImageSourceCreateWithURL(file as CFURL, nil),
              let source = CGImageSourceGetType(input) as String? else { throw MediaIssue.image }
        let size = try VaultEngine.size(file)
        // decode() already verified a single complete image. Keep a smaller
        // supported original, especially text screenshots and indexed PNGs.
        let supported = [UTType.png, .jpeg, .heic].contains { $0.identifier == source }
        func original() throws -> Data {
            let handle = try DataBackup.regularFile(file)
            defer { try? handle.close() }
            guard let data = try handle.read(upToCount: size + 1), data.count == size else { throw MediaIssue.image }
            return data
        }
        if alpha {
            let png = try encode(.png, 1)
            if supported && size <= png.count { return try original() }
            return png
        }
        let type: UTType = source == UTType.heic.identifier ? .heic : .jpeg
        guard var best = try? encode(type, 0.45) else {
            if supported { return try original() }
            throw MediaIssue.image
        }
        let target = best.count * 4 / 5
        for quality in [0.36, 0.30, 0.24] {
            if supported && size <= target { return try original() }
            guard let candidate = try? encode(type, quality) else { break }
            if candidate.count < best.count { best = candidate }
            if best.count <= target { break }
        }
        if supported && size <= best.count { return try original() }
        return best
    }
}

@MainActor
final class AlbumStore: ObservableObject {
    static let shared = AlbumStore()
    let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MiniCC-Pictures", isDirectory: true)
    @Published private(set) var library = ImageLibrary() {
        didSet { summary = library.summaries() }
    }
    private(set) var summary = [UUID: ImageLibrary.FolderSummary]()
    @Published var seed = UUID()
    @Published private(set) var processed = 0
    @Published private(set) var total = 0
    @Published var message = ""
    @Published private(set) var busy = false
    enum ItemResult { case compressed, original, failed }
    private(set) var results = [Int: ItemResult]()
    @Published private(set) var stopping = false
    func stopBatch() { if busy { stopping = true } }
    private var ready = false

    init() {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            library = try ImageLibrary.load(root)
            if !FileManager.default.fileExists(atPath: root.appendingPathComponent("album.json").path) {
                try library.save(root)
            }
            summary = library.summaries()
            ready = true
            finishRetirements()
        } catch { message = "Không đọc được danh sách ảnh. Đã khóa ghi để bảo toàn dữ liệu." }
    }

    func file(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString) }

    func change(_ mutation: (inout ImageLibrary) throws -> Void) {
        guard ready, !busy else { return }
        do {
            var next = library
            try mutation(&next)
            try commit(next)
        } catch { message = "Không cập nhật được thư viện. Hãy kiểm tra dung lượng." }
    }

    private func commit(_ next: ImageLibrary) throws {
        let removed = Set(library.pictures.map(\.id)).subtracting(next.pictures.map(\.id))
        var updated = next
        updated.normalizeCovers()
        updated.retired = (library.retired ?? []).union(removed)
        try updated.save(root)
        library = updated
        message = ""
        finishRetirements()
    }

    private func finishRetirements() {
        guard let pending = library.retired, !pending.isEmpty else { return }
        var remaining = pending
        for id in pending {
            do {
                if FileManager.default.fileExists(atPath: file(id).path) { try FileManager.default.removeItem(at: file(id)) }
                remaining.remove(id)
            } catch { message = "Chưa xóa được một số tệp trên đĩa. Sẽ thử lại khi mở thư viện." }
        }
        library.retired = remaining
        try? library.save(root)
    }

    func move(_ ids: Set<UUID>, to target: UUID?) {
        change { next in
            for i in next.pictures.indices where ids.contains(next.pictures[i].mediaID) {
                next.pictures[i].parent = target
            }
        }
    }

    func add(_ items: [StagedAsset], skipped: Int, to folder: UUID?, original: Bool) {
        process(items.map { ($0.file, nil) }, skipped: skipped, folder: folder, original: original, leases: items)
    }

    func compress(_ ids: Set<UUID>) {
        let selected = library.pictures.filter { ids.contains($0.mediaID) }
        process(selected.map { (file($0.id), $0) }, skipped: 0, folder: nil, original: false, leases: [])
    }

    private func process(_ items: [(URL, ImageLibrary.Picture?)], skipped: Int, folder: UUID?,
                         original: Bool, leases: [StagedAsset]) {
        guard ready, !busy, !items.isEmpty else { return }
        results.removeAll()
        stopping = false
        busy = true
        processed = 0
        total = items.count + skipped
        Task {
            defer { withExtendedLifetime(leases) {}; busy = false; stopping = false }
            var failed = skipped, kept = 0
            for (i, input) in items.enumerated() {
                if stopping { break }
                message = "Đang xử lý \(i + 1)/\(items.count)"
                let id = UUID(), dest = file(id)
                do {
                    let (reason, bytes, originalSize) = try await Task.detached(priority: .utility) {
                        let originalSize = try VaultEngine.size(input.0)
                        let reason = try AlbumCodec.write(input.0, to: dest, original: original, vault: false)
                        return (reason, try VaultEngine.size(dest), originalSize)
                    }.value
                    var next = library
                    if let prior = input.1 {
                        guard let index = next.pictures.firstIndex(of: prior) else { throw ImageLibrary.Issue.missing }
                        if reason != .compressed {
                            try FileManager.default.removeItem(at: dest)
                            results[i + 1] = reason == .failed ? .failed : .original
                            if reason == .failed { failed += 1 } else { kept += 1 }
                            processed = i + 1
                            continue
                        }
                        next.pictures[index] = .init(id: id, parent: prior.parent, bytes: bytes, logicalID: prior.mediaID, compressed: true,
                            originalBytes: prior.originalBytes ?? (prior.compressed == false ? prior.bytes : nil),
                            compressionReason: reason.rawValue, compressionCount: (prior.compressionCount ?? 0) + 1)
                    } else {
                        next.pictures.insert(.init(id: id, parent: folder, bytes: bytes, compressed: reason == .compressed,
                            originalBytes: originalSize, compressionReason: reason.rawValue,
                            compressionCount: reason == .compressed ? 1 : 0), at: 0)
                        if reason != .compressed && !original { kept += 1 }
                    }
                    try commit(next)
                    results[i + 1] = reason == .compressed ? .compressed : .original
                } catch {
                    results[i + 1] = .failed
                    try? FileManager.default.removeItem(at: dest)
                    failed += 1
                }
                processed = i + 1
            }
            let failures = results.compactMap { $0.value == .failed ? $0.key : nil }.sorted()
            let state = processed < items.count ? "Đã dừng" : "Hoàn tất"
            message = "\(state) \(processed + skipped - failed)/\(total) · Giữ gốc \(kept) · Lỗi \(failed)"
            if !failures.isEmpty { message += " · Ảnh " + failures.prefix(12).map { String($0) }.joined(separator: ", ") }
        }
    }
}

private actor AlbumThumbnails {
    static let shared = AlbumThumbnails()
    private let cache = NSCache<NSString, UIImage>()
    init() { cache.totalCostLimit = 16 * 1024 * 1024; cache.countLimit = 192 }
    func read(_ url: URL, limit: Int) throws -> UIImage {
        let key = (url.lastPathComponent + "-" + String(limit)) as NSString
        if let cached = cache.object(forKey: key) { return cached }
        try Task.checkCancellation()
        let frame = try AlbumCodec.decode(url, limit: limit)
        let value = UIImage(cgImage: frame)
        cache.setObject(value, forKey: key, cost: frame.bytesPerRow * frame.height)
        return value
    }
}

struct AlbumImage: View {
    let file: URL
    let limit: Int
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else { Image(systemName: "photo") }
        }.task(id: file) {
            image = nil
            let value = try? await AlbumThumbnails.shared.read(file, limit: limit)
            if !Task.isCancelled { image = value }
        }
    }
}
#endif
