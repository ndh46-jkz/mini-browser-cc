import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum DataManagementError: Error, LocalizedError, Equatable {
    case busy, pending, invalid, unsupported, space, storage, restart, staleRestore

    var errorDescription: String? {
        switch self {
        case .busy: return "Dữ liệu đang thay đổi. Hoàn tất tác vụ và Hoàn tác trước khi thử lại."
        case .pending: return "Kho còn giao dịch chưa giải quyết. Thử phục hồi Kho trước."
        case .invalid: return "Dữ liệu hoặc bản sao lưu bị hỏng, thiếu tệp hoặc có tham chiếu sai."
        case .unsupported: return "MiniCC không hỗ trợ phiên bản dữ liệu trong tệp này."
        case .space: return "Thiếu dung lượng cho thao tác dữ liệu."
        case .storage: return "Không thể đọc hoặc ghi dữ liệu. Kiểm tra tệp và dung lượng rồi thử lại."
        case .staleRestore: return "Dữ liệu đã thay đổi. Hãy chọn lại bản sao lưu để kiểm tra."
        case .restart: return "Đóng hẳn MiniCC rồi mở lại để sử dụng dữ liệu đã khôi phục."
        }
    }
}

final class DataOperationCancellation {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func check() throws {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { throw CancellationError() }
    }
}

/// A single regular file. Payloads are concatenated in manifest order. There
/// are no archive member paths, compression, or embedded JPEG files.
enum DataBackup {
    static let stateName = "minibrowser_state.json"
    private static let magic = Data("MINICCB1".utf8)
    private static let stateLimit = 64 * 1024 * 1024
    private static let manifestLimit = 4 * 1024 * 1024
    private static let fileLimit = 20_001
    private static let totalLimit: UInt64 = 32 * 1024 * 1024 * 1024
    static let scope = "MiniCC browser snapshot and committed MCV assets"
    static let exclusions = [
        "Extension scripts, storage and grants", "WebKit website data",
        "Keychain, security-scoped bookmarks and diagnostics preferences",
        "Legacy Basecore, diagnostics, caches, transaction journals and older snapshots"
    ]

    struct Member: Codable {
        let asset: UUID?
        let bytes: Int
        let sha256: Data
    }

    struct Manifest: Codable {
        let version: Int
        let browserSchema: Int
        let mcvVersion: Int
        let appVersion: String
        let appBuild: String
        let created: Date
        let snapshotID: UUID
        let scope: String
        let exclusions: [String]
        let inventory: [Member]
    }

    struct Catalog {
        let schema: Int
        let tabs: Int
        let bookmarks: Int
        let resources: Int
        let assets: [VaultAsset]
    }

    struct Prepared {
        let id: UUID
        let root: URL
        let manifest: Manifest
        let catalog: Catalog
        let revision: UInt64
    }

