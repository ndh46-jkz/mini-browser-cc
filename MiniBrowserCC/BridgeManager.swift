import Foundation
import WebKit

final class BridgeManager: NSObject, WKScriptMessageHandler {
    static let handlerName = "miniCCBridge"

    weak var webView: WKWebView?
    weak var store: BrowserStore?
    var onOpenExternal: ((URL, Bool) -> Void)?
    var onTrustRequest: ((ExtensionDocument?) -> Void)?
    private let tabID: UUID
    private let trust = ExtensionTrust()
    private var document: ExtensionDocument?
    private var injected = false
    private static var activeAIRequests = 0
    private static var lastAIRequest: TimeInterval = 0
    private static let fileQueue = DispatchQueue(label: "local.minibrowser.cc.extension-storage", qos: .utility)
    private static var pendingFileRequests = 0
    private static let maxStorageBytes = 16 * 1024 * 1024

    init(tabID: UUID) {
        self.tabID = tabID
    }
    var onShareFile: ((URL) -> Void)?

    private static var kvURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Extensions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("ext_kv.json")
    }

    private static var exportsDir: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Exports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var xamvnBundleURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Extensions/xamvn/xamvn_bundle.js")
    }

    private(set) static var installedBundleRevision: UInt64 = 0
    private static var cachedBundleState: (loaded: Bool, result: Result<InstalledExtensionBundle, ExtensionManifestError>?) = (false, nil)

    static func invalidateManifestCache() {
        installedBundleRevision &+= 1
        cachedBundleState = (false, nil)
    }

    /// Loads, validates, and caches an immutable (revision, script, manifest) snapshot once.
    /// External file edits in Documents do NOT alter the running snapshot until app restart or explicit re-import.
    static func installedBundle() -> Result<InstalledExtensionBundle, ExtensionManifestError>? {
        if cachedBundleState.loaded { return cachedBundleState.result }
        guard FileManager.default.fileExists(atPath: xamvnBundleURL.path) else {
            cachedBundleState = (true, nil)
            return nil
        }
        guard let data = try? Data(contentsOf: xamvnBundleURL),
              let script = String(data: data, encoding: .utf8) else {
            let failure: Result<InstalledExtensionBundle, ExtensionManifestError> = .failure(.invalidEncoding)
            cachedBundleState = (true, failure)
            return failure
        }
        let parsed = ExtensionOriginManifest.makeBundle(script: script, revision: installedBundleRevision)
        cachedBundleState = (true, parsed)
        return parsed
    }

    static func installedManifest() -> Result<ExtensionManifestResult, ExtensionManifestError>? {
        installedBundle().map { $0.map(\.manifest) }
    }

    static func isEligibleOriginURL(_ urlString: String, trust: ExtensionTrust = ExtensionTrust()) -> Bool {
        guard let url = URL(string: urlString),
              let origin = ExtensionOrigin(url: url),
              case .success(let bundle)? = installedBundle() else { return false }
        return ExtensionOriginManifest.isEligible(origin: origin, manifest: bundle.manifest, trust: trust)
    }

    static func installedXamvnInfo() -> String? {
        let url = xamvnBundleURL
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64 else {
            return nil
        }
        let kb = Double(size) / 1024.0
        let modeNote: String
        switch installedManifest() {
        case .success(.declaredSiteIDs(let siteIDs)):
            modeNote = "\(siteIDs.count) site ID"
        case .success(.legacyNoHeader):
            modeNote = "legacy"
        case .failure:
            modeNote = "lỗi header"
        case nil:
            modeNote = "không đọc được"
        }
        if let mod = attrs[.modificationDate] as? Date {
            let df = DateFormatter()
            df.dateFormat = "dd/MM HH:mm"
            return String(format: "Đã cài (%.1f KB · %@ · %@)", kb, modeNote, df.string(from: mod))
        }
        return String(format: "Đã cài (%.1f KB · %@)", kb, modeNote)
    }

    @discardableResult
    static func importXamvnBundle(from sourceURL: URL) -> Result<String, Error> {
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }
        do {
            let data = try DataBackup.coordinatedRead(sourceURL) { try Data(contentsOf: $0) }
            guard let script = String(data: data, encoding: .utf8) else {
                return .failure(ExtensionManifestError.invalidEncoding)
            }
            let manifest: ExtensionManifestResult
            switch ExtensionOriginManifest.parse(script) {
            case .success(let parsed):
                manifest = parsed
            case .failure(let error):
                // Fail closed: do NOT overwrite currently installed bundle or bump revision on invalid import.
                return .failure(error)
            }
            let dest = xamvnBundleURL
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: dest, options: .atomic)
            // Publish new immutable snapshot + advance revision ONLY after atomic write succeeds.
            let nextRevision = installedBundleRevision &+ 1
            let bundle = InstalledExtensionBundle(revision: nextRevision, script: script, manifest: manifest)
            installedBundleRevision = nextRevision
            cachedBundleState = (true, .success(bundle))
            let kb = Double(data.count) / 1024.0
            switch manifest {
            case .declaredSiteIDs(let siteIDs):
                return .success(String(format: "Đã nhập xenforo.js (%.1f KB · %d site ID hợp lệ).", kb, siteIDs.count))
            case .legacyNoHeader:
                return .success(String(format: "Đã nhập xenforo.js legacy (%.1f KB). Chỉ chạy trên origin đã cấp quyền trước đó.", kb))
            }
        } catch {
            return .failure(error)
        }
    }

    private var previousPage: (document: ExtensionDocument, injected: Bool)?

    func beginNavigation() {
        if let document { previousPage = (document, injected) }
        document = nil
        injected = false
        onTrustRequest?(nil)
    }

    func resumePreviousPage() {
        guard let page = previousPage else { return }
        previousPage = nil
        document = page.document
        guard isCurrent(page.document) else {
            invalidateDocument()
            return
        }
        injected = page.injected
        if !injected {
            if trust.allows(page.document.origin) {
                inject(page.document)
            } else {
                onTrustRequest?(page.document)
            }
        }
    }

    func invalidateDocument() {
        previousPage = nil
        document = nil
        injected = false
        onTrustRequest?(nil)
    }

    func pageDidFinish() {
        if let existing = document, existing.bundleRevision != Self.installedBundleRevision {
            invalidateDocument()
        }
        guard document == nil, let url = webView?.url,
              let origin = ExtensionOrigin(url: url),
              case .success(let manifest)? = Self.installedManifest(),
              ExtensionOriginManifest.isEligible(origin: origin, manifest: manifest, trust: trust) else { return }
        let candidate = ExtensionDocument(origin: origin, bundleRevision: Self.installedBundleRevision)
        document = candidate
        if trust.allows(origin) {
            inject(candidate)
        } else {
            onTrustRequest?(candidate)
        }
    }

    func approve(_ candidate: ExtensionDocument) -> Bool {
        if let existing = document, existing.bundleRevision != Self.installedBundleRevision {
            invalidateDocument()
            return false
        }
        guard isCurrent(candidate), isActiveTab else { return false }
        trust.approve(candidate.origin)
        return true
    }

    func applyTrust(for origin: ExtensionOrigin) {
        if let existing = document, existing.bundleRevision != Self.installedBundleRevision {
            invalidateDocument()
            return
        }
        guard let document, document.origin == origin, isCurrent(document), trust.allows(origin) else { return }
        onTrustRequest?(nil)
        inject(document)
    }

    private var isActiveTab: Bool {
        store?.activeTabID == tabID && store?.presentedTabID == tabID && store?.activeTab?.isHome == false
    }

    private func isCurrent(_ candidate: ExtensionDocument) -> Bool {
        guard document == candidate,
              case .success(let bundle)? = Self.installedBundle(),
              ExtensionOriginManifest.admits(document: candidate, bundle: bundle, trust: trust),
              let url = webView?.url,
              ExtensionOrigin(url: url) == candidate.origin,
              store?.tab(withID: tabID)?.isHome == false,
              store?.pendingDeletedIDs.contains(tabID) == false else { return false }
        return true
    }

    private func inject(_ candidate: ExtensionDocument) {
        // Inject ONLY the exact validated script bytes bound to candidate's snapshot (no second disk read).
        guard !injected,
              case .success(let bundle)? = Self.installedBundle(),
              ExtensionOriginManifest.admits(document: candidate, bundle: bundle, trust: trust),
              isCurrent(candidate),
              let webView else { return }
        let bundleScript = bundle.script
        guard !bundleScript.isEmpty else { return }
        let environment: [String: Any] = [
            "version": "0.2.1",
            "hasBridge": true,
            "platform": "ios-wkwebview",
            "activeProviders": KeychainStore.shared.activeProviders(),
            "safeAreaBottom": 0
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: [candidate.origin.address,
                                                                      candidate.id.uuidString,
                                                                      environment]),
              let context = String(data: data, encoding: .utf8) else { return }
        // Keep the bundle at script scope for compatibility. Check the origin again
        // inside the renderer because evaluation crosses a process boundary.
        injected = true
        webView.evaluateJavaScript("""
            (([origin, documentID, environment]) => {
                if (location.origin !== origin) throw new Error("Extension origin changed");
                // Stamp the existing XenForo API at send time, before WebKit queues it.
                // Keep the original bound method across BFCache reinjection.
                const handler = window.webkit.messageHandlers.miniCCBridge;
                const send = handler.__miniCCSend || handler.postMessage.bind(handler);
                if (!handler.__miniCCSend) Object.defineProperty(handler, "__miniCCSend", { value: send });
                const post = body => send({ ...body, documentID });
                Object.defineProperty(handler, "postMessage", { configurable: true, value: post });
                if (window.webkit.messageHandlers.miniCCBridge.postMessage !== post)
                    throw new Error("Bridge unavailable");
                // Retain the JS wrapper for this document even if the bundle
                // fetches the message handler afresh after a GC cycle.
                window.__miniCCTransport = handler;
                window.__MINICC_ENV__ = environment;
                window.__miniCCDocumentID = documentID;
            })(\(context));
            \(bundleScript)
            """) { [weak self] _, error in
            guard let self, self.isCurrent(candidate) else { return }
            if error == nil {
                self.applyCompactLightningTrigger(candidate)
            } else {
                self.injected = false
            }
        }
    }

    /// Thu gọn nút nổi #xmcc-pill của xamvn_bundle.js thành icon tròn tia sét ⚡ kèm chấm xanh gọn gàng.
    private func applyCompactLightningTrigger(_ candidate: ExtensionDocument) {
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
        evaluate(compactJS, for: candidate)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let sender = message.frameInfo.securityOrigin
        guard message.name == Self.handlerName, message.webView === webView,
              message.frameInfo.isMainFrame, injected, let document, isCurrent(document),
              ExtensionOrigin(scheme: sender.protocol, host: sender.host,
                              port: sender.port == 0 ? nil : sender.port) == document.origin,
              let body = message.body as? [String: Any],
              document.permits(body["documentID"] as? String, current: self.document, trust: trust),
              let reqID = body["id"] as? String, !reqID.isEmpty, reqID.utf8.count <= 1024,
              let action = body["action"] as? String, action.utf8.count <= 32 else { return }
        let operation = Diagnostics.shared.begin(operation: true)
        let dispatch = Diagnostics.shared.begin(in: operation)
        defer {
            Diagnostics.shared.end(.bridgeDispatch, dispatch)
            Diagnostics.shared.quantity(.bridgePending, UInt64(Self.activeAIRequests + Self.pendingFileRequests))
        }
        let payload = (body["payload"] as? [String: Any]) ?? [:]
        handle(action, payload: payload) { [weak self] ok, data, error in
            Diagnostics.shared.end(.bridgeAsync, operation)
            if !ok { Diagnostics.shared.point(.bridgeFailure, in: operation) }
            self?.sendCallback(id: reqID, ok: ok, data: data, error: error, for: document)
        }
    }

    private typealias Reply = (Bool, [String: Any], String?) -> Void

    private func handle(_ action: String, payload: [String: Any], reply: @escaping Reply) {
        switch action {
        case "ping":
            reply(true, [
                "version": "0.2.1",
                "providers": KeychainStore.shared.activeProviders()
            ], nil)

        case "ai_request":
            let providerRaw = (payload["provider"] as? String) ?? "google_ai_studio"
            guard payload["provider"] == nil || payload["provider"] is String,
                  let provider = AIProvider(rawValue: providerRaw) else {
                reply(false, [:], "Nhà cung cấp AI không hợp lệ.")
                return
            }
            let model = (payload["model"] as? String) ?? ""
            let system = (payload["system"] as? String) ?? ""
            let prompt = (payload["prompt"] as? String) ?? ""
            let rawMaxTokens = (payload["maxTokens"] as? Int) ?? 2048
            guard model.utf8.count <= 256, system.utf8.count <= 128 * 1024,
                  prompt.utf8.count <= 512 * 1024 else {
                reply(false, [:], "Yêu cầu AI quá lớn.")
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            guard Self.activeAIRequests < 2,
                  Self.lastAIRequest == 0 || now - Self.lastAIRequest >= 1 else {
                reply(false, [:], "Đang có yêu cầu AI. Hãy thử lại sau.")
                return
            }
            Self.activeAIRequests += 1
            Self.lastAIRequest = now
            let req = AIRequestPayload(provider: provider, model: model, system: system,
                                       prompt: prompt, maxTokens: min(max(rawMaxTokens, 1), 8192))
            AIClient.shared.execute(req) { result in
                DispatchQueue.main.async {
                    Self.activeAIRequests -= 1
                    switch result {
                    case .success(let res):
                        var data: [String: Any] = ["text": res.text]
                        if let usage = res.usage { data["usage"] = usage }
                        reply(true, data, nil)
                    case .failure(let err):
                        reply(false, [:], err.localizedDescription)
                    }
                }
            }

        case "save_export":
            guard isActiveTab, let candidate = document else {
                reply(false, [:], "Hãy mở tab nguồn để xuất tệp.")
                return
            }
            let rawName = (payload["filename"] as? String) ?? ""
            guard let content = payload["content"] as? String else {
                reply(false, [:], "Thiếu nội dung xuất.")
                return
            }
            guard rawName.utf8.count <= 240, content.utf8.count <= 4 * 1024 * 1024 else {
                reply(false, [:], "Tệp xuất quá lớn.")
                return
            }
            enqueueFileWork(reply: reply) {
                let fileURL = try Self.saveExport(name: rawName, content: content)
                return { [weak self] in
                    guard let self, self.canDeliver(candidate) else {
                        // Settle native accounting. sendCallback independently gates delivery.
                        reply(false, [:], "Trang nguồn không còn khả dụng.")
                        return
                    }
                    let shared = self.isActiveTab && self.onShareFile != nil
                    if shared { self.onShareFile?(fileURL) }
                    reply(true, ["savedPath": "Documents/Exports/\(fileURL.lastPathComponent)", "shared": shared], nil)
                }
            }

        case "open_external":
            guard isActiveTab, let raw = payload["url"] as? String, raw.utf8.count <= 8192,
                  let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http",
                  url.host?.isEmpty == false, url.user == nil, url.password == nil,
                  let open = onOpenExternal else {
                reply(false, [:], "Cần địa chỉ web hợp lệ và tab nguồn đang mở.")
                return
            }
            reply(true, ["opened": true], nil)
            open(url, (payload["newTab"] as? Bool) ?? true)

        case "set_badge":
            guard isActiveTab, let store else {
                reply(false, [:], "Hãy mở tab nguồn.")
                return
            }
            store.extensionBadgeVisible = (payload["visible"] as? Bool) ?? false
            store.extensionBadgeText = String(((payload["text"] as? String) ?? "").prefix(256))
            reply(true, ["ok": true], nil)

        case "get_storage", "set_storage":
            guard let key = payload["key"] as? String, !key.isEmpty,
                  action != "set_storage" || payload["value"] != nil else {
                reply(false, [:], "Thiếu khóa hoặc giá trị.")
                return
            }
            let value = payload["value"] as? String
            guard key.utf8.count <= 1024, (value?.utf8.count ?? 0) <= 4 * 1024 * 1024,
                  payload["value"] == nil || payload["value"] is NSNull || value != nil else {
                reply(false, [:], "Dữ liệu lưu không hợp lệ hoặc quá lớn.")
                return
            }
            enqueueFileWork(reply: reply) {
                var kv = try Self.loadKV()
                if action == "get_storage" {
                    let stored: Any = kv[key].map { $0 as Any } ?? NSNull()
                    return { reply(true, ["value": stored], nil) }
                }
                kv[key] = value
                let bytes = try JSONEncoder().encode(kv)
                guard bytes.count <= Self.maxStorageBytes else { throw FileError.tooLarge }
                try bytes.write(to: Self.kvURL, options: .atomic)
                return { reply(true, ["ok": true], nil) }
            }

        default:
            reply(false, [:], "Thao tác extension không được hỗ trợ.")
        }
    }

    private func canDeliver(_ candidate: ExtensionDocument) -> Bool {
        injected && isCurrent(candidate) &&
            candidate.permits(candidate.id.uuidString, current: document, trust: trust)
    }

    private func evaluate(_ script: String, arguments: [String: Any] = [:], for candidate: ExtensionDocument) {
        guard canDeliver(candidate), let webView else { return }
        var arguments = arguments
        arguments["origin"] = candidate.origin.address
        arguments["documentID"] = candidate.id.uuidString
        webView.callAsyncJavaScript("""
            if (location.origin !== origin || window.__miniCCDocumentID !== documentID) return;
            \(script)
            """, arguments: arguments, in: nil, in: .page, completionHandler: nil)
    }

    private func sendCallback(id: String, ok: Bool, data: [String: Any], error: String?, for candidate: ExtensionDocument) {
        let envelope: [String: Any] = ["ok": ok, "data": data, "error": error.map { $0 as Any } ?? NSNull()]
        evaluate("window.__miniCCCallback?.(requestID, envelope);",
                 arguments: ["requestID": id, "envelope": envelope], for: candidate)
    }

    private enum FileError: Error { case tooLarge, invalidPath }

    private func enqueueFileWork(reply: @escaping Reply, _ work: @escaping () throws -> (() -> Void)) {
        guard Self.pendingFileRequests < 8 else {
            reply(false, [:], "Extension đang xử lý tệp. Hãy thử lại sau.")
            return
        }
        // Admission commits the bounded, serial file operation. Navigation
        // cancels document delivery and sharing, never rolls back an accepted write.
        Self.pendingFileRequests += 1
        Self.fileQueue.async {
            let completion: () -> Void
            do {
                completion = try work()
            } catch {
                completion = { reply(false, [:], "Không thể xử lý tệp extension hoặc dữ liệu quá lớn.") }
            }
            DispatchQueue.main.async {
                Self.pendingFileRequests -= 1
                completion()
            }
        }
    }

    private static func loadKV() throws -> [String: String] {
        let file: FileHandle
        do {
            file = try FileHandle(forReadingFrom: kvURL)
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        }
        defer { try? file.close() }
        let data = try file.read(upToCount: maxStorageBytes + 1) ?? Data()
        guard data.count <= maxStorageBytes else { throw FileError.tooLarge }
        return try JSONDecoder().decode([String: String].self, from: data)
    }

    private static func saveExport(name: String, content: String) throws -> URL {
        var safeName = (name as NSString).lastPathComponent
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "..", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r\n"))
        if safeName.isEmpty {
            safeName = "export_\(Int(Date().timeIntervalSince1970)).md"
        }
        let directory = exportsDir.standardizedFileURL.resolvingSymlinksInPath()
        let destination = directory.appendingPathComponent(safeName).standardizedFileURL.resolvingSymlinksInPath()
        guard destination.path.hasPrefix(directory.path + "/") else { throw FileError.invalidPath }
        try content.write(to: destination, atomically: true, encoding: .utf8)
        return destination
    }
}
