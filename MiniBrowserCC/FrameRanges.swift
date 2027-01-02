import Foundation
import AVFoundation
import UniformTypeIdentifiers

// One asset, one serial delegate queue. Never hand AVFoundation the remote URL:
// a server ignoring Range must be rejected at headers, before buffering its body.
final class FrameRanges: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "ccclb.range")
    private let url: URL
    private let access: MediaAccess
    private let report: (String) -> Void
    private let coalesce: Bool
    private var consecutiveReads = 0
    private var total: Int64?
    private var validator: String?
    private var received = 0
    private var requests = 0
    private var failure: CCCLBStop?
    private var stopped = false
    private var waiting = [AVAssetResourceLoadingRequest]()
    private var current: URLSessionDataTask?
    private var start: Int64 = 0
    private var end: Int64 = 0
    private var buffer = Data()
    private var cache = [(Int64, Data)]()
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let callbacks = OperationQueue()
        callbacks.maxConcurrentOperationCount = 1
        callbacks.underlyingQueue = queue
        return URLSession(configuration: config, delegate: self, delegateQueue: callbacks)
    }()

    init(url: URL, access: MediaAccess, coalesce: Bool, report: @escaping (String) -> Void) {
        self.coalesce = coalesce
        self.url = url
        self.access = access
        self.report = report
    }

    func stop() {
        queue.async {
            guard !self.stopped else { return }
            self.stopped = true
            self.session.invalidateAndCancel()
            self.abort(.user)
            self.cache.removeAll()
        }
    }

    var error: CCCLBStop? { queue.sync { failure } }
    func metrics() -> (Int, Int) { queue.sync { (requests, received) } }

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard !stopped, request.request.url?.scheme == "ccframe" else { return false }
        waiting.append(request)
        pump()
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        if waiting.first === request {
            current?.cancel()
            current = nil
        }
        waiting.removeAll { $0 === request }
        pump()
    }

    private func abort(_ reason: CCCLBStop) {
        failure = failure ?? reason
        current?.cancel()
        current = nil
        let abandoned = waiting
        waiting.removeAll()
        for item in abandoned where !item.isCancelled { item.finishLoading(with: reason) }
    }

    private func pump() {
        while current == nil, let item = waiting.first {
            if let failure { abort(failure); return }
            if item.isCancelled { waiting.removeFirst(); continue }
            if let total, let info = item.contentInformationRequest {
                info.contentLength = total
                info.contentType = url.pathExtension.lowercased() == "mov" ? UTType.quickTimeMovie.identifier : UTType.mpeg4Movie.identifier
                info.isByteRangeAccessSupported = true
            }
            let data = item.dataRequest
            let offset = max(data?.currentOffset ?? 0, data?.requestedOffset ?? 0)
            guard offset >= 0 else { abort(.notSeekable); return }
            if let total {
                guard let data, offset < total else {
                    waiting.removeFirst().finishLoading()
                    continue
                }
                let remaining = data.requestsAllDataToEndOfResource ? total - offset :
                    min(total - offset, Int64(data.requestedLength) - (offset - data.requestedOffset))
                if remaining <= 0 { waiting.removeFirst().finishLoading(); continue }
                if let hit = cache.last(where: { offset >= $0.0 && offset - $0.0 < Int64($0.1.count) }) {
                    let index = Int(offset - hit.0)
                    data.respond(with: hit.1.subdata(in: index..<(index + min(Int(remaining), hit.1.count - index))))
                    continue
                }
            }
            guard var request = access.request(url) else { abort(.sourceHTTPFailure); return }
            // Probe the first two bytes, then at most 256 KiB per miss. A job
            // cannot consume the entire file, even across sequential AV reads.
            let length = total ?? 4
            let budget = min(48 * 1024 * 1024, length - length / 3) - Int64(received)
            guard budget > 0, requests < 384 else { abort(.rangeBudget); return }
            consecutiveReads = offset == end + 1 ? consecutiveReads + 1 : 0
            start = total == nil ? 0 : offset
            let window: Int64 = consecutiveReads > 0 ? 262144 : (coalesce ? 131072 : 65536)
            let block = min(window, max(4096, length / 32))
            end = total == nil ? 1 : start + min(budget, block, length - start) - 1
            request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            if let validator { request.setValue(validator, forHTTPHeaderField: "If-Range") }
            requests += 1
            buffer.removeAll(keepingCapacity: false)
            current = session.dataTask(with: request)
            current?.resume()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(trust ? .performDefaultHandling : .rejectProtectionSpace, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard task === current, let url = request.url, var next = access.request(url) else { completionHandler(nil); return }
        for key in ["Range", "If-Range"] { next.setValue(task.originalRequest?.value(forHTTPHeaderField: key), forHTTPHeaderField: key) }
        completionHandler(next)
    }

    static func validatedSize(_ http: HTTPURLResponse, start: Int64, end: Int64,
                              total: Int64?, validator: String?) -> Int64? {
        let header = http.value(forHTTPHeaderField: "Content-Range") ?? ""
        let prefix = "bytes \(start)-\(end)/"
        let tag = http.value(forHTTPHeaderField: "ETag")
        guard http.statusCode == 206, header.hasPrefix(prefix), let size = Int64(header.dropFirst(prefix.count)),
              size > end, total == nil || total == size, validator == nil || tag == validator,
              (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity",
              http.expectedContentLength < 0 || http.expectedContentLength == end - start + 1 else {
            return nil
        }
        return size
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard current === dataTask, let http = response as? HTTPURLResponse else { completionHandler(.cancel); return }
        let tag = http.value(forHTTPHeaderField: "ETag")
        guard let size = Self.validatedSize(http, start: start, end: end, total: total, validator: validator) else {
            report("rangeRejected http=\(http.statusCode)")
            completionHandler(.cancel)
            abort(http.statusCode == 410 ? .expiredURL : [401,403].contains(http.statusCode) ? .accessDenied :
                  http.statusCode == 200 || http.statusCode == 416 ? .notSeekable : .mediaLoad)
            return
        }
        if total == nil, let tag, !tag.hasPrefix("W/") { validator = tag }
        total = size
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard current === dataTask else { return }
        received += data.count
        guard buffer.count + data.count <= end - start + 1 else { abort(.notSeekable); return }
        buffer.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === current else { return }
        current = nil
        guard error == nil, buffer.count == end - start + 1 else { abort(.mediaLoad); return }
        cache.append((start, buffer))
        if cache.count > 12 { cache.removeFirst() }
        pump()
    }
}
