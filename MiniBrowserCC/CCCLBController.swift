import Combine
import Foundation
import UIKit

@MainActor
final class CCCLBController: ObservableObject {
    @Published private(set) var phase: CCCLBLifecycle.Phase = .idle
    @Published private(set) var candidates: CCCLBSourceList?
    @Published private var processed = 0
    @Published private(set) var nativePreview: UIImage?
    // Offline JS replays the sample slots. Its index is not network progress.
    var progress: Int {
        guard let run, let sampled = run.nativeSamples else { return processed }
        return run.cleanup || phase == .finalizing ? run.valid : sampled
    }
    @Published private(set) var preview: CCCLBPreview?
    @Published var mode: LabMode = .auto
    @Published var detailed = true
    @Published var activeScan = false
    @Published var testCase = 1
    @Published private(set) var run: LabRun?
    @Published private(set) var archive = LabArchive()
    @Published private(set) var traceError = false
    @Published private(set) var notice: String?
    @Published private(set) var hasTiles = false
    @Published var layout = "auto"
    @Published var sampling = FrameSampling.standard
    private var hintedDuration = 0.0
    @Published var preset: CCCLBPreset = .sixteen
    @Published private(set) var captureRun: LabRun?
    @Published private(set) var captureReport: CCCLBReport?
    @Published private(set) var firstImage = false
    @Published private(set) var stage = "Đang kết nối…"
    weak var parking: UIView?
    var pinned: Bool { !grids.isEmpty || worker != nil || preview != nil || confirming || saveState == .saving }
    var sessionPage: ExactResourceURL? { workspace.source?.pageURL ?? source.savedDirect?.url }
    var onInterruption: (() -> Void)?
    var backgroundAt: TimeInterval?
    private var graceExpired: Bool {
        guard let backgroundAt else { return false }
        return ProcessInfo.processInfo.systemUptime - backgroundAt > 5
    }
    @Published var cropInset = -1.0
    let session = UUID()
    private var identity = try? LabIdentity()
    private var intentTiming: Diagnostics.Timing?
    private var jobTiming: Diagnostics.Timing?
    private struct Draft {
        let input: CCCLBInput
        var tiles: String
        let preview: CCCLBPreview
        let intent: BrowserStore.VaultIntent?
        let save: SaveState
        var run: LabRun
        let timing: Diagnostics.Timing?
        let layout: String
        let inset: Double
    }
    private var draft: Draft?
    private struct Grid {
        var draft: Draft
        let sampling: FrameSampling
        let original: LabRun?
        let report: CCCLBReport?
        let embedded: Bool
        let nested: Bool
    }
    private var restoreIndex: Int?
    private var grids = [Grid]()
    private func trimTiles(underPressure: Bool = false) {
        // Keep every saveable JPEG. Older auxiliary tiles can account for
        // another 4 MB per crop. They are expendable under memory pressure.
        var remaining = underPressure ? 0 : 12_000_000
        for index in grids.indices.reversed() {
            let size = grids[index].draft.tiles.utf8.count
            if size <= remaining { remaining -= size }
            else if grids[index].draft.run.id != draft?.run.id { grids[index].draft.tiles = "" }
        }
    }

    func memoryWarning() {
        trimTiles(underPressure: true)
    }

    var gridCount: Int { grids.count }
    var currentGrid: Int? { grids.firstIndex { $0.draft.preview.jobID == preview?.jobID } }
    var currentKind: String? { draft?.input.kind }
    var savedLink: Bool { source.savedDirect != nil }
    func selectGrid(_ index: Int) {
        guard grids.indices.contains(index), lifecycle.ticket == nil, saveState != .saving else { return }
        let grid = grids[index]
        let item = grid.draft
        draft = item
        run = item.run
        preview = item.preview
        comparison = UUID()
        previousJob = item.run.id
        source.previousURL = item.input.mediaURL
        previousDocument = item.input.playbackDocument
        previousFrame = grid.embedded
        previousNested = grid.nested
        jobTiming = item.timing
        layout = item.layout
        cropInset = item.inset
        preset = item.input.preset
        sampling = grid.sampling
        captureRun = grid.original
        captureReport = grid.report
        vaultIntent = item.intent
        saveState = .ready
        hasTiles = !item.tiles.isEmpty
        phase = .previewReady
        notice = hasTiles ? item.preview.report.issue : "Đã giải phóng khung phụ. Vẫn xem và lưu được lưới này."
    }

    @Published private(set) var invalidSource = false
    private var comparison = UUID()
    private var afterCleanup: (() -> Void)?

    var hasCurrentDocument: Bool { source.hasCurrentDocument }
    var refreshOnOpen = false

    // Advisory only. Explicit scans always acquire a new discovery ticket.
    func compareSource(onChange: @escaping () -> Void) {
        guard saveState != .saving else { return }
        let key = UUID()
        comparison = key
        let previous = confirmedURL
        source.compare(previous: previous, embedded: previousFrame) { [weak self] result in
            guard let self, self.visible, self.comparison == key, self.confirmedURL == previous,
                  self.saveState != .saving, self.saveState != .saved else { return }
            self.invalidSource = result != "same"
            if result == "empty" { self.notice = "Chưa thấy video hiện tại. Có thể giữ ảnh hoặc dò lại." }
            if result == "changed" { onChange() }
        }
    }

    func relinquish(_ then: @escaping () -> Void) {
        guard saveState != .saving else { return }
        comparison = UUID()
        let release = { [weak self] in
            guard let self else { return }
            // discardDiscovery needs the inspected view until the ticket is revoked.
            self.source.releaseAuthority()
            self.grids.removeAll()
            self.preview = nil
            self.vaultIntent = nil
            self.draft = nil
            self.backup = nil
            self.source.previousURL = ""
            then()
        }
        if lifecycle.ticket != nil {
            afterCleanup = release
            cancel(.user)
        } else { release() }
    }

