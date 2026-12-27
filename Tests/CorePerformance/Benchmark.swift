import Foundation

// Writer counters are read/reset only after synchronous flush or main-queue completion.
enum Probe {
    static var full = 0, prepends = 0, snapshots = 0, encodes = 0, writes = 0
    static var flatBuilds = 0, urlDeltas = 0
    static var backlog: UInt64 = 0
    static func reset() {
        flatBuilds = 0; urlDeltas = 0
        full = 0; prepends = 0; snapshots = 0; encodes = 0; writes = 0; backlog = 0
    }
}

@main
struct Benchmark {
    #if CATALOG_BENCHMARK
    private static func catalogWorkload() throws {
        let files = FileManager.default
        let catalogSize = 64
        for count in [800, 1500, 2000, 5000] {
            let fixture = (0..<count).map { index in
                BrowserTab(id: UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index))!,
                           urlString: "https://s\(index % 17).example/\(index)#source",
                           title: "Page \(index)", createdAt: Date(timeIntervalSince1970: Double(index)))
            }
            var seed: UInt64 = 0xC0FFEE
            var seen: Set<Int> = []
            var sources: [BrowserTab] = []
            while sources.count < catalogSize {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let index = 2 + Int((seed >> 32) % UInt64(count - 2))
                if seen.insert(index).inserted { sources.append(fixture[index]) }
            }
            var timings: [String: [Double]] = [:]
            func drain(_ condition: () -> Bool) {
                let deadline = Date().addingTimeInterval(12)
                while !condition(), Date() < deadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.0005))
                }
                precondition(condition(), "Catalog benchmark writer timed out")
            }
            for trial in 0...5 {
                let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try files.createDirectory(at: dir, withIntermediateDirectories: true)
                defer { try? files.removeItem(at: dir) }
                func measure<T>(_ name: String, _ action: () -> T) -> T {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let result = action()
                    if trial > 0 {
                        timings[name, default: []].append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                    }
                    return result
                }
                let diagnostics = Diagnostics(directory: nil)
                diagnostics.setMode(.off)
                do {
                    let store = BrowserStore(documents: dir, diagnostics: diagnostics)
                    store.replaceTabs(fixture)
                    _ = try store.editOrganizer(.createTag("Fixture"), at: store.organizerRevision)
                    let tag = store.tagCatalog[0].id
                    _ = try store.editOrganizer(.membership(Set(sources.map(\.id)), add: [tag], remove: []),
                                                at: store.organizerRevision)
                    for tab in sources { _ = try store.saveTabNote("Fixture note", on: tab.id, at: store.organizerRevision) }
                    store.flushSaveState()
                    #if SPARSE_CATALOG
                    var committed = Set<ResourceID>()
                    for tab in sources {
                        store.saveResource(store.resourceSaveIntent(for: tab.id)!) {
                            guard case let .success(reference) = $0 else { preconditionFailure("Fixture write failed") }
                            precondition(committed.insert(reference.id).inserted)
                        }
                    }
                    store.flushSaveState()
                    drain { committed.count == catalogSize }
                    #endif
                }
                let store = measure("restore") { BrowserStore(documents: dir, diagnostics: diagnostics) }
                precondition(store.tabs.count == count && !store.recoveryRequired)
                Probe.reset()
                measure("lookup2048") {
                    for index in 0..<2048 {
                        let tab = sources[index % catalogSize]
                        #if SPARSE_CATALOG
                        precondition(store.metadata(for: tab.exactResourceURL)?.note == "Fixture note")
                        precondition(store.resourceReference(for: tab.exactResourceURL) != nil)
                        #else
                        precondition(store.tab(withID: tab.id)?.note == "Fixture note")
                        #endif
                    }
                }
                measure("title200") {
                    for index in 0..<200 {
                        let tab = sources[index % catalogSize]
                        precondition(store.updateMetadata(tabID: tab.id, url: tab.urlString, title: "Updated \(index)"))
                    }
                }
                measure("nav100") {
                    let id = fixture[0].id
                    for index in 0..<100 {
                        let tab = sources[index % catalogSize]
                        precondition(store.updateMetadata(tabID: id, url: tab.urlString, title: "Navigated"))
                        precondition(store.tab(withID: id)?.note == "Fixture note")
                    }
                }
                measure("open40") {
                    for tab in sources.prefix(40) {
                        precondition(store.openNewTab(urlString: tab.urlString, activate: false, bypassDedup: true).hasNote)
                    }
                }
                precondition(Probe.full == 0 && Probe.prepends == 40)
                let list = store.tabListSnapshot()
                measure("selectRows80") {
                    for index in 0..<80 {
                        precondition(store.selectTab(fixture[index].id))
                        precondition(store.tabListSnapshot() === list)
                        _ = list.rows(filter: .all, chip: "", collapsed: [])
                    }
                }
                measure("closeUndo") {
                    _ = store.requestTabClose(fixture[1].id, undoable: true)
                    precondition(store.undoLastAction())
                }
                #if SPARSE_CATALOG
                var reference: ResourceReference?
                let intent = store.resourceSaveIntent(for: fixture[1].id)!
                measure("explicitSave") {
                    store.saveResource(intent) { reference = try? $0.get() }
                    drain { reference != nil }
                }
                precondition(store.resourceReference(for: intent.url) == reference)
                #else
                measure("sessionFlush") { store.flushSaveState() }
                #endif
            }
            for (measure, values) in timings.sorted(by: { $0.key < $1.key }) {
                let ordered = values.sorted()
                print(String(format: "%d %@ median %.4f ms", count, measure, ordered[ordered.count / 2]))
            }
            print("\(count) fixture: \(catalogSize) annotated exact URLs; 40 prepends, 0 full rebuilds; seed 0xC0FFEE")
        }
    }

    #endif

    static func main() throws {
        #if CATALOG_BENCHMARK
        if CommandLine.arguments.contains("--catalog") {
            try catalogWorkload()
            return
        }
        #endif
        for n in [800, 1500, 2000, 5000] {
            var samples = [String: [Double]]()
            var fixture = [BrowserTab]()
            for i in 0..<n {
                let id = UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", i))!
                fixture.append(BrowserTab(id: id, urlString: "https://s\(i % 17).example/\(i)",
                    title: "Tiếng Việt \(i)", createdAt: Date(timeIntervalSince1970: Double(i)),
                    groupRootID: i % 5 == 1 || i % 5 == 2 ? fixture[i - i % 5].id : nil))
            }
            for trial in 0...5 {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: dir) }
                func measure<T>(_ key: String, _ body: () throws -> T) rethrows -> T {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let result = try body()
                    let elapsed = DispatchTime.now().uptimeNanoseconds - start
                    if trial > 0 { samples[key, default: []].append(Double(elapsed) / 1e6) }
                    return result
                }
                let diag = Diagnostics(directory: nil)
                diag.setMode(.off)
                do {
                    let seed = BrowserStore(documents: dir, diagnostics: diag)
                    seed.replaceTabs(fixture)
                    seed.selectTab(fixture[0].id)
                    seed.flushSaveState()
                    precondition(!seed.saveFailed)
                }
                let entered = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
                var block = false
                let store = measure("restore") {
                    BrowserStore(documents: dir, diagnostics: diag, beforeSnapshotEncoding: {
                        if block {
                            block = false
                            entered.signal()
                            precondition(resume.wait(timeout: .now() + 30) == .success)
                        }
                    })
                }
                precondition(store.tabs.count == n)
                Probe.reset()
                for i in 0..<12 {
                    _ = measure("standalone") { store.openNewTab(urlString: "https://new.example/\(i)") }
                }
                measure("children200") {
                    for i in 0..<200 {
                        _ = measure(i < 100 ? "childFirst" : "childLast") {
                            store.openChildTab(urlString: "https://child.example/\(i)", from: fixture[0], activate: false)
                        }
                    }
                }
                precondition(store.childTabs(of: fixture[0].id).count == 202)
                let openCounts = [Probe.full, Probe.prepends]
                let target = fixture[3]
                for i in 0..<60 {
                    measure("title") { precondition(store.updateMetadata(tabID: target.id, url: target.urlString, title: "T\(i)")) }
                    measure("url") { precondition(store.updateMetadata(tabID: fixture[4].id, url: "https://u.example/\(i)", title: "U")) }
                }
                let snap = measure("snapshot") { store.tabListSnapshot() }
                let collapsed = Set(fixture.prefix(300).map(\.id))
                func rows(_ hidden: Set<UUID>) -> Int {
                    #if CACHED_ROWS
                    return snap.rows(filter: .all, chip: "", collapsed: hidden).count
                    #else
                    return TabListSnapshot.flatRows(in: snap.clusters(filter: .all, chip: "", activeRootID: nil),
                                                    collapsed: hidden).count
                    #endif
                }
                for i in 0..<40 {
                    measure("expand") { precondition(rows(i % 2 == 0 ? collapsed : []) > 0) }
                }
                for i in 0..<40 {
                    measure("selectRows") {
                        precondition(store.selectTab(fixture[i].id))
                        precondition(store.tabListSnapshot() === snap && rows([]) == n + 212)
                    }
                    measure("organizer") {
                        let query = i % 2 == 0 ? "" : "Việt 3"
                        #if CACHED_ROWS
                        let (visible, ids) = snap.organizerRows(query: query, tag: nil, domain: "")
                        #else
                        let candidates = snap.clusters.flatMap { [$0.root] + $0.children }
                        let matches = query.isEmpty ? nil : Set(snap.search(query).map(\.id))
                        let visible = candidates.filter { matches?.contains($0.id) ?? true }
                        let ids = Set(visible.map(\.id))
                        #endif
                        precondition(!visible.isEmpty && visible.count == ids.count)
                    }
                    measure("searchFilter") {
                        precondition(!snap.search("Việt \(i % 10)").isEmpty)
                        precondition(!snap.clusters(filter: .domain, chip: "s\(i % 17).example", activeRootID: nil).isEmpty)
                    }
                }
                #if !PRE_ORGANIZER
                let ids = Set(fixture.filter { $0.groupRootID != nil }.prefix(100).map(\.id))
                _ = try store.editOrganizer(.createTag("Test"), at: store.organizerRevision)
                let editor = store.organizerRevision
                let undo = try measure("batch100") {
                    try store.editOrganizer(.membership(ids, add: [store.tagCatalog.last!.id], remove: []), at: editor)!
                }
                try withExtendedLifetime(editor) {
                    for i in 0..<40 {
                        measure("heldEdit") { precondition(store.updateMetadata(tabID: target.id, url: target.urlString, title: "H\(i)")) }
                    }
                    // 1040409 used a global UInt64 and rejected unrelated edits.
                    // Keep the same workload and verify that historical contract.
                    if (editor as Any) is UInt64 {
                        do {
                            try store.undoOrganizer(undo)
                            preconditionFailure("Expected the legacy stale guard")
                        } catch BrowserStore.OrganizerError.stale {}
                    } else {
                        try store.undoOrganizer(undo)
                    }
                }
                try measure("graph100") {
                    let move = try store.editOrganizer(.reparent(ids, to: target.id), at: store.organizerRevision)!
                    try store.undoOrganizer(move)
                }
                measure("closeUndo") {
                    _ = store.requestTabClose(target.id, undoable: true)
                    precondition(store.undoLastAction())
                }
                #endif
                store.flushSaveState()
                precondition(!store.saveFailed)
                let structural = [Probe.full, Probe.prepends, Probe.urlDeltas, Probe.snapshots, Probe.flatBuilds, Probe.encodes, Probe.writes]
                Probe.reset()
                block = true
                var done = false
                measure("busyDurable") {
                    store.updateMetadata(tabID: target.id, url: target.urlString, title: "Start")
                    store.finishTabClosesAndSave { done = true }
                    precondition(entered.wait(timeout: .now() + 30) == .success)
                    measure("burst100") {
                        for i in 0..<100 {
                            store.updateMetadata(tabID: target.id, url: target.urlString, title: "B\(i)")
                        }
                    }
                    resume.signal()
                    let limit = Date().addingTimeInterval(30)
                    while !done && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.001)) }
                    precondition(done && !store.saveFailed)
                }
                precondition(Probe.encodes == 2 && Probe.writes == 2)
                precondition(BrowserStore(documents: dir, diagnostics: diag).tab(withID: target.id)?.title == "B99")
                if trial == 5 {
                    print(n, "opens(full,prepend)", openCounts, "mix(reindex,prepend,urlDelta,snapshot,rows,encode,write)", structural,
                          "busy(backlog,encode,write)", Probe.backlog, Probe.encodes, Probe.writes)
                }
            }
            for key in samples.keys.sorted() {
                let values = samples[key]!.sorted()
                func percentile(_ p: Double) -> String {
                    String(format: "%.5f", values[Int(ceil(p * Double(values.count))) - 1])
                }
                print(n, key, values.count, percentile(0.5), values.count >= 20 ? percentile(0.95) : "-",
                      values.count >= 100 ? percentile(0.99) : "-")
            }
        }
    }
}
