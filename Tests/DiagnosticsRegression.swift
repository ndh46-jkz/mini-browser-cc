import Foundation

@main
struct DiagnosticsRegression {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try countersAndLifecycle(in: root.appendingPathComponent("modes"))
        try rotation(in: root.appendingPathComponent("rotation"))
        try writerFailure(in: root.appendingPathComponent("failure"))
        try rejectsLinkedFile(in: root.appendingPathComponent("linked"))
        try backpressure(in: root.appendingPathComponent("backpressure"))
        try asynchronousWriter(in: root.appendingPathComponent("async"))
        print("Diagnostics regression passed")
    }

    private static func countersAndLifecycle(in directory: URL) throws {
        var clock: UInt64 = 1_000_000_000
        let diagnostics = Diagnostics(directory: directory, traceDuration: 0.25, now: { clock },
                                      scheduleBatch: { _, _ in })

        check(diagnostics.begin() == nil, "OFF.noTiming")
        diagnostics.count(.tabClose)
        diagnostics.memoryWarning()
        flush(diagnostics, "OFF.flush")
        check(!FileManager.default.fileExists(atPath: directory.path), "OFF.noDirectory")

        diagnostics.setMode(.light, tabCount: 800)
        DispatchQueue.concurrentPerform(iterations: 2_000) { _ in diagnostics.count(.listHit) }
        for value in 1...100 { diagnostics.quantity(.saveBacklog, UInt64(value)) }
        let stale = diagnostics.begin()
        diagnostics.setMode(.trace, tabCount: 2_000)
        diagnostics.end(.saveEncode, stale)
        check(diagnostics.begin(in: stale) == nil, "TRACE.rejectOldSampler")
        let timing = diagnostics.begin()
        clock += 10_000
        diagnostics.end(.navigationCommit, timing)
        for _ in 0..<999 { diagnostics.count(.tabUndo) }
        diagnostics.captureHealth([.appFootprintBytes: 42, .lowPowerMode: 0])
        diagnostics.memoryWarning()
        clock = 1_249_999_999
        check(diagnostics.begin() != nil, "TRACE.beforeExpiry")
        clock += 1
        check(diagnostics.begin() == nil, "TRACE.atExpiry")
        diagnostics.count(.webContentTermination)
        diagnostics.setMode(.off)
        flush(diagnostics, "TRANSITION.finalBatches")

        let light = read(directory, "MiniCC-Light.txt", "LIGHT.read")
        let trace = read(directory, "MiniCC-Trace.txt", "TRACE.read")
        let health = read(directory, "MiniCC-Health.txt", "HEALTH.read")
        check(light.contains("tabs=800 session=1 mode=LIGHT"), "LIGHT.header")
        check(trace.contains("tabs=2000 session=2 mode=TRACE"), "TRACE.header")
        check(light.contains("LIGHT listHit count=2000\n"), "LIGHT.concurrentCount")
        check(light.contains("count=100 measured=100 unit=count avg=50.5 min=1 max=100 p50_est=63 p95_est=100 p99_est=100"),
              "LIGHT.histogram")
        check(trace.contains("TRACE navigationCommit elapsed_us=10 value=10 unit=us"), "TRACE.timing")
        check(trace.split(separator: "\n").filter { $0.hasPrefix("TRACE ") }.count == 256, "TRACE.cap")
        check(!trace.contains("saveEncode"), "TRACE.rejectOldGeneration")
        check(!trace.contains("webContentTermination"), "TRACE.rejectAtExpiry")
        check(health.contains("traceDroppedSamples=744") && health.contains("traceBufferPeak=256"), "TRACE.dropAndPeak")
        check(health.contains("memoryWarning=1") && health.contains("appFootprintBytes=42 lowPowerMode=0"), "HEALTH.fields")

        diagnostics.count(.tabOpen)
        diagnostics.memoryWarning()
        flush(diagnostics, "OFF.secondFlush")
        check(light == read(directory, "MiniCC-Light.txt", "OFF.lightRead"), "OFF.keepLight")
        check(trace == read(directory, "MiniCC-Trace.txt", "OFF.traceRead"), "OFF.keepTrace")
        check(health == read(directory, "MiniCC-Health.txt", "OFF.healthRead"), "OFF.keepHealth")
        for line in (light + trace + health).split(separator: "\n") {
            let patterns = [
                #"^SESSION version=[\w.,-]+ build=[\w.,-]+ os=[\w.,-]+ model=[\w.,-]+ tabs=\d+ session=\d+ mode=(LIGHT|TRACE) elapsed_us=\d+$"#,
                #"^LIGHT [A-Za-z]+ count=\d+( measured=\d+ unit=(us|count) avg=[0-9.eE+-]+ min=\d+ max=\d+ p50_est=\d+ p95_est=\d+ p99_est=\d+)?$"#,
                #"^TRACE [A-Za-z]+ elapsed_us=\d+( value=\d+ unit=(us|count))?$"#,
                #"^(HEALTH|COLLECTOR)( [A-Za-z_]+=\d+)+$"#,
                #"^SCOPE( [a-z_]+=[A-Za-z0-9_]+)+$"#
            ]
            check(patterns.contains { line.range(of: $0, options: .regularExpression) != nil }, "PRIVACY.closedSchema", String(line))
        }
    }

    private static func rotation(in directory: URL) throws {
        // With a fixed clock and identical record counts, the second batch has identical bytes
        // except for an equal-width event name. The test proves replacement at the boundary.
        let limit = 2_048
        let diagnostics = Diagnostics(directory: directory, fileLimit: limit, now: { 0 },
                                      scheduleBatch: { _, _ in })
        diagnostics.setMode(.trace)
        for _ in 0..<20 { diagnostics.count(.mediaScan) }
        flush(diagnostics, "ROTATION.first")
        let old = read(directory, "MiniCC-Trace.txt", "ROTATION.firstRead")
        let fits = limit / old.utf8.count
        check(fits >= 1, "ROTATION.fixture")
        for index in 1...fits {
            for _ in 0..<20 { diagnostics.count(.listBuild) }
            flush(diagnostics, "ROTATION.flush.\(index)")
            let text = read(directory, "MiniCC-Trace.txt", "ROTATION.read.\(index)")
            let expected = index == fits ? old.utf8.count : (index + 1) * old.utf8.count
            check(text.utf8.count == expected && text.utf8.count <= limit, "ROTATION.byteCount.\(index)")
            check(text.contains("TRACE mediaScan ") == (index < fits), "ROTATION.replacement.\(index)")
            check(text.hasPrefix("SESSION "), "ROTATION.newHeader.\(index)")
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        check(Set(names) == ["MiniCC-Trace.txt", "MiniCC-Health.txt"], "ROTATION.noExtraFiles")
    }

    private static func writerFailure(in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("obstruction".utf8).write(to: directory)
        let diagnostics = Diagnostics(directory: directory, scheduleBatch: { _, _ in })
        diagnostics.setMode(.light)
        diagnostics.count(.tabClose)
        flush(diagnostics, "FAILURE.blocked")
        check((try? String(contentsOf: directory, encoding: .utf8)) == "obstruction", "FAILURE.preserveObstruction")
        try FileManager.default.removeItem(at: directory)
        diagnostics.count(.saveRetry)
        flush(diagnostics, "FAILURE.recover")
        check(read(directory, "MiniCC-Health.txt", "FAILURE.health").contains("writerFailures=2"), "FAILURE.report")
        check(read(directory, "MiniCC-Light.txt", "FAILURE.light").contains("LIGHT saveRetry"), "FAILURE.laterBatch")
    }

    private static func rejectsLinkedFile(in directory: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("unrelated.txt")
        let original = Data("unrelated data".utf8)
        try original.write(to: destination)
        try files.createSymbolicLink(at: directory.appendingPathComponent("MiniCC-Light.txt"), withDestinationURL: destination)
        let diagnostics = Diagnostics(directory: directory, scheduleBatch: { _, _ in })
        diagnostics.setMode(.light)
        diagnostics.count(.tabSelect)
        flush(diagnostics, "PRIVACY.linkFlush")
        check((try? Data(contentsOf: destination)) == original, "PRIVACY.rejectSymbolicLink")
    }

    private static func backpressure(in directory: URL) throws {
        let writer = DispatchQueue(label: "test.diagnostics.blocked")
        let diagnostics = Diagnostics(directory: directory, scheduleBatch: { _, _ in }, writerQueue: writer)
        writer.suspend()
        for index in 0..<10 {
            diagnostics.setMode(index.isMultiple(of: 2) ? .light : .trace)
            diagnostics.count(.tabSelect)
        }
        diagnostics.setMode(.off)
        writer.resume()
        flush(diagnostics, "BACKPRESSURE.drain")
        let health = read(directory, "MiniCC-Health.txt", "BACKPRESSURE.read")
        check(health.contains("pendingBatchDrops=6"), "BACKPRESSURE.limit")
        check(health.split(separator: "\n").filter { $0.hasPrefix("SESSION ") }.count == 4, "BACKPRESSURE.savedBatches")
    }

    private static func asynchronousWriter(in directory: URL) throws {
        let diagnostics = Diagnostics(directory: directory, batchDelay: 0.02)
        diagnostics.setMode(.trace)
        diagnostics.count(.navigationFinish)
        let file = directory.appendingPathComponent("MiniCC-Trace.txt")
        let deadline = DispatchTime.now() + 10
        while (try? String(contentsOf: file, encoding: .utf8).contains("TRACE navigationFinish ")) != true,
              DispatchTime.now() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        check(read(directory, file.lastPathComponent, "ASYNC.read").contains("TRACE navigationFinish "), "ASYNC.scheduler")
        diagnostics.setMode(.off)
        flush(diagnostics, "ASYNC.stop")
    }

    private static func flush(_ diagnostics: Diagnostics, _ id: String) {
        let done = DispatchSemaphore(value: 0)
        diagnostics.flush { done.signal() }
        check(done.wait(timeout: .now() + 10) == .success, id)
    }

    private static func read(_ directory: URL, _ name: String, _ id: String) -> String {
        do { return try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8) }
        catch { fail(id, String(describing: error)) }
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ id: String, _ detail: String = "") {
        if !condition() { fail(id, detail) }
    }

    private static func fail(_ id: String, _ detail: String) -> Never {
        FileHandle.standardError.write(Data(("Diagnostics regression [\(id)] \(detail)\n").utf8))
        exit(EXIT_FAILURE)
    }
}