    private var backup: Draft?
    private var repair = false
    private var local = false
    private var pendingTiles = ""
    private var pendingInput: CCCLBInput?
    private var routeGroup: String?
    func resetLearning() {
        UserDefaults.standard.removeObject(forKey: CaptureLearning.key)
        notice = "Đã xóa lịch sử tự học Auto."
    }

    private func train(_ preview: CCCLBPreview?, reason: CCCLBStop?) {
        guard let worker, let record = run, record.composeFailure == nil, let group = routeGroup, record.action == "capture",
              let family = record.sourceIDs?["family"], record.mode == .auto,
              reason == nil || reason == .unsupportedPlayer || reason == .canvasAccess else { return }
        var history = CaptureLearning.read()
        func add(_ mode: LabMode, _ result: String, _ cost: Int) {
            history.record(.init(group: group, family: family, mode: mode, date: Date(), result: result,
                                 msPerFrame: cost, loadedBytes: worker.loadedBytes, segments: worker.segments,
                                 requests: worker.rangeRequests))
            run?.learning = result
        }
        for item in worker.incompatible { add(item, "incompatible", 0) }
        if let report = preview?.report {
            let cost = max(0, record.elapsedMs - (record.confirmedAtMs ?? 0)) / max(1, record.frames)
            let costly = (worker.segments ?? 0) > 2 * record.frames || report.recoveries > 1 ||
                (worker.loadedBytes ?? 0) > record.frames * 4_000_000
            let verdict = record.valid < record.frames ? "partial" : costly ? "excess" : cost > 4000 ? "slow" : "efficient"
            add(group.contains("/MP4/") ? .auto : worker.effectiveMode, verdict, cost)
        }
        if let data = try? JSONEncoder().encode(history) { UserDefaults.standard.set(data, forKey: CaptureLearning.key) }
    }

    private var lastFailure: String?
    private var historyRevision = 0

    func interaction(_ action: Diagnostics.UsageAction, row: Int? = nil) {
        let link = Diagnostics.shared.usage(action, surface: .ccclb,
                                            outcome: action == .labCancel ? .cancel : .done,
                                            operation: jobTiming)
        if let link, run?.interaction == nil {
            run?.diagnosticsLaunch = link.launch
            run?.diagnosticsSession = link.session
            run?.interaction = link.id
            if link.operation != 0 { run?.operation = link.operation }
        }
        let step = link.map { " step=\($0.id) session=\($0.session)" } ?? ""
        let choice = action == .labChangeMode ? " mode=" + mode.rawValue : row.map { " row=\($0)" } ?? ""
        run?.add("ui " + action.rawValue + choice + step)
        if run?.cleanup == true { persist() }
    }

    func resetIdentity() {
        guard lifecycle.ticket == nil else { return }
        do {
            identity = try LabIdentity(reset: true)
            previousJob = nil
            notice = "Đã đổi mã định danh cho các lượt mới."
        } catch { traceError = true }
    }

    func discard() {
        guard lifecycle.ticket == nil, saveState != .saving else { return }
        interaction(.labDiscard)
        grids.removeAll()
        sampling = .standard
        draft = nil
        backup = nil
        hasTiles = false
        preview = nil
        vaultIntent = nil
        phase = .idle
        notice = "Đã bỏ ảnh tạm."
    }

    func edit(recompose: Bool) {
        guard let draft, !draft.tiles.isEmpty, lifecycle.ticket == nil, saveState != .saving else { return }
        if !recompose {
            guard !invalidSource else { return }
            guard let document = draft.input.playbackDocument, !document.isEmpty else {
                notice = "Không xác minh được tài liệu nguồn. Hãy chạy lại toàn bộ."
                return
            }
        }
        if let current = grids.last(where: { $0.draft.run.id == draft.run.id }) { sampling = current.sampling }
        local = recompose
        repair = !recompose
        if repair { retryPreset = draft.input.preset }
        start()
        if lifecycle.ticket == nil { repair = false; local = false; retryPreset = nil }
    }

    func previewVisible() {
        guard let preview, run?.id == preview.jobID, run?.previewMs == nil else { return }
        let ms = run.map { Int((ProcessInfo.processInfo.systemUptime - $0.began) * 1000) }
        run?.previewMs = ms
        Diagnostics.shared.end(.ccclbPreviewWait, intentTiming)
        intentTiming = nil
        interaction(.labPreview)
        if let run, let index = grids.firstIndex(where: { $0.draft.run.id == run.id }) {
            grids[index].draft.run = run
        }
    }

    private var previousDocument: String?
    private var previousFrame = false
    private var previousNested = false
    private var exactRetry = false
    private var retryPreset: CCCLBPreset?
    private var previousJob: UUID?

    private func note(_ event: String) {
        if event.hasPrefix("boot offline") { stage = "Đang dựng lưới…" }
        else if event.hasPrefix("boot ") { firstImage = false; lastFailure = nil; stage = "Đang nạp video…" }
        if event.hasPrefix("fallback ") || event.hasPrefix("avFallback ") { firstImage = false; stage = "Đang đổi phương án…" }
        if event.hasPrefix("valid ") { firstImage = true }
        if event.hasPrefix("valid "), run?.firstValidMs == nil {
            Diagnostics.shared.end(.ccclbFirstValid, initializationToFrame)
        }
        if event.hasPrefix("engine ") || event.hasPrefix("avFallback ") {
            let backend: UInt64 = (event.hasPrefix("avFallback ") || event.hasPrefix("engine AVFoundation")) ? 3 : event.lowercased().contains("hls") ? 2 : 1
            Diagnostics.shared.quantity(.ccclbEngine, backend, in: totalTiming)
        }
        run?.add(event)
        if event.hasPrefix("boot ") || event == "selection" || event == "capture" || event == "compose" {
            checkpoint()
        }
    }

