import Foundation
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

@main
struct CCCLBLifecycleRegression {
    static func main() throws {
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
