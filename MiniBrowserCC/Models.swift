import Foundation
import SwiftUI

enum AdBlockMode: String, CaseIterable, Codable, Identifiable {
    case off = "Tắt"
    case light = "Nhẹ"
    case heavy = "Mạnh"
    var id: String { rawValue }
}

enum SearchEngine: String, CaseIterable, Codable, Identifiable {
    case google = "Google"
    case duckduckgo = "DuckDuckGo"
    var id: String { rawValue }

    var badgeLetter: String {
        self == .google ? "G" : "D"
    }

    var placeholder: String {
        self == .google ? "Tìm với Google hoặc nhập URL..." : "Tìm với DuckDuckGo hoặc nhập URL..."
    }

    func searchURL(for query: String) -> String {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        switch self {
        case .google:
            return "https://www.google.com/search?q=\(encoded)"
        case .duckduckgo:
            return "https://duckduckgo.com/?q=\(encoded)"
        }
    }
}

enum ImageSearchEngine: String, CaseIterable, Identifiable {
    case yandexImages = "Yandex Images"
    case bingVisual = "Bing Visual"
    var id: String { rawValue }

    var homeURL: String {
        switch self {
        case .yandexImages: return "https://yandex.com/images/"
        case .bingVisual: return "https://www.bing.com/images"
        }
    }

    var subtitle: String {
        switch self {
        case .yandexImages: return "Mạnh ảnh giống & khuôn mặt"
        case .bingVisual: return "Gọn, tiếng Anh, cắt góc tốt"
        }
    }

    var badge: String {
        self == .yandexImages ? "Y" : "B"
    }
}

struct BookmarkItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var urlString: String

    var shortLabel: String {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { return String(clean.prefix(2)).uppercased() }
        return "•"
    }
}

struct BrowserTab: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var urlString: String
    var title: String
    var createdAt: Date = Date()
    /// `nil` = Tab tổng (top-level). Khác `nil` = Tab con thuộc về `groupRootID` (tối đa 2 cấp).
    var groupRootID: UUID? = nil

    var isHome: Bool {
        urlString.lowercased() == URLNormalizer.homeURL
    }

    var domain: String {
        if isHome { return "trang chủ" }
        guard let url = URL(string: urlString), let host = url.host?.lowercased() else {
            return "khác"
        }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    var normalizedKey: String {
        URLNormalizer.normalize(urlString)
    }

    var isXamVN: Bool {
        guard let host = URL(string: urlString)?.host?.lowercased() else { return false }
        return host.contains("xamvn")
    }
}

struct CheckedEntry: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var normalizedURL: String
    var displayURL: String
    var note: String
    var checkedAt: Date = Date()
}

struct CheckedToast: Identifiable, Equatable {
    let id: UUID = UUID()
    let entryID: UUID
    let displayURL: String
}

enum URLNormalizer {
    static let homeURL = "minicc://home"

    static func normalize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased() == homeURL { return homeURL }
        guard var components = URLComponents(string: trimmed) else {
            return trimmed.lowercased()
        }
        components.fragment = nil
        if let items = components.queryItems {
            let filtered = items.filter { item in
                let k = item.name.lowercased()
                return !k.hasPrefix("utm_") && k != "fbclid" && k != "gclid"
            }
            components.queryItems = filtered.isEmpty ? nil : filtered
        }
        var result = components.string ?? trimmed
        while result.hasSuffix("/") && result.count > 8 {
            result.removeLast()
        }
        return result.lowercased()
    }

    static func cleanURLForCopy(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed) else { return trimmed }
        if let items = components.queryItems {
            let filtered = items.filter { item in
                let k = item.name.lowercased()
                return !k.hasPrefix("utm_") && k != "fbclid" && k != "gclid"
            }
            components.queryItems = filtered.isEmpty ? nil : filtered
        }
        return components.string ?? trimmed
    }

    static func coerceInputToURL(_ input: String, engine: SearchEngine = .google) -> String {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty || s.lowercased() == homeURL { return homeURL }
        if s.hasPrefix("http://") || s.hasPrefix("https://") {
            return s
        }
        if s.contains(".") && !s.contains(" ") {
            return "https://" + s
        }
        return engine.searchURL(for: s)
    }
}

