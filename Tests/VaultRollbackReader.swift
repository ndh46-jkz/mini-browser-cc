import Foundation

// Compile with Models.swift and Diagnostics.swift from exact Phase 06.
@main
struct ExactPhase06VaultRollback {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let files = FileManager.default
        let v3 = try Data(contentsOf: root.appendingPathComponent("v3.json"))
        let v5 = try Data(contentsOf: root.appendingPathComponent("v5.json"))
        let backup = try Data(contentsOf: root.appendingPathComponent("v5.bak"))
        for (name, primary) in [("v3", v3), ("v5", v5), ("corrupt", Data("broken".utf8)), ("missing", nil)] {
            let dir = root.appendingPathComponent(name + "-old-reader")
            try files.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? files.removeItem(at: dir) }
            let state = dir.appendingPathComponent("minibrowser_state.json")
            let fallback = state.appendingPathExtension("bak")
            try primary?.write(to: state)
            try backup.write(to: fallback)
            let store = BrowserStore(documents: dir)
            if name == "v3" {
                precondition(!store.recoveryRequired)
                precondition(store.resourceReference(for: ExactResourceURL("https://vault.example/Page?v=1#A")) != nil)
            } else {
                precondition(store.recoveryRequired && store.backupTabCount == nil)
                store.restoreBackup()
                store.flushSaveState()
                let actual = try? Data(contentsOf: state)
                let actualBackup = try Data(contentsOf: fallback)
                precondition(store.recoveryRequired && actual == primary && actualBackup == backup)
            }
        }
        print("Exact Phase 06 decoder: v3 open; v5, malformed and missing primary with protected backup fail closed")
    }
}
