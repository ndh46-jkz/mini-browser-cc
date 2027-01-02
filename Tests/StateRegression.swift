import Foundation
import CryptoKit
#if canImport(Combine)
import Combine
#endif

@main
struct StateRegression {
    static func main() throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: dir) }
        if CommandLine.arguments.contains("--diagnostics-benchmark") {
            try benchmarkDiagnostics(in: dir)
            return
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--catalog-fixtures" {
            try verifySparseCatalog(in: dir, exportTo: URL(fileURLWithPath: CommandLine.arguments[2]))
            return
        }
        if CommandLine.arguments.contains("--resource-catalog") {
            try verifySparseCatalog(in: dir)
            return
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--resource-fixtures" {
            try verifyResourceIdentity(in: dir, exportTo: URL(fileURLWithPath: CommandLine.arguments[2]))
            return
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--ea-fixture" {
            try verifyOrganizer(in: dir, fixture: URL(fileURLWithPath: CommandLine.arguments[2]))
            return
        }
        try verifyResourceIdentity(in: dir)
        if CommandLine.arguments.contains("--resource-identity") { return }
        try verifySparseCatalog(in: dir)
        try verifyOrganizer(in: dir)
        try verifyIncrementalIndexes(in: dir)
        try benchmarkOrganizer(in: dir)
        let main = dir.appendingPathComponent("minibrowser_state.json")
        let backup = main.appendingPathExtension("bak")
        func read(_ url: URL) throws -> Data { try Data(contentsOf: url) }
        func check(_ condition: @autoclosure () throws -> Bool, line: UInt = #line) throws {
            if try !condition() { fatalError("State regression at line \(line)") }
        }

        let store = BrowserStore(documents: dir)
        try check(!store.recoveryRequired && store.tabs.count == 1 && !store.bookmarks.isEmpty)
        let parent = BrowserTab(urlString: "https://example.org/a", title: "A", groupTag: "A")
        let child = BrowserTab(urlString: "https://example.org/b", title: "B", groupRootID: parent.id, groupTag: "B")
        store.replaceTabs([parent, child])
        store.selectTab(child.id)
        store.bookmarks = []
        store.checkedEntries = [CheckedEntry(normalizedURL: "test", displayURL: "test", note: "note")]
        store.flushSaveState()
        let first = try read(main)
        let loaded = BrowserStore(documents: dir)
        try check(loaded.tabs == store.tabs && loaded.bookmarks.isEmpty && loaded.checkedEntries == store.checkedEntries)
        try check(loaded.activeTabID == child.id)
        loaded.updateMetadata(tabID: parent.id, url: parent.urlString, title: "updated")
        loaded.saveState()
        loaded.flushSaveState()
        loaded.flushSaveState()
        try check(read(backup) == first)
        let second = try read(main)

        var legacy = try JSONSerialization.jsonObject(with: first) as! [String: Any]
        legacy = legacy.filter { ["tabs", "checkedEntries", "adBlockMode"].contains($0.key) }
        try JSONSerialization.data(withJSONObject: legacy).write(to: main)
        let old = BrowserStore(documents: dir)
        try check(!old.recoveryRequired && old.activeTabID == parent.id && !old.bookmarks.isEmpty)

        let tabs = legacy["tabs"] as! [[String: Any]]
        var cycle = tabs
        cycle[0]["groupRootID"] = child.id.uuidString
        var invalid = [Data("{".utf8)]
        for value in [cycle, [tabs[0], tabs[0]], [tabs[1]], []] {
            var object = legacy
            object["tabs"] = value
            invalid.append(try JSONSerialization.data(withJSONObject: object))
        }
        legacy["activeTabID"] = UUID().uuidString
        invalid.append(try JSONSerialization.data(withJSONObject: legacy))
        for bytes in invalid {
            try bytes.write(to: main)
            let blocked = BrowserStore(documents: dir)
            try check(blocked.recoveryRequired && blocked.backupTabCount == 2)
            blocked.saveState()
            blocked.flushSaveState()
            try check(read(main) == bytes && read(backup) == first)
        }
        let recovery = BrowserStore(documents: dir)
        recovery.restoreBackup()
        try check(!recovery.recoveryRequired && recovery.tabs == store.tabs)
        let archive = try files.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first { $0.lastPathComponent.contains(".damaged-") }!
        try check(read(archive) == invalid.last!)
        try files.removeItem(at: main)
        let missing = BrowserStore(documents: dir)
        try check(missing.recoveryRequired)
        missing.restoreBackup()
        try check(read(main) == first)
        try second.write(to: main)
        missing.flushSaveState()
        try check(read(main) == second && read(backup) == first)
        try files.removeItem(at: backup)
        try files.createDirectory(at: backup, withIntermediateDirectories: false)
        let retry = BrowserStore(documents: dir)
        retry.updateMetadata(tabID: parent.id, url: parent.urlString, title: "retry")
        retry.flushSaveState()
        try check(read(main) == second)
        try files.removeItem(at: backup)
        retry.flushSaveState()
        try check(read(backup) == second)
        retry.clearAllData()
        retry.flushSaveState()
        retry.flushSaveState()
        try check(retry.tabs.count == 1 && retry.checkedEntries.isEmpty)
        try read(main.appendingPathExtension("before-clear")).write(to: main)
        let restored = BrowserStore(documents: dir)
        try check(restored.tabs.count == 2 && restored.tabs[0].title == "retry")
        try check(restored.checkedEntries == store.checkedEntries)
        var large: [BrowserTab] = []
        for index in 0..<400 {
            let root = BrowserTab(urlString: "https://example.org/root/\(index)", title: "Root", groupTag: "root")
            let leaf = BrowserTab(urlString: "https://example.org/child/\(index)", title: "Child", groupRootID: root.id, groupTag: "child")
            large.append(contentsOf: [root, leaf])
        }
        restored.replaceTabs(large)
        restored.selectTab(large.last?.id)
        restored.bookmarks = [BookmarkItem(title: "Example", urlString: "https://example.org")]
        restored.autoPiPOnFullscreen = true
        restored.flushSaveState()
        let reopened = BrowserStore(documents: dir)
        try check(reopened.tabs == restored.tabs && reopened.bookmarks == restored.bookmarks)
        try check(reopened.checkedEntries == restored.checkedEntries && reopened.autoPiPOnFullscreen)
        // Rollback from a separately copied snapshot must not inherit the
        // source container's backup, recovery state, or pending close journal.
        let rollback = dir.appendingPathComponent("rollback")
        try files.createDirectory(at: rollback, withIntermediateDirectories: false)
        let copy = rollback.appendingPathComponent(main.lastPathComponent)
        try files.copyItem(at: main, to: copy)
        let rollbackStore = BrowserStore(documents: rollback)
        try check(!rollbackStore.recoveryRequired && rollbackStore.activeTabID == reopened.activeTabID)
        try check(rollbackStore.tabs == reopened.tabs && rollbackStore.pendingDeletedIDs.isEmpty)
        try check(rollbackStore.bookmarks == reopened.bookmarks && rollbackStore.checkedEntries == reopened.checkedEntries)
        try check(rollbackStore.autoPiPOnFullscreen && read(copy) == read(main))
        if CommandLine.arguments.count == 2 {
            try files.copyItem(at: main, to: URL(fileURLWithPath: CommandLine.arguments[1]))
        }
        for count in [800, 2_000, 5_000] {
            let persistence = dir.appendingPathComponent("persistence-\(count)")
            try files.createDirectory(at: persistence, withIntermediateDirectories: false)
            try verifyPersistence(in: persistence, tabCount: count)
        }
        for size in [800, 1_400, 2_000, 5_000] {
            let directory = dir.appendingPathComponent("presentation-\(size)")
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            try verifyTabPresentation(in: directory, size: size)
        }
        try verifyNativeHome(in: dir.appendingPathComponent("native-home"))
        try verifyToolbarRouting(in: dir.appendingPathComponent("toolbar"))
        let dedupDirectory = dir.appendingPathComponent("dedup")
        try files.createDirectory(at: dedupDirectory, withIntermediateDirectories: false)
        try verifyDeduplication(in: dedupDirectory)
        let closeDirectory = dir.appendingPathComponent("close")
        try files.createDirectory(at: closeDirectory, withIntermediateDirectories: false)
        try verifyTabClose(in: closeDirectory)
        let indexDirectory = dir.appendingPathComponent("index")
        try files.createDirectory(at: indexDirectory, withIntermediateDirectories: false)
        verifyTabIndex(in: indexDirectory)
        let smartBackDirectory = dir.appendingPathComponent("smart-back")
        try files.createDirectory(at: smartBackDirectory, withIntermediateDirectories: false)
        let smartBack = BrowserStore(documents: smartBackDirectory)
        let mother = smartBack.activeTab!
        let newChild = smartBack.openChildTab(urlString: "https://example.org/child", from: mother)
        precondition(smartBack.isNewChild(newChild.id))
        precondition(smartBack.smartBackParent(for: newChild) == mother.id)
        precondition(smartBack.consumeNewChild(newChild.id))
        precondition(!smartBack.consumeNewChild(newChild.id))
        let standalone = smartBack.openNewTab(urlString: "https://example.org/adopted")
        let adopted = smartBack.adoptStandaloneTab(standalone, into: mother.id)!
        precondition(adopted.wasAdopted == true && !smartBack.isNewChild(adopted.id))
        precondition(smartBack.smartBackParent(for: adopted) == mother.id)
        let backgroundChild = smartBack.openChildTab(urlString: "https://example.org/background", from: mother, activate: false)
        smartBack.flushSaveState()
        let restoredChildStore = BrowserStore(documents: smartBackDirectory)
        precondition(!restoredChildStore.isNewChild(backgroundChild.id))
        precondition(restoredChildStore.smartBackParent(for: backgroundChild) == mother.id)
        precondition(restoredChildStore.tab(withID: adopted.id)?.wasAdopted == true)
        precondition(!restoredChildStore.isNewChild(newChild.id))
        restoredChildStore.replaceTabs(restoredChildStore.tabs.filter { $0.id != mother.id })
        precondition(restoredChildStore.smartBackParent(for: backgroundChild) == nil)
        let contentDirectory = dir.appendingPathComponent("content-status")
        try files.createDirectory(at: contentDirectory, withIntermediateDirectories: false)
        try verifyContentAndTransient(in: contentDirectory)
        let feedbackDirectory = dir.appendingPathComponent("feedback-lifecycle")
        try files.createDirectory(at: feedbackDirectory, withIntermediateDirectories: false)
        try verifyFeedbackLifecycle(in: feedbackDirectory)
        print("State regression passed")
    }

    private static func verifyContentAndTransient(in dir: URL) throws {
        let diagnostics = Diagnostics(directory: nil)
        let files = FileManager.default
        let state = dir.appendingPathComponent("minibrowser_state.json")
        let sidecar = dir.appendingPathComponent("seen_closed_hashes.json")
        let primary = BrowserTab(urlString: "https://example.test/checked", title: "Checked")
        let old = BrowserTab(urlString: "https://example.test/old", title: "Old")
        let normal = BrowserTab(urlString: primary.urlString, title: "Existing")
        let other = BrowserTab(urlString: "https://example.test/other", title: "Other")
        func hash(_ key: String) -> String {
            SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        }
        let overlap = hash(primary.normalizedKey)
        let oldHash = hash(old.normalizedKey)
        let legacyDate = Date(timeIntervalSinceReferenceDate: floor(Date().timeIntervalSinceReferenceDate - 10))
        let legacy = try JSONEncoder().encode([overlap: legacyDate, oldHash: legacyDate])
        try legacy.write(to: sidecar)
        let seed = BrowserStore(documents: dir, diagnostics: diagnostics)
        seed.replaceTabs([normal, other])
        seed.selectTab(other.id)
        seed.checkedEntries = [CheckedEntry(normalizedURL: primary.normalizedKey,
                                            displayURL: primary.urlString, note: "Legacy", checkedAt: nil)]
        seed.flushSaveState()
        var payload = try JSONSerialization.jsonObject(with: Data(contentsOf: state)) as! [String: Any]
        payload["visitedHashes"] = nil
        payload["blockCheckedContent"] = nil
        let oldSnapshot = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        try oldSnapshot.write(to: state)
        let store = BrowserStore(documents: dir, diagnostics: diagnostics)
        precondition(store.tabs.map(\.id) == [normal.id, other.id] && store.activeTabID == other.id)
        precondition(!store.trackClosedHistory && !store.blockCheckedContent)
        precondition(store.checkedEntries.only?.checkedAt == nil)
        precondition(store.recordedVisitedCount == 1 && store.closedDate(for: old.urlString) == nil)
        store.flushSaveState()
        let backup = try Data(contentsOf: state.appendingPathExtension("before-content-status"))
        let sidecarReadback = try Data(contentsOf: sidecar)
        precondition(backup == oldSnapshot && sidecarReadback == legacy)
        let reopened = BrowserStore(documents: dir, diagnostics: diagnostics)
        precondition(reopened.recordedVisitedCount == store.recordedVisitedCount)
        precondition(reopened.checkedEntries == store.checkedEntries)

        let list = store.tabListSnapshot()
        let revision = store.tabListChanges.revision
        let legacyChecked = store.checkedEntries[0]
        store.deleteCheckedEntry(legacyChecked.id)
        store.showOpenedToast(tabID: other.id, label: "Informational")
        precondition(store.contentFeedback.undoDepth == 1)
        precondition(store.tabListChanges.revision == revision && store.tabListSnapshot() === list)
        precondition(store.undoLastAction() && store.checkedEntries == [legacyChecked])
        precondition(store.closedDate(for: primary.urlString) == nil)

        store.trackClosedHistory = true
        store.replaceTabs([normal, old, other])
        let savedSelection = store.activeTabID
        precondition(store.requestTabClose(old.id, checkedURL: old.urlString, undoable: true) == nil)
        precondition(store.tab(withID: old.id) == nil)
        precondition(store.checkedEntry(for: old.urlString) != nil && store.recordedVisitedCount == 0)
        store.flushSaveState()
        let committed = BrowserStore(documents: dir, diagnostics: diagnostics)
        precondition(committed.tab(withID: old.id) == nil && committed.checkedEntry(for: old.urlString) != nil)
        precondition(committed.recordedVisitedCount == 0 && committed.contentFeedback.undoDepth == 0)
        precondition(store.undoLastAction())
        precondition(store.tabs.map(\.id) == [normal.id, old.id, other.id])
        precondition(store.closedDate(for: old.urlString) == legacyDate && store.checkedEntry(for: old.urlString) == nil)
        precondition(store.activeTabID == savedSelection)

        _ = store.requestTabClose(normal.id, checkedURL: normal.urlString, undoable: true)
        precondition(store.undoLastAction() && store.checkedEntries == [legacyChecked])
        _ = store.requestTabClose(old.id, checkedURL: old.urlString, undoable: true)
        let checkedID = store.checkedEntry(for: old.urlString)!.id
        store.updateCheckedNote(entryID: checkedID, note: "New edit")
        precondition(!store.undoLastAction() && store.contentFeedback.undoWasStale)
        precondition(store.tab(withID: old.id) == nil && store.checkedEntry(for: old.urlString)?.note == "New edit")

        let child1 = BrowserTab(urlString: "https://example.test/one", title: "One", groupRootID: other.id)
        let child2 = BrowserTab(urlString: "https://example.test/two", title: "Two", groupRootID: other.id)
        store.replaceTabs([normal, child1, other, child2])
        store.selectTab(other.id)
        let graph = store.tabs
        let branch = store.requestTabClose(other.id, undoable: true)!
        precondition(store.confirmTabClose(branch, choice: .branch))
        precondition(store.tabs.map(\.id) == [normal.id] && store.contentFeedback.undoDepth == 1)
        precondition(store.undoLastAction() && store.activeTabID == other.id)
        precondition(store.tabs.map(\.id) == graph.map(\.id) && store.childTabs(of: other.id).count == 2)
        let promotion = store.requestTabClose(other.id, undoable: true)!
        precondition(store.confirmTabClose(promotion, choice: .promote))
        precondition(store.undoLastAction())
        precondition(store.childTabs(of: other.id).map(\.id) == [child1.id, child2.id])
        store.flushSaveState()

        store.blockCheckedContent = true
        precondition(store.interceptCheckedOpen(primary.urlString))
        let prompt = store.checkedOpenPrompt!
        precondition(store.openTransient(prompt))
        let session = store.transientSession!
        precondition(session.tab.id != normal.id && store.presentedTabID == session.tab.id)
        precondition(store.tab(withID: session.tab.id) == nil && store.tab(withID: normal.id)?.title == "Existing")
        precondition(!store.openTransient(prompt))
        store.flushSaveState()
        let restored = BrowserStore(documents: dir, diagnostics: diagnostics)
        precondition(restored.transientSession == nil && restored.activeTabID == other.id)
        precondition(restored.blockCheckedContent && restored.checkedEntry(for: primary.urlString) == legacyChecked)
        let destination = URL(string: "https://example.test/destination")!
        precondition(TransientNavigationIntent(session: session, destination: destination, mainFrame: false,
                                               differentDocument: true, explicit: true) == nil)
        precondition(TransientNavigationIntent(session: session, destination: destination, mainFrame: true,
                                               differentDocument: true, explicit: false) == nil)
        precondition(TransientNavigationIntent(session: session, destination: URL(string: primary.urlString)!, mainFrame: true,
                                               differentDocument: true, explicit: true) == nil)
        precondition(TransientNavigationIntent(session: session, destination: destination, mainFrame: true,
                                               differentDocument: false, explicit: true) == nil)
        let intent = TransientNavigationIntent(session: session, destination: destination, mainFrame: true,
                                               differentDocument: true, explicit: true)!
        precondition(!intent.accepts(finalURL: destination, httpStatus: 200, redirected: true))
        precondition(!intent.accepts(finalURL: destination, httpStatus: 404, redirected: false))
        precondition(!intent.accepts(finalURL: nil, httpStatus: nil, redirected: false))
        precondition(intent.accepts(finalURL: destination, httpStatus: 200, redirected: false))
        precondition(!store.promoteTransient(session.id, tabID: session.tab.id, url: old.urlString, title: "Checked B"))
        precondition(store.interceptCheckedOpen(old.urlString) && !store.openTransient(store.checkedOpenPrompt!))
        store.dismissCheckedOpenPrompt(store.checkedOpenPrompt!.id)
        precondition(store.selectTab(other.id))
        precondition(!store.cleanTransient(session.id, pipTabID: session.tab.id, authTabID: nil))
        precondition(!store.cleanTransient(session.id, pipTabID: nil, authTabID: session.tab.id))
        precondition(!store.cleanTransient(UUID(), pipTabID: nil, authTabID: nil))
        precondition(store.interceptCheckedOpen(primary.urlString) && store.openTransient(store.checkedOpenPrompt!))
        precondition(!store.cleanTransient(session.id, pipTabID: nil, authTabID: nil))
        precondition(store.promoteTransient(session.id, tabID: session.tab.id, url: destination.absoluteString, title: "Promoted"))
        precondition(store.transientSession == nil && store.presentedTabID == session.tab.id)
        precondition(store.tab(withID: session.tab.id)?.groupRootID == nil)
        precondition(!store.cleanTransient(session.id, pipTabID: nil, authTabID: nil))
        precondition(store.checkedEntry(for: primary.urlString) == legacyChecked)
        precondition(store.interceptCheckedOpen(primary.urlString) && store.openTransient(store.checkedOpenPrompt!))
        let secondSession = store.transientSession!
        precondition(store.selectTab(other.id))
        precondition(store.cleanTransient(secondSession.id, pipTabID: nil, authTabID: nil))
        precondition(store.tab(withID: normal.id)?.urlString == primary.urlString)

        var large = (0..<2_500).map { index in
            CheckedEntry(normalizedURL: "https://example.test/item/\(index)",
                         displayURL: "https://example.test/item/\(index)", note: "")
        }
        large.append(legacyChecked)
        store.checkedEntries = large
        let initial = store.tabListSnapshot()
        store.deleteCheckedEntry(large[2_000].id)
        precondition(store.undoLastAction() && store.checkedEntries == large)
        precondition(store.tabListSnapshot() === initial)

        let manyVisited = dir.appendingPathComponent("visited-stress")
        try files.createDirectory(at: manyVisited, withIntermediateDirectories: false)
        let hashed = Dictionary(uniqueKeysWithValues: (0..<2_000).map { index in
            (String(format: "%016x", index), legacyDate.addingTimeInterval(Double(-index)))
        })
        try JSONEncoder().encode(hashed).write(to: manyVisited.appendingPathComponent(sidecar.lastPathComponent))
        let historyStore = BrowserStore(documents: manyVisited, diagnostics: diagnostics)
        precondition(historyStore.recordedVisitedCount == 2_000)
        let historySnapshot = historyStore.tabListSnapshot()
        historyStore.clearClosedHistory()
        precondition(historyStore.recordedVisitedCount == 0)
        historyStore.flushSaveState()
        precondition(BrowserStore(documents: manyVisited, diagnostics: diagnostics).recordedVisitedCount == 0)
        precondition(historyStore.tabListSnapshot() === historySnapshot)

        let corrupt = dir.appendingPathComponent("corrupt")
        try files.createDirectory(at: corrupt, withIntermediateDirectories: false)
        let corruptSidecar = corrupt.appendingPathComponent(sidecar.lastPathComponent)
        let bad = Data("invalid legacy JSON".utf8)
        try bad.write(to: corruptSidecar)
        let safe = BrowserStore(documents: corrupt, diagnostics: diagnostics)
        precondition(safe.closedHistoryReadFailed && !safe.recoveryRequired && safe.tabs.count == 1)
        safe.flushSaveState()
        let retained = try Data(contentsOf: corruptSidecar)
        precondition(retained == bad)
    }

    private static func verifyFeedbackLifecycle(in dir: URL) throws {
        let store = BrowserStore(documents: dir, diagnostics: Diagnostics(directory: nil))
        let a = BrowserTab(urlString: "https://example.test/a", title: "A")
        let b = BrowserTab(urlString: "https://example.test/b", title: "B")
        let child = BrowserTab(urlString: "https://example.test/child", title: "Child", groupRootID: b.id)
        store.replaceTabs([a, b, child])
        store.selectTab(a.id)
        var released: [UUID] = []
        store.onTabClosed = { released.append($0) }
        let now = ProcessInfo.processInfo.systemUptime

        _ = store.requestTabClose(a.id, undoable: true)
        let first = store.contentFeedback.actionID!
        store.presentUndoFeedback(first, on: .browser, at: now)
        precondition(store.undoLastAction(id: first, on: .browser, at: now + 2.99))
        precondition(store.activeTabID == a.id && released == [a.id])
        precondition(store.takeRestoredPage(for: child.id, url: child.urlString) == nil)
        precondition(store.takeRestoredPage(for: a.id, url: a.urlString)?.matches(tabID: a.id, url: a.urlString) == true)
        precondition(store.takeRestoredPage(for: a.id, url: a.urlString) == nil)

        _ = store.requestTabClose(a.id, undoable: true)
        let expired = store.contentFeedback.actionID!
        store.presentUndoFeedback(expired, on: .browser, at: now)
        _ = store.selectTab(b.id)
        let branch = store.requestTabClose(b.id, undoable: true)!
        precondition(store.confirmTabClose(branch, choice: .branch))
        let recent = store.contentFeedback.actionID!
        store.presentUndoFeedback(recent, on: .browser, at: now + 2)
        store.expireUndoFeedback(expired, at: now + 3)
        precondition(store.contentFeedback.undoDepth == 1 && store.contentFeedback.actionID == recent)
        precondition(!store.undoLastAction(id: expired, on: .browser, at: now + 3))
        store.dismissUndoFeedback(expired, on: .browser)
        precondition(store.undoLastAction(id: recent, on: .browser, at: now + 4))
        precondition(Set(store.tabs.map(\.id)) == [b.id, child.id] && store.childTabs(of: b.id).count == 1)
        precondition(store.takeRestoredPage(for: child.id, url: child.urlString) == nil)
        precondition(store.takeRestoredPage(for: b.id, url: "https://example.test/other") == nil)
        precondition(store.takeRestoredPage(for: b.id, url: b.urlString) == nil)

        _ = store.requestTabClose(child.id, undoable: true)
        let dismissed = store.contentFeedback.actionID!
        store.presentUndoFeedback(dismissed, on: .browser, at: now)
        store.dismissUndoFeedback(dismissed, on: .browser)
        precondition(store.contentFeedback.actionID == nil && !store.undoLastAction(id: dismissed, on: .browser, at: now))
        precondition(store.tab(withID: child.id) == nil)
        _ = store.requestTabClose(b.id, undoable: true)
        let timeout = store.contentFeedback.actionID!
        store.presentUndoFeedback(timeout, on: .browser, at: now)
        precondition(!store.undoLastAction(id: timeout, on: .browser, at: now + 3))
        precondition(store.contentFeedback.actionID == nil && store.tab(withID: b.id) == nil)

        for exit in ["Xong", "Selection", "Interactive dismissal"] {
            let sheet = FeedbackSurfaceID.tabs(UUID())
            store.setFeedbackSurface(sheet)
            store.replaceTabs([a, b, child])
            store.selectTab(a.id)
            _ = store.requestTabClose(a.id, undoable: true)
            let older = store.contentFeedback.actionID!
            precondition(store.animatesUndoRowInsertion(older))
            let request = store.requestTabClose(b.id, undoable: true)!
            precondition(store.confirmTabClose(request, choice: .branch))
            let latest = store.contentFeedback.actionID!
            store.presentUndoFeedback(latest, on: sheet, at: now)
            precondition(!store.animatesUndoRowInsertion(latest))
            precondition(store.undoLastAction(id: latest, on: sheet, at: now + 300), exit)
            precondition(store.contentFeedback.actionID == older && store.contentFeedback.undoDepth == 1)
            if exit == "Selection" { _ = store.selectTab(b.id) }
            store.endFeedbackSurface(sheet)
            precondition(!store.undoLastAction(id: older, on: sheet, at: now + 301))
            precondition(store.contentFeedback.surface == .browser && store.contentFeedback.actionID == nil)
            let reopened = FeedbackSurfaceID.tabs(UUID())
            store.setFeedbackSurface(reopened)
            store.endFeedbackSurface(sheet)
            precondition(store.contentFeedback.surface == reopened && store.contentFeedback.actionID == nil)
            store.endFeedbackSurface(reopened)
        }

        let sheet = FeedbackSurfaceID.tabs(UUID())
        store.setFeedbackSurface(sheet)
        store.replaceTabs([a, b])
        _ = store.requestTabClose(a.id, undoable: true)
        let older = store.contentFeedback.actionID!
        _ = store.requestTabClose(b.id, checkedURL: b.urlString, undoable: true)
        let stale = store.contentFeedback.actionID!
        store.updateCheckedNote(entryID: store.checkedEntry(for: b.urlString)!.id, note: "changed")
        precondition(!store.canOfferUndo(stale, on: sheet))
        store.presentUndoFeedback(stale, on: sheet, at: now)
        precondition(store.contentFeedback.actionID == older)
        precondition(store.undoLastAction(id: older, on: sheet, at: now + 9))
        precondition(store.tab(withID: b.id) == nil)
        store.endFeedbackSurface(sheet)

        store.checkedEntries = []
        store.trackClosedHistory = true
        store.recordClosedTabs([a])
        let equivalent = "http://www.example.test/a"
        precondition(store.closedDate(for: equivalent) != nil)
        precondition(store.closedDate(for: equivalent, now: Date().addingTimeInterval(91 * 24 * 3600)) == nil)
        store.showDuplicateToast(for: a)
        precondition(store.showSeenToastIfNeeded(for: equivalent) && store.activeDuplicateToast == nil)
        precondition(store.activeSeenToast?.title == "Đã mở")
        _ = store.openNewTab(urlString: equivalent)
        precondition(store.activeSeenToast?.title == "Đã mở" && store.activeDuplicateToast == nil)
        store.trackClosedHistory = false
        precondition(!store.showSeenToastIfNeeded(for: equivalent) && store.activeSeenToast == nil)
        precondition(store.recordedVisitedCount > 0)
        store.trackClosedHistory = true
        _ = store.requestTabClose(a.id, checkedURL: a.urlString, undoable: true)
        precondition(store.showSeenToastIfNeeded(for: equivalent) && store.activeSeenToast?.isChecked == true)
        precondition(store.undoLastAction() && store.checkedEntry(for: a.urlString) == nil)
        precondition(store.closedDate(for: equivalent) != nil)
        store.flushSaveState()
        let reopened = BrowserStore(documents: dir, diagnostics: Diagnostics(directory: nil))
        precondition(reopened.contentFeedback.actionID == nil && reopened.closedDate(for: equivalent) != nil)
    }

    private static func verifyToolbarRouting(in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let store = BrowserStore(documents: directory, diagnostics: Diagnostics(directory: nil))
        let first = BrowserTab(urlString: "https://example.org/first", title: "First")
        let second = BrowserTab(urlString: "https://example.org/second", title: "Second")
        store.replaceTabs([first, second])
        store.selectTab(first.id)
        store.flushSaveState()
        let stateURL = directory.appendingPathComponent("minibrowser_state.json")
        let saved = try Data(contentsOf: stateURL)
        let revision = store.tabListChanges.revision
        let document = UUID()
        let selection = UUID()
        func context(tab: BrowserTab, documentID: UUID? = document, selectionID: UUID = selection,
                     homeID: UUID? = nil, isTemporary: Bool = false, location: String? = nil) -> ToolbarContext {
            ToolbarContext(tabID: tab.id, homeID: homeID, documentID: documentID, selectionID: selectionID,
                           isHome: homeID != nil, isTemporary: isTemporary, location: location ?? tab.urlString)
        }
        let original = context(tab: first)

        var hits = 0
        var press = ToolbarLongPress()
        for iteration in 1...20 {
            press.begin { hits += 1 }
            press.finish(inside: true)?()
            press.finish(inside: true)?()
            precondition(hits == iteration)
            press.begin { hits += 100 }
            press.cancel()
            press.finish(inside: true)?()
            press.begin { hits += 100 }
            press.finish(inside: false)?()
            precondition(hits == iteration)
        }

        precondition(original.permits(original, in: store))
        precondition(!original.permits(context(tab: first, documentID: UUID()), in: store))
        precondition(!original.permits(context(tab: first, selectionID: UUID()), in: store))
        precondition(!original.permits(context(tab: first, location: first.urlString + "#changed"), in: store))
        precondition(!original.permits(context(tab: first, isTemporary: true), in: store))
        let home = context(tab: first, homeID: UUID())
        precondition(home.permits(home, in: store))
        precondition(!home.permits(context(tab: first, homeID: UUID()), in: store))
        precondition(!original.permits(home, in: store))
        precondition(store.tabListChanges.revision == revision)
        store.flushSaveState()
        let unchanged = try Data(contentsOf: stateURL)
        precondition(unchanged == saved)

        store.selectTab(second.id)
        precondition(!original.permits(context(tab: second), in: store))
        precondition(!original.permits(original, in: store))
        _ = store.requestTabClose(first.id, undoable: true)
        precondition(!original.permits(original, in: store))
        precondition(store.tabs.map(\.id) == [second.id])
        precondition(store.undoLastAction() && store.tabs.map(\.id) == [first.id, second.id])
    }

    private static func verifyNativeHome(in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let store = BrowserStore(documents: directory, diagnostics: Diagnostics(directory: nil))
        let parent = BrowserTab(urlString: "https://example.org/parent", title: "Mẹ")
        let child = BrowserTab(urlString: "https://example.org/child", title: "Con", groupRootID: parent.id)
        let standalone = BrowserTab(urlString: "https://example.org/standalone", title: "Tab lẻ")
        store.replaceTabs([parent, child, standalone])
        store.selectTab(child.id)
        store.trackClosedHistory = true
        store.flushSaveState()
        let tabs = store.tabs
        let revision = store.tabListChanges.revision
        let file = directory.appendingPathComponent("minibrowser_state.json")
        let before = try Data(contentsOf: file)
        for _ in 0..<20 {
            let home = NativeHomeIntent.newTab
            precondition(!home.open("  Minicc://home ", in: store))
            precondition(!NativeHomeIntent.child(UUID()).open("https://example.org/missing", in: store))
            precondition(store.presentedTabID == child.id && store.tabs == tabs)
            precondition(store.tabListChanges.revision == revision)
            precondition(store.smartBackParent(for: child) == parent.id)
        }
        store.flushSaveState()
        let after = try Data(contentsOf: file)
        precondition(after == before)
        precondition(store.closedHistoryCount == 0 && store.checkedEntries.isEmpty)
        precondition(NativeHomeIntent.newTab.open(child.urlString, in: store))
        precondition(store.tabs.count == tabs.count && store.presentedTabID == child.id)
        precondition(NativeHomeIntent.child(parent.id).open(standalone.urlString, in: store))
        precondition(store.tabs.count == tabs.count && store.presentedTabID == standalone.id)
        precondition(store.tab(withID: standalone.id)?.groupRootID == parent.id)
        let newURL = "https://example.org/new"
        precondition(NativeHomeIntent.newTab.open(newURL, in: store))
        precondition(store.presentedTab?.urlString == newURL && store.tabs.count == tabs.count + 1)
        precondition(store.tabs.allSatisfy { !$0.isHome })
    }

    private static func verifyTabPresentation(in directory: URL, size: Int) throws {
        var fixture: [BrowserTab] = []
        for index in 0..<size {
            let parent: UUID?
            if index > 0 && index < 80 { parent = fixture[0].id }
            else if index > 80 && index % 5 == 1 { parent = fixture[index - 1].id }
            else { parent = nil }
            fixture.append(BrowserTab(urlString: "https://site\(index % 19).example/test/\(index)",
                                      title: "Test \(index)", createdAt: Date(timeIntervalSince1970: Double(index / 3)),
                                      groupRootID: parent, groupTag: "Group \(index % 7)"))
        }
        let store = BrowserStore(documents: directory, diagnostics: Diagnostics(directory: nil))
        let signal = store.tabListChanges
        #if canImport(Combine)
        let firstRevision = signal.revision
        var notifications = 0
        let observation = signal.objectWillChange.sink { _ in notifications += 1 }
        defer { observation.cancel() }
        #endif
        store.replaceTabs(fixture)
        store.selectTab(fixture[0].id)
        var revision = signal.revision

        let continuitySnapshot = store.tabListSnapshot()
        let clusters = continuitySnapshot.clusters(filter: .all, chip: "", activeRootID: nil)
        let anchorRoot = fixture[0].id
        let anchorChild = fixture[1].id
        let anchor = TabScrollAnchor(tabID: anchorChild, rootID: anchorRoot)
        for loop in 0..<12 {
            let collapsed: Set<UUID> = loop.isMultiple(of: 2) ? [anchorRoot] : []
            let rows = TabListSnapshot.flatRows(in: clusters, collapsed: collapsed).map(\.id)
            precondition(anchor.resolve(in: rows) == (collapsed.isEmpty ? anchorChild : anchorRoot))
            _ = continuitySnapshot.search("Test")
            let filter = loop.isMultiple(of: 2) ? TabFilterSection.group : .domain
            _ = continuitySnapshot.clusters(filter: filter, chip: "missing", activeRootID: nil)
            store.selectTab(loop.isMultiple(of: 2) ? anchorRoot : anchorChild)
            precondition(store.tabListSnapshot().clusters(filter: .all, chip: "", activeRootID: nil).map(\.id) == clusters.map(\.id))
        }
        precondition(anchor.resolve(in: [fixture[200].id]) == fixture[200].id)
        precondition(anchor.resolve(in: []) == nil)
        store.selectTab(anchorRoot)
        revision = signal.revision

        func compare(_ to: [BrowserTab], file: StaticString = #file, line: UInt = #line) {
            let snapshot = store.tabListSnapshot()
            let recent = to.sorted { $0.createdAt > $1.createdAt }
            let children = Dictionary(grouping: recent.filter { $0.groupRootID != nil }, by: { $0.groupRootID! })
            let expectedRoots = to.filter { $0.groupRootID == nil }.sorted {
                max($0.createdAt, children[$0.id]?.first?.createdAt ?? $0.createdAt) >
                    max($1.createdAt, children[$1.id]?.first?.createdAt ?? $1.createdAt)
            }
            precondition(snapshot.clusters.map(\.root.id) == expectedRoots.map(\.id), "root order", file: file, line: line)
            precondition(snapshot.search("example").map(\.id) == recent.map(\.id), "search order", file: file, line: line)
            for branch in snapshot.clusters {
                precondition(branch.children.map(\.id) == children[branch.id, default: []].map(\.id), "child order", file: file, line: line)
            }
            let expectedDomains = Set(to.map(\.domain)).sorted()
            precondition(snapshot.domains == expectedDomains, "domains", file: file, line: line)
            for chip in expectedDomains.prefix(2) {
                let matches = expectedRoots.filter { root in
                    root.domain == chip || children[root.id, default: []].contains { $0.domain == chip }
                }
                precondition(snapshot.clusters(filter: .domain, chip: chip, activeRootID: nil).map(\.id) == matches.map(\.id),
                             "filtered roots", file: file, line: line)
            }
        }

        compare(fixture)
        let initial = store.tabListSnapshot()
        func visibleRows(_ snapshot: TabListSnapshot, filter: TabFilterSection = .all,
                         chip: String = "", collapsed: Set<UUID> = []) -> [TabListSnapshot.RowItem] {
            let clusters = snapshot.clusters(filter: filter, chip: chip,
                                             activeRootID: store.tabListActiveRootID(in: snapshot))
            let rows = TabListSnapshot.flatRows(in: clusters, collapsed: collapsed)
            // Candidate A's Section content, in List order.
            let expected = clusters.flatMap { cluster in
                [cluster.root] + (collapsed.contains(cluster.id) ? [] : cluster.children)
            }
            precondition(rows.map(\.tab) == expected)
            precondition(rows.map(\.id) == expected.map(\.id))
            precondition(Set(rows.map(\.id)).count == rows.count)
            for row in rows {
                let isChild = row.tab.groupRootID != nil
                precondition(row.isChild == isChild)
                precondition(row.childCount == (isChild ? 0 : snapshot.childCount(for: row.id)))
                precondition(row.isExpanded == (!isChild && !collapsed.contains(row.id)))
            }
            return rows
        }
        let collapsed: Set<UUID> = [fixture[0].id]
        precondition(visibleRows(initial).count == size)
        precondition(visibleRows(initial, collapsed: collapsed).count == size - 79)
        precondition(!visibleRows(initial, filter: .group, chip: "group 1").isEmpty)
        precondition(!visibleRows(initial, filter: .domain, chip: "site1.example", collapsed: collapsed).isEmpty)
        precondition(visibleRows(initial, filter: .group, chip: "missing").isEmpty)
        let single = TabListSnapshot.flatRows(in: [initial.clusters.first { $0.children.isEmpty }!], collapsed: [])
        precondition(single.only?.childCount == 0)

        store.bookmarks = []
        store.adBlockMode = .heavy
        precondition(signal.revision == revision && store.tabListSnapshot() === initial)

        let leaf = fixture[1]
        store.selectTab(leaf.id)
        precondition(signal.revision == revision + 1 && store.tabListSnapshot() === initial)
        revision = signal.revision
        store.selectTab(leaf.id)
        precondition(signal.revision == revision)

        // Multiple updates invalidate searchable/display data but keep the ordering topology.
        for index in [1, 33, size - 1] {
            let old = fixture[index]
            let replacement = "https://fresh.example/test/\(index)"
            precondition(store.updateMetadata(tabID: old.id, url: replacement, title: "Unique title \(index)"))
            fixture[index].urlString = replacement
            fixture[index].title = "Unique title \(index)"
        }
        precondition(signal.revision == revision + 3)
        let changed = store.tabListSnapshot()
        precondition(changed.layout === initial.layout)
        precondition(changed.search("Unique title").count == 3 && initial.search("Unique title").isEmpty)
        precondition(changed.domains.contains("fresh.example") && !initial.domains.contains("fresh.example"))
        compare(fixture)
        precondition(visibleRows(changed).first { $0.id == leaf.id }?.tab.title == fixture[1].title)

        revision = signal.revision
        _ = store.requestTabClose(leaf.id, staged: true)
        precondition(signal.revision == revision + 1)
        let staged = store.tabListSnapshot()
        precondition(staged.layout !== changed.layout)
        compare(fixture.filter { $0.id != leaf.id })
        precondition(staged.search("Unique title").count == 2)
        precondition(!visibleRows(staged, filter: .group, chip: "group 1").contains { $0.id == leaf.id })

        revision = signal.revision
        precondition(store.updateMetadata(tabID: leaf.id, url: fixture[1].urlString, title: "Hidden edit"))
        fixture[1].title = "Hidden edit"
        precondition(signal.revision == revision && store.tabListSnapshot() === staged)
        store.undoPendingTabClose()
        precondition(signal.revision == revision + 1 && store.tabListSnapshot().search("Hidden edit").only?.id == leaf.id)
        let restored = store.tabListSnapshot()
        precondition(visibleRows(restored, filter: .group, chip: "group 1")
            .first { $0.id == leaf.id }?.tab.title == "Hidden edit")

        let parent = fixture[0]
        let beforePromotion = visibleRows(restored)
        let confirmation = store.requestTabClose(parent.id, staged: true)!
        revision = signal.revision
        precondition(store.confirmTabClose(confirmation, choice: .promote))
        precondition(signal.revision == revision + 1)
        let promoted = store.tabListSnapshot()
        let promotedRoot = promoted.rootID(for: leaf.id)!
        precondition(promotedRoot != parent.id && promoted.childCount(for: promotedRoot) == 78)
        precondition(store.tabListActiveRootID(in: promoted) == promotedRoot)
        precondition(beforePromotion.first { $0.id == promotedRoot }?.isChild == true)
        precondition(visibleRows(promoted).first?.id == promotedRoot)
        precondition(visibleRows(promoted, collapsed: collapsed).first?.isExpanded == true)
        precondition(!visibleRows(promoted).contains { $0.id == parent.id })
        store.undoPendingTabClose()
        precondition(visibleRows(store.tabListSnapshot()).map(\.id) == beforePromotion.map(\.id))
        precondition(visibleRows(store.tabListSnapshot(), collapsed: collapsed).count == size - 79)
        let repeated = store.requestTabClose(parent.id, staged: true)!
        precondition(store.confirmTabClose(repeated, choice: .promote))
        revision = signal.revision
        store.commitPendingTabCloses()
        precondition(signal.revision == revision + 1 && store.tabListSnapshot().childCount(for: promotedRoot) == 78)

        revision = signal.revision
        _ = store.requestTabClose(fixture[203].id, staged: true)
        precondition(signal.revision == revision + 1)
        store.finishTabClosesAndFlush()
        let reopened = BrowserStore(documents: directory)
        precondition(reopened.tabs == store.tabs && reopened.activeTabID == store.activeTabID)
        precondition(reopened.tabListSnapshot().clusters.map(\.id) == store.tabListSnapshot().clusters.map(\.id))

        if size == 1_400 {
            let before = store.tabs
            let imported = (0..<500).map { "https://imports.example/item/\($0)" }.joined(separator: "\n")
            revision = signal.revision
            precondition(store.importURLsFromText(imported) == 500)
            precondition(signal.revision == revision + 1 && store.tabs.starts(with: before))
            precondition(store.tabListSnapshot().search("imports.example").count == 500)
            compare(store.tabs)
            store.flushSaveState()
            precondition(BrowserStore(documents: directory).tabs == store.tabs)
        }
        #if canImport(Combine)
        precondition(UInt64(notifications) == signal.revision - firstRevision)
        #endif
    }

    private static func benchmarkDiagnostics(in directory: URL) throws {
        for size in [800, 2_000, 5_000] {
            // Fixtures are identical across modes. Only the instrumented producer path
            // is timed; disk writes and device samplers are outside this interval.
            let fixture = (0..<size).map {
                BrowserTab(urlString: "https://example.org/fixture/\($0)", title: "Fixture \($0 % 32)")
            }
            var results: [DiagnosticsMode: [Double]] = [:]
            var cacheResults: [DiagnosticsMode: [Double]] = [:]
            let modes = DiagnosticsMode.allCases
            for run in 0..<8 {
                for offset in modes.indices {
                    let mode = modes[(run + offset) % modes.count]
                    let work = directory.appendingPathComponent("\(size)-\(run)-\(mode.rawValue)")
                    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                    let writer = DispatchQueue(label: "benchmark.diagnostics.slow")
                    let diagnostics = Diagnostics(directory: work.appendingPathComponent("Diagnostics"),
                                                  scheduleBatch: { _, _ in }, writerQueue: writer)
                    let store = BrowserStore(documents: work, diagnostics: diagnostics)
                    store.replaceTabs(fixture)
                    diagnostics.setMode(mode, tabCount: size)
                    writer.suspend()
                    let cached = store.tabListSnapshot()
                    _ = cached.search("Fixture 0")
                    let cacheStart = DispatchTime.now().uptimeNanoseconds
                    var cachedCount = 0
                    for _ in 0..<20_000 {
                        cachedCount += store.tabListSnapshot().count
                        cachedCount += cached.search("Fixture 0").count
                    }
                    let cacheMs = Double(DispatchTime.now().uptimeNanoseconds - cacheStart) / 1_000_000
                    precondition(cachedCount > 20_000 * size, "cache fixture exercised both lookups")
                    let start = DispatchTime.now().uptimeNanoseconds
                    var checksum = 0
                    for index in 0..<16 {
                        let tab = fixture[index]
                        _ = store.selectTab(tab.id)
                        let snapshot = store.tabListSnapshot()
                        let query = "Fixture \(index % 32)"
                        checksum += snapshot.search(query).count
                        checksum += snapshot.search(query).count
                        checksum += store.tabListSnapshot().count
                        _ = store.requestTabClose(tab.id, staged: true)
                        store.undoPendingTabClose()
                        _ = store.updateMetadata(tabID: tab.id, url: tab.urlString, title: tab.title)
                        if (index + 1).isMultiple(of: 8) {
                            store.flushSaveState()
                            diagnostics.flush {}
                        }
                    }
                    let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                    precondition(checksum > size * 16, "diagnostics fixture exercised list and search")
                    diagnostics.setMode(.off)
                    writer.resume()
                    let done = DispatchSemaphore(value: 0)
                    diagnostics.flush { done.signal() }
                    precondition(done.wait(timeout: .now() + 10) == .success, "diagnostics fixture drained")
                    if run > 0 {
                        results[mode, default: []].append(ms)
                        cacheResults[mode, default: []].append(cacheMs)
                    }
                }
            }
            let medians = modes.map { results[$0]!.sorted()[3] }
            let cache = modes.map { cacheResults[$0]!.sorted()[3] }
            print(String(format: "%d tabs · cache ms OFF/LIGHT/TRACE %.3f/%.3f/%.3f", size, cache[0], cache[1], cache[2]))
            print(String(format: "%d tabs · mixed ms OFF %.3f ms · LIGHT %.3f ms (%+.2f%%) · TRACE %.3f ms (%+.2f%%)",
                         size, medians[0], medians[1], 100 * (medians[1] / medians[0] - 1),
                         medians[2], 100 * (medians[2] / medians[0] - 1)))
        }
    }

    private static func verifyPersistence(in directory: URL, tabCount: Int) throws {
        let writerEntered = DispatchSemaphore(value: 0)
        let releaseWriter = DispatchSemaphore(value: 0)
        // Access these counters only on the writer, or on the owner after a sync flush.
        var encodes = 0
        let store = BrowserStore(documents: directory, beforeSnapshotEncoding: {
            encodes += 1
            if encodes == 3 {
                writerEntered.signal()
                precondition(releaseWriter.wait(timeout: .now() + 5) == .success)
            }
        })
        let tabs = (0..<tabCount).map { BrowserTab(urlString: "https://example.org/item/\($0)", title: "Fixture") }
        store.replaceTabs(tabs)
        store.selectTab(tabs[0].id)
        store.flushSaveState()
        let main = directory.appendingPathComponent("minibrowser_state.json")
        let backup = main.appendingPathExtension("bak")
        let first = try Data(contentsOf: main)

        let start = ProcessInfo.processInfo.systemUptime
        for index in 0..<100 {
            store.updateMetadata(tabID: tabs[0].id, url: tabs[0].urlString, title: "Burst \(index)")
        }
        for _ in 0..<10 { store.flushSaveState() }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        precondition(encodes == 2)
        let savedBackup = try Data(contentsOf: backup)
        precondition(savedBackup == first)
        print("P06 \(tabCount) tabs: burst + 10 flushes, 1 new encode, 1 main write, \(Int(elapsed * 1000)) ms")

        store.updateMetadata(tabID: tabs[0].id, url: tabs[0].urlString, title: "In flight")
        var firstFinished = false
        store.finishTabClosesAndSave { firstFinished = true }
        precondition(writerEntered.wait(timeout: .now() + 5) == .success)
        store.updateMetadata(tabID: tabs[0].id, url: tabs[0].urlString, title: "Newest")
        _ = try store.editOrganizer(.createTag("During write", assigningTo: tabs[1].id), at: store.organizerRevision)
        _ = try store.saveTabNote("Persist after busy writer", on: tabs[1].id, at: store.organizerRevision)
        releaseWriter.signal()
        awaitCondition { firstFinished }
        let afterFlight = BrowserStore(documents: directory)
        precondition(afterFlight.tabs.first?.title == "Newest" && encodes == 4)
        precondition(afterFlight.tabs.count == tabCount)
        precondition(afterFlight.tabs[1].note == "Persist after busy writer")
        precondition(afterFlight.tabs[1].tagIDs == afterFlight.tagCatalog.map(\.id))
        store.resumeSaving()

        // A continuous stream faster than the quiet delay still reaches disk.
        let deadline = Date().addingTimeInterval(2.7)
        var index = 0
        var wroteWhileBusy = false
        while Date() < deadline && !wroteWhileBusy {
            store.updateMetadata(tabID: tabs[0].id, url: tabs[0].urlString, title: "Continuous \(index)")
            RunLoop.current.run(until: Date().addingTimeInterval(0.07))
            wroteWhileBusy = BrowserStore(documents: directory).tabs.first?.title.hasPrefix("Continuous") == true
            index += 1
        }
        precondition(wroteWhileBusy)
        store.flushSaveState()
        precondition(BrowserStore(documents: directory).tabs == store.tabs)

        let list = store.tabListSnapshot()
        let results = list.search("item/")
        _ = list.search("item/1")
        precondition(list.search("item/").map(\.id) == results.map(\.id))
        _ = store.requestTabClose(tabs[1].id, staged: true)
        precondition(store.tabListSnapshot().search("item/").count == tabCount - 1)
        store.undoPendingTabClose()
        precondition(store.tabListSnapshot().search("item/").map(\.id) == results.map(\.id))
        store.flushSaveState()

        // Block backup rotation through a real filesystem error, then let the
        // single automatic retry reattempt the same still-dirty revision.
        try FileManager.default.removeItem(at: backup)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: false)
        let beforeError = try Data(contentsOf: main)
        store.updateMetadata(tabID: tabs[0].id, url: tabs[0].urlString, title: "Retry")
        let errorDeadline = Date().addingTimeInterval(3)
        while !store.saveFailed && Date() < errorDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        let retained = try Data(contentsOf: main)
        precondition(store.saveFailed && retained == beforeError)
        try FileManager.default.removeItem(at: backup)
        let retryDeadline = Date().addingTimeInterval(3)
        while store.saveFailed && Date() < retryDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        let recoveredBackup = try Data(contentsOf: backup)
        precondition(!store.saveFailed && recoveredBackup == beforeError)
        precondition(BrowserStore(documents: directory).tabs.first?.title == "Retry")

        // Background failure must remain dirty and recover on resume without mutation.
        try FileManager.default.removeItem(at: backup)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: false)
        store.updateMetadata(tabID: tabs[0].id, url: tabs[0].urlString, title: "Resume without mutation")
        var backgroundFinished = 0
        store.finishTabClosesAndSave { backgroundFinished += 1 }
        store.finishTabClosesAndSave { backgroundFinished += 1 }
        awaitCondition { backgroundFinished == 2 }
        precondition(store.saveFailed)
        precondition(BrowserStore(documents: directory).tabs.first?.title == "Retry")
        try FileManager.default.removeItem(at: backup)
        store.resumeSaving()
        awaitCondition { !store.saveFailed }
        precondition(BrowserStore(documents: directory).tabs.first?.title == "Resume without mutation")
    }

    private static func awaitCondition(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(4)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(condition())
    }

    private static func verifyTabClose(in directory: URL) throws {
        let store = BrowserStore(documents: directory)
        let root = BrowserTab(urlString: "https://example.org/root", title: "Root", groupTag: "root")
        let first = BrowserTab(urlString: "https://example.org/first", title: "First",
                               createdAt: Date(timeIntervalSince1970: 1), groupRootID: root.id,
                               groupTag: "first", wasAdopted: true)
        let second = BrowserTab(urlString: "https://example.org/second", title: "Second",
                                createdAt: Date(timeIntervalSince1970: 2), groupRootID: root.id, groupTag: "second")
        let extra = BrowserTab(urlString: "https://example.org/extra", title: "Extra", groupRootID: root.id)
        store.replaceTabs([root, second, first])
        store.selectTab(first.id)

        store.closeTransientTab(root.id)
        precondition(store.tabs.count == 3)
        let request = store.requestTabClose(root.id, checkedURL: root.urlString)!
        precondition(request.childIDs == [first.id, second.id])
        precondition(store.tabs.count == 3 && store.checkedEntries.isEmpty)
        store.replaceTabs(store.tabs + [extra])
        precondition(!store.confirmTabClose(request, choice: .branch))
        precondition(store.tabs.count == 4 && store.checkedEntries.isEmpty)
        store.replaceTabs(Array(store.tabs.dropLast()))

        _ = store.requestTabClose(first.id, staged: true)
        let stagedRoot = store.requestTabClose(root.id, staged: true)!
        precondition(stagedRoot.childIDs == [second.id])
        precondition(store.confirmTabClose(stagedRoot, choice: .branch))
        precondition(store.pendingDeletedIDs.count == 3)
        store.undoPendingTabClose()
        precondition(store.pendingDeletedIDs == [first.id])
        store.undoPendingTabClose()
        precondition(store.pendingDeletedIDs.isEmpty && store.tabs.count == 3)

        let promote = store.requestTabClose(root.id, staged: true)!
        precondition(store.confirmTabClose(promote, choice: .promote))
        store.replaceTabs(store.tabs + [extra])
        precondition(store.pendingDeletedIDs.isEmpty && store.tabListSnapshot().count == 4)
        store.finishTabClosesAndFlush()
        precondition(store.tabs.count == 4 && store.pendingDeletedIDs.isEmpty)
        store.replaceTabs(Array(store.tabs.dropLast()))

        var closed: [UUID] = []
        store.onTabClosed = { closed.append($0) }
        // The list and search show the same projected branch while Undo is available.
        precondition(store.confirmTabClose(store.requestTabClose(root.id, staged: true)!, choice: .promote))
        let preview = store.tabListSnapshot()
        precondition(preview.clusters.only?.root.id == first.id)
        precondition(preview.clusters.only?.children.map(\.id) == [second.id])
        precondition(preview.search("First").only?.groupRootID == nil && preview.childCount(for: first.id) == 1)
        precondition(preview.search("Second").only?.groupRootID == first.id)
        precondition(store.activeTabID == first.id)
        store.undoPendingTabClose()
        precondition(store.tabListSnapshot().clusters.only?.root.id == root.id)
        precondition(store.tab(withID: first.id)?.wasAdopted == true)
        // The URL menu uses the same promotion, including when marking the parent checked.
        let urlRequest = store.requestTabClose(root.id, checkedURL: root.urlString)!
        precondition(store.confirmTabClose(urlRequest, choice: .promote))
        precondition(store.checkedEntries.isEmpty && store.pendingDeletedIDs == [root.id])
        store.undoPendingTabClose()
        precondition(store.checkedEntries.isEmpty && store.pendingDeletedIDs.isEmpty)
        precondition(store.confirmTabClose(urlRequest, choice: .promote))
        store.finishTabClosesAndFlush()
        store.finishTabClosesAndFlush()
        precondition(closed == [root.id])
        precondition(store.tabs.map(\.id) == [second.id, first.id])
        precondition(store.tab(withID: first.id)?.groupRootID == nil && store.tab(withID: first.id)?.wasAdopted == nil)
        precondition(store.tab(withID: second.id)?.groupRootID == first.id)
        precondition(store.tabs.map(\.groupTag) == ["second", "first"])
        precondition(store.checkedEntries.only?.normalizedURL == root.normalizedKey)
        precondition(store.activeTabID == first.id)

        store.replaceTabs([root, first, second])
        store.selectTab(root.id)
        store.checkedEntries = [CheckedEntry(normalizedURL: root.normalizedKey, displayURL: root.urlString, note: "keep")]
        precondition(store.confirmTabClose(store.requestTabClose(root.id, checkedURL: root.urlString)!, choice: .dissolve))
        precondition(store.tabs.map(\.id) == [first.id, second.id])
        precondition(store.tabs.allSatisfy { $0.groupRootID == nil })
        precondition(store.checkedEntries.count == 1 && store.checkedEntries[0].note == "keep")

        let leaves = (0..<20).map { BrowserTab(urlString: "https://example.org/\($0)", title: "Tab") }
        store.replaceTabs([root] + leaves)
        store.selectTab(leaves[0].id)
        for tab in leaves { _ = store.requestTabClose(tab.id, staged: true) }
        store.undoPendingTabClose()
        precondition(store.pendingDeletedIDs.count == 19 && store.tabs.count == 21)
        store.flushSaveState() // Persist the journal without committing, as before an interrupted session.
        let stateURL = directory.appendingPathComponent("minibrowser_state.json")
        let backupURL = stateURL.appendingPathExtension("bak")
        let journal = try Data(contentsOf: stateURL)
        let files = FileManager.default
        try files.removeItem(at: backupURL)
        try files.createDirectory(at: backupURL, withIntermediateDirectories: false)
        store.finishTabClosesAndFlush()
        let afterFailedWrite = try Data(contentsOf: stateURL)
        precondition(afterFailedWrite == journal)
        try files.removeItem(at: backupURL)
        let reopened = BrowserStore(documents: directory)
        precondition(reopened.tabs.map(\.id) == [root.id, leaves.last!.id])
        precondition(reopened.pendingDeletedIDs.isEmpty && reopened.activeTab != nil)
        precondition(BrowserStore(documents: directory).tabs == reopened.tabs)

        _ = reopened.requestTabClose(root.id, staged: true)
        _ = reopened.requestTabClose(leaves.last!.id, staged: true)
        reopened.finishTabClosesAndFlush()
        precondition(reopened.tabs.count == 1 && reopened.tabs[0].isHome)
        precondition(BrowserStore(documents: directory).activeTab?.isHome == true)

        reopened.replaceTabs([root, first, second])
        precondition(reopened.selectTab(root.id))
        reopened.showOpenedToast(tabID: root.id, label: "Background")
        let stale = reopened.activeOpenedToast!
        precondition(reopened.confirmTabClose(reopened.requestTabClose(root.id, staged: true)!, choice: .promote))
        precondition(reopened.activeOpenedToast == nil)
        precondition(!reopened.selectTab(root.id))
        precondition(reopened.bestExistingTab(matching: root.urlString) == nil)
        precondition(!reopened.tabListSnapshot().groups.contains("root"))
        precondition(reopened.confirmTabClose(reopened.requestTabClose(first.id, staged: true)!, choice: .promote))
        precondition(reopened.tabListSnapshot().clusters.only?.root.id == second.id)
        reopened.undoPendingTabClose()
        precondition(reopened.tabListSnapshot().clusters.only?.root.id == first.id)
        // A late popup uses the promoted root and cannot be swept into an earlier approval.
        let popup = reopened.openChildTab(urlString: extra.urlString, from: root, activate: false)
        precondition(popup.groupRootID == first.id && reopened.pendingDeletedIDs.isEmpty)
        let newToast = reopened.activeOpenedToast?.id
        let selection = reopened.activeTabID
        reopened.selectOpenedToast(stale)
        precondition(reopened.activeOpenedToast?.id == newToast && reopened.activeTabID == selection)
        reopened.selectOpenedToast(reopened.activeOpenedToast!)
        precondition(reopened.activeTabID == popup.id)
        reopened.flushSaveState()
        let saved = BrowserStore(documents: directory)
        precondition(saved.activeTabID == popup.id && saved.tab(withID: popup.id)?.groupRootID == first.id)
    }

    private static func verifySparseCatalog(in base: URL, exportTo output: URL? = nil) throws {
        let files = FileManager.default
        let directory = try organizerDirectory(base, "sparse-catalog")
        let state = directory.appendingPathComponent("minibrowser_state.json")
        let backup = state.appendingPathExtension("bak")
        let archive = directory.appendingPathComponent("MiniCC-before-sparse-resource-catalog/minibrowser_state.json")
        let source = "https://catalog.example/Page?v=1#A"
        let exact = ExactResourceURL(source)
        let destination = "https://catalog.example/redirect"
        let tagID = UUID()
        let legacyTabs = [
            BrowserTab(urlString: source, title: "First", tagIDs: [tagID], note: "Original"),
            BrowserTab(urlString: source, title: "Second", note: "Conflict")
        ]
        let legacy: [String: Any] = [
            "tabs": try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacyTabs)),
            "activeTabID": legacyTabs[0].id.uuidString, "checkedEntries": [],
            "adBlockMode": AdBlockMode.off.rawValue, "tabMetadataVersion": 1,
            "tagCatalog": [["id": tagID.uuidString, "name": "Shared"]]
        ]
        let v1 = try JSONSerialization.data(withJSONObject: legacy)
        try v1.write(to: state)

        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        var writes = 0
        let store = BrowserStore(documents: directory, beforeSnapshotEncoding: {
            writes += 1
            if writes == 2 {
                entered.signal()
                precondition(resume.wait(timeout: .now() + 8) == .success)
            }
        })
        let tab = legacyTabs[0], alias = legacyTabs[1]
        let other = store.openNewTab(urlString: "https://catalog.example/unrelated", bypassDedup: true)
        let child = store.openChildTab(urlString: "https://catalog.example/child", from: tab, activate: false)
        let staleMetadata = store.resourceSaveIntent(for: tab.id)!
        let editUndo = try store.saveTabNote("Latest before save", on: tab.id, at: store.organizerRevision)!
        let staleNavigation = store.resourceSaveIntent(for: alias.id)!
        store.updateMetadata(tabID: alias.id, url: destination, title: "Away")
        store.updateMetadata(tabID: alias.id, url: source, title: "Return")
        store.flushSaveState()
        let v2 = try Data(contentsOf: state)
        precondition(store.resourceReference(for: exact) == nil)
        let oldState = try JSONSerialization.jsonObject(with: v2) as! [String: Any]
        precondition(oldState["tabMetadataVersion"] as? Int == 2 && oldState["savedResources"] == nil)
        precondition(store.metadata(for: exact)?.alternateNotes == ["Conflict"])
        for intent in [staleMetadata, staleNavigation] {
            var done = false
            store.saveResource(intent) {
                if case .failure(.staleIntent) = $0 { done = true }
            }
            awaitCondition { done }
        }

        var saved: [ResourceReference] = []
        let intent = store.resourceSaveIntent(for: tab.id)!
        let aliasIntent = store.resourceSaveIntent(for: alias.id)!
        for request in [intent, aliasIntent, intent] {
            store.saveResource(request) {
                guard case let .success(ref) = $0 else { preconditionFailure("Promotion failed") }
                saved.append(ref)
            }
        }
        precondition(entered.wait(timeout: .now() + 5) == .success)
        precondition(saved.isEmpty && store.resourceReference(for: exact) == nil)
        let beforeCommit = try Data(contentsOf: state)
        precondition(beforeCommit == v2)
        func rejectPending(_ edit: () throws -> Void) throws {
            do {
                try edit()
                preconditionFailure("Accepted metadata edit during promotion")
            } catch BrowserStore.OrganizerError.resourceSavePending {}
        }
        try rejectPending { _ = try store.saveTabNote("Concurrent", on: alias.id, at: store.organizerRevision) }
        try rejectPending { try store.undoOrganizer(editUndo) }
        try rejectPending { _ = try store.editOrganizer(.deleteTag(tagID), at: store.organizerRevision) }
        _ = try store.saveTabNote("Unrelated while pending", on: other.id, at: store.organizerRevision)
        _ = store.requestTabClose(alias.id, undoable: true)
        precondition(store.undoLastAction())
        store.updateMetadata(tabID: alias.id, url: destination, title: "Redirect")
        precondition(store.tab(withID: alias.id)?.note == nil)
        let confirmation = store.requestTabClose(tab.id, undoable: true)
        precondition(confirmation != nil && store.confirmTabClose(confirmation!, choice: .dissolve))
        precondition(store.tab(withID: child.id)?.groupRootID == nil)
        var backgroundFinished = false
        store.finishTabClosesAndSave { backgroundFinished = true }
        resume.signal()

        // The atomic primary is independently readable if the process stops
        // after replacing the file but before dispatching model callbacks.
        let deadline = Date().addingTimeInterval(5)
        while (try Data(contentsOf: state)) == v2 && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        let committed = BrowserStore(documents: directory)
        let durableRef = committed.resourceReference(for: exact)
        precondition(durableRef != nil && saved.isEmpty && store.resourceReference(for: exact) == nil)
        precondition(committed.metadata(for: exact)?.note == "Latest before save")
        precondition(committed.metadata(for: exact)?.alternateNotes == ["Conflict"])
        let durableBeforeAck = try Data(contentsOf: state)
        let protectedBackup = try Data(contentsOf: backup)
        let preimage = try Data(contentsOf: archive)
        precondition(preimage == v2)
        awaitCondition { saved.count == 3 && backgroundFinished }
        store.resumeSaving()
        precondition(saved.allSatisfy { $0 == durableRef })
        precondition(store.resourceReference(for: child.exactResourceURL) == nil)
        precondition(store.resourceReference(for: ExactResourceURL(destination)) == nil)
        precondition(store.tab(withID: other.id)?.note == "Unrelated while pending")

        let opened = store.openNewTab(urlString: source, bypassDedup: true)
        let twin = store.openNewTab(urlString: source, bypassDedup: true)
        precondition(opened.note == "Latest before save" && twin.note == opened.note)
        _ = try store.saveTabNote("Edited after promotion", on: opened.id, at: store.organizerRevision)
        precondition(store.tab(withID: twin.id)?.note == "Edited after promotion")
        let selected = store.resourceSaveIntent(for: twin.id)!
        var repeated: ResourceReference?
        store.saveResource(selected) { repeated = try? $0.get() }
        awaitCondition { repeated == durableRef }
        for variant in ["https://catalog.example/Page?v=2#A", "https://catalog.example/Page?v=1#B",
                        "https://catalog.example/page?v=1#A"] {
            let distinct = store.openNewTab(urlString: variant, bypassDedup: true)
            precondition(!distinct.hasNote && !distinct.hasTags && store.resourceReference(for: distinct.exactResourceURL) == nil)
            var ref: ResourceReference?
            store.saveResource(store.resourceSaveIntent(for: distinct.id)!) { ref = try? $0.get() }
            awaitCondition { ref != nil }
            precondition(ref?.id != durableRef?.id && ref?.url == distinct.exactResourceURL)
        }
        _ = store.requestTabClose(opened.id)
        _ = store.requestTabClose(twin.id)
        let deletedTag = try store.editOrganizer(.deleteTag(tagID), at: store.organizerRevision)!
        precondition(store.metadata(for: exact)?.tagIDs == nil)
        try store.undoOrganizer(deletedTag)
        precondition(store.metadata(for: exact)?.tagIDs == [tagID])
        store.clearAllData()
        store.flushSaveState()
        let final = BrowserStore(documents: directory)
        precondition(final.tabs.allSatisfy(\.isHome) && final.resourceReference(for: exact) == durableRef)
        let recovered = final.openNewTab(urlString: source, bypassDedup: true)
        precondition(recovered.note == "Edited after promotion" && recovered.tagIDs == [tagID])
        precondition(final.organizerRevision.alternateNotes(for: recovered.id) == ["Conflict"])
        let catalogBytes = try Data(contentsOf: state)
        let json = try JSONSerialization.jsonObject(with: catalogBytes) as! [String: Any]
        let records = json["savedResources"] as! [[String: Any]]
        precondition(records.count == 4)
        let validBackup = try Data(contentsOf: backup)
        var damaged = json
        for variant in 0..<4 {
            damaged = json
            var invalidRecords = records
            if variant == 0 {
                invalidRecords.append(records[0])
            } else if variant == 1 {
                invalidRecords[0]["id"] = records[1]["id"]
            } else if variant == 2 {
                damaged["tabMetadataVersion"] = 99
            } else {
                invalidRecords[0]["metadata"] = ["tagIDs": [UUID().uuidString], "alternateNotes": []]
            }
            damaged["savedResources"] = invalidRecords
            let bad = try JSONSerialization.data(withJSONObject: damaged)
            try bad.write(to: state, options: .atomic)
            let blocked = BrowserStore(documents: directory)
            precondition(blocked.recoveryRequired)
            blocked.flushSaveState()
            let afterFailure = try Data(contentsOf: state)
            precondition(afterFailure == bad)
        }
        let blocked = BrowserStore(documents: directory)
        blocked.restoreBackup()
        precondition(!blocked.recoveryRequired && blocked.resourceReference(for: exact) == durableRef)
        let restoredBytes = try Data(contentsOf: state)
        precondition(restoredBytes == validBackup)

        if let output {
            try v1.write(to: output.appendingPathComponent("catalog-v1-original.json"))
            try preimage.write(to: output.appendingPathComponent("catalog-v2-original.json"))
            try durableBeforeAck.write(to: output.appendingPathComponent("catalog-v3.json"))
            try protectedBackup.write(to: output.appendingPathComponent("catalog-v3-backup.json"))
        }

        // Hold the regular writer busy, then require a separate explicit commit.
        // A filesystem failure must preserve the intent for retry even after the source closes.
        let failureDir = try organizerDirectory(base, "catalog-failure")
        let failureState = failureDir.appendingPathComponent("minibrowser_state.json")
        let failureBackup = failureState.appendingPathExtension("bak")
        let oldWrite = DispatchSemaphore(value: 0)
        let oldResume = DispatchSemaphore(value: 0)
        var attempts = 0
        let retryStore = BrowserStore(documents: failureDir, beforeSnapshotEncoding: {
            attempts += 1
            if attempts == 2 {
                oldWrite.signal()
                precondition(oldResume.wait(timeout: .now() + 8) == .success)
            } else if attempts == 3 {
                // The regular writer just finished. Only the catalog migration fails.
                try! files.removeItem(at: failureBackup)
                try! files.createDirectory(at: failureBackup, withIntermediateDirectories: false)
            }
        })
        let retryTab = retryStore.openNewTab(urlString: source, bypassDedup: true)
        _ = try retryStore.saveTabNote("Preserved on failure", on: retryTab.id, at: retryStore.organizerRevision)
        retryStore.flushSaveState()
        retryStore.updateMetadata(tabID: retryTab.id, url: source, title: "Busy writer")
        retryStore.finishTabClosesAndSave()
        precondition(oldWrite.wait(timeout: .now() + 5) == .success)
        let retryIntent = retryStore.resourceSaveIntent(for: retryTab.id)!
        var failed = false
        retryStore.saveResource(retryIntent) { if case .failure(.writeFailed) = $0 { failed = true } }
        _ = retryStore.requestTabClose(retryTab.id)
        precondition(retryStore.metadata(for: exact)?.note == "Preserved on failure")
        precondition(retryStore.resourceReference(for: exact) == nil)
        oldResume.signal()
        awaitCondition { failed }
        precondition(retryStore.resourceReference(for: exact) == nil)
        precondition(retryStore.metadata(for: exact)?.note == "Preserved on failure")
        let uncommitted = BrowserStore(documents: failureDir)
        precondition(uncommitted.resourceReference(for: exact) == nil)
        precondition(uncommitted.tab(withID: retryTab.id)?.note == "Preserved on failure")
        try files.removeItem(at: failureBackup)
        var retried: ResourceReference?
        retryStore.saveResource(retryIntent) { retried = try? $0.get() }
        awaitCondition { retried != nil }
        let retryLanded = BrowserStore(documents: failureDir)
        precondition(retryLanded.resourceReference(for: exact) == retried)
        precondition(retryLanded.metadata(for: exact)?.note == "Preserved on failure")
        let retryJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: failureState)) as! [String: Any]
        precondition((retryJSON["savedResources"] as? [[String: Any]])?.count == 1)

        // Simulate interruption after the verified pre-v3 backup was written
        // but before primary replacement. Startup and explicit retry remain safe.
        let interrupted = try organizerDirectory(base, "catalog-interrupted")
        let interruptedState = interrupted.appendingPathComponent(state.lastPathComponent)
        try v2.write(to: interruptedState)
        try protectedBackup.write(to: interruptedState.appendingPathExtension("bak"))
        let resumed = BrowserStore(documents: interrupted)
        precondition(!resumed.recoveryRequired && resumed.resourceReference(for: exact) == nil)
        precondition(resumed.metadata(for: exact)?.alternateNotes == ["Conflict"])
        var resumedRef: ResourceReference?
        resumed.saveResource(resumed.resourceSaveIntent(for: tab.id)!) { resumedRef = try? $0.get() }
        awaitCondition { resumedRef != nil }
        precondition(BrowserStore(documents: interrupted).resourceReference(for: exact) == resumedRef)
        print("Sparse resource catalog promotion, concurrency, failure/retry and rollback passed")
    }

    private static func verifyResourceIdentity(in base: URL, exportTo output: URL? = nil) throws {
        let directory = try organizerDirectory(base, "resource-identity")
        let store = BrowserStore(documents: directory)
        let source = "https://example.test/Page?a=1&b=2#Post"
        let redirect = "https://other.example.test/Page"
        let a = store.openNewTab(urlString: source, bypassDedup: true)
        let alias = store.openNewTab(urlString: source, bypassDedup: true)

        @discardableResult
        func edit(_ edit: BrowserStore.OrganizerEdit) throws -> BrowserStore.OrganizerUndo? {
            try store.editOrganizer(edit, at: store.organizerRevision)
        }
        func rejectsStale(_ action: () throws -> Void) throws {
            do {
                try action()
                preconditionFailure("Accepted a stale resource metadata intent")
            } catch BrowserStore.OrganizerError.stale {}
        }

        try edit(.createTag("Resource", assigningTo: a.id))
        let tag = store.tagCatalog.last!.id
        try edit(.note(a.id, "Source"))
        precondition(store.tab(withID: alias.id)?.note == "Source")
        precondition(store.tab(withID: alias.id)?.tagIDs == [tag])
        let original = store.organizerRevision
        try edit(.note(alias.id, "Shared edit"))
        try rejectsStale { _ = try store.saveTabNote("From stale alias", on: a.id, at: original) }

        let variants = [
            "https://example.test/Page?a=2&b=2#Post",
            "https://example.test/Page?b=2&a=1#Post",
            "https://example.test/Page?a=1&b=2#Other",
            "https://example.test/page?a=1&b=2#Post",
            "http://example.test/Page?a=1&b=2#Post",
            "https://www.example.test/Page?a=1&b=2#Post",
            "https://example.test/café",
            "https://example.test/cafe\u{301}"
        ]
        precondition(ExactResourceURL(variants[6]) != ExactResourceURL(variants[7]))
        let variantsTabs = variants.map { store.openNewTab(urlString: $0, bypassDedup: true) }
        for tab in variantsTabs {
            precondition(!tab.hasNote && !tab.hasTags)
        }
        let differentIdentity = variantsTabs[2]
        precondition(differentIdentity.navigationKey == a.navigationKey)
        try edit(.note(differentIdentity.id, "Different fragment"))
        precondition(store.removeDuplicateTabs(activePiPTabID: a.id) > 0)
        precondition(store.tab(withID: a.id)?.note == "Shared edit")
        precondition(store.tab(withID: differentIdentity.id)?.note == "Different fragment")

        let beforeNavigation = store.organizerRevision
        let b = store.openNewTab(urlString: redirect, bypassDedup: true)
        try edit(.note(b.id, "Destination"))
        store.flushSaveState()
        let stateURL = directory.appendingPathComponent("minibrowser_state.json")
        let beforeV2 = try Data(contentsOf: stateURL)
        store.updateMetadata(tabID: a.id, url: redirect, title: "Redirected")
        precondition(store.tab(withID: a.id)?.note == "Destination")
        precondition(store.tab(withID: a.id)?.tagIDs == nil)
        try rejectsStale { _ = try store.saveTabNote("Wrong page", on: a.id, at: beforeNavigation) }
        try rejectsStale { _ = try store.editOrganizer(.membership([a.id], add: [], remove: [tag]), at: beforeNavigation) }
        store.flushSaveState()
        let afterV2 = try Data(contentsOf: stateURL)
        let extended = try JSONSerialization.jsonObject(with: afterV2) as! [String: Any]
        precondition(extended["tabMetadataVersion"] as? Int == 2)
        let archived = directory.appendingPathComponent("MiniCC-before-resource-metadata/minibrowser_state.json")
        let archivedData = try Data(contentsOf: archived)
        precondition(archivedData == beforeV2)
        let restored = BrowserStore(documents: directory)
        precondition(!restored.recoveryRequired && restored.tab(withID: a.id)?.note == "Destination")
        restored.updateMetadata(tabID: a.id, url: source, title: "Returned")
        precondition(restored.tab(withID: a.id)?.note == "Shared edit" && restored.tab(withID: a.id)?.tagIDs == [tag])
        let rollbackDir = try organizerDirectory(base, "resource-rollback")
        try archivedData.write(to: rollbackDir.appendingPathComponent("minibrowser_state.json"))
        let rollback = BrowserStore(documents: rollbackDir)
        precondition(rollback.tab(withID: a.id)?.note == "Shared edit" && rollback.tab(withID: b.id)?.note == "Destination")
        var damaged = extended
        damaged["sessionResourceMetadata"] = []
        let invalid = try JSONSerialization.data(withJSONObject: damaged)
        try invalid.write(to: stateURL)
        let blocked = BrowserStore(documents: directory)
        precondition(blocked.recoveryRequired)
        blocked.flushSaveState()
        let preserved = try Data(contentsOf: stateURL)
        precondition(preserved == invalid)

        // Exercise the original store without flushing over the intentionally damaged fixture.
        store.updateMetadata(tabID: a.id, url: source, title: "Back")
        precondition(store.tab(withID: a.id)?.note == "Shared edit")
        try rejectsStale { _ = try store.saveTabNote("Old A draft", on: a.id, at: beforeNavigation) }
        let twin = store.openNewTab(urlString: source, bypassDedup: true)
        _ = store.requestTabClose(twin.id)
        precondition(store.tab(withID: a.id)?.note == "Shared edit")
        _ = store.requestTabClose(a.id, staged: true, undoable: true)
        store.undoPendingTabClose()
        precondition(store.tab(withID: a.id)?.note == "Shared edit")
        _ = store.requestTabClose(a.id, undoable: true)
        precondition(store.tab(withID: a.id) == nil)
        precondition(store.undoLastAction())
        precondition(store.tab(withID: a.id)?.note == "Shared edit")
        let adopted = store.openChildTab(urlString: source, from: b, activate: true)
        precondition(adopted.id == a.id && adopted.groupRootID == b.id && adopted.note == "Shared edit")
        _ = store.requestTabClose(a.id, undoable: true)
        store.dismissUndoFeedback(store.contentFeedback.actionID, on: .browser)
        let reopened = store.openNewTab(urlString: source, bypassDedup: true)
        precondition(!reopened.hasNote && !reopened.hasTags)

        try edit(.note(reopened.id, "Draft source"))
        store.beginMetadataDraft(for: reopened.exactResourceURL)
        _ = store.requestTabClose(reopened.id)
        let duringDraft = store.openNewTab(urlString: source, bypassDedup: true)
        precondition(duringDraft.note == "Draft source")
        _ = store.requestTabClose(duringDraft.id)
        store.endMetadataDraft(for: reopened.exactResourceURL)
        precondition(!store.openNewTab(urlString: source, bypassDedup: true).hasNote)

        let collisionDir = try organizerDirectory(base, "resource-legacy-collision")
        let collisionState = collisionDir.appendingPathComponent("minibrowser_state.json")
        let otherTag = UUID()
        let first = BrowserTab(urlString: source, title: "First", tagIDs: [tag], note: "First legacy note")
        let second = BrowserTab(urlString: source, title: "Second", tagIDs: [otherTag], note: "Second legacy note")
        let encoder = JSONEncoder()
        let legacy: [String: Any] = [
            "tabs": try JSONSerialization.jsonObject(with: encoder.encode([first, second])),
            "activeTabID": second.id.uuidString, "checkedEntries": [], "adBlockMode": AdBlockMode.off.rawValue,
            "tabMetadataVersion": 1, "tagCatalog": [
                ["id": tag.uuidString, "name": "First"], ["id": otherTag.uuidString, "name": "Second"]
            ]
        ]
        let legacyData = try JSONSerialization.data(withJSONObject: legacy)
        try legacyData.write(to: collisionState)
        let collision = BrowserStore(documents: collisionDir)
        precondition(!collision.recoveryRequired)
        for id in [first.id, second.id] {
            precondition(collision.tab(withID: id)?.note == "First legacy note")
            precondition(collision.tab(withID: id)?.tagIDs == [tag, otherTag])
            precondition(collision.organizerRevision.alternateNotes(for: id) == ["Second legacy note"])
        }
        precondition(collision.removeDuplicateTabs() == 1)
        collision.flushSaveState()
        let savedCollision = BrowserStore(documents: collisionDir)
        let winningID = savedCollision.tabs[0].id
        precondition(savedCollision.tab(withID: winningID)?.note == "First legacy note")
        precondition(savedCollision.organizerRevision.alternateNotes(for: winningID) == ["Second legacy note"])
        let collisionArchive = collisionDir.appendingPathComponent("MiniCC-before-resource-metadata/minibrowser_state.json")
        let rollbackCollision = try Data(contentsOf: collisionArchive)
        precondition(rollbackCollision == legacyData)
        if let output {
            try archivedData.write(to: output.appendingPathComponent("rollback-v1.json"))
            try afterV2.write(to: output.appendingPathComponent("resource-v2.json"))
            try rollbackCollision.write(to: output.appendingPathComponent("collision-v1.json"))
        }
        print("Exact resource identity, ownership, lifecycle and rollback passed")
    }

    private static func verifyIncrementalIndexes(in base: URL) throws {
        let directory = try organizerDirectory(base, "incremental")
        let oracleDir = try organizerDirectory(base, "rebuild")
        var store = BrowserStore(documents: directory)
        let oracle = BrowserStore(documents: oracleDir)
        var seed: UInt64 = 0xC0FFEE
        func pick<T>(_ values: [T]) -> T {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return values[Int(seed >> 32) % values.count]
        }
        var known = Set<UUID>()
        func check(_ step: Int) {
            let current = store.tabs
            let ids = Set(current.map(\.id))
            let roots = Set(current.filter { $0.groupRootID == nil }.map(\.id))
            precondition(!ids.isEmpty && ids.count == current.count)
            precondition(current.allSatisfy { $0.groupRootID.map(roots.contains) ?? true })
            precondition(store.activeTabID.map(ids.contains) == true)
            // First replacement may select a new first tab and stamp its MRU.
            // Reapply the exact input once selection is valid for this set.
            oracle.replaceTabs(current)
            oracle.replaceTabs(current)
            precondition(oracle.tabs == current)
            known.formUnion(ids)
            precondition(store.duplicateTabCount == oracle.duplicateTabCount)
            for id in known {
                precondition(store.tab(withID: id) == current.first { $0.id == id })
                precondition(store.tab(withID: id) == oracle.tab(withID: id))
                precondition(store.childTabs(of: id) == oracle.childTabs(of: id))
                precondition(store.hasChildren(id) == oracle.hasChildren(id))
            }
            for tab in current {
                let url = tab.urlString
                precondition(store.bestExistingTab(matching: url) == oracle.bestExistingTab(matching: url))
                precondition(store.bestExistingTab(matching: url, excluding: tab.id) ==
                             oracle.bestExistingTab(matching: url, excluding: tab.id))
            }
            let a = store.tabListSnapshot(), b = oracle.tabListSnapshot()
            let collapsed = Set(current.prefix(3).map(\.id))
            let query = ["", "Việt", "VIỆT", "tiếng", "example", "🔎"][step % 6]
            let domain = step.isMultiple(of: 2) ? "" : "a.example"
            let matches = query.isEmpty ? nil : Set(b.search(query).map(\.id))
            let expected = b.clusters.flatMap { [$0.root] + $0.children }.filter {
                (matches?.contains($0.id) ?? true) && (domain.isEmpty || b.domain(for: $0) == domain)
            }
            let (rows, visible) = a.organizerRows(query: query, tag: nil, domain: domain)
            precondition(rows.map(\.id) == expected.map(\.id) && visible == Set(expected.map(\.id)))
            precondition(a.domains == b.domains)
            for hidden in [collapsed, collapsed, [], collapsed] {
                let actual = a.rows(filter: .domain, chip: domain, collapsed: hidden)
                let full = TabListSnapshot.flatRows(in: b.clusters(filter: .domain, chip: domain, activeRootID: nil),
                                                    collapsed: hidden)
                precondition(actual.count == full.count)
                for (row, reference) in zip(actual, full) {
                    // Selection timestamps are deliberately outside the display snapshot.
                    var display = row.tab
                    display.lastAccessedAt = reference.tab.lastAccessedAt
                    precondition(display == reference.tab && row.isChild == reference.isChild &&
                                 row.isExpanded == reference.isExpanded && row.childCount == reference.childCount)
                }
            }
            if step.isMultiple(of: 13) { store.trimTabProjections() }
        }

        let root = BrowserTab(urlString: "https://a.example/root", title: "Tiếng Việt")
        store.replaceTabs([root])
        _ = store.requestTabClose(root.id, undoable: true)
        check(0)
        precondition(store.undoLastAction())
        check(1)
        #if canImport(Combine)
        var publications = 0
        let subscription = store.objectWillChange.sink { _ in publications += 1 }
        defer { subscription.cancel() }
        store.updateMetadata(tabID: root.id, url: root.urlString, title: "Updated")
        precondition(publications == 1)
        store.updateMetadata(tabID: root.id, url: root.urlString, title: "Updated")
        precondition(publications == 1)
        #endif
        let adopted = store.openNewTab(urlString: "https://a.example/adopt", activate: false)
        let frozen = store.organizerRevision
        let child = store.openChildTab(urlString: adopted.urlString, from: root, activate: false)
        precondition(child.id == adopted.id && child.groupRootID == root.id)
        check(2)
        do {
            _ = try store.editOrganizer(.reparent([child.id], to: nil), at: frozen)
            preconditionFailure("Stale adoption intent")
        } catch BrowserStore.OrganizerError.stale {}
        precondition(store.undoLastAction())
        check(3)
        for step in 4..<164 {
            let all = store.tabs
            let roots = all.filter { $0.groupRootID == nil }
            let parent = pick(roots)
            let leaves = all.filter { !store.hasChildren($0.id) }
            let leaf = pick(leaves)
            let url = "https://a.example/\(step % 11)"
            switch pick(Array(0..<12)) {
            case 0, 1:
                _ = store.openNewTab(urlString: url, title: "Việt 🔎", activate: false, bypassDedup: true)
            case 2, 3:
                _ = store.openChildTab(urlString: url, from: parent, activate: true, bypassDedup: true)
            case 4:
                store.updateMetadata(tabID: leaf.id, url: url, title: "Tiếng Việt \(step)")
            case 5:
                if leaf.id != parent.id {
                    _ = try store.editOrganizer(.reparent([leaf.id], to: parent.id), at: store.organizerRevision)
                }
            case 6:
                if let child = all.first(where: { $0.groupRootID != nil }) {
                    _ = try store.editOrganizer(.promote(child.id), at: store.organizerRevision)
                }
            case 7:
                if let branch = roots.first(where: { store.hasChildren($0.id) }) {
                    _ = try store.editOrganizer(.dissolve(branch.id), at: store.organizerRevision)
                }
            case 8:
                store.detachChildTab(leaf.id)
            case 9:
                let close = store.requestTabClose(parent.id, undoable: true)
                if let close { precondition(store.confirmTabClose(close, choice: pick([.branch, .promote, .dissolve]))) }
                check(step)
                precondition(store.undoLastAction())
            case 10:
                _ = store.requestTabClose(leaf.id, staged: true)
                if step.isMultiple(of: 2) { store.undoPendingTabClose() } else { store.commitPendingTabCloses() }
            default:
                store.selectTab(leaf.id)
            }
            check(step)
            if step.isMultiple(of: 41) {
                store.flushSaveState()
                let restored = BrowserStore(documents: directory)
                precondition(restored.tabs == store.tabs && restored.activeTabID == store.activeTabID)
                store = restored
                check(step)
            }
        }
        _ = try store.editOrganizer(.createTag("Nhãn", assigningTo: store.tabs[0].id), at: store.organizerRevision)
        let tag = store.tagCatalog.last!.id
        let snapshot = store.tabListSnapshot()
        let tagged = snapshot.organizerRows(query: "NHÃN", tag: tag, domain: "")
        let expectedTagged = snapshot.clusters.flatMap { [$0.root] + $0.children }
            .filter { $0.exactResourceURL == store.tabs[0].exactResourceURL }.map(\.id)
        precondition(tagged.1 == Set(expectedTagged))
        precondition(tagged.0.map(\.id) == expectedTagged)
        let fresh = snapshot.rows(filter: .group, chip: tag.uuidString, collapsed: [])
        precondition(fresh.map(\.id) == expectedTagged)
        store.trimTabProjections()
        precondition(snapshot.rows(filter: .group, chip: tag.uuidString, collapsed: []).map(\.id) == fresh.map(\.id))
        print("Incremental/full index and projection oracle passed (seed 0xC0FFEE)")
    }

    private static func verifyTabIndex(in directory: URL) {
        let store = BrowserStore(documents: directory)
        let links = (0..<800).map { "https://example.org/link/\($0)" }
        precondition(store.importURLsFromText(links.joined(separator: "\n")) == 800)
        precondition(store.importURLsFromText(links.joined(separator: "\n")) == 0)
        let active = store.activeTab!
        let original = store.bestExistingTab(matching: links[90])!
        let duplicate = store.openChildTab(urlString: links[90] + "?utm_source=test", from: active,
                                           activate: false, bypassDedup: true)
        precondition(store.bestExistingTab(matching: links[90])?.id == duplicate.id)
        precondition(store.bestExistingTab(matching: links[90], excluding: duplicate.id)?.id == original.id)
        precondition(store.bestExistingTab(matching: links[90], activePiPTabID: original.id)?.id == original.id)

        func verifyAgainstScan() {
            let eligible = store.tabs.filter { !$0.isHome && !URLNormalizer.isDedupExempt($0.urlString) }
            precondition(store.duplicateTabCount == eligible.count - Set(eligible.map(\.normalizedKey)).count)
            for root in store.tabs where root.groupRootID == nil {
                precondition(store.childTabs(of: root.id) == store.tabs.filter { $0.groupRootID == root.id })
            }
        }

        verifyAgainstScan()
        let snapshot = store.tabListSnapshot()
        store.selectTab(original.id)
        precondition(store.tabListSnapshot() === snapshot)
        precondition(snapshot.clusters(filter: .all, chip: "", activeRootID: store.tabListActiveRootID).first?.id == original.id)
        store.updateMetadata(tabID: duplicate.id, url: duplicate.urlString, title: "Updated title")
        precondition(store.tabListSnapshot().search("updated title").only?.id == duplicate.id)
        precondition(store.duplicateTabCount == 1)
        let exempt = "https://www.google.com/search?q=test"
        store.updateMetadata(tabID: duplicate.id, url: exempt, title: "Search")
        _ = store.openNewTab(urlString: exempt, activate: false)
        precondition(store.bestExistingTab(matching: exempt) == nil && store.duplicateTabCount == 0)
        store.detachChildTab(duplicate.id)
        verifyAgainstScan()
        store.updateMetadata(tabID: duplicate.id, url: links[91], title: "Duplicate")
        precondition(store.duplicateTabCount == 1)
        let removalCount = store.removeDuplicateTabs()
        precondition(removalCount == 1)
        verifyAgainstScan()

        for tab in store.tabs.suffix(40) { _ = store.requestTabClose(tab.id, staged: true) }
        store.undoPendingTabClose()
        precondition(store.tabListSnapshot().count == store.tabs.count - 39)
        store.finishTabClosesAndFlush()
        verifyAgainstScan()
        let reopened = BrowserStore(documents: directory)
        precondition(reopened.tabs == store.tabs && reopened.duplicateTabCount == store.duplicateTabCount)
        precondition(reopened.activeTabID == original.id)
    }

    private static func verifyDeduplication(in directory: URL) throws {
        let store = BrowserStore(documents: directory)
        func assertGraph() {
            let roots = Set(store.tabs.filter { $0.groupRootID == nil }.map(\.id))
            precondition(store.tabs.allSatisfy { $0.groupRootID.map(roots.contains) ?? true })
        }

        let first = BrowserTab(urlString: "https://example.org/a", title: "A")
        let second = BrowserTab(urlString: "https://example.org/b", title: "B")
        let firstChild = BrowserTab(urlString: second.urlString, title: "B child", groupRootID: first.id, groupTag: "left")
        let secondChild = BrowserTab(urlString: first.urlString, title: "A child", groupRootID: second.id, groupTag: "right")
        let leaf = BrowserTab(urlString: "https://example.org/c", title: "C", groupRootID: second.id)
        store.replaceTabs([first, firstChild, second, secondChild, leaf])
        store.selectTab(first.id)
        var closed: [UUID] = []
        store.onTabClosed = { [weak store] id in
            precondition(store?.tabs.contains { $0.id == id } == false)
            closed.append(id)
        }
        precondition(store.removeDuplicateTabs(activePiPTabID: secondChild.id) == 2)
        precondition(closed == [first.id, second.id])
        precondition(store.activeTabID == secondChild.id)
        precondition(store.tabs.first { $0.id == secondChild.id }?.groupRootID == nil)
        precondition(store.tabs.first { $0.id == firstChild.id }?.groupRootID == secondChild.id)
        precondition(store.tabs.first { $0.id == leaf.id }?.groupRootID == secondChild.id)
        precondition(store.tabs.map(\.groupTag) == ["left", "right", nil])
        assertGraph()
        let once = store.tabs
        precondition(store.removeDuplicateTabs() == 0 && store.tabs == once)

        let duplicateOfParent = BrowserTab(urlString: first.urlString, title: "Duplicate",
                                           groupRootID: first.id, groupTag: "promoted", wasAdopted: true)
        store.replaceTabs([first, duplicateOfParent])
        store.selectTab(first.id)
        precondition(store.removeDuplicateTabs() == 1)
        precondition(store.activeTabID == duplicateOfParent.id)
        precondition(store.tabs.first?.groupRootID == nil && store.tabs.first?.wasAdopted == nil)

        // Deterministic fixtures with multiple branches and linked groups.
        var seed: UInt64 = 42
        func next(_ modulus: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 32) % UInt64(modulus))
        }
        for _ in 0..<100 {
            let roots = (0..<12).map { index in
                BrowserTab(urlString: "https://example.org/\(next(28))", title: "Root \(index)")
            }
            let children = (0..<36).map { index in
                BrowserTab(urlString: "https://example.org/\(next(28))", title: "Child \(index)",
                           groupRootID: roots[next(roots.count)].id, groupTag: next(2) == 0 ? nil : "tag")
            }
            store.replaceTabs(roots + children)
            let before = store.tabs
            let pip = before[next(before.count)]
            store.selectTab(before[next(before.count)].id)
            let expected = Set(before.map(\.normalizedKey)).count
            precondition(store.removeDuplicateTabs(activePiPTabID: pip.id) == before.count - expected)
            precondition(store.tabs.count == expected && store.tabs.contains { $0.id == pip.id })
            precondition(store.activeTab != nil)
            assertGraph()
        }
        store.flushSaveState()
        let reopened = BrowserStore(documents: directory)
        precondition(!reopened.recoveryRequired && reopened.tabs == store.tabs)
    }

}


