import Foundation

// Compile with Models and Diagnostics from the exact Phase 02 commit.
@main
struct ExactPhase02DecoderCheck {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let v2 = try Data(contentsOf: root.appendingPathComponent("resource-v2.json"))
        for name in ["rollback-v1", "collision-v1", "resource-v2"] {
            let directory = root.appendingPathComponent(name + "-reader")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let primary = directory.appendingPathComponent("minibrowser_state.json")
            let expected = try Data(contentsOf: root.appendingPathComponent(name + ".json"))
            try expected.write(to: primary)
            if name == "resource-v2" { try v2.write(to: primary.appendingPathExtension("bak")) }
            let store = BrowserStore(documents: directory)
            if name == "resource-v2" {
                precondition(store.recoveryRequired && store.backupTabCount == nil)
                store.flushSaveState()
                store.restoreBackup()
            } else {
                precondition(!store.recoveryRequired && store.tabs.contains { $0.hasNote })
            }
            let actual = try Data(contentsOf: primary)
            precondition(actual == expected)
        }
        print("Exact Phase 02 rollback reader preserves v1 and blocks v2 primary and fallback")
    }
}
