import Foundation

// Compile with Models.swift and Diagnostics.swift from the exact Phase 03 base.
@main
struct ExactPhase03DecoderCheck {
    static func main() throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        let files = FileManager.default
        for name in ["catalog-v1-original", "catalog-v2-original", "catalog-v3"] {
            let test = dir.appendingPathComponent(name + "-old-decoder")
            try files.createDirectory(at: test, withIntermediateDirectories: true)
            let bytes = try Data(contentsOf: dir.appendingPathComponent(name + ".json"))
            let state = test.appendingPathComponent("minibrowser_state.json")
            try bytes.write(to: state, options: .atomic)
            if name == "catalog-v3" {
                let backup = try Data(contentsOf: dir.appendingPathComponent("catalog-v3-backup.json"))
                try backup.write(to: state.appendingPathExtension("bak"), options: .atomic)
            }
            let browser = BrowserStore(documents: test)
            if name == "catalog-v3" {
                precondition(browser.recoveryRequired && browser.backupTabCount == nil)
                browser.flushSaveState()
                browser.restoreBackup()
                precondition(browser.recoveryRequired && browser.restoreFailed)
                let stillV3 = try Data(contentsOf: state)
                precondition(stillV3 == bytes)
            } else {
                precondition(!browser.recoveryRequired)
                let source = browser.tabs.first { $0.urlString == "https://catalog.example/Page?v=1#A" }!
                precondition(source.note != nil && browser.organizerRevision.alternateNotes(for: source.id) == ["Conflict"])
            }
        }
        print("Exact Phase 03 decoder: v1/v2 rollback PASS; v3 primary and protected backup refused")
    }
}
