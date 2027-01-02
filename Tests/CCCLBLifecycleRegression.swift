import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

@main
struct CCCLBLifecycleRegression {
    static func main() throws {
        for count in [12,16] {
            for rule in FrameSampling.allCases {
                let samples = (0..<count).map { rule.fraction($0, count) }
                precondition(samples == samples.sorted() && Set(samples).count == count)
                precondition(samples.first! >= 0.05 && samples.last! <= 0.98)
            }
            precondition(FrameSampling.standard.fraction(0, count) == 0.05)
            precondition(FrameSampling.standard.fraction(count - 1, count) == 0.98)
            precondition(FrameSampling.middle.fraction(0, count) == 0.25)
            precondition(FrameSampling.tail.fraction(0, count) == 0.55)
        }
        let page = "https://media.example:443/view?key=short-lived#exact"
        let matching = "https://media.example/flower.mp4?key=short-lived#t=0"
        let origin = CCCLBPlaybackContext.sameOriginBase(page: page, media: matching, kind: "MP4")
        precondition(origin?.absoluteString == "https://media.example/")
        for media in ["http://media.example/flower.mp4", "https://media.example:444/flower.mp4",
                      "https://cdn.example/flower.mp4", "https://user:pass@media.example/flower.mp4"] {
            precondition(CCCLBPlaybackContext.sameOriginBase(page: page, media: media, kind: "MP4") == nil)
        }
        precondition(CCCLBPlaybackContext.sameOriginBase(page: page, media: matching, kind: "HLS") == origin)
        precondition(CCCLBPlaybackContext.sameOriginBase(page: page, media: "https://cdn.example/fixture.m3u8", kind: "HLS") == nil)
        precondition(CCCLBPlaybackContext.sameOriginBase(page: page, media: matching, kind: "other") == nil)
        precondition(MediaNavigationOutcome.isMediaHandoff(NSError(domain: "WebKitErrorDomain", code: 204)))
        precondition(!MediaNavigationOutcome.isMediaHandoff(NSError(domain: "WebKitErrorDomain", code: 102)))
        precondition(!MediaNavigationOutcome.isMediaHandoff(NSError(domain: NSURLErrorDomain, code: 204)))
        for status in [200, 206, 204, 403] {
            let response = HTTPURLResponse(url: URL(string: matching)!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": "video/mp4"])!
            precondition(MediaNavigationOutcome.responseIsMedia(response) == [200, 206].contains(status))
        }

        let numericEvidence = """
            {"stage":"request","readyState":0,"networkState":3,"mediaError":4,"metadata":false,
            "seekable":false,"decoded":false,"verifiedFrame":false,"elapsed":{"request":25}}
            """
        let evidence = try JSONDecoder().decode(CCCLBRuntimeEvidence.self, from: Data(numericEvidence.utf8))
        precondition(evidence.isValid && evidence.mediaError == 4)
        let unknownStage = numericEvidence.replacingOccurrences(of: "\"request\":25", with: "\"unknown\":25")
        let invalid = try JSONDecoder().decode(CCCLBRuntimeEvidence.self, from: Data(unknownStage.utf8))
        precondition(!invalid.isValid)

        let workspace = UUID()
        let worker = UUID()
        var state = CCCLBLifecycle()
        var oldTicket: CCCLBLifecycle.Ticket?
        for _ in 0..<40 {
            for (depth, reason) in [(0, CCCLBStop.dismissed), (1, .user), (2, .timeout), (2, .terminated),
                                    (3, .background), (3, .memory), (4, .user), (4, .worker), (4, .invalidResult)] {
                let ticket = state.start(workspace: workspace)!
                precondition(state.start(workspace: UUID()) == nil)
                if let oldTicket {
                    precondition(!state.selectedSource(oldTicket))
                    precondition(!state.finish(oldTicket, reason: .worker))
                }
                if depth >= 1 { precondition(state.selectedSource(ticket)) }
                if depth >= 2 { precondition(state.load(ticket, worker: worker)) }
                if depth >= 3 { precondition(state.capture(ticket, worker: worker)) }
                if depth >= 4 { precondition(state.finalize(ticket, worker: worker)) }
                precondition(!state.finalize(ticket, worker: UUID()))
                precondition(state.finish(ticket, reason: reason))
                precondition(!state.finish(ticket, reason: nil) && !state.finish(ticket, reason: .timeout))
                precondition(!state.capture(ticket, worker: worker))
                precondition(state.start(workspace: workspace) == nil)
                precondition(state.cleaned(ticket))
                precondition(state.phase == .stopped(reason))
                precondition(!state.cleaned(ticket))
                oldTicket = ticket
            }
            for interruption in [nil, CCCLBStop.memory, .background, .dismissed] {
                let ticket = state.start(workspace: workspace)!
                precondition(!state.finish(ticket, reason: nil))
                precondition(state.selectedSource(ticket))
                precondition(state.load(ticket, worker: worker))
                precondition(!state.capture(ticket, worker: UUID()))
                precondition(state.capture(ticket, worker: worker))
                precondition(state.finalize(ticket, worker: worker))
                precondition(!state.finalize(ticket, worker: worker))
                precondition(state.finish(ticket, reason: nil))
                if let interruption { state.discardPendingPreview(reason: interruption) }
                precondition(state.cleaned(ticket))
                precondition(state.phase == (interruption.map(CCCLBLifecycle.Phase.stopped) ?? .previewReady))
            }
        }

        let oneValid = (0..<12).map { index in
            CCCLBReport.Frame(time: Double(index + 1), status: index == 0 ? .valid : .missing)
        }
        func report(_ frames: [CCCLBReport.Frame], duration: Double = 60, compose: Int = 15) -> CCCLBReport {
            .init(duration: duration, frames: frames, loadMs: 100, captureMs: 1_000, composeMs: compose, recoveries: 2)
        }
        precondition(report(oneValid).isUsable(for: .twelve))
        var repair = oneValid
        repair[1] = .init(time: 2, status: .valid)
        precondition(report(repair).preserves(report(oneValid)))
        precondition(!report(repair, duration: 59).preserves(report(oneValid)))
        repair[0] = .init(time: 1.1, status: .valid)
        precondition(!report(repair).preserves(report(oneValid)))
        repair[0] = .init(time: 1, status: .missing)
        precondition(!report(repair).preserves(report(oneValid)))
        var partial = report(oneValid)
        partial.interruption = "segment"
        partial.http = 404
        precondition(partial.issue?.contains("404") == true)
        precondition(!report(oneValid).isUsable(for: .sixteen))
        precondition(!report(oneValid, duration: 5).isUsable(for: .twelve))
        precondition(!report(oneValid, compose: -1).isUsable(for: .twelve))
        for status in CCCLBFrameStatus.allCases where status != .valid {
            let invalid = oneValid.map { CCCLBReport.Frame(time: $0.time, status: status) }
            precondition(!report(invalid).isUsable(for: .twelve))
        }
        #if canImport(ImageIO)
        let bitmap = CGContext(data: nil, width: 16, height: 8, bitsPerComponent: 8, bytesPerRow: 64,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let bytes = NSMutableData()
        let writer = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, bitmap.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(writer))
        let original = bytes as Data
        let good = CCCLBImage.decode(original.base64EncodedString())
        precondition(good?.frame.width == 16 && good?.frame.height == 8)
        precondition(CCCLBImage.decode(original.dropLast().base64EncodedString()) == nil)
        precondition(CCCLBImage.decode(String(repeating: "A", count: 2_000_004)) == nil)
        precondition(CCCLBImage.decode(Data([255, 216, 0, 255, 217]).base64EncodedString()) == nil)
        print("CCCLB native JPEG validation PASS")
        #endif
        print("CCCLB lifecycle and result metadata PASS")
    }
}