    private var initializationToFrame: Diagnostics.Timing?

    private func checkpoint() {
        guard let run else { return }
        LabHistory.shared.record(run, checkpoint: true) { [weak self] in self?.traceError = true }
    }

    private func persist() {
        guard let run else { return }
        archive.keep(run)
        LabHistory.shared.record(run) { [weak self] in self?.traceError = true }
    }

    func clearTrace() {
        guard lifecycle.ticket == nil, saveState != .saving else { return }
        historyRevision += 1
        archive = LabArchive()
        run = nil
        previousJob = nil
        draft = nil
        hasTiles = false
        LabHistory.shared.clear { [weak self] success in self?.traceError = !success }
    }

    func unavailable(_ row: CCCLBCandidate) -> String? {
        if !row.available { return "Nguồn này không hỗ trợ lấy khung." }
        return nil
    }

    func retry(preset: CCCLBPreset) {
        guard canRetry else { return }
        if let draft, draft.input.preset == preset, draft.layout == layout,
           draft.input.playbackDocument?.isEmpty == false, !draft.tiles.isEmpty,
           draft.preview.report.frames.contains(where: { $0.status != .valid }),
           grids.last(where: { $0.draft.run.id == draft.run.id })?.sampling == sampling {
            edit(recompose: false)
            return
        }
        retryPreset = preset
        start()
    }

    var confirmedURL: String { source.previousURL }
    var canRetry: Bool { !invalidSource && !source.previousURL.isEmpty }

    enum SaveState: Equatable {
        case ready, saving, saved, failed(VaultError)
    }

    @Published private(set) var saveState: SaveState = .ready
    private let store: BrowserStore
    private let workspaceIsCurrent: () -> Bool
    private var vaultIntent: BrowserStore.VaultIntent?

    var canSavePreview: Bool { vaultIntent != nil }

    private static var owner: CCCLBController?
    #if MMS_DEVICE_DIAGNOSTIC
    static var diagnosticJobActive: Bool { owner != nil }
    #endif
    private let workspace: PersonalToolsWorkspace
    private let source: CCCLBSourceReader
    private var lifecycle = CCCLBLifecycle()
    private var deadline: DispatchWorkItem?
    private var deadlineTime: TimeInterval = 0
    @Published private(set) var confirming = false
    private var visible = false
    private var worker: CCCLBWorker?
    private var input: CCCLBInput?
    private var totalTiming: Diagnostics.Timing?
    private var selectionTiming: Diagnostics.Timing?
    private var initializationTiming: Diagnostics.Timing?
    private var finalizeBegan: TimeInterval?

    init(workspace: PersonalToolsWorkspace, source: CCCLBSourceReader,
         store: BrowserStore, workspaceIsCurrent: @escaping () -> Bool) {
        self.workspace = workspace
        self.source = source
        self.store = store
        self.workspaceIsCurrent = workspaceIsCurrent
        if identity == nil { traceError = true }
        LabHistory.shared.recent { [weak self] result in
            guard let self, self.historyRevision == 0 else { return }
            switch result {
            case .success(var loaded):
                for item in self.archive.runs.reversed() { loaded.keep(item) }
                self.archive = loaded
                if (loaded.unreadable ?? 0) > 0 { self.traceError = true }
            case .failure: self.traceError = true
            }
        }
        source.observe = { [weak self] in self?.note($0) }
    }

    func appear() { visible = true }

    func disappeared() {
        if visible { interaction(.labExit) }
        visible = false
        comparison = UUID()
        if pinned, !confirming, retryPreset == nil, phase == .acquiringSource || phase == .selecting {
            cancel(.user)
        } else if !pinned {
            cancel(.dismissed)
            if phase != .previewReady { source.releaseAuthority() }
        } else if let parking { worker?.mount(in: parking) }
    }

    func savePreview(jobID: UUID) {
        guard visible, phase == .previewReady,
              saveState != .saving, saveState != .saved,
              let preview, preview.jobID == jobID,
              let vaultIntent, vaultIntent.id == jobID, vaultIntent.source == preview.sourcePage else { return }
        interaction(.labSave)
        saveState = .saving
        run?.save = "saving"
        note("saveRequested")
        persist()
        let background = VaultBackgroundActivity()
        store.saveVault(vaultIntent, capture: preview.makeCapture(source: vaultIntent.source), jpeg: preview.jpeg) { [self] result in
            background.end()
            guard self.run == nil || self.run?.id == jobID else { return }
            switch result {
            case .success: self.saveState = .saved; self.run?.save = "committed"
            case .failure(let error): self.saveState = .failed(error); self.run?.save = "failed"
            }
            self.note("saveFinished")
            self.persist()
            if self.saveState == .saved {
                self.grids.removeAll()
                self.preview = nil
                self.draft = nil
                self.hasTiles = false
                self.vaultIntent = nil
                self.source.previousURL = ""
                self.source.releaseAuthority()
                self.phase = .idle
            }
        }
    }

