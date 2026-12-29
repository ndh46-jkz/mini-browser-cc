import AVFoundation
import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import MiniBrowserCC

final class MediaRuntimeTests: XCTestCase {
    private let fixture = "http://127.0.0.1:8765"

    @MainActor
    func testMountedDiscoveryAndStaleConfirmation() async throws {
        let harness = try Harness(page: fixture + "/page")
        defer { harness.close() }
        let view = harness.view
        let controller = harness.controller
        try await openReadyWorkspace(harness, path: "/page")

        controller.scanMedia(detailed: true)
        try await waitFor("Get Video completion") { controller.mediaStatus != .searching }
        XCTAssertTrue(controller.detectedMediaURLs.contains { $0.contains("flower.mp4?") })
        XCTAssertTrue(controller.detectedMediaURLs.contains { $0.contains("/fixture.m3u8") })
        let workspace = try XCTUnwrap(harness.presentation.workspace)
        let reader = harness.reader(for: workspace)
        let ticket = CCCLBLifecycle.Ticket(workspace: workspace.id)
        defer { reader.discardDiscovery(ticket: ticket) }
        let list: CCCLBSourceList = try await withCheckedThrowingContinuation { continuation in
            reader.discover(ticket: ticket, authority: { true }) { continuation.resume(with: $0) }
        }
        let video = try XCTUnwrap(list.rows.first, "Initial discovery must produce a candidate before navigation")
        _ = try await view.evaluateJavaScript("history.pushState({}, '', '#changed')")
        let result: Result<CCCLBInput, CCCLBStop> = await withCheckedContinuation { continuation in
            reader.confirm(ticket: ticket, candidate: video, preset: .twelve, authority: { true }) {
                continuation.resume(returning: $0)
            }
        }
        guard case .failure(.staleSource) = result else { return XCTFail("Obsolete source was accepted") }
        try await waitFor("Get Video invalidation after pushState") {
            controller.detectedMediaURLs.isEmpty && controller.mediaStatus == .stale
        }
    }

