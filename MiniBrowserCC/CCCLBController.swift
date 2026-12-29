import Combine
import Foundation
import UIKit

@MainActor
final class CCCLBController: ObservableObject {
    @Published private(set) var phase: CCCLBLifecycle.Phase = .idle
    @Published private(set) var candidates: CCCLBSourceList?
    @Published private(set) var progress = 0
    @Published private(set) var preview: CCCLBPreview?
    @Published var mode: LabMode = .auto
    @Published var detailed = true
    @Published var activeScan = false
    @Published var testCase = 1
    @Published private(set) var run: LabRun?
    @Published private(set) var archive = LabArchive()
    @Published private(set) var traceError = false
    private static var latestArchive: LabArchive?
    private var unreadable = false
    private var previousDocument: String?
    private var previousFrame = false
    private var previousNested = false
    private var exactRetry = false
    private var retryPreset: CCCLBPreset?
    private var previousJob: UUID?
    private func note(_ event: String) {
        run?.add(event)
    }

    private func persist() {
        guard let run else { return }
        if let latest = Self.latestArchive { archive = latest }
        archive.keep(run)
        if !unreadable {
            Self.latestArchive = archive
            archive.write { [weak self] in self?.traceError = true }
        }
    }

    func clearTrace() {
        guard lifecycle.ticket == nil, saveState != .saving else { return }
        archive = LabArchive()
        Self.latestArchive = archive
        unreadable = false
        traceError = false
        run = nil
        previousJob = nil
        archive.write { [weak self] in self?.traceError = true }
    }

    func unavailable(_ row: CCCLBCandidate) -> String? {
        if row.kind != "HLS" && [.recent, .progressive, .loopRecent, .noReferrer, .parity].contains(mode) {
            return "Mode này cần HLS."
        }
        return nil
    }

    func retry(preset: CCCLBPreset) {
        guard !source.previousURL.isEmpty else { return }
        retryPreset = preset
        start()
    }

