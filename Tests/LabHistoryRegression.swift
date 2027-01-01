import Foundation

@main
struct LabHistoryRegression {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let log = root.appendingPathComponent("trace")
        try fm.createDirectory(at: log, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let keyFile = root.appendingPathComponent("key")
        let page = "https://canary.invalid/p?id=7"
        let doc = "https://frame.invalid/embed"
        func ids(_ value: String, _ reset: Bool = false) throws -> [String: String] {
            try LabIdentity(file: keyFile, reset: reset).identifiers(page: page, document: doc, media: value, kind: "HLS")
        }
        let a = "https://stream.invalid/movie?id=3&token=never-export"
        let first = try ids(a)
        let second = try ids(a)
        let other = try ids(a.replacingOccurrences(of: "id=3", with: "id=4"))
        let changed = try ids(a + "2")
        precondition(first == second && first.count == 7)
        precondition(first["site"] == other["site"] && first["candidate"] != other["candidate"])
        precondition(first["source"] != changed["source"] && first["family"] == changed["family"])
        precondition(first["family"] != other["family"])
        let reset = try ids(a, true)
        precondition(reset["page"] != first["page"])

        let session = UUID()
        var run = LabRun(id: UUID(), parent: nil, testCase: 4, active: false, detailed: true)
        run.launch = UUID()
        run.session = session
        run.startedUTC = Date().timeIntervalSince1970
        run.sourceIDs = first
        var older = run
        older.id = UUID()
        older.cleanup = true
        older.testCase = 3
        older.session = UUID()
        older.startedUTC = run.startedUTC! - 90000
        older.save = "saving"
        older.outcome = "preview"
        try JSONEncoder().encode(LabArchive(runs: [older], rotated: 10)).write(to: log.appendingPathComponent("runs.json"))
        try JSONEncoder().encode(run).write(to: log.appendingPathComponent(run.id.uuidString + ".json"))
        let history = LabHistory(root: log, limit: 2)
        let all = try history.snapshot()
        precondition(all.runs.count == 2 && all.runs.contains { $0.interrupted == true && !$0.cleanup })
        precondition(all.runs.contains { $0.save == "unknown" })
        for scope in [LabScope.test, .day, .session] {
            let filtered = try history.snapshot(scope: scope, session: session, test: 4)
            precondition(filtered.runs.map(\.id) == [run.id])
        }
        let exported = String(decoding: try all.export(), as: UTF8.self)
        for raw in ["canary", "invalid", "never-export", "https:", "token=", "jpeg", "cookie"] {
            precondition(!exported.contains(raw))
        }
        let smaller = LabHistory(root: log, limit: 1)
        let rotated = try smaller.snapshot()
        precondition(rotated.runs.count == 1 && rotated.rotated == 11)
        let tiny = try LabHistory(root: log, budget: 1).snapshot()
        precondition(tiny.runs.isEmpty && tiny.rotated == 12)
        // Same queue used by the app. Wait for the checkpoint before simulating a fresh launch.
        let journal = LabHistory(root: root.appendingPathComponent("daily"))
        var unfinished = run
        unfinished.launch = LabRun.launchID
        journal.record(unfinished, checkpoint: true) { fatalError("checkpoint failed") }
        let diagnostics = Diagnostics(directory: root, batchDelay: 60)
        diagnostics.setMode(.trace)
        let timing = diagnostics.begin(operation: true)
        let link = diagnostics.usage(.labStart, surface: .ccclb, operation: timing)!
        precondition(link.operation != 0)
        for _ in 0..<140 { diagnostics.usage(.labSelect, surface: .ccclb, operation: timing) }
        diagnostics.end(.ccclbTotal, timing)
        let flushed = DispatchSemaphore(value: 0)
        diagnostics.flush { flushed.signal() }
        flushed.wait()
        let trace = try String(contentsOf: root.appendingPathComponent("MiniCC-Trace.txt"), encoding: .utf8)
        let health = try String(contentsOf: root.appendingPathComponent("MiniCC-Health.txt"), encoding: .utf8)
        precondition(trace.contains("session=\(link.session)") && trace.contains("launch=\(link.launch)"))
        precondition(trace.contains("UI id=\(link.id) ") && trace.contains("op=\(link.operation) surface=ccclb action=labStart"))
        precondition(health.contains("ui_steps=128 omitted=13"))
        precondition(trace.contains("action=labSelect outcome=done count=140"))
        let expiredRoot = root.appendingPathComponent("expired")
        try fm.createDirectory(at: expiredRoot, withIntermediateDirectories: true)
        older.startedUTC = Date().timeIntervalSince1970 - 200 * 86400
        try JSONEncoder().encode(older).write(to: expiredRoot.appendingPathComponent(older.id.uuidString + ".json"))
        let expired = try LabHistory(root: expiredRoot).snapshot()
        precondition(expired.runs.isEmpty && expired.rotated == 1)
        let pendingID = unfinished.id
        journal.recent { result in
            let pending = try! result.get()
            precondition(pending.runs.first?.id == pendingID && pending.runs.first?.interrupted == nil)
            let deepDir = root.appendingPathComponent("Diagnostics")
            let deep = LabHistory(root: deepDir, limit: 70, singleFile: true)
            var last = run
            for _ in 0..<71 {
                last.id = UUID()
                deep.record(last) { fatalError("deep write failed") }
            }
            let lastID = last.id
            deep.recent { result in
                let archive = try! result.get()
                precondition(archive.runs.count == 70 && archive.runs[0].id == lastID && archive.rotated == 1)
                let files = try! fm.contentsOfDirectory(atPath: deepDir.path)
                precondition(files == ["deep-ccclb.json"])
                let reopened = try! LabHistory(root: deepDir, limit: 70, singleFile: true).snapshot()
                precondition(reopened.runs.allSatisfy { $0.interrupted == true })
                let json = try! String(contentsOf: deepDir.appendingPathComponent(files[0]), encoding: .utf8)
                precondition(!json.contains("canary") && !json.contains("never-export"))
                finish()
            }
            func finish() {
            journal.clear { ok in
                precondition(ok && fm.fileExists(atPath: keyFile.path))
                precondition(fm.fileExists(atPath: root.appendingPathComponent("MiniCC-Trace.txt").path))
                try! fm.removeItem(at: root)
                print("LAB identity, filtering, retention, restart, migration, privacy, UI correlation PASS")
                exit(0)
            }
            }
        }
        dispatchMain()
    }
}