    func start(refresh: Bool = false) {
        guard visible, (local || workspaceIsCurrent()), saveState != .saving, lifecycle.ticket == nil, UIApplication.shared.applicationState == .active else { return }
        guard Self.owner == nil else {
            if preview != nil { notice = CCCLBStop.busy.message } else { phase = .stopped(.busy) }
            retryPreset = nil
            return
        }
        guard store.acquireCCCLBDataLease() else {
            if preview != nil { notice = CCCLBStop.busy.message } else { phase = .stopped(.busy) }
            retryPreset = nil
            return
        }
        guard let ticket = lifecycle.start(workspace: workspace.id) else {
            store.releaseCCCLBDataLease()
            return
        }
        Self.owner = self
        restoreIndex = currentGrid
        comparison = UUID()
        invalidSource = false
        source.forceRefresh = refresh || refreshOnOpen
        refreshOnOpen = false
        notice = nil
        if (repair || local), let old = draft, let run {
            backup = Draft(input: old.input, tiles: old.tiles, preview: old.preview, intent: old.intent,
                           save: saveState, run: run, timing: jobTiming, layout: old.layout, inset: old.inset)
        } else { backup = nil }
        draft = nil
        hasTiles = false
        if backup == nil { cropInset = -1; captureRun = nil; captureReport = nil }
        firstImage = false
        stage = "Đang kết nối…"
        lastFailure = nil
        pendingTiles = ""
        pendingInput = nil
        exactRetry = false
        source.activeScan = activeScan
        run = LabRun(id: ticket.job, parent: previousJob, testCase: testCase, active: activeScan, detailed: detailed)
        run?.launch = LabRun.launchID
        run?.startedUTC = Date().timeIntervalSince1970
        run?.session = session
        routeGroup = nil
        run?.sampling = sampling.rawValue
        run?.action = local ? "crop" : repair ? "repair" : retryPreset != nil ? "retry" : "capture"
        run?.priorValid = backup?.run.valid
        if retryPreset != nil { run?.mode = mode; run?.frames = retryPreset?.rawValue ?? 0 }
        note("start os=\(UIDevice.current.systemVersion) thermal=\(ProcessInfo.processInfo.thermalState.rawValue) lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled)")
        saveState = .ready
        vaultIntent = nil
        preview = nil
        processed = 0
        nativePreview = nil
        phase = lifecycle.phase
        totalTiming = Diagnostics.shared.begin(operation: true)
        jobTiming = totalTiming
        interaction(local ? .labCrop : repair ? .labRepair : retryPreset != nil ? .labRetry : .labStart)
        checkpoint()
        if local, let prior = backup {
            guard lifecycle.selectedSource(ticket) else { finish(ticket, reason: .worker); return }
            let old = prior.input
            run?.frames = old.preset.rawValue
            run?.active = false
            launch(CCCLBInput(ticket: ticket, sourcePage: old.sourcePage, sourceTab: old.sourceTab, preset: old.preset,
                              mediaURL: old.mediaURL, kind: old.kind, allowsSavingPage: old.allowsSavingPage,
                              playbackDocument: old.playbackDocument))
            return
        }
        note("discovery")
        let discovery = Diagnostics.shared.begin(in: totalTiming)
        timeOut(ticket, seconds: 12)
        source.discover(ticket: ticket, authority: { [weak self] in
            self?.canRead(ticket, at: .acquiringSource) == true
        }) { [weak self] result in
            guard let self, self.lifecycle.accepts(ticket, phase: .acquiringSource) else { return }
            Diagnostics.shared.end(.ccclbDiscovery, discovery)
            switch result {
            case .success(let list):
                guard self.lifecycle.selectedSource(ticket) else { return }
                self.run?.candidates = list.rows.count
                if self.detailed {
                    for row in list.rows {
                        self.note("candidate row=\(row.index) hls=\(row.kind == "HLS") embedded=\(row.embedded) size=\(row.width)x\(row.height) prior=\(row.previous == true)")
                    }
                }
                self.note("selection")
                self.candidates = list
                self.selectionTiming = Diagnostics.shared.begin(in: self.totalTiming)
                self.timeOut(ticket, seconds: 300)
                self.phase = self.lifecycle.phase
                if let preset = self.retryPreset {
                    self.retryPreset = nil
                    if let row = list.rows.first(where: {
                        $0.previous == true && $0.embedded == self.previousFrame && ($0.nested == true) == self.previousNested
                    }), self.unavailable(row) == nil {
                        self.exactRetry = true
                        self.confirm(candidate: row.index, preset: preset)
                    } else if self.repair || !self.grids.isEmpty {
                        self.finish(ticket, reason: .staleSource)
                    } else {
                        self.notice = "Không khớp nguồn hoặc mode. Chọn lại."
                        self.note("retryMismatch")
                    }
                }
            case .failure(let reason):
                self.finish(ticket, reason: reason)
            }
        }
    }

    func displayLocator(_ row: CCCLBCandidate, show: @escaping (String) -> Void) {
        guard let ticket = lifecycle.ticket, canRead(ticket, at: .selecting) else { return }
        source.displayLocator(ticket, row: row) { [weak self] raw in
            if self?.canRead(ticket, at: .selecting) == true { show(raw) }
        }
    }

