import Foundation

@main
struct DiagnosticsRegression {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("MiniCC-Diagnostics.txt")
        let scheduler = ManualBatchScheduler()
        var clock: UInt64 = 1_000_000_000
        let diagnostics = Diagnostics(file: file, batchDelay: 0.05, traceDuration: 0.25,
                                      now: { clock }, scheduleBatch: scheduler.enqueue)

        for _ in 0..<100 {
            check(diagnostics.begin() == nil, "OFF.begin")
            diagnostics.count(.tabClose)
        }
        check(scheduler.count == 0, "OFF.noBatch")
        check(!FileManager.default.fileExists(atPath: directory.path), "OFF.noFile")

        diagnostics.setMode(.light)
        DispatchQueue.concurrentPerform(iterations: 25) { _ in
            diagnostics.end(.listBuild, diagnostics.begin())
        }
        diagnostics.count(.searchHit)
        scheduler.runBatch("LIGHT.batch")
        var text = try read(file, "LIGHT.read")
        check(text.contains("LIGHT listBuild count=25 "), "LIGHT.concurrentCount")
        check(text.contains("LIGHT searchHit count=1 "), "LIGHT.counter")
        check(text.split(separator: "\n").count == 2, "LIGHT.aggregatedRows")

        let stale = diagnostics.begin()
        diagnostics.setMode(.trace)
        diagnostics.end(.saveWrite, stale)
        for _ in 0..<1_000 { diagnostics.count(.tabUndo) }
        scheduler.runBatch("TRACE.batch")
        text = try read(file, "TRACE.read")
        check(text.components(separatedBy: "TRACE tabUndo ").count - 1 == 256, "TRACE.sampleCap")
        check(text.contains("TRACE dropped=744\n"), "TRACE.dropCount")
        check(!text.contains("saveWrite"), "TRACE.staleGeneration")

        clock += 249_999_999
        check(diagnostics.begin() != nil, "TRACE.beforeExpiry")
        clock += 1
        check(diagnostics.begin() == nil, "TRACE.atExpiry")
        diagnostics.count(.memoryWarning)
        check(scheduler.count == 0, "TRACE.expiryDoesNotSchedule")
        diagnostics.setMode(.off)
        diagnostics.count(.webContentTermination)
        check(scheduler.count == 0, "OFF.afterTraceNoBatch")
        let stoppedText = try read(file, "OFF.afterTraceRead")
        check(text == stoppedText, "OFF.afterTraceUnchanged")

        let rotation = Diagnostics(file: file, now: { clock }, scheduleBatch: scheduler.enqueue)
        rotation.setMode(.trace)
        let fileCap = 256 * 1024
        let initialSize = text.utf8.count
        let batchSize = 256 * "TRACE mediaScan elapsed_us=0 duration_us=0\n".utf8.count
        let batchesToRotate = (fileCap - initialSize) / batchSize + 1
        for batch in 1...batchesToRotate {
            for _ in 0..<256 { rotation.count(.mediaScan) }
            scheduler.runBatch("ROTATION.batch.\(batch)")
            text = try read(file, "ROTATION.read.\(batch)")
            let expected = batch == batchesToRotate ? batchSize : initialSize + batch * batchSize
            check(text.utf8.count == expected, "ROTATION.byteCount.\(batch)",
                  "expected \(expected), got \(text.utf8.count)")
            check(text.utf8.count <= fileCap, "ROTATION.fileCap.\(batch)")
        }
        check(!text.contains("LIGHT listBuild"), "ROTATION.oldRowsReplaced")
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        check(files == [file.lastPathComponent], "ROTATION.singleFile", "\(files)")
        let allowed = #"^(LIGHT [A-Za-z]+ count=[0-9]+ total_us=[0-9]+ max_us=[0-9]+|TRACE [A-Za-z]+ elapsed_us=[0-9]+ duration_us=[0-9]+|TRACE dropped=[0-9]+)$"#
        check((stoppedText + text).split(separator: "\n").allSatisfy {
            $0.range(of: allowed, options: .regularExpression) != nil
        }, "PRIVACY.fixedSchema")

        // Exercise the default asynchronous writer separately. Wait for the actual
        // completed output so Dispatch timer latency cannot collapse logical batches.
        let asyncFile = directory.appendingPathComponent("async.txt")
        let asynchronous = Diagnostics(file: asyncFile, batchDelay: 0.02)
        asynchronous.setMode(.trace)
        asynchronous.count(.navigationFinish)
        let deadline = DispatchTime.now() + 10
        while (try? String(contentsOf: asyncFile, encoding: .utf8).contains("TRACE navigationFinish ")) != true,
              DispatchTime.now() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        let asyncText = try read(asyncFile, "ASYNC.writerCompleted")
        check(asyncText.contains("TRACE navigationFinish "), "ASYNC.expectedRow")
        print("Diagnostics regression passed")

        if CommandLine.arguments.contains("--benchmark") {
            benchmark(file: directory.appendingPathComponent("benchmark.txt"))
        }
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ id: String, _ detail: String = "") {
        guard condition() else {
            // Optimized Swift preconditions may omit their messages on Darwin.
            FileHandle.standardError.write(Data(("Diagnostics regression [\(id)] \(detail)\n").utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func read(_ file: URL, _ id: String) throws -> String {
        do {
            return try String(contentsOf: file, encoding: .utf8)
        } catch {
            check(false, id, "\(error)")
            throw error
        }
    }

    private final class ManualBatchScheduler {
        private var pending: [() -> Void] = []

        // The Diagnostics lock serializes calls to enqueue. Tests inspect or drain
        // after producers have joined, so the harness never overlaps those accesses.
        func enqueue(_ delay: TimeInterval, _ work: @escaping () -> Void) {
            check(delay > 0, "SCHEDULER.nonzeroDelay")
            pending.append(work)
        }

        var count: Int { pending.count }

        func runBatch(_ id: String) {
            check(count == 1, id, "expected one scheduled batch, got \(count)")
            pending.removeFirst()()
        }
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
