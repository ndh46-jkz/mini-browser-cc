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
        let args = CommandLine.arguments
        if args.count == 4, args[1] == "--kill-child" {
            try killChild(in: URL(fileURLWithPath: args[2]), beforeCommit: args[3] == "before")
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
        try interruptions(in: root)
        try verifyTransient(in: fresh(root, "transient"))
        try corruption(in: root)
        try processKill(in: root)
        try scaling(in: root, fixture: fixture)
        print("Vault transaction, identity, migration, recovery, concealment and scaling passed")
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
        precondition(preimage["tabMetadataVersion"] as? Int == 4)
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
        let v4 = try Data(contentsOf: state(dir))
        let archived = dir.appendingPathComponent("MiniCC-before-native-vault/minibrowser_state.json")
        try check(BrowserStore(documents: archived.deletingLastPathComponent()).resourceReference(for: exact)?.id == resource?.id)
        let contents = String(decoding: v4, as: UTF8.self)
        precondition(!contents.contains(jpeg.base64EncodedString()))
        if let output {
            let destination = URL(fileURLWithPath: output, isDirectory: true)
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            try v3.write(to: destination.appendingPathComponent("v3.json"))
            try v4.write(to: destination.appendingPathComponent("v4.json"))
            try protectedBackup.write(to: destination.appendingPathComponent("v4.bak"))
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
        print("Vault exact provenance, v3→v4, mixed graph, metadata and asset-only delete passed")
        return v4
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
        try storage.stage(second, jpeg: jpeg)
        let third = capture(b)
        try storage.stage(third, jpeg: jpeg)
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

    private static func corruption(in root: URL) throws {
        let dir = try fresh(root, "corrupt")
        let store = BrowserStore(documents: dir)
        let tab = store.openNewTab(urlString: a)
        store.flushSaveState()
        let item = capture()
        let storage = VaultStorage(documents: dir)
        let encoded = try VaultContainer.encode(item, jpeg: jpeg)
        try check(VaultContainer.decode(encoded, id: item.id).1 == jpeg)
        failure(.invalid) { try VaultContainer.encode(capture(width: 4096, height: 4096), jpeg: jpeg) }
        failure(.invalid) { try VaultContainer.encode(capture(data: Data(count: 1_500_001)), jpeg: Data(count: 1_500_001)) }
        failure(.invalid) { try VaultContainer.encode(item, jpeg: jpeg.dropLast()) }
        failure(.damaged) { try VaultContainer.decode(encoded.dropLast(), id: item.id) }
        failure(.damaged) { try VaultContainer.decode(encoded, id: UUID()) }
        var broken = encoded
        broken[broken.count - 5] ^= 1
        failure(.damaged) { try VaultContainer.decode(broken, id: item.id) }
        broken = encoded
        broken[3] = 2
        failure(.unsupported) { try VaultContainer.decode(broken, id: item.id) }

        let vaultRoot = dir.appendingPathComponent(VaultStorage.directoryName)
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
        for bytes in [Data("broken snapshot".utf8), Data("{\"tabMetadataVersion\":99}".utf8)] {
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
        for boundary in ["before", "after"] {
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
                return boundary == "before" ||
                    (try? String(contentsOf: state(dir), encoding: .utf8))?.contains(id.uuidString) == true
            }
            precondition(kill(child.processIdentifier, SIGKILL) == 0)
            child.waitUntilExit()
            precondition(child.terminationReason == .uncaughtSignal)
            let loaded = BrowserStore(documents: dir)
            precondition(loaded.vaultRows().count == (boundary == "before" ? 0 : 1))
            try wait(loaded.recoverVault).get()
            try wait(loaded.recoverVault).get()
            precondition(loaded.vaultRows().map(\.id) == [id])
        }
        let dir = try fresh(root, "limited-stage")
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", #"trap '' XFSZ; ulimit -f 1; exec "$1" --limited-stage "$2""#, "vault-test", executable.path, dir.path]
        try child.run()
        child.waitUntilExit()
        precondition(child.terminationStatus == 0)
        print("Vault subprocess SIGKILL before and after catalog replacement; partial staging via OS write limit passed")
    }

    private static func killChild(in dir: URL, beforeCommit: Bool) throws {
        let encoderEntered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let store = BrowserStore(documents: dir, beforeVaultEncoding: {
            try Data([1]).write(to: dir.appendingPathComponent("encoding"))
            encoderEntered.signal()
            resume.wait()
        })
        let tab = store.openNewTab(urlString: a)
        store.flushSaveState()
        let item = capture(id: UUID(uuidString: "f89198cf-d479-4bb2-928b-51f84aa0ce2e")!)
        let intent = store.vaultIntent(job: item.id, tab: tab.id, source: item.source)!
        store.saveVault(intent, capture: item, jpeg: jpeg) { _ in preconditionFailure("Early UI acknowledgment") }
        var entered = false
        spin {
            if !entered { entered = encoderEntered.wait(timeout: .now()) == .success }
            return entered
        }
        if !beforeCommit { resume.signal() }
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
            print("Vault catalog \(tabs) tabs / \(assets) assets / \(bytes.count) B restore \(restore) ms, 10 projections \(lists) ms, write \(ms(write)) ms")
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
