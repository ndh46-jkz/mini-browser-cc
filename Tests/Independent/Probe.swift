import Foundation
@main struct Probe {
 static func main() throws {
  for n in [800,2000,5000] {
   let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
   try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
   defer { try? FileManager.default.removeItem(at: root) }
   let s = BrowserStore(documents: root)
   let pages = (0..<n).map { BrowserTab(urlString: "https://example.test/view/\($0)?page=12", title: "Đường về Đà Nẵng \($0)", note: $0 % 100 == 0 ? "Ưu tiên xem lại" : nil) }
   s.replaceTabs(pages); s.selectTab(pages.first!.id)
   s.checkedEntries = (0..<n).map { CheckedEntry(normalizedURL: "checked.test/\($0)",displayURL:"https://checked.test/\($0)",note:"") }
   var total = 0
   func measure(_ label: String, _ action: (Int)->Int) {
    var x:[Double] = []
    for i in 0...20 {
     let start = ProcessInfo.processInfo.systemUptime
     total += action(i)
     x.append((ProcessInfo.processInfo.systemUptime-start)*1000)
    }
    print(n,label,"cold",x.removeFirst(),"median",x.sorted()[9],"p95",x.sorted()[18])
   }
   let snap = s.tabListSnapshot()
   measure("search"){snap.search("Nẵng \($0)").count}
   measure("lookup100"){ i in (0..<100).reduce(0){ c,j in c + (s.checkedEntry(for:"https://example.test/\(i)/\(j)") == nil ? 1:0) } }
   measure("child10"){i in for j in 0..<10 { _ = s.openChildTab(urlString:"https://new.test/\(i)/\(j)",from:pages[0],activate:false) };return s.tabs.count }
   print(n,"note",snap.search("Ưu tiên").count,"ascii",snap.search("duong ve da nang").count,"expected",n/100,n,"checksum",total)
   s.flushSaveState()
   precondition(!s.saveFailed)
  }
 }
}
