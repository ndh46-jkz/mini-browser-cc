#if MMS_DEVICE_DIAGNOSTIC
import SwiftUI
import WebKit
import Network

// Fixed local routes only. Listener and connections live for this explicit diagnostic run.
@MainActor
private final class MMSFixtureServer {
    let listener: NWListener
    var connections: [NWConnection] = []
    var ready = false
    private var stopped = false
    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.stateUpdateHandler = { [weak self] state in
            guard case .ready = state else { return }
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                self.ready = true
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self, !self.stopped else {
                    connection.cancel()
                    return
                }
                self.accept(connection)
            }
        }
        listener.start(queue: .main)
    }
    var root: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)" }
    func accept(_ connection: NWConnection) {
        guard connections.count < 100 else { connection.cancel(); return }
        connections.append(connection)
        connection.start(queue: .main)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self else { connection.cancel(); return }
            let path = String(data: data ?? Data(), encoding: .utf8)?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            var body = Data(); var mime = "text/plain"; var status = "404 Not Found"
            if ["/probe", "/plain"].contains(path) {
                let csp = path == "/plain" ? "" : "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; media-src https: http: blob:; connect-src https: http:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'\">"
                body = Data(Self.html.replacingOccurrences(of: "<body", with: csp + "<body").utf8); mime = "text/html"; status = "200 OK"
            } else if ["/mms.m3u8", "/mms0.ts", "/mms1.ts", "/mms2.ts"].contains(path) {
                let name = String(path.dropFirst()) as NSString
                if let url = Bundle.main.url(forResource: name.deletingPathExtension, withExtension: name.pathExtension),
                   let bytes = try? Data(contentsOf: url) {
                    body = bytes; mime = path.hasSuffix("m3u8") ? "application/vnd.apple.mpegurl" : "video/mp2t"; status = "200 OK"
                }
            }
            let header = "HTTP/1.1 \(status)\r\nContent-Type: \(mime)\r\nContent-Length: \(body.count)\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
    func stop() {
        stopped = true
        listener.cancel()
        connections.forEach { $0.cancel() }
        connections.removeAll()
    }
    static let html = "<!doctype html><meta name='viewport' content='width=device-width,initial-scale=1'><meta name='referrer' content='no-referrer'><body style='margin:0;background:#000'><video id='v' muted playsinline preload='auto' disablepictureinpicture controlslist='noremoteplayback' style='display:block;width:100%;height:100vh;object-fit:contain'></video>"
}

@MainActor
final class MMSDiagnostic: ObservableObject {
    @Published var status = "DEVICE DIAGNOSTIC"
    var restoreMode: DiagnosticsMode = .off
    private var task: Task<Void, Never>?
    private var server: MMSFixtureServer?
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
            let server = try MMSFixtureServer(); self.server = server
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
                    if origin == 0 { worker.loadHTMLString(MMSFixtureServer.html.replacingOccurrences(of: "<body", with: csp + "<body"), baseURL: nil) }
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
