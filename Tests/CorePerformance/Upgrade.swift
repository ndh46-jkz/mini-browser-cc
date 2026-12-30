import Foundation

@main
struct Upgrade {
    static func main() throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        let store = BrowserStore(documents: dir)
        let page = "https://upgrade.example/a#1"
        var result: Result<Void, VaultError>?
        #if LAB
        let tab = store.openNewTab(urlString: page)
        _ = store.openChildTab(urlString: "https://upgrade.example/child", from: tab)
        _ = try store.saveTabNote("historical note", on: tab.id, at: store.organizerRevision)
        store.blockCheckedContent = true
        store.flushSaveState()
        let capture = VaultRegression.capture(page)
        let intent = store.vaultIntent(job: capture.id, tab: tab.id, source: capture.source)!
        store.saveVault(intent, capture: capture, jpeg: VaultRegression.jpeg) { result = $0 }
        #else
        let row = store.shelves()[0]
        let ids = store.tabs.map(\.id)
        let changed = ExactResourceURL("https://replacement.example/a#1")
        store.changeShelf(row, .rename(changed)) { result = $0 }
        #endif
        let end = Date().addingTimeInterval(15)
        while result == nil && end > Date() { _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
        try result!.get()
        store.flushSaveState()
        #if ASTRA
        let after = BrowserStore(documents: dir)
        precondition(after.tabs.map(\.id) == ids && after.blockCheckedContent)
        precondition(after.shelves()[0].metadata.note == "historical note")
        precondition(after.shelves()[0].id == row.id && after.shelves()[0].url == changed)
        precondition(after.vaultRows()[0].asset.capture.source.rawValue == page)
        #endif
    }
}
