// Compiled alongside the original v0.3.5 private Snapshot declaration.
extension BrowserStore {
    static func verifyRollback(_ url: URL) throws {
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: url))
        precondition(snapshot.tabs.count == 800)
        precondition(snapshot.activeTabID == snapshot.tabs.last?.id)
        precondition(snapshot.tabs[799].groupRootID == snapshot.tabs[798].id)
        precondition(snapshot.tabs[799].groupTag == "child")
        precondition(snapshot.tabs[798].groupTag == "root")
        precondition(snapshot.bookmarks?.first?.title == "Example")
        precondition(snapshot.checkedEntries.first?.note == "note")
        precondition(snapshot.autoPiPOnFullscreen == true)
        print("Legacy snapshot decode passed")
    }
}

@main
struct LegacyReader {
    static func main() throws {
        try BrowserStore.verifyRollback(URL(fileURLWithPath: CommandLine.arguments[1]))
    }
}
