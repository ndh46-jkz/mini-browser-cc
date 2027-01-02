import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(ImageIO)
import ImageIO
#endif

@main
struct VaultRegression {
    private static let fm = FileManager.default
    private static let a = "https://vault.example/Page?v=1#A"
    private static let b = "https://vault.example/Page?v=1#B"

    // Deterministic 16×8 RGB tile encoded once for both native and Linux tests.
    private static let jpeg = Data(base64Encoded:
        "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAUDBAQEAwUEBAQFBQUGBwwIBwcHBw8LCwkMEQ8SEhEPERETFhwXExQaFRERGCEYGh0dHx8fExciJCIeJBweHx7/2wBDAQUFBQcGBw4ICA4eFBEUHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh7/wAARCAAIABADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwDzqiiiv0I+NP/Z")!

    static func capture(_ source: String = a, id: UUID = UUID(), width: Int = 16, height: Int = 8,
                        data: Data = jpeg) -> VaultCapture {
        VaultCapture(id: id, source: ExactResourceURL(source), created: Date(timeIntervalSince1970: 100),
                     preset: 12, validFrames: 8, width: width, height: height, bytes: data.count,
                     checksum: Data(SHA256.hash(data: data)))
    }

    private static func state(_ dir: URL) -> URL { dir.appendingPathComponent("minibrowser_state.json") }

    private static func file(_ dir: URL, _ id: UUID, _ suffix: String) -> URL {
        dir.appendingPathComponent(VaultStorage.directoryName).appendingPathComponent(id.uuidString.lowercased() + "." + suffix)
    }

