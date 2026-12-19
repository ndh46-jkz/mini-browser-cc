import Foundation
import SwiftUI

enum AdBlockMode: String, CaseIterable, Codable, Identifiable {
    case off = "Tắt"
    case light = "Nhẹ"
    case medium = "Vừa"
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
        switch self {
        case .google:
            var comps = URLComponents(string: "https://www.google.com/search")
            comps?.queryItems = [URLQueryItem(name: "q", value: query)]
            return comps?.string ?? "https://www.google.com/"
        case .duckduckgo:
            var comps = URLComponents(string: "https://duckduckgo.com/")
            comps?.queryItems = [URLQueryItem(name: "q", value: query)]
            return comps?.string ?? "https://duckduckgo.com/"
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
    /// `nil` = Tab mẹ (top-level). Khác `nil` = Tab con thuộc về `groupRootID`.
    var groupRootID: UUID? = nil
    /// `true` khi mở tab Trang chủ trống do nhấn giữ nút vuông Tabs (bấm Back sẽ tự đóng & quay lại).
    var isHomeFromHold: Bool? = nil
    /// Tab trước đó khi nhấn giữ nút Tabs mở trang chủ trống.
    var prevTabID: UUID? = nil
    /// Tên nhóm thẻ tùy chỉnh do người dùng gắn (nil = chưa thuộc nhóm nào).
    var groupTag: String? = nil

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

struct OpenedTabToast: Identifiable, Equatable {
    let id: UUID = UUID()
    let tabID: UUID
    let label: String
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
    @Published var customGroups: [String] = []
    @Published var adBlockMode: AdBlockMode = .light {
        didSet { saveState() }
    }
    @Published var searchEngine: SearchEngine = .google {
        didSet { saveState() }
    }
    /// Mặc định TẮT ở v0.2.1; giữ code scanMedia() để bật lại khi ccclb ghi được vào Basecore ở v0.3.
    @Published var showMediaFloatingButton: Bool = false {
        didSet { saveState() }
    }
    @Published var pendingMediaURLs: [String] = []
    @Published var activeCheckedToast: CheckedToast?
    @Published var activeOpenedToast: OpenedTabToast?
    @Published var extensionBadgeText: String = ""
    @Published var extensionBadgeVisible: Bool = false
    @Published var basecoreBookmarkName: String?

    /// Thông báo đóng tab để WebViewPool giải phóng WKWebView khỏi RAM ngay.
    var onTabClosed: ((UUID) -> Void)?

    private var toastDismissWorkItem: DispatchWorkItem?
    private var openToastDismissWorkItem: DispatchWorkItem?
    private let saveQueue = DispatchQueue(label: "local.minibrowser.cc.save", qos: .utility)
    private var pendingSaveWork: DispatchWorkItem?
    private let basecoreBookmarkKey = "minicc_basecore_folder_bookmark"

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

    /// Các Tab mẹ (cấp 2, `groupRootID == nil`).
    var parentTabs: [BrowserTab] {
        tabs.filter { $0.groupRootID == nil }
    }

    /// Chia 3 tầng: Tên miền -> Tab mẹ -> Tab con.
    var parentTabsGroupedByDomain: [(domain: String, roots: [BrowserTab])] {
        let grouped = Dictionary(grouping: parentTabs, by: { $0.domain })
        return grouped.keys.sorted().map { key in
            (domain: key, roots: grouped[key] ?? [])
        }
    }

    /// Các Tab con thuộc 1 Tab mẹ cụ thể (cấp 3).
    func childTabs(of rootID: UUID) -> [BrowserTab] {
        tabs.filter { $0.groupRootID == rootID }
    }

    /// Root ID của tab đang mở (chính nó nếu là Tab mẹ).
    func groupRootID(for tab: BrowserTab) -> UUID {
        tab.groupRootID ?? tab.id
    }

    /// Danh sách nhóm thẻ tùy chỉnh hiện có (gồm nhóm đã tạo + nhóm đang gắn trên tab).
    var availableGroups: [String] {
        var result: [String] = []
        var seen = Set<String>()
        for g in customGroups {
            let trimmed = g.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed.lowercased()).inserted {
                result.append(trimmed)
            }
        }
        for tab in tabs {
            if let g = tab.groupTag?.trimmingCharacters(in: .whitespacesAndNewlines),
               !g.isEmpty,
               seen.insert(g.lowercased()).inserted {
                result.append(g)
            }
        }
        return result
    }

    /// Các nhóm thẻ đang thực sự có ít nhất 1 tab mở.
    var activeTabGroups: [String] {
        var result: [String] = []
        var seen = Set<String>()
        for tab in tabs {
            if let g = tab.groupTag?.trimmingCharacters(in: .whitespacesAndNewlines),
               !g.isEmpty,
               seen.insert(g.lowercased()).inserted {
                result.append(g)
            }
        }
        return result
    }

    func assignGroup(_ name: String?, to tabID: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            tabs[idx].groupTag = nil
        } else {
            tabs[idx].groupTag = trimmed
            if !customGroups.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                customGroups.append(trimmed)
            }
        }
        saveState()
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
        basecoreBookmarkName = resolveBasecoreFolderURL()?.lastPathComponent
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

