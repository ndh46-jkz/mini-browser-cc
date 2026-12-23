import Foundation

@main
struct DiagnosticsRegression {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("MiniCC-Diagnostics.txt")
        let diagnostics = Diagnostics(file: file, batchDelay: 0.05, traceDuration: 0.25)

        for _ in 0..<100 {
            precondition(diagnostics.begin() == nil)
            diagnostics.count(.tabClose)
        }
        Thread.sleep(forTimeInterval: 0.1)
        precondition(!FileManager.default.fileExists(atPath: directory.path))

        diagnostics.setMode(.light)
        for _ in 0..<25 {
            let timing = diagnostics.begin()
            diagnostics.end(.listBuild, timing)
        }
        diagnostics.count(.searchHit)
        var text = awaitText(in: file) { $0.contains("LIGHT listBuild count=25") && $0.contains("LIGHT searchHit") }
        precondition(text.split(separator: "\n").count == 2)

        let stale = diagnostics.begin()
        diagnostics.setMode(.trace)
        diagnostics.end(.saveWrite, stale)
        for _ in 0..<1_000 { diagnostics.count(.tabUndo) }
        text = awaitText(in: file) { $0.contains("TRACE dropped=") }
        precondition(text.components(separatedBy: "TRACE tabUndo ").count - 1 == 256)
        precondition(text.contains("TRACE dropped=744") && !text.contains("saveWrite"))

        Thread.sleep(forTimeInterval: 0.3)
        precondition(diagnostics.begin() == nil)
        diagnostics.count(.memoryWarning)
        diagnostics.setMode(.off)
        diagnostics.count(.webContentTermination)
        Thread.sleep(forTimeInterval: 0.1)
        let stoppedText = try String(contentsOf: file, encoding: .utf8)
        precondition(text == stoppedText)

        // Repeated batches beyond the file cap must replace the old data in one TXT.
        let rotation = Diagnostics(file: file, batchDelay: 0.02)
        rotation.setMode(.trace)
        for batch in 0..<25 {
            let event: Diagnostics.Event = batch == 24 ? .navigationFinish : .mediaScan
            for _ in 0..<256 { rotation.count(event) }
            Thread.sleep(forTimeInterval: 0.045)
        }
        text = awaitText(in: file) { $0.contains("TRACE navigationFinish ") }
        precondition(!text.contains("LIGHT listBuild"))
        precondition(text.utf8.count <= 256 * 1024)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        precondition(files == [file.lastPathComponent])
        let allowed = #"^(LIGHT [A-Za-z]+ count=[0-9]+ total_us=[0-9]+ max_us=[0-9]+|TRACE [A-Za-z]+ elapsed_us=[0-9]+ duration_us=[0-9]+|TRACE dropped=[0-9]+)$"#
        precondition(text.split(separator: "\n").allSatisfy { $0.range(of: allowed, options: .regularExpression) != nil })
        print("Diagnostics regression passed")

        if CommandLine.arguments.contains("--benchmark") {
            benchmark(file: directory.appendingPathComponent("benchmark.txt"))
        }
    }

    private static func awaitText(in file: URL, until condition: (String) -> Bool) -> String {
        let deadline = DispatchTime.now() + 4
        while DispatchTime.now() < deadline {
            if let text = try? String(contentsOf: file, encoding: .utf8), condition(text) { return text }
            Thread.sleep(forTimeInterval: 0.01)
        }
        preconditionFailure("Diagnostics batch did not arrive")
    }

    private static func benchmark(file: URL) {
        for count in [800, 2_000, 5_000] {
            for mode in DiagnosticsMode.allCases {
                let times = (0..<7).map { _ -> Double in
                    let diagnostics = Diagnostics(file: file, batchDelay: 10)
                    diagnostics.setMode(mode)
                    let start = DispatchTime.now().uptimeNanoseconds
                    for _ in 0..<count {
                        let timing = diagnostics.begin()
                        diagnostics.end(.listBuild, timing)
                        diagnostics.count(.searchHit)
                    }
                    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000
                }.sorted()
                print("\(count) timed/counter pairs, \(mode.rawValue): \(Int(times[times.count / 2])) µs median")
            }
        }
    }
}
