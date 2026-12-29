#if MMS_DEVICE_DIAGNOSTIC
import SwiftUI
import WebKit

@MainActor
private enum MMSFixture {
    static func makeServer() throws -> CCCLBLoopbackServer {
        let csp = "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; media-src https: http: blob:; connect-src https: http:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'\">"
        var routes: [String: CCCLBLoopbackServer.Response] = [
            "/probe": .init(body: Data(html.replacingOccurrences(of: "<body", with: csp + "<body").utf8), mime: "text/html"),
            "/plain": .init(body: Data(html.utf8), mime: "text/html")
        ]
        for name in ["mms.m3u8", "mms0.ts", "mms1.ts", "mms2.ts"] {
            let file = name as NSString
            if let url = Bundle.main.url(forResource: file.deletingPathExtension, withExtension: file.pathExtension),
               let bytes = try? Data(contentsOf: url) {
                let mime = name.hasSuffix("m3u8") ? "application/vnd.apple.mpegurl" : "video/mp2t"
                routes["/" + name] = .init(body: bytes, mime: mime)
            }
        }
        return try CCCLBLoopbackServer(routes: routes, allowsCORS: true)
    }

    static let html = "<!doctype html><meta name='viewport' content='width=device-width,initial-scale=1'><meta name='referrer' content='no-referrer'><body style='margin:0;background:#000'><video id='v' muted playsinline preload='auto' disablepictureinpicture controlslist='noremoteplayback' style='display:block;width:100%;height:100vh;object-fit:contain'></video>"
}