final class BrowserStore: ObservableObject {
    @Published var tabs: [BrowserTab] = []
    @Published var activeTabID: UUID?
    @Published var checkedEntries: [CheckedEntry] = []
    @Published var bookmarks: [BookmarkItem] = []
    @Published var adBlockMode: AdBlockMode = .light {
        didSet { saveState() }
    }
    @Published var searchEngine: SearchEngine = .google {
        didSet { saveState() }
    }
    @Published var pendingMediaURLs: [String] = []
    @Published var activeCheckedToast: CheckedToast?
    @Published var extensionBadgeText: String = ""
    @Published var extensionBadgeVisible: Bool = false

    private var toastDismissWorkItem: DispatchWorkItem?

    private var stateURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("minibrowser_state.json")
    }

    var activeTab: BrowserTab? {
        get { tabs.first(where: { $0.id == activeTabID }) }
        set {
            guard let updated = newValue, let idx = tabs.firstIndex(where: { $0.id == updated.id }) else { return }
            tabs[idx] = updated
            saveState()
        }
    }

    /// Các Tab tổng (cấp 1, `groupRootID == nil`).
    var parentTabs: [BrowserTab] {
        tabs.filter { $0.groupRootID == nil }
    }

    /// Các Tab con thuộc 1 Tab tổng cụ thể (cấp 2).
    func childTabs(of rootID: UUID) -> [BrowserTab] {
        tabs.filter { $0.groupRootID == rootID }
    }

    /// Root ID của tab đang mở (chính nó nếu là Tab tổng).
    func groupRootID(for tab: BrowserTab) -> UUID {
        tab.groupRootID ?? tab.id
    }

    var duplicateTabCount: Int {
        var seen = Set<String>()
        var dupes = 0
        for tab in tabs where !tab.isHome {
            if seen.contains(tab.normalizedKey) { dupes += 1 } else { seen.insert(tab.normalizedKey) }
        }
        return dupes
    }

    init() {
        loadState()
        if bookmarks.isEmpty {
            bookmarks = [
                BookmarkItem(title: "YouTube", urlString: "https://m.youtube.com"),
                BookmarkItem(title: "GitHub", urlString: "https://github.com"),
                BookmarkItem(title: "Reddit", urlString: "https://www.reddit.com"),
                BookmarkItem(title: "AI Studio", urlString: "https://aistudio.google.com"),
                BookmarkItem(title: "OpenRouter", urlString: "https://openrouter.ai"),
                BookmarkItem(title: "Drive", urlString: "https://drive.google.com")
            ]
        }
        if tabs.isEmpty {
            let first = BrowserTab(urlString: URLNormalizer.homeURL, title: "Trang chủ")
            tabs = [first]
            activeTabID = first.id
        }
    }

    func openNewTab(urlString: String = URLNormalizer.homeURL, title: String = "Trang chủ", activate: Bool = true, groupRootID: UUID? = nil) {
        let resolved = URLNormalizer.coerceInputToURL(urlString, engine: searchEngine)
        let tabTitle = resolved == URLNormalizer.homeURL ? "Trang chủ" : title
        let tab = BrowserTab(urlString: resolved, title: tabTitle, groupRootID: groupRootID)
        tabs.insert(tab, at: 0)
        if activate { activeTabID = tab.id }
        saveState()
    }

    func openChildTab(urlString: String, from sourceTab: BrowserTab, activate: Bool = true) {
        let rootID = groupRootID(for: sourceTab)
        // Đảm bảo root vẫn tồn tại, tránh orphan tab
        let validRoot: UUID? = tabs.contains(where: { $0.id == rootID }) ? rootID : nil
        openNewTab(urlString: urlString, title: "Đang tải…", activate: activate, groupRootID: validRoot)
    }

    func closeTab(_ id: UUID) {
        let children = tabs.filter { $0.groupRootID == id }
        tabs.removeAll { $0.id == id }
        // Nếu đóng Tab tổng mà còn Tab con, đôn Tab con đầu tiên lên thành Tab tổng mới
        if let firstChild = children.first, let idx = tabs.firstIndex(where: { $0.id == firstChild.id }) {
            let newRootID = firstChild.id
            tabs[idx].groupRootID = nil
            for child in children.dropFirst() {
                if let cIdx = tabs.firstIndex(where: { $0.id == child.id }) {
                    tabs[cIdx].groupRootID = newRootID
                }
            }
        }
        if activeTabID == id {
            activeTabID = tabs.first?.id
        }
        if tabs.isEmpty {
            let fresh = BrowserTab(urlString: URLNormalizer.homeURL, title: "Trang chủ")
            tabs = [fresh]
            activeTabID = fresh.id
        }
        saveState()
    }

    func closeGroup(rootID: UUID, markChecked: Bool = false) {
        let groupTabs = tabs.filter { $0.id == rootID || $0.groupRootID == rootID }
        if markChecked {
            for tab in groupTabs where !tab.isHome {
                upsertCheckedEntry(for: tab, note: nil)
            }
        }
        tabs.removeAll { $0.id == rootID || $0.groupRootID == rootID }
        if let active = activeTabID, !tabs.contains(where: { $0.id == active }) {
            activeTabID = tabs.first?.id
        }
        if tabs.isEmpty {
            let fresh = BrowserTab(urlString: URLNormalizer.homeURL, title: "Trang chủ")
            tabs = [fresh]
            activeTabID = fresh.id
        }
        saveState()
    }

    func exportGroupURLs(rootID: UUID) -> String {
        tabs
            .filter { ($0.id == rootID || $0.groupRootID == rootID) && !$0.isHome }
            .map { $0.urlString }
            .joined(separator: "\n")
    }

    /// Đóng & đánh dấu "Đã check" NGAY (không popup chặn). Hiện toast bút chì 2s trên cao gắn đúng entryID.
    func closeAndMarkCheckedImmediate(_ tab: BrowserTab) {
        guard !tab.isHome else {
            closeTab(tab.id)
            return
        }
        let entry = upsertCheckedEntry(for: tab, note: nil)
        closeTab(tab.id)
        showCheckedToast(for: entry)
    }

    @discardableResult
    private func upsertCheckedEntry(for tab: BrowserTab, note: String?) -> CheckedEntry {
        let key = tab.normalizedKey
        if let idx = checkedEntries.firstIndex(where: { $0.normalizedURL == key }) {
            if let note = note {
                checkedEntries[idx].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            checkedEntries[idx].checkedAt = Date()
            return checkedEntries[idx]
        } else {
            let entry = CheckedEntry(
                normalizedURL: key,
                displayURL: tab.urlString,
                note: (note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            )
            checkedEntries.insert(entry, at: 0)
            return entry
        }
    }

    func updateCheckedNote(entryID: UUID, note: String) {
        guard let idx = checkedEntries.firstIndex(where: { $0.id == entryID }) else { return }
        checkedEntries[idx].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        checkedEntries[idx].checkedAt = Date()
        saveState()
    }

    func showCheckedToast(for entry: CheckedEntry) {
        toastDismissWorkItem?.cancel()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            activeCheckedToast = CheckedToast(entryID: entry.id, displayURL: entry.displayURL)
        }
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.2)) {
                self?.activeCheckedToast = nil
            }
        }
        toastDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    func dismissCheckedToast() {
        toastDismissWorkItem?.cancel()
        withAnimation(.easeOut(duration: 0.15)) {
            activeCheckedToast = nil
        }
    }

    func checkedEntry(for urlString: String) -> CheckedEntry? {
        guard urlString.lowercased() != URLNormalizer.homeURL else { return nil }
        let key = URLNormalizer.normalize(urlString)
        return checkedEntries.first(where: { $0.normalizedURL == key })
    }

    func addBookmark(title: String, urlString: String) {
        let coerced = URLNormalizer.coerceInputToURL(urlString, engine: searchEngine)
        guard coerced != URLNormalizer.homeURL else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        bookmarks.append(BookmarkItem(title: cleanTitle.isEmpty ? coerced : cleanTitle, urlString: coerced))
        saveState()
    }

    func updateBookmark(_ item: BookmarkItem, title: String, urlString: String) {
        guard let idx = bookmarks.firstIndex(where: { $0.id == item.id }) else { return }
        bookmarks[idx].title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        bookmarks[idx].urlString = URLNormalizer.coerceInputToURL(urlString, engine: searchEngine)
        saveState()
    }

    func removeBookmark(_ id: UUID) {
        bookmarks.removeAll { $0.id == id }
        saveState()
    }

    func removeDuplicateTabs() {
        var seen = Set<String>()
        var kept: [BrowserTab] = []
        for tab in tabs {
            if tab.isHome {
                kept.append(tab)
                continue
            }
            if !seen.contains(tab.normalizedKey) {
                seen.insert(tab.normalizedKey)
                kept.append(tab)
            }
        }
        tabs = kept
        if let id = activeTabID, !tabs.contains(where: { $0.id == id }) {
            activeTabID = tabs.first?.id
        }
        saveState()
    }

    func importURLsFromText(_ text: String) -> Int {
        let existingKeys = Set(tabs.filter { !$0.isHome }.map { $0.normalizedKey })
        let checkedKeys = Set(checkedEntries.map { $0.normalizedURL })
        var added = 0
        var seenBatch = Set<String>()

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard line.hasPrefix("http://") || line.hasPrefix("https://") else { continue }
            let key = URLNormalizer.normalize(line)
            if existingKeys.contains(key) || checkedKeys.contains(key) || seenBatch.contains(key) { continue }
            seenBatch.insert(key)
            tabs.append(BrowserTab(urlString: line, title: line))
            added += 1
        }
        if activeTabID == nil { activeTabID = tabs.first?.id }
        saveState()
        return added
    }

    func exportTabsAsText() -> String {
        tabs.filter { !$0.isHome }.map { $0.urlString }.joined(separator: "\n")
    }

    func exportCheckedAsText() -> String {
        checkedEntries.map { entry in
            entry.note.isEmpty ? entry.displayURL : "\(entry.displayURL) # \(entry.note)"
        }.joined(separator: "\n")
    }

    func clearAllData() {
        checkedEntries.removeAll()
        pendingMediaURLs.removeAll()
        let fresh = BrowserTab(urlString: URLNormalizer.homeURL, title: "Trang chủ")
        tabs = [fresh]
        activeTabID = fresh.id
        saveState()
    }

    private struct Snapshot: Codable {
        var tabs: [BrowserTab]
        var activeTabID: UUID?
        var checkedEntries: [CheckedEntry]
        var adBlockMode: AdBlockMode
        var searchEngine: SearchEngine?
        var bookmarks: [BookmarkItem]?
    }

    func saveState() {
        let snap = Snapshot(
            tabs: tabs,
            activeTabID: activeTabID,
            checkedEntries: checkedEntries,
            adBlockMode: adBlockMode,
            searchEngine: searchEngine,
            bookmarks: bookmarks
        )
        if let data = try? JSONEncoder().encode(snap) {
            try? data.write(to: stateURL, options: .atomic)
        }
    }

    private func loadState() {
        guard let data = try? Data(contentsOf: stateURL),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        tabs = snap.tabs
        activeTabID = snap.activeTabID ?? snap.tabs.first?.id
        checkedEntries = snap.checkedEntries
        adBlockMode = snap.adBlockMode
        searchEngine = snap.searchEngine ?? .google
        bookmarks = snap.bookmarks ?? []
    }
}
