import CryptoKit
import Foundation
import UIKit
import WebKit

struct CCCLBPreview {
    let jobID: UUID
    let sourcePage: ExactResourceURL?
    let preset: CCCLBPreset
    let report: CCCLBReport
    let jpeg: Data
    let image: UIImage
    let locator: ExactResourceURL?
    private let created = Date()
    private let width: Int
    private let height: Int

    init?(input: CCCLBInput, report: CCCLBReport, base64: String) {
        guard report.isUsable(for: input.preset), let decoded = CCCLBImage.decode(base64) else { return nil }
        self.jobID = input.ticket.job
        self.locator = MediaDiscovery.httpURL(input.mediaURL) == nil ? nil : ExactResourceURL(input.mediaURL)
        self.sourcePage = input.allowsSavingPage ? input.sourcePage : nil
        self.preset = input.preset
        self.report = report
        self.jpeg = decoded.jpeg
        self.image = UIImage(data: decoded.jpeg) ?? UIImage(cgImage: decoded.frame)
        self.width = decoded.frame.width
        self.height = decoded.frame.height
    }

    func makeCapture(source: ExactResourceURL) -> VaultCapture {
        VaultCapture(id: jobID, source: source, created: created, preset: preset.rawValue,
                     validFrames: report.frames.filter { $0.status == .valid }.count,
                     width: width, height: height, bytes: jpeg.count, checksum: Data(SHA256.hash(data: jpeg)), locator: locator,
                     duration: report.duration.isFinite && report.duration > 0 ? report.duration : nil)
    }
}

@MainActor
final class CCCLBWorker: NSObject, WKNavigationDelegate {
    enum Event {
        case initialized(sameOrigin: Bool), hlsFallback, runtime(CCCLBRuntimeEvidence)
        case hlsEvidence(CCCLBHLSEvidence)
        case capture, progress(Int), finalize
        case result(CCCLBReport, String)
        case failure(CCCLBStop)
    }

