import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum DiagnosticsMode: String, CaseIterable {
    case off = "OFF"
    case light = "LIGHT"
    case trace = "TRACE"
}

/// Local diagnostics accept only vocabulary owned by the app, counts, and measurements.
final class Diagnostics {
    enum Event: String, CaseIterable {
        case mmsDiagnosticCase, mmsDiagnosticEvent, mmsDiagnosticState, mmsDiagnosticResult
        case tabSelect, tabOpen, tabClose, tabCommit, tabUndo, tabDedup, tabsSheet
        case indexPrepend, indexURLDelta, indexRelationship, flatRowsBuild, flatRowsHit
        case closePlan, listHit, listMiss, listBuild, searchHit, searchMiss, searchBuild
        case saveMutation, saveEncode, saveWrite, saveFlush, saveBackground, saveRetry
        case saveFailure, saveQueueWait, saveBacklog, saveCoalesced, saveSnapshot
        case webViewHit, webViewCreate, webViewRemove, webViewEvict, poolSize, webContentTermination
        case navigationCommit, navigationFinish, navigationFailure, mainCallbackDelay
        case navigationRequestToResponse, navigationResponseTransfer
        case mainQueueDelay, mainStall, mediaScan, pipRequest, pipVerification, pipOwnershipChange
        case adBlockApply, adBlockFailure, adBlockLookup, adBlockCompile, adBlockAttach, cosmeticInjection
        case adBlockCacheHit, adBlockCacheMiss, adBlockDesired, adBlockApplied, webRestore, navigationStart, staleCallback
        case bridgeDispatch, bridgeAsync, bridgeFailure, bridgePending, stateRestore
        case tabsSheetClose, tabsBody, tabsGroupToggle, tabsSearchAction, tabsToolbar
        case listLookup, searchLookup, listInvalidated, listLayoutItems, listPublication, listRowsBuild, listOptionsBuild, indexBuild, deleteStage, deletePromotion, saveDebounce
        case memoryPressure, frameInterval, mainProbeScheduleGap, mainProbeSkipped, tabsFilter
        case metadataMigrationBegin, metadataMigration, metadataBackupFailure, metadataBackupSuccess
        case metadataMigrationTabs, metadataMigrationTags, metadataMigrationMemberships, metadataMigrationNotes
        case metadataMigrationValidated, metadataRecoveryRequired, metadataRecoveryRestored, metadataSchemaVersion
        case metadataUnsupportedSchema, metadataInvalidCatalog, metadataMissingTag, metadataDuplicateMembership
        case organizerOpen, organizerClose, organizerProjection, organizerFilter, organizerSelection
        case organizerPreparation, organizerParentSelector, organizerValidation, organizerCommit, organizerUndo
        case organizerAccepted, organizerRejected, organizerStale, organizerInvalidGraph, organizerProjectionInvalidated
        case organizerTagCreate, organizerTagRename, organizerTagDelete, organizerTagMembership, organizerTagBatch
        case organizerNoteCreate, organizerNoteUpdate, organizerNoteDelete, organizerReparent, organizerDissolve, organizerPromote
        case organizerTargets, organizerChanged, organizerNoOp, organizerDirtyRevision, organizerSmartBackAdjusted
        case saveSubmittedRevision, savePersistedRevision
        case ccclbPreviewWait, ccclbFirstValid, ccclbRepairGain, ccclbPartial
        case ccclbSource, ccclbDiscovery, ccclbSelectionWait, ccclbWorkerInit, ccclbLoad, ccclbCapture
        case ccclbRecovery, ccclbCompose, ccclbTransferEstimate, ccclbDecode, ccclbCleanup, ccclbTotal, ccclbWorkers
        case ccclbValid, ccclbBlack, ccclbDuplicate, ccclbUnconfirmed, ccclbMissing
        case ccclbTimeout, ccclbMemory, ccclbBackground, ccclbTermination, ccclbCancelled, ccclbDismissed, ccclbFailed
        case ccclbReadiness, ccclbNativeMediaHandoff, ccclbSourceStale, ccclbDiscoveryPending, ccclbDiscoveryEmpty, ccclbDiscoverySuccess, ccclbDiscoveryError
        case mediaDirect, mediaPlayer, mediaSource, mediaAudio, mediaIframe, mediaTiming, mediaNetwork, mediaHTML, mediaDOM
        case getVideoSuccess, getVideoEmpty, getVideoFiltered, getVideoFailed, getVideoStale, getVideoTimeout, getVideoPartial
        case ccclbHLSFallback, ccclbHLSPlaylistFailure, ccclbHLSSegmentFailure, ccclbHLSCodecFailure, ccclbHLSMediaFailure, ccclbHLSHTTPStatus
        case ccclbBackend, ccclbOriginFallback, ccclbWorkerInitOK, ccclbWorkerInitFailed, ccclbRuntimeStage
        case ccclbReadyState, ccclbNetworkState, ccclbMediaError, ccclbMetadataAvailable, ccclbSeekable, ccclbDecoded, ccclbFrameVerified
        case ccclbMediaRequest, ccclbMetadataWait, ccclbSeek, ccclbFrameDecode, ccclbCanvas, ccclbRuntimeCompose
        case vaultSaveRequested, vaultStarted, vaultStage, vaultIntegrity, vaultCatalogCommit, vaultAcknowledgment
        case vaultCompleted, vaultFailed, vaultRetry, vaultRecovery, vaultPending, vaultDelete, vaultCleanupPending
        case dataClearBlocked, dataBackupStarted, dataBackupCompleted, dataBackupFailed, dataBackupBytes
        case dataRestoreValidated, dataRestoreCommitted, dataRestoreFailed, dataValidation
        case dataMigrationCompleted, dataMigrationFailed, dataCancelled, dataPendingRecovery
        case dataAssetMissing, dataInvalid, dataUnsupported, dataStorageFailure
        case vaultList, vaultAssetCount, vaultBytes, vaultDecode
        case saveValidation, shelfBuild, shelfTransaction, shelfAck, vaultBusyReject, mediaCommit, mediaRetry, mediaDiscard, mediaItemFailure, mediaPreview
        case ccclbEngine, ccclbAttempts, ccclbValidFrames, filesPresented, filesPicked, filesCancelled, filesReadFailure, navigationProvisionalCode, navigationCommittedCode, navigationNegativeCode, navigationErrorDomain
        case mediaTrim, mediaMerge, mediaSplit, mediaPassthrough, mediaReencode, mediaPlaylist, mediaSegment, mediaPackaging, mediaCommitted
        case mediaHTTPStatus, mediaDownload, mediaCompress, mediaInputBytes, mediaOutputBytes, mediaRatioPermille, mediaCancel, mediaFailure, mediaJob
    }