    func confirm(candidate index: Int, preset: CCCLBPreset) {
        guard let ticket = lifecycle.ticket, lifecycle.accepts(ticket, phase: .selecting), !confirming,
              let candidate = candidates?.rows.first(where: { $0.index == index && $0.available }) else { return }
        guard UIApplication.shared.applicationState == .active else { return }
        guard unavailable(candidate) == nil else { return }
        interaction(.labConfirm)
        hintedDuration = candidate.duration.isFinite && candidate.duration > 0 && candidate.evidence == "currentSrc" ? candidate.duration : 0
        run?.selectedRow = index
        run?.initialPlayer = candidate.initial?.filter {
            ["paused","currentSrc","timeMs","rateMilli","ready","network","buffered","seekable","pip"].contains($0.key)
        }
        run?.testCase = testCase
        run?.mode = mode
        run?.frames = preset.rawValue
        let evidence = ["direct","network","timing","html","iframe","video","currentSrc","source"].first { $0 == candidate.evidence } ?? "unknown"
        note("confirm row=\(index) evidence=\(evidence) frame=\(candidate.embedded) nested=\(candidate.nested == true)")
        confirming = true
        endSelectionTiming()
        timeOut(ticket, seconds: 12)
        let acquisition = Diagnostics.shared.begin(in: totalTiming)
        source.confirm(ticket: ticket, candidate: candidate, preset: preset, authority: { [weak self] in
            guard let self else { return false }
            return self.confirming && self.canRead(ticket, at: .selecting)
        }) { [weak self] result in
            guard let self, self.confirming, self.lifecycle.accepts(ticket, phase: .selecting) else { return }
            self.confirming = false
            Diagnostics.shared.end(.ccclbSource, acquisition)
            switch result {
            case .success(let input):
                self.previousFrame = candidate.embedded
                self.previousNested = candidate.nested == true
                self.launch(input)
            case .failure(let reason): self.finish(ticket, reason: reason)
            }
        }
    }

    private func launch(_ input: CCCLBInput) {
        let ticket = input.ticket
        guard !graceExpired else { finish(ticket, reason: .background); return }
        // Network MP4 has only one bounded transport. Keep the chosen HLS
        // configuration intact. Local HTTP fixture playback has no credentials.
        let address = URL(string: input.mediaURL)
        let loopback = address?.host == "127.0.0.1" && address?.scheme == "http" &&
            CCCLBPlaybackContext.httpsOrigin(input.sourcePage.rawValue) == nil &&
            URL(string: input.sourcePage.rawValue)?.host == "127.0.0.1"
        let selected: LabMode
        if local { selected = .nativeOpaque }
        else if input.kind == "MP4" { selected = loopback ? .control : .auto }
        else { selected = run?.mode ?? mode }
        run?.sourceIDs = identity?.identifiers(page: input.sourcePage.rawValue, document: input.playbackDocument,
                                              media: input.mediaURL, kind: input.kind)
        if !source.previousURL.isEmpty {
            run?.locator = source.previousURL.utf8.elementsEqual(input.mediaURL.utf8) ? "equal" : "different"
        }
        if let previousDocument, !previousDocument.isEmpty, let current = input.playbackDocument, !current.isEmpty {
            run?.documentMatch = previousDocument.utf8.elementsEqual(current.utf8) ? "equal" : "different"
        }
        let doc = input.playbackDocument.flatMap(CCCLBPlaybackContext.httpsOrigin)
        note("confirmed \(input.kind) documentHTTPS=\(doc != nil) samePage=\(doc != nil && doc == CCCLBPlaybackContext.httpsOrigin(input.sourcePage.rawValue))")
        if exactRetry && (run?.locator != "equal" || run?.documentMatch == "different") {
            note("Tài liệu hoặc URL đã thay đổi. Dò lại để chọn.")
            finish(ticket, reason: .staleSource)
            return
        }
        if repair, let prior = backup {
            guard exactRetry, run?.locator == "equal", run?.documentMatch == "equal",
                  prior.input.kind == input.kind, prior.input.preset == input.preset,
                  prior.input.sourcePage == input.sourcePage else {
                finish(ticket, reason: .staleSource)
                return
            }
        }
        previousDocument = input.playbackDocument
        source.previousURL = input.mediaURL
        previousJob = ticket.job
        if (selected.needsDocument && doc == nil) ||
            (selected == .top && CCCLBPlaybackContext.httpsOrigin(input.sourcePage.rawValue) == nil) {
            note("Mode cần tài liệu HTTPS đã xác minh")
            finish(ticket, reason: .unsupported)
            return
        }
        let id = UUID()
        guard lifecycle.load(ticket, worker: id) else { return }
        if let backup {
            vaultIntent = backup.intent.flatMap { store.renewVaultIntent($0, job: ticket.job) }
        } else if let tab = input.sourceTab {
            vaultIntent = input.allowsSavingPage ? store.vaultIntent(job: ticket.job, tab: tab, source: input.sourcePage) : nil
        } else if let row = source.savedDirect, row.url == input.sourcePage {
            vaultIntent = store.savedVaultIntent(job: ticket.job, row: row)
            guard vaultIntent != nil else { finish(ticket, reason: .staleSource); return }
        }
        // Keep the location watch until dismissal. Every replay obtains a fresh ticket.
        // The isolated HLS player never consumes native cookies.
        let access = !local && input.kind == "MP4" ? source.accessProvider(for: input) : nil
        source.discardDiscovery(ticket: ticket)
        self.input = input
        candidates = nil
        let seconds = local ? 30 : selected == .control ? 240 : 480
        run?.jobLimit = seconds
        timeOut(ticket, seconds: TimeInterval(seconds))
        initializationToFrame = Diagnostics.shared.begin(in: totalTiming)
        initializationTiming = Diagnostics.shared.begin(in: totalTiming)
        worker = CCCLBWorker(id: id, url: input.mediaURL, kind: input.kind,
                             sourcePage: input.sourcePage, preset: input.preset, deadline: deadlineTime,
                             mode: selected, document: input.playbackDocument, detailed: detailed,
                             observe: { [weak self] event in
            guard let self, self.lifecycle.ticket == ticket else { return }
            self.note(event)
        }) { [weak self] worker, result in
            self?.receive(result, from: worker, ticket: ticket)
        }
        if !local, let site = run?.sourceIDs?["site"], let host = run?.sourceIDs?["mediaHost"] {
            let group = [site, host, input.kind, doc == nil ? "opaque" : "document", previousFrame ? "embedded" : "top"].joined(separator: "/")
            run?.routeReason = worker?.applyLearning(group: group)
            if !loopback { routeGroup = group }
        }
        worker?.sampling = sampling
        worker?.startAt = hintedDuration * sampling.fraction(0, input.preset.rawValue)
        worker?.operation = totalTiming
        worker?.nativeProgress = { [weak self] update in
            guard let self, self.lifecycle.accepts(ticket, phase: .loading, worker: id) else { return }
            if let jpeg = update.firstJPEG {
                self.nativePreview = UIImage(data: jpeg)
                self.firstImage = self.nativePreview != nil
            }
            self.stage = "AVFoundation · Đã xử lý \(update.processed)/\(input.preset.rawValue) khung"
            self.run?.nativeSamples = update.valid
            self.run?.rangeRequests = update.metrics?.0
            self.run?.loadedBytes = update.metrics?.1
            self.note("avProgress processed=\(update.processed) valid=\(update.valid)")
        }
        worker?.sessionAccess = access
        worker?.seed = backup?.tiles ?? ""
        if repair, let backup { layout = backup.layout }
        worker?.layout = layout
        worker?.local = local
        worker?.inset = local ? cropInset : backup?.inset ?? -1
        Diagnostics.shared.quantity(.ccclbWorkers, 1, in: totalTiming)
        phase = lifecycle.phase
        if !visible, let parking { worker?.mount(in: parking) }
    }

