import Combine
import Foundation
import UIKit

@MainActor
final class CCCLBController: ObservableObject {
    @Published private(set) var phase: CCCLBLifecycle.Phase = .idle
    @Published private(set) var candidates: CCCLBSourceList?
    @Published private(set) var progress = 0
    @Published private(set) var preview: CCCLBPreview?
    private(set) var sourceReleased = false

    enum SaveState: Equatable {
        case ready, saving, saved, failed(VaultError)
    }

    @Published private(set) var saveState: SaveState = .ready
    private let store: BrowserStore
    private let workspaceIsCurrent: () -> Bool
    private var vaultIntent: BrowserStore.VaultIntent?

    var canSavePreview: Bool { vaultIntent != nil }

    private static var owner: CCCLBController?
    private let workspace: PersonalToolsWorkspace
    private let source: CCCLBSourceReader
    private let isPiPActive: () -> Bool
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

    init(workspace: PersonalToolsWorkspace, source: CCCLBSourceReader, isPiPActive: @escaping () -> Bool,
         store: BrowserStore, workspaceIsCurrent: @escaping () -> Bool) {
        self.workspace = workspace
        self.source = source
        self.isPiPActive = isPiPActive
        self.store = store
        self.workspaceIsCurrent = workspaceIsCurrent
    }

    func appear() { visible = true }

    func disappeared() {
        visible = false
        preview = nil
        vaultIntent = nil
        cancel(.dismissed)
    }

    func savePreview(jobID: UUID) {
        guard visible, workspaceIsCurrent(), phase == .previewReady,
              saveState != .saving, saveState != .saved,
              let preview, preview.jobID == jobID,
              let vaultIntent, vaultIntent.id == jobID, vaultIntent.source == preview.sourcePage else { return }
        saveState = .saving
        let background = VaultBackgroundActivity()
        store.saveVault(vaultIntent, capture: preview.makeCapture(source: vaultIntent.source), jpeg: preview.jpeg) { [weak self] result in
            background.end()
            guard let self, self.preview?.jobID == jobID else { return }
            switch result {
            case .success: self.saveState = .saved
            case .failure(let error): self.saveState = .failed(error)
            }
        }
    }

    func start() {
        guard visible, !sourceReleased, lifecycle.ticket == nil, UIApplication.shared.applicationState == .active else { return }
        guard Self.owner == nil else { phase = .stopped(.busy); return }
        guard !isPiPActive() else { phase = .stopped(.pip); return }
        guard store.acquireCCCLBDataLease() else { phase = .stopped(.busy); return }
        guard let ticket = lifecycle.start(workspace: workspace.id) else {
            store.releaseCCCLBDataLease()
            return
        }
        Self.owner = self
        preview = nil
        progress = 0
        phase = lifecycle.phase
        totalTiming = Diagnostics.shared.begin(operation: true)
        let discovery = Diagnostics.shared.begin(in: totalTiming)
        timeOut(ticket, seconds: 5)
        source.discover(ticket: ticket, authority: { [weak self] in
            self?.canRead(ticket, at: .acquiringSource) == true
        }) { [weak self] result in
            guard let self, self.lifecycle.accepts(ticket, phase: .acquiringSource) else { return }
            Diagnostics.shared.end(.ccclbDiscovery, discovery)
            switch result {
            case .success(let list):
                guard self.lifecycle.selectedSource(ticket) else { return }
                self.candidates = list
                self.selectionTiming = Diagnostics.shared.begin(in: self.totalTiming)
                self.timeOut(ticket, seconds: 300)
                self.phase = self.lifecycle.phase
            case .failure(let reason):
                self.finish(ticket, reason: reason)
            }
        }
    }

    func confirm(candidate index: Int, preset: CCCLBPreset) {
        guard let ticket = lifecycle.ticket, lifecycle.accepts(ticket, phase: .selecting), !confirming,
              let candidate = candidates?.rows.first(where: { $0.index == index && $0.available }) else { return }
        guard UIApplication.shared.applicationState == .active else { return }
        guard !isPiPActive() else { finish(ticket, reason: .pip); return }
        confirming = true
        endSelectionTiming()
        timeOut(ticket, seconds: 5)
        let acquisition = Diagnostics.shared.begin(in: totalTiming)
        source.confirm(ticket: ticket, candidate: candidate, preset: preset, authority: { [weak self] in
            guard let self else { return false }
            return self.confirming && self.canRead(ticket, at: .selecting)
        }) { [weak self] result in
            guard let self, self.confirming, self.lifecycle.accepts(ticket, phase: .selecting) else { return }
            self.confirming = false
            Diagnostics.shared.end(.ccclbSource, acquisition)
            switch result {
            case .success(let input): self.launch(input)
            case .failure(let reason): self.finish(ticket, reason: reason)
            }
        }
    }

    private func launch(_ input: CCCLBInput) {
        let ticket = input.ticket
        guard UIApplication.shared.applicationState != .background else { finish(ticket, reason: .background); return }
        guard !isPiPActive() else { finish(ticket, reason: .pip); return }
        let id = UUID()
        guard lifecycle.load(ticket, worker: id) else { return }
        vaultIntent = input.allowsSavingPage
            ? store.vaultIntent(job: ticket.job, tab: input.sourceTab, source: input.sourcePage) : nil
        source.releaseAuthority()
        sourceReleased = true
        self.input = input
        candidates = nil
        timeOut(ticket, seconds: 240)
        initializationTiming = Diagnostics.shared.begin(in: totalTiming)
        worker = CCCLBWorker(id: id, url: input.mediaURL, kind: input.kind,
                             sourcePage: input.sourcePage, preset: input.preset, deadline: deadlineTime) { [weak self] worker, result in
            self?.receive(result, from: worker, ticket: ticket)
        }
        Diagnostics.shared.quantity(.ccclbWorkers, 1, in: totalTiming)
        phase = lifecycle.phase
    }

    func mountWorker(in view: UIView) {
        guard lifecycle.phase == .loading else { return }
        if isPiPActive(), let ticket = lifecycle.ticket { finish(ticket, reason: .pip); return }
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
        case .runtime(let evidence):
            record(evidence)
        case .capture:
            guard lifecycle.capture(ticket, worker: worker.id) else { return }
            phase = lifecycle.phase
        case .progress(let finished):
            guard lifecycle.accepts(ticket, phase: .capturing, worker: worker.id),
                  let input, finished == progress + 1, finished <= input.preset.rawValue else { return }
            progress = finished
        case .finalize:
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
