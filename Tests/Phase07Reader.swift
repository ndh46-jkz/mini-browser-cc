import Foundation

// Compile with the exact final Phase 07 production sources.
@main
struct ExactFinalPhase07Reader {
    static func main() throws {
        let fixtures = URL(fileURLWithPath: CommandLine.arguments[1])
        let root = fixtures.appendingPathComponent("p07-final-reader")
        let storage = root.appendingPathComponent("MiniCC-Vault")
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try Data(contentsOf: fixtures.appendingPathComponent("portable-state.json"))
        let binary = try Data(contentsOf: fixtures.appendingPathComponent("portable.mcv"))
        try data.write(to: root.appendingPathComponent("minibrowser_state.json"))
        let reader = BrowserStore(documents: root)
        precondition(!reader.recoveryRequired && reader.vaultRows().count == 1)
        let row = reader.vaultRows()[0]
        precondition(row.metadata.note == "portable note")
        try binary.write(to: storage.appendingPathComponent(row.id.uuidString.lowercased() + ".asset"))
        let restored = try VaultStorage(documents: root).image(row.asset)
        let expected = try Data(contentsOf: fixtures.appendingPathComponent("expected.jpg"))
        precondition(restored == expected)
        print("Exact final Phase 07 reader reads P08 portable schema v5 and matching MCV2")
    }
}