    @MainActor
    func testDirectMediaAndProjectionRecovery() async throws {
        for query in ["", "?fixture=one%2Ftwo#t=0"] {
            let harness = try Harness(page: fixture + "/flower.mp4" + query)
            defer { harness.close() }
            try await waitFor("mounted direct media URL") {
                harness.view.url?.path == "/flower.mp4" && harness.view.window === harness.window
            }
            // Force the same late-projection state that can occur between WK URL
            // KVO and BrowserStore synchronization. Keep WebKit ownership intact.
            XCTAssertTrue(harness.store.updateMetadata(tabID: harness.tab, url: fixture + "/old", title: "Projection fixture"))
            harness.openWorkspace()
            XCTAssertNotNil(harness.presentation.workspace?.source?.identity)
            let workspace = try XCTUnwrap(harness.presentation.workspace)
            let reader = harness.reader(for: workspace)
            let ticket = CCCLBLifecycle.Ticket(workspace: workspace.id)
            defer { reader.discardDiscovery(ticket: ticket) }
            let currentURL = try XCTUnwrap(harness.view.url?.absoluteString)
            let list: CCCLBSourceList = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) {
                    harness.store.updateMetadata(tabID: harness.tab, url: currentURL, title: "")
                }
                reader.discover(ticket: ticket, authority: { true }) { continuation.resume(with: $0) }
            }
            let row = try XCTUnwrap(list.rows.first { $0.kind == "MP4" })
            let input: CCCLBInput = try await withCheckedThrowingContinuation { continuation in
                reader.confirm(ticket: ticket, candidate: row, preset: .twelve, authority: { true }) {
                    continuation.resume(with: $0)
                }
            }
            XCTAssertEqual(input.mediaURL, currentURL)
            XCTAssertFalse(input.allowsSavingPage)
            let state = harness.store.dataSummary()
            XCTAssertEqual(state.resources + state.assets + state.reservations, 0)
        }
    }

    @MainActor
    func testAuthorizedFrameAndHTTP204() async throws {
        let recorder = FrameRecorder()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let world = WKContentWorld.world(name: "MiniCC.MediaRuntimeFixture")
        config.userContentController.add(recorder, contentWorld: world, name: "fixtureFrame")
        config.userContentController.addUserScript(.init(
            source: "if (window !== window.top && location.pathname === '/player-frame') window.webkit.messageHandlers.fixtureFrame.postMessage(true);",
            injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: world))
        let harness = try Harness(page: fixture + "/embedded", config: config)
        defer {
            config.userContentController.removeScriptMessageHandler(forName: "fixtureFrame", contentWorld: world)
            harness.close()
        }
        try await waitFor { harness.view.url?.path == "/embedded" && recorder.frame != nil }
        harness.openWorkspace()
        try await waitFor { harness.current()?.document != nil }
        let workspace = try XCTUnwrap(harness.presentation.workspace)
        let reader = harness.reader(for: workspace, frame: recorder.frame)
        let ticket = CCCLBLifecycle.Ticket(workspace: workspace.id)
        defer { reader.discardDiscovery(ticket: ticket) }
        let list: CCCLBSourceList = try await withCheckedThrowingContinuation { continuation in
            reader.discover(ticket: ticket, authority: { true }) { continuation.resume(with: $0) }
        }
        let row = try XCTUnwrap(list.rows.first)
        let input: CCCLBInput = try await withCheckedThrowingContinuation { continuation in
            reader.confirm(ticket: ticket, candidate: row, preset: .twelve, authority: { true }) {
                continuation.resume(with: $0)
            }
        }
        XCTAssertEqual(input.mediaURL, "http://localhost:8765/flower.mp4?frame=a%2Fb")
        XCTAssertEqual(input.sourcePage.rawValue, fixture + "/embedded")

        _ = harness.coordinator.load(URLRequest(url: URL(string: fixture + "/empty.mp4")!), in: harness.view)
        try await waitFor { harness.controller.lastHTTPStatus == 204 }
        XCTAssertNil(harness.coordinator.directMediaType(in: harness.view))
    }

    @MainActor
    private final class FrameRecorder: NSObject, WKScriptMessageHandler {
        var frame: WKFrameInfo?

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if !message.frameInfo.isMainFrame { frame = message.frameInfo }
        }
    }

    @MainActor
    func testControllerPreviewAndDataLease() async throws {
        let harness = try Harness(page: fixture + "/page")
        defer { harness.close() }
        try await openReadyWorkspace(harness, path: "/page")
        try await waitFor("application active for CCCLB start") { UIApplication.shared.applicationState == .active }
        let workspace = try XCTUnwrap(harness.presentation.workspace)
        let controller = CCCLBController(workspace: workspace, source: harness.reader(for: workspace),
                                         store: harness.store,
                                         workspaceIsCurrent: { harness.presentation.workspace?.id == workspace.id })
        let host = try XCTUnwrap(harness.window.rootViewController?.view)
        let player = UIView(frame: CGRect(x: 0, y: 0, width: host.bounds.width, height: 200))
        host.addSubview(player)
        controller.appear()
        defer { controller.disappeared() }
        controller.start()
        try await waitForPhase(.selecting, from: controller, stage: "initial CCCLB selection")
        let candidate = try XCTUnwrap(controller.candidates?.rows.first { $0.kind == "MP4" })
        controller.confirm(candidate: candidate.index, preset: .twelve)
        try await waitForPhase(.loading, from: controller, stage: "confirmation to worker loading")
        try await waitFor("worker container mounted") { player.window === harness.window }
        controller.mountWorker(in: player)
        XCTAssertFalse(player.subviews.isEmpty, "Loading phase must mount the worker")
        try await waitForPhase(.previewReady, from: controller, stage: "worker capture and cleanup to preview", seconds: 45)
        XCTAssertNotNil(controller.preview)
        XCTAssertTrue(player.subviews.isEmpty)
        let data = harness.store.dataSummary()
        XCTAssertEqual(data.resources + data.assets + data.reservations, 0)
        XCTAssertTrue(harness.store.acquireCCCLBDataLease())
        harness.store.releaseCCCLBDataLease()
    }

    @MainActor
    func testWorkerPublicMP4NativeHLSCORSAndCancel() async throws {
        for (path, kind) in [("/flower.mp4", "MP4"), ("/flower.mp4?fixture=a%2Fb", "MP4"),
                             ("/fixture.m3u8?fixture=1", "HLS")] {
            let run = try await capture(path: path, kind: kind)
            XCTAssertTrue(run.initialized && run.sample?.verifiedFrame == true)
            XCTAssertTrue(run.result, "Expected a validated contact sheet")
        }
        let alternate = try await capture(path: "/fallback.m3u8?case=\(UUID().uuidString)", kind: "HLS")
        XCTAssertTrue(alternate.hlsFallback, "The worker must fall back after the fixture's first manifest request fails")
        XCTAssertTrue(alternate.result && alternate.sample?.verifiedFrame == true, "Bundled hls.js must load and decode actual HLS")
        let deniedHLS = try await capture(path: "/denied.m3u8", kind: "HLS")
        XCTAssertFalse(deniedHLS.result)
        XCTAssertNotNil(deniedHLS.failure, "Cross-origin HLS still requires CORS")
        let denied = try await capture(path: "/denied.mp4", kind: "MP4")
        XCTAssertTrue(denied.initialized)
        XCTAssertEqual(denied.failure, .mediaLoad)
        XCTAssertGreaterThan(denied.sample?.mediaError ?? 0, 0)
        let canceled = try await capture(path: "/flower.mp4", kind: "MP4", cancel: true)
        XCTAssertTrue(canceled.initialized)
        XCTAssertFalse(canceled.result)
        XCTAssertNil(canceled.failure)
    }

    // Controlled experiment only. The candidate app does not use AVFoundation
    // for network capture or substitute it when the server denies access.
    func testAVFoundationLocalMP4Feasibility() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 8
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.data(from: URL(string: fixture + "/flower.mp4")!)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertLessThan(bytes.count, 2_000_000)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let asset = AVURLAsset(url: file)
        let protected = try await asset.load(.hasProtectedContent)
        let seconds = try await asset.load(.duration).seconds
        XCTAssertFalse(protected)
        XCTAssertTrue(seconds.isFinite && seconds > 0)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        defer { generator.cancelAllCGImageGeneration() }
        for index in 0..<12 {
            let target = seconds * (0.05 + 0.93 * Double(index) / 11)
            let frame = try await generator.image(at: CMTime(seconds: target, preferredTimescale: 600))
            XCTAssertLessThanOrEqual(max(frame.image.width, frame.image.height), 640)
            XCTAssertLessThanOrEqual(abs(frame.actualTime.seconds - target), 0.30)
        }
    }

    @MainActor
    func testToolbarFirstNativePresentationAndReopen() async throws {
        let window = try Harness.makeWindow()
        defer { window.isHidden = true }
        let model = ToolbarSheetFixtureModel()
        window.rootViewController = UIHostingController(rootView: ToolbarSheetFixture(model: model))

        for kind in [ToolbarSheetItem.Kind.tabs, .settings, .tabs, .settings] {
            let item = ToolbarSheetItem(kind: kind)
            model.presentation.present(item)
            try await waitFor { model.visibleID == item.id }
            XCTAssertNotNil(window.rootViewController?.presentedViewController)
            model.dismissAction?()
            try await waitFor { model.dismissedID == item.id && !model.presentation.isActive }
        }
    }

    @MainActor
    func testVaultImageKeepsDecodedThumbnailAndDetail() async throws {
        let window = try Harness.makeWindow()
        defer { window.isHidden = true }
        let size = CGSize(width: 32, height: 16)
        let jpeg = UIGraphicsImageRenderer(size: size).jpegData(withCompressionQuality: 0.6) { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let capture = VaultCapture(id: UUID(), source: ExactResourceURL("https://fixture.example/page"),
                                   created: Date(), preset: 12, validFrames: 12, width: 32, height: 16,
                                   bytes: jpeg.count, checksum: Data(repeating: 0, count: 32))
        let rawID = Data("{\"rawValue\":\"\(UUID().uuidString)\"}".utf8)
        let id = try JSONDecoder().decode(ResourceID.self, from: rawID)
        let asset = VaultAsset(resourceID: id, capture: capture)
        let tally = VaultReadTally()
        let host = UIHostingController(rootView: VaultImageFixture(asset: asset, jpeg: jpeg, tally: tally))
        window.rootViewController = host
        try await waitFor { tally.reads >= 2 }
        try await Task.sleep(nanoseconds: 30_000_000_000)
        XCTAssertEqual(tally.reads, 2, "Changing progress to image must not relaunch the read/decode task")
    }

    @MainActor
    private final class ToolbarSheetFixtureModel: ObservableObject {
        @Published var presentation = ToolbarSheetPresentation()
        var visibleID: UUID?
        var dismissedID: UUID?
        var dismissAction: (() -> Void)?
    }

    private struct ToolbarSheetFixture: View {
        @ObservedObject var model: ToolbarSheetFixtureModel

        var body: some View {
            Color.clear.sheet(item: Binding(get: { model.presentation.item }, set: { item in
                if item == nil { model.presentation.dismiss() }
            }), onDismiss: {
                model.dismissedID = model.presentation.finishDismissal()?.id
                model.dismissAction = nil
            }) { item in
                ToolbarSheetMarker(item: item, model: model)
            }
        }
    }

    private struct ToolbarSheetMarker: View {
        @Environment(\.dismiss) private var dismiss
        let item: ToolbarSheetItem
        let model: ToolbarSheetFixtureModel

        var body: some View {
            Text(item.id.uuidString).onAppear {
                model.visibleID = item.id
                model.dismissAction = { dismiss() }
            }
        }
    }

    @MainActor
    private final class VaultReadTally {
        var reads = 0
    }

    private struct VaultImageFixture: View {
        let asset: VaultAsset
        let jpeg: Data
        let tally: VaultReadTally

        var body: some View {
            VStack {
                image(at: 192)
                image(at: 4096)
            }
        }

        private func image(at dimension: Int) -> some View {
            VaultImage(asset: asset, maxDimension: dimension) { _ in
                await MainActor.run { tally.reads += 1 }
                return jpeg
            }
            .frame(width: 100, height: 70)
        }
    }

    private struct CaptureRun {
        var initialized = false
        var hlsFallback = false
        var sample: CCCLBRuntimeEvidence?
        var result = false
        var failure: CCCLBStop?
        var done = false
    }

    @MainActor
    private func capture(path: String, kind: String, cancel: Bool = false) async throws -> CaptureRun {
        let window = try Harness.makeWindow()
        defer { window.isHidden = true }
        let view = try XCTUnwrap(window.rootViewController?.view)
        var run = CaptureRun()
        let worker = CCCLBWorker(id: UUID(), url: fixture + path, kind: kind,
                                 sourcePage: ExactResourceURL(fixture + "/page"),
                                 preset: .twelve, deadline: ProcessInfo.processInfo.systemUptime + 45) { worker, event in
            switch event {
            case .initialized: run.initialized = true
            case .hlsFallback: run.hlsFallback = true
            case .runtime(let sample): run.sample = sample
            case .capture where cancel: worker.stop { run.done = true }
            case .result(let report, let jpeg):
                run.result = report.isUsable(for: .twelve) && CCCLBImage.decode(jpeg) != nil
                worker.stop { run.done = true }
            case .failure(let reason):
                run.failure = reason
                worker.stop { run.done = true }
            default: break
            }
        }
        defer { if !run.done { worker.stop {} } }
        worker.mount(in: view)
        try await waitFor(seconds: 50) { run.done }
        XCTAssertTrue(view.subviews.isEmpty)
        return run
    }

    @MainActor
    private func openReadyWorkspace(_ harness: Harness, path: String) async throws {
        // Watch before waiting, then hand the same observation to the actual
        // workspace after the committed view and BrowserStore agree.
        let stop = try XCTUnwrap(harness.coordinator.watchToolSource(in: harness.view))
        var handedOff = false
        defer { if !handedOff { stop() } }
        try await waitFor("mounted, committed document and settled store projection") {
            harness.view.url?.path == path && harness.view.window === harness.window &&
                !harness.view.isLoading && harness.current()?.document != nil
        }
        let source = try XCTUnwrap(harness.current())
        harness.presentation.open(source: source, stopSourceWatch: stop)
        handedOff = true
        XCTAssertEqual(harness.presentation.workspace?.validatedSource(against: harness.current()), source)
    }

    @MainActor
    private func waitForPhase(_ phase: CCCLBLifecycle.Phase, from controller: CCCLBController,
                              stage: String, seconds: Double = 10) async throws {
        try await waitFor(stage, seconds: seconds, state: { String(describing: controller.phase) }) {
            if case .stopped = controller.phase { return true }
            return controller.phase == phase
        }
        guard controller.phase == phase else {
            throw NSError(domain: "MediaRuntimeFixturePhase", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "\(stage): \(controller.phase)"])
        }
    }

    @MainActor
    private func waitFor(_ stage: String = "fixture condition", seconds: Double = 10,
                         state: () -> String = { "" }, _ condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !condition(), ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard condition() else {
            throw NSError(domain: "MediaRuntimeFixtureTimeout", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Timed out at \(stage). \(state())"])
        }
    }

    @MainActor
    private final class Harness {
        let window: UIWindow
        let view: WKWebView
        let controller = WebController()
        let store: BrowserStore
        let coordinator: TabWebCoordinator
        let bridge: BridgeManager
        let tab: TabID
        let directory: URL
        let presentation = PersonalToolsPresentation()
        private weak var previousKeyWindow: UIWindow?

        static func makeWindow() throws -> UIWindow {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIViewController()
            window.makeKeyAndVisible()
            return window
        }

        convenience init(page: String) throws {
            try self.init(page: page, config: WKWebViewConfiguration())
        }

        init(page: String, config: WKWebViewConfiguration) throws {
            view = WKWebView(frame: .zero, configuration: config)
            let previous = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
            window = try Self.makeWindow()
            previousKeyWindow = previous
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let browserStore = BrowserStore(documents: directory)
            store = browserStore
            let item = BrowserTab(urlString: page, title: "")
            tab = item.id
            browserStore.replaceTabs([item])
            browserStore.selectTab(item.id)
            try Self.seedDurableSnapshot(browserStore, tab: item, directory: directory)
            bridge = BridgeManager(tabID: item.id)
            coordinator = TabWebCoordinator(tab: item, bridge: bridge, controller: controller,
                    onPageChange: { id, url, title in _ = browserStore.updateMetadata(tabID: id, url: url, title: title) },
                    onOpenInGroup: { _, _, _ in }, onOpenOutside: { _, _ in }, onOpenDuplicate: { _, _ in },
                    onShareFile: { _ in }, onBlockPopup: { _ in })
            controller.isSelected = { browserStore.presentedTabID == $0 }
            let host = try XCTUnwrap(window.rootViewController?.view)
            view.frame = host.bounds
            host.addSubview(view)
            coordinator.attachObservers(to: view)
            view.navigationDelegate = coordinator
            controller.attachIfNeeded(webView: view, tabID: item.id, mode: .light)
            _ = coordinator.load(URLRequest(url: URL(string: page)!), in: view)
        }

        private static func seedDurableSnapshot(_ store: BrowserStore, tab: BrowserTab, directory: URL) throws {
            let main = directory.appendingPathComponent("minibrowser_state.json")
            let backup = main.appendingPathExtension("bak")
            store.flushSaveState()
            guard !store.recoveryRequired, !store.saveFailed else {
                throw NSError(domain: "MediaRuntimeFixtureInitialSave", code: 1)
            }
            let initial = try Data(contentsOf: main)
            XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path), "A clean first save has no preimage")
            XCTAssertTrue(store.updateMetadata(tabID: tab.id, url: tab.urlString, title: "Media fixture"))
            store.flushSaveState()
            XCTAssertFalse(store.saveFailed)
            XCTAssertNotEqual(try Data(contentsOf: main), initial)
            XCTAssertEqual(try Data(contentsOf: backup), initial, "Rotation must preserve the first durable snapshot")
        }

        func openWorkspace() {
            presentation.workspace = nil
            let stop = coordinator.watchToolSource(in: view)
            presentation.open(source: current(), stopSourceWatch: stop)
        }

        func current() -> PersonalToolsWorkspace.Source? {
            let stamp = coordinator.toolDocument(in: view)
            return store.personalToolsSource(tabID: tab, livePageURL: view.url?.absoluteString,
                                             documentEpoch: stamp?.epoch, webLocationRevision: stamp?.location,
                                             selectionRevision: controller.selectionEpoch,
                                             directMediaType: stamp?.mediaType,
                                             webReadiness: stamp?.ready == true ? .ready : .navigation)
        }

        func reader(for workspace: PersonalToolsWorkspace, frame: WKFrameInfo? = nil) -> CCCLBSourceReader {
            CCCLBSourceReader(workspace: workspace, presentation: presentation, currentSource: { self.current() },
                              blockedPatterns: { [] }, mountedView: { $0 == self.tab ? self.view : nil },
                              mediaFrame: { _, view in frame?.webView === view ? frame : nil })
        }

        func close() {
            presentation.workspace = nil
            controller.detach()
            coordinator.invalidateObservers()
            view.navigationDelegate = nil
            view.stopLoading()
            view.removeFromSuperview()
            window.isHidden = true
            previousKeyWindow?.makeKey()
            store.flushSaveState()
            XCTAssertFalse(store.saveFailed, "The final durable save must not fail during fixture teardown")
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