@MainActor
final class MMSDiagnostic: ObservableObject {
    @Published var status = "DEVICE DIAGNOSTIC"
    var restoreMode: DiagnosticsMode = .off
    private var task: Task<Void, Never>?
    private var server: CCCLBLoopbackServer?
    private var view: WKWebView?
    private var pending: (() -> Void)?
    var resourcesReleased: Bool { task == nil && server == nil && view == nil && pending == nil }
    static let variants = ["baseline", "pageWorld", "defaultConfiguration", "noCSP", "srcProperty", "noLoad",
                           "remoteEnabled", "freshElement", "noPlay", "loadBeforeSource", "standardControl", "baseline"]
    func start(in host: UIView) {
        guard task == nil else { return }
        guard !CCCLBController.diagnosticJobActive else { status = "Hãy hoàn tất CCCLB trước khi chạy probe"; return }
        Diagnostics.shared.setMode(.trace)
        task = Task { await run(in: host) }
    }
    func stop() {
        task?.cancel(); task = nil; pending?(); pending = nil
        view?.stopLoading(); view?.removeFromSuperview(); view = nil
        server?.stop(); server = nil
        Diagnostics.shared.flush {}
        Diagnostics.shared.setMode(restoreMode)
    }
    private func run(in host: UIView) async {
        defer { stop() }
        do {
            try Task.checkCancellation()
            let server = try MMSFixture.makeServer(); self.server = server
            for _ in 0..<100 where !server.ready { try await Task.sleep(nanoseconds: 20_000_000) }
            guard server.ready else { status = "Không mở được fixture"; return }
            for origin in 0...1 {
                for index in 0...12 {
                    try Task.checkCancellation()
                    let variant = index == 12 ? "baseline" : Self.variants[index]
                    let config = WKWebViewConfiguration()
                    if !["defaultConfiguration", "standardControl"].contains(variant) {
                        config.websiteDataStore = .nonPersistent()
                        config.processPool = WKProcessPool(); config.allowsInlineMediaPlayback = true
                        config.allowsPictureInPictureMediaPlayback = false; config.allowsAirPlayForMediaPlayback = false
                        config.mediaTypesRequiringUserActionForPlayback = []
                    }
                    let worker = WKWebView(frame: host.bounds, configuration: config)
                    self.view = worker; host.addSubview(worker)
                    defer { worker.stopLoading(); worker.removeFromSuperview() }
                    let csp = ["noCSP", "standardControl"].contains(variant) ? "" : "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; media-src https: http: blob:; connect-src https: http:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'\">"
                    if origin == 0 { worker.loadHTMLString(MMSFixture.html.replacingOccurrences(of: "<body", with: csp + "<body"), baseURL: nil) }
                    else { worker.load(URLRequest(url: URL(string: server.root + (["noCSP", "standardControl"].contains(variant) ? "/plain" : "/probe"))!)) }
                    status = "MMS \(origin + 1)/2 · \(index + 1)/13"
                    for _ in 0..<200 {
                        try Task.checkCancellation()
                        if !worker.isLoading, worker.url != nil { break }
                        try await Task.sleep(nanoseconds: 20_000_000)
                    }
                    let world: WKContentWorld = ["pageWorld", "standardControl"].contains(variant) ? .page : .world(name: "MiniCC.CCCLB.Capture")
                    let scriptName = index == 12 ? "MMSHLSProbe" : "MMSProbe"
                    var script = try String(contentsOf: Bundle.main.url(forResource: scriptName, withExtension: "js")!, encoding: .utf8)
                    let code = origin * 13 + index
                    let timing = Diagnostics.shared.begin(operation: true)
                    Diagnostics.shared.quantity(.mmsDiagnosticCase, UInt64(code), in: timing)
                    if index == 12 {
                        let hls = try String(contentsOf: Bundle.main.url(forResource: "ccclb-hls-1.7.5", withExtension: "js")!, encoding: .utf8)
                        // The bundle executes synchronously before the probe in the same content world.
                        script = hls + "\n;" + script
                    }
                    try Task.checkCancellation()
                    let result = await evaluate(script, arguments: ["variant": variant, "manifest": server.root + "/mms.m3u8", "expectedOrigin": origin == 1 ? server.root : "null"], in: worker, world: world)
                    record(result, timing: timing)
                    worker.removeFromSuperview(); self.view = nil
                }
            }
            status = "Đã ghi MMS vào TRACE · chưa xác nhận tương thích"
        } catch { status = "Đã dừng chẩn đoán MMS" }
    }
    private func evaluate(_ script: String, arguments: [String: Any], in view: WKWebView, world: WKContentWorld) async -> [String: Any]? {
        await withCheckedContinuation { (continuation: CheckedContinuation<[String: Any]?, Never>) in
            var finished = false
            let finish: ([String: Any]?) -> Void = { value in
                guard !finished else { return }; finished = true; continuation.resume(returning: value)
            }
            let timeout = DispatchWorkItem { finish(nil) }
            pending = { timeout.cancel(); finish(nil) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timeout)
            view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: world,
                                     completionHandler: { (result: Result<Any, Error>) in
                timeout.cancel()
                finish((try? result.get()) as? [String: Any])
            })
        }
    }
    private func record(_ result: [String: Any]?, timing: Diagnostics.Timing?) {
        let names = ["constructed", "objectURLCreated", "sourceAssigned", "loadCalled", "sourceopen", "sourceclose",
                     "MEDIA_ATTACHED", "metadata", "manifestParsed", "segmentBuffered", "cleaned", "playRejected"]
        for event in result?["events"] as? [[String: Any]] ?? [] {
            if let name = event["event"] as? String, let index = names.firstIndex(of: name) {
                Diagnostics.shared.quantity(.mmsDiagnosticEvent, UInt64(index) + UInt64(max(0, min(12000, event["ms"] as? Int ?? 0))) * 100, in: timing)
            }
        }
        var bits: UInt64 = result == nil ? 1 : 0
        for (i, key) in ["mms", "mse", "opened", "supported", "decoded", "canvas", "closedAfterDetach"].enumerated() {
            if result?[key] as? Bool == true { bits |= 1 << (i + 1) }
        }
        if result?["exception"] != nil { bits |= 256 }
        if result?["originMatches"] as? Bool == true { bits |= 512 }
        let observed = Set((result?["events"] as? [[String: Any]] ?? []).compactMap { $0["event"] as? String })
        for (i, event) in ["metadata", "segmentBuffered", "MEDIA_ATTACHED", "hlsError", "playRejected", "sourceclose", "sourceopen"].enumerated() {
            if observed.contains(event) { bits |= 1 << (i + 10) }
        }
        let state = UInt64(max(0, result?["readyState"] as? Int ?? 0))
            + UInt64(max(0, result?["networkState"] as? Int ?? 0)) * 10
            + UInt64(max(0, result?["mediaError"] as? Int ?? 0)) * 100
        Diagnostics.shared.quantity(.mmsDiagnosticState, state, in: timing)
        Diagnostics.shared.quantity(.mmsDiagnosticResult, bits, in: timing)
    }
}

struct MMSDiagnosticPanel: View {
    let selectedMode: DiagnosticsMode
    @StateObject private var runner = MMSDiagnostic()
    var body: some View {
        VStack {
            Text(runner.status)
            MMSDiagnosticHost(runner: runner, selectedMode: selectedMode)
        }
        .navigationTitle("MMS DEVICE DIAGNOSTIC")
        .onDisappear { runner.stop() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in runner.stop() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in runner.stop() }
    }
}
private struct MMSDiagnosticHost: UIViewRepresentable {
    let runner: MMSDiagnostic
    let selectedMode: DiagnosticsMode
    func makeUIView(context: Context) -> UIView {
        let host = UIView(); DispatchQueue.main.async { runner.restoreMode = selectedMode; runner.start(in: host) }; return host
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
#endif
