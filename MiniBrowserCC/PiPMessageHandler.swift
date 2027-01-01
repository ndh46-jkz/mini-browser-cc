// MiniCC — PiPMessageHandler.swift (split from WebViewContainer.swift; PiPLogger removed)
import Foundation
import WebKit

final class PiPMessageHandler: NSObject, WKScriptMessageHandler {
    static let handlerName = "miniccPiP"
    static let world = WKContentWorld.world(name: "MiniCC.Media")
    let tabID: UUID
    weak var pool: WebViewPool?
    weak var store: BrowserStore?
    private var pendingOwners: [PiPSource: UInt64] = [:]

    private static let diagMessages: [String: String] = [
        "no_video": "Không tìm thấy video trong khung này",
        "unsupported": "Web/video này không hỗ trợ PiP",
        "ios_denied": "iOS từ chối bật PiP",
        "pip_started": "Đã bật PiP",
        "auto_pip_failed": "iOS không cho tự chuyển PiP từ toàn màn hình"
    ]

    init(tabID: UUID, pool: WebViewPool, store: BrowserStore) {
        self.tabID = tabID
        self.pool = pool
        self.store = store
    }

    static func preferences(_ store: BrowserStore) -> String {
        "window.__miniccAutoPiP = \(store.autoPiPOnFullscreen); window.__miniccPiPSpeed2x = \(store.pipSpeed2x);"
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let view = message.webView, let pool, pool.mountedWebView(for: tabID) === view,
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }
        switch type {
        case "queryState":
            guard let store else { return }
            view.evaluateJavaScript(Self.preferences(store), in: message.frameInfo, in: Self.world, completionHandler: nil)
        case "frameReady":
            if let hasVideo = body["hasVideo"] as? Bool, hasVideo {
                let reason = (body["reason"] as? String) ?? "scan"
                let safeReason = (reason == "play" || reason == "scan") ? reason : "scan"
                pool.recordVideoFrame(message.frameInfo, for: tabID, reason: safeReason,
                                      document: body["documentToken"] as? String, score: body["score"] as? Int ?? 0)
            }
        case "pipState":
            guard let active = body["active"] as? Bool,
                  let document = body["documentToken"] as? String, !document.isEmpty,
                  let video = body["videoToken"] as? Int, video > 0 else { return }
            let source = PiPSource(tabID: tabID, document: document, video: video)
            if active {
                let request = pool.beginPiPVerification()
                let epoch = pool.navigationEpoch(for: tabID)
                pendingOwners[source] = request
                let timing = Diagnostics.shared.begin()
                view.evaluateJavaScript("window.__miniccPiPOwner?.() || ''", in: message.frameInfo, in: Self.world) { [weak self, weak view, weak pool] result in
                    defer { Diagnostics.shared.end(.pipVerification, timing) }
                    guard let self, self.pendingOwners[source] == request else { return }
                    self.pendingOwners.removeValue(forKey: source)
                    guard let view, let pool, pool.mountedWebView(for: source.tabID) === view,
                          pool.navigationEpoch(for: source.tabID) == epoch,
                          case .success(let value) = result, (value as? String) == "\(source.document):\(source.video)" else { return }
                    pool.acceptPiPOwner(source, request: request)
                }
            } else {
                pendingOwners.removeValue(forKey: source)
                pool.leavePiP(source)
            }
        case "videoNet":
            let playing = (body["playing"] as? Bool) ?? false
            let waiting = (body["waiting"] as? Bool) ?? false
            let buffered = body["buffered"] as? Double
            let host = (body["host"] as? String) ?? ""
            pool.onVideoNetState?(tabID, playing, waiting, buffered, host)
        case "diag":
            if let code = body["code"] as? String,
               let msg = Self.diagMessages[code] {
                if code != "auto_pip_failed" {
                    pool.emitDiagnostic(msg, for: tabID)
                }
            }
        default:
            break
        }
    }
}