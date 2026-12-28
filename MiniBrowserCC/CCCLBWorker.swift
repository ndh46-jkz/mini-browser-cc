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
        case initialized, capture, progress(Int), finalize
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
    private var bootDeadline: DispatchWorkItem?
    private var event: ((CCCLBWorker, Event) -> Void)?
    private var cleanupDeadline: DispatchWorkItem?
    private var onCleaned: (() -> Void)?
    private let url: String
    private let kind: String
    private let preset: CCCLBPreset
    private let deadline: TimeInterval

    init(id: UUID, url: String, kind: String, preset: CCCLBPreset, deadline: TimeInterval, event: @escaping (CCCLBWorker, Event) -> Void) {
        self.id = id
        self.url = url
        self.kind = kind
        self.preset = preset
        self.deadline = deadline
        self.event = event
    }

    func mount(in container: UIView) {
        guard webView == nil, event != nil, container.window != nil else { return }
        guard let file = Bundle.main.url(forResource: "CCCLBCapture", withExtension: "js"),
              let script = try? String(contentsOf: file, encoding: .utf8) else {
            send(.failure(.worker))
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
        boot = view.loadHTMLString(Self.html, baseURL: nil)
        guard boot != nil else { send(.failure(.worker)); return }
        let cutoff = DispatchWorkItem { [weak self] in self?.send(.failure(.timeout)) }
        bootDeadline = cutoff
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(8), execute: cutoff)
    }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let bootstrap = view === webView && !loaded && event != nil &&
            action.targetFrame?.isMainFrame == true && action.request.url?.absoluteString == "about:blank"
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
        boot = nil
        bootDeadline?.cancel()
        bootDeadline = nil
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 2 else { send(.failure(.timeout)); return }
        send(.initialized)
        view.callAsyncJavaScript("void window.ccclbCapture.start(url, kind, count, budgetMs); return true;",
                                 arguments: ["url": url, "kind": kind, "count": preset.rawValue,
                                             "budgetMs": Int(remaining * 1000)],
                                 in: nil, in: Self.world,
                                 completionHandler: { [weak self, weak view] (result: Result<Any, Error>) in
            guard let self, let view, self.webView === view, case .failure = result else { return }
            self.send(.failure(.worker))
        })
    }

    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if view === webView { send(.failure(.worker)) }
    }

    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if view === webView { send(.failure(.worker)) }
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
        case "capture": send(.capture)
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
            case "mediaLoad": send(.failure(.mediaLoad))
            case "mediaDecode": send(.failure(.mediaDecode))
            case "noFrames": send(.failure(.noFrames))
            case "invalidResult": send(.failure(.invalidResult))
            case "loadTimeout", "timeout": send(.failure(.timeout))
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