    enum HealthField: String, CaseIterable {
        case appFootprintBytes, appCPUPercentMilli, thermalState, lowPowerMode, memoryWarning
        case interfaceDownBytesPerSecond, interfaceUpBytesPerSecond
        case traceDroppedSamples, writerFailures, pendingBatchDrops, traceBufferPeak
        case collectorProbeNs, healthDroppedSamples, lockProbeNs, samplerUs
        case sampleIntervalUs, appFootprintPeakBytes, appFootprintDeltaUpBytes, appFootprintDeltaDownBytes
        case batteryPermille, batteryState, activeProbeCount
    }

    struct Timing {
        fileprivate let start: UInt64
        fileprivate let generation: UInt64
        fileprivate let operation: UInt64
    }

    enum Config: String, CaseIterable {
        case tabs, groups, children, pendingDelete, undoDepth, webViews, adBlock, customRules
        case checked, tracksClosedHistory, extensionEnabled, tabSheet, searchActive, video, pip, autoPiP, pipSpeed2x
    }

    enum Milestone: String {
        case start, end, background, foreground, pause, resume, memoryPressure, modeChange, framePaused, frameResumed
    }

    enum UsageSurface: String, CaseIterable {
        case ccclb
        case toolbar, urlMenu, backHistory, tabsSheet, organizer, noteSheet, groupPicker
        case home, settings, mediaSheet, urlStatus, networkSheet, banner, pip, bookmark
    }

    enum UsageAction: String, CaseIterable {
        case labStart, labSelect, labChangeMode, labConfirm, labCancel, labRetry, labRepair
        case labPreview, labZoom, labCrop, labDiscard, labSave, labExport, labExit
        case back, smartBack, backHistoryOpen, backHistorySelect
        case urlEditSubmit, urlMenuOpen, urlPasteGo, urlCopyClean
        case urlBookmarkAdd, urlBookmarkRemove, urlGroupOpen, urlNoteOpen
        case urlClose, urlCloseChecked, urlStatusOpen, networkSheetOpen
        case tabsOpen, homeOpen, homeReturn, personalToolsOpen, settingsOpen
        case tabsSelect, tabsClose, tabsNewTab, tabsNewChild, tabsResumeTransient
        case tabsSearch, tabsFilter, tabsGroupToggle
        case tabsNoteOpen, tabsTagsOpen, tabsDetach, tabsBranchDissolve, tabsBranchClose, tabsBranchPromote
        case organizerOpen, organizerClose, organizerTagCreate, organizerTagRename, organizerTagDelete
        case organizerTagMembership, organizerReparent, organizerDissolve, organizerUndo
        case noteSave, noteDelete, noteDiscard
        case mediaListOpen, mediaCopy, mediaBlockPattern, mediaSendToBasecore, pipTrigger
        case homeNavigate, homeBookmarkOpen, homeBasecoreOpen
        case checkedOpenIntercept, checkedNoteSave, checkedDelete, openedToastJump
        case dataExport, dataImport, checkedExport, bookmarkExport, bookmarkImport, extensionImport, blacklistOpen
        case transientOpen, transientLeave, undoTap
    }

    enum UsageOutcome: String, CaseIterable {
        case done, attempted, cancel, blocked, stale
    }

    struct Interaction {
        let launch: UUID
        let session: UUID
        let id: UInt64
        let operation: UInt64
    }

    private struct Step {
        let id: UInt64
        let elapsed: UInt64
        let operation: UInt64
        let key: UsageKey
    }

    private struct UsageKey: Hashable {
        let surface: UsageSurface
        let action: UsageAction
        let outcome: UsageOutcome
    }

    private enum Priority: Int {
        case ordinary, slow, important
        var limit: Int {
            switch self {
            case .ordinary: return 256
            case .slow: return 96
            case .important: return 96
            }
        }
    }

    private struct Accounting {
        var offered: UInt64 = 0
        var aggregateOnly: UInt64 = 0
        var accepted: UInt64 = 0
        var dropped: UInt64 = 0
        var producerProbeTotal: UInt64 = 0
        var lockProbeTotal: UInt64 = 0
        var probes: UInt64 = 0
        var contended: UInt64 = 0
        var detailFirst: UInt64?
        var detailLast: UInt64?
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
        var above16ms: UInt64 = 0
        var above50ms: UInt64 = 0
        var above100ms: UInt64 = 0

        mutating func add(_ value: UInt64?, unit: String) {
            count += 1
            guard let value else { return }
            measured += 1
            sum += Double(value)
            minValue = min(minValue, value)
            maxValue = max(maxValue, value)
            if bins.isEmpty { bins = Array(repeating: 0, count: 257) }
            if value == 0 { bins[0] += 1 }
            else {
                let power = 63 - value.leadingZeroBitCount
                let base = UInt64(1) << power
                let shift = max(0, power - 2)
                bins[1 + 4 * power + Int((value - base) >> shift)] += 1
            }
            if unit == "us" {
                if value >= 16_667 { above16ms += 1 }
                if value >= 50_000 { above50ms += 1 }
                if value >= 100_000 { above100ms += 1 }
            }
            self.unit = unit
        }

