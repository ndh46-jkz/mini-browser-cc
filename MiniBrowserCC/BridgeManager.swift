import Foundation
import WebKit
import UIKit

final class BridgeManager: NSObject, WKScriptMessageHandler {
    static let handlerName = "miniCCBridge"

    weak var webView: WKWebView?
    weak var store: BrowserStore?
    var onOpenExternal: ((String, Bool) -> Void)?
    var onShareFile: ((URL) -> Void)?

    private var kvURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Extensions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("ext_kv.json")
    }

    private var exportsDir: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Exports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var xamvnBundleURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Extensions/xamvn/xamvn_bundle.js")
    }

    static func installedXamvnInfo() -> String? {
        let url = xamvnBundleURL
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64 else {
            return nil
        }
        let kb = Double(size) / 1024.0
        if let mod = attrs[.modificationDate] as? Date {
            let df = DateFormatter()
            df.dateFormat = "dd/MM HH:mm"
            return String(format: "Đã cài (%.1f KB · %@)", kb, df.string(from: mod))
        }
        return String(format: "Đã cài (%.1f KB)", kb)
    }

    @discardableResult
    static func importXamvnBundle(from sourceURL: URL) -> Result<String, Error> {
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: sourceURL)
            let dest = xamvnBundleURL
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: dest, options: .atomic)
            let kb = Double(data.count) / 1024.0
            return .success(String(format: "Đã nhập xamvn_bundle.js (%.1f KB).", kb))
        } catch {
            return .failure(error)
        }
    }

    func injectExtensionsIfNeeded(into webView: WKWebView, for url: URL) {
        guard let host = url.host?.lowercased(), host.contains("xamvn") else { return }
        self.webView = webView

        let envDict: [String: Any] = [
            "version": "0.2.1",
            "hasBridge": true,
            "platform": "ios-wkwebview",
            "activeProviders": KeychainStore.shared.activeProviders(),
            "safeAreaBottom": 0
        ]
        if let envData = try? JSONSerialization.data(withJSONObject: envDict),
           let envJSON = String(data: envData, encoding: .utf8) {
            webView.evaluateJavaScript("window.__MINICC_ENV__ = \(envJSON);", completionHandler: nil)
        }

        guard let bundleScript = try? String(contentsOf: Self.xamvnBundleURL, encoding: .utf8),
              !bundleScript.isEmpty else {
            return
        }
        webView.evaluateJavaScript(bundleScript) { [weak self, weak webView] _, _ in
            guard let wv = webView else { return }
            self?.applyCompactLightningTrigger(to: wv)
        }
    }

    /// Thu gọn nút nổi #xmcc-pill của xamvn_bundle.js thành icon tròn tia sét ⚡ kèm chấm xanh gọn gàng.
    private func applyCompactLightningTrigger(to webView: WKWebView) {
        let compactJS = """
        (() => {
            if (!document.getElementById('minicc-xamvn-compact-css')) {
                const st = document.createElement('style');
                st.id = 'minicc-xamvn-compact-css';
                st.textContent = `
                    #xmcc-pill {
                        width: 42px !important;
                        height: 42px !important;
                        min-width: 42px !important;
                        min-height: 42px !important;
                        padding: 0 !important;
                        border-radius: 50% !important;
                        font-size: 0 !important;
                        line-height: 0 !important;
                        overflow: visible !important;
                        display: flex !important;
                        align-items: center !important;
                        justify-content: center !important;
                        background: #111827 !important;
                        border: 1px solid rgba(255,255,255,0.22) !important;
                        right: 14px !important;
                        bottom: 18px !important;
                    }
                    #xmcc-pill::before {
                        content: "⚡";
                        font-size: 18px;
                        line-height: 1;
                    }
                    #xmcc-pill::after {
                        content: "";
                        position: absolute;
                        top: 1px;
                        right: 1px;
                        width: 9px;
                        height: 9px;
                        border-radius: 50%;
                        background: #22c55e;
                        border: 1.5px solid #111827;
                    }
                `;
                document.head.appendChild(st);
            }
        })();
        """
        webView.evaluateJavaScript(compactJS, completionHandler: nil)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.handlerName,
              message.frameInfo.isMainFrame,
              let senderHost = message.frameInfo.request.url?.host?.lowercased(),
              senderHost.contains("xamvn"),
              let body = message.body as? [String: Any],
              let reqID = body["id"] as? String,
              let action = body["action"] as? String else {
            return
        }
        let payload = body["payload"] as? [String: Any] ?? [:]

        switch action {
        case "ping":
            sendCallback(id: reqID, ok: true, data: [
                "version": "0.2.1",
                "providers": KeychainStore.shared.activeProviders()
            ])

        case "ai_request":
            let providerRaw = (payload["provider"] as? String) ?? "google_ai_studio"
            let provider = AIProvider(rawValue: providerRaw) ?? .googleAIStudio
            let model = (payload["model"] as? String) ?? ""
            let system = (payload["system"] as? String) ?? ""
            let prompt = (payload["prompt"] as? String) ?? ""
            let rawMaxTokens = (payload["maxTokens"] as? Int) ?? 2048
            let maxTokens = min(max(rawMaxTokens, 1), 8192)

            let req = AIRequestPayload(
                provider: provider,
                model: model,
                system: system,
                prompt: prompt,
                maxTokens: maxTokens
            )
            AIClient.shared.execute(req) { [weak self] result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let res):
                        var data: [String: Any] = ["text": res.text]
                        if let usage = res.usage { data["usage"] = usage }
                        self?.sendCallback(id: reqID, ok: true, data: data)
                    case .failure(let err):
                        self?.sendCallback(id: reqID, ok: false, error: err.localizedDescription)
                    }
                }
            }

        case "save_export":
            let rawName = (payload["filename"] as? String) ?? "export_\(Int(Date().timeIntervalSince1970)).md"
            var safeName = (rawName as NSString).lastPathComponent
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "\\", with: "_")
                .replacingOccurrences(of: "..", with: "_")
                .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r\n"))
            if safeName.isEmpty {
                safeName = "export_\(Int(Date().timeIntervalSince1970)).md"
            }
            let content = (payload["content"] as? String) ?? ""
            let baseDir = exportsDir.standardizedFileURL.resolvingSymlinksInPath()
            let fileURL = baseDir.appendingPathComponent(safeName).standardizedFileURL.resolvingSymlinksInPath()
            guard fileURL.path.hasPrefix(baseDir.path + "/") else {
                sendCallback(id: reqID, ok: false, error: "Tên file không hợp lệ.")
                return
            }
            do {
                try content.write(to: fileURL, atomically: true, encoding: .utf8)
                onShareFile?(fileURL)
                sendCallback(id: reqID, ok: true, data: [
                    "savedPath": "Documents/Exports/\(safeName)",
                    "shared": true
                ])
            } catch {
                sendCallback(id: reqID, ok: false, error: error.localizedDescription)
            }

        case "open_external":
            let urlStr = (payload["url"] as? String) ?? ""
            let newTab = (payload["newTab"] as? Bool) ?? true
            if !urlStr.isEmpty {
                DispatchQueue.main.async {
                    self.onOpenExternal?(urlStr, newTab)
                }
            }
            sendCallback(id: reqID, ok: true, data: ["opened": true])

        case "set_badge":
            let visible = (payload["visible"] as? Bool) ?? false
            let text = (payload["text"] as? String) ?? ""
            DispatchQueue.main.async {
                self.store?.extensionBadgeVisible = visible
                self.store?.extensionBadgeText = text
            }
            sendCallback(id: reqID, ok: true, data: ["ok": true])

        case "get_storage":
            let key = (payload["key"] as? String) ?? ""
            let kv = loadKV()
            if let val = kv[key] {
                sendCallback(id: reqID, ok: true, data: ["value": val])
            } else {
                sendCallback(id: reqID, ok: true, data: ["value": NSNull()])
            }

        case "set_storage":
            let key = (payload["key"] as? String) ?? ""
            var kv = loadKV()
            if let val = payload["value"] as? String {
                kv[key] = val
            } else {
                kv.removeValue(forKey: key)
            }
            saveKV(kv)
            sendCallback(id: reqID, ok: true, data: ["ok": true])

        default:
            sendCallback(id: reqID, ok: false, error: "Action không được hỗ trợ: \(action)")
        }
    }

    private func sendCallback(id: String, ok: Bool, data: [String: Any]? = nil, error: String? = nil) {
        let envelope: [String: Any] = [
            "ok": ok,
            "data": data ?? [:],
            "error": error as Any
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: envelope),
              let jsonString = String(data: jsonData, encoding: .utf8) else { return }
        let escapedID = id.replacingOccurrences(of: "'", with: "\\'")
        let js = "window.__miniCCCallback && window.__miniCCCallback('\(escapedID)', \(jsonString));"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func loadKV() -> [String: String] {
        guard let data = try? Data(contentsOf: kvURL),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return dict
    }

    private func saveKV(_ dict: [String: String]) {
        if let data = try? JSONEncoder().encode(dict) {
            try? data.write(to: kvURL, options: .atomic)
        }
    }
}