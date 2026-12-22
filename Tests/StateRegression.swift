import Foundation

@main
struct StateRegression {
    static func main() throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: dir) }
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
        store.tabs = [parent, child]
        store.activeTabID = child.id
        store.bookmarks = []
        store.checkedEntries = [CheckedEntry(normalizedURL: "test", displayURL: "test", note: "note")]
        store.flushSaveState()
        let first = try read(main)
        let loaded = BrowserStore(documents: dir)
        try check(loaded.tabs == store.tabs && loaded.bookmarks.isEmpty && loaded.checkedEntries == store.checkedEntries)
        try check(loaded.activeTabID == child.id)
        loaded.tabs[0].title = "updated"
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
        retry.tabs[0].title = "retry"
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
        restored.tabs = large
        restored.activeTabID = large.last?.id
        restored.bookmarks = [BookmarkItem(title: "Example", urlString: "https://example.org")]
        restored.autoPiPOnFullscreen = true
        restored.flushSaveState()
        let reopened = BrowserStore(documents: dir)
        try check(reopened.tabs == restored.tabs && reopened.bookmarks == restored.bookmarks)
        try check(reopened.checkedEntries == restored.checkedEntries && reopened.autoPiPOnFullscreen)
        if CommandLine.arguments.count == 2 {
            try files.copyItem(at: main, to: URL(fileURLWithPath: CommandLine.arguments[1]))
        }
        print("State regression passed")
    }
}
