import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct VaultCapture: Codable, Equatable, Identifiable {
    let id: UUID
    let source: ExactResourceURL
    let created: Date
    let preset: Int
    let validFrames: Int
    let width: Int
    let height: Int
    let bytes: Int
    let checksum: Data

    var locator: ExactResourceURL? = nil

    static let maxBytes = 1_500_000

    var isValid: Bool { hasValidSource && hasValidFields }

    var hasValidSource: Bool {
        Self.validSource(source) && (locator.map(Self.validSource) ?? true)
    }

    static func validSource(_ source: ExactResourceURL) -> Bool {
        source.rawValue.utf8.count <= 8192 &&
            URL(string: source.rawValue).map {
                ["http", "https"].contains($0.scheme?.lowercased() ?? "") && $0.host?.isEmpty == false
            } == true
    }

    var hasValidFields: Bool {
        [12, 16].contains(preset) && (1...max(1, preset)).contains(validFrames) &&
            (1...4096).contains(width) && (1...4096).contains(height) && width * height <= 3_500_000 &&
            (4...Self.maxBytes).contains(bytes) && checksum.count == 32 && created.timeIntervalSinceReferenceDate.isFinite
    }

    func matches(_ jpeg: Data) -> Bool {
        jpeg.count == bytes && jpeg.starts(with: [0xff, 0xd8]) &&
            jpeg.suffix(2).elementsEqual([0xff, 0xd9]) && Data(SHA256.hash(data: jpeg)) == checksum
    }
}

struct VaultAsset: Codable, Equatable, Identifiable {
    let resourceID: ResourceID
    let capture: VaultCapture
    var id: UUID { capture.id }
}

enum VaultError: Error, Equatable {
    case unavailable, busy, invalid, unsupported, missing, damaged, storage, catalog, stale

    var message: String {
        switch self {
        case .busy: return "Kho đang xử lý một thao tác khác. Hãy thử lại."
        case .invalid, .stale: return "Kết quả này không còn đủ điều kiện lưu."
        case .missing: return "Thiếu tệp media trong Kho."
        case .damaged: return "Tệp media hoặc giao dịch trong Kho bị hỏng."
        case .unsupported: return "Phiên bản MiniCC này không hỗ trợ định dạng tệp Kho."
        case .storage: return "Không thể đọc hoặc ghi tệp Kho. Kiểm tra dung lượng rồi thử lại."
        case .catalog: return "Chưa xác nhận được thay đổi trong danh mục. Hãy thử lại."
        case .unavailable: return "Kho hiện không thể ghi. Hãy kiểm tra trạng thái dữ liệu MiniCC."
        }
    }
}

/// The container masks compressed JPEG bytes for casual privacy. It is not encryption.
enum VaultContainer {
    private static let magic: [UInt8] = [0x4d, 0x43, 0x56]
    private static let version: UInt8 = 2
    private static let mask: UInt8 = 0xa7
    static let maxHeader = 65_536
    static let digestSize = 32
    static let maxSize = 8 + maxHeader + VaultCapture.maxBytes + digestSize

    static func encode(_ capture: VaultCapture, jpeg: Data) throws -> Data {
        guard capture.isValid, capture.matches(jpeg) else { throw VaultError.invalid }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let metadata = try encoder.encode(capture)
        guard metadata.count <= maxHeader else { throw VaultError.invalid }
        var size = UInt32(metadata.count).bigEndian
        var output = Data(capacity: 8 + metadata.count + jpeg.count + digestSize)
        output.append(contentsOf: magic)
        output.append(version)
        withUnsafeBytes(of: &size) { output.append(contentsOf: $0) }
        output.append(metadata)
        output.append(masked(jpeg))
        // An unkeyed integrity checksum covers the original serialized bytes.
        output.append(contentsOf: SHA256.hash(data: output))
        return output
    }

