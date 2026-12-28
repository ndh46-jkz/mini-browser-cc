// Compile with the exact 52880ce production writer and decoder.
import Foundation

@main
struct Historical1405 {
    static func main() throws {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args[2], isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if args[1] == "downgrade" {
            let current = URL(fileURLWithPath: args[3])
            let state = root.appendingPathComponent("minibrowser_state.json")
            let v5 = try Data(contentsOf: current)
            try v5.write(to: state)
            let old = BrowserStore(documents: root)
            precondition(!old.recoveryRequired && !old.tabs.isEmpty)
            old.showMediaFloatingButton.toggle()
            old.flushSaveState()
            let result = try JSONSerialization.jsonObject(with: Data(contentsOf: state)) as! [String: Any]
            precondition(result["tabMetadataVersion"] == nil && result["vaultAssets"] == nil)
            let rotated = try Data(contentsOf: state.appendingPathExtension("bak"))
            precondition(rotated == v5)
            print("Exact 1.4.0.5 reads v5 incompletely and overwrites the primary on save")
            return
        }
        let store = BrowserStore(documents: root)
        let parent = store.openNewTab(urlString: "https://historical.example/parent", title: "Parent")
        let child = store.openChildTab(urlString: "https://historical.example/child", from: parent)
        _ = store.openChildTab(urlString: "https://historical.example/sibling", from: parent, activate: false)
        store.assignGroup("Historical group", to: child.id)
        store.addBookmark(title: "Fixture bookmark", urlString: "https://historical.example/bookmark")
        store.trackClosedHistory = true
        let opened = store.openNewTab(urlString: "https://historical.example/opened", activate: false)
        store.recordClosedTabs([opened])
        _ = store.requestTabClose(opened.id)
        let checkedURL = "https://historical.example/checked"
        let checked = store.openNewTab(urlString: checkedURL, activate: false)
        _ = store.requestTabClose(checked.id, checkedURL: checkedURL)
        store.updateCheckedNote(entryID: store.checkedEntry(for: checkedURL)!.id, note: "Historical note")
        _ = store.selectTab(child.id)
        store.showMediaFloatingButton = true
        store.flushSaveState()
        store.autoPiPOnFullscreen.toggle()
        store.flushSaveState()
        precondition(!store.saveFailed)
        let state = root.appendingPathComponent("minibrowser_state.json")
        for file in [state, state.appendingPathExtension("bak"), root.appendingPathComponent("seen_closed_hashes.json")] {
            precondition(FileManager.default.fileExists(atPath: file.path))
        }
        print("Exact 1.4.0.5 historical writer fixture created")
    }
}
