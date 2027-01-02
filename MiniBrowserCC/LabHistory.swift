import Foundation

enum LabScope: String, CaseIterable {
    case all = "Tất cả", week = "7 ngày", day = "24 giờ", session = "Phiên này", test = "Ca đang chọn"
}

// Serial-queue confined. Updates replace only the affected run, never the whole history.
final class LabHistory {
    static let shared = LabHistory(root: FileManager.default.urls(for: .documentDirectory,
        in: .userDomainMask)[0].appendingPathComponent("Diagnostics"), limit: 70, singleFile: true)
    private let queue = DispatchQueue(label: "MiniCC.Lab.History", qos: .utility)
    private let root: URL
    private let limit: Int
    private let budget: Int
    private let fm = FileManager.default
    private let slots = DispatchSemaphore(value: 4)
    private struct Entry {
        let date: Double
        let bytes: Int
    }
    private struct Stats: Codable {
        var rotated = 0
        var failures = 0
        var skipped = 0
    }
    private var stats = Stats()
    private var index = [UUID: Entry]()
    private var loaded = false
    private var recoveredInterruption = false
    private var unreadable = 0
    private var info: URL { root.appendingPathComponent("stats.json") }
    private var legacy: URL { root.appendingPathComponent("runs.json") }
    private func file(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString + ".json") }

    private let singleFile: Bool
    private var archive = LabArchive()
    private var deepURL: URL { root.appendingPathComponent("deep-ccclb.json") }
    private var lastCheckpoint: (UUID, TimeInterval)?

    init(root: URL, limit: Int = 1200, budget: Int = 24 * 1024 * 1024, singleFile: Bool = false) {
        self.singleFile = singleFile
        self.root = root
        self.limit = limit
        self.budget = budget
    }

    private func prepare() throws {
        guard !loaded else { return }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        if singleFile {
            if fm.fileExists(atPath: deepURL.path) {
                archive = try JSONDecoder().decode(LabArchive.self, from: Data(contentsOf: deepURL))
                var changed = false
                for i in archive.runs.indices where archive.runs[i].launch != LabRun.launchID {
                    if !archive.runs[i].cleanup && archive.runs[i].interrupted != true {
                        recoveredInterruption = true
                        archive.runs[i].interrupted = true
                        archive.runs[i].outcome = "interrupted"
                        archive.runs[i].interruptionReason = "previousLaunchUnfinished"
                        changed = true
                    }
                    if archive.runs[i].save == "saving" { archive.runs[i].save = "unknown"; changed = true }
                }
                if changed { try flushArchive() }
            }
            loaded = true
            return
        }
        if fm.fileExists(atPath: info.path) {
            stats = try JSONDecoder().decode(Stats.self, from: Data(contentsOf: info))
        }
        if fm.fileExists(atPath: legacy.path) {
            let old = try JSONDecoder().decode(LabArchive.self, from: Data(contentsOf: legacy))
            stats.rotated = max(stats.rotated, old.rotated)
            for run in old.runs where !fm.fileExists(atPath: file(run.id).path) { try put(run) }
            try saveStats()
            try fm.removeItem(at: legacy)
        }
        index.removeAll()
        unreadable = 0
        for url in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) {
            guard url.pathExtension == "json", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { continue }
            let resource = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let date = resource.contentModificationDate?.timeIntervalSince1970 ?? 0
            index[id] = Entry(date: date, bytes: resource.fileSize ?? 0)
            guard var run = try? decode(id), run.id == id else { unreadable += 1; continue }
            if let started = run.startedUTC { index[id] = Entry(date: started, bytes: resource.fileSize ?? 0) }
            if run.launch != LabRun.launchID && ((!run.cleanup && run.interrupted != true) || run.save == "saving") {
                if !run.cleanup {
                    run.interrupted = true
                    run.outcome = "interrupted"
                }
                if run.save == "saving" { run.save = "unknown" }
                try put(run)
            }
        }
        try rotate()
        loaded = true
    }

    private func decode(_ id: UUID) throws -> LabRun {
        try JSONDecoder().decode(LabRun.self, from: Data(contentsOf: file(id)))
    }

    private func flushArchive() throws {
        archive.checkpointsSkipped = stats.skipped
        archive.writeFailures = stats.failures
        try JSONEncoder().encode(archive).write(to: deepURL, options: .atomic)
    }

    private func saveStats() throws {
        guard !singleFile else { return }
        try JSONEncoder().encode(stats).write(to: info, options: .atomic)
    }

    private func put(_ run: LabRun) throws {
        let bytes = try JSONEncoder().encode(run)
        try bytes.write(to: file(run.id), options: .atomic)
        index[run.id] = Entry(date: run.startedUTC ?? Date().timeIntervalSince1970, bytes: bytes.count)
    }

    private func rotate() throws {
        let cutoff = Date().timeIntervalSince1970 - 180 * 86400
        var total = index.values.reduce(0) { $0 + $1.bytes }
        let before = stats.rotated
        for (id, entry) in index.sorted(by: { $0.value.date < $1.value.date }) {
            if index.count <= limit && total <= budget && entry.date >= cutoff { break }
            try fm.removeItem(at: file(id))
            total -= entry.bytes
            index[id] = nil
            stats.rotated += 1
        }
        if stats.rotated != before { try saveStats() }
    }

    func record(_ run: LabRun, checkpoint: Bool = false, failed: @escaping () -> Void) {
        if checkpoint && slots.wait(timeout: .now()) != .success {
            queue.async { self.stats.skipped += 1 }
            return
        }
        queue.async {
            defer { if checkpoint { self.slots.signal() } }
            do {
                try self.prepare()
                if self.singleFile {
                    let now = ProcessInfo.processInfo.systemUptime
                    if checkpoint, let last = self.lastCheckpoint, last.0 == run.id, now - last.1 < 2 { return }
                    if let i = self.archive.runs.firstIndex(where: { $0.id == run.id }) {
                        self.archive.runs[i] = run
                    } else {
                        self.archive.runs.insert(run, at: 0)
                        if self.archive.runs.count > self.limit {
                            self.archive.runs.removeLast()
                            self.archive.rotated += 1
                        }
                    }
                    try self.flushArchive()
                    self.lastCheckpoint = (run.id, now)
                    return
                }
                let fresh = self.index[run.id] == nil
                try self.put(run)
                if fresh || !checkpoint { try self.rotate() }
                if !checkpoint { try self.saveStats() }
            } catch {
                self.stats.failures += 1
                try? self.saveStats()
                DispatchQueue.main.async { failed() }
            }
        }
    }

    // Call only on the writer queue, or from an isolated regression harness.
    func snapshot(scope: LabScope = .all, session: UUID? = nil, test: Int = 0, recent: Bool = false) throws -> LabArchive {
        try prepare()
        if singleFile { return self.archive }
        try rotate()
        var archive = LabArchive()
        archive.rotated = stats.rotated
        archive.writeFailures = stats.failures
        archive.checkpointsSkipped = stats.skipped
        archive.unreadable = unreadable
        let now = Date().timeIntervalSince1970
        for (id, _) in index.sorted(by: { $0.value.date > $1.value.date }) {
            guard let run = try? decode(id) else { continue }
            switch scope {
            case .session: guard session != nil && run.session == session else { continue }
            case .test: guard run.testCase == test else { continue }
            case .day, .week: guard let date = run.startedUTC, now - date <= (scope == .day ? 1 : 7) * 86400 else { continue }
            case .all: break
            }
            archive.runs.append(run)
            if recent && archive.runs.count == 40 { break }
        }
        return archive
    }

    func recoverInterrupted(_ completion: @escaping (Bool) -> Void) {
        queue.async {
            try? self.prepare()
            let interrupted = self.recoveredInterruption
            self.recoveredInterruption = false
            DispatchQueue.main.async { completion(interrupted) }
        }
    }

    func recent(_ completion: @escaping (Result<LabArchive, Error>) -> Void) {
        queue.async {
            let result = Result { try self.snapshot(recent: true) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func export(_ scope: LabScope, session: UUID, test: Int, completion: @escaping (Result<Data, Error>) -> Void) {
        queue.async {
            let result = Result { try self.snapshot(scope: scope, session: session, test: test).export() }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func clear(_ completion: @escaping (Bool) -> Void) {
        queue.async {
            do {
                let target = self.singleFile ? self.deepURL : self.root
                if self.fm.fileExists(atPath: target.path) { try self.fm.removeItem(at: target) }
                self.archive = LabArchive()
                self.lastCheckpoint = nil
                self.loaded = false
                self.index.removeAll()
                self.stats = Stats()
                DispatchQueue.main.async { completion(true) }
            } catch { DispatchQueue.main.async { completion(false) } }
        }
    }
}
