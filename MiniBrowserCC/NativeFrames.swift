import AVFoundation
import UIKit

enum NativeFrames {
    struct Update {
        let processed: Int
        let valid: Int
        let firstJPEG: Data?
        let metrics: (Int, Int)?
    }

    static func extract(url: URL, access: MediaAccess, count: Int, sampling: FrameSampling,
                        seed: String, coalesce: Bool, measured: @escaping (Int, Int) -> Void, report: @escaping (String) -> Void,
                        progress: @escaping @MainActor (Update) -> Void) async throws -> String {
        let loader = FrameRanges(url: url, access: access, coalesce: coalesce, report: report)
        let asset = AVURLAsset(url: URL(string: "ccframe://asset/video.mp4")!,
                               options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        defer {
            let (requests, bytes) = loader.metrics()
            measured(requests, bytes)
            loader.stop()
        }
        return try await withTaskCancellationHandler(operation: {
            do {
                return try await sample(asset, count: count, sampling: sampling, seed: seed,
                                        loader: loader, report: report, progress: progress)
            } catch {
                if let issue = loader.error { throw issue }
                throw error
            }
        }, onCancel: { loader.stop() })
    }

    static func sample(_ file: URL, count: Int, progress: @MainActor (Update) -> Void = { _ in }) async throws -> String {
        try await sample(VaultEngine.localAsset(file), count: count, sampling: .standard,
                         seed: "", loader: nil, report: { _ in }, progress: progress)
    }

    private static func sample(_ asset: AVAsset, count: Int, sampling: FrameSampling, seed: String,
                               loader: FrameRanges?, report: (String) -> Void,
                               progress: @MainActor (Update) -> Void) async throws -> String {
        guard try await asset.load(.hasProtectedContent) == false else { throw CCCLBStop.protectedMedia }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw CCCLBStop.mediaDecode }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        var tiles = [[String: Any]]()
        report("avMetadata")
        let object = try? JSONSerialization.jsonObject(with: Data(seed.utf8))
        let prior = (object as? [String: Any])?["tiles"] as? [[String: Any]]
        let anchor = prior?.firstIndex { $0["status"] as? String == "valid" }
        var valid = 0
        for i in 0..<count {
            try Task.checkCancellation()
            var firstJPEG: Data?
            let target = sampling.fraction(i, count) * duration
            // Repair verifies one anchor and reuses all other valid tiles in JS.
            if let prior, prior.count == count, i != anchor, prior[i]["status"] as? String == "valid" {
                tiles.append(["status": "missing", "time": target])
                continue
            }
            let time = CMTime(seconds: target, preferredTimescale: 60000)
            var tile: [String: Any] = ["time": target, "status": "missing"]
            for tolerance in (loader == nil ? [0.0, 0.20] : [0.20]) {
                if let failure = loader?.error {
                    if valid == 0 { throw failure }
                    break
                }
                generator.requestedTimeToleranceBefore = CMTime(seconds: tolerance, preferredTimescale: 600)
                generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
                guard let frame = try? await generator.image(at: time),
                      abs(frame.actualTime.seconds - target) <= 0.25 else { continue }
                let image = UIImage(cgImage: frame.image)
                for quality: CGFloat in [0.82, 0.62, 0.40] {
                    if let data = image.jpegData(compressionQuality: quality), data.count <= 165000 {
                        tile = ["status": "valid", "time": max(0, min(duration, frame.actualTime.seconds)),
                                "jpeg": "data:image/jpeg;base64," + data.base64EncodedString()]
                        if valid == 0 {
                            firstJPEG = data
                            report("avFirstJPEG")
                        }
                        valid += 1
                        break
                    }
                }
                break
            }
            tiles.append(tile)
            let update = Update(processed: i + 1, valid: valid, firstJPEG: firstJPEG, metrics: loader?.metrics())
            await progress(update)
        }
        try Task.checkCancellation()
        if let failure = loader?.error {
            if valid == 0 { throw failure }
            report("avPartial " + String(describing: failure))
        }
        guard valid > 0 else { throw CCCLBStop.noFrames }
        let payload: [String: Any] = ["duration": duration, "tiles": tiles, "box": [0, 0, 1, 1]]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}