    static func decode(_ data: Data, id: UUID) throws -> (VaultCapture, Data) {
        guard (8...maxSize).contains(data.count), data.starts(with: magic) else { throw VaultError.damaged }
        guard data[3] == version else { throw VaultError.unsupported }
        guard data.count > 8 + digestSize else { throw VaultError.damaged }
        let end = data.count - digestSize
        guard data.suffix(digestSize).elementsEqual(SHA256.hash(data: data.prefix(end))) else {
            throw VaultError.damaged
        }
        let size = data[4..<8].reduce(0) { ($0 << 8) | Int($1) }
        guard (1...maxHeader).contains(size), 8 + size < end,
              let capture = try? JSONDecoder().decode(VaultCapture.self, from: data[8..<(8 + size)]),
              capture.id == id, capture.isValid, end - 8 - size == capture.bytes else { throw VaultError.damaged }
        let jpeg = masked(data[(8 + size)..<end])
        guard capture.matches(jpeg) else { throw VaultError.damaged }
        return (capture, jpeg)
    }

    private static func masked(_ bytes: Data) -> Data {
        var output = Data(count: bytes.count)
        output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) in
            bytes.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
                for index in source.indices { destination[index] = source[index] ^ mask }
            }
        }
        return output
    }
}

/// Content and intent share a staged file, so there is no valid save intent
/// without its bytes. The catalog is the sole authority for visible assets.
struct VaultStorage {
    enum Entry: String {
        case save, asset, delete, txn
    }

    static let directoryName = "MiniCC-Vault"
    private static let deleteVersion = Data([0x4d, 0x43, 0x44, 1])
    let documents: URL

    @discardableResult
    func stage(_ capture: VaultCapture, jpeg: Data) throws -> Data {
        try inRoot(create: true) { fd in
            let name = filename(capture.id, .save)
            let container = try VaultContainer.encode(capture, jpeg: jpeg)
            try putIfAbsent(container, name: name, in: fd)
            guard try read(name, limit: VaultContainer.maxSize, in: fd) == container else { throw VaultError.damaged }
            return Data(container.suffix(VaultContainer.digestSize))
        }
    }

    func publish(_ id: UUID, expectedDigest: Data? = nil, verify: (VaultCapture, Data) throws -> Void) throws -> VaultCapture {
        try inRoot { fd in
            let staged = filename(id, .save)
            let published = filename(id, .asset)
            let bytes = try read(staged, limit: VaultContainer.maxSize, in: fd)
            let (capture, jpeg) = try VaultContainer.decode(bytes, id: id)
            guard expectedDigest.map({ bytes.suffix(VaultContainer.digestSize).elementsEqual($0) }) ?? true else {
                throw VaultError.damaged
            }
            try verify(capture, jpeg)
            if linkat(fd, staged, fd, published, 0) != 0, errno != EEXIST { throw VaultError.storage }
            guard try read(published, limit: VaultContainer.maxSize, in: fd) == bytes else { throw VaultError.damaged }
            return capture
        }
    }

    func containerBytes(_ id: UUID) throws -> Data {
        try inRoot { fd in try read(filename(id, .asset), limit: VaultContainer.maxSize, in: fd) }
    }

    func image(_ asset: VaultAsset) throws -> Data {
        try inRoot { fd in
            let bytes = try read(filename(asset.id, .asset), limit: VaultContainer.maxSize, in: fd)
            let (capture, jpeg) = try VaultContainer.decode(bytes, id: asset.id)
            guard capture == asset.capture else { throw VaultError.damaged }
            return jpeg
        }
    }

    func stageDelete(_ id: UUID) throws {
        try inRoot { fd in
            // Keep a pending save recoverable if its cleanup could not finish.
            guard try !exists(filename(id, .save), in: fd) else { throw VaultError.busy }
            try putIfAbsent(Self.deleteVersion, name: filename(id, .delete), in: fd)
            try verifyDelete(id, in: fd)
        }
    }

    func finishSave(_ id: UUID) throws {
        try inRoot { fd in try remove(filename(id, .save), in: fd) }
    }

    func finishDelete(_ id: UUID) throws {
        try inRoot { fd in
            try verifyDelete(id, in: fd)
            try remove(filename(id, .asset), in: fd)
            try remove(filename(id, .delete), in: fd)
        }
    }

    func verifyDelete(_ id: UUID) throws {
        try inRoot { fd in try verifyDelete(id, in: fd) }
    }

