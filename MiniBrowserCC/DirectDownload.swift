import Foundation

enum MediaIssue: String, Error {
    case source = "Nguồn bị chặn hoặc không phải HTTPS hợp lệ. Hãy dò lại."
    case container = "Tệp không phải video MP4/MOV. Kiểm tra liên kết và đăng nhập."
    case verification = "Không xác minh được video hoặc âm thanh. Kiểm tra nguồn và DRM."
    case busy = "Đang lấy khung hình. Thử nén lại sau."
    case network = "Kết nối bị gián đoạn. Kiểm tra mạng và thử lại."
    case unauthorized = "HTTP 401 · Cần đăng nhập lại."
    case forbidden = "HTTP 403 · Máy chủ từ chối truy cập."
    case expired = "HTTP 410 · Liên kết hết hạn. Hãy dò lại."
    case http = "Máy chủ từ chối hoặc trả về một phần tệp. Dò lại nguồn."
    case playlist = "Không đọc được HLS. Cần VOD liên tục, không mã hóa (fMP4 hoặc TS H.264/AAC)."
    case incomplete = "Tệp không đầy đủ hoặc không đọc được. Kiểm tra nguồn và dung lượng trống."
    case passthrough = "Không thể cắt mà không nén lại. Đã giữ bản gốc. Hãy đổi mốc hoặc bật Nén lại."
    case edit = "Không xác minh được hình, tiếng hoặc thời lượng. Bản trong Kho vẫn được giữ."
    case image = "Không đọc được ảnh tĩnh. Hãy chọn ảnh khác."
    case larger = "Bản nén không nhỏ hơn bản hiện có. Đã giữ nguyên video."
    case heat = "Máy quá nóng. Thử lại sau khi máy nguội."
}

private final class MediaTransfer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let access: MediaAccess

    init(_ access: MediaAccess) {
        self.access = access
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let target = request.url else { completionHandler(nil); return }
        var next = access.request(target)
        next?.setValue(task.originalRequest?.value(forHTTPHeaderField: "Range"), forHTTPHeaderField: "Range")
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                          ? .performDefaultHandling : .rejectProtectionSpace, nil)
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
        let session = URLSession(configuration: config, delegate: MediaTransfer(access), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let part = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: part) }
        let base = try await transfer(url, to: part, session: session, limit: byteLimit)
        let header = try DataBackup.regularFile(part)
        let prefix = try header.read(upToCount: 16) ?? Data()
        try header.close()
        guard MediaAccess.playlistHeader(prefix) else {
            try FileManager.default.moveItem(at: part, to: file)
            return base
        }
        guard allowPlaylist else { throw MediaIssue.source }
        let list = try playlist(part, base: base)
        let folder = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let variants: [HLSPlaylist.Variant?] = list.variants.isEmpty ? [nil] : list.variants.prefix(4).map { Optional($0) }
        var failure: Error = MediaIssue.playlist
        for variant in variants {
            try Task.checkCancellation()
            let video = folder.appendingPathComponent("video.mp4")
            let audio = folder.appendingPathComponent("audio.mp4")
            let mix = folder.appendingPathComponent("mix.mp4")
            defer { for url in [video, audio, mix] { try? FileManager.default.removeItem(at: url) } }
            do {
                var selected = list
                if let variant { selected = try await child(variant.url, session: session, part: part) }
                try await assemble(selected, to: video, session: session, part: part, limit: byteLimit)
                let output: URL
                if let group = variant?.group, let url = list.audio[group] {
                    let sound = try await child(url, session: session, part: part)
                    let remaining = byteLimit - Int64(try VaultEngine.size(video))
                    try await assemble(sound, to: audio, session: session, part: part, limit: remaining)
                    try await HLSTransmux.combine(video: video, audio: audio, to: mix)
                    output = mix
                } else { output = video }
                try Task.checkCancellation()
                guard try VaultEngine.size(output) <= byteLimit else { throw MediaIssue.incomplete }
                try FileManager.default.moveItem(at: output, to: file)
                return base
            } catch {
                try Task.checkCancellation()
                failure = error
            }
        }
        throw failure
    }

    private func playlist(_ file: URL, base: URL) throws -> HLSPlaylist {
        guard try VaultEngine.size(file) <= 8_388_608,
              let text = try? String(contentsOf: file, encoding: .utf8),
              let list = HLSPlaylist(text, base: base) else { throw MediaIssue.playlist }
        return list
    }

    private func child(_ url: URL, session: URLSession, part: URL) async throws -> HLSPlaylist {
        try? FileManager.default.removeItem(at: part)
        let final = try await transfer(url, to: part, session: session, limit: 8_388_608)
        return try playlist(part, base: final)
    }

    private func assemble(_ list: HLSPlaylist, to file: URL, session: URLSession, part: URL, limit: Int64) async throws {
        guard !list.parts.isEmpty else { throw MediaIssue.playlist }
        let output = try DataBackup.exclusiveFile(file)
        defer { try? output.close() }
        let mux: HLSTransmux? = list.fragmented ? nil : try HLSTransmux()
        var remaining = limit
        for (i, segment) in list.parts.enumerated() {
            try Task.checkCancellation()
            try? FileManager.default.removeItem(at: part)
            let free = try? file.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
            let cap = min(remaining, Int64(free ?? Int.max) / 2)
            guard cap > 0 else { throw MediaIssue.incomplete }
            _ = try await transfer(segment.url, to: part, session: session, limit: cap, range: segment.bytes, child: true)
            if let mux {
                let data = try autoreleasepool { try mux.convert(part) }
                remaining -= Int64(data.count)
                guard remaining >= 0 else { throw MediaIssue.incomplete }
                try output.write(contentsOf: data)
            } else {
                let input = try DataBackup.regularFile(part)
                defer { try? input.close() }
                while let chunk = try input.read(upToCount: 262144), !chunk.isEmpty {
                    try Task.checkCancellation()
                    remaining -= Int64(chunk.count)
                    try output.write(contentsOf: chunk)
                }
            }
            progress("Đang tải HLS", Double(i + 1) / Double(list.parts.count))
        }
        try output.synchronize()
    }

    private func transfer(_ url: URL, to file: URL, session: URLSession, limit: Int64,
                          range: Range<Int64>? = nil, child: Bool = false) async throws -> URL {
        guard var request = access.request(url) else { throw MediaIssue.source }
        if let range {
            request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        }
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
                    } else if !child {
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
        guard let final = response.url, access.request(final) != nil else {
            throw MediaIssue.source
        }
        guard let http = response as? HTTPURLResponse else { throw MediaIssue.http }
        if http.statusCode >= 300 {
            Diagnostics.shared.quantity(.mediaHTTPStatus, UInt64(http.statusCode))
            switch http.statusCode {
            case 401: throw MediaIssue.unauthorized
            case 403: throw MediaIssue.forbidden
            case 410: throw MediaIssue.expired
            default: throw MediaIssue.http
            }
        }
        let contentRange = http.value(forHTTPHeaderField: "Content-Range")
        if let range {
            guard http.statusCode == 206, contentRange?.hasPrefix("bytes \(range.lowerBound)-\(range.upperBound - 1)/") == true,
                  try VaultEngine.size(temp) == range.count else { throw MediaIssue.incomplete }
        } else if http.statusCode != 200 || contentRange != nil { throw MediaIssue.http }
        let count = try VaultEngine.size(temp)
        guard count > 0, count <= limit, http.expectedContentLength < 0 || count == http.expectedContentLength else {
            throw MediaIssue.incomplete
        }
        try FileManager.default.moveItem(at: temp, to: file)
        return final
    }
}