    private static func fresh(_ parent: URL, _ name: String) throws -> URL {
        let dir = parent.appendingPathComponent(name)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func spin(until ready: () -> Bool) {
        let limit = Date().addingTimeInterval(10)
        while !ready() && Date() < limit {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.003))
        }
        precondition(ready(), "Vault operation timed out")
    }

    private static func wait<T>(_ start: (@escaping (Result<T, VaultError>) -> Void) -> Void) -> Result<T, VaultError> {
        var result: Result<T, VaultError>?
        start { value in precondition(result == nil); result = value }
        spin { result != nil }
        return result!
    }

    private static func failure<T>(_ expected: VaultError, _ work: () throws -> T) {
        do {
            _ = try work()
            preconditionFailure("Expected \(expected)")
        } catch {
            precondition(error as? VaultError == expected, "Expected \(expected), received \(error)")
        }
    }

    private static func check(_ condition: @autoclosure () throws -> Bool, line: UInt = #line) throws {
        if try !condition() { fatalError("Vault regression at line \(line)") }
    }

    static func main() throws {
        do {
            let a = ClipInterval(start: 2, end: 5)
            let b = ClipInterval(start: 7, end: 11)
            let c = ClipInterval(start: 14, end: 18)
            let original = [a, b, c]
            let right = a.moved(to: 20, duration: 24, among: original)
            precondition(right.id == a.id && right.end - right.start == 3 && right.start == 20)
            precondition(right.moved(to: 8, duration: 24, among: original) == right)
            precondition(right.moved(to: 2, duration: 24, among: original) == a)
            for removing in [false, true] {
                let kept = try ClipInterval.timeline([right, b, c], duration: 24, removing: removing)
                let pair = c.seam(in: kept, removing: removing)!
                if removing { precondition(pair.0.end == 14 && pair.1.start == 18) }
                else { precondition(pair.0.id == c.id && pair.1.id == right.id) }
            }
        }
        let args = CommandLine.arguments
        if args.count == 4, args[1] == "--txn-child" {
            try txnChild(URL(fileURLWithPath: args[2]), args[3])
            return
        }
        if args.count == 4, args[1] == "--kill-child" {
            try killChild(in: URL(fileURLWithPath: args[2]), boundary: args[3])
            return
        }
        if args.count == 5, args[1] == "--kill-restore" {
            try killRestoreChild(in: URL(fileURLWithPath: args[2]), backup: URL(fileURLWithPath: args[3]),
                                 boundary: args[4])
            return
        }
        if args.count == 3, args[1] == "--kill-migration" {
            _ = BrowserStore(documents: URL(fileURLWithPath: args[2]), beforeSnapshotEncoding: {
                try! Data([1]).write(to: URL(fileURLWithPath: args[2]).appendingPathComponent("encoding"))
                DispatchSemaphore(value: 0).wait()
            })
            return
        }
        if args.count == 3, args[1] == "--historical" {
            try historicalMigration(URL(fileURLWithPath: args[2]))
            return
        }
        if args.count == 3, args[1] == "--limited-backup" {
            let store = BrowserStore(documents: URL(fileURLWithPath: args[2]))
            do {
                _ = try backup(store)
                preconditionFailure("Expected backup write bound")
            } catch {
                precondition(store.localDataBackups().isEmpty)
            }
            return
        }
        if args.count == 3, args[1] == "--limited-stage" {
            let dir = URL(fileURLWithPath: args[2])
            let payload = jpeg.dropLast(2) + Data(repeating: 0x21, count: 20_000) + jpeg.suffix(2)
            do {
                try VaultStorage(documents: dir).stage(capture(data: payload), jpeg: payload)
                preconditionFailure("Expected file size limit")
            } catch {
                let entries = try VaultStorage(documents: dir).inventory()
                precondition(!entries.isEmpty && entries.allSatisfy { $0.1 == nil })
            }
            return
        }
        let root = try fresh(fm.temporaryDirectory, "minicc-vault-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let fixture = try behavior(in: fresh(root, "v3"), output: CommandLine.arguments.dropFirst().first)
        try cleanImport(root)
        try txnRecovery(root)
        try cacheRoundTrip(root)
        try mediaCatalog(in: root)
        try ge011(in: fresh(root, "ge011"))
        try interruptions(in: root)
        try verifyTransient(in: fresh(root, "transient"))
        try provenanceCorruption(in: root)
        try corruption(in: root)
        try processKill(in: root)
        try backupRestore(in: root)
        try scaling(in: root, fixture: fixture)
        print("Vault transaction, identity, migration, recovery, concealment and scaling passed")
    }

    private static func txnChild(_ dir: URL, _ boundary: String) throws {
        let entered = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
        var armed = false
        let store = BrowserStore(documents: dir, beforeVaultEncoding: {
            if armed { entered.signal(); resume.wait() }
        })
        let tab = store.openNewTab(urlString: a)
        store.flushSaveState()
        let draft = store.newShelf(for: tab.id, url: ExactResourceURL(a))!
        func make(_ parent: UUID?) throws -> (VaultMedia, URL) {
            let url = dir.appendingPathComponent(UUID().uuidString + ".jpg")
            try jpeg.write(to: url)
            return (VaultMedia(id: UUID(), resourceID: draft.id, source: draft.url, locator: nil,
                               created: Date(), format: .jpg, bytes: jpeg.count, checksum: Data(SHA256.hash(data: jpeg)),
                               duration: nil, originalBytes: jpeg.count, parent: parent), url)
        }
        let first = try make(nil)
        try wait { store.changeShelf(draft, .add([first], replacing: nil), completion: $0) }.get()
        let row = store.shelves()[0]
        let replacement = try make(first.0.id)
        let receipt = PendingMedia(row: row, outputs: [replacement], replacing: first.0.id, skipped: [2])
        try receipt.persist(in: dir)
        let storage = VaultStorage(documents: dir)
        switch boundary {
        case "ready": break
        case "install": try storage.install(replacement.0, from: replacement.1)
        case "cleanup":
            try wait { store.commitPending(receipt, folder: dir, cancellation: nil, completion: $0) }.get()
        default:
            armed = true
            store.commitPending(receipt, folder: dir, cancellation: nil) { _ in fatalError("unexpected ack") }
            var reached = false
            spin { reached = reached || entered.wait(timeout: .now()) == .success; return reached }
            if boundary == "durable" {
                resume.signal()
                while true {
                    let bytes = try Data(contentsOf: state(dir))
                    if String(decoding: bytes, as: UTF8.self).contains(replacement.0.id.uuidString) { break }
                    Thread.sleep(forTimeInterval: 0.002)
                }
            }
        }
        try Data([1]).write(to: dir.appendingPathComponent("halt"))
        DispatchSemaphore(value: 0).wait()
    }

    private static func txnRecovery(_ root: URL) throws {
        for boundary in ["ready", "install", "retired", "durable", "cleanup"] {
            let dir = try fresh(root, "txn-" + boundary)
            let child = try childProcess(["--txn-child", dir.path, boundary])
            defer { if child.isRunning { child.terminate() } }
            killAfter(dir.appendingPathComponent("halt"), child: child)
            let receipt = try PendingMedia.read(in: dir)
            let store = BrowserStore(documents: dir)
            try wait(store.recoverVault).get()
            try wait(store.recoverVault).get()
            let storage = VaultStorage(documents: dir)
            let committed = ["durable", "cleanup"].contains(boundary)
            let before = store.shelves()[0]
            precondition(before.media == (committed ? receipt.items : [receipt.parent!]))
            try storage.copyMedia(before.media[0])
            func retry() throws {
                try wait { store.commitPending(receipt, folder: dir, cancellation: nil, completion: $0) }.get()
            }
            if !committed {
                try wait { store.changeShelf(before, .annotate(ResourceMetadata(note: "Đường dẫn 🧪")), completion: $0) }.get()
                try wait { store.changeShelf(store.shelves()[0], .rename(ExactResourceURL(b)), completion: $0) }.get()
                try retry()
                precondition(store.shelves()[0].url == ExactResourceURL(b))
                precondition(store.shelves()[0].searchText(tags: [:]).contains("duong dan"))
            }
            mustFail { try retry() }
            var acknowledged: Bool?
            store.acknowledgeInstalled(receipt) { acknowledged = $0 }
            spin { acknowledged != nil }
            precondition(acknowledged == true)
            var wrongOwner = receipt.items[0]
            wrongOwner.resourceID = try JSONDecoder().decode(ResourceID.self, from: JSONEncoder().encode(["rawValue": UUID()]))
            let mismatch = PendingMedia(row: store.shelves()[0], outputs: [(wrongOwner, dir.appendingPathComponent(receipt.names[0]))],
                                        replacing: nil, skipped: [])
            var rejected: Bool?
            store.acknowledgeInstalled(mismatch) { rejected = !$0 }
            spin { rejected != nil }
            precondition(rejected == true)
            precondition(store.beginProduction(receipt.owner))
            mustFail { try wait { store.changeShelf(store.shelves()[0], .erase, completion: $0) }.get() }
            store.finishProduction(receipt.owner)
            precondition(store.shelves()[0].media == receipt.items && receipt.skipped == [2])
            try storage.copyMedia(receipt.items[0])
            mustFail { try storage.copyMedia(receipt.parent!) }
            try check(storage.inventory().count == 1)
            try wait { store.changeShelf(store.shelves()[0], .erase, completion: $0) }.get()
            mustFail { try retry() }
            precondition(store.shelves().isEmpty)
        }
        print("SIGKILL receipt, installed, retired, durable before ack and cleaned; explicit retry and stale ownership passed")
    }

    private static func cacheRoundTrip(_ root: URL) throws {
        let dir = try fresh(root, "cache")
        let store = BrowserStore(documents: dir)
        let tab = store.openNewTab(urlString: a)
        for i in 0..<530 {
            _ = store.openChildTab(urlString: "https://example.test/\(i)", from: tab, activate: false)
        }
        store.flushSaveState()
        var saved = false
        store.saveResource(store.resourceSaveIntent(for: tab.id)!) { saved = (try? $0.get()) != nil }
        spin { saved }
        let tricky = "Đe\u{301} 🧪 \"tabs\":[] \\ /\n\t"
        for note in [tricky, tricky.precomposedStringWithCanonicalMapping] {
            try wait { store.changeShelf(store.shelves()[0], .annotate(ResourceMetadata(note: note)), completion: $0) }.get()
            store.updateMetadata(tabID: tab.id, url: a, title: note)
            store.flushSaveState()
            let loaded = BrowserStore(documents: dir)
            precondition(loaded.tabs == store.tabs && loaded.shelves() == store.shelves())
            precondition(loaded.tab(withID: tab.id)!.title.utf8.elementsEqual(store.tab(withID: tab.id)!.title.utf8))
            precondition(loaded.shelves()[0].metadata.note!.utf8.elementsEqual(note.utf8))
            _ = store.openChildTab(urlString: "https://example.test/extra", from: tab, activate: false, bypassDedup: true)
        }
        try wait { store.changeShelf(store.shelves()[0], .erase, completion: $0) }.get()
        store.flushSaveState()
        let loaded = BrowserStore(documents: dir)
        precondition(!loaded.recoveryRequired && loaded.shelves().isEmpty && loaded.tabs == store.tabs)
        print("Large v6 cache cold/hot Unicode, escaping, prepend, empty catalog and reload passed")
    }

    private static func mediaCatalog(in root: URL) throws {
        let dir = try fresh(root, "media")
        var reject = false
        let store = BrowserStore(documents: dir, beforeVaultEncoding: { if reject { throw VaultError.storage } })
        let tab = store.openNewTab(urlString: a)
        store.flushSaveState()
        let grid = capture()
        let intent = store.vaultIntent(job: grid.id, tab: tab.id, source: grid.source)!
        try wait { store.saveVault(intent, capture: grid, jpeg: jpeg, completion: $0) }.get()
        let original = store.shelves()[0]
        func change(_ action: BrowserStore.ShelfAction) throws {
            let row = store.shelves().first { $0.id == original.id }!
            try wait { store.changeShelf(row, action, completion: $0) }.get()
            store.flushSaveState()
        }
        let draftTab = store.openNewTab(urlString: b, bypassDedup: true)
        let draftIntent = store.vaultIntent(job: UUID(), tab: draftTab.id, source: ExactResourceURL(b))!
        store.flushSaveState()
        reject = true
        mustFail { try change(.rename(ExactResourceURL(b))) }
        reject = false
        precondition(store.renewVaultIntent(draftIntent, job: UUID()) != nil)
        try change(.rename(ExactResourceURL(b)))
        precondition(store.renewVaultIntent(draftIntent, job: UUID()) == nil)
        let reload = BrowserStore(documents: dir)
        precondition(reload.shelves()[0].id == original.id && reload.shelves()[0].url == ExactResourceURL(b))
        precondition(reload.vaultRows()[0].asset.capture.source == grid.source)
        let payload = Data(repeating: 53, count: 5_000_001)
        let url = root.appendingPathComponent("sample")
        try payload.write(to: url)
        func output(_ source: String, parent: UUID? = nil) -> (VaultMedia, URL) {
            (VaultMedia(id: UUID(), resourceID: original.id, source: ExactResourceURL(source), locator: nil,
                        created: Date(), format: .mp4, bytes: payload.count, checksum: Data(SHA256.hash(data: payload)),
                        duration: 30, originalBytes: payload.count, parent: parent), url)
        }
        let first = output(b)
        mustFail { try change(.add([output(a)], replacing: nil)) }
        try change(.add([first], replacing: nil))
        try change(.rename(ExactResourceURL(a)))
        let second = output(b, parent: first.0.id)
        reject = true
        mustFail { try change(.add([second], replacing: first.0.id)) }
        reject = false
        precondition(store.shelves()[0].media == [first.0])
        let storage = VaultStorage(documents: dir)
        try storage.copyMedia(first.0)
        try storage.retire(first.0.id)
        try storage.install(second.0, from: url)
        try wait { store.recoverVault(completion: $0) }.get()
        try storage.copyMedia(first.0)
        mustFail { try storage.copyMedia(second.0) }
        try change(.add([second, output(b, parent: first.0.id)], replacing: first.0.id))
        mustFail { try storage.copyMedia(first.0) }
        let pack = try backup(store)
        if let path = ProcessInfo.processInfo.environment["MINICC_TEST_EXPORT"] {
            try fm.copyItem(at: pack, to: URL(fileURLWithPath: path))
        }
        let destination = try fresh(root, "restore-media")
        let target = BrowserStore(documents: destination)
        target.flushSaveState()
        let stage = try waitData { try target.prepareDataRestore(from: pack, completion: $0) }
        try confirmRestore(target, stage.id)
        let restored = openAfterActivation(destination)
        precondition(restored.shelves() == store.shelves())
        try check(Data(contentsOf: url) == payload)
        let corrupted = file(dir, second.0.id, "asset")
        try jpeg.write(to: corrupted, options: .atomic)
        mustFail { try backup(store) }
        mustFail { try storage.previewLink(second.0, at: dir.appendingPathComponent("truncated")) }
        try fm.removeItem(at: corrupted)
        mustFail { try backup(store) }
        failure(.missing) { try wait(store.recoverVault).get() }
        precondition(store.missingVaultFiles == [second.0.id])
        mustFail { try storage.retire(second.0.id) }
        try change(.remove([second.0.id]))
        precondition(store.shelves()[0].media.count == 1 && store.missingVaultFiles.isEmpty)
        let survivor = store.shelves()[0].media[0]
        let lease = dir.appendingPathComponent("lease.mp4")
        try storage.previewLink(survivor, at: lease)
        try change(.remove(Set(store.shelves()[0].media.map(\.id))))
        try check(Data(contentsOf: lease) == payload)
        try fm.removeItem(at: lease)
        precondition(store.shelves()[0].media.isEmpty && store.vaultRows().count == 1)
        try change(.erase)
        precondition(BrowserStore(documents: dir).shelves().isEmpty)
        try check(storage.inventory().isEmpty)
        let timeline = try ClipInterval.timeline([.init(start: 10, end: 15), .init(start: 1, end: 3)],
                                                 duration: 20, removing: true)
        precondition(timeline.map(\.start) == [0,3,15] && timeline.map(\.end) == [1,10,20])
        mustFail { try ClipInterval.timeline([.init(start: 1, end: 5), .init(start: 3, end: 6)], duration: 10, removing: false) }
        mustFail { try ClipInterval.timeline([.init(start: 0, end: 10)], duration: 10, removing: true) }

        let draft = store.newShelf(for: tab.id, url: ExactResourceURL(a))!
        let media = VaultMedia(id: UUID(), resourceID: draft.id, source: draft.url, locator: nil, created: Date(),
                               format: .jpg, bytes: jpeg.count, checksum: Data(SHA256.hash(data: jpeg)),
                               duration: nil, originalBytes: jpeg.count, parent: nil)
        let photo = root.appendingPathComponent("photo")
        try jpeg.write(to: photo)
        let add = BrowserStore.ShelfAction.add([(media, photo)], replacing: nil)
        let cancelled = DataOperationCancellation()
        cancelled.cancel()
        mustFail { try wait { store.changeShelf(draft, add, cancellation: cancelled, completion: $0) }.get() }
        precondition(store.shelves().isEmpty)
        try wait { store.changeShelf(draft, add, completion: $0) }.get()
        let saved = store.shelves()[0]
        precondition(draft.isDraft && !saved.isDraft)
        let other = store.openNewTab(urlString: b, bypassDedup: true)
        let captured = store.newShelf(for: other.id, url: ExactResourceURL(b))!
        let ready = dir.appendingPathComponent(UUID().uuidString + ".jpg")
        try jpeg.write(to: ready)
        let pendingItem = VaultMedia(id: UUID(), resourceID: captured.id, source: captured.url, locator: nil,
                                     created: Date(), format: .jpg, bytes: jpeg.count, checksum: Data(SHA256.hash(data: jpeg)),
                                     duration: nil, originalBytes: jpeg.count, parent: nil)
        let pending = PendingMedia(row: captured, outputs: [(pendingItem, ready)], replacing: nil, skipped: [])
        try pending.persist(in: dir)
        let descriptor = dir.appendingPathComponent("ready.json")
        var bad = try JSONSerialization.jsonObject(with: Data(contentsOf: descriptor)) as! [String: Any]
        bad["digest"] = Data(repeating: 0, count: 32).base64EncodedString()
        try JSONSerialization.data(withJSONObject: bad).write(to: descriptor, options: .atomic)
        failure(.damaged) { try PendingMedia.read(in: dir) }
        try pending.persist(in: dir)
        let invalid = PendingMedia(row: captured, outputs: [(pendingItem, dir.appendingPathComponent("bad.jpg"))],
                                   replacing: nil, skipped: [])
        mustFail { try invalid.persist(in: dir) }
        try check(PendingMedia.read(in: dir).items == pending.items)
        var promoted = false
        store.saveResource(store.resourceSaveIntent(for: other.id)!) { result in
            if case .success = result { promoted = true }
        }
        spin { promoted }
        func apply(_ row: BrowserStore.Shelf, _ action: BrowserStore.ShelfAction) throws {
            try wait { store.changeShelf(row, action, completion: $0) }.get()
        }
        mustFail { try apply(saved, .rename(ExactResourceURL(b))) }
        try apply(saved, .annotate(ResourceMetadata(note: "first")))
        func owner(_ raw: String) -> BrowserStore.Shelf { store.shelves().first { $0.url == ExactResourceURL(raw) }! }
        try apply(owner(b), .annotate(ResourceMetadata(note: "second")))
        func attach(_ id: ResourceID?) throws {
            try wait { store.commitPending(pending, folder: dir, confirmedDraftOwner: id, cancellation: nil, completion: $0) }.get()
        }
        mustFail { try attach(nil) }
        mustFail { try attach(saved.id) }
        let bound = try store.bindDraft(pending, to: owner(b).id, in: dir)
        try check(PendingMedia.read(in: dir).owner == owner(b).id)
        precondition(!bound.draft && bound.items.first?.resourceID == owner(b).id)
        try attach(owner(b).id)
        var boundAck: Bool?
        store.acknowledgeInstalled(bound) { boundAck = $0 }
        spin { boundAck != nil }
        precondition(boundAck == true)
        precondition(owner(b).media[0].resourceID == owner(b).id && owner(b).metadata.note == "second")
        try apply(owner(b), .remove([pendingItem.id]))
        mustFail { try apply(saved, .erase) }
        try apply(owner(a), .move([media.id], owner(b)))
        precondition(owner(b).media[0].source == ExactResourceURL(a) && owner(a).ids.isEmpty)
        let lateGrid = capture(a)
        precondition(store.acquireCCCLBDataLease())
        let lateIntent = store.vaultIntent(job: lateGrid.id, tab: tab.id, source: lateGrid.source)!
        precondition(store.beginVideoEncoding())
        precondition(!store.beginVideoEncoding())
        store.endVideoEncoding()
        mustFail { try apply(owner(a), .erase) }
        mustFail { try apply(owner(a), .merge(owner(b))) }
        store.releaseCCCLBDataLease()
        precondition(store.beginVideoEncoding())
        precondition(store.acquireCCCLBDataLease())
        store.releaseCCCLBDataLease()
        store.endVideoEncoding()
        var query = VaultQuery(order: .random)
        let all = query.evaluate(store.shelves(), names: [:])
        precondition(all.total.resources == 2 && all.total.photos == 1)
        query.kind = "URL"
        let onlyURL = query.evaluate(store.shelves(), names: [:])
        precondition(onlyURL.rows.map(\.id) == [owner(a).id] && onlyURL.filtered.bytes == 0)
        query.kind = "Ảnh"
        query.duration = 1...20
        precondition(query.evaluate(store.shelves(), names: [:]).rows.isEmpty)
        query.duration = nil
        query.kind = "Tất cả"
        precondition(query.evaluate(store.shelves(), names: [:]).rows.map(\.id) == all.rows.map(\.id))
        let plan = try store.mergePreview(owner(a), into: owner(b))
        precondition(plan.count == 1 && plan.bytes == media.bytes && plan.metadata.alternateNotes == ["first"])
        try apply(owner(a), .merge(owner(b)))
        precondition(store.renewVaultIntent(lateIntent, job: UUID()) == nil)
        failure(.stale) { try wait { store.saveVault(lateIntent, capture: lateGrid, jpeg: jpeg, completion: $0) }.get() }
        precondition(store.toggleChecked(tab.id, expected: ExactResourceURL(a), previous: nil))
        precondition(store.tab(withID: tab.id) != nil)
        precondition(!store.toggleChecked(tab.id, expected: ExactResourceURL(a), previous: nil))
        precondition(store.toggleChecked(tab.id, expected: ExactResourceURL(a), previous: store.checkedEntry(for: a)!.id))
        precondition(owner(b).metadata.note == "second" && owner(b).metadata.alternateNotes == ["first"])
        precondition(store.tab(withID: other.id)?.note == "second" && store.tab(withID: tab.id)?.note == nil)
        store.flushSaveState()
        precondition(BrowserStore(documents: dir).shelves() == store.shelves())
        _ = store.requestTabClose(other.id, checkedURL: b)
        store.finishTabClosesAndFlush()
        store.blockCheckedContent = true
        precondition(store.checkedEntry(for: b) != nil && store.openVaultSource(ExactResourceURL(b)))
        let opened = store.activeTab!.id
        precondition(store.consumeVaultOpening(opened, url: b) && !store.consumeVaultOpening(opened, url: b))
        precondition(store.checkedEntry(for: b) != nil)
        precondition(store.openVaultSource(ExactResourceURL(b)))
        _ = store.selectTab(tab.id)
        precondition(!store.consumeVaultOpening(opened, url: b))
        print("v6 draft promotion, cancellation, split rollback, streaming restore, collision, move, merge and checked opening passed")
    }

    private static func behavior(in dir: URL, output: String?) throws -> Data {
        let encoding = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        var isFirstVaultWrite = true
        let store = BrowserStore(documents: dir, beforeVaultEncoding: {
            if isFirstVaultWrite {
                isFirstVaultWrite = false
                encoding.signal()
                precondition(resume.wait(timeout: .now() + 10) == .success)
            }
        })
        let source = store.openNewTab(urlString: a)
        let exact = ExactResourceURL(a)
        let other = store.openChildTab(urlString: b, from: source, activate: true, bypassDedup: true)
        precondition(NavigationKey(a) == NavigationKey(b) && exact != other.exactResourceURL)
        _ = try store.saveTabNote("authoritative", on: source.id, at: store.organizerRevision)
        _ = try store.editOrganizer(.createTag("Shared"), at: store.organizerRevision)
        let tag = store.tagCatalog[0].id
        _ = try store.editOrganizer(.membership([source.id], add: [tag], remove: []), at: store.organizerRevision)
        store.flushSaveState()

        let resourceIntent = store.resourceSaveIntent(for: source.id)!
        var resource: ResourceReference?
        store.saveResource(resourceIntent) { resource = try? $0.get() }
        spin { resource != nil }
        let v3 = try Data(contentsOf: state(dir))

        let first = capture()
        let intent = store.vaultIntent(job: first.id, tab: source.id, source: exact)!
        let second = capture()
        let secondIntent = store.vaultIntent(job: second.id, tab: source.id, source: exact)!
        precondition(store.vaultIntent(job: UUID(), tab: source.id, source: other.exactResourceURL) == nil)
        failure(.stale) { try wait { store.saveVault(intent, capture: second, jpeg: jpeg, completion: $0) }.get() }
        store.updateMetadata(tabID: source.id, url: b, title: "Away")
        store.updateMetadata(tabID: source.id, url: a, title: "Back")
        _ = try store.saveTabNote("updated after preview", on: source.id, at: store.organizerRevision)
        store.selectTab(other.id)
        var result: Result<Void, VaultError>?
        store.saveVault(intent, capture: first, jpeg: jpeg) { result = $0 }
        failure(.busy) { try wait { store.saveVault(intent, capture: first, jpeg: jpeg, completion: $0) }.get() }
        var writerEntered = false
        spin {
            if !writerEntered { writerEntered = encoding.wait(timeout: .now()) == .success }
            return writerEntered
        }
        precondition(result == nil && store.vaultRows().isEmpty)
        _ = try store.saveTabNote("updated during commit", on: source.id, at: store.organizerRevision)
        let graph = store.tabs
        resume.signal()
        spin { result != nil }
        try result!.get()
        let protectedBackup = try Data(contentsOf: state(dir).appendingPathExtension("bak"))
        let preimage = try JSONSerialization.jsonObject(with: protectedBackup) as! [String: Any]
        precondition(preimage["tabMetadataVersion"] as? Int == 5)
        precondition((preimage["vaultAssets"] as? [Any])?.isEmpty == true)
        precondition((preimage["savedResources"] as? [Any])?.count == 1)
        try wait { store.saveVault(intent, capture: first, jpeg: jpeg, completion: $0) }.get()
        try wait { store.saveVault(secondIntent, capture: second, jpeg: jpeg, completion: $0) }.get()
        precondition(store.tabs == graph)
        precondition(store.vaultRows().count == 2 && store.vaultRows().allSatisfy {
            $0.asset.capture.source == exact && $0.asset.resourceID == resource?.id &&
                $0.metadata.note == "updated during commit" && $0.metadata.tagIDs == [tag]
        })

        let reopen = BrowserStore(documents: dir)
        precondition(reopen.bookmarks == store.bookmarks && reopen.tagCatalog == store.tagCatalog)
        precondition(reopen.tabs == store.tabs && reopen.vaultRows().count == 2)
        let asset = reopen.vaultRows().first { $0.id == first.id }!.asset
        try check(VaultStorage(documents: dir).image(asset) == jpeg)
        let concealed = try Data(contentsOf: file(dir, first.id, "asset"))
        try check(!concealed.starts(with: [0xff, 0xd8]) && concealed.range(of: jpeg) == nil)
        #if canImport(ImageIO)
        precondition(CCCLBImage.validatedJPEG(jpeg, width: 16, height: 8))
        precondition(!CCCLBImage.validatedJPEG(jpeg, width: 8, height: 16))
        let disguised = dir.appendingPathComponent("disguised.jpg")
        try concealed.write(to: disguised)
        defer { try? fm.removeItem(at: disguised) }
        precondition(CGImageSourceCreateWithData(concealed as CFData, nil)
            .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } == nil)
        precondition(CGImageSourceCreateWithURL(disguised as CFURL, nil)
            .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } == nil)
        #endif
        let v5 = try Data(contentsOf: state(dir))
        let archived = dir.appendingPathComponent("MiniCC-before-native-vault/minibrowser_state.json")
        try check(BrowserStore(documents: archived.deletingLastPathComponent()).resourceReference(for: exact)?.id == resource?.id)
        let contents = String(decoding: v5, as: UTF8.self)
        precondition(!contents.contains(jpeg.base64EncodedString()))
        if let output {
            let destination = URL(fileURLWithPath: output, isDirectory: true)
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            try v3.write(to: destination.appendingPathComponent("v3.json"))
            try v5.write(to: destination.appendingPathComponent("v5.json"))
            try protectedBackup.write(to: destination.appendingPathComponent("v5.bak"))
        }
        // Close the exact tab, then reopen A with B still present in the same navigation bucket.
        if let close = reopen.requestTabClose(source.id) { precondition(reopen.confirmTabClose(close, choice: .dissolve)) }
        reopen.finishTabClosesAndFlush()
        let surviving = reopen.tabs.count
        precondition(!reopen.tabs.contains(where: { $0.exactResourceURL == exact }))
        reopen.openVaultSource(exact)
        precondition(reopen.activeTab?.exactResourceURL == exact && reopen.tabs.count == surviving + 1)
        reopen.openVaultSource(exact)
        precondition(reopen.tabs.count == surviving + 1)
        try wait { reopen.deleteVault(asset, completion: $0) }.get()
        precondition(reopen.vaultRows().map(\.id) == [second.id] && !fm.fileExists(atPath: file(dir, first.id, "asset").path))
        try wait { reopen.deleteVault(reopen.vaultRows()[0].asset, completion: $0) }.get()
        let after = BrowserStore(documents: dir)
        precondition(after.vaultRows().isEmpty && after.resourceReference(for: exact)?.id == resource?.id)
        precondition(after.metadata(for: exact)?.note == "updated during commit" && after.metadata(for: exact)?.tagIDs == [tag])
        print("Vault exact provenance, v3→v5, mixed graph, metadata and asset-only delete passed")
        return v5
    }

    private static func interruptions(in root: URL) throws {
        let dir = try fresh(root, "interruption")
        let first = capture()
        let storage = VaultStorage(documents: dir)
        var encodeFails = true
        let store = BrowserStore(documents: dir, beforeVaultEncoding: {
            if encodeFails { throw VaultError.catalog }
        })
        let tab = store.openNewTab(urlString: a)
        _ = try store.saveTabNote("before", on: tab.id, at: store.organizerRevision)
        store.flushSaveState()
        let exact = tab.exactResourceURL
        let intent = store.vaultIntent(job: first.id, tab: tab.id, source: exact)!
        _ = try store.saveTabNote("after", on: tab.id, at: store.organizerRevision)
        failure(.catalog) { try wait { store.saveVault(intent, capture: first, jpeg: jpeg, completion: $0) }.get() }
        precondition(store.vaultRows().isEmpty && store.resourceReference(for: exact) == nil)
        precondition(store.metadata(for: exact)?.note == "after")
        precondition(fm.fileExists(atPath: file(dir, first.id, "save").path))
        encodeFails = false
        _ = store.requestTabClose(tab.id)
        store.finishTabClosesAndFlush()
        try wait { store.saveVault(intent, capture: first, jpeg: jpeg, completion: $0) }.get()
        precondition(store.vaultRows()[0].metadata.note == "after")
        // A recreated last journal represents the post-commit, pre-cleanup state.
        try storage.stage(first, jpeg: jpeg)
        let second = capture("https://vault.example/page?v=2#B")
        let secondDigest = try storage.stage(second, jpeg: jpeg)
        let third = capture(b)
        let thirdDigest = try storage.stage(third, jpeg: jpeg)
        // Filesystem fixture for previously accepted transactions on either side of binary publication.
        var fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: state(dir))) as! [String: Any]
        fixture["vaultReservations"] = [(second, secondDigest), (third, thirdDigest)].map { capture, digest in
            ["id": capture.id.uuidString, "source": ["rawValue": capture.source.rawValue],
             "digest": digest.base64EncodedString()]
        }
        try JSONSerialization.data(withJSONObject: fixture).write(to: state(dir), options: .atomic)
        _ = try storage.publish(third.id) { _, _ in }
        // A real backup failure after staging and binary publication.
        let backup = state(dir).appendingPathExtension("bak")
        let previousBackup = try Data(contentsOf: backup)
        try fm.removeItem(at: backup)
        try fm.createDirectory(at: backup, withIntermediateDirectories: false)
        let failedRecovery = BrowserStore(documents: dir)
        failure(.catalog) { try wait(failedRecovery.recoverVault).get() }
        precondition(failedRecovery.vaultRows().count == 1)
        try fm.removeItem(at: backup)
        try previousBackup.write(to: backup)
        let recovered = BrowserStore(documents: dir)
        try wait(recovered.recoverVault).get()
        try wait(recovered.recoverVault).get()
        precondition(Set(recovered.vaultRows().map(\.id)) == Set([first.id, second.id, third.id]))
        // Delete intent before catalog commit, then a binary removal failure.
        try storage.stageDelete(second.id)
        let published = file(dir, second.id, "asset")
        let bytes = try Data(contentsOf: published)
        try fm.removeItem(at: published)
        try fm.createDirectory(at: published, withIntermediateDirectories: false)
        failure(.storage) { try wait(recovered.recoverVault).get() }
        precondition(recovered.vaultRows().count == 2)
        try fm.removeItem(at: published)
        try bytes.write(to: published)
        let afterDelete = BrowserStore(documents: dir)
        try wait(afterDelete.recoverVault).get()
        try wait(afterDelete.recoverVault).get()
        precondition(afterDelete.vaultRows().count == 2 && !fm.fileExists(atPath: published.path))
        precondition(afterDelete.resourceReference(for: second.source) != nil)
        print("Vault fault injection: encode, catalog I/O, pre/post-publish, late acknowledgment and delete cleanup passed")
    }

    private static func verifyTransient(in dir: URL) throws {
        let store = BrowserStore(documents: dir)
        let tab = store.openNewTab(urlString: a)
        _ = store.requestTabClose(tab.id, checkedURL: a)
        store.blockCheckedContent = true
        precondition(store.interceptCheckedOpen(b))
        precondition(store.checkedOpenPrompt.map(store.openTransient) == true)
        let preview = store.presentedTab!
        precondition(preview.exactResourceURL == ExactResourceURL(b))
        precondition(!store.openVaultSource(ExactResourceURL(a)))
        precondition(store.checkedOpenPrompt.map(store.openTransient) == false)
        precondition(store.presentedTabID == preview.id)
        precondition(store.tab(withID: preview.id) == nil)
        precondition(store.vaultIntent(job: UUID(), tab: preview.id, source: preview.exactResourceURL) == nil)
        precondition(store.resourceReference(for: preview.exactResourceURL) == nil && store.vaultRows().isEmpty)
        print("Vault temporary preview cannot obtain save authority")
    }

    private static func provenanceCorruption(in root: URL) throws {
        let dir = try fresh(root, "provenance")
        let store = BrowserStore(documents: dir, beforeVaultEncoding: { throw VaultError.catalog })
        let tab = store.openNewTab(urlString: a)
        store.flushSaveState()
        let item = capture()
        let intent = store.vaultIntent(job: item.id, tab: tab.id, source: item.source)!
        failure(.catalog) { try wait { store.saveVault(intent, capture: item, jpeg: jpeg, completion: $0) }.get() }
        let stateBytes = try Data(contentsOf: state(dir))
        let journal = file(dir, item.id, "save")
        let published = file(dir, item.id, "asset")
        let original = try Data(contentsOf: journal)
        for (needle, replacement) in [("#A", UInt8(66)), ("\"validFrames\":8", UInt8(57)), ("\"width\":16", UInt8(55))] {
            var corrupted = original
            let span = corrupted.range(of: Data(needle.utf8))!
            corrupted[span.upperBound - 1] = replacement
            failure(.damaged) { try VaultContainer.decode(corrupted, id: item.id) }
            // Updating the same inode changes both paths. Their byte equality offers no integrity evidence.
            let handle = try FileHandle(forWritingTo: journal)
            try handle.write(contentsOf: corrupted)
            try handle.close()
            try check(Data(contentsOf: published) == corrupted)
            let reader = BrowserStore(documents: dir)
            failure(.damaged) { try wait(reader.recoverVault).get() }
            failure(.damaged) { try wait(reader.recoverVault).get() }
            precondition(reader.vaultRows().isEmpty && reader.resourceReference(for: ExactResourceURL(b)) == nil)
            try check(Data(contentsOf: state(dir)) == stateBytes)
            try check(Data(contentsOf: journal) == corrupted && Data(contentsOf: published) == corrupted)
        }
        // Even a syntactically valid, freshly checksummed replacement disagrees with the writer's accepted digest.
        let replacement = try VaultContainer.encode(capture(b, id: item.id), jpeg: jpeg)
        let handle = try FileHandle(forWritingTo: journal)
        try handle.write(contentsOf: replacement)
        try handle.close()
        let reader = BrowserStore(documents: dir)
        failure(.damaged) { try wait(reader.recoverVault).get() }
        try check(Data(contentsOf: state(dir)) == stateBytes)
        try check(Data(contentsOf: journal) == replacement)

        // An unexpected delete marker cannot reclaim a reserved, published payload.
        try fm.removeItem(at: journal)
        try VaultStorage(documents: dir).stageDelete(item.id)
        failure(.damaged) { try wait(reader.recoverVault).get() }
        try check(Data(contentsOf: state(dir)) == stateBytes && Data(contentsOf: published) == replacement)
        print("R01: mutated provenance/capture fields, shared inode and independent catalog digest passed")
    }

    private static func corruption(in root: URL) throws {
        let dir = try fresh(root, "corrupt")
        let store = BrowserStore(documents: dir)
        let tab = store.openNewTab(urlString: a)
        store.flushSaveState()
        let item = capture()
        let storage = VaultStorage(documents: dir)
        let unaccepted = capture()
        try storage.stage(unaccepted, jpeg: jpeg)
        let before = try Data(contentsOf: state(dir))
        failure(.stale) { try wait(store.recoverVault).get() }
        try check(Data(contentsOf: state(dir)) == before && store.vaultRows().isEmpty)
        try check(fm.fileExists(atPath: file(dir, unaccepted.id, "save").path))
        try storage.finishSave(unaccepted.id)
        let encoded = try VaultContainer.encode(item, jpeg: jpeg)
        try check(VaultContainer.decode(encoded, id: item.id).1 == jpeg)
        failure(.invalid) { try VaultContainer.encode(capture(width: 4096, height: 4096), jpeg: jpeg) }
        failure(.invalid) { try VaultContainer.encode(capture(data: Data(count: 1_500_001)), jpeg: Data(count: 1_500_001)) }
        failure(.invalid) { try VaultContainer.encode(item, jpeg: jpeg.dropLast()) }
        failure(.damaged) { try VaultContainer.decode(encoded.dropLast(), id: item.id) }
        failure(.damaged) { try VaultContainer.decode(encoded, id: UUID()) }
        var broken = encoded
        broken[broken.count - VaultContainer.digestSize - 5] ^= 1
        failure(.damaged) { try VaultContainer.decode(broken, id: item.id) }
        broken = encoded
        broken[3] = 1
        failure(.unsupported) { try VaultContainer.decode(broken, id: item.id) }

        let vaultRoot = dir.appendingPathComponent(VaultStorage.directoryName)
        try fm.removeItem(at: vaultRoot)
        try fm.createSymbolicLink(at: vaultRoot, withDestinationURL: root)
        failure(.storage) { try storage.stage(item, jpeg: jpeg) }
        try fm.removeItem(at: vaultRoot)
        let intent = store.vaultIntent(job: item.id, tab: tab.id, source: item.source)!
        try storage.stage(item, jpeg: jpeg)
        let assetPath = file(dir, item.id, "asset")
        try fm.createSymbolicLink(at: assetPath, withDestinationURL: state(dir))
        failure(.storage) { try wait { store.saveVault(intent, capture: item, jpeg: jpeg, completion: $0) }.get() }
        try fm.removeItem(at: assetPath)
        try wait { store.saveVault(intent, capture: item, jpeg: jpeg, completion: $0) }.get()
        let asset = store.vaultRows()[0].asset
        try fm.removeItem(at: assetPath)
        failure(.missing) { try storage.image(asset) }
        try broken.write(to: assetPath)
        failure(.unsupported) { try storage.image(asset) }
        let unknown = vaultRoot.appendingPathComponent(".stage-interrupted")
        try Data(encoded.prefix(41)).write(to: unknown)
        let orphan = file(dir, UUID(), "asset")
        try encoded.write(to: orphan)
        failure(.damaged) { try wait(store.recoverVault).get() }
        precondition(fm.fileExists(atPath: unknown.path) && fm.fileExists(atPath: orphan.path))
        var rejectedV4 = try JSONSerialization.jsonObject(with: Data(contentsOf: state(dir))) as! [String: Any]
        rejectedV4["tabMetadataVersion"] = 4
        rejectedV4["vaultReservations"] = nil
        for bytes in [Data("broken snapshot".utf8), Data("{\"tabMetadataVersion\":99}".utf8),
                      try JSONSerialization.data(withJSONObject: rejectedV4)] {
            try bytes.write(to: state(dir))
            let blocked = BrowserStore(documents: dir)
            precondition(blocked.recoveryRequired && blocked.backupTabCount == nil)
            blocked.restoreBackup()
            blocked.flushSaveState()
            try check(Data(contentsOf: state(dir)) == bytes)
        }
        try fm.removeItem(at: state(dir))
        let missingPrimary = BrowserStore(documents: dir)
        precondition(missingPrimary.recoveryRequired && missingPrimary.backupTabCount == nil)
        precondition(!fm.fileExists(atPath: state(dir).path))
        print("Vault corruption, missing binary, unknown state, path and protected fallback passed")
    }

    private static func processKill(in root: URL) throws {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0], relativeTo: URL(fileURLWithPath: fm.currentDirectoryPath))
            .standardizedFileURL
        for boundary in ["before", "after", "metadata", "edited", "promoted", "clear"] {
            let dir = try fresh(root, "kill-" + boundary)
            let marker = dir.appendingPathComponent("encoding")
            let child = Process()
            child.executableURL = executable
            child.arguments = ["--kill-child", dir.path, boundary]
            try child.run()
            defer { if child.isRunning { _ = kill(child.processIdentifier, SIGKILL); child.waitUntilExit() } }
            let id = UUID(uuidString: "f89198cf-d479-4bb2-928b-51f84aa0ce2e")!
            spin {
                guard child.isRunning else { preconditionFailure("Vault child exited before kill") }
                guard fm.fileExists(atPath: marker.path) else { return false }
                if boundary != "after" { return true }
                guard let bytes = try? Data(contentsOf: state(dir)),
                      let json = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else { return false }
                return (json["vaultAssets"] as? [Any])?.count == 1
            }
            precondition(kill(child.processIdentifier, SIGKILL) == 0)
            child.waitUntilExit()
            precondition(child.terminationReason == .uncaughtSignal)
            let loaded = BrowserStore(documents: dir)
            precondition(loaded.vaultRows().count == (boundary == "after" ? 1 : 0))
            if ["metadata", "edited", "promoted", "clear"].contains(boundary) {
                precondition(!loaded.tabs.contains { $0.exactResourceURL == ExactResourceURL(a) })
            }
            try wait(loaded.recoverVault).get()
            try wait(loaded.recoverVault).get()
            precondition(loaded.vaultRows().map(\.id) == [id])
            let metadata = loaded.vaultRows()[0].metadata
            switch boundary {
            case "metadata", "clear":
                precondition(metadata.note == "accepted" && metadata.tagIDs == loaded.tagCatalog.map(\.id))
            case "edited":
                precondition(metadata.note == nil && metadata.tagIDs == nil && loaded.tagCatalog.isEmpty)
            case "promoted":
                precondition(metadata.note == "new Resource owner" && loaded.tagCatalog.map(\.name) == ["renamed"])
                precondition(metadata.tagIDs == loaded.tagCatalog.map(\.id))
            default: break
            }
            if boundary == "clear" {
                loaded.clearAllData()
                precondition(!loaded.clearNeedsVaultRecovery && !loaded.clearBackupFailed)
                precondition(loaded.vaultRows().map(\.id) == [id])
                loaded.flushSaveState()
            }
        }
        print("R02: SIGKILL after accepted save and last tab close, tag deletion and newer Resource owner passed")
        let dir = try fresh(root, "limited-stage")
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", #"trap '' XFSZ; ulimit -f 1; exec "$1" --limited-stage "$2""#, "vault-test", executable.path, dir.path]
        try child.run()
        child.waitUntilExit()
        precondition(child.terminationStatus == 0)
        print("Vault subprocess SIGKILL before and after catalog replacement; partial staging via OS write limit passed")
    }

    private static func killChild(in dir: URL, boundary: String) throws {
        let compound = ["metadata", "edited", "promoted", "clear"].contains(boundary)
        let encoderEntered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let store = BrowserStore(documents: dir, beforeVaultEncoding: {
            if compound { throw VaultError.catalog }
            try Data([1]).write(to: dir.appendingPathComponent("encoding"))
            encoderEntered.signal()
            resume.wait()
        })
        let tab = store.openNewTab(urlString: a)
        if compound {
            _ = try store.saveTabNote("accepted", on: tab.id, at: store.organizerRevision)
            _ = try store.editOrganizer(.createTag("original", assigningTo: tab.id), at: store.organizerRevision)
        }
        store.flushSaveState()
        let item = capture(id: UUID(uuidString: "f89198cf-d479-4bb2-928b-51f84aa0ce2e")!)
        let intent = store.vaultIntent(job: item.id, tab: tab.id, source: item.source)!
        if compound {
            failure(.catalog) { try wait { store.saveVault(intent, capture: item, jpeg: jpeg, completion: $0) }.get() }
            // A failed final encode leaves an acknowledged reservation and both binary links.
            if boundary == "edited" {
                _ = try store.saveTabNote("", on: tab.id, at: store.organizerRevision)
            }
            if boundary == "promoted" {
                let promote = store.resourceSaveIntent(for: tab.id)!
                var saved = false
                store.saveResource(promote) { result in
                    precondition((try? result.get()) != nil)
                    saved = true
                }
                spin { saved }
                _ = try store.saveTabNote("new Resource owner", on: tab.id, at: store.organizerRevision)
                _ = try store.editOrganizer(.renameTag(store.tagCatalog[0].id, "renamed"), at: store.organizerRevision)
            }
            if boundary == "clear" {
                mustFail { try backup(store) }
                mustFail {
                    try waitData { try store.prepareDataRestore(from: dir, completion: $0) }
                }
                store.clearAllData()
                precondition(store.clearNeedsVaultRecovery && store.tab(withID: tab.id) != nil)
                precondition(!FileManager.default.fileExists(atPath:
                    dir.appendingPathComponent("minibrowser_state.json.before-clear").path))
            }
            _ = store.requestTabClose(tab.id)
            if boundary == "edited" {
                _ = try store.editOrganizer(.deleteTag(store.tagCatalog[0].id), at: store.organizerRevision)
            }
            store.finishTabClosesAndFlush()
            try Data([1]).write(to: dir.appendingPathComponent("encoding"))
            DispatchSemaphore(value: 0).wait()
            return
        }
        store.saveVault(intent, capture: item, jpeg: jpeg) { _ in preconditionFailure("Early UI acknowledgment") }
        var entered = false
        spin {
            if !entered { entered = encoderEntered.wait(timeout: .now()) == .success }
            return entered
        }
        if boundary == "after" { resume.signal() }
        DispatchSemaphore(value: 0).wait()
    }

    private static func scaling(in root: URL, fixture: Data) throws {
        let json = try JSONSerialization.jsonObject(with: fixture) as! [String: Any]
        let template = (json["vaultAssets"] as! [[String: Any]])[0]
        for (tabs, assets) in [(800, 0), (1500, 50), (2000, 500), (5000, 2000)] {
            let dir = try fresh(root, "scale-\(tabs)")
            var stateJSON = json
            let graph = (0..<tabs).map { BrowserTab(urlString: "https://scale.example/\($0)", title: "Fixture") }
            stateJSON["tabs"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(graph))
            stateJSON["activeTabID"] = graph[0].id.uuidString
            stateJSON.removeValue(forKey: "sessionResourceMetadata")
            stateJSON["vaultAssets"] = (0..<assets).map { _ in
                var record = template
                var capture = record["capture"] as! [String: Any]
                capture["id"] = UUID().uuidString
                record["capture"] = capture
                return record
            }
            let bytes = try JSONSerialization.data(withJSONObject: stateJSON)
            try bytes.write(to: state(dir))
            func ms(_ start: TimeInterval) -> String {
                String(format: "%.2f", (ProcessInfo.processInfo.systemUptime - start) * 1000)
            }
            let start = ProcessInfo.processInfo.systemUptime
            let store = BrowserStore(documents: dir)
            let restore = ms(start)
            precondition(!store.recoveryRequired)
            let list = ProcessInfo.processInfo.systemUptime
            for _ in 0..<10 { precondition(store.vaultRows().count == assets) }
            let lists = ms(list)
            precondition(store.tabs == graph && !fm.fileExists(atPath: dir.appendingPathComponent(VaultStorage.directoryName).path))
            store.selectTab(graph[1].id)
            let write = ProcessInfo.processInfo.systemUptime
            store.flushSaveState()
            precondition(!store.saveFailed)
            let writeTime = ms(write)
            let storage = VaultStorage(documents: dir)
            if assets > 0 {
                let target = dir.appendingPathComponent(VaultStorage.directoryName)
                try fm.createDirectory(at: target, withIntermediateDirectories: false)
                for row in store.vaultRows() {
                    let bytes = try VaultContainer.encode(row.asset.capture, jpeg: jpeg)
                    try bytes.write(to: file(dir, row.id, "asset"))
                }
                try check(storage.inventory().count == assets)
            }
            let backupStart = ProcessInfo.processInfo.systemUptime
            let pack = try backup(store)
            let backupTime = ms(backupStart)
            let validationStart = ProcessInfo.processInfo.systemUptime
            let prepared = try waitData { try store.prepareDataRestore(from: pack, completion: $0) }
            let validationTime = ms(validationStart)
            let commitStart = ProcessInfo.processInfo.systemUptime
            try confirmRestore(store, prepared.id)
            let commitTime = ms(commitStart)
            let coldStart = ProcessInfo.processInfo.systemUptime
            let restored = openAfterActivation(dir)
            let coldTime = ms(coldStart)
            precondition(restored.tabs == store.tabs && restored.vaultRows().count == assets)
            let packSize = try pack.resourceValues(forKeys: [.fileSizeKey]).fileSize!
            print("P08 \(tabs) tabs / \(assets) assets / \(packSize) B, backup+verify \(backupTime) ms, stage+validate \(validationTime) ms, confirm+revalidate \(commitTime) ms, activation+cold \(coldTime) ms")
            print("Vault catalog \(tabs) tabs / \(assets) assets / \(bytes.count) B restore \(restore) ms, 10 projections \(lists) ms, write \(writeTime) ms")
        }
        let payload = jpeg.dropLast(2) + Data(repeating: 0x21, count: 1_490_000) + jpeg.suffix(2)
        let record = capture(data: payload)
        let start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<10 {
            let stored = try VaultContainer.encode(record, jpeg: payload)
            try check(VaultContainer.decode(stored, id: record.id).1 == payload)
        }
        print(String(format: "Vault container near limit: 10 encode/decode pairs %.2f ms (synthetic payload, no image decode)", (ProcessInfo.processInfo.systemUptime - start) * 1000))
    }
}

