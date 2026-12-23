import Foundation

enum DiagnosticsMode: String, CaseIterable {
    case off = "OFF"
    case light = "LIGHT"
    case trace = "TRACE"
}

/// Local diagnostics accept only vocabulary owned by the app, counts, and measurements.
final class Diagnostics {
    enum Event: String, CaseIterable {
        case tabSelect, tabOpen, tabClose, tabCommit, tabUndo, tabDedup, tabsSheet
        case closePlan, listHit, listMiss, listBuild, searchHit, searchMiss, searchBuild
        case saveMutation, saveEncode, saveWrite, saveFlush, saveBackground, saveRetry
        case saveFailure, saveQueueWait, saveBacklog, saveCoalesced, saveSnapshot
        case webViewHit, webViewCreate, webViewRemove, webViewEvict, poolSize, webContentTermination
        case navigationCommit, navigationFinish, navigationFailure, mainCallbackDelay
        case navigationRequestToResponse, navigationResponseTransfer
        case mainQueueDelay, mainStall, mediaScan, pipRequest, pipVerification, pipOwnershipChange
        case adBlockApply, adBlockFailure
    }

    enum HealthField: String, CaseIterable {
        case appFootprintBytes, appCPUPercentMilli, thermalState, lowPowerMode, memoryWarning
        case interfaceDownBytesPerSecond, interfaceUpBytesPerSecond
        case traceDroppedSamples, writerFailures, pendingBatchDrops, traceBufferPeak
        case collectorProbeNs, healthDroppedSamples
    }

    struct Timing {
        fileprivate let start: UInt64
        fileprivate let generation: UInt64
    }

    struct Header {
        let version: String
        let build: String
        let os: String
        let model: String

        fileprivate init(version: String, build: String, os: String, model: String) {
            // Only system and build metadata reach this initializer.
            let allowed = CharacterSet(charactersIn: "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.,_-")
            func token(_ value: String) -> String {
                guard !value.isEmpty, value.utf8.count <= 40,
                      value.unicodeScalars.allSatisfy(allowed.contains) else { return "unavailable" }
                return value
            }
            self.version = token(version)
            self.build = token(build)
            self.os = token(os)
            self.model = token(model)
        }

        fileprivate static func current() -> Header {
            let bundle = Bundle.main
            let os = ProcessInfo.processInfo.operatingSystemVersion
            var hardware = utsname()
            let model: String
            if uname(&hardware) == 0 {
                model = withUnsafeBytes(of: &hardware.machine) {
                    String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
                }
            } else {
                model = "unavailable"
            }
            return Header(version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unavailable",
                          build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unavailable",
                          os: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)", model: model)
        }
    }

    private struct Summary {
        var count: UInt64 = 0
        var measured: UInt64 = 0
        var sum = 0.0
        var minValue = UInt64.max
        var maxValue: UInt64 = 0
        // Zero has its own bucket. Positive bucket i ends at 2^i−1.
        var bins: [UInt64] = []
        var unit = ""

        mutating func add(_ value: UInt64?, unit: String) {
            count += 1
            guard let value else { return }
            measured += 1
            sum += Double(value)
            minValue = min(minValue, value)
            maxValue = max(maxValue, value)
            if bins.isEmpty { bins = Array(repeating: 0, count: 65) }
            bins[64 - value.leadingZeroBitCount] += 1
            self.unit = unit
        }

        func percentile(_ fraction: Double) -> UInt64 {
            let rank = UInt64((Double(measured) * fraction).rounded(.up))
            var seen: UInt64 = 0
            for (index, count) in bins.enumerated() {
                seen += count
                if seen >= rank {
                    let upper = index == 64 ? UInt64.max : (UInt64(1) << index) - 1
                    return min(maxValue, upper)
                }
            }
            return maxValue
        }

