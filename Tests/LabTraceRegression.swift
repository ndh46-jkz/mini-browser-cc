import Foundation

@main
struct LabTraceRegression {
    static func main() throws {
        for mode in LabMode.allCases where mode != .auto {
            precondition(mode.plan(hls: true, document: true) == [mode])
        }
        precondition(LabMode.auto.plan(hls: true, document: true) == [.parity, .loopRecent, .native])
        precondition(LabMode.auto.plan(hls: false, document: false) == [.opaque])
        precondition(LabMode.recent.hlsFile != LabMode.parity.hlsFile)
        precondition(LabMode.progressive.progressive && !LabMode.parity.progressive)
        var history = CaptureLearning()
        let routes: [LabMode] = [.parity, .loopRecent, .native]
        let date = Date()
        for video in ["a","a","b"] {
            history.record(.init(group: "fixture", family: video, mode: .loopRecent, date: date,
                result: "efficient", msPerFrame: 620, loadedBytes: nil, segments: 14))
        }
        precondition(history.order(routes, group: "fixture", now: date) == routes)
        history.record(.init(group: "fixture", family: "c", mode: .loopRecent, date: date,
            result: "efficient", msPerFrame: 690, loadedBytes: nil, segments: 15))
        precondition(history.order(routes, group: "fixture", now: date).first == .loopRecent)
        precondition(history.order(routes, group: "another", now: date) == routes)
        history.record(.init(group: "fixture", family: "d", mode: .loopRecent, date: date,
            result: "incompatible", msPerFrame: 0, loadedBytes: nil, segments: nil))
        precondition(!history.order(routes, group: "fixture", now: date).contains(.loopRecent))
        precondition(history.order(routes, group: "fixture", now: date.addingTimeInterval(90000)) == routes)
        var mp4 = LabRun(id: UUID(), parent: nil, testCase: 1, active: false, detailed: true)
        mp4.add("boot range context=session loader=206")
        mp4.add("engine AVFoundation range")
        mp4.add("avMetadata")
        mp4.nativeSamples = 16
        mp4.add("avTiles")
        mp4.add("boot offline inset=-1")
        for i in 1...16 { mp4.add("valid \(i)") }
        precondition(mp4.valid == 16)
        mp4.add("compose")
        mp4.cleanup = true
        mp4.outcome = "preview"
        precondition(mp4.attempt == 1 && mp4.attempts.first?.engine == "AVFoundation")
        precondition(mp4.offlineAtMs != nil && mp4.attempts.first?.outcome == "preview")
        mp4.outcome = "partial"
        precondition(mp4.attempts.first?.outcome == "partial")
        mp4.outcome = "workerInit"
        mp4.composeFailure = mp4.outcome
        precondition(mp4.attempts.first?.outcome == "sampled")
        var crop = LabRun(id: UUID(), parent: mp4.id, testCase: 1, active: false, detailed: false)
        crop.action = "crop"
        crop.add("boot offline inset=0.06")
        precondition(crop.attempts.isEmpty && crop.actual == nil && crop.offlineAtMs != nil)
        var run = LabRun(id: UUID(), parent: nil, testCase: 1, active: true, detailed: true)
        run.mode = .auto
        run.add("selection")
        run.add("confirm row=1")
        run.add("boot parity")
        precondition(run.attempts.first?.engine == "—")
        run.add("engine hls-1.5.20")
        let privateText = "https://canary.invalid/path?key=never-export"
        precondition(LabSignal.parse(["name": privateText]) == nil)
        for status in [0, 403, 600] {
            let sample = LabSignal.parse(["name":"manifest", "detail":privateText, "a":status, "url":privateText])!
            precondition(sample.contains(status == 403 ? "http=403" : "http=unknown"))
            run.add(sample)
        }
        run.add("fallback mediaLoad")
        run.add("boot loop")
        run.add("engine hls-1.7.5")
        run.add("valid 1")
        precondition(run.attempt == 2 && run.events.last?.attempt == 2 && run.valid == 1)
        run.add("engine hls-1.7.5")
        precondition(run.attempt == 3 && run.firstValidMs != nil)
        for _ in 0..<350 { run.add("seek") }
        precondition(run.events.count == 300 && run.dropped > 0)
        var archive = LabArchive()
        for _ in 0..<40 {
            archive.keep(LabRun(id: UUID(), parent: nil, testCase: 2, active: false, detailed: false))
        }
        archive.keep(run)
        run.cleanup = true
        run.outcome = "preview"
        archive.keep(run)
        precondition(archive.rotated == 1 && archive.runs.count == 40)
        let bytes = try archive.export()
        let json = String(decoding: bytes, as: UTF8.self)
        precondition(!json.contains("canary") && json.contains("unknown") && json.contains("403"))
        let copy = try JSONDecoder().decode(LabArchive.self, from: JSONEncoder().encode(archive))
        precondition(copy.runs.first?.id == run.id && copy.runs.first?.cleanup == true)
        print("LAB plan, attempt, status, privacy, rotation, export PASS")
    }
}
