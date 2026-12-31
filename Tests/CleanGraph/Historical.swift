import Foundation

@main struct Historical {
    static func wait<T>(_ start: (@escaping (Result<T, Error>) -> Void) throws -> Void) throws -> T {
        var result: Result<T, Error>?
        try start { result = $0 }
        let end = Date().addingTimeInterval(30)
        while result == nil && Date() < end { _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
        return try result!.get()
    }

    static func main() throws {
        let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let dir = out.appendingPathComponent("Documents")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = BrowserStore(documents: dir)
        store.bookmarks = []
        let base = "https://test.example/"
        let root = store.openNewTab(urlString: base+"root", title: "Tài liệu")
        let url = base+"Đ".addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!+"?v=%2F&v=1#A"
        #if OLD
        let child = store.openChildTab(urlString: url, from: root)
        store.assignGroup("Đang đọc", to: child.id)
        store.addBookmark(title: "Trang cũ", urlString: base+"book")
        store.flushSaveState()
        #else
        #if LAB
        let version = "6.6.6", build = "6060602"
        _ = store.openNewTab(urlString: url, title: "Bài đọc")
        #else
        let version = "2.0.0.1", build = "2000001"
        _ = store.openChildTab(urlString: base+"other", from: root)
        #endif
        _ = store.openChildTab(urlString: base+"shared", from: root)
        let top = store.addBookmarkFolder(name: "Sách")!
        let sub = store.addBookmarkFolder(name: build, parentID: top.id)!
        precondition(store.addBookmark(title: "Trang riêng", urlString: base+"book", folderID: sub.id))
        precondition(store.addBookmark(title: "Hai", urlString: base+"two", folderID: sub.id))
        _ = try store.saveTabNote("NOT_IN_EXPORT", on: root.id, at: store.organizerRevision)
        store.flushSaveState()
        let grid = VaultRegression.capture(root.urlString)
        let intent = store.vaultIntent(job: grid.id, tab: root.id, source: root.exactResourceURL)!
        let _: Void = try wait { done in
            store.saveVault(intent, capture: grid, jpeg: VaultRegression.jpeg) { done($0.mapError { $0 as Error }) }
        }
        #if ASTRA
        let row = store.shelves()[0]
        let _: Void = try wait { done in
            store.changeShelf(row, .rename(ExactResourceURL(base+"vault-only"))) { done($0.mapError { $0 as Error }) }
        }
        #endif
        store.flushSaveState()
        let package: URL = try wait { _ = try store.createDataBackup(version: version, build: build, completion: $0) }
        try FileManager.default.copyItem(at: package, to: out.appendingPathComponent("source.miniccbackup"))
        #endif
        precondition(!store.saveFailed)
        print("Writer", store.tabs.count, store.bookmarks.count)
    }
}