    private func verifyDelete(_ id: UUID, in fd: Int32) throws {
        let bytes = try read(filename(id, .delete), limit: 4, in: fd)
        guard bytes == Self.deleteVersion else { throw VaultError.unsupported }
    }

    /// Inspect only names on explicit recovery. Unknown files and unreferenced
    /// published containers stay in place for diagnosis.
    func inventory() throws -> [(UUID?, Entry?)] {
        do {
            return try inRoot { fd in
                let cursor = dup(fd)
                guard cursor >= 0 else { throw VaultError.storage }
                guard let directory = fdopendir(cursor) else {
                    close(cursor)
                    throw VaultError.storage
                }
                defer { closedir(directory) }
                var entries: [(UUID?, Entry?)] = []
                while true {
                    errno = 0
                    guard let entry = readdir(directory) else {
                        guard errno == 0 else { throw VaultError.storage }
                        return entries
                    }
                    let name = withUnsafeBytes(of: &entry.pointee.d_name) { bytes in
                        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
                    }
                    guard name != ".", name != ".." else { continue }
                    let parts = name.split(separator: ".")
                    if parts.count == 2, let id = UUID(uuidString: String(parts[0])),
                       let type = Entry(rawValue: String(parts[1])), name == filename(id, type) {
                        entries.append((id, type))
                    } else {
                        entries.append((nil, nil))
                    }
                }
            }
        } catch VaultError.missing {
            return []
        }
    }

    private func filename(_ id: UUID, _ entry: Entry) -> String {
        id.uuidString.lowercased() + "." + entry.rawValue
    }

    private func inRoot<T>(create: Bool = false, _ body: (Int32) throws -> T) throws -> T {
        let parent = open(documents.resolvingSymlinksInPath().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw VaultError.storage }
        defer { close(parent) }
        if create, mkdirat(parent, Self.directoryName, 0o700) != 0, errno != EEXIST { throw VaultError.storage }
        let fd = openat(parent, Self.directoryName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw errno == ENOENT ? VaultError.missing : VaultError.storage }
        defer { close(fd) }
        return try body(fd)
    }

    private func exists(_ name: String, in fd: Int32) throws -> Bool {
        var info = stat()
        if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw VaultError.damaged }
            return true
        }
        guard errno == ENOENT else { throw VaultError.storage }
        return false
    }

    private func read(_ name: String, limit: Int, in fd: Int32) throws -> Data {
        let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else { throw errno == ENOENT ? VaultError.missing : VaultError.storage }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_size > 0, info.st_size <= limit else { throw VaultError.damaged }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count == info.st_size else { throw VaultError.damaged }
        return data
    }

    private func putIfAbsent(_ data: Data, name: String, in fd: Int32) throws {
        guard try !exists(name, in: fd) else { return }
        let temp = ".stage-" + UUID().uuidString
        let file = openat(fd, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw VaultError.storage }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        // Keep interrupted/unclassified staging files. A successful link is the
        // first recoverable intent. Never replace an existing intent.
        guard linkat(fd, temp, fd, name, 0) == 0 else { throw VaultError.storage }
        try remove(temp, in: fd)
    }

    private func remove(_ name: String, in fd: Int32) throws {
        guard try exists(name, in: fd) else { return }
        guard unlinkat(fd, name, 0) == 0 || errno == ENOENT else { throw VaultError.storage }
    }
}

struct VaultMedia: Codable, Identifiable, Equatable {
    enum Format: String, Codable { case jpg, png, heic, mp4, mov, m4v }
    let id: UUID
    var resourceID: ResourceID
    let source: ExactResourceURL
    let locator: ExactResourceURL?
    let created: Date
    let format: Format
    let bytes: Int
    let checksum: Data
    let duration: Double?
    let originalBytes: Int
    let parent: UUID?
    enum Compression: String, Codable {
        case requested, light, interrupted, hot, busy, failed, larger, compressed
        var label: String {
            switch self {
            case .requested: return "Giữ gốc theo lựa chọn"
            case .light: return "Bản tải đã nhẹ"
            case .interrupted: return "Giữ gốc sau gián đoạn"
            case .hot: return "Giữ gốc vì máy nóng"
            case .busy: return "Giữ gốc vì đang lấy khung hình"
            case .failed: return "Giữ gốc vì không nén được"
            case .larger: return "Giữ gốc vì bản nén không nhỏ hơn"
            case .compressed: return "Đã nén"
            }
        }
    }
    var compression: Compression? = nil
    var video: Bool { duration != nil }