        func percentile(_ fraction: Double) -> UInt64 {
            let rank = UInt64((Double(measured) * fraction).rounded(.up))
            var seen: UInt64 = 0
            for (index, count) in bins.enumerated() {
                seen += count
                if seen >= rank {
                    guard index != 0 else { return 0 }
                    let power = (index - 1) / 4
                    let part = UInt64((index - 1) % 4)
                    let width = UInt64(1) << max(0, power - 2)
                    let upper = (UInt64(1) << power) + part * width + (width - 1)
                    return min(maxValue, upper)
                }
            }
            return maxValue
        }

        var line: String {
            guard measured > 0 else { return "count=\(count)" }
            return "count=\(count) measured=\(measured) unit=\(unit) avg=\(sum / Double(measured)) min=\(minValue) max=\(maxValue) p50_est=\(percentile(0.50)) p95_est=\(percentile(0.95)) p99_est=\(percentile(0.99))" + (unit == "us" ? " ge16667=\(above16ms) ge50000=\(above50ms) ge100000=\(above100ms)" : "")
        }
    }

    private struct Sample {
        let event: Event
        let elapsed: UInt64
        let value: UInt64?
        let unit: String
        let operation: UInt64
        let sequence: UInt64
    }

    private struct HealthSample {
        let elapsed: UInt64
        let values: [HealthField: UInt64]
    }

    private struct Batch {
        let mode: DiagnosticsMode
        let launch: UUID
        let session: UUID
        let sequence: UInt64
        let header: Header
        let startUs: UInt64
        let endUs: UInt64
        let configRevision: UInt64
        let config: [Config: UInt64]
        let initialConfig: [Config: UInt64]
        let configDrops: Int
        let milestoneDrops: Int
        let configChanges: [String]
        let milestones: [String]
        let summaries: [Event: Summary]
        let samples: [[Sample]]
        let health: [HealthSample]
        let counters: [HealthField: UInt64]
        let totals: Accounting
        let usageCounts: [UsageKey: UInt64]
        let usageTotal: UInt64
        let steps: [Step]

        var important: Bool { !samples[Priority.important.rawValue].isEmpty || !milestones.isEmpty }
    }

