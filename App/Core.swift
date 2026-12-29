import Foundation

enum Mode: String, CaseIterable {
    case web = "Web · all", timer = "Web · timer", relaxed = "Web · [] ⚠︎"
    case agent = "AV · cookie + UA"
    case manual = "Web · chạm", tap = "AV · chạm", hidden = "Web · ẩn", native = "AV · sạch", session = "AV · cookie"
    var av: Bool { self == .agent || self == .tap || self == .native || self == .session }
}

func secure(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
}

func kind(_ url: URL?) -> String {
    switch url?.pathExtension.lowercased() {
    case "mp4", "m4v": return "mp4"
    case "m3u8": return "hls"
    default: return url?.scheme == "blob" ? "blob" : "other"
    }
}

struct Entry: Codable {
    let run: Int
    let ms: Int
    let event: String
    let value: Int
}

// Only application-owned event names and integer measurements leave the process.
struct Trace: Encodable {
    let schema = 1
    let batch = UUID()
    let build: String
    let os: String
    private var run = 0
    private var dropped = 0
    private(set) var events: [Entry] = []
    private let start = ProcessInfo.processInfo.systemUptime
    enum CodingKeys: CodingKey { case schema, batch, build, os, dropped, events }
    init(build: String, os: String) { self.build = build; self.os = os }
    mutating func begin(_ mode: Mode) {
        run += 1
        add("command." + mode.rawValue)
    }
    mutating func add(_ event: String, _ value: Int = 0) {
        if events.count == 2000 { events.removeFirst(200); dropped += 200 }
        events.append(Entry(run: run, ms: Int((ProcessInfo.processInfo.systemUptime-start)*1000),
                            event: event, value: value))
    }
}
