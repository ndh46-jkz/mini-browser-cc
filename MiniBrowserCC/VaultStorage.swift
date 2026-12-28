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

    static let maxBytes = 1_500_000

    var isValid: Bool { hasValidSource && hasValidFields }

    var hasValidSource: Bool {
        Self.validSource(source)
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
        case .missing: return "Thiếu tệp ảnh trong Kho."
        case .damaged: return "Tệp ảnh hoặc giao dịch trong Kho bị hỏng."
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
        case save, asset, delete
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