    static let shared = Diagnostics(directory: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)
        .first?.appendingPathComponent("Diagnostics", isDirectory: true))

    private let queue: DispatchQueue
    private let lock = NSLock()
    private let directory: URL?
    private let now: () -> UInt64
    private let lightDelay: TimeInterval
    private let traceDelay: TimeInterval
    private let fileLimit: Int?
    private let testSchedule: ((TimeInterval, DispatchWorkItem) -> Void)?
    private let pendingLimit = 4
    private var mode: DiagnosticsMode = .off
    private var pausedAt: UInt64?
    private var generation: UInt64 = 0
    private var launch: UUID?
    private var origin: UInt64 = 0
    private var session: UUID?
    private var sequence: UInt64 = 0
    private var nextOperation: UInt64 = 0
    private var nextDetail: UInt64 = 0
    private var lookupSample: UInt64 = 0
    private var windowStart: UInt64 = 0
    private var header: Header?
    private var config: [Config: UInt64] = [:]
    private var initialConfig: [Config: UInt64] = [:]
    private var configDrops = 0
    private var milestoneDrops = 0
    private var configRevision: UInt64 = 0
    private var configChanges: [String] = []
    private var milestones: [String] = []
    private var summaries: [Event: Summary] = [:]
    private var samples: [[Sample]] = [[], [], []]
    private var importantCounts: [Event: Int] = [:]
    private var health: [HealthSample] = []
    private var counters: [HealthField: UInt64] = [:]
    private var totals = Accounting()
    private var usageCounts: [UsageKey: UInt64] = [:]
    private var usageTotal: UInt64 = 0
    private var nextInteraction: UInt64 = 0
    private var steps = [Step]()
    private var usageDroppedBatches: UInt64 = 0
    private var usageDroppedEvents: UInt64 = 0
    private var pending: [Batch] = []
    private var writerRunning = false
    private var scheduled: DispatchWorkItem?
    private var scheduleID: UInt64 = 0
    private var writerFailures: UInt64 = 0
    private var pendingDrops: UInt64 = 0
    private var pendingLostEvents: UInt64 = 0
    private var queuePeak = 0
    private var writerStats = WriterStats()

    init(directory: URL?, batchDelay: TimeInterval? = nil, fileLimit: Int? = nil,
         now: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
         scheduleBatch: ((TimeInterval, DispatchWorkItem) -> Void)? = nil,
         writerQueue: DispatchQueue = DispatchQueue(label: "local.minibrowser.cc.diagnostics", qos: .background)) {
        self.queue = writerQueue
        self.directory = directory
        lightDelay = batchDelay ?? 30
        traceDelay = batchDelay ?? 5
        self.fileLimit = fileLimit
        self.now = now
        testSchedule = scheduleBatch
    }

    func setMode(_ newMode: DiagnosticsMode, tabCount: Int = 0) {
        lock.lock()
        defer { lock.unlock() }
        guard mode != newMode else { return }
        if mode != .off {
            if pausedAt != nil { pausedAt = nil; windowStart = now() }
            appendMilestone(.modeChange, value: newMode == .off ? 0 : newMode == .light ? 1 : 2)
            appendMilestone(.end)
            sealLocked()
        }
        mode = newMode
        generation &+= 1
        pausedAt = nil
        guard newMode != .off else { return }
        let instant = now()
        if launch == nil { launch = UUID(); origin = instant; header = .current() }
        session = UUID()
        windowStart = instant
        config = [.tabs: UInt64(max(0, tabCount))]
        initialConfig = config
        configRevision = 1
        appendMilestone(.start)
        scheduleLocked()
    }

    var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return mode != .off && pausedAt == nil
    }

    func setPaused(_ paused: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard mode != .off, paused != (pausedAt != nil) else { return }
        generation &+= 1
        if paused {
            appendMilestone(.pause)
            sealLocked()
            pausedAt = now()
        } else if let at = pausedAt {
            pausedAt = nil
            windowStart = now()
            appendMilestone(.resume, value: (windowStart - at) / 1000)
            scheduleLocked()
        }
    }

    func milestone(_ event: Milestone) {
        lock.lock()
        defer { lock.unlock() }
        guard mode != .off, pausedAt == nil else { return }
        appendMilestone(event)
        scheduleLocked()
    }

    private func appendMilestone(_ event: Milestone, value: UInt64? = nil) {
        if milestones.count == 32 {
            milestones.removeFirst()
            milestoneDrops += 1
        }
        milestones.append("LIFECYCLE \(event.rawValue) t_us=\((now() - origin) / 1000)" + (value.map { " value=\($0)" } ?? ""))
    }

    func configure(_ changes: [Config: UInt64]) {
        lock.lock()
        defer { lock.unlock() }
        guard mode != .off, pausedAt == nil else { return }
        let changed = Config.allCases.filter { changes[$0] != nil && config[$0] != changes[$0] }
        guard !changed.isEmpty else { return }
        configRevision &+= 1
        for key in changed { config[key] = changes[key] }
        if configChanges.count < 16 {
            let values = changed.compactMap { key in changes[key].map { "\(key.rawValue)=\($0)" } }
            configChanges.append("CONFIG rev=\(configRevision) t_us=\((now() - origin) / 1000) " + values.joined(separator: " "))
        } else {
            configDrops += 1
        }
        scheduleLocked()
    }

    func begin(in session: Timing? = nil, operation: Bool = false) -> Timing? {
        lock.lock()
        defer { lock.unlock() }
        guard mode != .off, pausedAt == nil, session == nil || session?.generation == generation else { return nil }
        if operation && mode == .trace { nextOperation &+= 1 }
        return Timing(start: now(), generation: generation,
                      operation: operation && mode == .trace ? nextOperation : session?.operation ?? 0)
    }

    func beginSampledLookup() -> Timing? {
        lock.lock()
        defer { lock.unlock() }
        guard mode != .off, pausedAt == nil else { return nil }
        lookupSample &+= 1
        guard lookupSample.isMultiple(of: 64) else { return nil }
        return Timing(start: now(), generation: generation, operation: 0)
    }

    func count(_ event: Event) { record(event, timing: nil, value: nil, unit: "") }

    /// Records a user-initiated action into the batch-aggregated usage map (never subject to TRACE sample quota).
    /// Closed enums only — no free-text, URL, domain, title, note, tag, search query, or tab identifiers.
    @discardableResult
    func usage(_ action: UsageAction, surface: UsageSurface, outcome: UsageOutcome = .done,
               operation: Timing? = nil) -> Interaction? {
        lock.lock()
        defer { lock.unlock() }
        guard mode == .trace, pausedAt == nil, directory != nil, let launch, let session else { return nil }
        let key = UsageKey(surface: surface, action: action, outcome: outcome)
        usageCounts[key, default: 0] &+= 1
        usageTotal &+= 1
        nextInteraction &+= 1
        let op = operation?.generation == generation ? operation?.operation ?? 0 : 0
        if steps.count < 128 {
            steps.append(Step(id: nextInteraction, elapsed: (now() - origin) / 1000, operation: op, key: key))
        }
        scheduleLocked()
        return Interaction(launch: launch, session: session, id: nextInteraction, operation: op)
    }
    func quantity(_ event: Event, _ value: UInt64, in operation: Timing? = nil) {
        record(event, timing: operation, value: value, unit: "count")
    }
    // The JavaScript dictionary can only contribute bounded counts to fixed events.
    func recordMediaCounts(_ counts: [String: Int]?) {
        guard let counts else { return }
        for (keys, event) in [(["direct"], Event.mediaDirect), (["currentSrc", "video"], .mediaPlayer),
                              (["source"], .mediaSource), (["audio"], .mediaAudio),
                              (["iframe"], .mediaIframe), (["timing"], .mediaTiming), (["network"], .mediaNetwork), (["html"], .mediaHTML)] {
            let count = keys.compactMap { counts[$0] }.filter { (0...16).contains($0) }.reduce(0, +)
            if count > 0 { quantity(event, UInt64(min(16, count))) }
        }
    }

    func duration(_ event: Event, microseconds: UInt64) { record(event, timing: nil, value: microseconds, unit: "us") }

    func point(_ event: Event, in operation: Timing?) {
        guard let operation else { return }
        record(event, timing: operation, value: nil, unit: "")
    }

    func end(_ event: Event, _ timing: Timing?) {
        guard let timing else { return }
        record(event, timing: timing, value: nil, unit: "us")
    }

    func shouldTrace(_ timing: Timing?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return mode == .trace && pausedAt == nil && timing?.generation == generation
    }

    enum Unit: String { case count, us }

    func operationValue(_ event: Event, value: UInt64, unit: Unit, operation: Timing?) {
        guard let operation else { return }
        record(event, timing: operation, value: value, unit: unit.rawValue)
    }

    func webTiming(_ event: Event, microseconds: UInt64, navigation: Timing) {
        record(event, timing: navigation, value: microseconds, unit: "us")
    }

    func captureHealth(_ values: [HealthField: UInt64], started timing: Timing? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard mode != .off, pausedAt == nil, timing == nil || timing?.generation == generation else { return }
        let instant = now()
        var sample = values
        if let timing { sample[.samplerUs] = (instant - timing.start) / 1000 }
        if health.count < 16 { health.append(HealthSample(elapsed: (instant - origin) / 1000, values: sample)) }
        else { counters[.healthDroppedSamples, default: 0] &+= 1 }
        scheduleLocked()
    }

    func memoryWarning() {
        milestone(.memoryPressure)
        count(.memoryPressure)
    }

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

    private func priority(for event: Event, measured: UInt64?, unit: String) -> Priority? {
        switch event {
        case .indexPrepend, .indexURLDelta, .indexRelationship, .flatRowsHit, .listHit, .searchHit, .webViewHit, .adBlockCacheHit, .bridgePending, .saveMutation, .tabsBody, .listPublication, .mainProbeSkipped,
             .listLookup, .searchLookup, .frameInterval:
            if let measured, unit == "us", measured >= 50_000 { return .slow }
            return nil
        case .metadataBackupFailure, .metadataRecoveryRequired, .organizerInvalidGraph,
             .metadataUnsupportedSchema, .metadataInvalidCatalog, .metadataMissingTag, .metadataDuplicateMembership, .saveFailure, .navigationFailure, .webContentTermination, .mainStall, .adBlockFailure,
             .bridgeFailure, .memoryPressure, .saveBackground, .webRestore, .pipOwnershipChange:
            return .important
        default:
            if let measured, unit == "us", measured >= 50_000 { return .slow }
            return .ordinary
        }
    }

    private func record(_ event: Event, timing: Timing?, value: UInt64?, unit: String) {
        let wait: UInt64
        if lock.try() { wait = 0 }
        else {
            let started = DispatchTime.now().uptimeNanoseconds
            lock.lock()
            wait = DispatchTime.now().uptimeNanoseconds - started
        }
        defer { lock.unlock() }
        guard mode != .off, pausedAt == nil, directory != nil, timing == nil || timing?.generation == generation else { return }
        totals.offered &+= 1
        if wait > 0 { totals.contended &+= 1; totals.lockProbeTotal &+= wait }
        let probe = totals.offered.isMultiple(of: 256)
        let acquired = probe ? DispatchTime.now().uptimeNanoseconds : 0
        let instant = timing != nil && unit == "us" && value == nil ? now() : 0
        let measured = value ?? (unit == "us" ? timing.map { (instant - $0.start) / 1000 } : nil)
        summaries[event, default: Summary()].add(measured, unit: unit)
        if mode == .trace, let priority = priority(for: event, measured: measured, unit: unit) {
            nextDetail &+= 1
            if totals.detailFirst == nil { totals.detailFirst = nextDetail }
            totals.detailLast = nextDetail
            let index = priority.rawValue
            if samples[index].count >= priority.limit || (priority == .important && importantCounts[event, default: 0] >= 16) {
                totals.dropped &+= 1
            } else {
                let elapsed = ((instant == 0 ? now() : instant) - origin) / 1000
                samples[index].append(Sample(event: event, elapsed: elapsed, value: measured,
                                             unit: unit, operation: timing?.operation ?? 0, sequence: nextDetail))
                if priority == .important { importantCounts[event, default: 0] += 1 }
                totals.accepted &+= 1
            }
        } else {
            totals.aggregateOnly &+= 1
        }
        scheduleLocked()
        if probe {
            totals.probes &+= 1
            totals.producerProbeTotal &+= DispatchTime.now().uptimeNanoseconds - acquired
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
        guard mode != .off, pausedAt == nil, let directory, let header, let launch, let session,
              !summaries.isEmpty || !health.isEmpty || !milestones.isEmpty || !configChanges.isEmpty || !counters.isEmpty || !usageCounts.isEmpty else { return }
        let end = now()
        sequence &+= 1
        let batch = Batch(mode: mode, launch: launch, session: session, sequence: sequence, header: header,
                          startUs: (windowStart - origin) / 1000, endUs: (end - origin) / 1000,
                          configRevision: configRevision, config: config, initialConfig: initialConfig,
                          configDrops: configDrops, milestoneDrops: milestoneDrops, configChanges: configChanges, milestones: milestones,
                          summaries: summaries, samples: samples, health: health, counters: counters, totals: totals,
                          usageCounts: usageCounts, usageTotal: usageTotal, steps: steps)
        if pending.count < pendingLimit {
            pending.append(batch)
        } else if let replaceable = pending.firstIndex(where: { !$0.important }) ?? (batch.important ? 0 : nil) {
            let removed = pending.remove(at: replaceable)
            pendingDrops &+= 1
            pendingLostEvents &+= removed.totals.offered
            if removed.usageTotal > 0 {
                usageDroppedBatches &+= 1
                usageDroppedEvents &+= removed.usageTotal
            }
            pending.append(batch)
        } else {
            pendingDrops &+= 1
            pendingLostEvents &+= batch.totals.offered
            if batch.usageTotal > 0 {
                usageDroppedBatches &+= 1
                usageDroppedEvents &+= batch.usageTotal
            }
        }
        queuePeak = max(queuePeak, pending.count)
        windowStart = end
        initialConfig = config
        configDrops = 0
        milestoneDrops = 0
        summaries = [:]
        samples = [[], [], []]
        importantCounts = [:]
        health = []
        counters = [:]
        configChanges = []
        milestones = []
        totals = Accounting()
        usageCounts = [:]
        usageTotal = 0
        steps = []
        if !writerRunning {
            writerRunning = true
            queue.async { [weak self] in self?.drain(to: directory) }
        }
    }

    private struct WriterStats {
        var bytes = 0
        var writes = 0
        var lightPersistedEvents: UInt64 = 0
        var tracePersistedEvents: UInt64 = 0
        var rotations = 0
        var rotatedBytes = 0
        var rotationUs: UInt64 = 0
        var repairedBytes = 0
        var formatUs: UInt64 = 0
        var writeUs: UInt64 = 0
        var storageBackoffUntil: UInt64 = 0
        var storageSkippedBatches = 0
        var storageSkippedEvents: UInt64 = 0
        var storageSkippedUsageBatches: UInt64 = 0
        var storageSkippedUsageEvents: UInt64 = 0
        var traceWriteFailedUsageBatches: UInt64 = 0
        var traceWriteFailedUsageEvents: UInt64 = 0
        var storageFailures = 0
    }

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
            let lostEvents = pendingLostEvents
            let usageLostBatches = usageDroppedBatches
            let usageLostEvents = usageDroppedEvents
            let peak = queuePeak
            lock.unlock()

            let current = now()
            if current < writerStats.storageBackoffUntil {
                writerStats.storageSkippedBatches += 1
                writerStats.storageSkippedEvents &+= batch.totals.offered
                if batch.mode == .trace && batch.usageTotal > 0 {
                    writerStats.storageSkippedUsageBatches &+= 1
                    writerStats.storageSkippedUsageEvents &+= batch.usageTotal
                }
                continue
            }
            let writeStart = DispatchTime.now().uptimeNanoseconds
            let delay: UInt64
            let start = current - origin
            delay = start / 1000 >= batch.endUs ? start / 1000 - batch.endUs : 0
            let config = Config.allCases.compactMap { key in batch.config[key].map { "\(key.rawValue)=\($0)" } }.joined(separator: " ")
            let initial = Config.allCases.compactMap { key in batch.initialConfig[key].map { "\(key.rawValue)=\($0)" } }.joined(separator: " ")
            let prefix = [
                "SESSION schema=3 source=ipa_manifest version=\(batch.header.version) build=\(batch.header.build) os=\(batch.header.os) model=\(batch.header.model) launch=\(batch.launch) session=\(batch.session) mode=\(batch.mode.rawValue) seq=\(batch.sequence) clock=monotonic_us start_us=\(batch.startUs) end_us=\(batch.endUs) duration_us=\(batch.endUs - batch.startUs)",
                "CONFIG snapshot=start \(initial)",
                "CONFIG rev=\(batch.configRevision) snapshot=end \(config)",
                "WINDOW offered=\(batch.totals.offered) aggregated=\(batch.totals.offered) aggregate_only=\(batch.totals.aggregateOnly) trace_accepted=\(batch.totals.accepted) trace_dropped=\(batch.totals.dropped) health_samples=\(batch.health.count) config_drops=\(batch.configDrops) lifecycle_drops=\(batch.milestoneDrops) trace_seq_first=\(batch.totals.detailFirst ?? 0) trace_seq_last=\(batch.totals.detailLast ?? 0)"
            ] + batch.configChanges + batch.milestones
            let light = Event.allCases.compactMap { event in batch.summaries[event].map { "LIGHT \(event.rawValue) \($0.line)" } }
            let ordered = batch.samples.flatMap { $0 }.sorted { $0.sequence < $1.sequence }
            var trace = ordered.map { sample in
                let value = sample.value.map { " value=\($0) unit=\(sample.unit)" } ?? ""
                return "TRACE \(sample.event.rawValue) t_us=\(sample.elapsed) op=\(sample.operation)\(value) event_seq=\(sample.sequence)"
            }
            let totalLostUsageBatches = usageLostBatches &+ writerStats.storageSkippedUsageBatches &+ writerStats.traceWriteFailedUsageBatches
            if batch.mode == .trace && (batch.usageTotal > 0 || totalLostUsageBatches > 0) {
                let usageRows = batch.usageCounts.sorted { lhs, rhs in
                    if lhs.key.surface.rawValue != rhs.key.surface.rawValue { return lhs.key.surface.rawValue < rhs.key.surface.rawValue }
                    if lhs.key.action.rawValue != rhs.key.action.rawValue { return lhs.key.action.rawValue < rhs.key.action.rawValue }
                    return lhs.key.outcome.rawValue < rhs.key.outcome.rawValue
                }
                trace.append("USAGE_SUMMARY offered=\(batch.usageTotal) keys=\(usageRows.count) dropped_batches=\(usageLostBatches) dropped_events=\(usageLostEvents) storage_skipped_batches=\(writerStats.storageSkippedUsageBatches) storage_skipped_events=\(writerStats.storageSkippedUsageEvents) write_failed_batches=\(writerStats.traceWriteFailedUsageBatches) write_failed_events=\(writerStats.traceWriteFailedUsageEvents) window_us=\(batch.endUs - batch.startUs) uncertain=\(totalLostUsageBatches > 0 ? 1 : 0)")
                for step in batch.steps {
                    trace.append("UI id=\(step.id) t_us=\(step.elapsed) op=\(step.operation) surface=\(step.key.surface.rawValue) action=\(step.key.action.rawValue) outcome=\(step.key.outcome.rawValue)")
                }
                for (key, count) in usageRows {
                    trace.append("USAGE surface=\(key.surface.rawValue) action=\(key.action.rawValue) outcome=\(key.outcome.rawValue) count=\(count)")
                }
            }
            var healthRows = batch.health.map { sample in
                "HEALTH t_us=\(sample.elapsed)" + HealthField.allCases.compactMap { field in
                    sample.values[field].map { " \(field.rawValue)=\($0)" }
                }.joined()
            }
            if batch.mode == .trace {
                healthRows.append("COLLECTOR ui_steps=\(batch.steps.count) omitted=\(batch.usageTotal - UInt64(batch.steps.count))")
            }
            healthRows.append("SCOPE footprint=app_process_only cpu=app_percent_milli network=device_interfaces thermal=ordinal battery=device_level frame=displaylink_proxy absent=unavailable")
            healthRows.append("COLLECTOR writer_failures=\(failures) dropped_batches=\(dropped) dropped_batch_events=\(lostEvents) queue_peak=\(peak) trace_peak=\(ordered.count) health_drops=\(batch.counters[.healthDroppedSamples, default: 0]) producer_probes=\(batch.totals.probes) producer_ns_total=\(batch.totals.producerProbeTotal) lock_contended=\(batch.totals.contended) lock_wait_ns_total=\(batch.totals.lockProbeTotal)")
            healthRows.append("WRITER queue_us=\(delay) prior_format_us=\(writerStats.formatUs) prior_write_us=\(writerStats.writeUs) prior_rotation_us=\(writerStats.rotationUs) bytes_total=\(writerStats.bytes) writes_total=\(writerStats.writes) rotations_total=\(writerStats.rotations) rotation_lost_bytes_total=\(writerStats.rotatedBytes) repaired_bytes_total=\(writerStats.repairedBytes) light_persisted_events_total=\(writerStats.lightPersistedEvents) trace_persisted_events_total=\(writerStats.tracePersistedEvents) storage_failures=\(writerStats.storageFailures) storage_skipped_batches=\(writerStats.storageSkippedBatches) storage_skipped_events=\(writerStats.storageSkippedEvents)")
            var outputs: [(Stream, [String], UInt64)] = [(.light, light, batch.totals.offered)]
            if batch.mode == .trace { outputs.append((.trace, trace, batch.totals.accepted)) }
            outputs.append((.health, healthRows, 0))
            writerStats.formatUs = (DispatchTime.now().uptimeNanoseconds - writeStart) / 1000
            writerStats.rotationUs = 0
            let ioStart = DispatchTime.now().uptimeNanoseconds
            var newFailures: UInt64 = 0
            for (stream, records, events) in outputs {
                do {
                    try write(prefix + records, stream: stream, batch: batch, directory: directory)
                    if stream == .light { writerStats.lightPersistedEvents &+= events }
                    if stream == .trace { writerStats.tracePersistedEvents &+= events }
                } catch {
                    newFailures += 1
                    if stream == .trace && batch.usageTotal > 0 {
                        writerStats.traceWriteFailedUsageBatches &+= 1
                        writerStats.traceWriteFailedUsageEvents &+= batch.usageTotal
                    }
                    let reason = error as NSError
                    if reason.code == CocoaError.fileWriteOutOfSpace.rawValue && reason.domain == NSCocoaErrorDomain
                        || reason.code == Int(ENOSPC) && reason.domain == NSPOSIXErrorDomain {
                        writerStats.storageFailures += 1
                        writerStats.storageBackoffUntil = now() + 30_000_000_000
                    }
                }
            }
            writerStats.writeUs = (DispatchTime.now().uptimeNanoseconds - ioStart) / 1000
            lock.lock()
            writerFailures &+= newFailures
            lock.unlock()
        }
    }

    private enum Stream: String {
        case light = "Light", trace = "Trace", health = "Health"
        var byteLimit: Int {
            switch self {
            case .light: return 2 * 1024 * 1024
            case .trace: return 5_000_000
            case .health: return 1024 * 1024
            }
        }
    }

    private struct Tail {
        var generation = UUID()
        var validBytes = 0
        var first = "-"
        var last = "-"
        var records = 0
        var firstUs: UInt64 = 0
        var lastUs: UInt64 = 0
    }

    /// A batch is bounded well below this scan. The file has an END line only after all
    /// of that batch's records. A torn append is truncated to the prior complete footer.
    private func inspect(_ handle: FileHandle, size: Int) throws -> Tail? {
        try handle.seek(toOffset: 0)
        let prefix = try handle.read(upToCount: 6) ?? Data()
        guard prefix == Data("BEGIN ".utf8) || Data("BEGIN ".utf8).starts(with: prefix) else { return nil }
        if let recent = try scanFooter(handle, size: size, budget: 256), recent.validBytes == size { return recent }
        return try scanFooter(handle, size: size, budget: 256 * 1024) ?? (size <= 256 * 1024 ? Tail() : nil)
    }

    private func scanFooter(_ handle: FileHandle, size: Int, budget: Int) throws -> Tail? {
        let scanStart = max(0, size - budget)
        try handle.seek(toOffset: UInt64(scanStart))
        let bytes = try handle.read(upToCount: size - scanStart) ?? Data()
        var end = scanStart
        var last: Tail?
        for row in bytes.split(separator: 10, omittingEmptySubsequences: false).dropLast() {
            end += row.count + 1
            guard row.starts(with: "END ".utf8) else { continue }
            let fields = String(decoding: row, as: UTF8.self).split(separator: " ")
            guard fields.count == 7, let id = UUID(uuidString: String(fields[1])),
                  Self.validStamp(fields[2]), Self.validStamp(fields[3]),
                  let lines = Int(fields[4]), lines >= 0,
                  let firstUs = UInt64(fields[5]), let lastUs = UInt64(fields[6]) else { continue }
            last = Tail(generation: id, validBytes: end, first: String(fields[2]), last: String(fields[3]),
                        records: lines, firstUs: firstUs, lastUs: lastUs)
        }
        return last
    }

    private static func validStamp(_ value: Substring) -> Bool {
        let parts = value.split(separator: ":")
        return parts.count == 2 && UUID(uuidString: String(parts[0])) != nil && UInt64(parts[1]) != nil
    }

    private func regularFileSize(_ url: URL) throws -> Int? {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let bytes = attributes[.size] as? NSNumber else { throw CocoaError(.fileReadUnknown) }
            return bytes.intValue
        } catch CocoaError.fileNoSuchFile { return nil }
          catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private func opened(_ url: URL) throws -> FileHandle {
        let descriptor = open(url.path, O_RDWR | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), info.st_nlink == 1 else {
            close(descriptor)
            throw CocoaError(.fileReadUnknown)
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private func write(_ records: [String], stream: Stream, batch: Batch, directory: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        guard try files.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        #if os(iOS)
        var local = directory
        if try local.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try local.setResourceValues(values)
        }
        #endif
        let url = directory.appendingPathComponent("MiniCC-\(stream.rawValue).txt")
        let previous = directory.appendingPathComponent("MiniCC-\(stream.rawValue).previous.txt")
        let limit = fileLimit ?? stream.byteLimit
        let size = try regularFileSize(url) ?? 0
        let handle = size == 0 ? nil : try opened(url)
        defer { try? handle?.close() }
        var tail: Tail? = Tail()
        if let handle { tail = try inspect(handle, size: size) }
        if let tail, tail.validBytes < size, let handle {
            try handle.truncate(atOffset: UInt64(tail.validBytes))
            writerStats.repairedBytes += size - tail.validBytes
        }
        let stamp = "\(batch.launch):\(batch.sequence)"
        func payload(_ target: Tail, rotation: String? = nil) -> Data {
            var lines = ["BEGIN stream=\(stream.rawValue) generation=\(target.generation) seq=\(batch.sequence) records=\(records.count)"]
            if let rotation { lines.append(rotation) }
            lines += records
            let first = target.first == "-" ? stamp : target.first
            let firstUs = target.first == "-" ? batch.startUs : target.firstUs
            lines.append("END \(target.generation) \(first) \(stamp) \(target.records + records.count) \(firstUs) \(batch.endUs)")
            return Data((lines.joined(separator: "\n") + "\n").utf8)
        }
        let append = payload(tail ?? Tail())
        if stream == .trace {
            // Pre-261 files may have two 16 MiB generations. Fold the newest
            // complete batches into one atomic file, then use normal appends
            // until the next overflow. Leave headroom for many small batches.
            let olderSize = try regularFileSize(previous) ?? 0
            let currentSize = tail?.validBytes ?? size
            if olderSize > 0 || tail == nil || currentSize > limit - append.count {
                let start = DispatchTime.now().uptimeNanoseconds
                defer { writerStats.rotationUs += (DispatchTime.now().uptimeNanoseconds - start) / 1000 }
                let older = olderSize > 0 ? try opened(previous) : nil
                defer { try? older?.close() }
                let olderValid = try older.flatMap { try inspect($0, size: olderSize)?.validBytes } ?? 0
                let total = olderSize + currentSize
                let marker = "ROTATION retained_bytes=\(total) lost_bytes=\(total) lost_records=unavailable lost_first=- lost_last=- lost_first_us=- lost_last_us=-"
                let reserve = payload(Tail(), rotation: marker).count
                guard reserve <= limit else { throw CocoaError(.fileWriteOutOfSpace) }
                let budget = limit - reserve
                let keep = total <= budget ? total : max(0, budget - limit / 10)

                func suffix(_ file: FileHandle?, _ length: Int, upTo bytes: Int) throws -> Data {
                    guard let file, length > 0, bytes > 0 else { return Data() }
                    // Read at most one quota plus the preceding newline.
                    let offset = max(0, length - bytes - 1)
                    try file.seek(toOffset: UInt64(offset))
                    let data = try file.read(upToCount: length - offset) ?? Data()
                    guard data.count == length - offset else { throw CocoaError(.fileReadUnknown) }
                    if length <= bytes { return data }
                    guard let boundary = data.range(of: Data("\nBEGIN stream=Trace ".utf8)) else { return Data() }
                    return Data(data[(boundary.lowerBound + 1)...])
                }

                let newer = try suffix(handle, tail?.validBytes ?? 0, upTo: keep)
                var output = try suffix(older, olderValid, upTo: newer.count == currentSize ? keep - newer.count : 0)
                output.append(newer)
                let lost = total - output.count
                let rotation = "ROTATION retained_bytes=\(output.count) lost_bytes=\(lost) lost_records=unavailable lost_first=- lost_last=- lost_first_us=- lost_last_us=-"
                output.append(payload(Tail(), rotation: rotation))
                guard output.count <= limit else { throw CocoaError(.fileWriteOutOfSpace) }
                try output.write(to: url, options: .atomic)
                if older != nil { try files.removeItem(at: previous) }
                writerStats.rotations += 1
                writerStats.rotatedBytes += lost
                writerStats.bytes += output.count
                writerStats.writes += 1
                return
            }
        }
        if let tail, let handle, tail.validBytes > 0 {
            let data = append
            if tail.validBytes <= limit - data.count {
                try handle.seek(toOffset: UInt64(tail.validBytes))
                do { try handle.write(contentsOf: data) }
                catch {
                    try? handle.truncate(atOffset: UInt64(tail.validBytes))
                    throw error
                }
                writerStats.bytes += data.count
                writerStats.writes += 1
                return
            }
        }
        let rotate = size > 0 && (tail == nil || (tail?.validBytes ?? 0) > 0)
        if rotate {
            let start = DispatchTime.now().uptimeNanoseconds
            defer { writerStats.rotationUs += (DispatchTime.now().uptimeNanoseconds - start) / 1000 }
            let lost = try regularFileSize(previous) ?? 0
            var prior: Tail?
            if lost > 0 {
                let old = try opened(previous)
                defer { try? old.close() }
                prior = try inspect(old, size: lost)
            }
            let kept = tail?.validBytes ?? size
            let discardCurrent = kept > limit
            let data = payload(Tail(), rotation: "ROTATION retained_bytes=\(discardCurrent ? 0 : kept) lost_bytes=\(lost + (discardCurrent ? kept : 0)) lost_records=\(prior.map { String($0.records) } ?? (lost == 0 ? "0" : "unavailable")) lost_first=\(prior?.first ?? "-") lost_last=\(prior?.last ?? "-") lost_first_us=\(prior.map { String($0.firstUs) } ?? "-") lost_last_us=\(prior.map { String($0.lastUs) } ?? "-")")
            guard data.count <= limit else { throw CocoaError(.fileWriteOutOfSpace) }
            if discardCurrent {
                // Externally oversized files do not become a new retained generation.
                throw CocoaError(.fileWriteOutOfSpace)
            }
            guard rename(url.path, previous.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            writerStats.rotations += 1
            writerStats.rotatedBytes += lost
            // If creation fails, the complete previous generation remains available.
            try data.write(to: url, options: .atomic)
            writerStats.bytes += data.count
        } else {
            let data = append
            guard data.count <= limit else { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
            writerStats.bytes += data.count
        }
        writerStats.writes += 1
    }
}