    func mountWorker(in view: UIView) {
        guard visible else { return }
        worker?.mount(in: view)
    }

    private func receive(_ event: CCCLBWorker.Event, from worker: CCCLBWorker, ticket: CCCLBLifecycle.Ticket) {
        guard self.worker === worker, lifecycle.ticket == ticket, lifecycle.worker == worker.id else { return }
        guard ProcessInfo.processInfo.systemUptime < deadlineTime else { finish(ticket, reason: .timeout); return }
        switch event {
        case .initialized(let sameOrigin):
            Diagnostics.shared.count(.ccclbWorkerInitOK)
            Diagnostics.shared.end(.ccclbWorkerInit, initializationTiming)
            Diagnostics.shared.quantity(.ccclbBackend, sameOrigin ? 1 : 0, in: totalTiming)
            initializationTiming = nil
        case .hlsFallback:
            note("controlFallback")
            Diagnostics.shared.quantity(.ccclbHLSFallback, 1, in: totalTiming)
        case .hlsEvidence(let evidence):
            switch evidence {
            case .milestone(let point): note(point.rawValue)
            case .failure(let stage, let status, let fatal):
                if fatal {
                    let category = stage == .segment ? "Đoạn video" : stage == .playlist ? "Playlist" : "Media"
                    lastFailure = category + (status.map { " · HTTP " + String($0) } ?? " · HTTP chưa rõ")
                }
                note("\(stage.rawValue) http=\(status.map { String($0) } ?? "unknown") fatal=\(fatal)")
            case .capability(let bundled, let supported, let mse, let mms):
                note("bundled=\(bundled) supported=\(supported) mse=\(mse) mms=\(mms)")
            }
            if case .milestone(.loopbackDocument) = evidence {
                Diagnostics.shared.quantity(.ccclbBackend, 2, in: totalTiming)
            }
        case .runtime(let evidence):
            if evidence.decoded { firstImage = true }
            else if evidence.metadata { stage = "Đang chờ khung đầu…" }
            note("\(evidence.stage.rawValue) ready=\(evidence.readyState) net=\(evidence.networkState) error=\(evidence.mediaError) metadata=\(evidence.metadata) seekable=\(evidence.seekable) decoded=\(evidence.decoded) verified=\(evidence.verifiedFrame)")
            record(evidence)
        case .capture:
            note("capture")
            guard lifecycle.capture(ticket, worker: worker.id) else { return }
            phase = lifecycle.phase
        case .progress(let finished):
            guard lifecycle.accepts(ticket, phase: .capturing, worker: worker.id),
                  let input, finished == processed + 1, finished <= input.preset.rawValue else { return }
            processed = finished
            if finished.isMultiple(of: 4) { checkpoint() }
        case .finalize:
            note("compose")
            guard lifecycle.finalize(ticket, worker: worker.id) else { return }
            finalizeBegan = ProcessInfo.processInfo.systemUptime
            phase = lifecycle.phase
        case .result(var report, let base64):
            guard lifecycle.accepts(ticket, phase: .finalizing, worker: worker.id), let input else { return }
            if !local {
                report.loadMs = run?.nativeLoadMs ?? report.loadMs
                report.captureMs = run?.nativeSampleMs ?? report.captureMs
                report.interruption = report.interruption ?? run?.interruptionReason
            }
            if local {
                report.interruption = backup?.preview.report.interruption
                report.http = backup?.preview.report.http
            }
            let received = ProcessInfo.processInfo.systemUptime
            let decode = Diagnostics.shared.begin(in: totalTiming)
            guard let preview = CCCLBPreview(input: input, report: report, base64: base64) else {
                finish(ticket, reason: .invalidResult)
                return
            }
            guard ProcessInfo.processInfo.systemUptime < deadlineTime else { finish(ticket, reason: .timeout); return }
            Diagnostics.shared.end(.ccclbDecode, decode)
            if let finalizeBegan {
                // Approximate transfer: dispatch/IPC gap less the worker's compose interval.
                let transfer = max(0, (received - finalizeBegan) * 1_000_000 - Double(report.composeMs) * 1000)
                Diagnostics.shared.operationValue(.ccclbTransferEstimate, value: UInt64(transfer),
                                                  unit: .us, operation: totalTiming)
            }
            let count = report.frames.filter { $0.status == .valid }.count
            if let prior = backup {
                let priorCount = prior.preview.report.frames.filter { $0.status == .valid }.count
                guard report.preserves(prior.preview.report) else { finish(ticket, reason: .invalidResult); return }
                if repair {
                    let gain = count - priorCount
                    Diagnostics.shared.quantity(.ccclbRepairGain, UInt64(gain), in: totalTiming)
                    note("repairGain=\(gain)")
                }
            }
            run?.captureReason = report.issue
            run?.http = report.http.flatMap { (100...599).contains($0) ? $0 : nil }
            if count < report.frames.count { Diagnostics.shared.count(.ccclbPartial) }
            run?.quality = report.frames.map { $0.status.rawValue }
            run?.valid = count
            note("jpeg duration=\(report.duration) load=\(report.loadMs) capture=\(report.captureMs) compose=\(report.composeMs) recovery=\(report.recoveries)")
            record(report)
            if repair && count == backup?.run.valid {
                lastFailure = report.issue ?? lastFailure
                finish(ticket, reason: .noImprovement)
                return
            }
            pendingInput = input
            guard !worker.tiles.isEmpty else { finish(ticket, reason: .invalidResult); return }
            pendingTiles = worker.tiles
            finish(ticket, reason: nil, preview: preview)
        case .failure(let reason):
            if reason == .workerInit && initializationTiming == nil {
                Diagnostics.shared.count(.ccclbWorkerInitFailed)
            }
            finish(ticket, reason: reason)
        }
    }

