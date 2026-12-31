import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(WebKit)
import WebKit
#endif

enum MediaDiscovery {
    #if canImport(WebKit)
    static let world = WKContentWorld.world(name: "MiniCC.MediaDiscovery")
    private static let script = Bundle.main.url(forResource: "CCCLBDiscovery", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    private static let quickScript: String? = {
        guard let script, let url = Bundle.main.url(forResource: "QuickPiP", withExtension: "js"),
              let actions = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return script.replacingOccurrences(of: "// QUICK_PLAYBACK_HOOK", with: actions)
    }()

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
        guard let script = (mode == "quick" || mode == "stopQuick") ? quickScript : Self.script else { completion(.failure(CCCLBStop.worker)); return }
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

// Credentials are opt-in only for an explicitly selected first-party player.
// Fresh requests on every hop prevent URLSession carrying headers to a CDN.
struct MediaAccess {
    var page: URL?
    var cookies: [HTTPCookie] = []
    var patterns: [String] = []

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        a.scheme?.lowercased() == "https" && b.scheme?.lowercased() == "https" &&
        a.host != nil && a.host?.lowercased() == b.host?.lowercased() && (a.port ?? 443) == (b.port ?? 443)
    }

    func request(_ url: URL) -> URLRequest? {
        guard MediaDiscovery.httpURL(url.absoluteString)?.scheme?.lowercased() == "https",
              !patterns.contains(where: { !$0.isEmpty && url.absoluteString.localizedCaseInsensitiveContains($0) }) else { return nil }
        // Cookies from the page context must never be sent to userinfo,
        // cleartext targets or in an automatically forwarded redirect.
        var result = URLRequest(url: url)
        result.httpShouldHandleCookies = false
        result.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let page, Self.sameOrigin(page, url), page.user == nil, page.password == nil {
            var ref = URLComponents(url: page, resolvingAgainstBaseURL: false)
            ref?.path = "/"
            ref?.query = nil
            ref?.fragment = nil
            result.setValue(ref?.string, forHTTPHeaderField: "Referer")
            let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
            let selected = cookies.filter { c in
                let host = url.host?.lowercased() ?? ""
                let domain = c.domain.lowercased()
                return (host == domain || (domain.hasPrefix(".") && (host.hasSuffix(domain) || host == String(domain.dropFirst())))) &&
                    (path == c.path || path.hasPrefix(c.path.hasSuffix("/") ? c.path : c.path + "/")) &&
                    (c.expiresDate ?? .distantFuture) > Date()
            }
            if !selected.isEmpty {
                result.setValue(HTTPCookie.requestHeaderFields(with: selected)["Cookie"], forHTTPHeaderField: "Cookie")
            }
        }
        return result
    }

    func redirect(from: URL, to target: URL, confinedTo origin: URL?) -> URLRequest? {
        if let origin, !Self.sameOrigin(origin, target) { return nil }
        if Self.sameOrigin(from, target) { return request(target) }
        return MediaAccess(patterns: patterns).request(target)
    }

    static func playlistHeader(_ prefix: Data) -> Bool {
        let bytes = prefix.starts(with: [0xef, 0xbb, 0xbf]) ? prefix.dropFirst(3) : prefix[...]
        return bytes.starts(with: "#EXTM3U".utf8)
    }

    // Single-rendition, contiguous fragmented MP4 VOD only. No key fetch,
    // variant guessing, byte ranges, arbitrary tags or off-origin segments.
    static func fragments(_ text: String, base: URL) -> [URL]? {
        let body = text.first == "\u{feff}" ? text.dropFirst() : text[...]
        let lines = body.split(whereSeparator: { $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.first == "#EXTM3U", lines.contains("#EXT-X-ENDLIST") else { return nil }
        var files = [URL]()
        var expectsFile = false
        for line in lines {
            var raw = line
            if line.hasPrefix("#EXT-X-MAP:URI=\""), line.hasSuffix("\""), files.isEmpty {
                raw = String(line.dropFirst("#EXT-X-MAP:URI=\"".count).dropLast())
                guard !raw.contains("\"") else { return nil }
            } else if line.hasPrefix("#EXTINF:") {
                guard !files.isEmpty, !expectsFile else { return nil }
                expectsFile = true
                continue
            } else if line == "#EXT-X-KEY:METHOD=NONE" {
                continue
            } else if line.hasPrefix("#") {
                if line.hasPrefix("#EXT-X-") && !["VERSION:", "TARGETDURATION:", "MEDIA-SEQUENCE:", "PLAYLIST-TYPE:VOD",
                    "INDEPENDENT-SEGMENTS", "ENDLIST", "PROGRAM-DATE-TIME:"].contains(where: { line.dropFirst(7).hasPrefix($0) }) { return nil }
                continue
            } else {
                guard expectsFile else { return nil }
                expectsFile = false
            }
            guard !raw.isEmpty, files.count < 4097, let url = URL(string: raw, relativeTo: base)?.absoluteURL,
                  sameOrigin(base, url), url.user == nil, url.password == nil else { return nil }
            files.append(url)
        }
        return files.count > 1 && !expectsFile ? files : nil
    }
}
