// BrowserStore+Branch.swift — MiniCC v0.3.5
import Foundation

extension BrowserStore {
    /// Đóng tab mẹ và rã nhánh: mọi tab con trở thành tab độc lập (`groupRootID = nil`, `wasAdopted = nil`), giữ nguyên `groupTag`.
    func closeParentAndDissolveBranch(_ parentID: UUID) {
        let closingTabs = tabs.filter { $0.id == parentID }
        guard !closingTabs.isEmpty else { return }
        tabs.removeAll { $0.id == parentID }
        recordClosedTabs(closingTabs)
        onTabClosed?(parentID)
        for idx in tabs.indices where tabs[idx].groupRootID == parentID {
            tabs[idx].groupRootID = nil
            tabs[idx].wasAdopted = nil
        }
        if activeTabID == parentID {
            activeTabID = tabs.max(by: { ($0.lastAccessedAt ?? $0.createdAt) < ($1.lastAccessedAt ?? $1.createdAt) })?.id
        }
        if tabs.isEmpty {
            let fresh = BrowserTab(urlString: URLNormalizer.homeURL, title: "Trang chủ")
            tabs = [fresh]
            activeTabID = fresh.id
        }
        saveState()
    }
}