private extension Array {
    var only: Element? { count == 1 ? first : nil }
}

extension StateRegression {
    private static func organizerDirectory(_ base: URL, _ name: String) throws -> URL {
        let directory = base.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private static func verifyPhaseOne(in base: URL, fixture: URL?) throws {
        let dir = try organizerDirectory(base, "phase-one")
        let store = BrowserStore(documents: dir)
        let a = BrowserTab(urlString: "https://example.test/path#A", title: "A")
        let b = BrowserTab(urlString: "https://example.test/b", title: "B")
        let c = BrowserTab(urlString: "https://example.test/c", title: "C")
        store.replaceTabs([a, b, c])
        store.selectTab(a.id)

        @discardableResult
        func edit(_ edit: BrowserStore.OrganizerEdit) throws -> BrowserStore.OrganizerUndo {
            try store.editOrganizer(edit, at: store.organizerRevision)!
        }
        func stale(_ action: () throws -> Void) throws {
            let tabs = store.tabs
            let catalog = store.tagCatalog
            do {
                try action()
                preconditionFailure("Accepted stale Organizer intent")
            } catch BrowserStore.OrganizerError.stale {
                precondition(store.tabs == tabs && store.tagCatalog == catalog)
            }
        }

        try edit(.createTag("First"))
        let tag = store.tagCatalog.last!.id
        let intent = store.organizerRevision
        let add = BrowserStore.OrganizerEdit.membership([a.id], add: [tag], remove: [])
        store.updateMetadata(tabID: a.id, url: "https://example.test/path#B", title: "Changed")
        try stale { _ = try store.saveTabNote("draft", on: a.id, at: intent) }
        try stale { _ = try store.editOrganizer(add, at: intent) }
        let editor = store.organizerRevision
        let rename = try edit(.renameTag(tag, "Renamed"))
        try stale { _ = try store.editOrganizer(add, at: editor) }
        try edit(.createTag("Second"))
        let second = store.tagCatalog.last!.id
        try store.undoOrganizer(rename)
        precondition(store.tagCatalog.map(\.name) == ["First", "Second"])
        let membership = try edit(add)
        try edit(.membership([a.id], add: [second], remove: []))
        try stale { try store.undoOrganizer(membership) }
        let beforeDelete = store.organizerRevision
        let deletion = try edit(.deleteTag(tag))
        try stale { _ = try store.editOrganizer(add, at: beforeDelete) }
        let remove = try edit(.membership([a.id], add: [], remove: [second]))
        try stale { try store.undoOrganizer(deletion) }
        try store.undoOrganizer(remove)
        try store.undoOrganizer(deletion)
        try edit(.note(a.id, "Local note"))

        let visible: Set<UUID> = [a.id, b.id, c.id]
        let filter = OrganizerFilterContext(query: "", tag: nil, domain: "")
        let drag = OrganizerDragPlanner.makeSession(draggedID: a.id, selected: [], visibleIDs: visible,
                                                     filterContext: filter, store: store)
        func drop() -> OrganizerDragDecision {
            OrganizerDragPlanner.evaluate(session: drag, destination: .root(b.id), store: store,
                                          currentVisibleIDs: visible, currentFilterContext: filter)
        }
        store.updateMetadata(tabID: c.id, url: c.urlString, title: "Other")
        precondition(drop() == .valid(targets: [a.id], destination: .root(b.id)))
        let move = try store.editOrganizer(.reparent([a.id], to: b.id), at: drag.revision)!
        if case .blocked = drop() {} else { preconditionFailure("Moved source") }
        let sibling = try edit(.reparent([c.id], to: b.id))
        try stale { try store.undoOrganizer(move) }
        try store.undoOrganizer(sibling)
        try edit(.note(a.id, "Preserved"))
        try store.undoOrganizer(move)
        precondition(store.tab(withID: a.id)?.note == "Preserved")
        let old = store.organizerRevision
        _ = store.requestTabClose(b.id, undoable: false)
        precondition(store.tab(withID: b.id) == nil)
        if case .blocked = drop() {} else { preconditionFailure("Closed destination") }
        try stale { _ = try store.editOrganizer(.reparent([a.id], to: b.id), at: old) }
        try stale { _ = try store.saveTabNote("closed", on: b.id, at: old) }

        try edit(.reparent([a.id], to: c.id))
        let folder = BookmarkFolder(name: "Root")
        let child = BookmarkFolder(name: "Child", parentID: folder.id)
        store.bookmarkFolders = [folder, child]
        precondition(store.addBookmark(title: "Saved", urlString: c.urlString, folderID: child.id))
        store.checkedEntries = [CheckedEntry(normalizedURL: c.normalizedKey, displayURL: c.urlString, note: "Checked")]
        store.flushSaveState()
        let path = dir.appendingPathComponent("minibrowser_state.json")
        let bytes = try Data(contentsOf: path)
        if let fixture { try bytes.write(to: fixture.appendingPathExtension("phase1")) }
        store.showTabMetadataIndicators.toggle()
        store.flushSaveState()
        let backup = try Data(contentsOf: path.appendingPathExtension("bak"))
        precondition(backup == bytes)
        let partial = Data(bytes.prefix(bytes.count / 2))
        try partial.write(to: path)
        let restored = BrowserStore(documents: dir)
        precondition(restored.recoveryRequired)
        restored.flushSaveState()
        let untouched = try Data(contentsOf: path)
        precondition(untouched == partial)
        restored.restoreBackup()
        precondition(!restored.recoveryRequired && restored.activeTabID == a.id)
        precondition(restored.tabs == store.tabs && restored.tagCatalog == store.tagCatalog)
        precondition(restored.bookmarkFolders == store.bookmarkFolders && restored.bookmarks == store.bookmarks)
        precondition(restored.checkedEntries == store.checkedEntries)
        precondition(restored.showTabMetadataIndicators != store.showTabMetadataIndicators)
    }

    private static func verifyOrganizer(in base: URL, fixture: URL? = nil) throws {
        try verifyPhaseOne(in: base, fixture: fixture)
        let directory = try organizerDirectory(base, "ea")
        let state = directory.appendingPathComponent("minibrowser_state.json")
        let backup = directory.appendingPathComponent("MiniCC-before-tab-metadata/minibrowser_state.json")
        let root = BrowserTab(urlString: "https://example.org/root", title: "Root", groupTag: "Hồ sơ")
        let leaf = BrowserTab(urlString: "https://example.org/leaf", title: "Leaf", groupRootID: root.id, groupTag: "hồ sơ")
        let other = BrowserTab(urlString: "https://example.org/other", title: "Other", groupTag: "Hồ sơ")
        let root2 = BrowserTab(urlString: "https://example.org/root2", title: "Root 2")
        let blank = BrowserTab(urlString: "https://example.org/blank", title: "Blank", groupTag: " ")
        let checked = CheckedEntry(normalizedURL: leaf.normalizedKey, displayURL: leaf.urlString, note: "Checked note")
        let originalTabs = [root, leaf, other, root2, blank]
        let legacy = try JSONSerialization.data(withJSONObject: [
            "tabs": JSONSerialization.jsonObject(with: JSONEncoder().encode(originalTabs)),
            "activeTabID": leaf.id.uuidString,
            "adBlockMode": AdBlockMode.light.rawValue,
            "checkedEntries": JSONSerialization.jsonObject(with: JSONEncoder().encode([checked])),
            "customGroups": ["Hồ sơ", "hồ sơ", "Chưa dùng"],
            "visitedHashes": [:]
        ], options: .sortedKeys)
        try legacy.write(to: state)

        // Backup read failure must leave the source untouched and block writes.
        let previousBackup = state.appendingPathExtension("bak")
        try FileManager.default.createDirectory(at: previousBackup, withIntermediateDirectories: false)
        let blocked = BrowserStore(documents: directory)
        precondition(blocked.recoveryRequired)
        blocked.flushSaveState()
        let blockedBytes = try Data(contentsOf: state)
        precondition(blockedBytes == legacy)
        try FileManager.default.removeItem(at: previousBackup)

        // Simulate a changed primary after archive creation but before the
        // atomic write. Retry from the untouched pre-EA backup.
        let foreignBytes = Data("interrupted".utf8)
        let interrupted = BrowserStore(documents: directory, beforeSnapshotEncoding: {
            try! foreignBytes.write(to: state, options: .atomic)
        })
        precondition(interrupted.recoveryRequired)
        let archived = try Data(contentsOf: backup)
        precondition(archived == legacy)
        try archived.write(to: state, options: .atomic)

        let store = BrowserStore(documents: directory)
        precondition(!store.recoveryRequired && store.activeTabID == leaf.id && store.checkedEntries == [checked])
        precondition(store.tabs.map(\.id) == originalTabs.map(\.id))
        precondition(store.tabs.map(\.urlString) == originalTabs.map(\.urlString))
        precondition(store.tabs.map(\.title) == originalTabs.map(\.title))
        precondition(store.tabs.map(\.groupRootID) == originalTabs.map(\.groupRootID))
        precondition(store.tabs.map(\.wasAdopted) == originalTabs.map(\.wasAdopted))
        precondition(store.tabs.allSatisfy { $0.groupTag == nil })
        precondition(store.tagCatalog.map(\.name) == ["Hồ sơ", "hồ sơ", "Chưa dùng", " "])
        precondition(store.tab(withID: root.id)?.tagIDs == store.tab(withID: other.id)?.tagIDs)
        precondition(store.tab(withID: root.id)?.tagIDs != store.tab(withID: leaf.id)?.tagIDs)
        precondition(store.tab(withID: root2.id)?.tagIDs == nil)
        let relaunched = BrowserStore(documents: directory)
        precondition(relaunched.tagCatalog == store.tagCatalog && relaunched.tabs == store.tabs)

        @discardableResult
        func apply(_ edit: BrowserStore.OrganizerEdit) throws -> BrowserStore.OrganizerUndo? {
            try store.editOrganizer(edit, at: store.organizerRevision)
        }
        func reject(_ edit: BrowserStore.OrganizerEdit, at revision: BrowserStore.OrganizerRevision? = nil) {
            let before = store.tabs
            do {
                _ = try store.editOrganizer(edit, at: revision ?? store.organizerRevision)
                preconditionFailure("Organizer accepted invalid transaction")
            } catch {
                precondition(store.tabs == before)
            }
        }

        reject(.createTag("   "))
        reject(.createTag("  HỒ SƠ  "))
        try apply(.createTag("Tiếng Việt"))
        let tag = store.tagCatalog.last!.id
        try apply(.renameTag(tag, "Việc cần làm"))
        precondition(store.tagCatalog.last?.id == tag)
        let beforeTags = store.tabs
        let assigned = try apply(.membership([root.id, leaf.id, other.id], add: [tag], remove: []))!
        precondition(store.tab(withID: root.id)?.tagIDs?.count == 2)
        let noOp = try apply(.membership([root.id], add: [tag], remove: []))
        precondition(noOp == nil)
        let filtered = store.tabListSnapshot().clusters(filter: .group, chip: tag.uuidString, activeRootID: nil)
        precondition(Set(filtered.flatMap { [$0.root.id] + $0.children.map(\.id) }) == [root.id, leaf.id, other.id])
        reject(.membership([root.id, UUID()], add: [], remove: [tag]))
        let stale = store.organizerRevision
        try store.undoOrganizer(assigned)
        precondition(store.tabs == beforeTags)
        reject(.membership([root.id], add: [tag], remove: []), at: stale)
        try apply(.membership([leaf.id], add: [tag], remove: []))
        let childOnly = store.tabListSnapshot().clusters(filter: .group, chip: tag.uuidString, activeRootID: nil)
        precondition(childOnly.map(\.root.id) == [leaf.id] && childOnly.first?.children.isEmpty == true)
        let beforeDelete = store.tabs
        let deletion = try apply(.deleteTag(tag))!
        precondition(store.tabs.count == originalTabs.count && !store.tagCatalog.contains { $0.id == tag })
        precondition(store.tabs.map(\.groupRootID) == originalTabs.map(\.groupRootID))
        try store.undoOrganizer(deletion)
        precondition(store.tabs == beforeDelete && store.tagCatalog.last?.id == tag)
        try apply(.membership([leaf.id], add: [], remove: [tag]))
        precondition(store.tab(withID: leaf.id)?.tagIDs?.contains(tag) == false)

        try apply(.note(leaf.id, "Tab note"))
        let withNote = store.tabListSnapshot()
        let noteIntent = store.organizerRevision
        let noteUndo = try store.saveTabNote("Edited", on: leaf.id, at: noteIntent)!
        precondition(store.tabListSnapshot() === withNote)
        precondition(store.checkedEntries == [checked])
        do {
            _ = try store.saveTabNote("Stale", on: leaf.id, at: noteIntent)
            preconditionFailure("Stale note was accepted")
        } catch {}
        try store.undoOrganizer(noteUndo)
        precondition(store.tab(withID: leaf.id)?.note == "Tab note")
        try apply(.note(leaf.id, ""))
        precondition(store.tab(withID: leaf.id)?.note == nil)

        reject(.reparent([root.id], to: root.id))
        reject(.reparent([root.id], to: leaf.id))
        reject(.reparent([root.id, other.id], to: root2.id))
        let beforeGraph = store.tabs
        let move = try apply(.reparent([leaf.id, other.id], to: root2.id))!
        precondition(store.childTabs(of: root2.id).map(\.id) == [leaf.id, other.id])
        precondition(store.tab(withID: leaf.id)?.wasAdopted == true && !store.isNewChild(leaf.id))
        precondition(store.tabs.map(\.id) == beforeGraph.map(\.id))
        try store.undoOrganizer(move)
        precondition(store.tabs == beforeGraph)
        try apply(.reparent([leaf.id], to: nil))
        precondition(store.tab(withID: leaf.id)?.groupRootID == nil)
        try apply(.reparent([leaf.id, other.id], to: root.id))
        let beforePromotion = store.tabs
        let promoted = try apply(.promote(other.id))!
        precondition(store.childTabs(of: other.id).map(\.id) == [root.id, leaf.id])
        precondition(store.childTabs(of: other.id).allSatisfy { $0.wasAdopted == true && !store.isNewChild($0.id) })
        try store.undoOrganizer(promoted)
        precondition(store.tabs == beforePromotion)
        try apply(.dissolve(root.id))
        precondition(store.tabs.allSatisfy { $0.groupRootID == nil })

        try apply(.membership([leaf.id], add: [tag], remove: []))
        let unrelatedUndo = try apply(.note(leaf.id, "Undo this"))!
        store.updateMetadata(tabID: other.id, url: other.urlString, title: "Unrelated change")
        try store.undoOrganizer(unrelatedUndo)
        precondition(store.tab(withID: leaf.id)?.note == nil)
        precondition(store.tab(withID: other.id)?.title == "Unrelated change")
        let staleUndo = try apply(.note(leaf.id, "Earlier"))!
        try apply(.note(leaf.id, "Keep this"))
        do {
            try store.undoOrganizer(staleUndo)
            preconditionFailure("Stale Undo was accepted")
        } catch {}
        precondition(store.tab(withID: leaf.id)?.note == "Keep this")
        let beforeClose = store.tab(withID: leaf.id)
        _ = store.requestTabClose(leaf.id, staged: true, undoable: true)
        precondition(store.pendingDeletedIDs.contains(leaf.id))
        reject(.reparent([other.id], to: root2.id))
        reject(.membership([leaf.id, other.id], add: [], remove: [tag]))
        try apply(.note(other.id, "Allowed during a pending close"))
        store.undoPendingTabClose()
        precondition(store.tab(withID: leaf.id) == beforeClose)
        _ = store.requestTabClose(leaf.id, undoable: true)
        precondition(store.tab(withID: leaf.id) == nil)
        reject(.note(leaf.id, "Closed tab"))
        _ = store.undoLastAction()
        precondition(store.tab(withID: leaf.id) == beforeClose)

        let duplicate = store.openNewTab(urlString: leaf.urlString, title: "Duplicate", activate: false, bypassDedup: true)
        precondition(store.tab(withID: duplicate.id)?.note == "Keep this")
        try apply(.note(duplicate.id, "Second source"))
        precondition(store.tab(withID: leaf.id)?.note == "Second source")
        try apply(.membership([duplicate.id], add: [store.tagCatalog[0].id], remove: []))
        let removed = store.removeDuplicateTabs()
        precondition(removed == 1)
        let merged = store.tabs.first { $0.urlString == leaf.urlString }!
        precondition(merged.note == "Second source")
        precondition(Set(merged.tagIDs ?? []).count == 3)
        let catalog = store.tagCatalog
        let imported = store.importURLsFromText("https://example.invalid/new")
        precondition(imported == 1 && store.tagCatalog == catalog)
        store.showTabMetadataIndicators = false
        store.flushSaveState()
        let saved = try Data(contentsOf: state)
        let final = BrowserStore(documents: directory)
        precondition(final.tabs == store.tabs && final.tagCatalog == store.tagCatalog && !final.showTabMetadataIndicators)
        let stillArchived = try Data(contentsOf: backup)
        precondition(stillArchived == legacy)
        if let fixture { try saved.write(to: fixture, options: .atomic) }

        // Recover the first EA state after a corrupt primary and reject bad references.
        var bad = try JSONSerialization.jsonObject(with: saved) as! [String: Any]
        var badTabs = bad["tabs"] as! [[String: Any]]
        badTabs[0]["tagIDs"] = [UUID().uuidString]
        bad["tabs"] = badTabs
        let badBytes = try JSONSerialization.data(withJSONObject: bad)
        try badBytes.write(to: state, options: .atomic)
        let recovery = BrowserStore(documents: directory)
        precondition(recovery.recoveryRequired)
        recovery.restoreBackup()
        precondition(!recovery.recoveryRequired && recovery.tabs.map(\.id) == originalTabs.map(\.id))

        // Malformed legacy types enter recovery and leave bytes available.
        var malformed = try JSONSerialization.jsonObject(with: legacy) as! [String: Any]
        var malformedTabs = malformed["tabs"] as! [[String: Any]]
        malformedTabs[0]["groupTag"] = ["unexpected"]
        malformed["tabs"] = malformedTabs
        let malformedBytes = try JSONSerialization.data(withJSONObject: malformed)
        try malformedBytes.write(to: state, options: .atomic)
        let malformedStore = BrowserStore(documents: directory)
        precondition(malformedStore.recoveryRequired)
        malformedStore.flushSaveState()
        let unchanged = try Data(contentsOf: state)
        precondition(unchanged == malformedBytes)
        // EA-P1: Dissolve keeps all tabs & metadata, rejects staged close & stale revision, supports Undo & relaunch.
        let p1Dir = try organizerDirectory(base, "ea-p1-dissolve")
        let p1Store = BrowserStore(documents: p1Dir)
        let p1Root = BrowserTab(urlString: "https://example.org/p1-root", title: "Root", groupTag: "LegacyRoot")
        let p1ChildA = BrowserTab(urlString: "https://example.org/p1-a", title: "Child A", groupRootID: p1Root.id, groupTag: "LegacyA")
        let p1ChildB = BrowserTab(urlString: "https://example.org/p1-b", title: "Child B", groupRootID: p1Root.id, groupTag: "LegacyB")
        let p1Other = BrowserTab(urlString: "https://example.org/p1-other", title: "Other")
        p1Store.replaceTabs([p1Root, p1ChildA, p1ChildB, p1Other])
        _ = try p1Store.editOrganizer(.createTag("KeepTag"), at: p1Store.organizerRevision)
        let keepTagID = p1Store.tagCatalog[0].id
        _ = try p1Store.editOrganizer(.membership([p1Root.id, p1ChildA.id], add: [keepTagID], remove: []), at: p1Store.organizerRevision)
        _ = try p1Store.editOrganizer(.note(p1ChildA.id, "KeepNoteA"), at: p1Store.organizerRevision)
        _ = try p1Store.editOrganizer(.note(p1Root.id, "KeepNoteRoot"), at: p1Store.organizerRevision)

        // Staged pending close must block .dissolve WITHOUT deleting or finalizing the staged tab.
        _ = p1Store.requestTabClose(p1Other.id, staged: true, undoable: true)
        precondition(p1Store.pendingDeletedIDs.contains(p1Other.id))
        let tabsBeforeRejectedDissolve = p1Store.tabs
        var pendingRejected = false
        do {
            _ = try p1Store.editOrganizer(.dissolve(p1Root.id), at: p1Store.organizerRevision)
        } catch BrowserStore.OrganizerError.pending {
            pendingRejected = true
        }
        precondition(pendingRejected)
        precondition(p1Store.pendingDeletedIDs.contains(p1Other.id))
        precondition(p1Store.tabs == tabsBeforeRejectedDissolve)
        p1Store.undoPendingTabClose()
        precondition(!p1Store.pendingDeletedIDs.contains(p1Other.id))

        // Stale revision must reject without mutating graph.
        let detach = try p1Store.editOrganizer(.reparent([p1ChildA.id], to: nil), at: p1Store.organizerRevision)!
        let staleRev = p1Store.organizerRevision
        try p1Store.undoOrganizer(detach)
        var staleRejected = false
        do {
            _ = try p1Store.editOrganizer(.dissolve(p1Root.id), at: staleRev)
        } catch BrowserStore.OrganizerError.stale {
            staleRejected = true
        }
        precondition(staleRejected)
        precondition(p1Store.tab(withID: p1ChildA.id)?.groupRootID == p1Root.id)

        // Valid dissolve preserves all identities, groupTag, tagIDs and notes; Undo restores exact graph.
        let dissolveUndo = try p1Store.editOrganizer(.dissolve(p1Root.id), at: p1Store.organizerRevision)
        precondition(p1Store.tabs.count == 4)
        precondition(p1Store.tab(withID: p1Root.id)?.groupRootID == nil)
        precondition(p1Store.tab(withID: p1ChildA.id)?.groupRootID == nil)
        precondition(p1Store.tab(withID: p1ChildB.id)?.groupRootID == nil)
        precondition(p1Store.tab(withID: p1Root.id)?.groupTag == "LegacyRoot")
        precondition(p1Store.tab(withID: p1ChildA.id)?.groupTag == "LegacyA")
        precondition(p1Store.tab(withID: p1ChildB.id)?.groupTag == "LegacyB")
        precondition(p1Store.tab(withID: p1Root.id)?.tagIDs == [keepTagID])
        precondition(p1Store.tab(withID: p1ChildA.id)?.tagIDs == [keepTagID])
        precondition(p1Store.tab(withID: p1Root.id)?.note == "KeepNoteRoot")
        precondition(p1Store.tab(withID: p1ChildA.id)?.note == "KeepNoteA")

        // Undo at valid revision restores parent-child links.
        precondition(dissolveUndo != nil)
        try p1Store.undoOrganizer(dissolveUndo!)
        precondition(p1Store.tab(withID: p1ChildA.id)?.groupRootID == p1Root.id)
        precondition(p1Store.tab(withID: p1ChildB.id)?.groupRootID == p1Root.id)

        // Dissolve again, persist and relaunch.
        _ = try p1Store.editOrganizer(.dissolve(p1Root.id), at: p1Store.organizerRevision)
        p1Store.flushSaveState()
        let p1Relaunch = BrowserStore(documents: p1Dir)
        precondition(p1Relaunch.tabs.count == 4)
        precondition(p1Relaunch.tab(withID: p1ChildA.id)?.groupRootID == nil)
        precondition(p1Relaunch.tab(withID: p1ChildB.id)?.groupRootID == nil)
        precondition(p1Relaunch.tab(withID: p1ChildA.id)?.groupTag == "LegacyA")
        precondition(p1Relaunch.tab(withID: p1ChildA.id)?.tagIDs == [keepTagID])
        precondition(p1Relaunch.tab(withID: p1ChildA.id)?.note == "KeepNoteA")
        precondition(p1Relaunch.tab(withID: p1Root.id)?.note == "KeepNoteRoot")
        // EA-P1.1 v2: URL-bar tab note reuse (create/update/delete/stale/isolation) on parent & child
        let noteStore = BrowserStore(documents: try organizerDirectory(base, "ea-p11-note"))
        let noteParent = BrowserTab(urlString: "https://example.test/p11-parent", title: "P11 Parent")
        let noteChild = BrowserTab(urlString: "https://example.test/p11-child", title: "P11 Child", groupRootID: noteParent.id)
        noteStore.replaceTabs([noteParent, noteChild])
        noteStore.selectTab(noteChild.id)
        let beforeChildNote = noteStore.organizerRevision
        let createdChildNote = try noteStore.saveTabNote("Ghi chu con", on: noteChild.id, at: beforeChildNote)
        precondition(createdChildNote != nil && noteStore.tab(withID: noteChild.id)?.note == "Ghi chu con")
        precondition(noteStore.tab(withID: noteParent.id)?.note == nil)
        let createdParentNote = try noteStore.saveTabNote("Ghi chu me", on: noteParent.id, at: noteStore.organizerRevision)
        precondition(createdParentNote != nil && noteStore.tab(withID: noteParent.id)?.note == "Ghi chu me")
        do {
            _ = try noteStore.saveTabNote("Xung dot", on: noteChild.id, at: beforeChildNote)
            preconditionFailure("Expected stale note save rejection")
        } catch {
            precondition(noteStore.tab(withID: noteChild.id)?.note == "Ghi chu con")
        }
        _ = try noteStore.saveTabNote("Ghi chu con sua", on: noteChild.id, at: noteStore.organizerRevision)
        precondition(noteStore.tab(withID: noteChild.id)?.note == "Ghi chu con sua")
        _ = try noteStore.saveTabNote("   ", on: noteChild.id, at: noteStore.organizerRevision)
        precondition(noteStore.tab(withID: noteChild.id)?.note == nil && noteStore.tab(withID: noteParent.id)?.note == "Ghi chu me")

        // EA-P1.1 v2: UN-01 close-with-Undo restore intent (active checked, active child in branch, background lazy, rapid switch)
        let unStore = BrowserStore(documents: try organizerDirectory(base, "ea-p11-un01"))
        let unA = BrowserTab(urlString: "https://example.test/un-a", title: "UN A")
        let unParent = BrowserTab(urlString: "https://example.test/un-parent", title: "UN Parent")
        let unChild = BrowserTab(urlString: "https://example.test/un-child", title: "UN Child", groupRootID: unParent.id)
        let unOther = BrowserTab(urlString: "https://example.test/un-other", title: "UN Other")
        unStore.replaceTabs([unA, unParent, unChild, unOther])
        unStore.selectTab(unA.id)
        let unNow = ProcessInfo.processInfo.systemUptime
        precondition(unStore.requestTabClose(unA.id, checkedURL: unA.urlString, undoable: true) == nil)
        let checkedUndoID = unStore.contentFeedback.actionID!
        unStore.presentUndoFeedback(checkedUndoID, on: .browser, at: unNow)
        precondition(unStore.checkedEntry(for: unA.urlString) != nil)
        precondition(unStore.undoLastAction(id: checkedUndoID, on: .browser, at: unNow + 1.0))
        precondition(unStore.activeTabID == unA.id && unStore.checkedEntry(for: unA.urlString) == nil)
        precondition(unStore.hasRestoredPage(for: unA.id, url: unA.urlString))
        precondition(unStore.takeRestoredPage(for: unA.id, url: unA.urlString)?.matches(tabID: unA.id, url: unA.urlString) == true)
        precondition(!unStore.hasRestoredPage(for: unA.id, url: unA.urlString))
        precondition(unStore.takeRestoredPage(for: unA.id, url: unA.urlString) == nil)

        unStore.selectTab(unChild.id)
        let branchReq = unStore.requestTabClose(unParent.id, undoable: true)!
        precondition(unStore.confirmTabClose(branchReq, choice: .branch))
        let branchUndoID = unStore.contentFeedback.actionID!
        unStore.presentUndoFeedback(branchUndoID, on: .browser, at: unNow)
        precondition(unStore.undoLastAction(id: branchUndoID, on: .browser, at: unNow + 1.0))
        precondition(unStore.activeTabID == unChild.id && unStore.tab(withID: unChild.id)?.groupRootID == unParent.id)
        precondition(!unStore.hasRestoredPage(for: unParent.id, url: unParent.urlString))
        precondition(unStore.takeRestoredPage(for: unChild.id, url: unChild.urlString)?.matches(tabID: unChild.id, url: unChild.urlString) == true)

        unStore.selectTab(unA.id)
        precondition(unStore.requestTabClose(unOther.id, undoable: true) == nil)
        let bgUndoID = unStore.contentFeedback.actionID!
        unStore.presentUndoFeedback(bgUndoID, on: .browser, at: unNow)
        precondition(unStore.undoLastAction(id: bgUndoID, on: .browser, at: unNow + 1.0))
        precondition(unStore.activeTabID == unA.id && unStore.tab(withID: unOther.id) != nil)
        precondition(unStore.takeRestoredPage(for: unOther.id, url: unOther.urlString) == nil)

        unStore.selectTab(unOther.id)
        precondition(unStore.requestTabClose(unOther.id, undoable: true) == nil)
        let rapidUndoID = unStore.contentFeedback.actionID!
        unStore.presentUndoFeedback(rapidUndoID, on: .browser, at: unNow)
        precondition(unStore.undoLastAction(id: rapidUndoID, on: .browser, at: unNow + 1.0))
        unStore.selectTab(unA.id)
        precondition(unStore.hasRestoredPage(for: unOther.id, url: unOther.urlString))
        precondition(unStore.takeRestoredPage(for: unOther.id, url: unOther.urlString)?.matches(tabID: unOther.id, url: unOther.urlString) == true)

        // EA-P1.1 v2: InitialLoadPlanner lifecycle seam (Smart Back preservation, rule gate, restore isolation, pending close)
        let freshChildPending = PendingInitialLoad(tabID: unChild.id, expectedURL: unChild.urlString, newChild: true, restoreIntent: false)
        precondition(InitialLoadPlanner.decide(
            pending: freshChildPending, currentURL: unChild.urlString, isHome: false, isPendingDeleted: false,
            isPresented: true, isLoading: false, isBlank: true, rulesReady: true, hasRestoredPage: false
        ) == .load(restoring: false, markInitialChild: true))
        precondition(InitialLoadPlanner.decide(
            pending: freshChildPending, currentURL: unChild.urlString, isHome: false, isPendingDeleted: false,
            isPresented: false, isLoading: false, isBlank: true, rulesReady: true, hasRestoredPage: false
        ) == .waitForForeground)
        precondition(InitialLoadPlanner.decide(
            pending: freshChildPending, currentURL: unChild.urlString, isHome: false, isPendingDeleted: false,
            isPresented: true, isLoading: false, isBlank: true, rulesReady: false, hasRestoredPage: false
        ) == .waitForRules)
        precondition(InitialLoadPlanner.decide(
            pending: freshChildPending, currentURL: "https://example.test/changed", isHome: false, isPendingDeleted: false,
            isPresented: true, isLoading: false, isBlank: true, rulesReady: true, hasRestoredPage: false
        ) == .load(restoring: false, markInitialChild: false))
        precondition(InitialLoadPlanner.decide(
            pending: freshChildPending, currentURL: unChild.urlString, isHome: false, isPendingDeleted: false,
            isPresented: true, isLoading: false, isBlank: true, rulesReady: true, hasRestoredPage: true
        ) == .load(restoring: true, markInitialChild: false))
        precondition(InitialLoadPlanner.decide(
            pending: nil, currentURL: unA.urlString, isHome: false, isPendingDeleted: false,
            isPresented: true, isLoading: false, isBlank: true, rulesReady: true, hasRestoredPage: false
        ) == .skip)
        precondition(InitialLoadPlanner.decide(
            pending: freshChildPending, currentURL: unChild.urlString, isHome: false, isPendingDeleted: true,
            isPresented: true, isLoading: false, isBlank: true, rulesReady: true, hasRestoredPage: false
        ) == .skip)
        precondition(InitialLoadPlanner.decide(
            pending: freshChildPending, currentURL: unChild.urlString, isHome: false, isPendingDeleted: false,
            isPresented: true, isLoading: false, isBlank: false, rulesReady: true, hasRestoredPage: false
        ) == .skip)

        // EA-DIAG-PREF (1.4.4.6 / 1040409): Diagnostics mode preference persistence (default TRACE,
        // exact TRACE/LIGHT/OFF persistence across relaunch, invalid fallback to TRACE, no overwrite of legacy LIGHT/OFF).
        precondition(BrowserStore.resolveDiagnosticsMode(storedRawValue: nil) == .trace)
        precondition(BrowserStore.resolveDiagnosticsMode(storedRawValue: "") == .trace)
        precondition(BrowserStore.resolveDiagnosticsMode(storedRawValue: "INVALID") == .trace)
        precondition(BrowserStore.resolveDiagnosticsMode(storedRawValue: "TRACE") == .trace)
        precondition(BrowserStore.resolveDiagnosticsMode(storedRawValue: "LIGHT") == .light)
        precondition(BrowserStore.resolveDiagnosticsMode(storedRawValue: "OFF") == .off)

        do {
            let diagPrefKey = BrowserStore.diagnosticsModeDefaultsKey
            let prevDiagPref = UserDefaults.standard.object(forKey: diagPrefKey)
            defer {
                if let prevDiagPref {
                    UserDefaults.standard.set(prevDiagPref, forKey: diagPrefKey)
                } else {
                    UserDefaults.standard.removeObject(forKey: diagPrefKey)
                }
            }
            let diagPrefDir = try organizerDirectory(base, "ea-diag-pref")
            // Fresh/no-key defaults to TRACE and does not rewrite UserDefaults on bootstrap
            UserDefaults.standard.removeObject(forKey: diagPrefKey)
            let diagFreshStore = BrowserStore(documents: diagPrefDir)
            precondition(diagFreshStore.diagnosticsMode == .trace)
            precondition(UserDefaults.standard.object(forKey: diagPrefKey) == nil)
            // Invalid persisted raw value falls back to TRACE
            UserDefaults.standard.set("BOGUS", forKey: diagPrefKey)
            precondition(BrowserStore(documents: diagPrefDir).diagnosticsMode == .trace)
            // Persist & relaunch all 3 modes exactly (TRACE must NOT downgrade to LIGHT)
            for mode in [DiagnosticsMode.trace, .light, .off] {
                diagFreshStore.setDiagnosticsMode(mode)
                precondition(diagFreshStore.diagnosticsMode == mode)
                precondition(UserDefaults.standard.string(forKey: diagPrefKey) == mode.rawValue)
                let relaunched = BrowserStore(documents: diagPrefDir)
                precondition(relaunched.diagnosticsMode == mode)
                precondition(UserDefaults.standard.string(forKey: diagPrefKey) == mode.rawValue)
            }
        }

        // EA-DND v2 (1.4.4.6 / 1040408): Pure OrganizerDragPlanner + session/token/lifecycle decisions
        // AND BrowserStore.editOrganizer(.reparent) contract (non-throwing preconditions, staged pending close).
        let dndDir = try organizerDirectory(base, "ea-dnd-v2")
        let dndStore = BrowserStore(documents: dndDir)
        let dndRootA = BrowserTab(urlString: "https://example.test/root-a", title: "Root A")
        let dndRootB = BrowserTab(urlString: "https://example.test/root-b", title: "Root B")
        let dndChildA = BrowserTab(urlString: "https://example.test/child-a", title: "Child A", groupRootID: dndRootA.id)
        let dndSolo1 = BrowserTab(urlString: "https://example.test/solo-1", title: "Solo 1")
        let dndSolo2 = BrowserTab(urlString: "https://example.test/solo-2", title: "Solo 2")
        let dndHidden = BrowserTab(urlString: "https://example.test/hidden", title: "Hidden")
        dndStore.replaceTabs([dndRootA, dndRootB, dndChildA, dndSolo1, dndSolo2, dndHidden])
        let dndOriginalIDs = dndStore.tabs.map(\.id)
        let dndOriginalURLs = dndStore.tabs.map(\.urlString)
        _ = try dndStore.editOrganizer(.createTag("DNDTag"), at: dndStore.organizerRevision)
        let dndTagID = dndStore.tagCatalog[0].id
        _ = try dndStore.editOrganizer(.membership([dndSolo1.id, dndChildA.id], add: [dndTagID], remove: []), at: dndStore.organizerRevision)
        _ = try dndStore.editOrganizer(.note(dndSolo1.id, "KeepDNDNote"), at: dndStore.organizerRevision)

        // 1) Pure planner: startTargets (selected ∩ visibleIDs vs unselected)
        let visibleSet: Set<UUID> = [dndRootA.id, dndRootB.id, dndChildA.id, dndSolo1.id, dndSolo2.id]
        precondition(OrganizerDragPlanner.startTargets(
            draggedID: dndSolo1.id,
            selected: [dndSolo1.id, dndSolo2.id, dndHidden.id],
            visibleIDs: visibleSet
        ) == [dndSolo1.id, dndSolo2.id])
        precondition(OrganizerDragPlanner.startTargets(
            draggedID: dndSolo1.id,
            selected: [dndSolo2.id, dndHidden.id],
            visibleIDs: visibleSet
        ) == [dndSolo1.id])

        // 2) Pure planner: frozen filterContext, isExistingRoot (no nil == nil), O(1) canAcceptHover + evaluate
        let baseFilter = OrganizerFilterContext(query: "", tag: nil, domain: "")
        let changedFilter = OrganizerFilterContext(query: "root", tag: nil, domain: "")
        let isRootCheck: (UUID) -> Bool = { OrganizerDragPlanner.isExistingRoot($0, in: dndStore) }
        precondition(!isRootCheck(UUID())) // absent/deleted root MUST return false (never nil == nil)
        precondition(isRootCheck(dndRootB.id))
        precondition(!isRootCheck(dndChildA.id))

        // Stale hidden source passed to makeSession MUST be rejected
        let hiddenSourceSession = OrganizerDragPlanner.makeSession(
            draggedID: dndHidden.id,
            selected: [dndHidden.id],
            visibleIDs: visibleSet,
            filterContext: baseFilter,
            store: dndStore
        )
        precondition(!hiddenSourceSession.isSourceEligible)
        precondition(hiddenSourceSession.targets.isEmpty)
        if case .blocked = OrganizerDragPlanner.evaluate(session: hiddenSourceSession, destination: .root(dndRootB.id), store: dndStore, currentVisibleIDs: visibleSet, currentFilterContext: baseFilter) {} else {
            preconditionFailure("Hidden stale source must be blocked")
        }

        let soloSession = OrganizerDragPlanner.makeSession(
            draggedID: dndSolo1.id,
            selected: [dndSolo1.id],
            visibleIDs: visibleSet,
            filterContext: baseFilter,
            store: dndStore
        )
        precondition(soloSession.isSourceEligible)
        precondition(soloSession.canAcceptHover(destination: .root(dndRootB.id), currentRevision: dndStore.organizerRevision, currentFilterContext: baseFilter, recoveryRequired: false, hasPendingClose: false, isRootTab: isRootCheck))
        precondition(!soloSession.canAcceptHover(destination: .root(UUID()), currentRevision: dndStore.organizerRevision, currentFilterContext: baseFilter, recoveryRequired: false, hasPendingClose: false, isRootTab: isRootCheck))
        precondition(!soloSession.canAcceptHover(destination: .root(dndRootB.id), currentRevision: dndStore.organizerRevision, currentFilterContext: changedFilter, recoveryRequired: false, hasPendingClose: false, isRootTab: isRootCheck))
        precondition(!soloSession.canAcceptHover(destination: .root(dndSolo1.id), currentRevision: dndStore.organizerRevision, currentFilterContext: baseFilter, recoveryRequired: false, hasPendingClose: false, isRootTab: isRootCheck))
        precondition(!soloSession.canAcceptHover(destination: .root(dndChildA.id), currentRevision: dndStore.organizerRevision, currentFilterContext: baseFilter, recoveryRequired: false, hasPendingClose: false, isRootTab: isRootCheck))
        precondition(!soloSession.canAcceptHover(destination: .detach, currentRevision: dndStore.organizerRevision, currentFilterContext: baseFilter, recoveryRequired: false, hasPendingClose: false, isRootTab: isRootCheck)) // already standalone
        precondition(!soloSession.canAcceptHover(destination: .root(dndRootB.id), currentRevision: p1Store.organizerRevision, currentFilterContext: baseFilter, recoveryRequired: false, hasPendingClose: false, isRootTab: isRootCheck))
        precondition(!soloSession.canAcceptHover(destination: .root(dndRootB.id), currentRevision: dndStore.organizerRevision, currentFilterContext: baseFilter, recoveryRequired: true, hasPendingClose: false, isRootTab: isRootCheck))
        precondition(!soloSession.canAcceptHover(destination: .root(dndRootB.id), currentRevision: dndStore.organizerRevision, currentFilterContext: baseFilter, recoveryRequired: false, hasPendingClose: true, isRootTab: isRootCheck))

        // Changed filter context even while ALL sources & destination remain visible MUST block
        if case .blocked = OrganizerDragPlanner.evaluate(session: soloSession, destination: .root(dndRootB.id), store: dndStore, currentVisibleIDs: visibleSet, currentFilterContext: changedFilter) {} else {
            preconditionFailure("Changed filterContext must block even when sources remain visible")
        }
        // Destination hidden MUST block even when source & filter match
        let visibleWithoutRootB: Set<UUID> = [dndRootA.id, dndChildA.id, dndSolo1.id, dndSolo2.id]
        if case .blocked = OrganizerDragPlanner.evaluate(session: soloSession, destination: .root(dndRootB.id), store: dndStore, currentVisibleIDs: visibleWithoutRootB, currentFilterContext: baseFilter) {} else {
            preconditionFailure("Hidden destination must be blocked")
        }

        // Valid 2 visible selected + 1 hidden: captures exact 2, commits exact 2, hidden untouched, Undo restores exact 2
        let twoVisibleOneHidden = OrganizerDragPlanner.makeSession(
            draggedID: dndSolo1.id,
            selected: [dndSolo1.id, dndSolo2.id, dndHidden.id],
            visibleIDs: visibleSet,
            filterContext: baseFilter,
            store: dndStore
        )
        precondition(twoVisibleOneHidden.isSourceEligible)
        precondition(twoVisibleOneHidden.targets == [dndSolo1.id, dndSolo2.id])
        let revBeforeCancel = dndStore.organizerRevision
        if case .valid(let verifiedTargets, let verifiedDest) = OrganizerDragPlanner.evaluate(session: twoVisibleOneHidden, destination: .root(dndRootB.id), store: dndStore, currentVisibleIDs: visibleSet, currentFilterContext: baseFilter),
           case .root(let destRootID) = verifiedDest {
            precondition(verifiedTargets == [dndSolo1.id, dndSolo2.id])
            // Simulate cancel first: zero writes
            precondition(dndStore.organizerRevision == revBeforeCancel)
            // Now confirm exact 2
            let twoUndo = try dndStore.editOrganizer(.reparent(verifiedTargets, to: destRootID), at: twoVisibleOneHidden.revision)
            precondition(twoUndo != nil)
            precondition(dndStore.tab(withID: dndSolo1.id)?.groupRootID == dndRootB.id)
            precondition(dndStore.tab(withID: dndSolo2.id)?.groupRootID == dndRootB.id)
            precondition(dndStore.tab(withID: dndHidden.id)?.groupRootID == nil) // hidden untouched
            try dndStore.undoOrganizer(twoUndo!)
            precondition(dndStore.tab(withID: dndSolo1.id)?.groupRootID == nil)
            precondition(dndStore.tab(withID: dndSolo2.id)?.groupRootID == nil)
            precondition(dndStore.tab(withID: dndHidden.id)?.groupRootID == nil)
        } else {
            preconditionFailure("Valid 2 visible + 1 hidden session should evaluate .valid")
        }

        // Mixed root-with-children + solo => ineligible all-or-nothing
        let mixedSession = OrganizerDragPlanner.makeSession(
            draggedID: dndSolo1.id,
            selected: [dndSolo1.id, dndRootA.id],
            visibleIDs: visibleSet,
            filterContext: baseFilter,
            store: dndStore
        )
        precondition(!mixedSession.isSourceEligible)
        precondition(!mixedSession.canAcceptHover(destination: .root(dndRootB.id), currentRevision: dndStore.organizerRevision, currentFilterContext: baseFilter, recoveryRequired: false, hasPendingClose: false, isRootTab: isRootCheck))
        if case .blocked = OrganizerDragPlanner.evaluate(session: mixedSession, destination: .root(dndRootB.id), store: dndStore, currentVisibleIDs: visibleSet, currentFilterContext: baseFilter) {} else {
            preconditionFailure("Mixed root+solo session must be blocked")
        }

        // Token binding & session-end cancellation safety
        let newerSession = OrganizerDragPlanner.makeSession(draggedID: dndSolo2.id, selected: [dndSolo2.id], visibleIDs: visibleSet, filterContext: baseFilter, store: dndStore)
        precondition(OrganizerDragPlanner.verifyDropToken(payloadData: soloSession.tokenData, capturedSession: soloSession, currentSession: soloSession))
        precondition(!OrganizerDragPlanner.verifyDropToken(payloadData: Data("wrong".utf8), capturedSession: soloSession, currentSession: soloSession))
        precondition(!OrganizerDragPlanner.verifyDropToken(payloadData: nil, capturedSession: soloSession, currentSession: soloSession))
        precondition(!OrganizerDragPlanner.verifyDropToken(payloadData: soloSession.tokenData, capturedSession: soloSession, currentSession: newerSession))
        precondition(!OrganizerDragPlanner.verifyDropToken(payloadData: soloSession.tokenData, capturedSession: soloSession, currentSession: nil))
        var committedSession = soloSession
        committedSession.committed = true
        precondition(!OrganizerDragPlanner.verifyDropToken(payloadData: committedSession.tokenData, capturedSession: committedSession, currentSession: committedSession))
        if case .blocked = OrganizerDragPlanner.evaluate(session: committedSession, destination: .root(dndRootB.id), store: dndStore, currentVisibleIDs: visibleSet, currentFilterContext: baseFilter) {} else {
            preconditionFailure("Already committed session must be blocked")
        }
        precondition(OrganizerDragPlanner.shouldClearOnSessionEnd(endedToken: soloSession.token, isCanceledOrForbidden: true, currentSession: soloSession, inFlightDropToken: nil))
        precondition(!OrganizerDragPlanner.shouldClearOnSessionEnd(endedToken: soloSession.token, isCanceledOrForbidden: true, currentSession: newerSession, inFlightDropToken: nil))
        precondition(!OrganizerDragPlanner.shouldClearOnSessionEnd(endedToken: soloSession.token, isCanceledOrForbidden: false, currentSession: soloSession, inFlightDropToken: soloSession.token))
        precondition(OrganizerDragPlanner.shouldClearOnSessionEnd(endedToken: soloSession.token, isCanceledOrForbidden: false, currentSession: soloSession, inFlightDropToken: nil))

        // Filter change invalidates pending drop visibility
        let reducedVisible: Set<UUID> = [dndRootA.id, dndRootB.id]
        if case .blocked = OrganizerDragPlanner.evaluate(session: soloSession, destination: .root(dndRootB.id), store: dndStore, currentVisibleIDs: reducedVisible, currentFilterContext: baseFilter) {} else {
            preconditionFailure("Hidden target after filter change must be blocked")
        }

        // 3) No-op reparent/detach (compute throwing calls OUTSIDE precondition autoclosure)
        let revBeforeNoOp = dndStore.organizerRevision
        let noOpSameParent = try dndStore.editOrganizer(.reparent([dndChildA.id], to: dndRootA.id), at: revBeforeNoOp)
        let noOpAlreadyRoot = try dndStore.editOrganizer(.reparent([dndSolo1.id], to: nil), at: revBeforeNoOp)
        precondition(noOpSameParent == nil)
        precondition(noOpAlreadyRoot == nil)
        precondition(dndStore.organizerRevision == revBeforeNoOp)

        // 4) Invalid store transactions: self, third tier, root-with-children, mixed all-or-nothing
        for badEdit in [
            BrowserStore.OrganizerEdit.reparent([dndRootB.id], to: dndRootB.id),
            .reparent([dndSolo1.id], to: dndChildA.id),
            .reparent([dndRootA.id], to: dndRootB.id),
            .reparent([dndSolo1.id, dndRootA.id], to: dndRootB.id)
        ] {
            var threwGraph = false
            do {
                _ = try dndStore.editOrganizer(badEdit, at: dndStore.organizerRevision)
            } catch BrowserStore.OrganizerError.graph {
                threwGraph = true
            }
            precondition(threwGraph)
        }
        precondition(dndStore.tab(withID: dndSolo1.id)?.groupRootID == nil)

        // 5) Valid single reparent + Undo restores Smart Back flags, tag, note, order
        let singleUndo = try dndStore.editOrganizer(.reparent([dndSolo1.id], to: dndRootB.id), at: dndStore.organizerRevision)
        precondition(singleUndo != nil)
        precondition(dndStore.tab(withID: dndSolo1.id)?.groupRootID == dndRootB.id)
        precondition(dndStore.tab(withID: dndSolo1.id)?.wasAdopted == true)
        precondition(dndStore.tab(withID: dndSolo1.id)?.tagIDs == [dndTagID])
        precondition(dndStore.tab(withID: dndSolo1.id)?.note == "KeepDNDNote")
        precondition(dndStore.tabs.map(\.id) == dndOriginalIDs)
        precondition(dndStore.tabs.map(\.urlString) == dndOriginalURLs)
        try dndStore.undoOrganizer(singleUndo!)
        precondition(dndStore.tab(withID: dndSolo1.id)?.groupRootID == nil)
        precondition(dndStore.tab(withID: dndSolo1.id)?.wasAdopted == nil)

        // 6) Stale revision rejected (simulating change while confirmation dialog is open)
        _ = try dndStore.editOrganizer(.note(dndSolo2.id, "Bump"), at: dndStore.organizerRevision)
        let moved = try dndStore.editOrganizer(.reparent([dndSolo2.id], to: dndRootA.id), at: dndStore.organizerRevision)!
        let staleDndRev = dndStore.organizerRevision
        try dndStore.undoOrganizer(moved)
        var staleThrew = false
        do {
            _ = try dndStore.editOrganizer(.reparent([dndSolo1.id, dndSolo2.id], to: dndRootB.id), at: staleDndRev)
        } catch BrowserStore.OrganizerError.stale {
            staleThrew = true
        }
        precondition(staleThrew)
        precondition(dndStore.tab(withID: dndSolo1.id)?.groupRootID == nil)

        // 7) Valid multi-tab reparent -> detach -> Undo -> staged pending close blocks reparent safely
        let batchUndo = try dndStore.editOrganizer(.reparent([dndSolo1.id, dndSolo2.id], to: dndRootB.id), at: dndStore.organizerRevision)
        precondition(batchUndo != nil)
        let detachUndo = try dndStore.editOrganizer(.reparent([dndSolo1.id, dndSolo2.id], to: nil), at: dndStore.organizerRevision)
        precondition(detachUndo != nil)
        precondition(dndStore.tab(withID: dndSolo1.id)?.groupRootID == nil)
        precondition(dndStore.tab(withID: dndSolo2.id)?.groupRootID == nil)
        precondition(dndStore.tab(withID: dndSolo1.id)?.tagIDs == [dndTagID])
        precondition(dndStore.tab(withID: dndSolo1.id)?.note == "KeepDNDNote")
        try dndStore.undoOrganizer(detachUndo!)
        precondition(dndStore.tab(withID: dndSolo1.id)?.groupRootID == dndRootB.id)
        precondition(dndStore.tab(withID: dndSolo2.id)?.groupRootID == dndRootB.id)

        // Staged pending tab close MUST use staged: true, undoPendingTabClose(), and keep all tabs intact
        let tabsBeforePending = dndStore.tabs
        _ = dndStore.requestTabClose(dndChildA.id, staged: true, undoable: true)
        precondition(dndStore.pendingDeletedIDs.contains(dndChildA.id))
        var pendingThrew = false
        do {
            _ = try dndStore.editOrganizer(.reparent([dndSolo1.id], to: dndRootA.id), at: dndStore.organizerRevision)
        } catch BrowserStore.OrganizerError.pending {
            pendingThrew = true
        }
        precondition(pendingThrew)
        precondition(dndStore.pendingDeletedIDs.contains(dndChildA.id))
        precondition(dndStore.tabs == tabsBeforePending)
        dndStore.undoPendingTabClose()
        precondition(dndStore.pendingDeletedIDs.isEmpty)
        precondition(dndStore.tabs == tabsBeforePending)

        // 8) Persistence roundtrip preserves exact reparented graph, IDs, order, tags, notes, URLs
        dndStore.flushSaveState()
        let dndReopened = BrowserStore(documents: dndDir)
        precondition(dndReopened.tabs.map(\.id) == dndOriginalIDs)
        precondition(dndReopened.tabs.map(\.urlString) == dndOriginalURLs)
        precondition(dndReopened.tab(withID: dndSolo1.id)?.groupRootID == dndRootB.id)
        precondition(dndReopened.tab(withID: dndSolo2.id)?.groupRootID == dndRootB.id)
        precondition(dndReopened.tab(withID: dndSolo1.id)?.tagIDs == [dndTagID])
        precondition(dndReopened.tab(withID: dndSolo1.id)?.note == "KeepDNDNote")

        // EA-BM v2 (1.4.4.5 / 1040407): Home bookmark folder tree — exact state filename, visible-order reparent,
        // bounded ranks (nil/explicit/Int.max/Int.min), scoped tolerant decode with verified backup-before-repair,
        // path disambiguation, cycle/self/stale rejection, flush/reopen, and 1500-tab scale sanity.
        let bmLegacyDir = try organizerDirectory(base, "ea-bm-legacy")
        let bmID1 = UUID()
        let bmID2 = UUID()
        let bmLegacyTab = BrowserTab(urlString: "https://example.test/home", title: "Home")
        let bmLegacyJSON = try JSONSerialization.data(withJSONObject: [
            "tabMetadataVersion": 1,
            "tagCatalog": [],
            "tabs": [["id": bmLegacyTab.id.uuidString, "urlString": bmLegacyTab.urlString, "title": bmLegacyTab.title, "createdAt": 0]],
            "activeTabID": bmLegacyTab.id.uuidString,
            "checkedEntries": [],
            "adBlockMode": AdBlockMode.light.rawValue,
            "bookmarks": [
                ["id": bmID1.uuidString, "title": "First", "urlString": "https://example.test/1"],
                ["id": bmID2.uuidString, "title": "Second", "urlString": "https://example.test/2"]
            ]
        ])
        try bmLegacyJSON.write(to: bmLegacyDir.appendingPathComponent("minibrowser_state.json"))
        let bmLegacyStore = BrowserStore(documents: bmLegacyDir)
        precondition(!bmLegacyStore.recoveryRequired)
        precondition(bmLegacyStore.bookmarkFolders.isEmpty)
        precondition(bmLegacyStore.bookmarks(in: nil).map(\.id) == [bmID1, bmID2])
        precondition(bmLegacyStore.bookmarks(in: nil).map(\.urlString) == ["https://example.test/1", "https://example.test/2"])
        // Adding a root bookmark to a pure-legacy nil-sortOrder root keeps existing nil orders untouched.
        precondition(bmLegacyStore.addBookmark(title: "Third", urlString: "https://example.test/3", folderID: nil))
        precondition(bmLegacyStore.bookmarks(in: nil).map(\.title) == ["First", "Second", "Third"])
        precondition(bmLegacyStore.bookmarks(in: nil).allSatisfy { $0.sortOrder == nil })

        // Scoped tolerant decode on actual persisted minibrowser_state.json: malformed NEW bookmark metadata
        // salvages valid folder & keeps ALL bookmarks with verified backup archive before committing repair.
        let bmRepairDir = try organizerDirectory(base, "ea-bm-repair")
        let bmGoodFolderID = UUID()
        let bmKeepID = UUID()
        let bmBadFID = UUID()
        let bmExtremeID = UUID()
        let bmRepairTab = BrowserTab(urlString: "https://example.test/repair", title: "Repair")
        let bmRepairRaw = try JSONSerialization.data(withJSONObject: [
            "tabMetadataVersion": 1,
            "tagCatalog": [],
            "tabs": [["id": bmRepairTab.id.uuidString, "urlString": bmRepairTab.urlString, "title": bmRepairTab.title, "createdAt": 0]],
            "activeTabID": bmRepairTab.id.uuidString,
            "checkedEntries": [],
            "adBlockMode": AdBlockMode.light.rawValue,
            "bookmarkFolders": [
                ["id": bmGoodFolderID.uuidString, "name": "Valid", "parentID": "not-a-uuid", "sortOrder": "bad"],
                ["id": "not-a-uuid", "name": "BrokenID"],
                ["id": UUID().uuidString, "name": "   "]
            ],
            "bookmarks": [
                ["id": bmKeepID.uuidString, "title": "KeepInValid", "urlString": "https://example.test/keep", "folderID": bmGoodFolderID.uuidString, "sortOrder": true],
                ["id": bmBadFID.uuidString, "title": "BadFID", "urlString": "https://example.test/badfid", "folderID": "not-a-uuid", "sortOrder": "oops"],
                ["id": bmExtremeID.uuidString, "title": "ExtremeOrder", "urlString": "https://example.test/extreme", "sortOrder": Int.max]
            ]
        ])
        let bmRepairStateURL = bmRepairDir.appendingPathComponent("minibrowser_state.json")
        try bmRepairRaw.write(to: bmRepairStateURL)
        let bmRepairStore = BrowserStore(documents: bmRepairDir)
        precondition(!bmRepairStore.recoveryRequired)
        precondition(bmRepairStore.bookmarkFolders.count == 1)
        precondition(bmRepairStore.bookmarkFolders[0].id == bmGoodFolderID)
        precondition(bmRepairStore.bookmarkFolders[0].parentID == nil)
        precondition(bmRepairStore.bookmarkFolders[0].sortOrder == nil)
        precondition(bmRepairStore.bookmarks.count == 3)
        precondition(bmRepairStore.bookmarks.first(where: { $0.id == bmKeepID })?.folderID == bmGoodFolderID)
        precondition(bmRepairStore.bookmarks.first(where: { $0.id == bmBadFID })?.folderID == nil)
        precondition(bmRepairStore.bookmarks.first(where: { $0.id == bmExtremeID })?.sortOrder == Int.max)
        let bmRepairBackup = bmRepairDir.appendingPathComponent("MiniCC-before-bookmark-repair/minibrowser_state.json")
        precondition((try? Data(contentsOf: bmRepairBackup)) == bmRepairRaw)
        // Moving/appending alongside Int.max must assign bounded sequential ranks without overflow.
        precondition(bmRepairStore.addBookmark(title: "AfterExtreme", urlString: "https://example.test/after", folderID: nil))
        let rootAfterExtreme = bmRepairStore.bookmarks(in: nil)
        precondition(rootAfterExtreme.last?.title == "AfterExtreme")
        precondition(rootAfterExtreme.compactMap(\.sortOrder) == Array(0..<rootAfterExtreme.count))

        // Non-array bookmarkFolders container on disk recovers cleanly and archives original raw bytes.
        let bmBadContainerDir = try organizerDirectory(base, "ea-bm-bad-container")
        let bmBadContainerTab = BrowserTab(urlString: "https://example.test/bc", title: "BC")
        let bmBadContainerRaw = try JSONSerialization.data(withJSONObject: [
            "tabMetadataVersion": 1,
            "tagCatalog": [],
            "tabs": [["id": bmBadContainerTab.id.uuidString, "urlString": bmBadContainerTab.urlString, "title": bmBadContainerTab.title, "createdAt": 0]],
            "activeTabID": bmBadContainerTab.id.uuidString,
            "checkedEntries": [],
            "adBlockMode": AdBlockMode.light.rawValue,
            "bookmarkFolders": "not-an-array",
            "bookmarks": [
                ["id": bmID1.uuidString, "title": "Safe", "urlString": "https://example.test/safe"]
            ]
        ])
        try bmBadContainerRaw.write(to: bmBadContainerDir.appendingPathComponent("minibrowser_state.json"))
        let bmBadContainerStore = BrowserStore(documents: bmBadContainerDir)
        precondition(!bmBadContainerStore.recoveryRequired)
        precondition(bmBadContainerStore.bookmarkFolders.isEmpty)

        // Raw JSON UInt64 > Int.max (9223372036854775808), Int.max, Int.min, and Bool sortOrder handling
        let bmUIntDir = try organizerDirectory(base, "ea-bm-uint-overflow")
        let bmUIntTab = BrowserTab(urlString: "https://example.test/uint", title: "UInt")
        let bmOverID = UUID()
        let bmMaxID = UUID()
        let bmMinID = UUID()
        let bmBoolID = UUID()
        let bmUIntJSONString = """
        {
          "tabMetadataVersion": 1,
          "tagCatalog": [],
          "tabs": [{"id": "\(bmUIntTab.id.uuidString)", "urlString": "\(bmUIntTab.urlString)", "title": "\(bmUIntTab.title)", "createdAt": 0}],
          "activeTabID": "\(bmUIntTab.id.uuidString)",
          "checkedEntries": [],
          "adBlockMode": "\(AdBlockMode.light.rawValue)",
          "bookmarks": [
            {"id": "\(bmOverID.uuidString)", "title": "OverIntMax", "urlString": "https://example.test/over", "sortOrder": 9223372036854775808},
            {"id": "\(bmMaxID.uuidString)", "title": "ExactIntMax", "urlString": "https://example.test/max", "sortOrder": 9223372036854775807},
            {"id": "\(bmMinID.uuidString)", "title": "ExactIntMin", "urlString": "https://example.test/min", "sortOrder": -9223372036854775808},
            {"id": "\(bmBoolID.uuidString)", "title": "BoolRank", "urlString": "https://example.test/bool", "sortOrder": true}
          ]
        }
        """
        let bmUIntRaw = Data(bmUIntJSONString.utf8)
        try bmUIntRaw.write(to: bmUIntDir.appendingPathComponent("minibrowser_state.json"))
        let bmUIntStore = BrowserStore(documents: bmUIntDir)
        precondition(!bmUIntStore.recoveryRequired)
        precondition(bmUIntStore.bookmarks.count == 4)
        precondition(bmUIntStore.bookmarks.first(where: { $0.id == bmOverID })?.sortOrder == nil)
        precondition(bmUIntStore.bookmarks.first(where: { $0.id == bmMaxID })?.sortOrder == Int.max)
        precondition(bmUIntStore.bookmarks.first(where: { $0.id == bmMinID })?.sortOrder == Int.min)
        precondition(bmUIntStore.bookmarks.first(where: { $0.id == bmBoolID })?.sortOrder == nil)
        let bmUIntBackup = bmUIntDir.appendingPathComponent("MiniCC-before-bookmark-repair/minibrowser_state.json")
        precondition((try? Data(contentsOf: bmUIntBackup)) == bmUIntRaw)

        // Corrupt legacy metadata (version 1 missing tagCatalog) MUST still fail closed even when new metadata is malformed.
        let bmFailClosedDir = try organizerDirectory(base, "ea-bm-fail-closed")
        let bmFailTab = BrowserTab(urlString: "https://example.test/fc", title: "FC")
        let bmFailRaw = try JSONSerialization.data(withJSONObject: [
            "tabMetadataVersion": 1,
            "tabs": [["id": bmFailTab.id.uuidString, "urlString": bmFailTab.urlString, "title": bmFailTab.title, "createdAt": 0]],
            "activeTabID": bmFailTab.id.uuidString,
            "checkedEntries": [],
            "adBlockMode": AdBlockMode.light.rawValue,
            "bookmarkFolders": "not-an-array",
            "bookmarks": [["id": bmID1.uuidString, "title": "Keep", "urlString": "https://example.test/keep"]]
        ])
        let bmFailURL = bmFailClosedDir.appendingPathComponent("minibrowser_state.json")
        try bmFailRaw.write(to: bmFailURL)
        let bmFailStore = BrowserStore(documents: bmFailClosedDir)
        precondition(bmFailStore.recoveryRequired)
        precondition((try? Data(contentsOf: bmFailURL)) == bmFailRaw)

        // Mixed nil/explicit sibling stability: removing X in another folder must NOT change root order [B(nil,1), A(2)] -> or [A(0), B(1)]
        let bmMixDir = try organizerDirectory(base, "ea-bm-mixed-order")
        let bmMixStore = BrowserStore(documents: bmMixDir)
        let bmMixFolder = bmMixStore.addBookmarkFolder(name: "Other")!
        let bmX = BookmarkItem(title: "X", urlString: "https://example.test/x", folderID: bmMixFolder.id, sortOrder: 0)
        let bmA = BookmarkItem(title: "A", urlString: "https://example.test/a", folderID: nil, sortOrder: 2)
        let bmB = BookmarkItem(title: "B", urlString: "https://example.test/b", folderID: nil, sortOrder: nil)
        bmMixStore.bookmarks = [bmX, bmA, bmB]
        let rootBeforeDeleteX = bmMixStore.bookmarks(in: nil).map(\.title)
        bmMixStore.removeBookmark(bmX.id)
        precondition(bmMixStore.bookmarks(in: nil).map(\.title) == rootBeforeDeleteX)
        // Overflow-safe reorder offset returns false cleanly without trapping
        precondition(!bmMixStore.reorderBookmark(bmA.id, by: Int.max))
        precondition(!bmMixStore.reorderBookmarkFolder(bmMixFolder.id, by: Int.max))
        precondition(bmBadContainerStore.bookmarks.map(\.title) == ["Safe"])
        let bmBadContainerBackup = bmBadContainerDir.appendingPathComponent("MiniCC-before-bookmark-repair/minibrowser_state.json")
        precondition((try? Data(contentsOf: bmBadContainerBackup)) == bmBadContainerRaw)

        // Corrupted folder metadata (duplicate ID, self-parent, 2-node cycle, dangling parent & bookmark folder) sanitizes safely
        let dupID = UUID()
        let cycA = UUID()
        let cycB = UUID()
        let lostBm = BookmarkItem(title: "Orphan", urlString: "https://example.test/orphan", folderID: UUID())
        let rawCorruptFolders = [
            BookmarkFolder(id: dupID, name: "Dup1", parentID: nil),
            BookmarkFolder(id: dupID, name: "Dup2", parentID: nil),
            BookmarkFolder(id: cycA, name: "A", parentID: cycB),
            BookmarkFolder(id: cycB, name: "B", parentID: cycA)
        ]
        let (sanitizedFolders, sanitizedBookmarks) = BrowserStore.sanitizeBookmarkTree(
            folders: rawCorruptFolders,
            bookmarks: [BookmarkItem(id: bmID1, title: "Keep", urlString: "https://example.test/keep", folderID: dupID), lostBm]
        )
        precondition(sanitizedFolders.count == 3)
        precondition(sanitizedFolders.first(where: { $0.id == dupID })?.name == "Dup1")
        precondition(sanitizedBookmarks.count == 2)
        precondition(sanitizedBookmarks.first(where: { $0.id == lostBm.id })?.folderID == nil)

        // Nested CRUD, cycle/self/stale rejection, reorder, no-op, path disambiguation, visible-order safe delete, flush/reopen
        let bmDir = try organizerDirectory(base, "ea-bm-tree")
        let bmStore = BrowserStore(documents: bmDir)
        let fRootA = bmStore.addBookmarkFolder(name: "Root A")!
        let fRootB = bmStore.addBookmarkFolder(name: "Root B")!
        let fChild = bmStore.addBookmarkFolder(name: "Shared", parentID: fRootA.id)!
        let fSharedB = bmStore.addBookmarkFolder(name: "Shared", parentID: fRootB.id)!
        let fGrand = bmStore.addBookmarkFolder(name: "Grand", parentID: fChild.id)!
        precondition(bmStore.bookmarkFolderPathLabel(for: fChild.id) == "Root A / Shared")
        precondition(bmStore.bookmarkFolderPathLabel(for: fSharedB.id) == "Root B / Shared")
        precondition(bmStore.addBookmarkFolder(name: "   ") == nil)
        precondition(bmStore.addBookmarkFolder(name: "Bad", parentID: UUID()) == nil)
        precondition(!bmStore.moveBookmarkFolder(fRootA.id, to: fRootA.id)) // self-parent rejected
        precondition(!bmStore.moveBookmarkFolder(fRootA.id, to: fGrand.id)) // cycle rejected
        precondition(!bmStore.moveBookmarkFolder(fRootA.id, to: UUID()))      // stale destination rejected
        precondition(bmStore.moveBookmarkFolder(fRootA.id, to: nil))          // no-op succeeds
        precondition(bmStore.renameBookmarkFolder(fRootA.id, to: "Root A"))   // no-op succeeds
        precondition(!bmStore.renameBookmarkFolder(fRootA.id, to: "  "))
        precondition(bmStore.addBookmark(title: "Alpha", urlString: "https://example.test/a", folderID: fChild.id))
        precondition(bmStore.addBookmark(title: "Beta", urlString: "https://example.test/b", folderID: fChild.id))
        precondition(!bmStore.addBookmark(title: "BadBM", urlString: "https://example.test/bad", folderID: UUID()))
        let childBms = bmStore.bookmarks(in: fChild.id)
        precondition(childBms.count == 2)
        precondition(bmStore.reorderBookmark(childBms[1].id, by: -1))
        precondition(bmStore.bookmarks(in: fChild.id).map(\.title) == ["Beta", "Alpha"])
        precondition(!bmStore.reorderBookmark(childBms[1].id, by: -1)) // already first
        precondition(bmStore.reorderBookmarkFolder(fRootB.id, by: -1))
        precondition(bmStore.bookmarkFolders(in: nil).map(\.id) == [fRootB.id, fRootA.id])
        // Safe delete: visible order ["Beta", "Alpha"] (storage order ["Alpha", "Beta"]) stays ["Beta", "Alpha"] in Root B!
        precondition(!bmStore.deleteBookmarkFolder(fChild.id, moveContentsTo: fChild.id))
        precondition(!bmStore.deleteBookmarkFolder(fChild.id, moveContentsTo: fGrand.id))
        precondition(!bmStore.deleteBookmarkFolder(fChild.id, moveContentsTo: UUID()))
        precondition(bmStore.deleteBookmarkFolder(fChild.id, moveContentsTo: fRootB.id))
        precondition(bmStore.bookmarkFolder(withID: fChild.id) == nil)
        precondition(bmStore.bookmarkFolder(withID: fGrand.id)?.parentID == fRootB.id)
        precondition(bmStore.bookmarks(in: fRootB.id).map(\.title) == ["Beta", "Alpha"])
        precondition(bmStore.bookmarkFolders(in: fRootB.id).map(\.id) == [fSharedB.id, fGrand.id])
        // Move bookmark with Int.min existing rank into mixed destination preserves sequential ranks.
        var seededExtreme = bmStore.bookmarks
        seededExtreme.append(BookmarkItem(title: "MinItem", urlString: "https://example.test/min", folderID: fRootA.id, sortOrder: Int.min))
        bmStore.bookmarks = seededExtreme
        let minID = seededExtreme.last!.id
        precondition(bmStore.moveBookmark(minID, to: fRootB.id))
        precondition(bmStore.bookmarks(in: fRootB.id).map(\.title) == ["Beta", "Alpha", "MinItem"])
        precondition(bmStore.bookmarks(in: fRootB.id).compactMap(\.sortOrder) == [0, 1, 2])
        // Empty folder deletes cleanly
        let fEmpty = bmStore.addBookmarkFolder(name: "Empty")!
        precondition(bmStore.isBookmarkFolderEmpty(fEmpty.id))
        precondition(bmStore.deleteBookmarkFolder(fEmpty.id, moveContentsTo: nil))
        precondition(bmStore.bookmarkFolder(withID: fEmpty.id) == nil)
        bmStore.flushSaveState()
        let bmReopened = BrowserStore(documents: bmDir)
        precondition(bmReopened.bookmarkFolder(withID: fGrand.id)?.parentID == fRootB.id)
        precondition(bmReopened.bookmarks(in: fRootB.id).map(\.title) == ["Beta", "Alpha", "MinItem"])
        precondition(bmReopened.searchBookmarks(query: "alpha").bookmarks.count == 1)

        // Scale sanity: 1500 tabs + 500 bookmarks across 40 folders
        let bmScaleDir = try organizerDirectory(base, "ea-bm-scale")
        let bmScaleStore = BrowserStore(documents: bmScaleDir)
        let scaleTabs = (0..<1500).map { BrowserTab(urlString: "https://example.test/t/\($0)", title: "T\($0)") }
        bmScaleStore.replaceTabs(scaleTabs)
        var scaleFolders: [BookmarkFolder] = []
        for idx in 0..<40 {
            let parent = idx >= 4 ? scaleFolders[idx % 4].id : nil
            scaleFolders.append(BookmarkFolder(name: "F\(idx)", parentID: parent, sortOrder: idx))
        }
        var scaleBms: [BookmarkItem] = []
        for idx in 0..<500 {
            scaleBms.append(BookmarkItem(title: "BM\(idx)", urlString: "https://example.test/bm/\(idx)", folderID: scaleFolders[idx % 40].id, sortOrder: idx))
        }
        bmScaleStore.bookmarkFolders = scaleFolders
        bmScaleStore.bookmarks = scaleBms
        precondition(bmScaleStore.bookmarkFolders(in: nil).count == 4)
        precondition(bmScaleStore.bookmarks(in: scaleFolders[0].id).count == 13)
        bmScaleStore.flushSaveState()
        let bmScaleReopened = BrowserStore(documents: bmScaleDir)
        precondition(bmScaleReopened.tabs.count == 1500)
        precondition(bmScaleReopened.bookmarkFolders.count == 40)
        precondition(bmScaleReopened.bookmarks.count == 500)

        // EA-P2 v2 (1.4.4.4 / 1040406): BackNavigationPlanner + pending journal safety + goBack() == nil fallback
        let eaP2Parent = UUID()
        let eaP2Prev = UUID()
        precondition(BackNavigationPlanner.decide(
            hasHomeOverlay: true, tabIsHome: false, isHomeFromHold: false, prevTabID: nil,
            smartBackParentID: eaP2Parent, isNewChild: true, wasAdopted: false,
            hasMountedWebView: true, canGoBack: true, isLoading: true, isAtInitialChildItem: true
        ) == .dismissHomeOverlay)
        precondition(BackNavigationPlanner.decide(
            hasHomeOverlay: false, tabIsHome: true, isHomeFromHold: true, prevTabID: eaP2Prev,
            smartBackParentID: nil, isNewChild: false, wasAdopted: false,
            hasMountedWebView: false, canGoBack: false, isLoading: false, isAtInitialChildItem: false
        ) == .smartBackToHoldPrev(eaP2Prev, closeTab: true))
        precondition(BackNavigationPlanner.decide(
            hasHomeOverlay: false, tabIsHome: true, isHomeFromHold: false, prevTabID: nil,
            smartBackParentID: eaP2Parent, isNewChild: true, wasAdopted: false,
            hasMountedWebView: false, canGoBack: false, isLoading: false, isAtInitialChildItem: false
        ) == .smartBackToParent(eaP2Parent, closeTab: true))
        precondition(BackNavigationPlanner.decide(
            hasHomeOverlay: false, tabIsHome: true, isHomeFromHold: false, prevTabID: nil,
            smartBackParentID: eaP2Parent, isNewChild: true, wasAdopted: true,
            hasMountedWebView: false, canGoBack: false, isLoading: false, isAtInitialChildItem: false
        ) == .smartBackToParent(eaP2Parent, closeTab: false))
        precondition(BackNavigationPlanner.decide(
            hasHomeOverlay: false, tabIsHome: true, isHomeFromHold: false, prevTabID: nil,
            smartBackParentID: nil, isNewChild: false, wasAdopted: false,
            hasMountedWebView: false, canGoBack: false, isLoading: false, isAtInitialChildItem: false
        ) == .none)
        for history in [false, true] {
            precondition(BackNavigationPlanner.decide(
                hasHomeOverlay: false, tabIsHome: false, isHomeFromHold: false, prevTabID: nil,
                smartBackParentID: eaP2Parent, isNewChild: true, wasAdopted: false,
                hasMountedWebView: true, canGoBack: history, isLoading: true, isAtInitialChildItem: false,
                hasProvisionalOverCurrentItem: true
            ) == .cancelProvisional)
        }
        // A committed page with history still prefers WebKit while loading.
        precondition(BackNavigationPlanner.decide(
            hasHomeOverlay: false, tabIsHome: false, isHomeFromHold: false, prevTabID: nil,
            smartBackParentID: eaP2Parent, isNewChild: false, wasAdopted: false,
            hasMountedWebView: true, canGoBack: true, isLoading: true, isAtInitialChildItem: false
        ) == .webGoBack)
        // Loading/hung child tab Smart Backs to parent WITHOUT closing.
        precondition(BackNavigationPlanner.decide(
            hasHomeOverlay: false, tabIsHome: false, isHomeFromHold: false, prevTabID: nil,
            smartBackParentID: eaP2Parent, isNewChild: true, wasAdopted: false,
            hasMountedWebView: true, canGoBack: false, isLoading: true, isAtInitialChildItem: true
        ) == .smartBackToParent(eaP2Parent, closeTab: false))
        // Idle unused child tab closes ONLY when proven at unrevoked initial item and not adopted.
        precondition(BackNavigationPlanner.decide(
            hasHomeOverlay: false, tabIsHome: false, isHomeFromHold: false, prevTabID: nil,
            smartBackParentID: eaP2Parent, isNewChild: true, wasAdopted: false,
            hasMountedWebView: true, canGoBack: false, isLoading: false, isAtInitialChildItem: true
        ) == .smartBackToParent(eaP2Parent, closeTab: true))
        precondition(BackNavigationPlanner.decide(
            hasHomeOverlay: false, tabIsHome: false, isHomeFromHold: false, prevTabID: nil,
            smartBackParentID: eaP2Parent, isNewChild: true, wasAdopted: false,
            hasMountedWebView: true, canGoBack: false, isLoading: false, isAtInitialChildItem: false
        ) == .smartBackToParent(eaP2Parent, closeTab: false))
        precondition(BackNavigationPlanner.decide(
            hasHomeOverlay: false, tabIsHome: false, isHomeFromHold: false, prevTabID: nil,
            smartBackParentID: eaP2Parent, isNewChild: true, wasAdopted: true,
            hasMountedWebView: true, canGoBack: false, isLoading: false, isAtInitialChildItem: true
        ) == .smartBackToParent(eaP2Parent, closeTab: false))
        // Evicted/unmounted child tab Smart Backs to parent WITHOUT closing.
        precondition(BackNavigationPlanner.decide(
            hasHomeOverlay: false, tabIsHome: false, isHomeFromHold: false, prevTabID: nil,
            smartBackParentID: eaP2Parent, isNewChild: true, wasAdopted: false,
            hasMountedWebView: false, canGoBack: false, isLoading: false, isAtInitialChildItem: true
        ) == .smartBackToParent(eaP2Parent, closeTab: false))
        // Ordinary tab with no history and no valid parent opens Home.
        precondition(BackNavigationPlanner.decide(
            hasHomeOverlay: false, tabIsHome: false, isHomeFromHold: false, prevTabID: nil,
            smartBackParentID: nil, isNewChild: false, wasAdopted: false,
            hasMountedWebView: true, canGoBack: false, isLoading: true, isAtInitialChildItem: false
        ) == .openHome)
        // goBack() == nil fallback never closes child and prefers valid parent, else Home.
        precondition(BackNavigationPlanner.fallbackAfterGoBackNil(smartBackParentID: eaP2Parent) == .smartBackToParent(eaP2Parent, closeTab: false))
        precondition(BackNavigationPlanner.fallbackAfterGoBackNil(smartBackParentID: nil) == .openHome)
        // Transactional Smart Back: pending parent rejected, unrelated staged close NOT committed.
        let sbDir = try organizerDirectory(base, "ea-p2-smart-back-pending")
        let sbStore = BrowserStore(documents: sbDir)
        let sbMother = sbStore.activeTab!
        let sbOther = sbStore.openNewTab(urlString: "https://example.test/unrelated")
        let sbChild = sbStore.openChildTab(urlString: "https://example.test/child", from: sbMother)
        precondition(sbStore.requestTabClose(sbOther.id, staged: true, undoable: false) == nil)
        precondition(sbStore.pendingDeletedIDs.contains(sbOther.id))
        precondition(!sbStore.closeSmartBackChild(sbChild.id))
        precondition(sbStore.tab(withID: sbChild.id) != nil)
        precondition(sbStore.pendingDeletedIDs.contains(sbOther.id))
        let sbDir2 = try organizerDirectory(base, "ea-p2-smart-back-pending-parent")
        let sbStore2 = BrowserStore(documents: sbDir2)
        let sbMother2 = sbStore2.activeTab!
        let sbChild2 = sbStore2.openChildTab(urlString: "https://example.test/child2", from: sbMother2)
        let motherConfirm = sbStore2.requestTabClose(sbMother2.id, staged: true, undoable: false)!
        precondition(sbStore2.confirmTabClose(motherConfirm, choice: .branch))
        precondition(sbStore2.pendingDeletedIDs.contains(sbMother2.id))
        precondition(sbStore2.smartBackParent(for: sbChild2) == nil)
        precondition(!sbStore2.selectTab(sbMother2.id))
        let sbDir3 = try organizerDirectory(base, "ea-p2-smart-back-clean-close")
        let sbStore3 = BrowserStore(documents: sbDir3)
        let sbMother3 = sbStore3.activeTab!
        let sbChild3 = sbStore3.openChildTab(urlString: "https://example.test/child3", from: sbMother3)
        precondition(sbStore3.smartBackParent(for: sbChild3) == sbMother3.id)
        precondition(sbStore3.selectTab(sbMother3.id))
        precondition(sbStore3.closeSmartBackChild(sbChild3.id))
        precondition(sbStore3.tab(withID: sbChild3.id) == nil)
        // Annotated or adopted child tabs on initial page must NEVER auto-close; data persists.
        let sbDir4 = try organizerDirectory(base, "ea-p2-smart-back-metadata")
        let sbStore4 = BrowserStore(documents: sbDir4)
        let sbM4 = BrowserTab(urlString: "https://example.test/m4", title: "M4")
        let sbNote = BrowserTab(urlString: "https://example.test/note", title: "Note", groupRootID: sbM4.id)
        let sbTag = BrowserTab(urlString: "https://example.test/tag", title: "Tag", groupRootID: sbM4.id, tagIDs: [UUID()])
        let sbGroup = BrowserTab(urlString: "https://example.test/grp", title: "Grp", groupRootID: sbM4.id, groupTag: "reading")
        let sbAdopted = BrowserTab(urlString: "https://example.test/ad", title: "Ad", groupRootID: sbM4.id, wasAdopted: true)
        sbStore4.replaceTabs([sbM4, sbNote, sbTag, sbGroup, sbAdopted])
        _ = try sbStore4.saveTabNote("Keep me", on: sbNote.id, at: sbStore4.organizerRevision)
        precondition(sbStore4.selectTab(sbM4.id))
        precondition(!sbStore4.closeSmartBackChild(sbNote.id))
        precondition(sbStore4.tab(withID: sbNote.id)?.note == "Keep me")
        precondition(!sbStore4.closeSmartBackChild(sbTag.id))
        precondition(sbStore4.tab(withID: sbTag.id)?.hasTags == true)
        precondition(!sbStore4.closeSmartBackChild(sbGroup.id))
        precondition(sbStore4.tab(withID: sbGroup.id)?.groupTag == "reading")
        precondition(!sbStore4.closeSmartBackChild(sbAdopted.id))
        precondition(sbStore4.tab(withID: sbAdopted.id)?.wasAdopted == true)

        // EA-P1.2 (1.4.4.2 / 1040404): Usage Analytics (OFF/LIGHT/TRACE, privacy, quota immunity, drop/rotation, no double count, 1500 tabs)
        let usageOffDir = try organizerDirectory(base, "ea-p12-usage-off")
        let offDiag = Diagnostics(directory: usageOffDir, batchDelay: 60)
        offDiag.usage(.urlNoteOpen, surface: .urlMenu)
        offDiag.usage(.smartBack, surface: .toolbar)
        let offDone = DispatchSemaphore(value: 0)
        offDiag.flush { offDone.signal() }
        offDone.wait()
        precondition(!FileManager.default.fileExists(atPath: usageOffDir.appendingPathComponent("MiniCC-Trace.txt").path))

        let usageTraceDir = try organizerDirectory(base, "ea-p12-usage-trace")
        let traceDiag = Diagnostics(directory: usageTraceDir, batchDelay: 60)
        traceDiag.setMode(.trace, tabCount: 1500)
        // LIGHT mode must NOT collect or emit usage records.
        let usageLightDir = try organizerDirectory(base, "ea-p12-usage-light")
        let lightDiag = Diagnostics(directory: usageLightDir, batchDelay: 60)
        lightDiag.setMode(.light, tabCount: 1500)
        lightDiag.usage(.tabsSelect, surface: .tabsSheet)
        lightDiag.usage(.checkedExport, surface: .settings)
        lightDiag.count(.tabSelect)
        let lightDone = DispatchSemaphore(value: 0)
        lightDiag.flush { lightDone.signal() }
        lightDone.wait()
        let lightFile = usageLightDir.appendingPathComponent("MiniCC-Light.txt")
        precondition(FileManager.default.fileExists(atPath: lightFile.path))
        let lightText = try String(contentsOf: lightFile, encoding: .utf8)
        precondition(!lightText.contains("USAGE_SUMMARY") && !lightText.contains("USAGE "))
        precondition(!FileManager.default.fileExists(atPath: usageLightDir.appendingPathComponent("MiniCC-Trace.txt").path))

        for _ in 0..<400 { traceDiag.count(.tabSelect) }
        traceDiag.usage(.urlNoteOpen, surface: .urlMenu)
        traceDiag.usage(.urlNoteOpen, surface: .urlMenu)
        traceDiag.usage(.urlNoteOpen, surface: .urlMenu, outcome: .stale)
        traceDiag.usage(.tabsClose, surface: .tabsSheet, outcome: .attempted)
        traceDiag.usage(.tabsClose, surface: .tabsSheet, outcome: .cancel)
        traceDiag.usage(.checkedExport, surface: .settings)
        traceDiag.usage(.smartBack, surface: .toolbar)
        let traceDone = DispatchSemaphore(value: 0)
        traceDiag.flush { traceDone.signal() }
        traceDone.wait()
        let traceText = try String(contentsOf: usageTraceDir.appendingPathComponent("MiniCC-Trace.txt"), encoding: .utf8)
        precondition(traceText.contains("SESSION schema=3"))
        precondition(traceText.contains("USAGE_SUMMARY offered=7 keys=6 dropped_batches=0 dropped_events=0 storage_skipped_batches=0 storage_skipped_events=0 write_failed_batches=0 write_failed_events=0"))
        precondition(traceText.contains("window_us=") && traceText.contains("uncertain=0") && !traceText.contains("session_us="))
        precondition(traceText.contains("USAGE surface=urlMenu action=urlNoteOpen outcome=done count=2"))
        precondition(traceText.contains("USAGE surface=urlMenu action=urlNoteOpen outcome=stale count=1"))
        precondition(traceText.contains("USAGE surface=tabsSheet action=tabsClose outcome=attempted count=1"))
        precondition(traceText.contains("USAGE surface=tabsSheet action=tabsClose outcome=cancel count=1"))
        precondition(traceText.contains("USAGE surface=settings action=checkedExport outcome=done count=1"))
        precondition(!traceText.contains("action=bookmarkExport"))
        precondition(traceText.contains("USAGE surface=toolbar action=smartBack outcome=done count=1"))
        let usageLines = traceText.split(separator: "\n").filter { $0.hasPrefix("USAGE ") }
        precondition(usageLines.count == 6)
        for line in usageLines {
            precondition(!line.contains("http") && !line.contains("://") && !line.contains("example"))
        }

        // Usage-only batch (no Event samples) must still seal and write SESSION + USAGE_SUMMARY + USAGE.
        let usageOnlyDir = try organizerDirectory(base, "ea-p12-usage-only")
        let onlyDiag = Diagnostics(directory: usageOnlyDir, batchDelay: 60)
        onlyDiag.setMode(.trace, tabCount: 1500)
        onlyDiag.usage(.organizerTagCreate, surface: .groupPicker, outcome: .done)
        onlyDiag.usage(.organizerDissolve, surface: .organizer, outcome: .blocked)
        onlyDiag.usage(.undoTap, surface: .banner, outcome: .done)
        let onlyDone = DispatchSemaphore(value: 0)
        onlyDiag.flush { onlyDone.signal() }
        onlyDone.wait()
        let onlyText = try String(contentsOf: usageOnlyDir.appendingPathComponent("MiniCC-Trace.txt"), encoding: .utf8)
        precondition(onlyText.contains("SESSION schema=3"))
        precondition(onlyText.contains("USAGE_SUMMARY offered=3 keys=3 dropped_batches=0 dropped_events=0"))
        precondition(onlyText.contains("USAGE surface=groupPicker action=organizerTagCreate outcome=done count=1"))
        precondition(onlyText.contains("USAGE surface=organizer action=organizerDissolve outcome=blocked count=1"))
        precondition(onlyText.contains("USAGE surface=banner action=undoTap outcome=done count=1"))

        // Mode switch TRACE -> LIGHT must seal TRACE usage without leaking into LIGHT.
        let switchDir = try organizerDirectory(base, "ea-p12-usage-switch")
        let switchDiag = Diagnostics(directory: switchDir, batchDelay: 60)
        switchDiag.setMode(.trace, tabCount: 1500)
        switchDiag.usage(.tabsFilter, surface: .tabsSheet)
        switchDiag.setMode(.light, tabCount: 1500)
        switchDiag.usage(.tabsSearch, surface: .tabsSheet)
        let switchDone = DispatchSemaphore(value: 0)
        switchDiag.flush { switchDone.signal() }
        switchDone.wait()
        let switchTrace = try String(contentsOf: switchDir.appendingPathComponent("MiniCC-Trace.txt"), encoding: .utf8)
        let switchLight = try String(contentsOf: switchDir.appendingPathComponent("MiniCC-Light.txt"), encoding: .utf8)
        precondition(switchTrace.contains("USAGE surface=tabsSheet action=tabsFilter outcome=done count=1"))
        precondition(!switchTrace.contains("action=tabsSearch"))
        precondition(!switchLight.contains("USAGE_SUMMARY") && !switchLight.contains("USAGE "))

        let usageRotDir = try organizerDirectory(base, "ea-p12-usage-rot")
        let rotDiag = Diagnostics(directory: usageRotDir, batchDelay: 60, fileLimit: 4096)
        rotDiag.setMode(.trace, tabCount: 1500)
        var rotDone = DispatchSemaphore(value: 0)
        for _ in 0..<8 {
            rotDiag.usage(.dataExport, surface: .settings)
            rotDiag.usage(.organizerOpen, surface: .settings)
            rotDiag.flush { rotDone.signal() }
            rotDone.wait()
            rotDone = DispatchSemaphore(value: 0)
        }
        let rotPrev = usageRotDir.appendingPathComponent("MiniCC-Trace.previous.txt")
        let rotCurr = try String(contentsOf: usageRotDir.appendingPathComponent("MiniCC-Trace.txt"), encoding: .utf8)
        // 261 folds legacy TRACE generations into one bounded rolling file.
        precondition(!FileManager.default.fileExists(atPath: rotPrev.path))
        precondition(rotCurr.utf8.count <= 4096)
        precondition(rotCurr.contains("ROTATION retained_bytes="))
        precondition(rotCurr.contains("action=dataExport") && rotCurr.contains("action=organizerOpen"))

        let perfUsageDiag = Diagnostics(directory: try organizerDirectory(base, "ea-p12-usage-perf"), batchDelay: 60)
        perfUsageDiag.setMode(.trace, tabCount: 1500)
        let usageStart = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<1500 { perfUsageDiag.usage(.tabsSelect, surface: .tabsSheet) }
        let usageMs = Double(DispatchTime.now().uptimeNanoseconds - usageStart) / 1_000_000
        precondition(usageMs < 500, "Usage aggregation exceeded budget: \(usageMs) ms")
        let perfDone = DispatchSemaphore(value: 0)
        perfUsageDiag.flush { perfDone.signal() }
        perfDone.wait()

        print("EA organizer migration, recovery, transaction and metadata regressions passed")
    }

    private static func benchmarkOrganizer(in base: URL) throws {
        for count in [800, 1_500, 2_000, 5_000] {
            let directory = try organizerDirectory(base, "ea-workload-\(count)")
            var encodes = 0
            let store = BrowserStore(documents: directory, beforeSnapshotEncoding: { encodes += 1 })
            let tabs = (0..<count).map { index in
                BrowserTab(urlString: "https://example.org/\(index)", title: "Tab \(index)")
            }
            store.replaceTabs(tabs)
            store.flushSaveState()

            func timed<T>(_ action: () throws -> T) rethrows -> (T, Double) {
                let start = DispatchTime.now().uptimeNanoseconds
                let value = try action()
                return (value, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            }
            func apply(_ edit: BrowserStore.OrganizerEdit) throws {
                _ = try store.editOrganizer(edit, at: store.organizerRevision)
            }

            let (_, bare) = timed { store.tabListSnapshot().clusters.count }
            let (_, tags) = try timed {
                for index in 0..<120 { try apply(.createTag("Tag \(index)")) }
            }
            let ids = Set(tabs.dropFirst().map(\.id))
            let tagIDs = Set(store.tagCatalog.prefix(5).map(\.id))
            let (_, batch) = try timed {
                try apply(.membership(ids, add: tagIDs, remove: []))
                try apply(.membership(ids, add: [], remove: Set(tagIDs.prefix(2))))
            }
            for tab in tabs.prefix(20) { try apply(.note(tab.id, "Sample note")) }
            let (_, graph) = try timed { try apply(.reparent(ids, to: tabs[0].id)) }
            let (_, projection) = timed {
                let snapshot = store.tabListSnapshot()
                _ = snapshot.search("Tab 9")
                _ = snapshot.clusters(filter: .group, chip: store.tagCatalog[0].id.uuidString, activeRootID: nil)
                _ = snapshot.domains
            }
            let sample = tabs[1].id
            let (_, closeUndo) = timed {
                _ = store.requestTabClose(sample, undoable: true)
                _ = store.undoLastAction()
            }
            let before = encodes
            let (_, write) = timed { store.flushSaveState() }
            precondition(encodes == before + 1)
            let restored = BrowserStore(documents: directory)
            precondition(restored.tabs == store.tabs && restored.tagCatalog == store.tagCatalog)
            let metrics = [bare, tags, batch, graph, projection, closeUndo, write]
                .map { String(format: "%.2f", $0) }.joined(separator: "/")
            print("EA \(count) tabs | bare/catalog/batch/graph/query/close-undo/write ms \(metrics) | 1 encode")
        }
    }
}