extension VaultRegression {
    private static func waitData<T>(_ start: (@escaping (Result<T, Error>) -> Void) throws -> DataOperationCancellation,
                                    cancel: Bool = false) throws -> T {
        var result: Result<T, Error>?
        let operation = try start { value in precondition(result == nil); result = value }
        if cancel { operation.cancel() }
        spin { result != nil }
        return try result!.get()
    }

    private static func backup(_ store: BrowserStore, cancel: Bool = false) throws -> URL {
        try waitData({ try store.createDataBackup(version: "1.4.5.5", build: "1040506", completion: $0) },
                     cancel: cancel)
    }

    private static func mustFail<T>(_ operation: () throws -> T) {
        do { _ = try operation(); preconditionFailure("Expected failure") }
        catch {}
    }

    private static func packageWithManifest(_ bytes: Data, change: (inout [String: Any]) -> Void) throws -> Data {
        let count = bytes.suffix(8).reduce(0) { ($0 << 8) | Int($1) }
        let end = bytes.count - 40
        var manifest = try JSONSerialization.jsonObject(with: bytes[(end - count)..<end]) as! [String: Any]
        change(&manifest)
        let serialized = try JSONSerialization.data(withJSONObject: manifest)
        var result = Data(bytes.prefix(end - count))
        result.append(serialized)
        result.append(contentsOf: SHA256.hash(data: serialized))
        var length = UInt64(serialized.count).bigEndian
        withUnsafeBytes(of: &length) { result.append(contentsOf: $0) }
        return result
    }

