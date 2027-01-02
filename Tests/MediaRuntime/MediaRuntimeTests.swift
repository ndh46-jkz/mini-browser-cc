import AVFoundation
import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import MiniBrowserCC

final class MediaRuntimeTests: XCTestCase {
    func testRangeHeadersBeforeAcceptingBody() throws {
        let url = try XCTUnwrap(URL(string: "https://fixture.example/video.mp4"))
        func check(_ status: Int, _ range: String, _ tag: String = "v1", _ encoding: String = "identity") throws -> Int64? {
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: [
                "Content-Range": range, "Content-Length": "2", "ETag": tag, "Content-Encoding": encoding
            ]))
            return FrameRanges.validatedSize(response, start: 0, end: 1, total: 200, validator: "v1")
        }
        XCTAssertEqual(try check(206, "bytes 0-1/200"), 200)
        for code in [200, 403, 410, 416] { XCTAssertNil(try check(code, "bytes 0-1/200")) }
        for value in ["", "bytes 1-2/200", "bytes 0-1/201", "bytes 0-1/*"] { XCTAssertNil(try check(206, value)) }
        XCTAssertNil(try check(206, "bytes 0-1/200", "v2"))
        XCTAssertNil(try check(206, "bytes 0-1/200", "v1", "gzip"))
    }

    private let fixture = "http://127.0.0.1:8765"

    // Mount the real VaultView below a hub destination and drive the same
    // selection bindings as the grid. The UI tests still need physical taps.
    @MainActor
    private func exerciseVault(_ store: BrowserStore, row: BrowserStore.Shelf,
                               eraseURL: BrowserStore.Shelf? = nil) async throws {
        let window = try Harness.makeWindow()
        defer { window.isHidden = true }
        let route = VaultRoute()
        let host = UIHostingController(rootView: VaultFixture(store: store, route: route))
        window.rootViewController = host
        func shows(_ title: String, in view: UIView) -> Bool {
            if let bar = view as? UINavigationBar, bar.topItem?.title == title { return true }
            return view.subviews.contains { shows(title, in: $0) }
        }
        try await waitFor("Kho mounted") { shows("Kho", in: window) }
        if let eraseURL {
            XCTAssertTrue(eraseURL.ids.isEmpty)
            route.detailID = eraseURL.id
            try await waitFor("URL-only detail") { shows("Chi tiết", in: window) }
            let deletion: Result<Void, VaultError> = await withCheckedContinuation { continuation in
                store.changeShelf(eraseURL, .erase) { continuation.resume(returning: $0) }
            }
            try deletion.get()
            VaultJobs.shared.revision += 1
            try await waitFor("return to Kho after commit") {
                route.detailID == nil && shows("Kho", in: window)
            }
            XCTAssertEqual(store.shelves().first(where: { $0.id == row.id }), row)
            XCTAssertNil(store.shelves().first(where: { $0.id == eraseURL.id }))
        }
        route.detailID = row.id
        try await waitFor("resource detail") { shows("Chi tiết", in: window) }
        var selections = [(VaultRoute.Viewer, String)]()
        if let photo = row.media.first(where: { !$0.video }) { selections.append((.media(photo), "Ảnh")) }
        if let video = row.media.first(where: { $0.video }) { selections.append((.media(video), "Video")) }
        if let grid = row.grids.first { selections.append((.grid(grid), "Lưới CCCLB")) }
        XCTAssertFalse(selections.isEmpty)
        for (selection, title) in selections {
            route.viewer = selection
            try await waitFor("Viewer " + title) {
                guard let sheet = host.presentedViewController, !sheet.isBeingPresented else { return false }
                return shows(title, in: sheet.view)
            }
            VaultJobs.shared.revision += 1
            try await Task.sleep(nanoseconds: 300_000_000)
            XCTAssertEqual(route.detailID, row.id)
            XCTAssertEqual(route.viewer?.id, selection.id)
            XCTAssertNotNil(host.presentedViewController)
            route.viewer = nil
            try await waitFor("back to resource") { host.presentedViewController == nil }
        }
        route.close()
        try await waitFor("back to Kho") { shows("Kho", in: window) }
    }

    private struct VaultFixture: View {
        let store: BrowserStore
        let route: VaultRoute
        @State private var open = false
        var body: some View {
            NavigationStack {
                Text("Media")
                    .navigationDestination(isPresented: $open) {
                        VaultView(store: store, page: { nil }, vaultDiscovery: WebController(),
                                  openSource: { _ in }, route: route)
                    }
                    .onAppear { open = true }
            }
        }
    }

    @MainActor
    func testVaultLocalMediaRoundTrip() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let store = BrowserStore(documents: folder)
        let tab = store.openNewTab(urlString: "https://fixture.example/watch")
        store.flushSaveState()
        let row = try XCTUnwrap(store.newShelf(for: tab.id, url: tab.exactResourceURL))
        let engine = VaultEngine(folder: folder, row: row) { _,_ in }
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200))
        let bytes = renderer.pngData { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 150, height: 200))
        }
        let file = engine.path("png")
        try bytes.write(to: file)
        let photo = try engine.image(file)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(photo.0.format, .png)
        XCTAssertNil(photo.0.locator)
        let independent = try AlbumCodec.compress(file)
        XCTAssertTrue(independent.starts(with: [0x89,0x50,0x4e,0x47]))
        XCTAssertNotNil(UIImage(data: independent))
        XCTAssertEqual(VaultEngine.budget(1200), 35_000_000)
        XCTAssertEqual(VaultEngine.budget(8), 1_000_000)
        XCTAssertNotNil(UIImage(contentsOfFile: photo.1.path))
        XCTAssertThrowsError(try VaultEngine.video(file))
        let broken = engine.path("png")
        try Data("bad".utf8).write(to: broken)
        let rejecting = BrowserStore(documents: folder, beforeVaultEncoding: { throw VaultError.catalog })
        let producer = VaultJobs(support: folder)
        producer.start(.files([file, broken, file]), row: row, store: rejecting)
        try await waitFor("mixed batch retained") { !producer.running }
        let batch = try XCTUnwrap(producer.pending)
        XCTAssertEqual(batch.items.count, 2)
        XCTAssertEqual(batch.skipped, [2])
        XCTAssertTrue(rejecting.shelves().isEmpty)
        let retry = VaultJobs(support: folder)
        XCTAssertEqual(retry.pending?.items, batch.items)
        retry.retry(store: store, owner: nil)
        try await waitFor("commit only") { !retry.running }
        XCTAssertEqual(store.shelves().first?.media, batch.items)
        XCTAssertFalse(retry.occupied)
        // Lost acknowledgement after durable catalog write. Only the
        // installed files are authoritative, not the old staging links.
        let pendingFolder = folder.appendingPathComponent("MiniCC-PendingMedia")
        try fm.createDirectory(at: pendingFolder, withIntermediateDirectories: false)
        try batch.persist(in: pendingFolder)
        let lostAck = VaultJobs(support: folder)
        lostAck.reconcile(store: store)
        try await waitFor("acknowledged after readback") { !lostAck.running }
        XCTAssertFalse(lostAck.occupied)
        XCTAssertEqual(store.shelves().first?.media, batch.items)
        let (download, _) = try await URLSession.shared.download(from: URL(string: fixture + "/flower.mp4")!)
        let movie = engine.path("mp4")
        try fm.moveItem(at: download, to: movie)
        let asset = try VaultEngine.video(movie)
        let seconds = asset.duration.seconds
        let item = VaultMedia(id: UUID(), resourceID: row.id, source: row.url, locator: nil, created: Date(),
                              format: .mp4, bytes: try VaultEngine.size(movie),
                              checksum: DataBackup.digest(try Data(contentsOf: movie)),
                              duration: seconds, originalBytes: try VaultEngine.size(movie), parent: nil)
        let ranges = [ClipInterval(start: 0, end: seconds / 4), ClipInterval(start: seconds / 2, end: seconds)]
        var refused = engine
        var attempted = [String]()
        refused.makeSession = { _, preset in attempted.append(preset); return nil }
        do {
            _ = try await refused.edit(movie, item: item, ranges: ranges, remove: false, split: false,
                                       high: false, compress: false)
            XCTFail("Passthrough unavailable must not encode")
        } catch MediaIssue.passthrough {}
        XCTAssertEqual(attempted, [AVAssetExportPresetPassthrough])
        XCTAssertEqual(DataBackup.digest(try Data(contentsOf: movie)), item.checksum)
        for split in [true, false] {
            let outputs = try await engine.edit(movie, item: item, ranges: ranges, remove: false, split: split,
                                                high: false, compress: !split)
            XCTAssertEqual(outputs.count, split ? 2 : 1)
            for (metadata, path) in outputs {
                let result = try VaultEngine.video(path)
                XCTAssertEqual(result.tracks(withMediaType: .audio).count, asset.tracks(withMediaType: .audio).count)
                XCTAssertEqual(metadata.parent, item.id)
            }
        }
        XCTAssertEqual(DataBackup.digest(try Data(contentsOf: movie)), item.checksum)
        do {
            _ = try await engine.download("https://example.invalid/list.m3u8", video: true, original: false, patterns: [])
            XCTFail("HLS must never be treated as a movie file")
        } catch MediaIssue.source {}

        let saved = try XCTUnwrap(store.shelves().first)
        let addition: Result<Void, VaultError> = await withCheckedContinuation { continuation in
            store.changeShelf(saved, .add([(item, movie)], replacing: nil)) { continuation.resume(returning: $0) }
        }
        try addition.get()
        let mediaRow = try XCTUnwrap(store.shelves().first)
        XCTAssertTrue(mediaRow.ids.contains(item.id))
        let plain = store.openNewTab(urlString: "https://fixture.example/url-only")
        store.flushSaveState()
        let intent = try XCTUnwrap(store.resourceSaveIntent(for: plain.id))
        let ref: ResourceReference = try await withCheckedThrowingContinuation { continuation in
            store.saveResource(intent) { continuation.resume(with: $0) }
        }
        let urlOnly = try XCTUnwrap(store.shelves().first(where: { $0.id == ref.id }))
        try await exerciseVault(store, row: mediaRow, eraseURL: urlOnly)
        XCTAssertNotNil(store.tab(withID: plain.id))
    }

    @MainActor
    func testMountedDiscoveryAndStaleConfirmation() async throws {
        let harness = try Harness(page: fixture + "/page")
        defer { harness.close() }
        let view = harness.view
        let controller = harness.controller
        try await openReadyWorkspace(harness, path: "/page")

        let initial = try XCTUnwrap(harness.current())
        let second = try XCTUnwrap(harness.coordinator.watchToolSource(in: view))
        XCTAssertTrue(initial.matches(harness.current()))
        second()
        second()
        XCTAssertTrue(initial.matches(harness.current()))
        let context = await MediaDiscovery.access(in: view, page: try XCTUnwrap(view.url), patterns: [])
        let actual = try await view.evaluateJavaScript("navigator.userAgent") as? String
        XCTAssertFalse(actual?.isEmpty ?? true)
        XCTAssertEqual(context.request(URL(string: "https://fixture.invalid/")!)?.value(forHTTPHeaderField: "User-Agent"), actual)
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
            let stop = try XCTUnwrap(harness.coordinator.watchToolSource(in: harness.view))
            var handedOff = false
            defer { if !handedOff { stop() } }
            try await waitFor("committed or handed-off direct media", state: { harness.sourceState() }) {
                harness.view.url?.path == "/flower.mp4" && harness.view.window === harness.window &&
                    harness.current()?.document != nil
            }
            let ready = try XCTUnwrap(harness.current())
            let currentURL = ready.pageURL.rawValue
            // Isolate a projected-URL lag from a still-changing WK navigation.
            XCTAssertTrue(harness.store.updateMetadata(tabID: harness.tab, url: fixture + "/old", title: "Projection fixture"))
            let pending = try XCTUnwrap(harness.current())
            XCTAssertEqual(pending.readiness, .projection, harness.sourceState(relativeTo: ready))
            harness.presentation.open(source: pending, stopSourceWatch: stop)
            handedOff = true
            let workspace = try XCTUnwrap(harness.presentation.workspace)
            var transitions = [harness.sourceState(relativeTo: pending)]
            let reader = harness.reader(for: workspace, onRead: {
                if transitions.count < 12 { transitions.append(harness.sourceState(relativeTo: pending)) }
            })
            let ticket = CCCLBLifecycle.Ticket(workspace: workspace.id)
            defer { reader.discardDiscovery(ticket: ticket) }
            let result: Result<CCCLBSourceList, CCCLBStop> = await withCheckedContinuation { continuation in
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) {
                    harness.store.updateMetadata(tabID: harness.tab, url: currentURL, title: "")
                }
                reader.discover(ticket: ticket, authority: { true }) { continuation.resume(returning: $0) }
            }
            guard case .success(let list) = result else {
                return XCTFail("Direct media discovery: \(result); identity: \(transitions.joined(separator: " → "))")
            }
            let row = try XCTUnwrap(list.rows.first { $0.kind == "MP4" })
            let input: CCCLBInput = try await withCheckedThrowingContinuation { continuation in
                reader.confirm(ticket: ticket, candidate: row, preset: .twelve, authority: { true }) {
                    continuation.resume(with: $0)
                }
            }
            XCTAssertEqual(input.mediaURL, currentURL)
            XCTAssertTrue(input.allowsSavingPage)
            XCTAssertEqual(input.sourcePage.rawValue, input.mediaURL)
            let state = harness.store.dataSummary()
            XCTAssertEqual(state.resources + state.assets + state.reservations, 0)
            if !query.isEmpty {
                // Reload the exact URL. Equal URL bytes must not revive an old navigation.
                _ = harness.coordinator.load(URLRequest(url: try XCTUnwrap(URL(string: currentURL))), in: harness.view)
                try await waitFor("replacement direct-media navigation", state: { harness.sourceState(relativeTo: pending) }) {
                    guard let current = harness.current(), let identity = current.document else { return false }
                    return identity.webPageEpoch != ready.document?.webPageEpoch
                }
                if case .stale = workspace.resolve(against: harness.current()) {} else {
                    XCTFail("The original workspace accepted a new navigation at the same URL")
                }
                let stale: Result<CCCLBInput, CCCLBStop> = await withCheckedContinuation { continuation in
                    reader.confirm(ticket: ticket, candidate: row, preset: .twelve, authority: { true }) {
                        continuation.resume(returning: $0)
                    }
                }
                guard case .failure(.staleSource) = stale else { return XCTFail("Stale direct locator was accepted") }
            }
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
        XCTAssertEqual(input.playbackDocument, "http://localhost:8765/player-frame")
        XCTAssertTrue(row.embedded)
        XCTAssertTrue(list.rows.contains { !$0.embedded && $0.kind == "MP4" })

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
        let parked = UIView(frame: player.frame)
        host.addSubview(parked)
        controller.parking = parked
        controller.disappeared()
        XCTAssertTrue(player.subviews.isEmpty)
        XCTAssertFalse(parked.subviews.isEmpty)
        try await waitForPhase(.previewReady, from: controller, stage: "worker capture and cleanup to preview", seconds: 45)
        XCTAssertNotNil(controller.preview)
        XCTAssertTrue(parked.subviews.isEmpty)
        controller.appear()
        XCTAssertTrue(player.subviews.isEmpty)
        let previousID = try XCTUnwrap(controller.run?.id)
        controller.mode = .control
        controller.retry(preset: .twelve)
        try await waitForPhase(.loading, from: controller, stage: "same locator, fresh ticket")
        XCTAssertEqual(controller.run?.locator, "equal")
        XCTAssertEqual(controller.run?.parent, previousID)
        XCTAssertNotEqual(controller.run?.id, previousID)
        controller.cancel()
        try await waitForPhase(.previewReady, from: controller, stage: "restore original after cancelling replay")
        XCTAssertEqual(controller.preview?.jobID, previousID)
        XCTAssertEqual(controller.archive.runs.first?.outcome, "user")
        XCTAssertTrue(controller.run?.cleanup == true)
        controller.start(refresh: true)
        try await waitForPhase(.selecting, from: controller, stage: "manual scan from matching preview")
        XCTAssertNotEqual(controller.run?.id, previousID)
        controller.cancel()
        try await waitForPhase(.previewReady, from: controller, stage: "restore after cancelling scan")
        XCTAssertEqual(controller.preview?.jobID, previousID)
        let data = harness.store.dataSummary()
        XCTAssertEqual(data.resources + data.assets + data.reservations, 0)
        XCTAssertTrue(harness.store.acquireCCCLBDataLease())
        harness.store.releaseCCCLBDataLease()
    }

    @MainActor
    func testLABRecomposeAndExplicitSave() async throws {
        let harness = try Harness(page: fixture + "/page")
        defer { harness.close() }
        try await openReadyWorkspace(harness, path: "/page")
        try await waitFor { UIApplication.shared.applicationState == .active }
        let workspace = try XCTUnwrap(harness.presentation.workspace)
        let controller = CCCLBController(workspace: workspace, source: harness.reader(for: workspace),
                                         store: harness.store,
                                         workspaceIsCurrent: { harness.presentation.workspace?.id == workspace.id })
        let host = try XCTUnwrap(harness.window.rootViewController?.view)
        controller.appear()
        defer { controller.disappeared() }
        controller.start()
        try await waitForPhase(.selecting, from: controller, stage: "LAB selection")
        let row = try XCTUnwrap(controller.candidates?.rows.first { $0.kind == "MP4" })
        controller.confirm(candidate: row.index, preset: .twelve)
        try await waitForPhase(.loading, from: controller, stage: "LAB capture")
        controller.mountWorker(in: host)
        try await waitForPhase(.previewReady, from: controller, stage: "LAB preview", seconds: 50)
        let original = try XCTUnwrap(controller.preview)
        XCTAssertTrue(controller.hasTiles)
        XCTAssertTrue(harness.store.vaultRows().isEmpty)
        controller.cropInset = 0.06
        controller.edit(recompose: true)
        try await waitForPhase(.loading, from: controller, stage: "offline compose")
        controller.mountWorker(in: host)
        try await waitForPhase(.previewReady, from: controller, stage: "cropped preview", seconds: 35)
        let cropped = try XCTUnwrap(controller.preview)
        XCTAssertNotEqual(original.jobID, cropped.jobID)
        XCTAssertEqual(original.report.frames.map(\.time), cropped.report.frames.map(\.time))
        XCTAssertEqual(original.report.frames.map(\.status), cropped.report.frames.map(\.status))
        XCTAssertFalse(controller.run?.effective.contains { $0.contains("engine ") } ?? true)
        XCTAssertEqual(controller.run?.attempt, 0)
        XCTAssertNotNil(controller.run?.offlineAtMs)
        XCTAssertEqual(controller.gridCount, 2)
        controller.selectGrid(0)
        XCTAssertEqual(controller.preview?.jobID, original.jobID)
        controller.selectGrid(1)
        controller.savePreview(jobID: original.jobID)
        XCTAssertEqual(controller.saveState, .ready)
        XCTAssertTrue(harness.store.vaultRows().isEmpty)
        controller.savePreview(jobID: cropped.jobID)
        try await waitFor("explicit save") { controller.saveState != .saving }
        XCTAssertEqual(controller.saveState, .saved)
        XCTAssertFalse(controller.pinned)
        XCTAssertEqual(controller.gridCount, 0)
        XCTAssertFalse(controller.canRetry)
        let asset = try XCTUnwrap(harness.store.vaultRows().first?.asset)
        XCTAssertEqual(asset.capture.id, cropped.jobID)
        XCTAssertEqual(asset.capture.source.rawValue, fixture + "/page")
        let bytes = try await harness.store.readVaultImage(asset)
        XCTAssertEqual(bytes, cropped.jpeg)
        controller.discard()
        XCTAssertFalse(controller.hasTiles)
        XCTAssertNil(controller.preview)
        XCTAssertEqual(harness.store.vaultRows().count, 1)
        try await exerciseVault(harness.store, row: XCTUnwrap(harness.store.shelves().first))
    }

    @MainActor
    func testWorkerPublicMP4NativeHLSCORSAndCancel() async throws {
        for (path, kind) in [("/flower.mp4", "MP4"), ("/flower.mp4?fixture=a%2Fb", "MP4"),
                             ("/fixture.m3u8?fixture=1", "HLS")] {
            let run = try await capture(path: path, kind: kind)
            XCTAssertTrue(run.initialized && run.sample?.verifiedFrame == true)
            XCTAssertTrue(run.result, "Expected a validated contact sheet")
            XCTAssertFalse(run.hlsFallback, "Native media must retain its existing path")
        }
        let alternate = try await capture(path: "/fallback.m3u8?case=\(UUID().uuidString)", kind: "HLS")
        let evidence = alternate.detail
        print("CCCLB bundled HLS fixture: \(evidence)")
        XCTAssertTrue(alternate.hlsFallback, evidence)
        if alternate.sawMMS {
            XCTAssertTrue(alternate.milestones.contains(.loopbackDocument), evidence)
        }
        XCTAssertTrue(alternate.milestones.contains(.attached), evidence)
        XCTAssertTrue(alternate.milestones.contains(.manifestParsed), evidence)
        XCTAssertTrue(alternate.milestones.contains(.segmentBuffered), evidence)
        XCTAssertEqual(alternate.captureSample?.metadata, true, evidence)
        XCTAssertEqual(alternate.captureSample?.seekable, true, evidence)
        XCTAssertEqual(alternate.captureSample?.decoded, true, evidence)
        XCTAssertNil(alternate.failure, evidence)
        XCTAssertTrue(alternate.resultReceived, evidence)
        XCTAssertTrue(alternate.reportUsable, evidence)
        XCTAssertTrue(alternate.jpegValid, evidence)
        XCTAssertEqual(alternate.sample?.verifiedFrame, true, evidence)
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

    @MainActor
    func testLABPinnedPlayerAndDeniedCORS() async throws {
        for mode in [LabMode.loop, .loopRecent] {
            let run = try await capture(path: "/fixture.m3u8", kind: "HLS", mode: mode)
            XCTAssertTrue(run.result, run.detail)
            XCTAssertEqual(run.trace.filter { $0.hasPrefix("boot ") }.count, 1)
            let version = mode == .loop ? "1.5.20" : "1.7.5"
            XCTAssertTrue(run.trace.contains { $0.hasPrefix("engine hls-" + version) })
        }
        let denied = try await capture(path: "/denied.m3u8", kind: "HLS", mode: .loop)
        XCTAssertFalse(denied.result)
        XCTAssertEqual(denied.trace.filter { $0.hasPrefix("boot ") }.count, 1)
    }

    // Exercise the production sampler and bundled TS bridge on local fixtures.
    @MainActor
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
        var updates = [NativeFrames.Update]()
        let payload = try await NativeFrames.sample(file, count: 16) { updates.append($0) }
        XCTAssertEqual(updates.map(\.processed), Array(1...16))
        XCTAssertEqual(updates.map(\.valid), updates.map(\.valid).sorted())
        XCTAssertEqual(updates.compactMap(\.firstJPEG).count, 1)
        XCTAssertNotNil(UIImage(data: try XCTUnwrap(updates.first?.firstJPEG)))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        let tiles = try XCTUnwrap(object["tiles"] as? [[String: Any]])
        XCTAssertEqual(tiles.count, 16)
        XCTAssertEqual(updates.last?.valid, tiles.filter { $0["status"] as? String == "valid" }.count)
        XCTAssertEqual(tiles.first?["status"] as? String, "valid")
        let target = try XCTUnwrap(object["duration"] as? Double) * 0.05
        XCTAssertEqual(try XCTUnwrap(tiles.first?["time"] as? Double), target, accuracy: 0.25)
        let mux = try HLSTransmux()
        var movie = Data()
        for i in 0..<3 {
            let (segment, _) = try await session.data(from: URL(string: fixture + "/fixture\(i).ts")!)
            let part = file.appendingPathExtension("ts")
            try segment.write(to: part)
            defer { try? FileManager.default.removeItem(at: part) }
            movie.append(try mux.convert(part))
        }
        let converted = file.deletingPathExtension().appendingPathExtension("converted.mp4")
        try movie.write(to: converted)
        defer { try? FileManager.default.removeItem(at: converted) }
        XCTAssertGreaterThan(try VaultEngine.video(converted).duration.seconds, 5)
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
        var trace = [String]()
        var initialized = false
        var hlsFallback = false
        var sawMMS = false
        var sample: CCCLBRuntimeEvidence?
        var captureSample: CCCLBRuntimeEvidence?
        var milestones: [CCCLBHLSEvidence.Milestone] = []
        var hls: [String] = []
        var resultReceived = false
        var reportUsable = false
        var jpegValid = false
        var frameCounts = ""
        var failure: CCCLBStop?
        var done = false

        var result: Bool { resultReceived && reportUsable && jpegValid }

        var detail: String {
            func describe(_ sample: CCCLBRuntimeEvidence?) -> String {
                guard let sample else { return "none" }
                return "\(sample.stage.rawValue), ready=\(sample.readyState), net=\(sample.networkState), "
                    + "mediaError=\(sample.mediaError), metadata=\(sample.metadata), seekable=\(sample.seekable), "
                    + "decoded=\(sample.decoded), verified=\(sample.verifiedFrame), ms=\(sample.elapsed)"
            }
            return "initialized=\(initialized), fallback=\(hlsFallback), hls=\(hls), "
                + "capture=[\(describe(captureSample))], latest=[\(describe(sample))], "
                + "result=\(resultReceived), report=\(reportUsable), JPEG=\(jpegValid), "
                + "frames=\(frameCounts), failure=\(String(describing: failure))"
        }

        mutating func record(_ evidence: CCCLBHLSEvidence) {
            let line: String
            switch evidence {
            case .capability(let bundled, let supported, let mse, let mms):
                sawMMS = sawMMS || mms
                line = "bundled=\(bundled), isSupported=\(supported), MSE=\(mse), MMS=\(mms)"
            case .milestone(let point):
                if !milestones.contains(point) { milestones.append(point) }
                line = point.rawValue
            case .failure(let stage, let status, let fatal):
                line = "\(stage.rawValue) failure, HTTP=\(status.map { String($0) } ?? "unavailable"), fatal=\(fatal)"
            }
            if hls.count < 24 { hls.append(line) }
        }
    }

    @MainActor
    private func capture(path: String, kind: String, cancel: Bool = false, mode: LabMode = .control) async throws -> CaptureRun {
        let window = try Harness.makeWindow()
        defer { window.isHidden = true }
        let view = try XCTUnwrap(window.rootViewController?.view)
        var run = CaptureRun()
        let worker = CCCLBWorker(id: UUID(), url: fixture + path, kind: kind,
                                 sourcePage: ExactResourceURL(fixture + "/page"),
                                 preset: .twelve, deadline: ProcessInfo.processInfo.systemUptime + 45,
                                 mode: mode, detailed: true, observe: { run.trace.append($0) }) { worker, event in
            switch event {
            case .initialized: run.initialized = true
            case .hlsFallback: run.hlsFallback = true
            case .hlsEvidence(let evidence): run.record(evidence)
            case .runtime(let sample): run.sample = sample
            case .capture:
                run.captureSample = run.sample
                if cancel { worker.stop { run.done = true } }
            case .result(let report, let jpeg):
                run.resultReceived = true
                run.reportUsable = report.isUsable(for: .twelve)
                run.jpegValid = CCCLBImage.decode(jpeg) != nil
                run.frameCounts = CCCLBFrameStatus.allCases.map { status in
                    "\(status.rawValue)=\(report.frames.filter { $0.status == status }.count)"
                }.joined(separator: ",")
                worker.stop { run.done = true }
            case .failure(let reason):
                run.failure = reason
                worker.stop { run.done = true }
            default: break
            }
        }
        defer { if !run.done { worker.stop {} } }
        worker.mount(in: view)
        try await waitFor("worker terminal state", seconds: 50, state: { run.detail }) { run.done }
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

        func sourceState(relativeTo anchor: PersonalToolsWorkspace.Source? = nil) -> String {
            let live = current()
            let before = anchor?.identity
            let after = live?.identity
            let historyMatches = view.backForwardList.currentItem.map {
                ExactResourceURL($0.url.absoluteString) == live?.pageURL
            }
            return "readiness=\(String(describing: live?.readiness)), loading=\(view.isLoading), "
                + "MIME=\(live?.directMediaType ?? "none"), historyMatches=\(String(describing: historyMatches)), "
                + "sameTab=\(anchor?.tabID == live?.tabID), exactURL=\(anchor?.pageURL == live?.pageURL), "
                + "navEpoch=\(before?.webPageEpoch == after?.webPageEpoch), "
                + "urlWatchRevision=\(before?.webLocationRevision == after?.webLocationRevision), "
                + "selectionRevision=\(before?.selectionRevision == after?.selectionRevision), "
                + "storeRevision=\(before?.exactLocationRevision == after?.exactLocationRevision), "
                + "projected=\(String(describing: after?.projectionWasCurrent))"
        }

        func reader(for workspace: PersonalToolsWorkspace, frame: WKFrameInfo? = nil,
                    onRead: (() -> Void)? = nil) -> CCCLBSourceReader {
            CCCLBSourceReader(workspace: workspace, presentation: presentation, currentSource: {
                onRead?()
                return self.current()
            }, blockedPatterns: { [] }, mountedView: { $0 == self.tab ? self.view : nil },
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