    @discardableResult
    func openNewTab(urlString: String = URLNormalizer.homeURL,
                    title: String = "Trang chủ",
                    activate: Bool = true,
                    groupRootID: UUID? = nil,
                    isHomeFromHold: Bool = false,
                    prevTabID: UUID? = nil) -> BrowserTab {
        let resolved = URLNormalizer.coerceInputToURL(urlString, engine: searchEngine)
        let tabTitle = resolved == URLNormalizer.homeURL ? "Trang chủ" : title
        let tab = BrowserTab(
            urlString: resolved,
            title: tabTitle,
            groupRootID: groupRootID,
            isHomeFromHold: isHomeFromHold ? true : nil,
            prevTabID: prevTabID
        )
        tabs.insert(tab, at: 0)
        if activate {
            activeTabID = tab.id
        } else {
            showOpenedToast(tabID: tab.id, label: groupRootID == nil ? "Đã mở tab ngoài" : "Đã mở tab trong nhóm")
        }
        saveState()
        return tab
    }

    @discardableResult
    func openChildTab(urlString: String, from sourceTab: BrowserTab, activate: Bool = true) -> BrowserTab {
        let rootID = groupRootID(for: sourceTab)
        let validRoot: UUID? = tabs.contains(where: { $0.id == rootID }) ? rootID : nil
        return openNewTab(urlString: urlString, title: "Đang tải…", activate: activate, groupRootID: validRoot)
    }

    /// Tách 1 tab con ra thành Tab mẹ độc lập (`groupRootID = nil`).
    func detachChildTab(_ tabID: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }), tabs[idx].groupRootID != nil else { return }
        tabs[idx].groupRootID = nil
        saveState()
    }

    func closeTab(_ id: UUID) {
        let children = tabs.filter { $0.groupRootID == id }
        tabs.removeAll { $0.id == id }
        onTabClosed?(id)
        // Nếu đóng Tab mẹ mà còn Tab con, đôn Tab con đầu tiên lên làm Tab mẹ mới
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
        for tab in groupTabs {
            onTabClosed?(tab.id)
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

    func showOpenedToast(tabID: UUID, label: String) {
        openToastDismissWorkItem?.cancel()
        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            activeOpenedToast = OpenedTabToast(tabID: tabID, label: label)
        }
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.2)) {
                self?.activeOpenedToast = nil
            }
        }
        openToastDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: work)
    }

    func dismissOpenedToast() {
        openToastDismissWorkItem?.cancel()
        withAnimation(.easeOut(duration: 0.15)) {
            activeOpenedToast = nil
        }
    }

    func checkedEntry(for urlString: String) -> CheckedEntry? {
        guard urlString.lowercased() != URLNormalizer.homeURL else { return nil }
        let key = URLNormalizer.normalize(urlString)
        return checkedEntries.first(where: { $0.normalizedURL == key })
    }

    func containsBookmark(urlString: String) -> Bool {
        let key = URLNormalizer.normalize(urlString)
        return bookmarks.contains { URLNormalizer.normalize($0.urlString) == key }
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
            } else {
                onTabClosed?(tab.id)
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
        for tab in tabs { onTabClosed?(tab.id) }
        checkedEntries.removeAll()
        pendingMediaURLs.removeAll()
        let fresh = BrowserTab(urlString: URLNormalizer.homeURL, title: "Trang chủ")
        tabs = [fresh]
        activeTabID = fresh.id
        saveState()
    }

    // MARK: - Security-Scoped Bookmark cho thư mục Basecore / Scriptable (chỉ đọc)
    func saveBasecoreFolderBookmark(url: URL) -> Bool {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(data, forKey: basecoreBookmarkKey)
            basecoreBookmarkName = url.lastPathComponent
            return true
        } catch {
            return false
        }
    }

    func clearBasecoreFolderBookmark() {
        UserDefaults.standard.removeObject(forKey: basecoreBookmarkKey)
        basecoreBookmarkName = nil
    }

    func resolveBasecoreFolderURL() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: basecoreBookmarkKey) else { return nil }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) else {
            return nil
        }
        if isStale {
            _ = saveBasecoreFolderBookmark(url: url)
        }
        return url
    }

    private struct Snapshot: Codable {
        var tabs: [BrowserTab]
        var activeTabID: UUID?
        var checkedEntries: [CheckedEntry]
        var adBlockMode: AdBlockMode
        var searchEngine: SearchEngine?
        var bookmarks: [BookmarkItem]?
        var showMediaFloatingButton: Bool?
        var customGroups: [String]?
    }

    /// Ghi JSON nền có debounce để đóng/sửa tab không bị khựng trên luồng chính.
    func saveState() {
        let snap = Snapshot(
            tabs: tabs,
            activeTabID: activeTabID,
            checkedEntries: checkedEntries,
            adBlockMode: adBlockMode,
            searchEngine: searchEngine,
            bookmarks: bookmarks,
            showMediaFloatingButton: showMediaFloatingButton,
            customGroups: customGroups
        )
        let targetURL = stateURL
        pendingSaveWork?.cancel()
        let work = DispatchWorkItem {
            if let data = try? JSONEncoder().encode(snap) {
                try? data.write(to: targetURL, options: .atomic)
            }
        }
        pendingSaveWork = work
        saveQueue.asyncAfter(deadline: .now() + 0.15, execute: work)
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
        showMediaFloatingButton = snap.showMediaFloatingButton ?? false
        customGroups = snap.customGroups ?? []
    }
}