    private static func childProcess(_ args: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        process.arguments = args
        try process.run()
        return process
    }

    private static func killAfter(_ marker: URL, child: Process) {
        spin {
            precondition(child.isRunning)
            return fm.fileExists(atPath: marker.path)
        }
        precondition(kill(child.processIdentifier, SIGKILL) == 0)
        child.waitUntilExit()
        precondition(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL)
    }

    private static func cleanImport(_ root: URL) throws {
        let source = UUID(), folder = BookmarkFolder(name: "Root", sortOrder: 1)
        let nested = BookmarkFolder(name: "Nested", parentID: folder.id, sortOrder: 3)
        let graph = BrowserStore.CleanGraph(pages: [
            .init(id: source, url: a, title: "A", group: "Main"),
            .init(id: UUID(), url: b, title: "B", parent: source, group: "Other")
        ], folders: [folder, nested], links: [.init(title: "Link", urlString: a, folderID: nested.id, sortOrder: 2)])
        let url = root.appendingPathComponent("clean.miniccbackup")
        for i in 0...5 {
            var broken = graph
            switch i {
            case 0: broken.pages[1].url = a
            case 1: broken.pages[0].parent = broken.pages[1].id
            case 2: broken.folders[0].parentID = nested.id
            case 3: broken.links[0].folderID = source
            case 4: broken.pages[1].id = source
            default: broken.pages[0].url = "file:///invalid"
            }
            mustFail { try BrowserStore.makeCleanBackup(broken, at: url) }
        }
        try BrowserStore.makeCleanBackup(graph, at: url)
        let dir = try fresh(root, "clean")
        let store = BrowserStore(documents: dir)
        store.flushSaveState()
        let stage = try waitData { try store.prepareDataRestore(from: url, completion: $0) }
        try confirmRestore(store, stage.id)
        let restored = openAfterActivation(dir)
        precondition(restored.tabs.map(\.urlString) == [a,b] && restored.tabs[0].id != source)
        precondition(restored.tabs[1].groupRootID == restored.tabs[0].id && restored.tabs[1].groupTag == "Other")
        precondition(restored.bookmarkFolders[1].parentID == restored.bookmarkFolders[0].id)
        precondition(restored.bookmarks[0].folderID == restored.bookmarkFolders[1].id && restored.bookmarks[0].sortOrder == 2)
        precondition(restored.shelves().isEmpty && restored.checkedEntries.isEmpty)
        print("Clean import remap, graph rejection and sealed restore passed")
    }