    func cancel(_ reason: CCCLBStop = .user) {
        if reason == .memory || reason == .dismissed {
            if draft != nil {
                note("releaseTiles \(reason)")
                persist()
            }
            backup = nil
            draft = nil
            pendingInput = nil
            pendingTiles = ""
            hasTiles = false
            lifecycle.discardPendingPreview(reason: reason)
        }
        if let ticket = lifecycle.ticket { finish(ticket, reason: reason) }
        if reason == .memory && !grids.isEmpty && lifecycle.ticket == nil {
            selectGrid(grids.count - 1)
        } else if reason == .memory, preview != nil {
            vaultIntent = nil
            preview = nil
            phase = .stopped(reason)
        }
    }

    private func canRead(_ ticket: CCCLBLifecycle.Ticket, at phase: CCCLBLifecycle.Phase) -> Bool {
        guard (visible || confirming || (retryPreset != nil && !grids.isEmpty)), lifecycle.accepts(ticket, phase: phase) else { return false }
        guard !graceExpired else {
            finish(ticket, reason: .background)
            return false
        }
        guard ProcessInfo.processInfo.systemUptime < deadlineTime else {
            finish(ticket, reason: .timeout)
            return false
        }
        return true
    }

    private func timeOut(_ ticket: CCCLBLifecycle.Ticket, seconds: TimeInterval) {
        deadline?.cancel()
        deadlineTime = ProcessInfo.processInfo.systemUptime + seconds
        let work = DispatchWorkItem { [weak self] in self?.finish(ticket, reason: .timeout) }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func endSelectionTiming() {
        Diagnostics.shared.end(.ccclbSelectionWait, selectionTiming)
        selectionTiming = nil
    }

    private func finish(_ ticket: CCCLBLifecycle.Ticket, reason: CCCLBStop?, preview: CCCLBPreview? = nil) {
        guard lifecycle.finish(ticket, reason: reason) else { return }
        if let reason {
            run?.interruptionReason = String(describing: reason)
            if run?.offlineAtMs != nil {
                run?.composeFailure = String(describing: reason)
                note("composeStopped \(reason)")
                lastFailure = "Dựng lưới dừng. " + reason.message
            }
        }
        if reason == .staleSource || reason == .unsupported || reason == .expiredURL ||
            reason == .sourcePending || reason == .sourceHTTPFailure || reason == .accessDenied { invalidSource = true }
        phase = lifecycle.phase
        retryPreset = nil
        run?.outcome = reason.map { String(describing: $0) } ?? "preview"
        if let preview, preview.report.frames.contains(where: { $0.status != .valid }) { run?.outcome = "partial" }
        if reason != nil, let lastFailure { notice = lastFailure }
        note("cleanupStarted")
        confirming = false
        source.discardDiscovery(ticket: ticket)
        deadline?.cancel()
        deadline = nil
        candidates = nil
        input = nil
        endSelectionTiming()
        if initializationTiming != nil {
            Diagnostics.shared.end(.ccclbWorkerInit, initializationTiming)
            Diagnostics.shared.count(.ccclbWorkerInitFailed)
        }
        initializationTiming = nil
        finalizeBegan = nil

        let cleanup = Diagnostics.shared.begin(in: totalTiming)
        let cleaned = { [weak self] in
            guard let self, self.lifecycle.cleaned(ticket) else { return }
            let diagnostics = Diagnostics.shared
            diagnostics.end(.ccclbCleanup, cleanup)
            diagnostics.end(.ccclbTotal, self.totalTiming)
            if case .stopped(let reason) = self.lifecycle.phase {
                switch reason {
                case .timeout: diagnostics.count(.ccclbTimeout)
                case .memory: diagnostics.count(.ccclbMemory)
                case .background: diagnostics.count(.ccclbBackground)
                case .terminated: diagnostics.count(.ccclbTermination)
                case .user: diagnostics.count(.ccclbCancelled)
                case .dismissed: diagnostics.count(.ccclbDismissed)
                default: diagnostics.count(.ccclbFailed)
                }
            }
            if case .stopped(let reason) = self.lifecycle.phase { self.run?.outcome = String(describing: reason) }
            if let run = self.run {
                diagnostics.quantity(.ccclbAttempts, UInt64(run.attempt), in: self.totalTiming)
                diagnostics.quantity(.ccclbValidFrames, UInt64(run.valid), in: self.totalTiming)
            }
            self.note("cleaned thermal=\(ProcessInfo.processInfo.thermalState.rawValue)")
            self.run?.cleanup = true
            self.run?.rangeRequests = self.worker?.rangeRequests
            self.run?.loadedBytes = self.worker?.loadedBytes
            self.run?.measuredResponses = self.worker?.measuredResponses
            self.run?.segments = self.worker?.segments
            self.train(preview, reason: reason)
            self.persist()
            self.totalTiming = nil
            self.worker = nil
            self.nativePreview = nil
            if self.lifecycle.phase != .previewReady { self.vaultIntent = nil }
            self.store.releaseCCCLBDataLease()
            Self.owner = nil
            do {
                self.preview = self.lifecycle.phase == .previewReady ? preview : nil
                self.phase = self.lifecycle.phase
                if let preview = self.preview, let input = self.pendingInput, let run = self.run {
                    if !self.local && !self.repair {
                        self.captureRun = run
                        self.captureReport = preview.report
                    }
                    self.intentTiming = Diagnostics.shared.begin(in: self.jobTiming)
                    let inset = self.local ? self.cropInset : self.backup?.inset ?? -1
                    self.cropInset = inset
                    self.draft = Draft(input: input, tiles: self.pendingTiles, preview: preview, intent: self.vaultIntent,
                                       save: .ready, run: run, timing: self.jobTiming, layout: self.layout, inset: inset)
                    if let draft = self.draft {
                        self.grids.append(Grid(draft: draft, sampling: self.sampling, original: self.captureRun, report: self.captureReport,
                                               embedded: self.previousFrame, nested: self.previousNested))
                    }
                    self.trimTiles()
                    self.hasTiles = !self.pendingTiles.isEmpty
                    self.notice = preview.report.issue
                } else if let old = self.backup {
                    self.notice = (reason?.message ?? "Không thể cập nhật.") + " Giữ ảnh trước. " + (self.lastFailure ?? "")
                    self.draft = old
                    self.hasTiles = true
                    self.preview = old.preview
                    self.run = old.run
                    self.jobTiming = old.timing
                    self.previousJob = old.run.id
                    self.layout = old.layout
                    self.cropInset = old.inset
                    self.vaultIntent = old.intent
                    self.saveState = old.save
                    self.phase = .previewReady
                }
            }
            if self.preview == nil, !self.grids.isEmpty, reason != .dismissed {
                self.selectGrid(self.restoreIndex ?? (self.grids.count - 1))
                self.notice = self.lastFailure ?? reason?.message
            }
            if reason == .background || (self.graceExpired && reason != nil && reason != .user) {
                self.onInterruption?()
            }
            self.backup = nil
            self.repair = false
            self.local = false
            self.pendingInput = nil
            self.pendingTiles = ""
            let continuation = self.afterCleanup
            self.afterCleanup = nil
            continuation?()
        }
        if let worker { worker.stop(completion: cleaned) }
        else { cleaned() }
    }

    private func record(_ evidence: CCCLBRuntimeEvidence) {
        let diagnostics = Diagnostics.shared
        if let stage = CCCLBRuntimeEvidence.Stage.allCases.firstIndex(of: evidence.stage) {
            diagnostics.quantity(.ccclbRuntimeStage, UInt64(stage), in: totalTiming)
        }
        for (event, value) in [(Diagnostics.Event.ccclbReadyState, evidence.readyState),
                               (.ccclbNetworkState, evidence.networkState), (.ccclbMediaError, evidence.mediaError),
                               (.ccclbMetadataAvailable, evidence.metadata ? 1 : 0),
                               (.ccclbSeekable, evidence.seekable ? 1 : 0), (.ccclbDecoded, evidence.decoded ? 1 : 0),
                               (.ccclbFrameVerified, evidence.verifiedFrame ? 1 : 0)] {
            diagnostics.quantity(event, UInt64(value), in: totalTiming)
        }
        for (stage, event) in [(CCCLBRuntimeEvidence.Stage.request, Diagnostics.Event.ccclbMediaRequest),
                               (.metadata, .ccclbMetadataWait), (.seek, .ccclbSeek), (.decode, .ccclbFrameDecode),
                               (.canvas, .ccclbCanvas), (.compose, .ccclbRuntimeCompose)] {
            if let elapsed = evidence.elapsed[stage.rawValue] {
                diagnostics.operationValue(event, value: UInt64(elapsed) * 1000, unit: .us, operation: totalTiming)
            }
        }
    }

    private func record(_ report: CCCLBReport) {
        let diagnostics = Diagnostics.shared
        for (event, ms) in [(Diagnostics.Event.ccclbLoad, report.loadMs), (.ccclbCapture, report.captureMs),
                            (.ccclbCompose, report.composeMs)] {
            diagnostics.operationValue(event, value: UInt64(ms) * 1000, unit: .us, operation: totalTiming)
        }
        diagnostics.quantity(.ccclbRecovery, UInt64(report.recoveries), in: totalTiming)
        for (status, event) in [(CCCLBFrameStatus.valid, Diagnostics.Event.ccclbValid), (.black, .ccclbBlack),
                                (.duplicate, .ccclbDuplicate), (.unconfirmed, .ccclbUnconfirmed), (.missing, .ccclbMissing)] {
            diagnostics.quantity(event, UInt64(report.frames.filter { $0.status == status }.count), in: totalTiming)
        }
    }
}
