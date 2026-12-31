import Foundation

@main struct Restore {
    struct Expected: Decodable {
        var tabs: [BrowserTab]
        var bookmarks: [BookmarkItem]
        var bookmarkFolders: [BookmarkFolder]
    }
    static func spin(_ ready: () -> Bool) {
        let end = Date().addingTimeInterval(60)
        while !ready() && Date() < end { _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
        precondition(ready())
    }
    static func wait<T>(_ start: (@escaping (Result<T, Error>) -> Void) throws -> DataOperationCancellation) throws -> T {
        var result: Result<T, Error>?
        let token = try start { result = $0 }
        spin { result != nil }
        withExtendedLifetime(token) {}
        return try result!.get()
    }
    static func main() throws {
        let args = CommandLine.arguments
        let expected = try JSONDecoder().decode(Expected.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BrowserStore(documents: dir)
        store.flushSaveState()
        let stage = try wait { try store.prepareDataRestore(from: URL(fileURLWithPath: args[1]), completion: $0) }
        precondition(stage.catalog.resources == 0 && stage.catalog.assets.isEmpty)
        let _: Void = try wait { try store.commitDataRestore(stage.id, completion: $0) }
        for _ in 0..<2 {
            let live = BrowserStore(documents: dir)
            spin { !live.dataActivating }
            precondition(!live.recoveryRequired && live.tabs == expected.tabs)
            precondition(live.bookmarks == expected.bookmarks && live.bookmarkFolders == expected.bookmarkFolders)
            precondition(live.shelves().isEmpty && live.tagCatalog.isEmpty && live.checkedEntries.isEmpty)
            let list = live.tabListSnapshot()
            for tab in expected.tabs {
                if let group = tab.groupTag {
                    precondition(list.search(group).contains { $0.id == tab.id })
                }
            }
            let clusters = list.clusters
            let latest = clusters.map { $0.latestAt }
            precondition(latest == latest.sorted(by: >))
            precondition(clusters.flatMap { [$0.root] + $0.children }.count == expected.tabs.count)
            for cluster in clusters {
                precondition(cluster.children.allSatisfy { $0.groupRootID == cluster.root.id })
                let times = cluster.children.map { $0.createdAt }
                precondition(times == times.sorted(by: >))
            }
            for id in [nil] + live.bookmarkFolders.map({ Optional($0.id) }) {
                let folders = live.bookmarkFolders(in: id)
                let items = live.bookmarks(in: id)
                precondition(folders.map { $0.sortOrder! } == Array(folders.indices))
                precondition(items.map { $0.sortOrder! } == Array(items.indices))
            }
            live.showMediaFloatingButton.toggle()
            live.flushSaveState()
            precondition(!live.saveFailed)
        }
        print("2.3.1 prepare, confirm, activate, save and reopen OK:", expected.tabs.count, "tabs,", expected.bookmarkFolders.count, "folders,", expected.bookmarks.count, "links")
    }
}