    private static func backupRestore(in root: URL) throws {
        let writerRoot = try fresh(root, "busy-writer")
        let started = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        var hold = false
        let writerBusy = BrowserStore(documents: writerRoot, beforeSnapshotEncoding: {
            if hold {
                started.signal()
                precondition(resume.wait(timeout: .now() + 10) == .success)
            }
        })
        writerBusy.flushSaveState()
        hold = true
        _ = writerBusy.openNewTab(urlString: "https://writer.example/")
        writerBusy.retrySave()
        precondition(started.wait(timeout: .now() + 5) == .success)
        mustFail { try backup(writerBusy) }
        resume.signal()
        spin { (try? backup(writerBusy)) != nil }

        let origin = try fresh(root, "backup-origin")
        let source = BrowserStore(documents: origin)
        mustFail { try backup(source) } // Dirty initial revision.
        source.flushSaveState()
        _ = try backup(source) // Default (Home-only) dataset.
        let tab = source.openNewTab(urlString: a)
        source.flushSaveState()
        _ = try backup(source) // Browser-only.
        _ = source.requestTabClose(tab.id, staged: true)
        source.flushSaveState()
        mustFail { try backup(source) }
        source.undoPendingTabClose()
        source.flushSaveState()
        _ = try source.saveTabNote("portable note", on: tab.id, at: source.organizerRevision)
        _ = try source.editOrganizer(.createTag("Portable", assigningTo: tab.id), at: source.organizerRevision)
        source.flushSaveState()
        let asset = capture()
        let intent = source.vaultIntent(job: asset.id, tab: tab.id, source: asset.source)!
        try wait { source.saveVault(intent, capture: asset, jpeg: jpeg, completion: $0) }.get()
        let healthy = try waitData(source.inspectData)
        precondition(healthy.pending == 0 && healthy.vaultProblem == nil && healthy.browser == .verified && healthy.writer == .saved)

        let storeBeforeBackup = try Data(contentsOf: state(origin))
        let pack = try backup(source)
        let bytes = try Data(contentsOf: pack)
        try check(bytes.range(of: jpeg) == nil)
        try check(bytes.range(of: try Data(contentsOf: file(origin, asset.id, "asset"))) != nil)
        let containerFixture = root.appendingPathComponent("portable.mcv")
        try Data(contentsOf: file(origin, asset.id, "asset")).write(to: containerFixture)
        if let output = CommandLine.arguments.dropFirst().first {
            let fixtureOutput = URL(fileURLWithPath: output)
            try Data(contentsOf: containerFixture).write(to: fixtureOutput.appendingPathComponent("portable.mcv"))
            try jpeg.write(to: fixtureOutput.appendingPathComponent("expected.jpg"))
            try storeBeforeBackup.write(to: fixtureOutput.appendingPathComponent("portable-state.json"))
        }
        let count = source.localDataBackups().count
        mustFail { try backup(source, cancel: true) }
        precondition(source.localDataBackups().count == count)

        let storage = VaultStorage(documents: origin)
        try storage.stageDelete(asset.id)
        let pending = try waitData(source.inspectData)
        precondition(pending.pending == 1 && pending.vaultProblem as? DataManagementError == .pending)
        mustFail { try backup(source) }
        try fm.removeItem(at: file(origin, asset.id, "delete"))
        let hidden = root.appendingPathComponent("missing-binary")
        try fm.moveItem(at: file(origin, asset.id, "asset"), to: hidden)
        mustFail { try backup(source) }
        try fm.moveItem(at: hidden, to: file(origin, asset.id, "asset"))
        let original = try Data(contentsOf: file(origin, asset.id, "asset"))
        var corrupt = original
        corrupt[8] ^= 1
        try corrupt.write(to: file(origin, asset.id, "asset"))
        mustFail { try backup(source) }
        try original.write(to: file(origin, asset.id, "asset"))
        try check(Data(contentsOf: state(origin)) == storeBeforeBackup)

        let limited = try fresh(root, "limited-backup")
        let largeStore = BrowserStore(documents: limited)
        for index in 0..<32 { _ = largeStore.openNewTab(urlString: "https://limited.example/\(index)") }
        largeStore.flushSaveState()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", #"trap '' XFSZ; ulimit -f 1; exec "$1" --limited-backup "$2""#,
                             "backup-fault", URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path,
                             limited.path]
        try process.run()
        process.waitUntilExit()
        precondition(process.terminationStatus == 0)

