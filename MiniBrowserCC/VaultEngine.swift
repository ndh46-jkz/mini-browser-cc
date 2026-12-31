import Foundation
import AVFoundation
import AudioToolbox
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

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

final class DirectDownload: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let progress: (String, Double) -> Void
    let access: MediaAccess
    init(access: MediaAccess = MediaAccess(), progress: @escaping (String, Double) -> Void) {
        self.access = access
        self.progress = progress
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let target = request.url else { completionHandler(nil); return }
        var next = access.request(target)
        if let from = response.url, !MediaAccess.sameOrigin(from, target) {
            next?.setValue(nil, forHTTPHeaderField: "Cookie")
            next?.setValue(nil, forHTTPHeaderField: "Referer")
        }
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                          ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }

    @discardableResult
    func fetch(_ url: URL, to file: URL, allowPlaylist: Bool = false) async throws -> URL {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        if allowPlaylist && url.pathExtension.lowercased() == "m3u8" {
            let part = file.appendingPathExtension("part")
            defer { try? FileManager.default.removeItem(at: part) }
            let base = try await transfer(url, to: part, session: session)
            guard try VaultEngine.size(part) <= 1_048_576,
                  let list = MediaAccess.fragments(try String(contentsOf: part, encoding: .utf8), base: base)
            else { throw MediaIssue.playlist }
            let output = try DataBackup.exclusiveFile(file)
            defer { try? output.close() }
            for (i, segment) in list.enumerated() {
                try Task.checkCancellation()
                try FileManager.default.removeItem(at: part)
                _ = try await transfer(segment, to: part, session: session)
                let input = try DataBackup.regularFile(part)
                defer { try? input.close() }
                while let chunk = try input.read(upToCount: 262144), !chunk.isEmpty {
                    try Task.checkCancellation()
                    try output.write(contentsOf: chunk)
                }
                progress("Đang tải HLS", Double(i + 1) / Double(list.count))
            }
            try output.synchronize()
            return base
        }
        let monitor = Task {
            while !Task.isCancelled {
                for task in await session.allTasks {
                    let total = task.countOfBytesExpectedToReceive
                    let count = task.countOfBytesReceived
                    progress("Đang tải · \(count / 1_000_000) MB", total > 0 ? Double(count) / Double(total) : 0)
                }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        defer { monitor.cancel() }
        return try await transfer(url, to: file, session: session)
    }

    private func transfer(_ url: URL, to file: URL, session: URLSession) async throws -> URL {
        guard let request = access.request(url) else { throw MediaIssue.source }
        let temp: URL, response: URLResponse
        do { (temp, response) = try await session.download(for: request) }
        catch { try Task.checkCancellation(); throw MediaIssue.network }
        guard let http = response as? HTTPURLResponse else { throw MediaIssue.http }
        if (300..<400).contains(http.statusCode) { throw MediaIssue.source }
        if [401,403,410].contains(http.statusCode) { throw MediaIssue.expired }
        guard http.statusCode == 200, http.value(forHTTPHeaderField: "Content-Range") == nil else { throw MediaIssue.http }
        let count = try VaultEngine.size(temp)
        guard count > 0, http.expectedContentLength < 0 || count == http.expectedContentLength else {
            throw MediaIssue.incomplete
        }
        try FileManager.default.moveItem(at: temp, to: file)
        return response.url ?? url
    }
}

struct VaultEngine {
    typealias Output = (VaultMedia, URL)
    let folder: URL
    let row: BrowserStore.Shelf
    var operation: Diagnostics.Timing? = nil
    var coordinator: BrowserStore? = nil
    var makeSession: (AVAsset, String) -> AVAssetExportSession? = {
        AVAssetExportSession(asset: $0, presetName: $1)
    }
    let progress: (String, Double) -> Void

    static func size(_ url: URL) throws -> Int {
        guard let n = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, n > 0 else { throw MediaIssue.incomplete }
        return n
    }

    func path(_ ext: String) -> URL {
        folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }

    func download(_ raw: String, video: Bool, original: Bool, patterns: [String], context: MediaAccess? = nil) async throws -> Output {
        guard let parts = MediaDiscovery.httpURL(raw), parts.scheme?.lowercased() == "https", let url = parts.url,
              url.pathExtension.lowercased() != "m3u8" || (video && context != nil),
              !patterns.contains(where: { !$0.isEmpty && raw.localizedCaseInsensitiveContains($0) }) else {
            throw MediaIssue.source
        }
        let file = path(video ? "mp4" : "img")
        let timing = Diagnostics.shared.begin(in: operation)
        do {
            defer { Diagnostics.shared.end(.mediaDownload, timing) }
            var access = context ?? MediaAccess()
            access.patterns = patterns
            try await DirectDownload(access: access, progress: progress).fetch(url, to: file, allowPlaylist: video)
        }
        try Task.checkCancellation()
        let locator = ExactResourceURL(raw)
        if !video {
            let output = try image(file, locator: locator)
            try PendingMedia(row: row, outputs: [output], replacing: nil, skipped: []).persist(in: folder)
            return output
        }
        progress("Xác minh video đã tải", 0)
        let asset: AVURLAsset
        do { asset = try Self.video(file) }
        catch MediaIssue.container { throw MediaIssue.container }
        catch { try Task.checkCancellation(); throw MediaIssue.verification }
        let bytes = try Self.size(file)
        let duration = asset.duration.seconds
        var source = try record(file, format: .mp4, input: bytes, locator: locator, duration: duration)
        source.0.compression = .interrupted
        // Reuse the atomic receipt protocol. During encode only the verified
        // original is eligible for explicit recovery, never the writer's file.
        try PendingMedia(row: row, outputs: [source], replacing: nil, skipped: []).persist(in: folder)
        if original { source.0.compression = .requested }
        else if Double(bytes) <= Self.budget(duration) { source.0.compression = .light }
        else if ProcessInfo.processInfo.thermalState.rawValue >= 2 { source.0.compression = .hot }
        else {
            do {
                let output = try await encode(asset, high: false, passthrough: false)
                if try Self.size(output) < bytes {
                    var result = try record(output, format: .mp4, input: bytes, locator: locator,
                                            duration: Self.localAsset(output).duration.seconds)
                    result.0.compression = .compressed
                    try PendingMedia(row: row, outputs: [result], replacing: nil, skipped: []).persist(in: folder)
                    return result
                }
                source.0.compression = .larger
            } catch {
                try Task.checkCancellation()
                switch error as? MediaIssue {
                case .heat: source.0.compression = .hot
                case .busy: source.0.compression = .busy
                default: source.0.compression = .failed
                }
            }
        }
        progress("Giữ bản tải đã xác minh", 1)
        return source
    }

    func image(_ file: URL, locator: ExactResourceURL? = nil) throws -> Output {
        try Task.checkCancellation()
        let input = try Self.size(file)
        guard let src = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(src) == 1, CGImageSourceGetStatus(src) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { throw MediaIssue.image }
        let sourceType = CGImageSourceGetType(src) as String?
        let formats: [String: VaultMedia.Format] = [UTType.png.identifier: .png, UTType.jpeg.identifier: .jpg, UTType.heic.identifier: .heic]
        let alpha = properties[kCGImagePropertyHasAlpha] as? Bool == true
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: alpha ? 1600 : 1920]
        guard let frame = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { throw MediaIssue.image }
        if let old = formats[sourceType ?? ""], max(frame.width, frame.height) <= 192,
           (properties[kCGImagePropertyPixelWidth] as? Int ?? Int.max) <= 192,
           (properties[kCGImagePropertyPixelHeight] as? Int ?? Int.max) <= 192 {
            let copy = path(old.rawValue)
            try FileManager.default.copyItem(at: file, to: copy)
            return try record(copy, format: old, input: input, locator: locator)
        }
        let transparent = alpha || [.first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly].contains(frame.alphaInfo)
        let type: UTType = transparent ? .png : .heic
        let format: VaultMedia.Format = transparent ? .png : .heic
        let output = path(format.rawValue)
        guard let writer = CGImageDestinationCreateWithURL(output as CFURL, type.identifier as CFString, 1, nil) else {
            throw MediaIssue.image
        }
        CGImageDestinationAddImage(writer, frame, [kCGImageDestinationLossyCompressionQuality: 0.36] as CFDictionary)
        guard CGImageDestinationFinalize(writer), let check = CGImageSourceCreateWithURL(output as CFURL, nil),
              CGImageSourceCreateImageAtIndex(check, 0, nil) != nil else { throw MediaIssue.image }
        if let old = formats[sourceType ?? ""], try Self.size(output) >= input {
            let copy = path(old.rawValue)
            try FileManager.default.copyItem(at: file, to: copy)
            return try record(copy, format: old, input: input, locator: locator)
        }
        return try record(output, format: format, input: input, locator: locator)
    }

    private func record(_ file: URL, format: VaultMedia.Format, input: Int, locator: ExactResourceURL?,
                        duration: Double? = nil, parent: VaultMedia? = nil) throws -> Output {
        let handle = try DataBackup.regularFile(file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        let bytes = try Self.size(file)
        let log = Diagnostics.shared
        log.quantity(.mediaInputBytes, UInt64(input), in: operation)
        log.quantity(.mediaOutputBytes, UInt64(bytes), in: operation)
        log.quantity(.mediaRatioPermille, UInt64(Double(bytes) / Double(input) * 1000), in: operation)
        return (VaultMedia(id: UUID(), resourceID: row.id, source: parent?.source ?? row.url,
                           locator: locator, created: Date(), format: format, bytes: bytes,
                           checksum: Data(hash.finalize()), duration: duration, originalBytes: input, parent: parent?.id), file)
    }

    // Never let an imported movie resolve external data references.
    static func localAsset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
                                       AVURLAssetPreferPreciseDurationAndTimingKey: true])
    }

    static func requireMovieHeader(_ url: URL) throws {
        let handle = try DataBackup.regularFile(url)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 12), header.count == 12,
              header[4..<8] == Data("ftyp".utf8) else { throw MediaIssue.container }
    }

    static func video(_ url: URL) throws -> AVURLAsset {
        try requireMovieHeader(url)
        let asset = localAsset(url)
        guard asset.isPlayable, asset.isExportable, !asset.hasProtectedContent,
              asset.duration.seconds.isFinite, asset.duration.seconds > 0,
              asset.tracks(withMediaType: .video).count == 1 else { throw MediaIssue.incomplete }
        try autoreleasepool {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.maximumSize = CGSize(width: 256, height: 256)
            _ = try generator.copyCGImage(at: .zero, actualTime: nil)
        }
        for track in asset.tracks where track.mediaType == .video || track.mediaType == .audio {
            try Task.checkCancellation()
            let reader = try AVAssetReader(asset: asset)
            let pcm: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM]
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: track.mediaType == .audio ? pcm : nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw MediaIssue.incomplete }
            reader.add(output)
            guard reader.startReading() else { throw MediaIssue.incomplete }
            var last = -Double.infinity
            while let sample = autoreleasepool(invoking: { output.copyNextSampleBuffer() }) {
                try Task.checkCancellation()
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                let length = CMSampleBufferGetDuration(sample).seconds
                last = max(last, time + (length.isFinite ? length : 0))
            }
            guard reader.status == .completed, last.isFinite,
                  last + 0.12 >= track.timeRange.end.seconds else { throw MediaIssue.incomplete }
        }
        return asset
    }

    func edit(_ url: URL, item: VaultMedia, ranges: [ClipInterval], remove: Bool, split: Bool,
              high: Bool, compress: Bool) async throws -> [Output] {
        let asset = try Self.video(url)
        let parts = try ClipInterval.timeline(ranges, duration: asset.duration.seconds, removing: remove)
        var outputs: [Output] = []
        let groups = split ? parts.map { [$0] } : [parts]
        for group in groups {
            try Task.checkCancellation()
            let composition = AVMutableComposition()
            for part in group {
                let time = CMTimeRange(start: CMTime(seconds: part.start, preferredTimescale: 60000),
                                       end: CMTime(seconds: part.end, preferredTimescale: 60000))
                try await composition.insertTimeRange(time, of: asset, at: composition.duration)
                try Task.checkCancellation()
            }
            guard let source = asset.tracks(withMediaType: .video).first,
                  let video = composition.tracks(withMediaType: .video).first,
                  composition.tracks(withMediaType: .audio).count == asset.tracks(withMediaType: .audio).count else {
                throw MediaIssue.edit
            }
            video.preferredTransform = source.preferredTransform
            let file = try await encode(composition, high: high, passthrough: !compress)
            if group.count == 1, group[0].start == 0, group[0].end == asset.duration.seconds,
               try Self.size(file) >= item.bytes { throw MediaIssue.larger }
            var result = try record(file, format: .mp4, input: item.bytes, locator: item.locator,
                                    duration: Self.localAsset(file).duration.seconds, parent: item)
            if compress { result.0.compression = .compressed }
            outputs.append(result)
        }
        return outputs
    }

    // 35 decimal MB is a soft budget. Keep short clips below 7.5 MB/min
    // and relax to 1.74 MB/min for long material before quality fallback.
    static func budget(_ duration: Double) -> Double {
        max(duration * 29_000, min(35e6, duration * 125_000))
    }

    private func encode(_ asset: AVAsset, high: Bool, passthrough: Bool) async throws -> URL {
        if !passthrough, let coordinator {
            guard await MainActor.run(body: { coordinator.beginVideoEncoding() }) else { throw MediaIssue.busy }
            do {
                let file = try await export(asset, high: high, passthrough: false)
                await MainActor.run { coordinator.endVideoEncoding() }
                return file
            } catch {
                await MainActor.run { coordinator.endVideoEncoding() }
                throw error
            }
        }
        return try await export(asset, high: high, passthrough: passthrough)
    }

    private func export(_ asset: AVAsset, high: Bool, passthrough: Bool) async throws -> URL {
        let timing = Diagnostics.shared.begin(in: operation)
        defer { Diagnostics.shared.end(.mediaCompress, timing) }
        let duration = asset.duration.seconds
        guard duration.isFinite, duration > 0, Self.budget(duration) < Double(Int64.max) else { throw MediaIssue.edit }
        let quality = high ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHEVC1920x1080
        let compact = Self.budget(duration) < duration * 125_000 ? AVAssetExportPreset960x540 : AVAssetExportPreset1280x720
        let presets = passthrough ? [AVAssetExportPresetPassthrough] : (high ? [quality] : [compact, quality])
        try DataBackup.enoughSpace(UInt64(Self.budget(duration)), at: folder)
        for preset in presets {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.thermalState.rawValue < 2 else { throw MediaIssue.heat }
            guard let session = makeSession(asset, preset),
                  session.supportedFileTypes.contains(.mp4) else { continue }
            let url = path("mp4")
            session.outputURL = url
            session.outputFileType = .mp4
            if !high && !passthrough {
                // 35 MB is a preference. Keep a duration-scaled budget for long clips.
                session.fileLengthLimit = Int64(Self.budget(duration))
            }
            let monitor = Task {
                while !Task.isCancelled {
                    progress("Đang xuất video", Double(session.progress))
                    try await Task.sleep(nanoseconds: 250_000_000)
                }
            }
            await withTaskCancellationHandler(operation: {
                await withCheckedContinuation { continuation in
                    session.exportAsynchronously { continuation.resume() }
                }
            }, onCancel: { session.cancelExport() })
            monitor.cancel()
            try Task.checkCancellation()
            guard session.status == .completed, let check = try? Self.video(url),
                  abs(check.duration.seconds - duration) < 0.12,
                  Self.matchesTracks(asset, check) else {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            return url
        }
        throw passthrough ? MediaIssue.passthrough : MediaIssue.edit
    }

    private static func matchesTracks(_ source: AVAsset, _ result: AVAsset) -> Bool {
        for type in [AVMediaType.audio, .video] {
            let before = source.tracks(withMediaType: type), after = result.tracks(withMediaType: type)
            guard before.count == after.count else { return false }
            for (a,b) in zip(before, after) {
                let frame = max(a.minFrameDuration.seconds, b.minFrameDuration.seconds)
                let tolerance = type == .audio ? 0.05 : (frame.isFinite && frame > 0 ? frame + 0.002 : 0.05)
                guard abs(a.timeRange.start.seconds - b.timeRange.start.seconds) <= tolerance,
                      abs(a.timeRange.end.seconds - b.timeRange.end.seconds) <= tolerance else { return false }
                if type == .video {
                    let x = a.naturalSize.applying(a.preferredTransform), y = b.naturalSize.applying(b.preferredTransform)
                    guard abs(abs(x.width / x.height) - abs(y.width / y.height)) < 0.03 else { return false }
                }
            }
        }
        return true
    }
}