    var confirmedURL: String { source.previousURL }
    var canRetry: Bool { !source.previousURL.isEmpty }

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
        do { archive = try Self.latestArchive ?? LabArchive.read() }
        catch { unreadable = true; traceError = true }
        source.observe = { [weak self] in self?.note($0) }
    }

    func appear() { visible = true }

    func disappeared() {
        visible = false
        source.previousURL = ""
        previousDocument = nil
        preview = nil
        vaultIntent = nil
        cancel(.dismissed)
        source.releaseAuthority()
    }

    func savePreview(jobID: UUID) {
        guard visible, workspaceIsCurrent(), phase == .previewReady,
              saveState != .saving, saveState != .saved,
              let preview, preview.jobID == jobID,
              let vaultIntent, vaultIntent.id == jobID, vaultIntent.source == preview.sourcePage else { return }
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
        }
    }

    func start() {
        guard visible, workspaceIsCurrent(), saveState != .saving, lifecycle.ticket == nil, UIApplication.shared.applicationState == .active else { return }
        guard Self.owner == nil else { phase = .stopped(.busy); return }
        guard store.acquireCCCLBDataLease() else { phase = .stopped(.busy); return }
        guard let ticket = lifecycle.start(workspace: workspace.id) else {
            store.releaseCCCLBDataLease()
            return
        }
        Self.owner = self
        exactRetry = false
        source.activeScan = activeScan
        run = LabRun(id: ticket.job, parent: previousJob, testCase: testCase, active: activeScan, detailed: detailed)
        if retryPreset != nil { run?.mode = mode; run?.frames = retryPreset?.rawValue ?? 0 }
        note("discovery os=\(UIDevice.current.systemVersion) thermal=\(ProcessInfo.processInfo.thermalState.rawValue) lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled)")
        saveState = .ready
        vaultIntent = nil
        preview = nil
        progress = 0
        phase = lifecycle.phase
        totalTiming = Diagnostics.shared.begin(operation: true)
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
                    } else { self.note("Không khớp nguồn hoặc mode. Chọn lại.") }
                }
            case .failure(let reason):
                self.finish(ticket, reason: reason)
            }
        }
    }

    func confirm(candidate index: Int, preset: CCCLBPreset) {
        guard let ticket = lifecycle.ticket, lifecycle.accepts(ticket, phase: .selecting), !confirming,
              let candidate = candidates?.rows.first(where: { $0.index == index && $0.available }) else { return }
        guard UIApplication.shared.applicationState == .active else { return }
        guard unavailable(candidate) == nil else { return }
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
        guard UIApplication.shared.applicationState != .background else { finish(ticket, reason: .background); return }
        let selected = run?.mode ?? mode
        run?.jobLimit = selected == .control ? 240 : 480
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
        vaultIntent = input.allowsSavingPage
            ? store.vaultIntent(job: ticket.job, tab: input.sourceTab, source: input.sourcePage) : nil
        // Keep the location watch until dismissal. Every replay obtains a fresh ticket.
        source.discardDiscovery(ticket: ticket)
        self.input = input
        candidates = nil
        timeOut(ticket, seconds: selected == .control ? 240 : 480)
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
        Diagnostics.shared.quantity(.ccclbWorkers, 1, in: totalTiming)
        phase = lifecycle.phase
    }

    func mountWorker(in view: UIView) {
        guard lifecycle.phase == .loading else { return }
        worker?.mount(in: view)
    }

    private func receive(_ event: CCCLBWorker.Event, from worker: CCCLBWorker, ticket: CCCLBLifecycle.Ticket) {
        guard self.worker === worker, lifecycle.ticket == ticket, lifecycle.worker == worker.id, visible else { return }
        guard UIApplication.shared.applicationState != .background else { finish(ticket, reason: .background); return }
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
                note("\(stage.rawValue) http=\(status.map { String($0) } ?? "unknown") fatal=\(fatal)")
            case .capability(let bundled, let supported, let mse, let mms):
                note("bundled=\(bundled) supported=\(supported) mse=\(mse) mms=\(mms)")
            }
            if case .milestone(.loopbackDocument) = evidence {
                Diagnostics.shared.quantity(.ccclbBackend, 2, in: totalTiming)
            }
        case .runtime(let evidence):
            note("\(evidence.stage.rawValue) ready=\(evidence.readyState) net=\(evidence.networkState) error=\(evidence.mediaError) metadata=\(evidence.metadata) seekable=\(evidence.seekable) decoded=\(evidence.decoded) verified=\(evidence.verifiedFrame)")
            record(evidence)
        case .capture:
            note("capture")
            guard lifecycle.capture(ticket, worker: worker.id) else { return }
            phase = lifecycle.phase
        case .progress(let finished):
            guard lifecycle.accepts(ticket, phase: .capturing, worker: worker.id),
                  let input, finished == progress + 1, finished <= input.preset.rawValue else { return }
            progress = finished
        case .finalize:
            note("compose")
            guard lifecycle.finalize(ticket, worker: worker.id) else { return }
            finalizeBegan = ProcessInfo.processInfo.systemUptime
            phase = lifecycle.phase
        case .result(let report, let base64):
            guard lifecycle.accepts(ticket, phase: .finalizing, worker: worker.id), let input else { return }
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
            run?.quality = report.frames.map { $0.status.rawValue }
            run?.valid = report.frames.filter { $0.status == .valid }.count
            note("jpeg duration=\(report.duration) load=\(report.loadMs) capture=\(report.captureMs) compose=\(report.composeMs) recovery=\(report.recoveries)")
            record(report)
            finish(ticket, reason: nil, preview: preview)
        case .failure(let reason):
            if reason == .workerInit && initializationTiming == nil {
                Diagnostics.shared.count(.ccclbWorkerInitFailed)
            }
            finish(ticket, reason: reason)
        }
    }

    func cancel(_ reason: CCCLBStop = .user) {
        if reason == .background || reason == .memory || reason == .dismissed {
            lifecycle.discardPendingPreview(reason: reason)
        }
        if let ticket = lifecycle.ticket { finish(ticket, reason: reason) }
        if (reason == .memory || (reason == .background && saveState != .saving)), preview != nil {
            vaultIntent = nil
            preview = nil
            phase = .stopped(reason)
        }
    }

    private func canRead(_ ticket: CCCLBLifecycle.Ticket, at phase: CCCLBLifecycle.Phase) -> Bool {
        guard visible, lifecycle.accepts(ticket, phase: phase) else { return false }
        guard UIApplication.shared.applicationState != .background else {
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
        phase = lifecycle.phase
        retryPreset = nil
        run?.outcome = reason.map { String(describing: $0) } ?? "preview"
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
            self.note("cleaned thermal=\(ProcessInfo.processInfo.thermalState.rawValue)")
            self.run?.cleanup = true
            self.persist()
            self.totalTiming = nil
            self.worker = nil
            if self.lifecycle.phase != .previewReady { self.vaultIntent = nil }
            self.store.releaseCCCLBDataLease()
            Self.owner = nil
            if self.visible, UIApplication.shared.applicationState != .background {
                self.preview = self.lifecycle.phase == .previewReady ? preview : nil
                self.phase = self.lifecycle.phase
            } else if self.lifecycle.phase == .previewReady {
                self.phase = .stopped(.background)
            } else {
                self.phase = self.lifecycle.phase
            }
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