        let destination = try fresh(root, "backup-destination")
        let live = BrowserStore(documents: destination)
        let oldTab = live.openNewTab(urlString: "https://preimage.example/")
        live.flushSaveState()
        let preimage = try Data(contentsOf: state(destination))
        precondition(live.acquireCCCLBDataLease())
        mustFail { try waitData { try live.prepareDataRestore(from: pack, completion: $0) } }
        live.releaseCCCLBDataLease()

        let invalid = root.appendingPathComponent("invalid.miniccbackup")
        var payloadCorruption = bytes
        payloadCorruption[12] ^= 1
        var manifestCorruption = bytes
        manifestCorruption[bytes.count - 20] ^= 1
        let bad = [
            bytes.dropLast(13), payloadCorruption, manifestCorruption,
            try packageWithManifest(bytes) { $0["version"] = 2 },
            try packageWithManifest(bytes) { $0["browserSchema"] = 99 },
            try packageWithManifest(bytes) { $0["mcvVersion"] = 1 },
            try packageWithManifest(bytes) { $0["inventory"] = [] },
            try packageWithManifest(bytes) {
                let inventory = $0["inventory"] as! [[String: Any]]
                $0["inventory"] = inventory + [inventory[1]]
            },
            try packageWithManifest(bytes) {
                var inventory = $0["inventory"] as! [[String: Any]]
                inventory[1]["asset"] = "../escaped"
                $0["inventory"] = inventory
            },
            try packageWithManifest(bytes) {
                var inventory = $0["inventory"] as! [[String: Any]]
                inventory[0]["bytes"] = Int.max
                $0["inventory"] = inventory
            }
        ]
        for invalidBytes in bad {
            try invalidBytes.write(to: invalid)
            mustFail { try waitData { try live.prepareDataRestore(from: invalid, completion: $0) } }
            try check(Data(contentsOf: state(destination)) == preimage)
        }
        let future = try fresh(root, "future-browser")
        let prior = BrowserStore(documents: future)
        prior.flushSaveState()
        let valid = try Data(contentsOf: state(future))
        try valid.write(to: state(future).appendingPathExtension("bak"))
        var unknown = try JSONSerialization.jsonObject(with: valid) as! [String: Any]
        unknown["tabMetadataVersion"] = 99
        let unknownBytes = try JSONSerialization.data(withJSONObject: unknown)
        try unknownBytes.write(to: state(future))
        let futureStore = BrowserStore(documents: future)
        precondition(futureStore.recoveryRequired && futureStore.unsupportedStateFormat)
        futureStore.restoreBackup()
        mustFail { try waitData { try futureStore.prepareDataRestore(from: pack, completion: $0) } }
        try check(Data(contentsOf: state(future)) == unknownBytes)
        let link = root.appendingPathComponent("linked.miniccbackup")
        try fm.createSymbolicLink(at: link, withDestinationURL: pack)
        mustFail { try waitData { try live.prepareDataRestore(from: link, completion: $0) } }

        let first = try waitData { try live.prepareDataRestore(from: pack, completion: $0) }
        live.discardDataRestore()
        mustFail { try confirmRestore(live, first.id) }
        let prepared = try waitData { try live.prepareDataRestore(from: pack, completion: $0) }
        live.openNewTab(urlString: "https://preimage.example/edit")
        live.flushSaveState()
        mustFail { try confirmRestore(live, prepared.id) }
        let finalPreimage = try Data(contentsOf: state(destination))
        let ready = try waitData { try live.prepareDataRestore(from: pack, completion: $0) }
        try confirmRestore(live, ready.id)
        precondition(live.dataRestartRequired)
        _ = live.selectTab(oldTab.id) // Model callback from the old runtime.
        live.resumeSaving()
        live.flushSaveState()
        live.clearAllData()
        try check(Data(contentsOf: state(destination)) == finalPreimage)
        let reloaded = openAfterActivation(destination)
        precondition(reloaded.tabs.map(\.id) == source.tabs.map(\.id) && reloaded.vaultRows().map(\.id) == [asset.id])
        precondition(reloaded.vaultRows()[0].metadata.note == "portable note")
        try check(VaultStorage(documents: ready.root).image(reloaded.vaultRows()[0].asset) == jpeg)
        try check(Data(contentsOf: file(ready.root, asset.id, "asset")) == original)
        // Offline rollback to the original generation in an isolated fixture.
        try fm.removeItem(at: destination.appendingPathComponent(".minicc-active-dataset"))
        let rolledBack = BrowserStore(documents: destination)
        precondition(rolledBack.tab(withID: oldTab.id) != nil && rolledBack.vaultRows().isEmpty)
        try check(Data(contentsOf: file(ready.root, asset.id, "asset")) == original)

        try restoreIntegrity(in: root, pack: pack, asset: asset.id)
        try dataHealth(in: root)