    var valid: Bool {
        VaultCapture.validSource(source) && (locator.map(VaultCapture.validSource) ?? true) &&
        created.timeIntervalSinceReferenceDate.isFinite && bytes > 0 && bytes <= 32 * 1024 * 1024 * 1024 &&
        originalBytes > 0 && checksum.count == 32 && video == [.mov,.mp4,.m4v].contains(format) &&
        (duration.map { $0.isFinite && $0 > 0 } ?? true)
    }
}

enum VaultFile {
    case grid(VaultAsset), media(VaultMedia)
    var id: UUID {
        switch self { case .grid(let g): return g.id; case .media(let m): return m.id }
    }
    var bytes: Int {
        switch self { case .grid(let g): return g.capture.bytes; case .media(let m): return m.bytes }
    }
}

extension VaultStorage {
    // A second hard link is a reversible installation/removal intent. Only the
    // acknowledged catalog decides which link survives a process interruption.
    func install(_ media: VaultMedia, from url: URL, cancellation: DataOperationCancellation? = nil) throws {
        try inRoot(create: true) { fd in
            let txn = filename(media.id, .txn)
            guard media.valid, try !exists(filename(media.id, .asset), in: fd),
                  linkat(AT_FDCWD, url.path, fd, txn, 0) == 0 else { throw VaultError.storage }
            do {
                let staged = openat(fd, txn, O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                guard staged >= 0 else { throw VaultError.storage }
                defer { close(staged) }
                guard fsync(staged) == 0 else { throw VaultError.storage }
                try stream(media, name: txn, fd: fd, cancellation: cancellation)
                guard linkat(fd, txn, fd, filename(media.id, .asset), 0) == 0 else { throw VaultError.storage }
            } catch {
                try remove(txn, in: fd)
                throw error
            }
        }
    }

    func retire(_ id: UUID, allowMissing: Bool = false) throws {
        try inRoot(create: allowMissing) { fd in
            guard try !exists(filename(id, .txn), in: fd),
                  try !exists(filename(id, .save), in: fd), try !exists(filename(id, .delete), in: fd) else { throw VaultError.busy }
            if allowMissing, try !exists(filename(id, .asset), in: fd) { return }
            guard try exists(filename(id, .asset), in: fd),
                  linkat(fd, filename(id, .asset), fd, filename(id, .txn), 0) == 0 else { throw VaultError.storage }
        }
    }

    func settleLink(_ id: UUID, keep: Bool) throws {
        try inRoot { fd in
            let txn = filename(id, .txn), asset = filename(id, .asset)
            guard try exists(txn, in: fd) else { return }
            if try exists(asset, in: fd) {
                var a = stat(), b = stat()
                guard fstatat(fd, txn, &a, AT_SYMLINK_NOFOLLOW) == 0,
                      fstatat(fd, asset, &b, AT_SYMLINK_NOFOLLOW) == 0,
                      a.st_ino == b.st_ino, a.st_dev == b.st_dev else { throw VaultError.damaged }
                if !keep { try remove(asset, in: fd) }
            } else if keep { throw VaultError.missing }
            try remove(txn, in: fd)
        }
    }

    func copyMedia(_ media: VaultMedia, to output: FileHandle? = nil,
                   cancellation: DataOperationCancellation? = nil) throws {
        try inRoot { fd in
            try stream(media, name: filename(media.id, .asset), fd: fd, output: output, cancellation: cancellation)
        }
    }

    private func stream(_ media: VaultMedia, name: String, fd: Int32, output: FileHandle? = nil,
                        cancellation: DataOperationCancellation? = nil) throws {
        let raw = openat(fd, name, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard raw >= 0 else { throw errno == ENOENT ? VaultError.missing : VaultError.storage }
        let file = FileHandle(fileDescriptor: raw, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(raw, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_size == media.bytes else { throw VaultError.damaged }
        try Self.transfer(file, media, output, cancellation)
    }

    static func transfer(_ file: FileHandle, _ media: VaultMedia, _ output: FileHandle?,
                         _ cancellation: DataOperationCancellation?) throws {
        var hash = SHA256()
        var remaining = media.bytes
        while remaining > 0 {
            try cancellation?.check()
            try Task.checkCancellation()
            guard let data = try file.read(upToCount: min(remaining, 1024 * 1024)), !data.isEmpty else {
                throw VaultError.damaged
            }
            hash.update(data: data)
            try output?.write(contentsOf: data)
            remaining -= data.count
        }
        guard Data(hash.finalize()) == media.checksum else { throw VaultError.damaged }
    }
}

struct ClipInterval: Identifiable, Equatable {
    let id = UUID()
    var start: Double
    var end: Double

    static func timeline(_ ranges: [Self], duration: Double, removing: Bool) throws -> [Self] {
        var cursor = 0.0
        var kept = [Self]()
        for range in ranges.sorted(by: { $0.start < $1.start }) {
            guard range.start >= cursor, range.end > range.start, range.end <= duration else { throw VaultError.invalid }
            if removing {
                if cursor < range.start { kept.append(Self(start: cursor, end: range.start)) }
            } else { kept.append(range) }
            cursor = range.end
        }
        if removing && cursor < duration { kept.append(Self(start: cursor, end: duration)) }
        guard !kept.isEmpty else { throw VaultError.invalid }
        return kept
    }
}

extension VaultStorage {
    // Read-only preview link, never a path supplied by the catalog or a web page.
    func previewLink(_ media: VaultMedia, at target: URL) throws {
        try inRoot { fd in
            let name = filename(media.id, .asset)
            guard try exists(name, in: fd) else { throw VaultError.missing }
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_size == media.bytes else {
                throw VaultError.damaged
            }
            guard linkat(fd, name, AT_FDCWD, target.path, 0) == 0 else {
                throw VaultError.missing
            }
        }
    }
}

// Store only reversible edit decisions. Never persist permission to replace a source.
struct CutDraft: Codable, Equatable {
    struct Segment: Codable, Equatable {
        let start: Double
        let end: Double
    }
    let mediaID: UUID
    let checksum: Data
    let duration: Double
    let segments: [Segment]
    let removing: Bool
    let split: Bool

    init?(item: VaultMedia, ranges: [ClipInterval], removing: Bool, split: Bool) {
        guard let duration = item.duration, !ranges.isEmpty else { return nil }
        mediaID = item.id
        checksum = item.checksum
        self.duration = duration
        segments = ranges.map { Segment(start: $0.start, end: $0.end) }
        self.removing = removing
        self.split = split
        guard restore(for: item) != nil else { return nil }
    }

    func restore(for item: VaultMedia) -> [ClipInterval]? {
        guard item.id == mediaID, item.checksum == checksum, item.duration == duration,
              duration.isFinite, duration > 0, !segments.isEmpty else { return nil }
        let ranges = segments.map { ClipInterval(start: $0.start, end: $0.end) }
        // An unfinished remove operation may currently leave no output. Only validate
        // geometry here. The real timeline still has to validate the output on Save.
        guard (try? ClipInterval.timeline(ranges, duration: duration, removing: false)) != nil else { return nil }
        return ranges
    }
}

extension ClipInterval {
    static func seam(near selected: ClipInterval, kept: [ClipInterval], removing: Bool) -> (Self, Self)? {
        guard kept.count > 1 else { return nil }
        if !removing, let index = kept.firstIndex(where: { $0.id == selected.id }) {
            let left = min(index, kept.count - 2)
            return (kept[left], kept[left + 1])
        }
        // In remove mode the cut lies between the surviving clips.
        if let right = kept.firstIndex(where: { $0.start >= selected.end }), right > 0 {
            return (kept[right - 1], kept[right])
        }
        return nil
    }
}
