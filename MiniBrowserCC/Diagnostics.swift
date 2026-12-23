import Foundation

enum DiagnosticsMode: String, CaseIterable {
    case off = "OFF"
    case light = "LIGHT"
    case trace = "TRACE"
}

/// Accepts only fixed event names and monotonic durations. Keep browser data out of this API.
final class Diagnostics {
    enum Event: Int, CaseIterable {
        case tabSelect, tabClose, tabUndo, closePlan, listHit, listBuild, searchHit, searchBuild
        case saveEncode, saveWrite, saveFlush, saveBackground, saveRetry, saveFailure, saveQueueWait
        case webViewHit, webViewCreate, webViewRemove, webViewEvict, webContentTermination
        case navigationCommit, navigationFinish, navigationFailure, mainCallbackDelay
        case mediaScan, pipRequest, pipVerification, pipOwnershipChange, memoryWarning, adBlockFailure
    }

    struct Timing {
        fileprivate let start: UInt64
        fileprivate let generation: Int
    }

    private struct Summary {
        var count = 0
        var total: UInt64 = 0
        var maximum: UInt64 = 0
    }

    private struct Sample {
        let event: Event
        let offset: UInt64
        let duration: UInt64
    }

    static let traceDuration: TimeInterval = 300
    static let shared = Diagnostics(file: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
        .first?.appendingPathComponent("MiniCC-Diagnostics.txt"))

    private let lock = NSLock()
    private let file: URL?
    private let maxFileBytes = 256 * 1024
    private let maxSamples = 256
    private let batchDelay: TimeInterval
    private let traceLimit: UInt64
    private let now: () -> UInt64
    // The scheduler must enqueue work without running it inline under the producer lock.
    private let scheduleBatch: (TimeInterval, @escaping () -> Void) -> Void

    private var mode: DiagnosticsMode = .off
    private var generation = 0
    private var sessionStart: UInt64 = 0
    private var summaries = Array(repeating: Summary(), count: Event.allCases.count)
    private var samples: [Sample] = []
    private var dropped = 0
    private var batchScheduled = false

    init(file: URL?, batchDelay: TimeInterval = 5, traceDuration: TimeInterval = Diagnostics.traceDuration,
         now: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
         scheduleBatch: ((TimeInterval, @escaping () -> Void) -> Void)? = nil) {
        self.file = file
        self.batchDelay = batchDelay
        self.now = now
        traceLimit = UInt64(traceDuration * 1_000_000_000)
        if let scheduleBatch {
            self.scheduleBatch = scheduleBatch
        } else {
            let queue = DispatchQueue(label: "local.minibrowser.cc.diagnostics", qos: .background)
            self.scheduleBatch = { delay, work in
                queue.asyncAfter(deadline: .now() + delay, execute: DispatchWorkItem(block: work))
            }
        }
    }

    func setMode(_ newMode: DiagnosticsMode) {
        lock.lock()
        defer { lock.unlock() }
        guard mode != newMode else { return }
        mode = newMode
        generation += 1
        sessionStart = newMode == .off ? 0 : now()
        if newMode == .off {
            summaries = Array(repeating: Summary(), count: Event.allCases.count)
            samples.removeAll(keepingCapacity: true)
            dropped = 0
        }
    }

    func begin() -> Timing? {
        lock.lock()
        defer { lock.unlock() }
        guard mode != .off else { return nil }
        let now = now()
        guard mode != .trace || now - sessionStart < traceLimit else { return nil }
        return Timing(start: now, generation: generation)
    }

    func end(_ event: Event, _ timing: Timing?) {
        guard let timing else { return }
        record(event, timing: timing)
    }

    func count(_ event: Event) {
        record(event, timing: nil)
    }

    private func record(_ event: Event, timing: Timing?) {
        lock.lock()
        defer { lock.unlock() }
        guard mode != .off, let file, (timing?.generation ?? generation) == generation else { return }
        let now = mode == .trace || timing != nil ? now() : 0
        let duration = timing.map { now - $0.start } ?? 0
        if mode == .trace {
            guard now - sessionStart < traceLimit else { return }
            if samples.count < maxSamples {
                samples.append(Sample(event: event, offset: now - sessionStart, duration: duration))
            } else if dropped < Int.max {
                dropped += 1
            }
        } else {
            let index = event.rawValue
            summaries[index].count += 1
            summaries[index].total += duration
            summaries[index].maximum = max(summaries[index].maximum, duration)
        }
        if !batchScheduled {
            batchScheduled = true
            scheduleBatch(batchDelay) { [weak self] in self?.flush(to: file) }
        }
    }

    private func flush(to file: URL) {
        lock.lock()
        let batchGeneration = generation
        let summaries = self.summaries
        let samples = self.samples
        let dropped = self.dropped
        self.summaries = Array(repeating: Summary(), count: Event.allCases.count)
        self.samples.removeAll(keepingCapacity: true)
        self.dropped = 0
        batchScheduled = false
        lock.unlock()

        var lines = Event.allCases.compactMap { event -> String? in
            let summary = summaries[event.rawValue]
            guard summary.count > 0 else { return nil }
            return "LIGHT \(event) count=\(summary.count) total_us=\(summary.total / 1000) max_us=\(summary.maximum / 1000)"
        }
        lines += samples.map { "TRACE \($0.event) elapsed_us=\($0.offset / 1000) duration_us=\($0.duration / 1000)" }
        if dropped > 0 { lines.append("TRACE dropped=\(dropped)") }
        guard !lines.isEmpty else { return }
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        lock.lock()
        let canWrite = mode != .off && generation == batchGeneration
        lock.unlock()
        guard canWrite else { return }
        do {
            let files = FileManager.default
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let size = (try? files.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
            if size == 0 || size + data.count > maxFileBytes {
                // Rotate in place. Keep one file with the latest complete batch.
                try data.write(to: file, options: .atomic)
            } else {
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            }
        } catch {
            // Diagnostics are best effort and never enter the browser save path.
        }
    }
}