        for boundary in ["before-staging", "staging", "ready", "revalidating", "committing", "after-commit",
                         "activating", "after-activation"] {
            let target = try fresh(root, "restore-kill-" + boundary)
            let initial = BrowserStore(documents: target)
            let initialTab = initial.openNewTab(urlString: "https://restore-crash.example/")
            initial.flushSaveState()
            let oldBytes = try Data(contentsOf: state(target))
            let child = try childProcess(["--kill-restore", target.path, pack.path, boundary])
            killAfter(target.appendingPathComponent("boundary"), child: child)
            for _ in 0..<2 {
                let recovered = openAfterActivation(target)
                if ["after-commit", "activating", "after-activation"].contains(boundary) {
                    precondition(recovered.vaultRows().map(\.id) == [asset.id] && recovered.activeTabID == source.activeTabID)
                } else {
                    precondition(recovered.vaultRows().isEmpty && recovered.activeTabID == initialTab.id)
                }
                try check(Data(contentsOf: state(target)) == oldBytes)
            }
        }
        print("P08 snapshot publication, invalid data containment, staged confirmation, old callbacks and restore SIGKILL passed")
    }

    private static func killRestoreChild(in dir: URL, backup: URL, boundary: String) throws {
        let live = BrowserStore(documents: dir)
        if boundary == "staging" {
            // A process interrupted after partial staging has no selected generation.
            let generation = try DataGenerations(base: dir).createStaging(UUID())
            try Data("partial".utf8).write(to: state(generation))
        } else if boundary != "before-staging" {
            let prepared = try waitData { try live.prepareDataRestore(from: backup, completion: $0) }
            func pause() {
                try! Data([1]).write(to: dir.appendingPathComponent("boundary"))
                DispatchSemaphore(value: 0).wait()
            }
            switch boundary {
            case "revalidating":
                try confirmRestore(live, prepared.id, duringRevalidation: pause)
            case "committing":
                try confirmRestore(live, prepared.id, afterSelectorStaged: pause)
            case "after-commit":
                try confirmRestore(live, prepared.id)
            case "activating", "after-activation":
                try confirmRestore(live, prepared.id)
                let recovered = BrowserStore(documents: dir, beforeGenerationActivation: boundary == "activating" ? pause : nil)
                spin { !recovered.dataActivating }
                precondition(!recovered.recoveryRequired)
            default:
                break
            }
        }
        try Data([1]).write(to: dir.appendingPathComponent("boundary"))
        DispatchSemaphore(value: 0).wait()
    }

    private static func confirmRestore(_ store: BrowserStore, _ id: UUID, duringRevalidation: (() -> Void)? = nil,
                                       afterSelectorStaged: (() -> Void)? = nil) throws {
        try waitData {
            try store.commitDataRestore(id, duringRevalidation: duringRevalidation,
                                        afterSelectorStaged: afterSelectorStaged, completion: $0)
        }
    }

    private static func openAfterActivation(_ directory: URL) -> BrowserStore {
        let store = BrowserStore(documents: directory)
        spin { !store.dataActivating }
        return store
    }

    private static func restoreIntegrity(in root: URL, pack: URL, asset: UUID) throws {
        let destination = try fresh(root, "integrity-destination")
        let live = BrowserStore(documents: destination)
        live.flushSaveState()
        live.openNewTab(urlString: "https://preimage.example/protected")
        live.flushSaveState()
        let expectedOld = try Data(contentsOf: state(destination))
        let selector = destination.appendingPathComponent(".minicc-active-dataset")
        let clean = try waitData { try live.prepareDataRestore(from: pack, completion: $0) }
        let expectedNew = try Data(contentsOf: state(clean.root))
        let mcv = try Data(contentsOf: file(clean.root, asset, "asset"))
        live.discardDataRestore()

        for tamper in ["truncate", "valid-replacement", "missing-mcv", "changed-mcv", "receipt", "seal", "path"] {
            let stage = try waitData { try live.prepareDataRestore(from: pack, completion: $0) }
            switch tamper {
            case "truncate": try Data("{".utf8).write(to: state(stage.root))
            case "valid-replacement": try expectedOld.write(to: state(stage.root))
            case "missing-mcv": try fm.removeItem(at: file(stage.root, asset, "asset"))
            case "changed-mcv":
                var changed = mcv
                changed[8] ^= 1
                try changed.write(to: file(stage.root, asset, "asset"))
            case "receipt":
                let url = stage.root.appendingPathComponent(".restore-receipt")
                var receipt = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
                receipt["backupID"] = UUID().uuidString
                try JSONSerialization.data(withJSONObject: receipt).write(to: url)
            case "seal":
                let url = stage.root.appendingPathComponent(".restore-seal")
                var seal = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
                var manifest = seal["manifest"] as! [String: Any]
                manifest["appBuild"] = "changed"
                seal["manifest"] = manifest
                try JSONSerialization.data(withJSONObject: seal).write(to: url)
            case "path":
                let moved = root.appendingPathComponent("prepared-substitution")
                try fm.moveItem(at: stage.root, to: moved)
                try fm.createSymbolicLink(at: stage.root, withDestinationURL: moved)
            default: preconditionFailure(tamper)
            }
            mustFail { try confirmRestore(live, stage.id) }
            precondition(!fm.fileExists(atPath: selector.path) && !live.dataRestartRequired)
            try check(Data(contentsOf: state(destination)) == expectedOld)
        }

        // A validly formatted edit of the old primary after prepare invalidates its receipt.
        let stale = try waitData { try live.prepareDataRestore(from: pack, completion: $0) }
        try expectedNew.write(to: state(destination))
        mustFail { try confirmRestore(live, stale.id) }
        precondition(!fm.fileExists(atPath: selector.path))
        try check(Data(contentsOf: state(destination)) == expectedNew)
        try expectedOld.write(to: state(destination))

        let staleBackup = try waitData { try live.prepareDataRestore(from: pack, completion: $0) }
        let fallback = state(destination).appendingPathExtension("bak")
        let originalFallback = try Data(contentsOf: fallback)
        try expectedNew.write(to: fallback)
        mustFail { try confirmRestore(live, staleBackup.id) }
        try check(Data(contentsOf: fallback) == expectedNew)
        try originalFallback.write(to: fallback)

        for cancel in [true, false] {
            let stage = try waitData { try live.prepareDataRestore(from: pack, completion: $0) }
            let entered = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            var outcome: Result<Void, Error>?
            let token = try live.commitDataRestore(stage.id, duringRevalidation: {
                entered.signal()
                precondition(release.wait(timeout: .now() + 10) == .success)
            }) { outcome = $0 }
            precondition(entered.wait(timeout: .now() + 10) == .success)
            if cancel {
                token.cancel()
            } else {
                live.openNewTab(urlString: "https://preimage.example/new-revision")
                live.flushSaveState()
            }
            let current = try Data(contentsOf: state(destination))
            release.signal()
            spin { outcome != nil }
            do {
                try outcome!.get()
                preconditionFailure("Restore unexpectedly selected a generation")
            } catch {
                if cancel { precondition(error is CancellationError) }
                else { precondition(error as? DataManagementError == .staleRestore) }
            }
            precondition(!fm.fileExists(atPath: selector.path) && !live.dataRestartRequired)
            try check(Data(contentsOf: state(destination)) == current)
        }

        let late = try waitData { try live.prepareDataRestore(from: pack, completion: $0) }
        mustFail {
            try confirmRestore(live, late.id, duringRevalidation: {
                var altered = mcv
                altered[12] ^= 1
                try! altered.write(to: file(late.root, asset, "asset"))
            })
        }
        precondition(!fm.fileExists(atPath: selector.path))

        let ready = try waitData { try live.prepareDataRestore(from: pack, completion: $0) }
        let latestOld = try Data(contentsOf: state(destination))
        try confirmRestore(live, ready.id)
        let pending = try Data(contentsOf: selector)
        precondition(pending.count == 69)
        try fm.removeItem(at: file(ready.root, asset, "asset"))
        let blocked = openAfterActivation(destination)
        precondition(blocked.recoveryRequired && blocked.tabs.isEmpty && blocked.vaultRows().isEmpty)
        blocked.flushSaveState()
        blocked.retryLoad()
        spin { !blocked.dataActivating }
        precondition(blocked.recoveryRequired)
        try check(Data(contentsOf: selector) == pending)
        try check(Data(contentsOf: state(destination)) == latestOld)
        try mcv.write(to: file(ready.root, asset, "asset"))
        blocked.retryLoad()
        spin { !blocked.dataActivating }
        precondition(!blocked.recoveryRequired && blocked.vaultRows().map(\.id) == [asset])
        let newTab = blocked.openNewTab(urlString: "https://activated.example/legitimate-write")
        blocked.flushSaveState()
        let regular = openAfterActivation(destination)
        precondition(!regular.recoveryRequired && regular.tab(withID: newTab.id) != nil)
        try check(Data(contentsOf: state(destination)) == latestOld)

        let oldAssetURL = file(ready.root, asset, "asset")
        let assetDrift = try waitData { try regular.prepareDataRestore(from: pack, completion: $0) }
        var damagedBytes = mcv
        damagedBytes[8] ^= 1
        try damagedBytes.write(to: oldAssetURL)
        let previousSelector = try Data(contentsOf: selector)
        mustFail { try confirmRestore(regular, assetDrift.id) }
        try check(Data(contentsOf: selector) == previousSelector)
        try check(Data(contentsOf: oldAssetURL) == damagedBytes)

        // A previously damaged, bounded Vault member is preserved as evidence.
        let salvage = try waitData { try regular.prepareDataRestore(from: pack, completion: $0) }
        precondition(salvage.damagedPreimage && !salvage.preimage.vaultVerified)
        try confirmRestore(regular, salvage.id)
        let recovered = openAfterActivation(destination)
        precondition(!recovered.recoveryRequired && recovered.vaultRows().map(\.id) == [asset])
        try check(Data(contentsOf: oldAssetURL) == damagedBytes)
        let browserOnly = try fresh(root, "independent-browser-disaster")
        let before = BrowserStore(documents: browserOnly)
        before.flushSaveState()
        before.openNewTab(urlString: "https://preimage.example/browser-only")
        before.flushSaveState()
        let corruptPrimary = Data("{".utf8)
        try corruptPrimary.write(to: state(browserOnly))
        let damaged = BrowserStore(documents: browserOnly)
        precondition(damaged.recoveryRequired && damaged.backupTabCount != nil)
        let rescued = try waitData { try damaged.prepareDataRestore(from: pack, completion: $0) }
        precondition(rescued.damagedPreimage && !rescued.preimage.browserVerified)
        try confirmRestore(damaged, rescued.id)
        let rescuedStore = openAfterActivation(browserOnly)
        precondition(!rescuedStore.recoveryRequired && rescuedStore.vaultRows().map(\.id) == [asset])
        try check(Data(contentsOf: state(browserOnly)) == corruptPrimary)
        print("P08 R01 staging mutations, preimage drift and damage, asynchronous cancellation/revision and sealed activation passed")
    }

    private static func dataHealth(in root: URL) throws {
        let directory = try fresh(root, "repair-health")
        let store = BrowserStore(documents: directory)
        store.flushSaveState()
        let original = try Data(contentsOf: state(directory))
        let healthy = try waitData(store.inspectData)
        precondition(healthy.browser == .verified && healthy.writer == .saved && healthy.pending == 0 && healthy.vaultProblem == nil)

        try Data("{".utf8).write(to: state(directory))
        let corrupt = try waitData(store.inspectData)
        precondition(corrupt.browser == .corrupt && corrupt.writer == .saved && corrupt.vaultProblem == nil)

        let other = try fresh(root, "repair-health-other")
        let different = BrowserStore(documents: other)
        different.openNewTab(urlString: "https://other.example/")
        different.flushSaveState()
        try Data(contentsOf: state(other)).write(to: state(directory))
        try check(waitData(store.inspectData).browser == .unexpected)

        var future = try JSONSerialization.jsonObject(with: original) as! [String: Any]
        future["tabMetadataVersion"] = 99
        try JSONSerialization.data(withJSONObject: future).write(to: state(directory))
        try check(waitData(store.inspectData).browser == .unsupported)
        try original.write(to: state(directory))

        store.openNewTab(urlString: a)
        let dirty = try waitData(store.inspectData)
        precondition(dirty.browser == .verified && dirty.writer == .unsaved && dirty.vaultProblem == nil)
        let fallback = state(directory).appendingPathExtension("bak")
        try fm.createDirectory(at: fallback, withIntermediateDirectories: false)
        store.flushSaveState()
        let failed = try waitData(store.inspectData)
        precondition(failed.browser == .verified && failed.writer == .failed && failed.vaultProblem == nil)
        try fm.removeItem(at: fallback)
        store.flushSaveState()

        let tab = store.activeTab!
        let item = capture()
        let intent = store.vaultIntent(job: item.id, tab: tab.id, source: item.source)!
        try wait { store.saveVault(intent, capture: item, jpeg: jpeg, completion: $0) }.get()
        let fileURL = file(directory, item.id, "asset")
        var bytes = try Data(contentsOf: fileURL)
        bytes[8] ^= 1
        try bytes.write(to: fileURL)
        let vaultCorrupt = try waitData(store.inspectData)
        precondition(vaultCorrupt.browser == .verified && vaultCorrupt.writer == .saved &&
                     vaultCorrupt.vaultProblem as? VaultError == .damaged)
        print("P08 R02 browser corruption/replacement/unsupported, unsaved state, save failure, corrupt Vault and healthy cases passed")
    }

    private static func historicalMigration(_ root: URL) throws {
        let temporary = try fresh(fm.temporaryDirectory, "minicc-history-" + UUID().uuidString)
        defer { try? fm.removeItem(at: temporary) }
        let input = try Data(contentsOf: state(root))
        let legacy = try JSONSerialization.jsonObject(with: input) as! NSDictionary
        let history = root.appendingPathComponent("seen_closed_hashes.json")
        let rawHistory = try Data(contentsOf: history)
        let fallback = try Data(contentsOf: state(root).appendingPathExtension("bak"))
        for scenario in ["direct", "interrupted", "corrupt", "missing"] {
            let dir = try fresh(temporary, scenario)
            if scenario != "missing" {
                try (scenario == "corrupt" ? Data([0]) : input).write(to: state(dir))
            }
            try fallback.write(to: state(dir).appendingPathExtension("bak"))
            try rawHistory.write(to: dir.appendingPathComponent(history.lastPathComponent))
            if scenario == "interrupted" {
                let child = try childProcess(["--kill-migration", dir.path])
                killAfter(dir.appendingPathComponent("encoding"), child: child)
                try check(Data(contentsOf: state(dir)) == input)
            }
            let store = BrowserStore(documents: dir)
            if scenario == "corrupt" || scenario == "missing" {
                precondition(store.recoveryRequired && store.backupTabCount != nil)
                store.restoreBackup()
            }
            precondition(!store.recoveryRequired)
            store.flushSaveState()
            let migrated = try Data(contentsOf: state(dir))
            let json = try JSONSerialization.jsonObject(with: migrated) as! NSDictionary
            let historicalValue = (scenario == "corrupt" || scenario == "missing")
                ? try JSONSerialization.jsonObject(with: fallback) as! NSDictionary : legacy
            for key in ["activeTabID", "checkedEntries", "bookmarks", "trackClosedHistory", "autoPiPOnFullscreen",
                        "showMediaFloatingButton", "searchEngine"] {
                precondition(NSDictionary(dictionary: [key: json[key]!]).isEqual(to: [key: historicalValue[key]!]))
            }
            let oldTabs = historicalValue["tabs"] as! [[String: Any]]
            let newTabs = json["tabs"] as! [[String: Any]]
            precondition(oldTabs.map { $0["id"] as! String } == newTabs.map { $0["id"] as! String })
            precondition(oldTabs.map { $0["groupRootID"] as? String } == newTabs.map { $0["groupRootID"] as? String })
            precondition(store.tagCatalog.map(\.name).contains("Historical group"))
            precondition((json["visitedHashes"] as! [String: Any]).count == 1)
            precondition(store.vaultRows().isEmpty)
            let reopened = BrowserStore(documents: dir)
            reopened.flushSaveState()
            try check(Data(contentsOf: state(dir)) == migrated)
            try check(Data(contentsOf: dir.appendingPathComponent(history.lastPathComponent)) == rawHistory)
            _ = try backup(reopened)
        }
        print("Exact 1.4.0.5 primary/fallback, migration SIGKILL/repeat, metadata and settings passed")
    }

    private static func ge011(in dir: URL) throws {
        // 1. VaultQuery.parseBytesRange edge cases (Task 3)
        precondition(VaultQuery.parseBytesRange(minMB: "", maxMB: "") == .init(range: nil, error: nil))
        precondition(VaultQuery.parseBytesRange(minMB: "   ", maxMB: "\n") == .init(range: nil, error: nil))
        precondition(VaultQuery.parseBytesRange(minMB: "1.5", maxMB: "100") == .init(range: 1_500_000...100_000_000, error: nil))
        precondition(VaultQuery.parseBytesRange(minMB: "1,5", maxMB: "2,5") == .init(range: 1_500_000...2_500_000, error: nil))
        precondition(VaultQuery.parseBytesRange(minMB: "0", maxMB: "") == .init(range: 0...32_000_000_000, error: nil))
        precondition(VaultQuery.parseBytesRange(minMB: "", maxMB: "0") == .init(range: 0...0, error: nil))
        precondition(VaultQuery.parseBytesRange(minMB: "0", maxMB: "0") == .init(range: 0...0, error: nil))
        for bad in [("-1", ""), ("", "-0.5"), ("50", "10"), ("1e308", ""), ("1e400", ""), ("inf", ""), ("-inf", ""), ("nan", ""), ("abc", ""), ("", "NaN")] {
            let parsed = VaultQuery.parseBytesRange(minMB: bad.0, maxMB: bad.1)
            precondition(parsed.range == nil && parsed.error != nil, "Expected invalid bytes range for \(bad)")
        }

        func saveFixtureResource(_ store: BrowserStore, _ tab: BrowserTab) throws {
            var result: Result<ResourceReference, BrowserStore.ResourceSaveError>?
            store.saveResource(store.resourceSaveIntent(for: tab.id)!) { result = $0 }
            spin { result != nil }
            _ = try result!.get()
        }

        // 2. Multi-tag AND / OR / zero tags using real persisted Shelf rows.
        let filterStore = BrowserStore(documents: try fresh(dir, "filter-fixtures"))
        _ = try filterStore.editOrganizer(.createTag("Alpha"), at: filterStore.organizerRevision)
        _ = try filterStore.editOrganizer(.createTag("Beta"), at: filterStore.organizerRevision)
        let tagA = filterStore.tagCatalog.first { $0.name == "Alpha" }!.id
        let tagB = filterStore.tagCatalog.first { $0.name == "Beta" }!.id
        func fixture(_ path: String, tags: [UUID]) throws -> BrowserStore.Shelf {
            let tab = filterStore.openNewTab(urlString: "https://example.com/" + path)
            try saveFixtureResource(filterStore, tab)
            let original = filterStore.shelves().first { $0.url == tab.exactResourceURL }!
            if !tags.isEmpty {
                try wait { filterStore.changeShelf(original, .annotate(ResourceMetadata(tagIDs: tags)), completion: $0) }.get()
            }
            return filterStore.shelves().first { $0.url == tab.exactResourceURL }!
        }
        let rowAB = try fixture("ab", tags: [tagA, tagB])
        let rowA = try fixture("a", tags: [tagA])
        let rowB = try fixture("b", tags: [tagB])
        let rowNone = try fixture("none", tags: [])
        let fixtures: [BrowserStore.Shelf] = [rowAB, rowA, rowB, rowNone]
        let tagNames = [tagA: "Alpha", tagB: "Beta"]
        let fixedSeed = UUID()

        var qDefault = VaultQuery(tags: [tagA, tagB], order: .random, seed: fixedSeed)
        precondition(qDefault.tagMatch == .all)
        precondition(Set(qDefault.evaluate(fixtures, names: tagNames).rows.map(\.id)) == Set([rowAB.id]))

        qDefault.tagMatch = .any
        precondition(Set(qDefault.evaluate(fixtures, names: tagNames).rows.map(\.id)) == Set([rowAB.id, rowA.id, rowB.id]))

        var qEmptyAll = VaultQuery(tags: [], tagMatch: .all, order: .random, seed: fixedSeed)
        let allIDs = qEmptyAll.evaluate(fixtures, names: tagNames).rows.map(\.id)
        precondition(Set(allIDs) == Set(fixtures.map(\.id)))
        qEmptyAll.tagMatch = .any
        precondition(qEmptyAll.evaluate(fixtures, names: tagNames).rows.map(\.id) == allIDs)

        // 3. Staged tag commit via .annotateWithNewTags (Task 4)
        let store = BrowserStore(documents: dir)
        let tab1 = store.openNewTab(urlString: "https://example.com/one")
        let tab2 = store.openChildTab(urlString: "https://example.com/two", from: tab1, activate: false, bypassDedup: true)
        _ = try store.editOrganizer(.createTag("SharedTag"), at: store.organizerRevision)
        let sharedID = store.tagCatalog[0].id
        try saveFixtureResource(store, tab1)
        try saveFixtureResource(store, tab2)
        let staleRow = store.shelves().first { $0.url == tab1.exactResourceURL }!
        try wait { store.changeShelf(staleRow, .annotate(ResourceMetadata(note: "current")), completion: $0) }.get()
        let shelf1 = store.shelves().first { $0.url == tab1.exactResourceURL }!
        let shelf2 = store.shelves().first { $0.url == tab2.exactResourceURL }!
        try wait { store.changeShelf(shelf2, .annotate(ResourceMetadata(tagIDs: [sharedID], note: "other")), completion: $0) }.get()

        // Old actual snapshot must fail after annotation changes its metadata.
        let baseMeta = ResourceMetadata(tagIDs: [sharedID], note: "keep-note", alternateNotes: shelf1.metadata.alternateNotes)
        let beforeCount = store.tagCatalog.count
        failure(.stale) {
            try wait { store.changeShelf(staleRow, .annotateWithNewTags(ResourceMetadata(note: "stale"), ["ShouldNotExist"]), completion: $0) }.get()
        }
        precondition(store.tagCatalog.count == beforeCount)

        // Valid commit with case-insensitive duplicates against catalog and staged list.
        try wait {
            store.changeShelf(shelf1, .annotateWithNewTags(baseMeta, ["sharedtag", "FreshTag", "freshtag"]), completion: $0)
        }.get()
        precondition(store.tagCatalog.count == beforeCount + 1)
        let freshID = store.tagCatalog.first { $0.name == "FreshTag" }!.id
        let updated1 = store.shelves().first { $0.url == tab1.exactResourceURL }!
        let updated2 = store.shelves().first { $0.url == tab2.exactResourceURL }!
        precondition(updated1.metadata.tagIDs == [sharedID, freshID])
        precondition(updated1.metadata.note == "keep-note")
        precondition(updated1.metadata.alternateNotes == shelf1.metadata.alternateNotes)
        precondition(updated2.metadata.tagIDs == [sharedID] && updated2.metadata.note == "other")

        store.flushSaveState()
        let reopened = BrowserStore(documents: dir)
        precondition(reopened.tagCatalog.count == beforeCount + 1)
        precondition(reopened.shelves().first { $0.url == tab1.exactResourceURL }?.metadata.tagIDs == [sharedID, freshID])
        print("GE-01.1 parseBytesRange, AND/OR tag filter, and atomic annotateWithNewTags passed")
    }
}
