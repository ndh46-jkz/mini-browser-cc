import Foundation
@main struct Break {
 static func main() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
  defer { try? FileManager.default.removeItem(at: root) }
  let s = BrowserStore(documents:root)
  let a = BrowserTab(urlString:"https://example.test/Case#2",title:"A")
  let b = BrowserTab(urlString:"https://example.test/case#3",title:"B")
  s.replaceTabs([a,b]); s.selectTab(a.id)
  s.trackClosedHistory=true
  s.recordClosedTabs([a])
  precondition(s.toggleChecked(a.id,expected:a.exactResourceURL,previous:nil))
  print("history while checked",s.recordedVisitedCount)
  let id = s.checkedEntry(for:a.urlString)!.id
  s.updateCheckedNote(entryID:id,note:"Keep")
  s.deleteCheckedEntry(id)
  print("undo",s.undoLastAction(),"restored note",s.checkedEntry(for:a.urlString)?.note == "Keep")
  print("dedup dropped",s.removeDuplicateTabs(),"distinct URL")
  let x = s.openChildTab(urlString:"https://example.test/1",from:s.tabs[0],activate:false)
  let command = s.requestTabClose(s.tabs.last!.id,undoable:true)!
  _ = s.updateMetadata(tabID:x.id,url:"https://example.test/different",title:"unreviewed")
  print("closed branch after child navigated",s.confirmTabClose(command,choice:.branch))
 }
}
