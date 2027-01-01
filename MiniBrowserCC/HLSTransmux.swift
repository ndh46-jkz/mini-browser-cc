import Foundation
import JavaScriptCore
import AVFoundation

final class HLSTransmux {
    private let context: JSContext

    init() throws {
        guard let js = JSContext() else { throw MediaIssue.playlist }
        context = js
        for name in ["mux-7.1.1", "Transmux"] {
            guard let file = Bundle.main.url(forResource: name, withExtension: "js") else { throw MediaIssue.playlist }
            js.evaluateScript(try String(contentsOf: file, encoding: .utf8))
            guard js.exception == nil else { throw MediaIssue.playlist }
        }
    }

    func convert(_ file: URL) throws -> Data {
        guard try VaultEngine.size(file) <= 48 * 1024 * 1024 else { throw MediaIssue.playlist }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let ctx = context.jsGlobalContextRef
        guard let input = context.evaluateScript("new Uint8Array(\(data.count))"),
              let ptr = JSObjectGetTypedArrayBytesPtr(ctx, input.jsValueRef, nil) else { throw MediaIssue.playlist }
        data.copyBytes(to: ptr.assumingMemoryBound(to: UInt8.self), count: data.count)
        guard let output = context.objectForKeyedSubscript("convert")?.call(withArguments: [input]),
              context.exception == nil else { throw MediaIssue.playlist }
        return try withExtendedLifetime(output) {
            let size = JSObjectGetTypedArrayByteLength(ctx, output.jsValueRef, nil)
            guard size > 0, let bytes = JSObjectGetTypedArrayBytesPtr(ctx, output.jsValueRef, nil) else {
                throw MediaIssue.playlist
            }
            return Data(bytes: bytes, count: size)
        }
    }

    static func combine(video: URL, audio: URL, to file: URL) async throws {
        let mix = AVMutableComposition()
        for (url, kind) in [(video, AVMediaType.video), (audio, AVMediaType.audio)] {
            let asset = VaultEngine.localAsset(url)
            guard let source = try await asset.loadTracks(withMediaType: kind).first,
                  let dest = mix.addMutableTrack(withMediaType: kind, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw MediaIssue.verification }
            let range = try await source.load(.timeRange)
            try dest.insertTimeRange(range, of: source, at: .zero)
            if kind == .video { dest.preferredTransform = try await source.load(.preferredTransform) }
        }
        guard let session = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetPassthrough)
        else { throw MediaIssue.verification }
        session.outputURL = file
        session.outputFileType = .mp4
        await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously { continuation.resume() }
            }
        }, onCancel: { session.cancelExport() })
        try Task.checkCancellation()
        guard session.status == .completed else { throw MediaIssue.verification }
    }
}