    let id: UUID
    private static let messageName = "ccclb"
    private static let world = WKContentWorld.world(name: "MiniCC.CCCLB.Capture")
    private static let html = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta name="referrer" content="no-referrer">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; media-src https: http:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <body style="margin:0;background:#000">
        <video id="v" muted playsinline preload="auto" disablepictureinpicture
               controlslist="noremoteplayback" style="display:block;width:100%;height:100vh;object-fit:contain"></video>
        """
    private var webView: WKWebView?
    private var boot: WKNavigation?
    private var loaded = false
    private var beganCapture = false
    private var sawMetadata = false
    private var triedHLS = false
    private var loopbackHLS = false
    private var loopbackServer: CCCLBLoopbackServer?
    private var documentURL: URL?
    private let verifiedOrigin: URL?
    private var sameOriginBase: URL?
    private var retriedContext = false
    private var bootDeadline: DispatchWorkItem?
    private var event: ((CCCLBWorker, Event) -> Void)?
    private var cleanupDeadline: DispatchWorkItem?
    private var onCleaned: (() -> Void)?
    private let url: String
    private let kind: String
    private let preset: CCCLBPreset
    private let deadline: TimeInterval
    private let playbackBase: URL?
    private let pageBase: URL?
    private let observe: (String) -> Void
    var startAt = 0.0
    var sampling = FrameSampling.standard
    private weak var host: UIView?
    private let automatic: Bool
    private var waitMilliseconds: Int { automatic || local ? 0 : mode.delay }
    private var plan: [LabMode]
    var effectiveMode: LabMode { mode }
    private(set) var incompatible = [LabMode]()
    private(set) var segments: Int?
    private(set) var rangeRequests: Int?
    private(set) var measuredResponses: Int?
    private(set) var loadedBytes: Int?
    private var terminalHTTP: Int?
    private var coalesce = false
    func applyLearning(group: String) -> String {
        guard automatic else { return "manual" }
        if kind == "MP4" {
            coalesce = CaptureLearning.read().shouldCoalesce(group: group)
            return coalesce ? "range-coalesced" : "range-only"
        }
        let original = plan
        plan = CaptureLearning.read().order(original, group: group)
        return plan == original ? "baseline" : "learned"
    }

    private var mode: LabMode { plan[0] }
    private var libraryOnly: Bool { kind == "HLS" && !mode.nativeOnly && (mode != .control || loopbackHLS) }
    private let detailed: Bool
    var layout = "landscape"
    var seed = ""
    var local = false
    var inset = -1.0
    private(set) var tiles = ""

    init(id: UUID, url: String, kind: String, sourcePage: ExactResourceURL, preset: CCCLBPreset, deadline: TimeInterval,
         mode: LabMode = .control, document: String? = nil, detailed: Bool = false,
         observe: @escaping (String) -> Void = { _ in }, event: @escaping (CCCLBWorker, Event) -> Void) {
        let base = document.flatMap(CCCLBPlaybackContext.httpsOrigin)
        self.playbackBase = base
        self.pageBase = CCCLBPlaybackContext.httpsOrigin(sourcePage.rawValue)
        automatic = mode == .auto
        self.plan = mode.plan(hls: kind == "HLS", document: base != nil)
        self.observe = observe
        self.detailed = detailed
        self.id = id
        self.url = url
        self.kind = kind
        let origin = CCCLBPlaybackContext.sameOriginBase(page: sourcePage.rawValue, media: url, kind: kind)
        self.verifiedOrigin = origin
        self.sameOriginBase = origin
        self.preset = preset
        self.deadline = deadline
        self.event = event
    }

    func mount(in container: UIView) {
        guard event != nil, container.window != nil else { return }
        host = container
        if !local && kind != "HLS" && automatic {
            if nativeTask == nil { startRanges() }
            return
        }
        if let webView {
            if webView.superview !== container {
                webView.frame = container.bounds
                container.addSubview(webView)
            }
            return
        }
        if local {
            sameOriginBase = nil
        } else if mode != .control {
            sameOriginBase = mode == .top ? pageBase : mode.needsDocument ? playbackBase : nil
            loopbackHLS = mode == .loop || mode == .loopRecent
            triedHLS = libraryOnly
        }
        let context = loopbackHLS ? "loop" : sameOriginBase == nil ? "opaque" :
            mode == .control || mode == .top ? "top" : "document"
        let loader = libraryOnly ? (mode.progressive ? "progressive" : "default") : "native"
        let policy = kind == "HLS" && sameOriginBase != nil && mode != .noReferrer ? "strict-origin-when-cross-origin" : "none"
        let gate = mode == .seekGate || mode == .control
        let library = kind == "HLS" && !mode.nativeOnly ? mode.hlsFile : "none"
        if local { observe("boot offline inset=\(inset)") }
        else { observe("boot \(mode.rawValue) context=\(context) loader=\(loader) lib=\(library) ref=\(policy) "
            + "seekGate=\(gate) wait=\(waitMilliseconds) load=10 frame=9 reload=10") }
        guard let file = Bundle.main.url(forResource: "CCCLBCapture", withExtension: "js"),
              let script = try? String(contentsOf: file, encoding: .utf8) else {
            send(.failure(.workerInit))
            return
        }

        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.processPool = WKProcessPool()
        cfg.allowsInlineMediaPlayback = true
        cfg.allowsPictureInPictureMediaPlayback = false
        cfg.allowsAirPlayForMediaPlayback = false
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = false
        let handler = WeakHandler(self)
        cfg.userContentController.add(handler, contentWorld: Self.world, name: Self.messageName)
        if !local, kind == "HLS", !mode.nativeOnly,
           let file = Bundle.main.url(forResource: mode.hlsFile, withExtension: "js"),
           let hls = try? String(contentsOf: file, encoding: .utf8) {
            cfg.userContentController.addUserScript(.init(source: hls, injectionTime: .atDocumentEnd,
                                                          forMainFrameOnly: true, in: Self.world))
        }
        cfg.userContentController.addUserScript(.init(source: script, injectionTime: .atDocumentEnd,
                                                      forMainFrameOnly: true, in: Self.world))

        let view = WKWebView(frame: .zero, configuration: cfg)
        webView = view
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.navigationDelegate = self
        view.frame = container.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(view)
        if waitMilliseconds == 0 { bootWorker(in: view) }
        else {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(waitMilliseconds)) { [weak self, weak view] in
                guard let self, let view, self.webView === view, self.event != nil else { return }
                self.bootWorker(in: view)
            }
        }
    }

    private func bootWorker(in view: WKWebView) {
        let media = sameOriginBase == nil || mode != .control ? "https: http:" : "'self'"
        let sources = kind == "HLS" ? "media-src \(media) blob:; connect-src https: http:" : "media-src \(media)"
        var body = Self.html.replacingOccurrences(of: "media-src https: http:", with: sources)
        if kind == "HLS", sameOriginBase != nil, mode != .noReferrer {
            // The verified base contains only the origin. Let the selected
            // origin receive its normal referrer for HLS media requests.
            body = body.replacingOccurrences(of: "no-referrer", with: "strict-origin-when-cross-origin")
        }
        let cutoff = DispatchWorkItem { [weak self, weak view] in
            guard let self, let view, self.webView === view else { return }
            self.failBootstrap(in: view)
        }
        bootDeadline = cutoff
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(8), execute: cutoff)

        guard loopbackHLS else {
            boot = view.loadHTMLString(body, baseURL: sameOriginBase)
            if boot == nil { failBootstrap(in: view) }
            return
        }
        // Use the actual HTTP document context where MMS opened in case 25.
        // Only static app HTML is served. The media URL goes directly to WebKit.
        let route = "/capture-" + UUID().uuidString
        let response = CCCLBLoopbackServer.Response(body: Data(body.utf8), mime: "text/html; charset=utf-8")
        do {
            loopbackServer = try CCCLBLoopbackServer(routes: [route: response]) { [weak self, weak view] root in
                guard let self, let view, self.webView === view, self.event != nil,
                      let url = URL(string: root + route) else { return }
                self.documentURL = url
                self.boot = view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
                if self.boot == nil { self.failBootstrap(in: view) }
            }
        } catch {
            failBootstrap(in: view)
        }
    }

    private func failBootstrap(in view: WKWebView) {
        bootDeadline?.cancel()
        bootDeadline = nil
        if sameOriginBase == nil || !retryMediaContext(in: view) { send(.failure(.workerInit)) }
    }

    private func retryMediaContext(in view: WKWebView) -> Bool {
        guard mode == .control, let verifiedOrigin, !retriedContext, event != nil, !beganCapture, !sawMetadata, !triedHLS,
              let container = view.superview else { return false }
        Diagnostics.shared.count(.ccclbOriginFallback)
        retriedContext = true
        sameOriginBase = sameOriginBase == nil ? verifiedOrigin : nil
        remount(from: view, in: container)
        return true
    }

    private func openLoopbackDocument(from view: WKWebView) {
        guard kind == "HLS", triedHLS, !loopbackHLS, !sawMetadata, !beganCapture,
              let container = view.superview else { return }
        loopbackHLS = true
        sameOriginBase = nil
        remount(from: view, in: container)
    }

    private func remount(from view: WKWebView, in container: UIView) {
        bootDeadline?.cancel()
        closeLoopbackServer()
        loaded = false
        boot = nil
        let content = view.configuration.userContentController
        content.removeScriptMessageHandler(forName: Self.messageName, contentWorld: Self.world)
        content.removeAllUserScripts()
        view.navigationDelegate = nil
        view.stopLoading()
        view.removeFromSuperview()
        webView = nil
        mount(in: container)
    }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let request = action.request.url?.absoluteString
        let allowed = loopbackHLS ? documentURL?.absoluteString : sameOriginBase?.absoluteString ?? "about:blank"
        let bootstrap = view === webView && !loaded && event != nil &&
            action.targetFrame?.isMainFrame == true && request != nil &&
            (request == allowed || (!loopbackHLS && request == "about:blank"))
        decisionHandler(bootstrap ? .allow : .cancel)
    }

    func webView(_ view: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }

    func webView(_ view: WKWebView, didCommit navigation: WKNavigation!) {
        if view === webView && navigation === boot { observe("commit") }
    }

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        guard view === webView, navigation === boot, !loaded, event != nil else { return }
        loaded = true
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 2 else { send(.failure(.timeout)); return }
        let expectedOrigin = loopbackServer?.root ?? sameOriginBase.map { String($0.absoluteString.dropLast()) } ?? "null"
        view.callAsyncJavaScript("""
            return window.origin === expectedOrigin &&
                typeof window.ccclbCapture?.start === 'function' && !!document.getElementById('v');
            """, arguments: ["expectedOrigin": expectedOrigin], in: nil, in: Self.world,
            completionHandler: { [weak self, weak view] (result: Result<Any, Error>) in
                guard let self, let view, self.webView === view, self.event != nil, self.boot === navigation else { return }
                guard case .success(let value) = result, value as? Bool == true else {
                    self.observe("originOrScriptMismatch")
                    self.failBootstrap(in: view)
                    return
                }
                self.bootDeadline?.cancel()
                self.bootDeadline = nil
                self.boot = nil
                self.closeLoopbackServer()
                self.send(.initialized(sameOrigin: self.sameOriginBase != nil))
                if self.loopbackHLS && self.kind == "HLS" { self.send(.hlsEvidence(.milestone(.loopbackDocument))) }
                self.observe("originChecked visible=\(view.window != nil && !view.isHidden) size=\(Int(view.bounds.width))x\(Int(view.bounds.height))")
                if self.waitMilliseconds == 0 { self.startCapture(in: view) }
                else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self, weak view] in
                        guard let self, let view, self.webView === view else { return }
                        self.startCapture(in: view)
                    }
                }
            })
    }

    private func startCapture(in view: WKWebView) {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard event != nil else { return }
        guard remaining > 2 else { send(.failure(.timeout)); return }
        view.callAsyncJavaScript("void window.ccclbCapture.start(url, kind, count, budgetMs, bundledOnly, options); return true;",
                                 arguments: ["url": local ? "" : url, "kind": kind, "count": preset.rawValue,
                                             "budgetMs": Int(remaining * 1000), "bundledOnly": libraryOnly,
                                             "options": ["fractions": (0..<preset.rawValue).map { sampling.fraction($0, preset.rawValue) },
                                                         "startAt": startAt, "auto": automatic, "layout": layout, "seed": seed, "nativeTiles": nativeTask != nil, "prior": nativePrior, "local": local, "inset": inset, "retain": true,
                                                         "strict": mode != .control, "trace": detailed,
                                                         "progressive": mode.progressive,
                                                         "relaxed": mode != .control && mode != .seekGate,
                                                         "loadMs": 10000] as [String: Any]], in: nil, in: Self.world,
                                 completionHandler: { [weak self, weak view] (result: Result<Any, Error>) in
            guard let self, let view, self.webView === view, case .failure = result else { return }
            self.send(.failure(.workerInit))
        })
    }

    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if view === webView, let navigation, boot === navigation, event != nil { failBootstrap(in: view) }
    }

    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if view === webView, let navigation, boot === navigation, event != nil { failBootstrap(in: view) }
    }

    func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
        guard view === webView else { return }
        loaded = false
        if onCleaned != nil { detach() }
        else { send(.failure(.terminated)) }
    }

    private func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard event != nil, loaded, message.name == Self.messageName, message.frameInfo.isMainFrame,
              let webView, message.webView === webView, controller === webView.configuration.userContentController,
              let body = message.body as? [String: Any], let phase = body["phase"] as? String else { return }
        switch phase {
        case "network":
            if let count = body["segmentCount"] as? Int, let bytes = body["measuredBytes"] as? Int,
               let responses = body["measuredResponses"] as? Int {
                self.segments = count
                measuredResponses = responses
                loadedBytes = responses > 0 ? bytes : nil
                observe("hls segments=\(count) measured=\(responses) bodyBytes=\(bytes)")
            }
        case "lab":
            if detailed || body["name"] as? String == "valid", let signal = LabSignal.parse(body) { observe(signal) }
        case "engine":
            let reportedVersion = body["version"] as? String ?? ""
            let version = ["1.5.20", "1.7.5"].contains(reportedVersion) ? reportedVersion : "unknown"
            let player = body["hls"] as? Bool == true ? "hls-\(version) \(mode.progressive ? "progressive" : "default")" : "native"
            observe("engine \(player) anonymous=\(body["anonymous"] as? Bool == true)")
        case "runtime":
            if let sample = body["sample"] as? [String: Any], JSONSerialization.isValidJSONObject(sample),
               let bytes = try? JSONSerialization.data(withJSONObject: sample), bytes.count <= 1024,
               let evidence = try? JSONDecoder().decode(CCCLBRuntimeEvidence.self, from: bytes), evidence.isValid {
                sawMetadata = sawMetadata || evidence.metadata
                send(.runtime(evidence))
            }
        case "hlsFallback":
            guard kind == "HLS", !triedHLS else { return }
            triedHLS = true
            send(.hlsFallback)
        case "hlsNeedsDocument":
            openLoopbackDocument(from: webView)
        case "hlsCapability":
            if kind == "HLS", let bundled = body["bundled"] as? Bool, let supported = body["supported"] as? Bool,
               let mse = body["mse"] as? Bool, let mms = body["mms"] as? Bool {
                send(.hlsEvidence(.capability(bundled: bundled, supported: supported, mse: mse, mms: mms)))
            }
        case "hlsMilestone":
            if triedHLS, let point = body["point"] as? String, let milestone = CCCLBHLSEvidence.Milestone(rawValue: point) {
                send(.hlsEvidence(.milestone(milestone)))
            }
        case "hlsFailure":
            guard triedHLS, let raw = body["stage"] as? String, let stage = CCCLBHLSEvidence.Stage(rawValue: raw),
                  let fatal = body["fatal"] as? Bool else { return }
            let status = (body["status"] as? Int).flatMap { (100...599).contains($0) ? $0 : nil }
            switch stage {
            case .playlist: Diagnostics.shared.count(.ccclbHLSPlaylistFailure)
            case .segment: Diagnostics.shared.count(.ccclbHLSSegmentFailure)
            case .codec: Diagnostics.shared.count(.ccclbHLSCodecFailure)
            case .media: Diagnostics.shared.count(.ccclbHLSMediaFailure)
            }
            if fatal { terminalHTTP = status }
            if let status { Diagnostics.shared.quantity(.ccclbHLSHTTPStatus, UInt64(status)) }
            send(.hlsEvidence(.failure(stage, status: status, fatal: fatal)))
        case "capture":
            beganCapture = true
            send(.capture)
        case "progress":
            if let completed = body["completed"] as? Int { send(.progress(completed)) }
        case "finalize": send(.finalize)
        case "result":
            guard let jpeg = body["jpeg"] as? String, jpeg.utf8.count <= 2_000_000,
                  let report = body["report"] as? [String: Any], JSONSerialization.isValidJSONObject(report),
                  let data = try? JSONSerialization.data(withJSONObject: report), data.count <= 4096,
                  let decoded = try? JSONDecoder().decode(CCCLBReport.self, from: data) else {
                send(.failure(.invalidResult))
                return
            }
            if let payload = body["tiles"] as? String, payload.utf8.count <= 4_000_000 {
                tiles = payload
            }
            send(.result(decoded, jpeg))
        case "failure":
            switch body["code"] as? String {
            case "sourceChanged": send(.failure(.staleSource))
            case "canvasAccess": send(.failure(.canvasAccess))
            case "protectedMedia": send(.failure(.protectedMedia))
            case "unsupportedMedia": send(.failure(.unsupportedPlayer))
            case "notSeekable": send(.failure(.notSeekable))
            case "mediaLoad":
                // A verified same-origin native URL may redirect to a
                // CORS-enabled CDN. A bundled attempt already used the retry.
                if !retryMediaContext(in: webView) { send(.failure(.mediaLoad)) }
            case "mediaDecode": send(.failure(.mediaDecode))
            case "seekFailed": send(.failure(.seekFailed))
            case "frameUnavailable": send(.failure(.frameUnavailable))
            case "noFrames": send(.failure(.noFrames))
            case "invalidResult": send(.failure(.invalidResult))
            case "requestTimeout": send(.failure(.mediaRequestTimeout))
            case "metadataTimeout": send(.failure(.mediaMetadataTimeout))
            case "timeout": send(.failure(.timeout))
            default: send(.failure(.worker))
            }
        default: break
        }
    }

    private var nativeTask: Task<Void, Never>?
    var operation: Diagnostics.Timing?
    var nativeProgress: ((NativeFrames.Update) -> Void)?
    var sessionAccess: (() async -> MediaAccess)?

    private func startRanges() {
        guard let address = MediaDiscovery.httpURL(url)?.url, address.scheme?.lowercased() == "https" else {
            event?(self, .failure(.sourceHTTPFailure))
            return
        }
        observe("boot range context=session loader=206")
        nativeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let access = await self.sessionAccess?() ?? MediaAccess()
                try Task.checkCancellation()
                self.observe("engine AVFoundation range")
                let payload = try await NativeFrames.extract(url: address, access: access, count: self.preset.rawValue,
                    sampling: self.sampling, seed: self.seed, coalesce: self.coalesce, measured: { [weak self] requests, bytes in
                        Task { @MainActor in
                            guard let self, self.event != nil else { return }
                            self.rangeRequests = requests
                            self.loadedBytes = bytes
                            self.observe("range requests=\(requests) bodyBytes=\(bytes)")
                        }
                    }, report: { [weak self] label in
                        Task { @MainActor in
                            guard let self, self.event != nil else { return }
                            self.observe(label)
                        }
                    }, progress: { [weak self] update in
                        guard let self, !self.local, self.event != nil else { return }
                        if let (requests, bytes) = update.metrics {
                            self.rangeRequests = requests
                            self.loadedBytes = bytes
                        }
                        self.nativeProgress?(update)
                    })
                try Task.checkCancellation()
                guard let container = self.host, container.window != nil, self.event != nil else { throw CCCLBStop.dismissed }
                self.nativePrior = self.seed
                self.seed = payload
                self.local = true
                self.observe("avTiles")
                self.mount(in: container)
            } catch {
                guard !Task.isCancelled else { return }
                let reason = (error as? CCCLBStop) ?? .mediaDecode
                self.observe("avFailed \(reason)")
                self.event?(self, .failure(reason))
            }
        }
    }

    private var nativePrior = ""

    private func send(_ output: Event) {
        if case .failure(let reason) = output, !local, event != nil {
            if reason == .unsupportedPlayer || reason == .canvasAccess { incompatible.append(mode) }
            if terminalHTTP == 410 { event?(self, .failure(.expiredURL)); return }
            if terminalHTTP == 401 || terminalHTTP == 403 { event?(self, .failure(.accessDenied)); return }
        }
        if case .failure(let reason) = output, !local, event != nil, plan.count > 1,
           !beganCapture, ![.protectedMedia, .timeout, .terminated, .canvasAccess, .staleSource, .invalidResult].contains(reason),
           deadline - ProcessInfo.processInfo.systemUptime > 5,
           let view = webView, let container = view.superview {
            observe("fallback \(reason)")
            plan.removeFirst()
            terminalHTTP = nil
            sawMetadata = false
            remount(from: view, in: container)
            return
        }
        event?(self, output)
    }

    func stop(completion: @escaping () -> Void) {
        guard event != nil else { return }
        nativeTask?.cancel()
        nativeTask = nil
        event = nil
        bootDeadline?.cancel()
        bootDeadline = nil
        onCleaned = completion
        closeLoopbackServer()
        guard let webView else { detach(); return }
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: Self.messageName, contentWorld: Self.world)
        controller.removeAllUserScripts()
        webView.stopLoading()
        guard loaded else { detach(); return }

        // A dead/throttled WebContent process cannot hold the foreground slot.
        let cutoff = DispatchWorkItem { [weak self] in self?.observe("cleanupCutoff"); self?.detach() }
        cleanupDeadline = cutoff
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500), execute: cutoff)
        webView.evaluateJavaScript("window.ccclbCapture?.cancel()", in: nil, in: Self.world) { [weak self] _ in
            self?.detach()
        }
    }

    private func closeLoopbackServer() {
        loopbackServer?.stop()
        loopbackServer = nil
        documentURL = nil
    }

    private func detach() {
        closeLoopbackServer()
        guard let completion = onCleaned else { return }
        onCleaned = nil
        cleanupDeadline?.cancel()
        cleanupDeadline = nil
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        webView?.removeFromSuperview()
        webView = nil
        boot = nil
        completion()
    }

    @MainActor
    private final class WeakHandler: NSObject, WKScriptMessageHandler {
        weak var worker: CCCLBWorker?
        init(_ worker: CCCLBWorker) { self.worker = worker }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            worker?.userContentController(controller, didReceive: message)
        }
    }
}
