import Foundation
for bad in ["http://example.org","file:///private","https://name:secret@example.org","javascript:alert(1)"] {
    precondition(!secure(URL(string:bad)!))
}
let media = URL(string:"https://example.org/path/VIDEO.M3U8?token=SECRET")!
precondition(secure(media) && kind(media) == "hls")
precondition(kind(URL(string:"blob:https://example.org/id")) == "blob")
precondition(kind(URL(string:"https://example.org/?file=x.mp4")) == "other")
var trace = Trace(build:"test",os:"test")
for m in Mode.allCases {
    trace.begin(m)
    trace.add("found." + kind(media))
}
precondition(trace.events.last?.run == Mode.allCases.count)
for n in 0...2100 { trace.add("tick",n) }
precondition(trace.events.count <= 2000)
let json = String(decoding:try JSONEncoder().encode(trace),as:UTF8.self)
precondition(!json.contains("SECRET") && json.contains("dropped"))
print("Core OK")
