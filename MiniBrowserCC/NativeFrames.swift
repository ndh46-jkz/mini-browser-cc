import AVFoundation
import UIKit

// Only the JPEG tiles cross into the offline composer. The movie never
// enters the Vault and is deleted on success, failure or cancellation.
enum NativeFrames {
    static func extract(url: URL, access: MediaAccess, count: Int, operation: Diagnostics.Timing? = nil,
                        progress: @escaping (String) -> Void = { _ in }) async throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("capture.mp4")
        let downloader = DirectDownload(access: access, operation: operation) { label, _ in progress(label) }
        _ = try await downloader.fetch(url, to: file, allowPlaylist: true)
        try Task.checkCancellation()
        return try await sample(file, count: count, progress: progress)
    }

    static func sample(_ file: URL, count: Int, progress: (String) -> Void = { _ in }) async throws -> String {
        let asset = VaultEngine.localAsset(file)
        guard try await asset.load(.hasProtectedContent) == false else { throw CCCLBStop.protectedMedia }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw CCCLBStop.mediaDecode }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        var tiles = [[String: Any]]()
        var valid = 0
        for i in 0..<count {
            try Task.checkCancellation()
            let target = (5 + 93 * Double(i) / Double(count - 1)) / 100 * duration
            let time = CMTime(seconds: target, preferredTimescale: 60000)
            var tile: [String: Any] = ["time": target, "status": "missing"]
            for tolerance in [0.0, 0.20] {
                generator.requestedTimeToleranceBefore = CMTime(seconds: tolerance, preferredTimescale: 600)
                generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
                guard let frame = try? await generator.image(at: time),
                      abs(frame.actualTime.seconds - target) <= 0.25 else { continue }
                let image = UIImage(cgImage: frame.image)
                for quality: CGFloat in [0.82, 0.62, 0.40] {
                    if let data = image.jpegData(compressionQuality: quality), data.count <= 165000 {
                        tile = ["status": "valid", "time": max(0, min(duration, frame.actualTime.seconds)),
                                "jpeg": "data:image/jpeg;base64," + data.base64EncodedString()]
                        valid += 1
                        break
                    }
                }
                break
            }
            tiles.append(tile)
            progress("AVFoundation · Đã xử lý \(i + 1)/\(count) khung")
        }
        try Task.checkCancellation()
        guard valid > 0 else { throw CCCLBStop.noFrames }
        let payload: [String: Any] = ["duration": duration, "tiles": tiles, "box": [0, 0, 1, 1]]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}
