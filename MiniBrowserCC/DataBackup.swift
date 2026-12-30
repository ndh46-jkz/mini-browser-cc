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
    static let stateLimit = 64 * 1024 * 1024
    static let manifestLimit = 4 * 1024 * 1024
    private static let fileLimit = 20_001
    private static let totalLimit: UInt64 = 32 * 1024 * 1024 * 1024
    static let scope = "MiniCC browser snapshot and committed MCV assets"
    static let exclusions = [
        "Extension scripts, storage and grants", "WebKit website data",
        "Keychain, security-scoped bookmarks and diagnostics preferences",
        "Legacy Basecore, diagnostics, caches, transaction journals and older snapshots"
    ]

    struct Member: Codable, Equatable {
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
        let assets: [VaultFile]
    }

    struct Prepared {
        let id: UUID
        let root: URL
        let manifest: Manifest
        let catalog: Catalog
        let revision: UInt64
        let selection: DataGenerations.Selection
        let identity: DataGenerations.DirectoryIdentity
        let preimage: DataGenerations.Preimage

        var damagedPreimage: Bool { !preimage.browserVerified || !preimage.vaultVerified }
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

    static func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    static func boundedBytes(at url: URL, limit: Int) throws -> Data? {
        guard let before = try DataGenerations.FileStamp.read(url, kind: mode_t(S_IFREG)) else { return nil }
        let file = try regularFile(url)
        defer { try? file.close() }
        let length = try file.seekToEnd()
        guard length <= limit else { throw DataManagementError.invalid }
        try file.seek(toOffset: 0)
        let bytes = try read(file, Int(length))
        guard try DataGenerations.FileStamp.read(url, kind: mode_t(S_IFREG)) == before else {
            throw DataManagementError.invalid
        }
        return bytes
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

    static func enoughSpace(_ bytes: UInt64, at url: URL) throws {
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
            $0 + UInt64($1.bytes + VaultContainer.maxHeader + 40)
        }
        try enoughSpace(capacity, at: partial.deletingLastPathComponent())
        let file = try exclusiveFile(partial)
        defer { try? file.close() }
        try file.write(contentsOf: magic)
        try file.write(contentsOf: state)
        var inventory = [member(state)]
        for asset in catalog.assets.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            try cancellation.check()
            if case .media(let m) = asset {
                try source.copyMedia(m, to: file, cancellation: cancellation)
                inventory.append(Member(asset: m.id, bytes: m.bytes, sha256: m.checksum))
                continue
            }
            let data = try source.containerBytes(asset.id)
            try file.write(contentsOf: data)
            inventory.append(member(data, asset: asset.id))
        }
        let manifest = Manifest(version: 1, browserSchema: catalog.schema, mcvVersion: 2,
                                appVersion: version, appBuild: build, created: Date(), snapshotID: UUID(),
                                scope: catalog.schema == 6 ? "MiniCC browser and local media" : scope, exclusions: exclusions, inventory: inventory)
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

    static func validateInventory(_ manifest: Manifest) throws -> (Set<UUID>, UInt64) {
        guard manifest.version == 1, manifest.mcvVersion == 2,
              [1, 2, 3, 5, 6].contains(manifest.browserSchema) else { throw DataManagementError.unsupported }
        guard manifest.scope == (manifest.browserSchema == 6 ? "MiniCC browser and local media" : scope), manifest.exclusions == exclusions,
              (1...fileLimit).contains(manifest.inventory.count),
              manifest.inventory[0].asset == nil else { throw DataManagementError.invalid }
        var payloadBytes: UInt64 = 0
        var ids: Set<UUID> = []
        for (index, entry) in manifest.inventory.enumerated() {
            let limit = index == 0 ? stateLimit : (manifest.browserSchema == 6 ? Int(totalLimit) : VaultContainer.maxSize)
            guard (1...limit).contains(entry.bytes), entry.sha256.count == 32 else {
                throw DataManagementError.invalid
            }
            if index != 0 {
                guard let id = entry.asset, ids.insert(id).inserted else { throw DataManagementError.invalid }
            }
            payloadBytes += UInt64(entry.bytes)
            guard payloadBytes <= totalLimit else { throw DataManagementError.invalid }
        }
        return (ids, payloadBytes)
    }

    static func verifiedMember(_ bytes: Data?, _ member: Member) throws -> Data {
        guard let bytes, bytes.count == member.bytes, digest(bytes) == member.sha256 else {
            throw DataManagementError.invalid
        }
        return bytes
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
        let (ids, payloadBytes) = try validateInventory(manifest)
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
            if case .media(let media) = asset {
                guard media.bytes == entry.bytes, media.checksum == entry.sha256 else { throw DataManagementError.invalid }
                let destination = try vault.map { try exclusiveFile($0.appendingPathComponent(id.uuidString.lowercased() + ".asset")) }
                defer { try? destination?.close() }
                try VaultStorage.transfer(file, media, destination, cancellation)
                try destination?.synchronize()
                continue
            }
            guard case .grid(let asset) = asset, entry.bytes <= VaultContainer.maxSize else { throw DataManagementError.invalid }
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

/// A selected restore stays pending until its sealed contents pass validation
/// on the next launch. A live selector refers to a mutable dataset thereafter.
struct DataGenerations {
    let base: URL
    private var selector: URL { base.appendingPathComponent(".minicc-active-dataset") }
    var directory: URL { base.appendingPathComponent(".minicc-datasets", isDirectory: true) }
    static let receiptName = ".restore-receipt"
    static let sealName = ".restore-seal"

    struct Selection: Equatable {
        let id: UUID?
        let pendingDigest: Data?

        var bytes: Data {
            var bytes = Data(id?.uuidString.lowercased().utf8 ?? "".utf8)
            if let pendingDigest {
                bytes.append(0x0a)
                bytes.append(pendingDigest)
            }
            return bytes
        }
    }

    struct DirectoryIdentity: Equatable {
        let device: UInt64
        let inode: UInt64
    }

    struct FileStamp: Equatable {
        let identity: DirectoryIdentity
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanos: Int
        let changedSeconds: Int
        let changedNanos: Int

        static func read(_ url: URL, kind: mode_t) throws -> Self? {
            var info = stat()
            if lstat(url.path, &info) != 0 {
                if errno == ENOENT { return nil }
                throw DataManagementError.storage
            }
            guard info.st_mode & mode_t(S_IFMT) == kind else { throw DataManagementError.invalid }
            #if canImport(Darwin)
            let modified = info.st_mtimespec
            let changed = info.st_ctimespec
            #else
            let modified = info.st_mtim
            let changed = info.st_ctim
            #endif
            return Self(identity: DirectoryIdentity(device: UInt64(truncatingIfNeeded: info.st_dev),
                                                    inode: UInt64(truncatingIfNeeded: info.st_ino)),
                        size: Int64(info.st_size), modifiedSeconds: modified.tv_sec,
                        modifiedNanos: modified.tv_nsec, changedSeconds: changed.tv_sec, changedNanos: changed.tv_nsec)
        }
    }

    struct PathCheck {
        let url: URL
        let kind: mode_t
        let stamp: FileStamp?

        init(_ url: URL, directory: Bool = false) throws {
            self.url = url
            self.kind = directory ? mode_t(S_IFDIR) : mode_t(S_IFREG)
            self.stamp = try FileStamp.read(url, kind: kind)
        }

        func verify() throws {
            guard try FileStamp.read(url, kind: kind) == stamp else { throw DataManagementError.staleRestore }
        }
    }

    struct Preimage: Codable, Equatable {
        let browserSHA256: Data?
        let backupSHA256: Data?
        let historySHA256: Data?
        let assets: [DataBackup.Member]
        let browserVerified: Bool
        let vaultVerified: Bool
    }

    struct RestoreReceipt: Codable {
        let backupID: UUID
        let previousGeneration: UUID?
        let preimage: Preimage
    }

    private struct Seal: Codable {
        let generation: UUID
        let manifest: DataBackup.Manifest
        let receiptSHA256: Data
    }

    struct VerifiedStage {
        let state: Data
        let checks: [PathCheck]
        let assetChecks: [PathCheck]
    }

    func root(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
    }

    func root(for selection: Selection) -> URL { selection.id.map(root) ?? base }

    func selection() throws -> Selection {
        guard let bytes = try DataBackup.boundedBytes(at: selector, limit: 69) else {
            return Selection(id: nil, pendingDigest: nil)
        }
        guard bytes.count == 36 || (bytes.count == 69 && bytes[36] == 0x0a),
              let text = String(data: bytes.prefix(36), encoding: .utf8),
              let id = UUID(uuidString: text), text == id.uuidString.lowercased() else {
            throw DataManagementError.invalid
        }
        _ = try identity(of: id)
        let pending = bytes.count == 69 ? Data(bytes.suffix(32)) : nil
        if pending == nil {
            guard try FileStamp.read(root(id).appendingPathComponent(DataBackup.stateName), kind: mode_t(S_IFREG)) != nil else {
                throw DataManagementError.invalid
            }
        }
        return Selection(id: id, pendingDigest: pending)
    }

    func identity(of id: UUID) throws -> DirectoryIdentity {
        guard try FileStamp.read(directory, kind: mode_t(S_IFDIR)) != nil,
              let stamp = try FileStamp.read(root(id), kind: mode_t(S_IFDIR)) else {
            throw DataManagementError.invalid
        }
        return stamp.identity
    }

    func createStaging(_ id: UUID) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard try FileStamp.read(directory, kind: mode_t(S_IFDIR)) != nil else {
            throw DataManagementError.storage
        }
        let folder = root(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    func discard(_ staged: URL, id: UUID, identity: DirectoryIdentity) {
        // Remove only the directory this operation created.
        guard (try? self.identity(of: id)) == identity else { return }
        try? FileManager.default.removeItem(at: staged)
    }

    func writeSeal(id: UUID, manifest: DataBackup.Manifest, receipt: RestoreReceipt) throws -> Selection {
        let stage = root(id)
        let receiptBytes = try JSONEncoder().encode(receipt)
        let seal = Seal(generation: id, manifest: manifest, receiptSHA256: DataBackup.digest(receiptBytes))
        let sealBytes = try JSONEncoder().encode(seal)
        guard receiptBytes.count <= DataBackup.manifestLimit, sealBytes.count <= DataBackup.manifestLimit else {
            throw DataManagementError.invalid
        }
        try DataBackup.writeFile(receiptBytes, to: stage.appendingPathComponent(Self.receiptName))
        try DataBackup.writeFile(sealBytes, to: stage.appendingPathComponent(Self.sealName))
        return Selection(id: id, pendingDigest: DataBackup.digest(sealBytes))
    }

    func validateStage(_ selected: Selection, cancellation: DataOperationCancellation,
                       decode: (Data) throws -> DataBackup.Catalog) throws -> VerifiedStage {
        guard let id = selected.id, let digest = selected.pendingDigest else { throw DataManagementError.invalid }
        _ = try identity(of: id)
        let folder = root(id)
        let vault = folder.appendingPathComponent(VaultStorage.directoryName)
        let sealURL = folder.appendingPathComponent(Self.sealName)
        let receiptURL = folder.appendingPathComponent(Self.receiptName)
        let stateURL = folder.appendingPathComponent(DataBackup.stateName)
        let checks = try [PathCheck(directory, directory: true), PathCheck(folder, directory: true),
                          PathCheck(vault, directory: true), PathCheck(sealURL), PathCheck(receiptURL), PathCheck(stateURL)]
        try cancellation.check()
        guard let sealBytes = try DataBackup.boundedBytes(at: sealURL, limit: DataBackup.manifestLimit),
              DataBackup.digest(sealBytes) == digest,
              let receiptBytes = try DataBackup.boundedBytes(at: receiptURL, limit: DataBackup.manifestLimit) else {
            throw DataManagementError.invalid
        }
        let seal = try JSONDecoder().decode(Seal.self, from: sealBytes)
        guard seal.generation == id, DataBackup.digest(receiptBytes) == seal.receiptSHA256 else {
            throw DataManagementError.invalid
        }
        let receipt = try JSONDecoder().decode(RestoreReceipt.self, from: receiptBytes)
        guard receipt.backupID == seal.manifest.snapshotID, receipt.previousGeneration != id else {
            throw DataManagementError.invalid
        }
        let (ids, _) = try DataBackup.validateInventory(seal.manifest)
        var names = Set([Self.sealName, Self.receiptName, DataBackup.stateName])
        if !ids.isEmpty { names.insert(VaultStorage.directoryName) }
        guard try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)) == names else {
            throw DataManagementError.invalid
        }
        let state = try DataBackup.verifiedMember(DataBackup.boundedBytes(at: stateURL, limit: DataBackup.stateLimit),
                                                  seal.manifest.inventory[0])
        let catalog = try decode(state)
        guard catalog.schema == seal.manifest.browserSchema, Set(catalog.assets.map(\.id)) == ids else {
            throw DataManagementError.invalid
        }
        let storage = VaultStorage(documents: folder)
        let entries = try storage.inventory()
        guard entries.count == ids.count, entries.allSatisfy({ id, kind in kind == .asset && id.map(ids.contains) == true }) else {
            throw DataManagementError.invalid
        }
        let assets = Dictionary(uniqueKeysWithValues: catalog.assets.map { ($0.id, $0) })
        var assetChecks: [PathCheck] = []
        for member in seal.manifest.inventory.dropFirst() {
            try cancellation.check()
            guard let id = member.asset, let asset = assets[id] else { throw DataManagementError.invalid }
            let assetURL = vault.appendingPathComponent(id.uuidString.lowercased() + ".asset")
            let check = try PathCheck(assetURL)
            switch asset {
            case .media(let media):
                guard member.bytes == media.bytes, member.sha256 == media.checksum else { throw DataManagementError.invalid }
                try storage.copyMedia(media, cancellation: cancellation)
            case .grid(let grid):
                let bytes = try DataBackup.verifiedMember(storage.containerBytes(id), member)
                try DataBackup.verify(bytes, asset: grid)
            }
            assetChecks.append(check)
        }
        try checks.forEach { try $0.verify() }
        try cancellation.check()
        return VerifiedStage(state: state, checks: checks, assetChecks: assetChecks)
    }

    func switchSelection(to next: Selection, replacing expected: Selection, checks: [PathCheck],
                         cancellation: DataOperationCancellation? = nil,
                         afterSelectorStaged: (() -> Void)? = nil) throws {
        let temporary = base.appendingPathComponent(".switch-" + UUID().uuidString.lowercased())
        defer { try? FileManager.default.removeItem(at: temporary) }
        try DataBackup.writeFile(next.bytes, to: temporary)
        afterSelectorStaged?()
        // A constant-sized path/metadata check on main follows background hashing.
        // A second full verification precedes activation of a pending selection.
        guard try selection() == expected else { throw DataManagementError.staleRestore }
        try checks.forEach { try $0.verify() }
        guard try DataBackup.boundedBytes(at: temporary, limit: 69) == next.bytes else {
            throw DataManagementError.invalid
        }
        try cancellation?.check()
        guard rename(temporary.path, selector.path) == 0 else { throw DataManagementError.storage }
    }
}
