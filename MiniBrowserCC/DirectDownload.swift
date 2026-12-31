import Foundation

enum MediaIssue: String, Error {
    case source = "Nguồn bị chặn hoặc không phải HTTPS hợp lệ. Hãy dò lại."
    case container = "Tệp không phải video MP4/MOV. Kiểm tra liên kết và đăng nhập."
    case verification = "Không xác minh được video hoặc âm thanh. Kiểm tra nguồn và DRM."
    case busy = "Đang lấy khung hình. Thử nén lại sau."
    case network = "Kết nối bị gián đoạn. Kiểm tra mạng và thử lại."
    case expired = "HTTP 401/403/410. Đăng nhập hoặc dò lại liên kết đã hết hạn."
    case http = "Máy chủ từ chối hoặc trả về một phần tệp. Dò lại nguồn."
    case playlist = "Cần playlist VOD fMP4 đơn, không mã hóa, cùng nguồn."
    case incomplete = "Tệp không đầy đủ hoặc không đọc được. Kiểm tra nguồn và dung lượng trống."
    case passthrough = "Không thể cắt mà không nén lại. Đã giữ bản gốc. Hãy đổi mốc hoặc bật Nén lại."
    case edit = "Không xác minh được hình, tiếng hoặc thời lượng. Bản trong Kho vẫn được giữ."
    case image = "Không đọc được ảnh tĩnh. Hãy chọn ảnh khác."
    case larger = "Bản nén không nhỏ hơn bản hiện có. Đã giữ nguyên video."
    case heat = "Máy quá nóng. Thử lại sau khi máy nguội."
}

// One policy for the initial URL and a separate session shared by all
// playlist children. No mutable redirect state between concurrent jobs.
private final class MediaTransfer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let access: MediaAccess
    let origin: URL?

    init(_ access: MediaAccess, origin: URL?) {
        self.access = access
        self.origin = origin
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let from = response.url, let target = request.url else { completionHandler(nil); return }
        completionHandler(access.redirect(from: from, to: target, confinedTo: origin))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                          ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}

struct DirectDownload {
    let progress: (String, Double) -> Void
    let access: MediaAccess
    init(access: MediaAccess = MediaAccess(), progress: @escaping (String, Double) -> Void) {
        self.access = access
        self.progress = progress
    }

    @discardableResult
    func fetch(_ url: URL, to file: URL, allowPlaylist: Bool = false,
               byteLimit: Int64 = 32 * 1024 * 1024 * 1024) async throws -> URL {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: MediaTransfer(access, origin: nil), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let part = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: part) }
        let base = try await transfer(url, to: part, session: session, origin: nil, limit: byteLimit)
        let header = try DataBackup.regularFile(part)
        let prefix = try header.read(upToCount: 16) ?? Data()
        try header.close()
        guard MediaAccess.playlistHeader(prefix) else {
            try FileManager.default.moveItem(at: part, to: file)
            return base
        }
        guard allowPlaylist else { throw MediaIssue.source }
        guard try VaultEngine.size(part) <= 1_048_576,
              let text = try? String(contentsOf: part, encoding: .utf8),
              let list = MediaAccess.fragments(text, base: base) else { throw MediaIssue.playlist }
        let fragments = URLSession(configuration: config, delegate: MediaTransfer(access, origin: base), delegateQueue: nil)
        defer { fragments.invalidateAndCancel() }
        let output = try DataBackup.exclusiveFile(file)
        var complete = false
        defer {
            try? output.close()
            if !complete { try? FileManager.default.removeItem(at: file) }
        }
        var remaining = byteLimit
        for (i, segment) in list.enumerated() {
            try Task.checkCancellation()
            try FileManager.default.removeItem(at: part)
            // The temporary fragment and its appended copy briefly coexist.
            let free = try? file.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
            let limit = min(remaining, Int64(free ?? Int.max) / 2)
            guard limit > 0 else { throw MediaIssue.incomplete }
            _ = try await transfer(segment, to: part, session: fragments, origin: base, limit: limit)
            let input = try DataBackup.regularFile(part)
            defer { try? input.close() }
            while let chunk = try input.read(upToCount: 262144), !chunk.isEmpty {
                try Task.checkCancellation()
                remaining -= Int64(chunk.count)
                try output.write(contentsOf: chunk)
            }
            progress("Đang tải HLS", Double(i + 1) / Double(list.count))
        }
        try output.synchronize()
        complete = true
        return base
    }

    private func transfer(_ url: URL, to file: URL, session: URLSession, origin: URL?, limit: Int64) async throws -> URL {
        guard let request = access.request(url) else { throw MediaIssue.source }
        // Download completion APIs need not deliver progress delegate calls.
        // Cancel oversize transfers early and check the actual file again below.
        let monitor = Task {
            while !Task.isCancelled {
                for task in await session.allTasks {
                    try Task.checkCancellation()
                    let total = task.countOfBytesExpectedToReceive
                    let count = task.countOfBytesReceived
                    if max(total, count) > limit {
                        task.cancel()
                    } else if origin == nil {
                        progress("Đang tải · \(count / 1_000_000) MB", total > 0 ? Double(count) / Double(total) : 0)
                    }
                }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        defer { monitor.cancel() }
        let temp: URL, response: URLResponse
        do { (temp, response) = try await session.download(for: request) }
        catch {
            try Task.checkCancellation()
            throw (error as? URLError)?.code == .cancelled ? MediaIssue.incomplete : MediaIssue.network
        }
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let final = response.url, origin.map({ MediaAccess.sameOrigin($0, final) }) ?? true else {
            throw MediaIssue.source
        }
        guard let http = response as? HTTPURLResponse else { throw MediaIssue.http }
        if (300..<400).contains(http.statusCode) { throw MediaIssue.source }
        if [401,403,410].contains(http.statusCode) { throw MediaIssue.expired }
        guard http.statusCode == 200, http.value(forHTTPHeaderField: "Content-Range") == nil else { throw MediaIssue.http }
        let count = try VaultEngine.size(temp)
        guard count > 0, count <= limit, http.expectedContentLength < 0 || count == http.expectedContentLength else {
            throw MediaIssue.incomplete
        }
        try FileManager.default.moveItem(at: temp, to: file)
        return final
    }
}
