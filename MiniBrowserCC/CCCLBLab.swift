import Foundation

enum LabMode: String, Codable, CaseIterable {
    case auto = "Auto"
    case control = "PR22 · player"
    case parity = "Parity · 1.5.20"
    case top = "Trang chính"
    case opaque = "Opaque"
    case loop = "Loopback"
    case loopRecent = "Loopback · 1.7.5 progressive"
    case noReferrer = "Không gửi referrer"
    case recent = "1.7.5 light"
    case progressive = "Progressive"
    case native = "Native"
    case nativeOpaque = "Native · opaque"
    case seekGate = "Đợi seekable"
    case immediate = "Không đợi 250 ms"

    var hlsFile: String {
        [.control, .recent, .loopRecent].contains(self) ? "ccclb-hls-1.7.5" : "ccclb-hls-1.5.20"
    }

    func plan(hls: Bool, document: Bool) -> [LabMode] {
        if self != .auto { return [self] }
        if !hls { return document ? [.native, .opaque] : [.opaque] }
        return document ? [.parity, .loopRecent, .native] : [.loopRecent, .loop, .nativeOpaque]
    }

    var needsDocument: Bool { ![.auto, .control, .loop, .loopRecent, .opaque, .nativeOpaque, .top].contains(self) }
    var requiresHLS: Bool { [.recent, .progressive, .loopRecent, .noReferrer, .parity].contains(self) }
    var nativeOnly: Bool { self == .native || self == .nativeOpaque }
    var delay: Int { self == .control || self == .immediate ? 0 : 250 }
    var progressive: Bool { [.control, .progressive, .loopRecent].contains(self) }
}

struct LabRun: Codable, Identifiable {
    struct Sample: Codable {
        let ms: Int
        let attempt: Int
        let event: String
    }

    static let launchID = UUID()
    var schema = "TRACE/ASTRA-2.0.0/2"
    // Optional for 6060601 imports. No invented dates or IDs for historical data.
    var startedUTC: Double?
    var launch: UUID?
    var session: UUID?
    var diagnosticsSession: UUID?
    var diagnosticsLaunch: UUID?
    var operation: UInt64?
    var interaction: UInt64?
    var sourceIDs: [String: String]?
    var initialPlayer: [String: Int]?
    var action: String?
    var selectedRow: Int?
    var interrupted: Bool?
    var priorValid: Int?
    var previewMs: Int?
    var captureReason: String?
    var http: Int?
    var build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
    var sha = sourceSHA()
    var id: UUID
    var parent: UUID?
    var testCase: Int
    var active: Bool
    var detailed: Bool
    var mode: LabMode?
    var frames = 0
    var valid = 0
    var candidates = 0
    var locator = "unknown"
    var documentMatch = "unknown"
    var jobLimit = 0
    var quality = [String]()
    var attempt = 0
    var firstValidMs: Int?
    var selectedAtMs: Int?
    var confirmedAtMs: Int?
    var workerAtMs: Int?
    var engineStarted = false
    var effective = [String]()
    var outcome = "running"
    var save = "untouched"
    var cleanup = false
    var last = ""
    var dropped = 0
    var elapsedMs = 0
    var events = [Sample]()
    var began = ProcessInfo.processInfo.systemUptime

    var workerSeconds: Int {
        let elapsed = (ProcessInfo.processInfo.systemUptime - began) * 1000
        return max(0, Int((elapsed - Double(workerAtMs ?? elapsedMs)) / 1000))
    }

