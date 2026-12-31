import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

@main struct RunRegression {
    static func wait<T>(_ work: (@escaping (T) -> Void) -> Void) -> T {
        var result: T?
        work { value in precondition(result == nil); result = value }
        let end = Date().addingTimeInterval(12)
        while result == nil && Date() < end {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.004))
        }
        return result!
    }

    static func main() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BrowserStore(documents: dir)
        let root = store.openNewTab(urlString: "https://source.test/", title: "Đường về Đà Nẵng")
        let url = "https://clip.test/Film#1"
        let variants = "https://clip.test/film#2"
        let second = "https://clip.test/B"
        let checked = "https://blocked.test/Old"
        let known = CheckedEntry(normalizedURL: URLNormalizer.normalize(checked), displayURL: checked, note: "cũ")
        store.checkedEntries = [known]
        let text = [url, second, variants, url, checked, "https://user:password@example.test/", "xyz", root.urlString].joined(separator: "\r\n")
        let plan = store.previewIntake(text, root: root.id, keepVariants: false)!
        precondition(plan.urls.map(\.rawValue) == [url, second] && plan.similar == 1 && plan.repeated == 2)
        precondition(plan.checked == 1 && plan.invalid == 2)
        precondition(store.previewIntake(text, root: root.id, keepVariants: true)?.urls.count == 3)
        let n = store.tabs.count
        precondition(store.acceptIntake(plan, text: text + "\nhttps://new.test") == nil && store.tabs.count == n)
        let before = store.tabListChanges.revision
        let ids = store.acceptIntake(plan, text: text)!
        precondition(store.tabListChanges.revision == before + 1)
        precondition(store.activeTabID == root.id && store.tabs.count == n + 2 && store.childTabs(of: root.id).map(\.id) == ids)
        precondition(store.acceptIntake(plan, text: text) == nil)
        precondition(store.tabListSnapshot().clusters.first?.children.map(\.id) == ids)
        print("PASS intake, stale preview, variants, checked skip, single list publication")

        let old = store.tabListSnapshot()
        precondition(old.search("duong ve DA NANG").map(\.id) == [root.id])
        _ = try store.saveTabNote("Tập 12 · giữ lại", on: ids[1], at: store.organizerRevision)
        precondition(old.search("tap 12").isEmpty && store.tabListSnapshot().search("tap 12").first?.id == ids[1])
        store.trimTabProjections()
        precondition(store.tabListSnapshot().search("GIỮ LẠI").count == 1)
        let samples = ["HỒ CHÍ MINH", "Đặng", "điện ảnh", "Ảnh 𝐀 🧪", "ƘỆ","Đường–đi", "abcd", "aabaaaab", "ça va", "ÁÉ ♥", "女"]
        let tabs = (0..<800).map { BrowserTab(urlString: "https://example.test/\($0)", title: samples[$0 % samples.count]) }
        let index = TabSearchIndex(tabs: tabs, names: [:])
        let order = Array(tabs.indices.reversed())
        for q in samples + ["anh", "ab", "aab", "aaaab", "example.test", "00", "ng", "danG", "notfound"] {
            let search = LocalSearch.fold(q)
            let reference = order.filter { LocalSearch.fold(tabs[$0].title + "\n" + tabs[$0].urlString).contains(search) }
            precondition(index.results(search, tabs: tabs, order: order).map(\.id) == reference.map { tabs[$0].id })
        }
        precondition(LocalSearch.fold("ĐẶNG") == LocalSearch.fold("Đa\u{306}\u{323}ng"))
        precondition(store.addBookmark(title: "Đà Lạt", urlString: second))
        precondition(store.containsBookmark(urlString: second) && store.searchBookmarks(query: "da lat").bookmarks.count == 1)
        store.bookmarks = []
        precondition(!store.containsBookmark(urlString: second) && store.searchBookmarks(query: "da lat").bookmarks.isEmpty)
        print("PASS search oracle, Vietnamese NFC/NFD, Unicode, notes, stale index and bookmarks")

        precondition(store.beginReading(ids + ids, scope: .unchecked) && store.readingRun?.ids == ids)
        let stale = store.readingRevision
        store.pauseReading()
        precondition(!store.stepReading(1, revision: stale) && store.activeTabID == ids[0])
        precondition(store.resumeReading())
        let result: BrowserStore.ReadingSave = wait { done in
            store.saveReadingPage(revision: store.readingRevision, page: ExactResourceURL(url),
                                  stillReading: { true }, completion: done)
            store.selectTab(root.id)
        }
        guard case .saved = result else { preconditionFailure("late ACK hijacked reader") }
        precondition(store.presentedTabID == root.id && store.readingRun?.index == 0)
        precondition(store.readingCandidates(ids, scope: .unsaved) == [ids[1]])
        precondition(store.resumeReading())
        let next: BrowserStore.ReadingSave = wait { done in
            store.saveReadingPage(revision: store.readingRevision, page: ExactResourceURL(url),
                                  stillReading: { true }, completion: done)
        }
        guard case .advanced = next else { preconditionFailure() }
        precondition(store.activeTabID == ids[1] && store.shelves().count == 1)
        store.pauseReading()
        store.flushSaveState()
        precondition(!store.saveFailed)
        let cold = BrowserStore(documents: dir)
        precondition(cold.readingRun == store.readingRun && cold.resumeReading() && cold.activeTabID == ids[1])
        precondition(cold.stepReading(-1, revision: cold.readingRevision))
        _ = cold.requestTabClose(ids[0], undoable: true)
        precondition(cold.resumeReading() && cold.activeTabID == ids[1])
        precondition(cold.undoLastAction())
        precondition(cold.activeTabID == ids[0] && cold.readingRun?.current == ids[0])
        _ = cold.requestTabClose(ids[0], undoable: true)
        precondition(cold.resumeReading() && cold.selectTab(root.id) && cold.undoLastAction())
        precondition(cold.activeTabID == root.id && cold.readingRun?.current == ids[1])
        precondition(cold.resumeReading() && cold.stepReading(-1, revision: cold.readingRevision))
        let denied: BrowserStore.ReadingSave = wait { done in
            cold.saveReadingPage(revision: cold.readingRevision, page: ExactResourceURL(variants),
                                 stillReading: { true }, completion: done)
        }
        guard case .rejected = denied else { preconditionFailure() }
        precondition(cold.activeTabID == ids[0] && cold.readingRun?.index == 0)
        precondition(cold.stepReading(1, revision: cold.readingRevision))
        precondition(cold.stepReading(1, revision: cold.readingRevision) && cold.readingRun == nil)
        print("PASS save ACK, wrong URL, pause, resume, cold launch, skip closed, Undo, boundaries")

        let b = cold.tab(withID: ids[1])!
        cold.trackClosedHistory = true
        cold.recordClosedTabs([b])
        precondition(cold.toggleChecked(b.id, expected: b.exactResourceURL, previous: nil))
        precondition(cold.closedDate(for: b.urlString) == nil)
        let key = cold.checkedEntry(for: second)!.id
        cold.updateCheckedNote(entryID: key, note: "giữ")
        cold.deleteCheckedEntry(key)
        precondition(cold.undoLastAction() && cold.checkedEntry(for: second)?.note == "giữ")
        cold.deleteCheckedEntry(key)
        cold.recordClosedTabs([b])
        precondition(!cold.undoLastAction())
        let command = cold.requestTabClose(root.id, undoable: true)!
        _ = cold.updateMetadata(tabID: b.id, url: variants, title: "redirect")
        precondition(!cold.confirmTabClose(command, choice: .branch))
        let alias = cold.openNewTab(urlString: url, bypassDedup: true)
        let exact = cold.cleanupPlan(exactOnly: true, activePiPTabID: alias.id)
        precondition(exact.count == 1 && exact.replacements[ids[0]] == alias.id)
        precondition(cold.removeDuplicateTabs(activePiPTabID: ids[0], approved: exact) == 0)
        precondition(cold.removeDuplicateTabs(activePiPTabID: alias.id, approved: exact) == 1)
        precondition(cold.tab(withID: alias.id) != nil && cold.tab(withID: b.id) != nil)
        print("PASS checked history + Undo, stale closure, exact cleanup, changing PiP winner")
        try cuts(cold, dir: dir)
    }

    static func cuts(_ store: BrowserStore, dir: URL) throws {
        let page = store.openNewTab(urlString: "https://cut.example/")
        store.flushSaveState()
        let shelf = store.newShelf(for: page.id, url: page.exactResourceURL)!
        let data = Data(repeating: 7, count: 1024)
        let file = dir.appendingPathComponent("storage-fixture.mp4")
        try data.write(to: file)
        let item = VaultMedia(id: UUID(), resourceID: shelf.id, source: shelf.url, locator: nil,
                              created: Date(), format: .mp4, bytes: data.count, checksum: Data(SHA256.hash(data: data)),
                              duration: 24, originalBytes: data.count, parent: nil)
        let ranges = [ClipInterval(start: 0, end: 2), ClipInterval(start: 5, end: 7), ClipInterval(start: 10, end: 13)]
        let draft = CutDraft(item: item, ranges: ranges, removing: false, split: true)!
        precondition(CutDraft(item: item, ranges: ranges + [ranges[0]], removing: false, split: true) == nil)
        precondition(ClipInterval.seam(near: ranges.last!, kept: ranges, removing: false)?.0 == ranges[1])
        let kept = try ClipInterval.timeline(ranges, duration: 24, removing: true)
        precondition(ClipInterval.seam(near: ranges[2], kept: kept, removing: true)?.1.start == 13)
        let stored: Result<Void,VaultError> = wait { store.changeShelf(shelf, .add([(item, file)], replacing: nil), completion: $0) }
        try stored.get()
        store.rememberCut(draft, for: item)
        store.flushSaveState()
        let copy = BrowserStore(documents: dir)
        precondition(!copy.recoveryRequired && copy.cutDrafts[item.id] == draft)
        let loaded = copy.cutDrafts[item.id]!.restore(for: item)!
        precondition(loaded.map(\.start) == ranges.map(\.start) && loaded.map(\.end) == ranges.map(\.end))
        let row = copy.shelves().first { $0.id == shelf.id }!
        let removed: Result<Void,VaultError> = wait { copy.changeShelf(row, .remove([item.id]), completion: $0) }
        try removed.get()
        precondition(copy.cutDrafts.isEmpty && BrowserStore(documents: dir).cutDrafts.isEmpty)
        print("PASS cut geometry, selected seams, draft recovery and retirement (storage bytes only)")
    }
}
