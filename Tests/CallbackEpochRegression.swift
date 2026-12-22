import Foundation

@main
struct CallbackEpochRegression {
    static func main() {
        let tab = UUID()
        let first = PiPSource(tabID: tab, document: "frame-a", video: 1)
        let second = PiPSource(tabID: tab, document: "frame-b", video: 1)
        let sibling = PiPSource(tabID: tab, document: "frame-a", video: 2)
        let otherTab = PiPSource(tabID: UUID(), document: "frame-a", video: 1)
        var ownership = PiPOwnership()
        ownership.update(first, active: true)
        ownership.update(second, active: false)
        ownership.update(sibling, active: false)
        ownership.clear(tabID: otherTab.tabID)
        precondition(ownership.source == first)
        ownership.update(otherTab, active: true)
        ownership.update(first, active: false)
        precondition(ownership.source == otherTab)
        ownership.clear(tabID: otherTab.tabID)
        precondition(ownership.source == nil)

        var selected = CallbackEpoch()
        var page = CallbackEpoch()
        let a = selected.value
        let a1 = page.value
        selected.invalidate() // A -> B
        selected.invalidate() // B -> A
        precondition(selected.value != a && page.value == a1)
        let returnedToA = selected.value
        page.invalidate() // A1 -> A2
        precondition(page.value != a1 && selected.value == returnedToA)
        let recreated = CallbackEpoch()
        precondition(recreated.value != page.value)

        final class HistoryItem {}
        let originalEntry = HistoryItem()
        let laterEntry = HistoryItem()
        let recreatedEntry = HistoryItem()
        var liveHistory = InitialChildHistory(item: originalEntry)
        precondition(liveHistory.contains(originalEntry, isLoading: false))
        precondition(!liveHistory.contains(laterEntry, isLoading: false))
        precondition(!liveHistory.contains(originalEntry, isLoading: true))
        precondition(liveHistory.contains(originalEntry, isLoading: false)) // Back to the first entry.
        let recreatedHistory = InitialChildHistory<HistoryItem>()
        precondition(!recreatedHistory.contains(recreatedEntry, isLoading: false))
        liveHistory.item = nil // WebContent termination.
        precondition(!liveHistory.contains(originalEntry, isLoading: false))
    }
}