    static func sourceSHA() -> String {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "LabSourceSHA") as? String,
              raw.count == 40, raw.allSatisfy({ $0.isHexDigit }) else { return "unknown" }
        return raw
    }

    mutating func add(_ event: String) {
        let ms = max(0, Int((ProcessInfo.processInfo.systemUptime - began) * 1000))
        if !cleanup { elapsedMs = ms }
        if event == "selection" { selectedAtMs = ms }
        if event.hasPrefix("confirm ") { confirmedAtMs = ms }
        if event.hasPrefix("valid ") {
            valid += 1
            if firstValidMs == nil { firstValidMs = ms }
        }
        if event.hasPrefix("avFallback ") {
            attempt += 1
            effective.append("A\(attempt) AVFoundation")
        }
        if event.hasPrefix("boot ") {
            if workerAtMs == nil { workerAtMs = ms }
            attempt += 1
            engineStarted = false
        }
        if event.hasPrefix("engine ") {
            if engineStarted { attempt += 1 }
            engineStarted = true
        }
        if effective.count < 20 && (event.hasPrefix("boot ") || event.hasPrefix("engine ")) {
            effective.append("A\(attempt) " + event)
        }
        if !cleanup && outcome == "running" { last = event }
        if events.count >= 300 {
            dropped += 1
            return
        }
        events.append(.init(ms: ms, attempt: attempt, event: event))
    }

    struct Attempt: Identifiable {
        let id: Int
        let engine: String
        let milliseconds: Int?
        let outcome: String?
    }

    var attempts: [Attempt] {
        let groups = Dictionary(grouping: events, by: \.attempt)
        return (0..<attempt).map { offset in
            let n = offset + 1
            let samples = groups[n] ?? []
            let engine = samples.first(where: { $0.event.hasPrefix("engine ") })?.event.dropFirst(7)
            let boot = samples.first(where: { $0.event.hasPrefix("boot ") })?.event.dropFirst(5)
            let native = samples.first?.event.hasPrefix("avFallback ") == true
            let label = native ? "AVFoundation" : String((engine ?? boot ?? "—").prefix { $0 != " " })
            let end = groups[n + 1]?.first?.ms ?? (cleanup && n == attempt ? elapsedMs : nil)
            let duration = samples.first.flatMap { start in end.map { max(0, $0 - start.ms) } }
            let failure = samples.last(where: { $0.event.hasPrefix("fallback ") || $0.event.hasPrefix("avFailed ") })?.event
            return Attempt(id: n, engine: label, milliseconds: duration,
                           outcome: failure ?? (n < attempt ? "chuyển" : outcome))
        }
    }

    var summary: String {
        "#\(testCase) · \(id.uuidString.prefix(6)) · \(mode?.rawValue ?? (action == "crop" ? "Ghép lại" : "Dò")) · \(valid)/\(frames) · \(elapsedMs) ms · \(outcome) · Kho \(save)"
    }
}

// Only closed vocabulary and measured numbers cross from the isolated script.
enum LabSignal {
    static func parse(_ body: [String: Any]) -> String? {
        guard let name = body["name"] as? String,
              ["segmentLimit","anchorCheck","tileBytes","crop","cropOffset","retained","verifyAnchor","recompose",
               "seekNudge","bufferJump","reload","manifestTiming","segmentTiming","levelTiming",
               "videoCallback","clockOnly","boundsStart","boundsEnd","frameFailure",
               "transport","manifestRequest","levelLoaded","audioLoaded","metadata","canPlay","seekable","seek",
               "recovery","valid","missing","black","duplicate","unconfirmed","native","hls",
               "manifest","level","audioTrack","frag","key","buffer","other","attach"].contains(name)
        else { return nil }
        let a = body["a"] as? Int ?? 0
        let b = body["b"] as? Int ?? 0
        let c = body["c"] as? Int ?? 0
        if let detail = body["detail"] as? String {
            let safe = ["LoadError","LoadTimeOut","ParsingError","IncompatibleCodecsError",
                        "AppendError","StalledError","other"].contains(detail) ? detail : "other"
            let status = (100...599).contains(a) ? String(a) : "unknown"
            return "\(name).\(safe) http=\(status) fatal=\(b) type=\(c)"
        }
        return "\(name) \(a) \(b) \(c)"
    }
}

struct LabArchive: Codable {
    var runs = [LabRun]()
    var rotated = 0
    var writeFailures: Int?
    var unreadable: Int?
    var checkpointsSkipped: Int?

    // This is only the small in-memory list shown in the workspace.
    mutating func keep(_ run: LabRun) {
        runs.removeAll { $0.id == run.id }
        runs.insert(run, at: 0)
        if runs.count > 40 { rotated += runs.count - 40; runs = Array(runs.prefix(40)) }
    }

    func export() throws -> Data {
        struct Package: Encodable {
            let summary: [String]
            let modes: [LabMode]
            let byMode: [String: [String]]
            let archive: LabArchive
        }
        var groups = [String: [String]]()
        for mode in LabMode.allCases {
            groups[mode.rawValue] = runs.filter { $0.mode == mode }.map(\.summary)
        }
        return try JSONEncoder().encode(Package(summary: runs.map(\.summary), modes: LabMode.allCases,
                                                byMode: groups, archive: self))
    }
}
