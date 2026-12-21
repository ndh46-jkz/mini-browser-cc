// MiniCC — PiPMessageHandler.swift (split from WebViewContainer.swift; PiPLogger removed)
import Foundation
import WebKit

final class PiPMessageHandler: NSObject, WKScriptMessageHandler {
    static let handlerName = "miniccPiP"
    let tabID: UUID
    weak var pool: WebViewPool?
    weak var store: BrowserStore?
    weak var webView: WKWebView?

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

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }
        switch type {
        case "queryState":
            let enabled = store?.autoPiPOnFullscreen ?? false
            let speed2x = store?.pipSpeed2x ?? false
            let js = "window.__miniccAutoPiP = \(enabled ? "true" : "false"); window.__miniccPiPSpeed2x = \(speed2x ? "true" : "false");"
            message.webView?.evaluateJavaScript(js, in: message.frameInfo, in: .page, completionHandler: nil)
        case "frameReady":
            if let hasVideo = body["hasVideo"] as? Bool, hasVideo {
                let reason = (body["reason"] as? String) ?? "scan"
                let safeReason = (reason == "play" || reason == "scan") ? reason : "scan"
                pool?.recordVideoFrame(message.frameInfo, for: tabID, reason: safeReason)
            }
        case "pipState":
            let active = (body["active"] as? Bool) ?? false
            pool?.setPiPActive(active, for: tabID)
        case "log":
            break
        case "videoNet":
            let playing = (body["playing"] as? Bool) ?? false
            let waiting = (body["waiting"] as? Bool) ?? false
            let buffered = body["buffered"] as? Double
            let host = (body["host"] as? String) ?? ""
            DispatchQueue.main.async { [weak self] in
                guard let self = self, let pool = self.pool else { return }
                pool.onVideoNetState?(self.tabID, playing, waiting, buffered, host)
            }
        case "diag":
            if let code = body["code"] as? String,
               let msg = Self.diagMessages[code] {
                if code != "auto_pip_failed" {
                    pool?.emitDiagnostic(msg, for: tabID)
                }
            }
        default:
            break
        }
    }
}