    private static func uint64(_ value: UInt64) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }

    private static func read(_ handle: FileHandle, _ count: Int) throws -> Data {
        var result = Data()
        while result.count < count {
            guard let bytes = try handle.read(upToCount: count - result.count), !bytes.isEmpty else {
                throw DataManagementError.invalid
            }
            result.append(bytes)
        }
        return result
    }

    static func coordinatedRead<T>(_ url: URL, body: @escaping (URL) throws -> T) throws -> T {
        #if os(iOS)
        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [],
                                                         error: &coordinationError) { coordinated in
            result = Result { try body(coordinated) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw DataManagementError.storage }
        return try result.get()
        #else
        return try body(url)
        #endif
    }

    static func regularFile(_ url: URL) throws -> FileHandle {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw DataManagementError.storage }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            close(fd)
            throw DataManagementError.invalid
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    static func exclusiveFile(_ url: URL) throws -> FileHandle {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw errno == ENOSPC ? DataManagementError.space : DataManagementError.storage }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    static func writeFile(_ bytes: Data, to url: URL) throws {
        let file = try exclusiveFile(url)
        defer { try? file.close() }
        try file.write(contentsOf: bytes)
        try file.synchronize()
        try file.close()
        let staged = try regularFile(url)
        defer { try? staged.close() }
        guard try staged.seekToEnd() == UInt64(bytes.count) else { throw DataManagementError.storage }
        try staged.seek(toOffset: 0)
        guard try read(staged, bytes.count) == bytes else { throw DataManagementError.storage }
    }

    private static func enoughSpace(_ bytes: UInt64, at url: URL) throws {
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: url.path)
        guard let free = attributes[.systemFreeSize] as? NSNumber, free.uint64Value >= bytes else {
            throw DataManagementError.space
        }
    }

    private static func member(_ data: Data, asset: UUID? = nil) -> Member {
        Member(asset: asset, bytes: data.count, sha256: Data(SHA256.hash(data: data)))
    }

    static func verify(_ data: Data, asset: VaultAsset) throws {
        let (capture, jpeg) = try VaultContainer.decode(data, id: asset.id)
        guard capture == asset.capture else { throw VaultError.damaged }
        #if canImport(ImageIO)
        guard CCCLBImage.validatedJPEG(jpeg, width: capture.width, height: capture.height) else {
            throw VaultError.damaged
        }
        #endif
    }

    static func create(at partial: URL, state: Data, catalog: Catalog, source: VaultStorage,
                       version: String, build: String, cancellation: DataOperationCancellation,
                       decode: (Data) throws -> Catalog) throws -> UInt64 {
        guard (1...stateLimit).contains(state.count), catalog.assets.count < fileLimit else {
            throw DataManagementError.invalid
        }
        let capacity = catalog.assets.reduce(UInt64(state.count + manifestLimit + 48)) {
            $0 + UInt64($1.capture.bytes + VaultContainer.maxHeader + 40)
        }
        try enoughSpace(capacity, at: partial.deletingLastPathComponent())
        let file = try exclusiveFile(partial)
        defer { try? file.close() }
        try file.write(contentsOf: magic)
        try file.write(contentsOf: state)
        var inventory = [member(state)]
        for asset in catalog.assets.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            try cancellation.check()
            let data = try source.containerBytes(asset.id)
            try file.write(contentsOf: data)
            inventory.append(member(data, asset: asset.id))
        }
        let manifest = Manifest(version: 1, browserSchema: catalog.schema, mcvVersion: 2,
                                appVersion: version, appBuild: build, created: Date(), snapshotID: UUID(),
                                scope: scope, exclusions: exclusions, inventory: inventory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let bytes = try encoder.encode(manifest)
        guard bytes.count <= manifestLimit else { throw DataManagementError.invalid }
        try file.write(contentsOf: bytes)
        try file.write(contentsOf: Data(SHA256.hash(data: bytes)))
        try file.write(contentsOf: uint64(UInt64(bytes.count)))
        try file.synchronize()
        let length = try file.offset()
        try file.close()
        _ = try inspect(partial, staging: nil, cancellation: cancellation, decode: decode)
        try cancellation.check()
        return length
    }

    static func inspect(_ url: URL, staging: URL?, cancellation: DataOperationCancellation,
                        decode: (Data) throws -> Catalog) throws -> (Manifest, Catalog) {
        let file = try regularFile(url)
        defer { try? file.close() }
        let length = try file.seekToEnd()
        guard length > 48, length <= totalLimit else { throw DataManagementError.invalid }
        try file.seek(toOffset: length - 8)
        let manifestBytes = try read(file, 8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard manifestBytes > 0, manifestBytes <= manifestLimit, manifestBytes <= length - 48 else {
            throw DataManagementError.invalid
        }
        let manifestOffset = length - 40 - manifestBytes
        try file.seek(toOffset: manifestOffset)
        let bytes = try read(file, Int(manifestBytes))
        let checksum = try read(file, 32)
        guard checksum.elementsEqual(SHA256.hash(data: bytes)) else { throw DataManagementError.invalid }
        let manifest = try JSONDecoder().decode(Manifest.self, from: bytes)
        guard manifest.version == 1, manifest.mcvVersion == 2,
              [1, 2, 3, 5].contains(manifest.browserSchema) else { throw DataManagementError.unsupported }
        guard manifest.scope == scope, manifest.exclusions == exclusions,
              (1...fileLimit).contains(manifest.inventory.count),
              manifest.inventory[0].asset == nil else { throw DataManagementError.invalid }
        var payloadBytes: UInt64 = 0
        var ids: Set<UUID> = []
        for (index, entry) in manifest.inventory.enumerated() {
            let limit = index == 0 ? stateLimit : VaultContainer.maxSize
            guard (1...limit).contains(entry.bytes), entry.sha256.count == 32 else {
                throw DataManagementError.invalid
            }
            if index != 0 {
                guard let id = entry.asset, ids.insert(id).inserted else { throw DataManagementError.invalid }
            }
            payloadBytes += UInt64(entry.bytes)
            guard payloadBytes <= totalLimit else { throw DataManagementError.invalid }
        }
        guard payloadBytes + 8 == manifestOffset else { throw DataManagementError.invalid }
        if let staging { try enoughSpace(payloadBytes, at: staging) }
        try file.seek(toOffset: 0)
        guard try read(file, 8) == magic else { throw DataManagementError.unsupported }

        func verifiedMember(_ entry: Member) throws -> Data {
            try cancellation.check()
            let data = try read(file, entry.bytes)
            guard entry.sha256.elementsEqual(SHA256.hash(data: data)) else { throw DataManagementError.invalid }
            return data
        }

        let state = try verifiedMember(manifest.inventory[0])
        let catalog = try decode(state)
        guard catalog.schema == manifest.browserSchema, ids == Set(catalog.assets.map(\.id)) else {
            throw DataManagementError.invalid
        }
        let vault = staging?.appendingPathComponent(VaultStorage.directoryName, isDirectory: true)
        if let staging {
            try writeFile(state, to: staging.appendingPathComponent(stateName))
            if let vault, !ids.isEmpty {
                try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: false)
            }
        }
        let assets = Dictionary(uniqueKeysWithValues: catalog.assets.map { ($0.id, $0) })
        for entry in manifest.inventory.dropFirst() {
            guard let id = entry.asset, let asset = assets[id] else { throw DataManagementError.invalid }
            let data = try verifiedMember(entry)
            try verify(data, asset: asset)
            if let vault {
                try writeFile(data, to: vault.appendingPathComponent(id.uuidString.lowercased() + ".asset"))
            }
        }
        guard try file.seekToEnd() == length else { throw DataManagementError.invalid }
        try cancellation.check()
        return (manifest, catalog)
    }
}

