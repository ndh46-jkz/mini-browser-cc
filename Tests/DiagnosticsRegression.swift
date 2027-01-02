import Foundation

@main
struct DiagnosticsRegression {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try lifecycle(in: root.appendingPathComponent("lifecycle"))
        try burst(in: root.appendingPathComponent("burst"))
        try retention(in: root.appendingPathComponent("retention"))
        try writerFailure(in: root.appendingPathComponent("failure"))
        storageBackoff(in: root.appendingPathComponent("space"))
        try rejectsLinkedFile(in: root.appendingPathComponent("linked"))
        try backpressure(in: root.appendingPathComponent("backpressure"))
        priorityBackpressure(in: root.appendingPathComponent("priority"))
        try asynchronousWriter(in: root.appendingPathComponent("async"))
        print("Diagnostics regression passed")
    }

    private static func lifecycle(in directory: URL) throws {
        let clock = Clock()
        let log = Diagnostics(directory: directory, now: clock.read, scheduleBatch: { _, _ in })
        log.count(.listHit)
        log.captureHealth([.appFootprintBytes: 99])
        flush(log, "OFF.flush")
        check(log.begin() == nil && !FileManager.default.fileExists(atPath: directory.path), "OFF.noDirectory")

        log.setMode(.light, tabCount: 800)
        log.configure([.children: 70, .adBlock: 1])
        for value in 1...100 { log.quantity(.saveBacklog, UInt64(value)) }
        let stale = log.begin(operation: true)
        log.setMode(.trace, tabCount: 800)
        check(log.begin(in: stale) == nil, "TRACE.noStaleSampler")
        log.end(.saveEncode, stale)
        log.configure([.children: 70, .adBlock: 2])
        log.configure([.adBlock: 2])
        let operation = log.begin(operation: true)
        log.point(.navigationStart, in: operation)
        clock.advance(seconds: 1)
        log.end(.navigationCommit, operation)
        log.captureHealth([.appFootprintBytes: 42])
        flush(log, "TRACE.first")
        for _ in 0..<121 {
            clock.advance(seconds: 60)
            check(log.begin() != nil, "TRACE.staysEnabled")
            log.count(.tabSelect)
            flush(log, "TRACE.twoHours")
        }
        log.milestone(.background)
        log.setPaused(true)
        check(log.begin() == nil, "LIFECYCLE.pause")
        clock.advance(seconds: 120)
        log.setPaused(false)
        log.end(.saveEncode, operation)
        log.milestone(.foreground)
        log.count(.pipOwnershipChange)
        log.setMode(.off)
        flush(log, "LIFECYCLE.finalFlush")

        let light = read(directory, "Light")
        let trace = read(directory, "Trace")
        let health = read(directory, "Health")
        let traces = sessions(trace)
        check(Set(traces).count == 1, "TRACE.sessionSurvivesBackground")
        check(Set(sessions(light)).isSuperset(of: traces) && Set(sessions(health)).isSuperset(of: traces),
              "TIMELINE.sessionCrossStream")
        check(Set(launches(trace)).count == 1, "TIMELINE.launch")
        check(trace.contains("TRACE navigationStart t_us=0 op=1")
              && trace.contains("TRACE navigationCommit t_us=1000000 op=1 value=1000000 unit=us"), "CORRELATION.navigation")
        check(trace.contains("CONFIG rev=2 t_us=0 children=70 adBlock=2") && !trace.contains("CONFIG rev=3 t_us="),
              "CONFIG.deltaDedup")
        check(trace.contains("LIFECYCLE resume t_us=7381000000 value=120000000")
              && !trace.contains("TRACE saveEncode"), "LIFECYCLE.resumeAndStaleCompletion")
        check(light.contains("avg=50.5 min=1 max=100 p50_est=55 p95_est=95 p99_est=100"), "LIGHT.percentiles")
        check(health.contains("appFootprintBytes=42") && !health.contains("appCPUPercentMilli=0"), "HEALTH.missingVersusZero")
        check(trace.contains("LIFECYCLE end"), "LIFECYCLE.end")

        let next = Diagnostics(directory: directory, now: clock.read, scheduleBatch: { _, _ in })
        next.setMode(.trace)
        next.count(.memoryPressure)
        next.setMode(.off)
        flush(next, "LAUNCH.flush")
        let combined = read(directory, "Trace")
        check(Set(launches(combined)).count == 2 && Set(sessions(combined)).count == 2, "TIMELINE.independentLaunch")
        check(complete(combined), "TIMELINE.framing")
        let privacy = #"^(BEGIN|SESSION|CONFIG|WINDOW|LIFECYCLE|TRACE|LIGHT|HEALTH|SCOPE|COLLECTOR|WRITER|ROTATION|END)( [A-Za-z0-9_.=,:+-]+)+$"#
        for row in (light + combined + health).split(separator: "\n") {
            check(row.range(of: privacy, options: .regularExpression) != nil, "PRIVACY.closedSchema", String(row))
        }
        let tracePath = file(directory, "Trace")
        try FileManager.default.removeItem(at: tracePath)
        next.count(.webContentTermination)
        flush(next, "OFF.afterDelete")
        check(!FileManager.default.fileExists(atPath: tracePath.path), "OFF.deletedFileStaysDeleted")
    }

    private static func burst(in directory: URL) throws {
        let log = Diagnostics(directory: directory, scheduleBatch: { _, _ in })
        log.setMode(.trace)
        DispatchQueue.concurrentPerform(iterations: 40_000) { _ in log.count(.searchHit) }
        for _ in 0..<900 { log.count(.tabOpen) }
        for _ in 0..<100 { log.duration(.tabsSheet, microseconds: 80_000) }
        log.count(.webContentTermination)
        log.count(.saveFailure)
        log.memoryWarning()
        flush(log, "BURST.flush")
        let light = read(directory, "Light")
        let trace = read(directory, "Trace")
        let health = read(directory, "Health")
        check(light.contains("LIGHT searchHit count=40000") && !trace.contains("TRACE searchHit"), "BURST.aggregateOnly")
        check(trace.contains("trace_accepted=355 trace_dropped=648"), "BURST.accounting")
        check(trace.contains("TRACE webContentTermination") && trace.contains("TRACE saveFailure")
              && trace.contains("TRACE memoryPressure") && trace.contains("TRACE tabsSheet"), "BURST.priority")
        check(health.contains("trace_peak=355"), "BURST.bufferPeak")
    }

    private static func retention(in directory: URL) throws {
        let limit = 6_144
        let log = Diagnostics(directory: directory, fileLimit: limit, scheduleBatch: { _, _ in })
        log.setMode(.trace)
        let previous = file(directory, "Trace.previous")
        var lastSequence: Int?
        for i in 0..<45 {
            if i == 2 {
                try FileManager.default.moveItem(at: file(directory, "Trace"), to: previous)
            }
            for _ in 0..<35 { log.count(.listBuild) }
            flush(log, "ROTATION.flush")
            let trace = read(directory, "Trace")
            check(!FileManager.default.fileExists(atPath: previous.path), "TRACE.previousFolded")
            check(trace.utf8.count <= limit && complete(trace), "TRACE.totalQuota")
            let begins = trace.split(separator: "\n").filter { $0.hasPrefix("BEGIN ") }
            let seqs = begins.flatMap { tokens(String($0), key: "seq=") }.compactMap(Int.init)
            check(seqs.count == sessions(trace).count && !seqs.isEmpty, "TRACE.sessionPerBatch")
            if let lastSequence {
                check(seqs.last == lastSequence + 1, "TRACE.latest")
            }
            check(zip(seqs, seqs.dropFirst()).allSatisfy { $0.1 == $0.0 + 1 }, "TRACE.fifo")
            lastSequence = seqs.last
        }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
        check(files.count == 5, "ROTATION.twoLightTwoHealthOneTrace", "\(files.count)")
        for url in files {
            let length = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            check((length ?? 0) <= limit, "ROTATION.byteLimit")
            let content = try String(contentsOf: url, encoding: .utf8)
            check(complete(content), "ROTATION.completeBatch")
        }
        let before = read(directory, "Trace")
        let target = file(directory, "Trace")
        let handle = try FileHandle(forWritingTo: target)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("BEGIN torn\nTRACE incomplete".utf8))
        try handle.close()
        log.count(.webRestore)
        flush(log, "RECOVERY.tornFlush")
        let after = read(directory, "Trace")
        check(!after.contains("incomplete") && after.contains("TRACE webRestore") && complete(after), "RECOVERY.tornTail")
        check(before.contains("ROTATION") || read(directory, "Health").contains("rotations_total="), "ROTATION.metadata")
    }

    private static func writerFailure(in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("obstruction".utf8).write(to: directory)
        let log = Diagnostics(directory: directory, scheduleBatch: { _, _ in })
        log.setMode(.light)
        log.count(.tabClose)
        flush(log, "FAILURE.blocked")
        check((try? String(contentsOf: directory, encoding: .utf8)) == "obstruction", "FAILURE.preserveObstruction")
        try FileManager.default.removeItem(at: directory)
        log.count(.saveRetry)
        flush(log, "FAILURE.recover")
        check(read(directory, "Health").contains("writer_failures=2"), "FAILURE.report")
        check(read(directory, "Light").contains("LIGHT saveRetry"), "FAILURE.laterBatch")
    }

    private static func storageBackoff(in directory: URL) {
        let clock = Clock()
        let log = Diagnostics(directory: directory, fileLimit: 4_096, now: clock.read, scheduleBatch: { _, _ in })
        log.setMode(.trace)
        for _ in 0..<256 { log.count(.tabOpen) }
        flush(log, "SPACE.overBudget")
        log.count(.navigationStart)
        flush(log, "SPACE.skippedWindow")
        clock.advance(seconds: 31)
        log.count(.navigationFinish)
        flush(log, "SPACE.recovered")
        check(read(directory, "Health").contains("storage_failures=1 storage_skipped_batches=1 storage_skipped_events=1"),
              "SPACE.backoffAccounting")
        let trace = read(directory, "Trace")
        check(trace.contains("TRACE navigationFinish") && !trace.contains("TRACE navigationStart"), "SPACE.recoveryBoundary")
    }

    private static func rejectsLinkedFile(in directory: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("unrelated.txt")
        let original = Data("unrelated data".utf8)
        try original.write(to: destination)
        try files.createSymbolicLink(at: file(directory, "Light"), withDestinationURL: destination)
        let log = Diagnostics(directory: directory, scheduleBatch: { _, _ in })
        log.setMode(.light)
        log.count(.tabSelect)
        flush(log, "PATH.linkFlush")
        check((try? Data(contentsOf: destination)) == original, "PATH.rejectSymbolicLink")
    }

    private static func backpressure(in directory: URL) throws {
        let writer = DispatchQueue(label: "test.diagnostics.blocked")
        let log = Diagnostics(directory: directory, scheduleBatch: { _, _ in }, writerQueue: writer)
        writer.suspend()
        for index in 0..<10 {
            log.setMode(index.isMultiple(of: 2) ? .light : .trace)
            log.count(.tabSelect)
        }
        log.setMode(.off)
        writer.resume()
        flush(log, "BACKPRESSURE.drain")
        let health = read(directory, "Health")
        check(health.contains("dropped_batches=6 dropped_batch_events=6 queue_peak=4"), "BACKPRESSURE.limit")
        check(sessions(health).count == 4, "BACKPRESSURE.savedBatches")
    }

    private static func priorityBackpressure(in directory: URL) {
        let writer = DispatchQueue(label: "test.diagnostics.priority")
        let log = Diagnostics(directory: directory, scheduleBatch: { _, _ in }, writerQueue: writer)
        writer.suspend()
        log.setMode(.trace)
        log.count(.webContentTermination)
        log.flush {}
        for _ in 0..<8 {
            log.count(.tabSelect)
            log.flush {}
        }
        log.setMode(.off)
        writer.resume()
        flush(log, "BACKPRESSURE.priorityFlush")
        check(read(directory, "Trace").contains("TRACE webContentTermination"), "BACKPRESSURE.retainCriticalBatch")
    }

    private static func asynchronousWriter(in directory: URL) throws {
        let log = Diagnostics(directory: directory, batchDelay: 0.02)
        log.setMode(.trace)
        log.count(.navigationFinish)
        let path = file(directory, "Trace")
        let deadline = DispatchTime.now() + 10
        while (try? String(contentsOf: path, encoding: .utf8).contains("TRACE navigationFinish ")) != true,
              DispatchTime.now() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        check(read(directory, "Trace").contains("TRACE navigationFinish "), "ASYNC.scheduler")
        log.setMode(.off)
        flush(log, "ASYNC.stop")
    }

    private static func complete(_ text: String) -> Bool {
        let lines = text.split(separator: "\n")
        return text.hasSuffix("\n") && lines.first?.hasPrefix("BEGIN ") == true && lines.last?.hasPrefix("END ") == true
            && lines.filter { $0.hasPrefix("BEGIN ") }.count == lines.filter { $0.hasPrefix("END ") }.count
    }

    private static func sessions(_ text: String) -> [String] { tokens(text, key: "session=") }
    private static func launches(_ text: String) -> [String] { tokens(text, key: "launch=") }

    private static func tokens(_ text: String, key: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).filter { $0.hasPrefix(key) }.map { String($0.dropFirst(key.count)) }
    }

    private static func file(_ directory: URL, _ stream: String) -> URL {
        directory.appendingPathComponent("MiniCC-\(stream).txt")
    }

    private static func read(_ directory: URL, _ stream: String) -> String {
        do { return try String(contentsOf: file(directory, stream), encoding: .utf8) }
        catch { fail("IO.read.\(stream)", String(describing: error)) }
    }

    private static func flush(_ log: Diagnostics, _ id: String) {
        let done = DispatchSemaphore(value: 0)
        log.flush { done.signal() }
        check(done.wait(timeout: .now() + 10) == .success, id)
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ id: String, _ detail: String = "") {
        if !condition() { fail(id, detail) }
    }

    private static func fail(_ id: String, _ detail: String) -> Never {
        FileHandle.standardError.write(Data(("Diagnostics regression [\(id)] \(detail)\n").utf8))
        exit(EXIT_FAILURE)
    }

    private final class Clock {
        private let lock = NSLock()
        private var value: UInt64 = 1_000_000_000
        func read() -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        func advance(seconds: UInt64) {
            lock.lock()
            value += seconds * 1_000_000_000
            lock.unlock()
        }
    }
}