        var line: String {
            guard measured > 0 else { return "count=\(count)" }
            return "count=\(count) measured=\(measured) unit=\(unit) avg=\(sum / Double(measured)) min=\(minValue) max=\(maxValue) p50_est=\(percentile(0.50)) p95_est=\(percentile(0.95)) p99_est=\(percentile(0.99))"
        }
    }

    private struct Sample {
        let event: Event
        let elapsed: UInt64
        let value: UInt64?
        let unit: String
    }

    private struct HealthSample {
        let elapsed: UInt64
        let values: [HealthField: UInt64]
    }

    private struct Batch {
        let mode: DiagnosticsMode
        let session: UInt64
        let header: Header
        let tabs: Int
        let elapsed: UInt64
        let summaries: [Event: Summary]
        let samples: [Sample]
        let health: [HealthSample]
        let counters: [HealthField: UInt64]
    }

    static let traceDuration: TimeInterval = 300
    static let shared = Diagnostics(directory: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)
        .first?.appendingPathComponent("Diagnostics", isDirectory: true))

    private let queue: DispatchQueue
    private let lock = NSLock()
    private let directory: URL?
    private let now: () -> UInt64
    private let traceLimit: UInt64
    private let lightDelay: TimeInterval
    private let traceDelay: TimeInterval
    private let fileLimit: Int
    private let testSchedule: ((TimeInterval, DispatchWorkItem) -> Void)?
    private let sampleLimit = 256
    private let pendingLimit = 4
    private var mode: DiagnosticsMode = .off
    private var generation: UInt64 = 0
    private var started: UInt64 = 0
    private var header: Header?
    private var tabs = 0
    private var summaries: [Event: Summary] = [:]
    private var samples: [Sample] = []
    private var health: [HealthSample] = []
    private var counters: [HealthField: UInt64] = [:]
    private var pending: [Batch] = []
    private var writerRunning = false
    private var scheduled: DispatchWorkItem?
    private var scheduleID: UInt64 = 0
    private var writerFailures: UInt64 = 0
    private var pendingDrops: UInt64 = 0
    private var collectorTotalNs: UInt64 = 0
    private var collectorProbes: UInt64 = 0
    private var calls: UInt64 = 0

    init(directory: URL?, batchDelay: TimeInterval? = nil, traceDuration: TimeInterval = traceDuration,
         fileLimit: Int = 256 * 1024, now: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
         scheduleBatch: ((TimeInterval, DispatchWorkItem) -> Void)? = nil,
         writerQueue: DispatchQueue = DispatchQueue(label: "local.minibrowser.cc.diagnostics", qos: .background)) {
        self.queue = writerQueue
        self.directory = directory
        lightDelay = batchDelay ?? 30
        traceDelay = batchDelay ?? 5
        traceLimit = UInt64(traceDuration * 1_000_000_000)
        self.fileLimit = fileLimit
        self.now = now
        testSchedule = scheduleBatch
    }

    func setMode(_ newMode: DiagnosticsMode, tabCount: Int = 0) {
        lock.lock()
        defer { lock.unlock() }
        guard mode != newMode else { return }
        sealLocked()
        mode = newMode
        generation &+= 1
        if newMode != .off {
            header = .current()
            started = now()
            tabs = max(0, tabCount)
            // Record session metadata even when the user stays idle.
            scheduleLocked()
        }
    }

    func begin(in session: Timing? = nil) -> Timing? {
        lock.lock()
        defer { lock.unlock() }
        guard mode != .off, session == nil || session?.generation == generation else { return nil }
        let instant = now()
        guard acceptsLocked(instant) else { return nil }
        return Timing(start: instant, generation: generation)
    }

    func count(_ event: Event) {
        record(event, timing: nil, value: nil, unit: "")
    }

    func quantity(_ event: Event, _ value: UInt64) {
        record(event, timing: nil, value: value, unit: "count")
    }

    func end(_ event: Event, _ timing: Timing?) {
        guard let timing else { return }
        record(event, timing: timing, value: nil, unit: "us")
    }

    func shouldTrace(_ timing: Timing?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard mode == .trace, let timing, timing.generation == generation else { return false }
        return acceptsLocked(now())
    }

    func webTiming(_ event: Event, microseconds: UInt64, navigation: Timing) {
        record(event, timing: navigation, value: microseconds, unit: "us")
    }

    func captureHealth(_ values: [HealthField: UInt64], started timing: Timing? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard mode != .off, timing == nil || timing?.generation == generation else { return }
        let instant = now()
        guard acceptsLocked(instant) else { return }
        if health.count < 16 { health.append(HealthSample(elapsed: (instant - started) / 1000, values: values)) }
        else { counters[.healthDroppedSamples, default: 0] &+= 1 }
        scheduleLocked()
    }

    func memoryWarning() {
        lock.lock()
        defer { lock.unlock() }
        guard mode != .off, acceptsLocked(now()) else { return }
        counters[.memoryWarning, default: 0] &+= 1
        scheduleLocked()
    }

    /// Completes after batches sealed before this call have reached the writer.
    func flush(completion: @escaping () -> Void) {
        lock.lock()
        sealLocked()
        if writerRunning {
            queue.async(execute: DispatchWorkItem(block: completion))
            lock.unlock()
        } else {
            lock.unlock()
            completion()
        }
    }

    private func acceptsLocked(_ instant: UInt64) -> Bool {
        mode == .light || (mode == .trace && instant >= started && instant - started < traceLimit)
    }

    private func record(_ event: Event, timing: Timing?, value: UInt64?, unit: String) {
        lock.lock()
        defer { lock.unlock() }
        guard mode != .off, directory != nil, timing == nil || timing?.generation == generation else { return }
        calls &+= 1
        let probe = calls.isMultiple(of: 256)
        let instant = mode == .trace || timing != nil || probe ? now() : 0
        guard mode == .light || acceptsLocked(instant) else { return }
        let measured = value ?? timing.map { (instant - $0.start) / 1000 }
        if mode == .light {
            summaries[event, default: Summary()].add(measured, unit: unit)
        } else if samples.count < sampleLimit {
            samples.append(Sample(event: event, elapsed: (instant - started) / 1000, value: measured, unit: unit))
            counters[.traceBufferPeak] = UInt64(samples.count)
        } else {
            counters[.traceDroppedSamples, default: 0] &+= 1
        }
        scheduleLocked()
        if probe {
            collectorProbes &+= 1
            collectorTotalNs &+= now() - instant
        }
    }

    private func scheduleLocked() {
        guard scheduled == nil, directory != nil else { return }
        scheduleID &+= 1
        let ticket = scheduleID
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            if self.scheduleID == ticket { self.sealLocked() }
            self.lock.unlock()
        }
        scheduled = work
        let delay = mode == .trace ? traceDelay : lightDelay
        if let testSchedule { testSchedule(delay, work) }
        else { queue.asyncAfter(deadline: .now() + delay, execute: work) }
    }

    private func sealLocked() {
        scheduled?.cancel()
        scheduled = nil
        scheduleID &+= 1
        guard mode != .off, let directory, let header,
              !summaries.isEmpty || !samples.isEmpty || !health.isEmpty || !counters.isEmpty || writerFailures > 0 || pendingDrops > 0
                || generation != lastSealedGeneration else { return }
        lastSealedGeneration = generation
        if collectorProbes > 0 { counters[.collectorProbeNs] = collectorTotalNs / collectorProbes }
        if pending.count == pendingLimit {
            pending.removeFirst()
            pendingDrops &+= 1
        }
        pending.append(Batch(mode: mode, session: generation, header: header, tabs: tabs, elapsed: (now() - started) / 1000,
                             summaries: summaries, samples: samples, health: health, counters: counters))
        summaries = [:]
        samples = []
        health = []
        counters = [:]
        collectorProbes = 0
        collectorTotalNs = 0
        if !writerRunning {
            writerRunning = true
            queue.async { [weak self] in self?.drain(to: directory) }
        }
    }

    private var lastSealedGeneration: UInt64 = 0

    private func drain(to directory: URL) {
        while true {
            lock.lock()
            guard !pending.isEmpty else {
                writerRunning = false
                lock.unlock()
                return
            }
            let batch = pending.removeFirst()
            let failures = writerFailures
            let dropped = pendingDrops
            lock.unlock()

            let prefix = "SESSION version=\(batch.header.version) build=\(batch.header.build) os=\(batch.header.os) model=\(batch.header.model) tabs=\(batch.tabs) session=\(batch.session) mode=\(batch.mode.rawValue) elapsed_us=\(batch.elapsed)\n"
            let rows: [String]
            let name: String
            if batch.mode == .light {
                name = "MiniCC-Light.txt"
                rows = Event.allCases.compactMap { event in
                    batch.summaries[event].map { "LIGHT \(event.rawValue) \($0.line)" }
                }
            } else {
                name = "MiniCC-Trace.txt"
                rows = batch.samples.map { sample in
                    let value = sample.value.map { " value=\($0) unit=\(sample.unit)" } ?? ""
                    return "TRACE \(sample.event.rawValue) elapsed_us=\(sample.elapsed)\(value)"
                }
            }
            var healthRows = batch.health.map { sample in
                "HEALTH elapsed_us=\(sample.elapsed)" + HealthField.allCases.compactMap { field in
                    sample.values[field].map { " \(field.rawValue)=\($0)" }
                }.joined()
            }
            healthRows.insert("SCOPE footprint=app_process_only cpu=app_percent_milli network=device_en0_pdp_ip0_only thermal=0_nominal_1_fair_2_serious_3_critical absent_fields=unavailable", at: 0)
            var stats = batch.counters
            stats[.writerFailures] = failures
            stats[.pendingBatchDrops] = dropped
            healthRows.append("COLLECTOR " + HealthField.allCases.compactMap { field in
                stats[field].map { "\(field.rawValue)=\($0)" }
            }.joined(separator: " "))

            healthRows.append("SCOPE navigation_request_to_response=combined_wait_no_server_split main_delay=dispatched_probe_not_frame_latency collector_probe=sampled_producer_work_without_lock_wait")
            var newFailures: UInt64 = 0
            for (file, lines) in [(name, rows), ("MiniCC-Health.txt", healthRows)] {
                do { try write(prefix + lines.joined(separator: "\n") + "\n", to: directory, file: file) }
                catch { newFailures += 1 }
            }
            lock.lock()
            writerFailures &+= newFailures
            lock.unlock()
        }
    }

    private func write(_ text: String, to directory: URL, file: String) throws {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        guard try files.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        #if os(iOS)
        var localDirectory = directory
        if try localDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try localDirectory.setResourceValues(values)
        }
        #endif
        let url = directory.appendingPathComponent(file)
        let data = Data(text.utf8)
        guard data.count <= fileLimit else { throw CocoaError(.fileWriteOutOfSpace) }
        let size: Int
        do {
            let attributes = try files.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let bytes = attributes[.size] as? NSNumber else {
                throw CocoaError(.fileReadUnknown)
            }
            size = bytes.intValue
        } catch CocoaError.fileNoSuchFile {
            size = 0
        } catch CocoaError.fileReadNoSuchFile {
            size = 0
        }
        if size == 0 || size > fileLimit - data.count {
            // A complete new batch, including its header, atomically replaces the old file.
            try data.write(to: url, options: .atomic)
        } else {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            let originalSize = try handle.seekToEnd()
            do { try handle.write(contentsOf: data) }
            catch {
                try? handle.truncate(atOffset: originalSize)
                throw error
            }
        }
    }
}