/// Only this small file selects a live generation. Incomplete staging and
/// previously live roots are never selected implicitly or reclaimed here.
struct DataGenerations {
    let base: URL
    private var selector: URL { base.appendingPathComponent(".minicc-active-dataset") }
    var directory: URL { base.appendingPathComponent(".minicc-datasets", isDirectory: true) }

    func root(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
    }

    func current() throws -> URL {
        var info = stat()
        if lstat(selector.path, &info) != 0 {
            guard errno == ENOENT else { throw DataManagementError.storage }
            return base
        }
        let file = try DataBackup.regularFile(selector)
        defer { try? file.close() }
        guard let bytes = try file.read(upToCount: 37), bytes.count == 36,
              let text = String(data: bytes, encoding: .utf8), let id = UUID(uuidString: text),
              text == id.uuidString.lowercased() else { throw DataManagementError.invalid }
        let selected = root(id)
        guard lstat(directory.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              lstat(selected.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              lstat(selected.appendingPathComponent(DataBackup.stateName).path, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw DataManagementError.invalid }
        return selected
    }

    struct RestoreReceipt: Codable {
        let backupID: UUID
        let previousGeneration: UUID?
        let previousBrowserSHA256: Data?
        let previousVaultVerified: Bool
    }

    func preparePreimage(selected: URL, expectedState: Data?, vaultVerified: Bool,
                         in staged: URL, backupID: UUID) throws {
        guard try current() == selected else { throw DataManagementError.storage }
        let state = selected.appendingPathComponent(DataBackup.stateName)
        var info = stat()
        let previousDigest: Data?
        if lstat(state.path, &info) == 0 {
            let file = try DataBackup.regularFile(state)
            defer { try? file.close() }
            let length = try file.seekToEnd()
            // A damaged browser-only root can be preserved as an opaque preimage.
            guard length <= 64 * 1024 * 1024 else { throw DataManagementError.invalid }
            try file.seek(toOffset: 0)
            let bytes = try file.read(upToCount: Int(length) + 1) ?? Data()
            guard bytes.count == length, expectedState.map({ $0 == bytes }) ?? true else {
                throw DataManagementError.storage
            }
            previousDigest = Data(SHA256.hash(data: bytes))
        } else {
            guard errno == ENOENT, expectedState == nil else { throw DataManagementError.storage }
            previousDigest = nil
        }
        let receipt = RestoreReceipt(backupID: backupID,
                                     previousGeneration: selected == base ? nil : UUID(uuidString: selected.lastPathComponent),
                                     previousBrowserSHA256: previousDigest,
                                     previousVaultVerified: vaultVerified)
        try DataBackup.writeFile(JSONEncoder().encode(receipt), to: staged.appendingPathComponent(".restore-receipt"))
    }

    func createStaging(_ id: UUID) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else {
            throw DataManagementError.storage
        }
        let folder = root(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    func commit(_ id: UUID, replacing expected: URL, afterSelectorStaged: (() -> Void)? = nil) throws {
        guard try current() == expected else { throw DataManagementError.storage }
        let next = root(id).appendingPathComponent(DataBackup.stateName)
        let file = try DataBackup.regularFile(next)
        try file.close()
        let stagedSelector = directory.appendingPathComponent(".switch-" + id.uuidString.lowercased())
        try DataBackup.writeFile(Data(id.uuidString.lowercased().utf8), to: stagedSelector)
        defer { try? FileManager.default.removeItem(at: stagedSelector) }
        afterSelectorStaged?()
        guard rename(stagedSelector.path, selector.path) == 0 else { throw DataManagementError.storage }
    }
}
