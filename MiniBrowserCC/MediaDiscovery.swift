import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(WebKit)
import WebKit
#endif

enum MediaDiscovery {
    #if canImport(WebKit)
    @MainActor
    static func access(in view: WKWebView, page: URL, patterns: [String]) async -> MediaAccess {
        let store = view.configuration.websiteDataStore.httpCookieStore
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        let agent: String? = await withCheckedContinuation { continuation in
            view.evaluateJavaScript("navigator.userAgent", in: nil, in: world) { result in
                continuation.resume(returning: (try? result.get()) as? String)
            }
        }
        return MediaAccess(page: page, cookies: cookies, patterns: patterns, userAgent: agent ?? view.customUserAgent, confirmedPlayback: true)
    }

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
                     activeScan: Bool = false, previousURL: String = "", allowReuse: Bool = true,
                     completion: @escaping @MainActor @Sendable (Result<Any, Error>) -> Void) {
        guard let script = (mode == "quick" || mode == "stopQuick") ? quickScript : Self.script else { completion(.failure(URLError(.cannotDecodeContentData))); return }
        view.callAsyncJavaScript(script, arguments: ["mode": mode, "directType": directType ?? "",
                                                     "token": token, "selection": selection,
                                                     "blockedPatterns": blockedPatterns, "embedded": frame != nil,
                                                     "activeScan": activeScan, "previousURL": previousURL, "allowReuse": allowReuse],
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

// Only confirmed players get a web session.
// Fresh requests on every hop prevent URLSession carrying headers to a CDN.
struct MediaAccess {
    var page: URL?
    var cookies: [HTTPCookie] = []
    var patterns: [String] = []

    var userAgent: String?
    var confirmedPlayback = false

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
        if let userAgent { result.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        if let page, page.scheme == "https", page.user == nil, page.password == nil {
            var ref = URLComponents(url: page, resolvingAgainstBaseURL: false)
            // Keep the verified player path only for its own origin. Never
            // forward a signed query, fragment or path to a different host.
            if !confirmedPlayback || !Self.sameOrigin(page, url) { ref?.path = "/" }
            ref?.query = nil
            ref?.fragment = nil
            result.setValue(ref?.string, forHTTPHeaderField: "Referer")
            if !Self.sameOrigin(page, url), let referrer = ref?.string {
                result.setValue(String(referrer.dropLast()), forHTTPHeaderField: "Origin")
            }
            let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? "/"
            let selected = cookies.filter { c in
                let host = url.host?.lowercased() ?? ""
                let domain = c.domain.lowercased()
                return (url.port == nil || url.port == 443 || Self.sameOrigin(page, url)) && (host == domain || (domain.hasPrefix(".") && (host.hasSuffix(domain) || host == String(domain.dropFirst())))) &&
                    (path == c.path || path.hasPrefix(c.path.hasSuffix("/") ? c.path : c.path + "/")) &&
                    (c.expiresDate ?? .distantFuture) > Date()
            }
            if !selected.isEmpty {
                result.setValue(HTTPCookie.requestHeaderFields(with: selected)["Cookie"], forHTTPHeaderField: "Cookie")
            }
        }
        return result
    }

    static func playlistHeader(_ prefix: Data) -> Bool {
        let bytes = prefix.starts(with: [0xef, 0xbb, 0xbf]) ? prefix.dropFirst(3) : prefix[...]
        return bytes.starts(with: "#EXTM3U".utf8)
    }

}

struct HLSPlaylist {
    struct Part {
        let url: URL
        let bytes: Range<Int64>?
    }
    struct Variant {
        let url: URL
        let bandwidth: Int
        let group: String?
    }
    var variants = [Variant]()
    var audio = [String: URL]()
    var parts = [Part]()
    var fragmented = false

    static func attributes(_ tag: String) -> [String: String] {
        var fields = [String: String]()
        var quoted = false
        let body = tag.drop(while: { $0 != ":" }).dropFirst()
        for field in body.split(whereSeparator: { ch in
            if ch == "\"" { quoted.toggle() }
            return ch == "," && !quoted
        }) {
            let pair = field.split(separator: "=", maxSplits: 1)
            if pair.count == 2 {
                fields[String(pair[0]).trimmingCharacters(in: .whitespaces)] = String(pair[1]).trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return fields
    }

    init?(_ text: String, base: URL) {
        let body = text.first == "\u{feff}" ? text.dropFirst() : text[...]
        let lines = body.split(whereSeparator: { $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.first == "#EXTM3U" else { return nil }
        func resolve(_ raw: String) -> URL? {
            guard !raw.isEmpty, let url = URL(string: raw, relativeTo: base)?.absoluteURL,
                  MediaDiscovery.httpURL(url.absoluteString)?.scheme == "https" else { return nil }
            return url
        }
        var variant: [String: String]?
        var range: String?
        var initialRange: String?
        var pending = false
        for line in lines.dropFirst() {
            var raw = line
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                variant = Self.attributes(line)
                continue
            } else if line.hasPrefix("#EXT-X-MEDIA:") {
                let fields = Self.attributes(line)
                if fields["TYPE"] == "AUDIO", let key = fields["GROUP-ID"], let uri = fields["URI"],
                   let url = resolve(uri), audio[key] == nil || fields["DEFAULT"] == "YES" { audio[key] = url }
                continue
            } else if line.hasPrefix("#EXT-X-MAP:") {
                let fields = Self.attributes(line)
                guard let uri = fields["URI"] else { return nil }
                if !parts.isEmpty {
                    // A repeated initialization section does not start a new stream.
                    // Never concatenate a different init section or infer its byte range.
                    guard fragmented, !pending, range == nil, fields["BYTERANGE"] == initialRange,
                          let first = parts.first, let repeated = resolve(uri),
                          repeated.absoluteString.utf8.elementsEqual(first.url.absoluteString.utf8) else { return nil }
                    continue
                }
                raw = uri
                range = fields["BYTERANGE"]
                initialRange = range
                fragmented = true
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                range = String(line.dropFirst("#EXT-X-BYTERANGE:".count))
                continue
            } else if line.hasPrefix("#EXTINF:") {
                guard !pending else { return nil }
                pending = true
                continue
            } else if line.hasPrefix("#EXT-X-KEY:") || line.hasPrefix("#EXT-X-SESSION-KEY:") {
                guard Self.attributes(line)["METHOD"] == "NONE" else { return nil }
                continue
            } else if line == "#EXT-X-DISCONTINUITY", parts.isEmpty && !pending && range == nil {
                // Before the first segment there is no preceding timeline to join.
                continue
            } else if line == "#EXT-X-GAP" || line == "#EXT-X-DISCONTINUITY" {
                return nil
            } else if line.hasPrefix("#") || line.isEmpty {
                continue
            } else if let fields = variant {
                guard let url = resolve(raw) else { return nil }
                variants.append(Variant(url: url, bandwidth: Int(fields["BANDWIDTH"] ?? "") ?? 0, group: fields["AUDIO"]))
                variant = nil
                continue
            } else {
                guard pending else { return nil }
                pending = false
            }
            guard let url = resolve(raw), parts.count < 50000 else { return nil }
            var bytes: Range<Int64>?
            if let value = range {
                let pair = value.split(separator: "@", omittingEmptySubsequences: false)
                guard pair.count <= 2, let size = Int64(pair[0]), size > 0 else { return nil }
                let implicit = parts.last?.url == url ? parts.last?.bytes?.upperBound : nil
                guard let offset = pair.count == 2 ? Int64(pair[1]) : implicit,
                      offset >= 0, offset <= Int64.max - size else { return nil }
                bytes = offset..<(offset + size)
                range = nil
            }
            parts.append(Part(url: url, bytes: bytes))
        }
        guard !pending, variant == nil, range == nil else { return nil }
        if variants.isEmpty {
            guard lines.contains("#EXT-X-ENDLIST"), parts.count > (fragmented ? 1 : 0) else { return nil }
        } else {
            guard parts.isEmpty else { return nil }
            variants.sort { $0.bandwidth > $1.bandwidth }
        }
    }
}
