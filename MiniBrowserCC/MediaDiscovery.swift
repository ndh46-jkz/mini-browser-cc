import Foundation
#if canImport(WebKit)
import WebKit
#endif

enum MediaDiscovery {
    #if canImport(WebKit)
    static let world = WKContentWorld.world(name: "MiniCC.MediaDiscovery")
    private static let script = Bundle.main.url(forResource: "CCCLBDiscovery", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    // The 1.4.5.5 compatibility path uses the page world's DOM properties and
    // the original evaluateJavaScript entry point, independent of expanded discovery.
    static let lightweightDOM = """
        (() => {
            const urls = new Set();
            const elements = document.querySelectorAll('video, audio, source');
            for (let i = 0; i < Math.min(elements.length, 256) && urls.size < 64; i++) {
                const el = elements[i];
                const s = el.currentSrc || el.src;
                if (s && s.startsWith('http') && s.length <= 4096) urls.add(s);
            }
            return [...urls];
        })();
        """

    @preconcurrency @MainActor
    static func read(in view: WKWebView, mode: String, directType: String? = nil, frame: WKFrameInfo? = nil,
                     token: String = "", selection: Int = -1, blockedPatterns: [String] = [],
                     activeScan: Bool = false, previousURL: String = "",
                     completion: @escaping @MainActor @Sendable (Result<Any, Error>) -> Void) {
        guard let script else { completion(.failure(CCCLBStop.worker)); return }
        view.callAsyncJavaScript(script, arguments: ["mode": mode, "directType": directType ?? "",
                                                     "token": token, "selection": selection,
                                                     "blockedPatterns": blockedPatterns, "embedded": frame != nil,
                                                     "activeScan": activeScan, "previousURL": previousURL],
                                 in: frame, in: world, completionHandler: completion)
    }

    #endif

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

enum GetVideoStatus: Equatable {
    case idle, searching, found, empty, filtered, partial, partialTimeout, failed, stale, timedOut

    var message: String? {
        switch self {
        case .idle: return "Bấm dò lại để tìm video."
        case .searching, .found: return nil
        case .empty: return "Chưa tìm thấy URL media trên trang hiện tại."
        case .filtered: return "Các URL tìm được đều bị lọc bởi quy tắc chặn media."
        case .partial: return "Chỉ một đường dò trả kết quả. Bạn có thể dò lại."
        case .partialTimeout: return "Một đường dò hết thời gian. Các URL đã tìm được vẫn hiển thị."
        case .failed: return "WebKit không trả được kết quả dò media. Hãy thử lại."
        case .stale: return "Trang đã thay đổi. Hãy dò lại từ trang hiện tại."
        case .timedOut: return "Đã hết thời gian dò media. Hãy thử lại."
        }
    }
}

struct GetVideoResults {
    var dom: [String]?
    var expanded: [String]?
    var completed = 0
    var embedded: [String] = []

    func filtered(using patterns: [String], timedOut: Bool = false) -> (urls: [String], status: GetVideoStatus) {
        var seen = Set<ExactResourceURL>()
        let valid = ((dom ?? []) + (expanded ?? []) + embedded).filter {
            MediaDiscovery.httpURL($0) != nil && seen.insert(ExactResourceURL($0)).inserted
        }
        let patterns = patterns.map { $0.lowercased() }.filter { !$0.isEmpty }
        let urls = Array(valid.filter { raw in
            let lower = raw.lowercased()
            return !patterns.contains { lower.contains($0) }
        }.prefix(64))
        if !urls.isEmpty {
            return (urls, timedOut ? .partialTimeout : dom == nil || expanded == nil ? .partial : .found)
        }
        if timedOut { return ([], .timedOut) }
        if dom == nil || expanded == nil { return ([], dom == nil && expanded == nil ? .failed : .partial) }
        return ([], valid.isEmpty ? .empty : .filtered)
    }
}
