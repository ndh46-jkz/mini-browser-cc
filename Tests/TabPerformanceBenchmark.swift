import Foundation

@main
struct TabPerformanceBenchmark {
    private enum Scenario: String, CaseIterable {
        case openProjection, metadata, stageUndo, closeChecked, selection
    }

    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for size in [800, 1_400, 2_000, 5_000] {
            let fixture = makeTabs(size)
            for mode in DiagnosticsMode.allCases {
                var samples: [Scenario: [Double]] = [:]
                for trial in 0..<5 {
                    let directory = root.appendingPathComponent("\(size)-\(mode.rawValue)-\(trial)")
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let diagnostics = Diagnostics(directory: directory.appendingPathComponent("Diagnostics"),
                                                  scheduleBatch: { _, _ in })
                    let store = BrowserStore(documents: directory, diagnostics: diagnostics)
                    store.replaceTabs(fixture)
                    store.selectTab(fixture[0].id)
                    diagnostics.setMode(mode, tabCount: size)
                    func measure<T>(_ scenario: Scenario, _ work: () -> T) -> T {
                        let start = DispatchTime.now().uptimeNanoseconds
                        let result = work()
                        if trial > 0 {
                            samples[scenario, default: []].append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                        }
                        return result
                    }
                    let open = measure(.openProjection) {
                        let snapshot = store.tabListSnapshot()
                        _ = snapshot.clusters(filter: .all, chip: "", activeRootID: store.tabListActiveRootID)
                        return snapshot
                    }
                    precondition(open.count == size)
                    for index in 0..<12 {
                        // These raw IDs are children or standalones. The large and small clusters
                        // still contribute to the full list, active-root ordering and search workload.
                        let item = fixture[301 + index]
                        let snapshot = measure(.metadata) {
                            _ = store.updateMetadata(tabID: item.id, url: item.urlString, title: "Edited \(index)")
                            let snapshot = store.tabListSnapshot()
                            _ = snapshot.clusters(filter: .all, chip: "", activeRootID: store.tabListActiveRootID)
                            return snapshot
                        }
                        precondition(snapshot.count == size)
                        measure(.selection) {
                            store.selectTab(item.id)
                            let current = store.tabListSnapshot()
                            _ = current.clusters(filter: .all, chip: "", activeRootID: store.tabListActiveRootID)
                        }
                        measure(.stageUndo) {
                            _ = store.requestTabClose(item.id, staged: true)
                            let staged = store.tabListSnapshot()
                            precondition(staged.count == size - 1)
                            _ = staged.search("fixture")
                            _ = staged.domains
                            _ = staged.clusters(filter: .domain, chip: "site7.example", activeRootID: store.tabListActiveRootID)
                            store.undoPendingTabClose()
                            let restored = store.tabListSnapshot()
                            precondition(restored.count == size)
                            _ = restored.clusters(filter: .all, chip: "", activeRootID: store.tabListActiveRootID)
                        }
                    }
                    for index in 0..<6 {
                        let item = fixture[351 + index]
                        measure(.closeChecked) {
                            _ = store.requestTabClose(item.id, checkedURL: item.urlString, staged: false)
                            let closed = store.tabListSnapshot()
                            precondition(closed.count == size - index - 1)
                            _ = closed.groups
                            _ = closed.clusters(filter: .group, chip: "group 1", activeRootID: store.tabListActiveRootID)
                        }
                    }
                    diagnostics.setMode(.off)
                    let done = DispatchSemaphore(value: 0)
                    diagnostics.flush { done.signal() }
                    precondition(done.wait(timeout: .now() + 10) == .success)
                }
                for scenario in Scenario.allCases {
                    let values = samples[scenario]!.sorted()
                    let p50 = values[(values.count - 1) / 2]
                    let p95 = values[Int((Double(values.count) * 0.95).rounded(.up)) - 1]
                    print(String(format: "%d %@ %@ n=%d p50=%.3f p95=%.3f min=%.3f max=%.3f",
                                 size, mode.rawValue, scenario.rawValue, values.count, p50, p95, values[0], values.last!))
                }
            }
        }
    }

    private static func makeTabs(_ size: Int) -> [BrowserTab] {
        var tabs: [BrowserTab] = []
        for index in 0..<size {
            // A large branch, then many small branches and standalone tabs.
            let parent: UUID?
            if (1...120).contains(index) {
                parent = tabs[0].id
            } else if index > 120, index % 5 == 1 || index % 5 == 2 {
                parent = tabs[index - index % 5].id
            } else {
                parent = nil
            }
            // Use single-purpose standalone IDs in the mutation loop.
            let standalone = (301..<313).contains(index) || (351..<358).contains(index)
            tabs.append(BrowserTab(urlString: "https://site\(index % 29).example/fixture/\(index)",
                                   title: "Fixture \(index)", createdAt: Date(timeIntervalSince1970: Double(index / 2)),
                                   groupRootID: standalone ? nil : parent, groupTag: "group \(index % 9)"))
        }
        return tabs
    }
}
