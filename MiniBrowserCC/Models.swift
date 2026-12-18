import Foundation
import SwiftUI

enum AdBlockMode: String, CaseIterable, Codable, Identifiable {
    case off = "Tắt"
    case light = "Nhẹ"
    case heavy = "Mạnh"
    var id: String { rawValue }
}

struct BrowserTab: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var urlString: String
    var title: String
    var createdAt: Date = Date()

    var domain: String {
        guard let url = URL(string: urlString), let host = url.host?.lowercased() else {
            return "khác"
        }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    var normalizedKey: String {
        URLNormalizer.normalize(urlString)
    }
}

struct CheckedEntry: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var normalizedURL: String
    var displayURL: String
    var note: String
    var checkedAt: Date = Date()
}

enum URLNormalizer {
    static func normalize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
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

    static func coerceInputToURL(_ input: String) -> String {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "https://duckduckgo.com" }
        if s.hasPrefix("http://") || s.hasPrefix("https://") {
            return s
        }
        if s.contains(".") && !s.contains(" ") {
            return "https://" + s
        }
        let encoded = s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s
        return "https://duckduckgo.com/?q=\(encoded)"
    }
}

final class BrowserStore: ObservableObject {
    @Published var tabs: [BrowserTab] = []
    @Published var activeTabID: UUID?
    @Published var checkedEntries: [CheckedEntry] = []
    @Published var adBlockMode: AdBlockMode = .light {
        didSet { saveState() }
    }
    @Published var pendingMediaURLs: [String] = []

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

    var duplicateTabCount: Int {
        var seen = Set<String>()
        var dupes = 0
        for tab in tabs {
            if seen.contains(tab.normalizedKey) { dupes += 1 } else { seen.insert(tab.normalizedKey) }
        }
        return dupes
    }

    var tabsGroupedByDomain: [(domain: String, tabs: [BrowserTab])] {
        let dict = Dictionary(grouping: tabs, by: { $0.domain })
        return dict.keys.sorted().map { key in
            (domain: key, tabs: dict[key] ?? [])
        }
    }

    init() {
        loadState()
        if tabs.isEmpty {
            let first = BrowserTab(urlString: "https://duckduckgo.com", title: "Trang mới")
            tabs = [first]
            activeTabID = first.id
        }
    }

    func openNewTab(urlString: String, title: String = "Đang tải…", activate: Bool = true) {
        let tab = BrowserTab(urlString: URLNormalizer.coerceInputToURL(urlString), title: title)
        tabs.insert(tab, at: 0)
        if activate { activeTabID = tab.id }
        saveState()
    }

    func closeTab(_ id: UUID) {
        tabs.removeAll { $0.id == id }
        if activeTabID == id {
            activeTabID = tabs.first?.id
        }
        if tabs.isEmpty {
            let fresh = BrowserTab(urlString: "https://duckduckgo.com", title: "Trang mới")
            tabs = [fresh]
            activeTabID = fresh.id
        }
        saveState()
    }

    func closeAndMarkChecked(_ tab: BrowserTab, note: String) {
        let key = tab.normalizedKey
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let idx = checkedEntries.firstIndex(where: { $0.normalizedURL == key }) {
            checkedEntries[idx].note = trimmedNote
            checkedEntries[idx].checkedAt = Date()
        } else {
            checkedEntries.insert(
                CheckedEntry(normalizedURL: key, displayURL: tab.urlString, note: trimmedNote),
                at: 0
            )
        }
        closeTab(tab.id)
    }

    func checkedEntry(for urlString: String) -> CheckedEntry? {
        let key = URLNormalizer.normalize(urlString)
        return checkedEntries.first(where: { $0.normalizedURL == key })
    }

    func removeDuplicateTabs() {
        var seen = Set<String>()
        var kept: [BrowserTab] = []
        for tab in tabs {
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
        let existingKeys = Set(tabs.map { $0.normalizedKey })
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
        tabs.map { $0.urlString }.joined(separator: "\n")
    }

    func exportCheckedAsText() -> String {
        checkedEntries.map { entry in
            entry.note.isEmpty ? entry.displayURL : "\(entry.displayURL) # \(entry.note)"
        }.joined(separator: "\n")
    }

    func clearAllData() {
        checkedEntries.removeAll()
        pendingMediaURLs.removeAll()
        let fresh = BrowserTab(urlString: "https://duckduckgo.com", title: "Trang mới")
        tabs = [fresh]
        activeTabID = fresh.id
        saveState()
    }

    private struct Snapshot: Codable {
        var tabs: [BrowserTab]
        var activeTabID: UUID?
        var checkedEntries: [CheckedEntry]
        var adBlockMode: AdBlockMode
    }

    func saveState() {
        let snap = Snapshot(tabs: tabs, activeTabID: activeTabID, checkedEntries: checkedEntries, adBlockMode: adBlockMode)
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
    }
}
