import Foundation
import WebKit

enum MediaDiscovery {
    static let world = WKContentWorld.world(name: "MiniCC.MediaDiscovery")
    private static let script = Bundle.main.url(forResource: "CCCLBDiscovery", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    @preconcurrency @MainActor
    static func read(in view: WKWebView, mode: String, directType: String? = nil,
                     token: String = "", selection: Int = -1, blockedPatterns: [String] = [],
                     completion: @escaping @MainActor @Sendable (Result<Any, Error>) -> Void) {
        guard let script else { completion(.failure(CCCLBStop.worker)); return }
        view.callAsyncJavaScript(script, arguments: ["mode": mode, "directType": directType ?? "",
                                                     "token": token, "selection": selection,
                                                     "blockedPatterns": blockedPatterns],
                                 in: nil, in: world, completionHandler: completion)
    }

    static func httpURL(_ raw: String) -> URLComponents? {
        guard raw.utf8.count <= 4096, let parts = URLComponents(string: raw), let scheme = parts.scheme,
              ["https", "http"].contains(scheme), parts.host?.isEmpty == false,
              parts.user == nil, parts.password == nil else { return nil }
        return parts
    }

    static func isTemporary(_ raw: String) -> Bool {
        guard let parts = httpURL(raw) else { return true }
        return parts.query != nil || parts.fragment != nil
    }
}
