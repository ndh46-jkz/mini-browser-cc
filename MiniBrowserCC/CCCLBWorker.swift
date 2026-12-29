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
    private let created = Date()
    private let width: Int
    private let height: Int

    init?(input: CCCLBInput, report: CCCLBReport, base64: String) {
        guard report.isUsable(for: input.preset), let decoded = CCCLBImage.decode(base64) else { return nil }
        self.jobID = input.ticket.job
        self.sourcePage = input.allowsSavingPage ? input.sourcePage : nil
        self.preset = input.preset
        self.report = report
        self.jpeg = decoded.jpeg
        self.image = UIImage(cgImage: decoded.frame)
        self.width = decoded.frame.width
        self.height = decoded.frame.height
    }

    func makeCapture(source: ExactResourceURL) -> VaultCapture {
        VaultCapture(id: jobID, source: source, created: created, preset: preset.rawValue,
                     validFrames: report.frames.filter { $0.status == .valid }.count,
                     width: width, height: height, bytes: jpeg.count, checksum: Data(SHA256.hash(data: jpeg)))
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
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; media-src https: http:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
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

    init(id: UUID, url: String, kind: String, sourcePage: ExactResourceURL, preset: CCCLBPreset, deadline: TimeInterval, event: @escaping (CCCLBWorker, Event) -> Void) {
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
        guard webView == nil, event != nil, container.window != nil else { return }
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
        if kind == "HLS",
           let file = Bundle.main.url(forResource: "ccclb-hls-1.7.5", withExtension: "js"),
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
        bootWorker(in: view)
    }

    private func bootWorker(in view: WKWebView) {
        let media = sameOriginBase == nil ? "https: http:" : "'self'"
        let sources = kind == "HLS" ? "media-src \(media) blob:; connect-src https: http:" : "media-src \(media)"
        let body = Self.html.replacingOccurrences(of: "media-src https: http:", with: sources)
        boot = view.loadHTMLString(body, baseURL: sameOriginBase)
        guard boot != nil else { failBootstrap(in: view); return }
        let cutoff = DispatchWorkItem { [weak self, weak view] in
            guard let self, let view, self.webView === view else { return }
            self.failBootstrap(in: view)
        }
        bootDeadline = cutoff
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(8), execute: cutoff)
    }

    private func failBootstrap(in view: WKWebView) {
        bootDeadline?.cancel()
        bootDeadline = nil
        if sameOriginBase == nil || !retryMediaContext(in: view) { send(.failure(.workerInit)) }
    }

    private func retryMediaContext(in view: WKWebView) -> Bool {
        guard let verifiedOrigin, !retriedContext, event != nil, !beganCapture, !sawMetadata, !triedHLS,
              let container = view.superview else { return false }
        Diagnostics.shared.count(.ccclbOriginFallback)
        retriedContext = true
        sameOriginBase = sameOriginBase == nil ? verifiedOrigin : nil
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
        return true
    }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let request = action.request.url?.absoluteString
        let bootstrap = view === webView && !loaded && event != nil &&
            action.targetFrame?.isMainFrame == true &&
            (request == "about:blank" || (request != nil && request == sameOriginBase?.absoluteString))
        decisionHandler(bootstrap ? .allow : .cancel)
    }

    func webView(_ view: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        guard view === webView, navigation === boot, !loaded, event != nil else { return }
        loaded = true
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 2 else { send(.failure(.timeout)); return }
        let expectedOrigin = sameOriginBase.map { String($0.absoluteString.dropLast()) } ?? "null"
        view.callAsyncJavaScript("""
            return window.origin === expectedOrigin &&
                typeof window.ccclbCapture?.start === 'function' && !!document.getElementById('v');
            """, arguments: ["expectedOrigin": expectedOrigin], in: nil, in: Self.world,
            completionHandler: { [weak self, weak view] (result: Result<Any, Error>) in
                guard let self, let view, self.webView === view, self.event != nil, self.boot === navigation else { return }
                guard case .success(let value) = result, value as? Bool == true else {
                    self.failBootstrap(in: view)
                    return
                }
                self.bootDeadline?.cancel()
                self.bootDeadline = nil
                self.boot = nil
                self.send(.initialized(sameOrigin: self.sameOriginBase != nil))
                self.startCapture(in: view)
            })
    }

    private func startCapture(in view: WKWebView) {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard event != nil else { return }
        guard remaining > 2 else { send(.failure(.timeout)); return }
        view.callAsyncJavaScript("void window.ccclbCapture.start(url, kind, count, budgetMs); return true;",
                                 arguments: ["url": url, "kind": kind, "count": preset.rawValue,
                                             "budgetMs": Int(remaining * 1000)], in: nil, in: Self.world,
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
        case "runtime":
            if let sample = body["sample"] as? [String: Any], JSONSerialization.isValidJSONObject(sample),
               let bytes = try? JSONSerialization.data(withJSONObject: sample), bytes.count <= 1024,
               let evidence = try? JSONDecoder().decode(CCCLBRuntimeEvidence.self, from: bytes), evidence.isValid {
                sawMetadata = sawMetadata || evidence.metadata
                send(.runtime(evidence))
            }
        case "hlsFallback":
            triedHLS = true
            send(.hlsFallback)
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
            send(.result(decoded, jpeg))
        case "failure":
            switch body["code"] as? String {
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

    private func send(_ output: Event) { event?(self, output) }

    func stop(completion: @escaping () -> Void) {
        guard event != nil else { return }
        event = nil
        bootDeadline?.cancel()
        bootDeadline = nil
        onCleaned = completion
        guard let webView else { detach(); return }
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: Self.messageName, contentWorld: Self.world)
        controller.removeAllUserScripts()
        webView.stopLoading()
        guard loaded else { detach(); return }

        // A dead/throttled WebContent process cannot hold the foreground slot.
        let cutoff = DispatchWorkItem { [weak self] in self?.detach() }
        cleanupDeadline = cutoff
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500), execute: cutoff)
        webView.evaluateJavaScript("window.ccclbCapture?.cancel()", in: nil, in: Self.world) { [weak self] _ in
            self?.detach()
        }
    }

    private func detach() {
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
