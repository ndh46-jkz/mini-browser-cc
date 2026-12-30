import Foundation

// Comparable payload counts: 666 can only represent grid metadata. Run the
// v5 control on both revisions, then the v6 mix on the candidate alone.
@main
struct VaultScale {
    static func main() throws {
        for count in [800, 2000, 5000] {
            for mode in ["grid","grid6","mixed"] {
                #if FOUNDATION_RUN
                if count != 5000 || mode != "mixed" { continue }
                #endif
                let mixed = mode == "mixed"
                #if LAB
                if mode != "grid" { continue }
                #endif
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: root) }
                let seed = BrowserStore(documents: root)
                seed.flushSaveState()
                let file = root.appendingPathComponent(DataBackup.stateName)
                var state = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String:Any]
                let graph = (0..<count).map { BrowserTab(urlString: "https://example.test/\($0)", title: "Page") }
                state["tabs"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(graph))
                state["activeTabID"] = graph[0].id.uuidString
                state["tabMetadataVersion"] = mode == "grid" ? 5 : 6
                state["vaultReservations"] = []
                var catalog = [[String:Any]](), grids = [[String:Any]](), media = [[String:Any]]()
                for i in 0..<1000 {
                    let owner = ["rawValue": UUID().uuidString], url = ["rawValue": "https://example.test/\(i)"]
                    let metadata: [String:Any] = ["note":"annotation \(i)", "alternateNotes":[]]
                    catalog.append(["id":owner, "url":url, "metadata":metadata])
                    let base: [String:Any] = ["source":url, "created":12345, "bytes":200000,
                                             "checksum":Data(repeating: 1, count: 32).base64EncodedString()]
                    for j in 0..<(i < 200 ? 2 : 1) {
                        var record = base
                        record["id"] = UUID().uuidString
                        if mixed && j == 0 {
                            record["resourceID"] = owner
                            record["format"] = i < 600 ? "heic" : "mp4"
                            record["originalBytes"] = 40000000
                            if i >= 600 { record["duration"] = 480; record["bytes"] = 30000000 }
                            media.append(record)
                        } else {
                            record["preset"] = 16
                            record["validFrames"] = 16
                            record["width"] = 1000
                            record["height"] = 800
                            grids.append(["resourceID":owner, "capture":record])
                        }
                    }
                }
                state["savedResources"] = catalog
                state["vaultAssets"] = grids
                if mode != "grid" { state["media"] = media }
                try JSONSerialization.data(withJSONObject: state).write(to: file)
                func ms(_ work: () -> Void) -> Double {
                    let start = ProcessInfo.processInfo.systemUptime
                    work()
                    return (ProcessInfo.processInfo.systemUptime - start) * 1000
                }
                var store: BrowserStore!
                let cold = ms { store = BrowserStore(documents: root) }
                precondition(!store.recoveryRequired && store.dataSummary().assets == 1200)
                var snapshots = [Double](), writes = [Double](), lookups = [Double]()
                for i in 1...21 {
                    store.selectTab(graph[i].id)
                    let projection = ms { store.measureSnapshot() }
                    let write = ms { store.flushSaveState() }
                    let lookup = ms {
                        precondition(graph.filter { store.resourceReference(for: $0.exactResourceURL) != nil }.count == min(count, 1000))
                    }
                    precondition(!store.saveFailed)
                    if i > 1 { snapshots.append(projection); writes.append(write); lookups.append(lookup) }
                }
                func report(_ values: [Double]) -> String {
                    String(format: "%.3f/%.3f", values.sorted()[9], values.sorted()[18])
                }
                print(count, mode, "cold", Int(cold), "snapshot",report(snapshots),"write",report(writes),"lookup",report(lookups))
                #if FOUNDATION_RUN
                var shelves = [Double](), children = [Double]()
                for i in 0..<101 {
                    let shelf = ms { precondition(store.shelves().count == 1000) }
                    let child = ms { _ = store.openChildTab(urlString: "https://child.test/\(i)", from: graph[0], activate: false) }
                    if i > 0 { shelves.append(shelf); children.append(child) }
                }
                for (label, samples) in [("shelves", shelves), ("child", children)] {
                    print(label, samples.sorted()[49], samples.sorted()[94])
                }
                var projections = [Double](), bursts = [Double]()
                for i in 0...20 {
                    let burst = ms {
                        for j in 0..<10 {
                            _ = store.openChildTab(urlString: "https://child.test/branch/\(i)/\(j)", from: graph[0], activate: false)
                        }
                        store.flushSaveState()
                    }
                    let projection = ms { precondition(store.tabListSnapshot().count == 5101 + (i + 1) * 10) }
                    if i > 0 { bursts.append(burst); projections.append(projection) }
                }
                print("10 children+flush", report(bursts), "list", report(projections))
                print("state bytes", try Data(contentsOf: file).count)
                let restored = BrowserStore(documents: root)
                precondition(restored.tabs == store.tabs && restored.shelves() == store.shelves())
                #endif
            }
        }
    }
}
