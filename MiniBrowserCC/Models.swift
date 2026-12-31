// MiniCC v0.2.5 — Models.swift (patched on top of 45eb0c3)
// Changelog:
// - D1 (F-02): Add optional `wasAdopted: Bool?` on BrowserTab; set on adopt, clear on detach/undo.
// - D2 (F-06.2): Add `URLNormalizer.isDedupExempt(_:)` for search result pages.
// - D3: Add `bypassDedup: Bool` option on `openNewTab` / `openChildTab` for "Mở bản sao".
// - D4 (F-11): Support `isAdoption` + `canUndo` on `DuplicateTabToast`, natural Vietnamese copy, `undoAdoption(tabID:)`.
// - D5 (F-07): Optional `liveTabIDs: Set<UUID>` priority tier in `removeDuplicateTabs()` (keep live WKWebView/PiP first).
// - D6 (F-12): Extra URL normalization (http==https, strip www., extra tracking params, `si` on YouTube only, `#hash` opt).
// - Rule #2 (Fixed groupTag): Keep each tab's `groupTag` independent on adopt/undo and manual dedup.
// - Import rule: `importURLsFromText` always keeps the oldest existing tab (standalone or in system).
// - BUG-02: Clear `wasAdopted = nil` when promoting the first child tab to root in `closeTab`.
// - v0.2.6 (Batch Close): Add `closeTabsBatch(_:)` to commit pending tab deletions with a single `saveState()`.
// - v0.2.7 (Tier-2 Seen Warning): Optional `trackClosedHistory: Bool?` (default false); separate `Documents/seen_closed_hashes.json` (SHA-256 16-hex -> Date, capped 2000 / 90d TTL, stops recording when OFF). Always-on soft toast for `Đã check` with priority: Open Tab > Đã check > Closed.
// - v0.2.8 (MRU Jump & 2-Phase Toggles): Add optional `lastAccessedAt: Date?` on `BrowserTab`, `CloseTabJumpMode` (`.recent` MRU vs `.parent`), and optional `autoPiPOnFullscreen: Bool?` (default false). Update `closeTab`/`closeTabsBatch`/`closeGroup` to use shared `nextActiveTabID(afterClosing:)`.
// - v0.2.9 (PiP Protection, Diagnostics & D5 Order): Add optional `elementFullscreenEnabled: Bool?` (default true); promote `activePiPTabID` to top of D5 priority and demote `liveTabIDs` below inSystem/groupTag/childCount.
// - v0.2.12 (Cleanup): Remove unused `elementFullscreenEnabled` field (existing saved JSON keys are safely ignored by JSONDecoder).
// - v0.2.13 (Audit Polish & Safety): Forward `liveTabIDs`/`activePiPTabID` into `openNewTab`/`openChildTab`; add `flushSaveState()`; guard `homeURL` in `updateBookmark`; coerce URLs in `importURLsFromText`; unify group copy.
// - v0.2.14 (PiP 2x Toggle): Add optional `pipSpeed2x: Bool?` (default false) to `Snapshot` and `BrowserStore` for 1x/2x PiP playback speed.
// - v0.2.15 (Network Overlay Mode): Add optional `networkOverlayMode: NetworkOverlayMode?` (off / always / video, default .off).
// - v0.2.17 (Shortener Path Block, AtDocStart CSS, Bottom Network Pill, Gray Stall Dot, FB/Google OAuth Popup): Preserve path on generic shorteners (bit.ly, t.co, etc.) when blocking links so clean shortened URLs are not wiped out.
// - v0.2.16 (Local Blacklist & Block-Domain Toggle): Add optional `showBlockDomainMenu: Bool?`, `blockedAdDomains: [String]?`, and `blockedMediaPatterns: [String]?` (strictly local, default OFF / empty).

import Foundation
import CoreFoundation
import SwiftUI
import CryptoKit

/// v0.2.15: Công tắc 3 pha cho pill lưu lượng mạng (A/B test: Tắt / Luôn bật / Khi xem video).
enum NetworkOverlayMode: String, CaseIterable, Codable, Identifiable {
    case off
    case always
    case video

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return "Tắt"
        case .always: return "Luôn bật"
        case .video: return "Khi xem video"
        }
    }
}

enum AdBlockMode: String, CaseIterable, Codable, Identifiable {
    case off = "Tắt"
    case light = "Nhẹ"
    case medium = "Vừa"
    case heavy = "Mạnh"
    var id: String { rawValue }

    var diagnosticsLevel: UInt64 {
        switch self {
        case .off: return 0
        case .light: return 1
        case .medium: return 2
        case .heavy: return 3
        }
    }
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

struct BookmarkFolder: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var parentID: UUID? = nil
    var sortOrder: Int? = nil

    var shortLabel: String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { return String(clean.prefix(2)).uppercased() }
        return "TM"
    }
}

struct BookmarkItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var urlString: String
    var folderID: UUID? = nil
    var sortOrder: Int? = nil

    var shortLabel: String {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { return String(clean.prefix(2)).uppercased() }
        return "•"
    }
}

private struct BookmarkTreeIndex {
    let foldersByID: [UUID: BookmarkFolder]
    let childFoldersByParent: [UUID?: [BookmarkFolder]]
    let bookmarksByParent: [UUID?: [BookmarkItem]]

    static func build(folders: [BookmarkFolder], bookmarks: [BookmarkItem]) -> BookmarkTreeIndex {
        var byID: [UUID: BookmarkFolder] = [:]
        byID.reserveCapacity(folders.count)
        var uniqueFolders: [BookmarkFolder] = []
        uniqueFolders.reserveCapacity(folders.count)
        for folder in folders where byID[folder.id] == nil {
            byID[folder.id] = folder
            uniqueFolders.append(folder)
        }
        // Use per-sibling local offsets (0, 1, 2, ...) so physical deletions or edits
        // in unrelated folders can never alter tie-breaking or nil fallbacks here.
        var foldersByParent: [UUID?: [(localOffset: Int, value: BookmarkFolder)]] = [:]
        for folder in uniqueFolders {
            let parent = folder.parentID.flatMap { byID[$0] != nil ? $0 : nil }
            let localOffset = foldersByParent[parent]?.count ?? 0
            foldersByParent[parent, default: []].append((localOffset, folder))
        }
        let sortedFoldersByParent = foldersByParent.mapValues { entries in
            entries.sorted { a, b in
                let oa = a.value.sortOrder ?? a.localOffset
                let ob = b.value.sortOrder ?? b.localOffset
                if oa != ob { return oa < ob }
                return a.localOffset < b.localOffset
            }.map(\.value)
        }

        var bookmarksByParent: [UUID?: [(localOffset: Int, value: BookmarkItem)]] = [:]
        for item in bookmarks {
            let parent = item.folderID.flatMap { byID[$0] != nil ? $0 : nil }
            let localOffset = bookmarksByParent[parent]?.count ?? 0
            bookmarksByParent[parent, default: []].append((localOffset, item))
        }
        let sortedBookmarksByParent = bookmarksByParent.mapValues { entries in
            entries.sorted { a, b in
                let oa = a.value.sortOrder ?? a.localOffset
                let ob = b.value.sortOrder ?? b.localOffset
                if oa != ob { return oa < ob }
                return a.localOffset < b.localOffset
            }.map(\.value)
        }

        return BookmarkTreeIndex(
            foldersByID: byID,
            childFoldersByParent: sortedFoldersByParent,
            bookmarksByParent: sortedBookmarksByParent
        )
    }
}

enum CloseTabJumpMode: String, Codable, CaseIterable, Identifiable {
    case recent
    case parent
    var id: String { rawValue }
    var label: String {
        switch self {
        case .recent: return "Tab vừa xem"
        case .parent: return "Tab chính"
        }
    }
}

struct TabTag: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
}

typealias TabID = UUID

struct ExactResourceURL: Codable, Hashable {
    let rawValue: String

    init(_ rawValue: String) { self.rawValue = rawValue }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue.utf8.elementsEqual(rhs.rawValue.utf8)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(rawValue)
    }
}

struct NavigationKey: Hashable {
    let value: String

    init(_ url: String) { value = URLNormalizer.normalize(url) }
}

struct ResourceID: Codable, Hashable {
    let rawValue: UUID

    fileprivate init() { rawValue = UUID() }
}

struct ResourceReference: Equatable {
    let id: ResourceID
    let url: ExactResourceURL
}

struct ResourceMetadata: Codable, Equatable {
    var tagIDs: [UUID]? = nil
    var note: String? = nil
    // Legacy conflicting notes are recoverable verbatim in the note sheet.
    var alternateNotes: [String] = []

    var isEmpty: Bool { tagIDs == nil && note == nil && alternateNotes.isEmpty }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tagIDs == rhs.tagIDs && lhs.note.map { Data($0.utf8) } == rhs.note.map { Data($0.utf8) } &&
            lhs.alternateNotes.elementsEqual(rhs.alternateNotes) { $0.utf8.elementsEqual($1.utf8) }
    }
}

private struct SavedResource: Codable, Equatable {
    var savedAt: Date? = nil
    let id: ResourceID
    let url: ExactResourceURL
    var metadata: ResourceMetadata

    var reference: ResourceReference { ResourceReference(id: id, url: url) }
}

private struct SessionResourceMetadata: Codable {
    let url: ExactResourceURL
    var value: ResourceMetadata
    // Tabs that left this URL or are held by the existing close Undo journal.
    var retainedBy: Set<TabID> = []

    private enum CodingKeys: String, CodingKey { case url, value, retainedBy }

    init(url: ExactResourceURL, value: ResourceMetadata) {
        self.url = url
        self.value = value
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        url = try fields.decode(ExactResourceURL.self, forKey: .url)
        value = try fields.decode(ResourceMetadata.self, forKey: .value)
        retainedBy = Set(try fields.decode([TabID].self, forKey: .retainedBy))
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(url, forKey: .url)
        try fields.encode(value, forKey: .value)
        try fields.encode(retainedBy.sorted { $0.uuidString < $1.uuidString }, forKey: .retainedBy)
    }
}

struct BrowserTab: Identifiable, Codable, Equatable {
    var id: TabID = UUID()
    var urlString: String
    var title: String
    var createdAt: Date = Date()
    /// v0.2.8: Mốc thời gian xem gần nhất (optional để tương thích dữ liệu LiveContainer cũ).
    var lastAccessedAt: Date? = nil
    /// `nil` = Tab mẹ (top-level). Khác `nil` = Tab con thuộc về `groupRootID`.
    var groupRootID: UUID? = nil
    /// `true` khi mở tab Trang chủ trống do nhấn giữ nút vuông Tabs (bấm Back sẽ tự đóng & quay lại).
    var isHomeFromHold: Bool? = nil
    /// Tab trước đó khi nhấn giữ nút Tabs mở trang chủ trống.
    var prevTabID: UUID? = nil
    /// Tên nhóm thẻ tùy chỉnh do người dùng gắn (nil = chưa thuộc nhóm nào).
    /// Luôn độc lập giữa tab mẹ và từng tab con; nhận nuôi hay đổi tag tab mẹ không ghi đè tab con.
    var groupTag: String? = nil
    /// `true` khi tab này vốn là tab lẻ và được "nhận nuôi" vào 1 nhánh (D1 / F-02).
    /// Smart Back ở trang 1 sẽ chỉ quay về tab mẹ chứ KHÔNG đóng tab.
    var wasAdopted: Bool? = nil
    var tagIDs: [UUID]? = nil
    var note: String? = nil

    var hasTags: Bool { !(tagIDs?.isEmpty ?? true) }
    var hasNote: Bool { note?.isEmpty == false }

    var isHome: Bool {
        urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == URLNormalizer.homeURL
    }

    var domain: String {
        if isHome { return "trang chủ" }
        guard let url = URL(string: urlString), let host = url.host?.lowercased() else {
            return "khác"
        }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    var liveURL: String { urlString }
    var exactResourceURL: ExactResourceURL { ExactResourceURL(liveURL) }
    var navigationKey: NavigationKey { NavigationKey(urlString) }
    var normalizedKey: String { navigationKey.value }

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
    var checkedAt: Date? = Date()
}

struct TransientSession: Equatable {
    let id = UUID()
    let initialKey: String
    var tab: BrowserTab
    var isPresented = true
    var exactLocationRevision = UUID()
}

struct TransientNavigationIntent {
    let sessionID: UUID
    let destination: URL

    init?(session: TransientSession, destination: URL, mainFrame: Bool,
          differentDocument: Bool, explicit: Bool) {
        guard session.isPresented, mainFrame, differentDocument, explicit,
              URLNormalizer.normalize(destination.absoluteString) != session.initialKey else { return nil }
        self.sessionID = session.id
        self.destination = destination
    }

    func accepts(finalURL: URL?, httpStatus: Int?, redirected: Bool) -> Bool {
        !redirected && finalURL == destination && (httpStatus ?? 200) < 400
    }
}

struct CheckedOpenPrompt: Identifiable, Equatable {
    let id = UUID()
    let url: String
    let origin: UUID?
    var requiresExact = false
}

enum FeedbackSurfaceID: Equatable {
    case browser
    case tabs(UUID)
    case settings(UUID)
}

struct RestoredPageIntent: Equatable {
    let tabID: UUID
    let url: String

    func matches(tabID: UUID, url: String) -> Bool { self.tabID == tabID && self.url == url }
}

struct PendingInitialLoad: Equatable {
    let tabID: UUID
    let expectedURL: String
    let newChild: Bool
    var restoreIntent: Bool
}

enum InitialLoadAction: Equatable {
    case waitForForeground
    case waitForRules
    case skip
    case load(restoring: Bool, markInitialChild: Bool)
}

enum InitialLoadPlanner {
    static func decide(
        pending: PendingInitialLoad?,
        currentURL: String?,
        isHome: Bool,
        isPendingDeleted: Bool,
        isPresented: Bool,
        isLoading: Bool,
        isBlank: Bool,
        rulesReady: Bool,
        hasRestoredPage: Bool
    ) -> InitialLoadAction {
        guard let pending, !isHome, !isPendingDeleted else { return .skip }
        guard isBlank, !isLoading else { return .skip }
        guard rulesReady else { return .waitForRules }
        if !isPresented { return .waitForForeground }
        guard let currentURL, !currentURL.isEmpty else { return .skip }
        let markInitialChild = pending.newChild && !hasRestoredPage && currentURL == pending.expectedURL
        return .load(restoring: hasRestoredPage, markInitialChild: markInitialChild)
    }
}

enum BackNavigationAction: Equatable {
    case dismissHomeOverlay
    case smartBackToHoldPrev(UUID, closeTab: Bool)
    case smartBackToParent(UUID, closeTab: Bool)
    case cancelProvisional
    case webGoBack
    case openHome
    case none
}

enum BackNavigationPlanner {
    static func decide(
        hasHomeOverlay: Bool,
        tabIsHome: Bool,
        isHomeFromHold: Bool,
        prevTabID: UUID?,
        smartBackParentID: UUID?,
        isNewChild: Bool,
        wasAdopted: Bool,
        hasMountedWebView: Bool,
        canGoBack: Bool,
        isLoading: Bool,
        isAtInitialChildItem: Bool,
        hasProvisionalOverCurrentItem: Bool = false
    ) -> BackNavigationAction {
        if hasHomeOverlay { return .dismissHomeOverlay }
        if tabIsHome {
            if isHomeFromHold, let prevTabID {
                return .smartBackToHoldPrev(prevTabID, closeTab: true)
            }
            if let parentID = smartBackParentID {
                return .smartBackToParent(parentID, closeTab: isNewChild && !wasAdopted)
            }
            return .none
        }
        // Before commit the current history item is still the page to return to.
        // goBack here can skip it entirely. An initial load has no such item.
        if hasMountedWebView && isLoading && hasProvisionalOverCurrentItem {
            return .cancelProvisional
        }
        if hasMountedWebView && canGoBack {
            return .webGoBack
        }
        if let parentID = smartBackParentID {
            // Only close a child tab when it is live, idle, not adopted, and proven to remain
            // on its unrevoked initial history item. Loading, hung, cancelled, used, or evicted
            // tabs still Smart Back to parent without closing.
            let mayClose = hasMountedWebView && !isLoading && !wasAdopted && isAtInitialChildItem
            return .smartBackToParent(parentID, closeTab: mayClose)
        }
        return .openHome
    }

    static func fallbackAfterGoBackNil(smartBackParentID: UUID?) -> BackNavigationAction {
        if let parentID = smartBackParentID {
            return .smartBackToParent(parentID, closeTab: false)
        }
        return .openHome
    }
}

final class ContentFeedback: ObservableObject {
    @Published fileprivate(set) var surface: FeedbackSurfaceID = .browser
    @Published fileprivate(set) var actionID: UUID?
    @Published fileprivate(set) var undoDepth = 0
    @Published fileprivate(set) var undoWasStale = false
    fileprivate(set) var lastAction = ""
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

struct DuplicateTabToast: Identifiable, Equatable {
    let id: UUID = UUID()
    let tabID: UUID
    let title: String
    let message: String
}

struct SeenLinkToast: Identifiable, Equatable {
    let id: UUID = UUID()
    let title: String
    let subtitle: String
    let isChecked: Bool
}

enum URLNormalizer {
    static let homeURL = "minicc://home"

    static func normalize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased() == homeURL { return homeURL }
        guard var components = URLComponents(string: trimmed) else {
            return trimmed.lowercased()
        }
        // D6 (F-12): coi http == https và bỏ tiền tố www.
        if let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            components.scheme = "https"
        }
        let hostLower = components.host?.lowercased() ?? ""
        if hostLower.hasPrefix("www.") {
            components.host = String(hostLower.dropFirst(4))
        }
        // [XOÁ-OPT-HASH] Bỏ fragment (#hash) khi so trùng; xoá dòng dưới nếu muốn coi #post-12 và #post-99 là 2 trang khác nhau.
        components.fragment = nil
        if let items = components.queryItems {
            let isYouTube = hostLower.contains("youtube.com") || hostLower == "youtu.be"
            let extraTracking: Set<String> = [
                "fbclid", "gclid", "igshid", "mc_cid", "mc_eid", "msclkid", "yclid"
            ]
            let filtered = items.filter { item in
                let k = item.name.lowercased()
                if k.hasPrefix("utm_") { return false }
                if extraTracking.contains(k) { return false }
                if isYouTube && k == "si" { return false }
                return true
            }
            components.queryItems = filtered.isEmpty ? nil : filtered
        }
        var result = components.string ?? trimmed
        while result.hasSuffix("/") && result.count > 8 {
            result.removeLast()
        }
        // BẮT BUỘC giữ nguyên .lowercased() toàn chuỗi theo thiết kế hiện tại
        return result.lowercased()
    }

    /// D2 (F-06.2): Ngoại lệ không chặn trùng cho các trang kết quả tìm kiếm.
    static func isDedupExempt(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let host = components.host?.lowercased() else {
            return false
        }
        let path = components.path.lowercased()
        let queryNames = Set((components.queryItems ?? []).map { $0.name.lowercased() })
        if host.contains("google.") && path == "/search" && queryNames.contains("q") {
            return true
        }
        if host.contains("duckduckgo.com") && queryNames.contains("q") {
            return true
        }
        if host.contains("yandex.") && path.hasPrefix("/images/search") {
            return true
        }
        if host.contains("bing.com") && (path == "/images/search" || path == "/search") {
            return true
        }
        return false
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

struct TabCloseConfirmation {
    let tabID: UUID
    let childIDs: Set<UUID>
    let checkedURL: String?
    let staged: Bool
    var undoable = false
    // Confirmation must not silently close a different page after a redirect.
    let pages: [UUID: ExactResourceURL]
}

enum TabBranchClose { case branch, promote, dissolve }

struct PendingTabClose: Codable, Equatable {
    let ids: [UUID]
    let confirmedChildren: Set<UUID>
    var checkedURL: String? = nil
}

enum TabFilterSection: String, CaseIterable, Identifiable {
    case all = "Tất cả"
    case group = "Nhóm thẻ"
    case domain = "Domain"
    var id: String { rawValue }
}

// Native recognizers decide whether a press is recognized. Capture the action
// at recognition and release it at most once, after a valid touch-up.
struct ToolbarLongPress {
    private var action: (() -> Void)?

    mutating func begin(_ action: (() -> Void)?) { self.action = action }
    mutating func cancel() { action = nil }

    mutating func finish(inside: Bool) -> (() -> Void)? {
        defer { cancel() }
        return inside ? action : nil
    }
}

struct ToolbarContext: Equatable {
    let tabID: UUID?
    let homeID: UUID?
    let documentID: UUID?
    let selectionID: UUID
    let isHome: Bool
    let isTemporary: Bool
    // In-memory only. Also detects same-document URL changes.
    let location: String?

    func permits(_ current: ToolbarContext, in store: BrowserStore) -> Bool {
        guard self == current else { return false }
        if isHome { return true }
        guard let tabID else { return false }
        return store.presentedTabID == tabID && store.tabForRendering(tabID) != nil
            && !store.pendingDeletedIDs.contains(tabID)
    }
}

// A Home presentation carries only the destination policy for a future submission.
enum NativeHomeIntent {
    case newTab
    case child(UUID)

    @discardableResult
    func open(_ url: String, in store: BrowserStore,
              liveTabIDs: Set<UUID> = [], activePiPTabID: UUID? = nil) -> Bool {
        let target = URLNormalizer.coerceInputToURL(url, engine: store.searchEngine)
        guard target != URLNormalizer.homeURL else { return false }
        switch self {
        case .newTab:
            store.openNewTab(urlString: target, title: "Đang tải…", liveTabIDs: liveTabIDs, activePiPTabID: activePiPTabID)
        case .child(let id):
            guard let source = store.tab(withID: id) else { return false }
            store.openChildTab(urlString: target, from: source, liveTabIDs: liveTabIDs, activePiPTabID: activePiPTabID)
        }
        return true
    }
}

struct TabScrollAnchor {
    let tabID: UUID
    let rootID: UUID?

    func resolve(in rows: [UUID]) -> UUID? {
        if rows.contains(tabID) { return tabID }
        if let rootID, rows.contains(rootID) { return rootID }
        return rows.first
    }
}

private struct TabClosePlan {
    var acceptedBatches: [PendingTabClose] = []
    var closing: Set<UUID> = []
    var rootByTab: [UUID: UUID] = [:]
    var checkedURLs: [UUID: String] = [:]
    var promotedByRoot: [UUID: UUID] = [:]
    var childrenByRoot: [UUID: Set<UUID>]

    func project(_ tab: BrowserTab) -> BrowserTab? {
        guard !closing.contains(tab.id) else { return nil }
        guard rootByTab[tab.id] != nil else { return tab }
        var updated = tab
        updated.groupRootID = projectedParent(of: tab)
        if updated.groupRootID == nil { updated.wasAdopted = nil }
        return updated
    }

    func projectedParent(of tab: BrowserTab) -> UUID? {
        guard let root = rootByTab[tab.id] else { return tab.groupRootID }
        return root == tab.id ? nil : root
    }
}

final class TabListSnapshot {
    struct Cluster: Identifiable {
        let root: BrowserTab
        let children: [BrowserTab]
        let latestAt: Date
        var id: UUID { root.id }
    }

    struct RowItem: Identifiable {
        let tab: BrowserTab
        let isChild: Bool
        let childCount: Int
        let isExpanded: Bool
        var id: UUID { tab.id }
    }

    static func flatRows(in clusters: [Cluster], collapsed: Set<UUID>) -> [RowItem] {
        var rows: [RowItem] = []
        rows.reserveCapacity(clusters.count)
        for cluster in clusters {
            let isExpanded = !collapsed.contains(cluster.id)
            rows.append(RowItem(tab: cluster.root, isChild: false,
                                childCount: cluster.children.count, isExpanded: isExpanded))
            if isExpanded {
                for child in cluster.children {
                    rows.append(RowItem(tab: child, isChild: true, childCount: 0, isExpanded: false))
                }
            }
        }
        return rows
    }

    /// Indices refer to the projected array in existing storage order. Neither row metadata
    /// nor a filter choice affects this layout. A snapshot always owns its current tab values.
    final class Layout {
        struct Branch {
            let root: Int
            let children: [Int]
            let latestAt: Date
        }

        let byRecency: [Int]
        let branches: [Branch]
        let childrenByRoot: [UUID: [Int]]
        let rootsByID: [UUID: UUID]

        init(tabs: [BrowserTab], byRecency: [Int], diagnostics: Diagnostics) {
            diagnostics.quantity(.listLayoutItems, UInt64(tabs.count))
            self.byRecency = byRecency
            let roots = Dictionary(tabs.lazy.map { ($0.id, $0.groupRootID ?? $0.id) }, uniquingKeysWith: { first, _ in first })
            var children: [UUID: [Int]] = [:]
            for index in byRecency {
                if let parent = tabs[index].groupRootID, roots[parent] != nil {
                    children[parent, default: []].append(index)
                }
            }
            childrenByRoot = children
            rootsByID = roots
            branches = tabs.indices.compactMap { index -> Branch? in
                let tab = tabs[index]
                if let parent = tab.groupRootID, roots[parent] != nil { return nil }
                let branch = children[tab.id, default: []]
                return Branch(root: index, children: branch,
                              latestAt: max(tab.createdAt, branch.first.map { tabs[$0].createdAt } ?? tab.createdAt))
            }.sorted { $0.latestAt > $1.latestAt }
        }
    }

    let layout: Layout
    var count: Int { tabs.count }
    private let tabs: [BrowserTab]
    private let domainByID: [UUID: String]
    let tags: [TabTag]
    private let tagNames: [UUID: String]
    private var lastFilter: (section: TabFilterSection, chip: String, root: UUID?, clusters: [Cluster])?
    private var searchText: TabSearchIndex?
    private var recentSearches: [(query: String, tabs: [BrowserTab])] = []
    private let diagnostics: Diagnostics

    private(set) lazy var clusters: [Cluster] = {
        let metric = diagnostics.begin()
        defer { diagnostics.end(.listRowsBuild, metric) }
        return layout.branches.map {
            Cluster(root: tabs[$0.root], children: $0.children.map { tabs[$0] }, latestAt: $0.latestAt)
        }
    }()
    private(set) lazy var groups: [String] = {
        let metric = diagnostics.begin()
        defer { diagnostics.end(.listOptionsBuild, metric) }
        var seen: Set<String> = []
        return tabs.compactMap { tab in
            guard let group = tab.groupTag?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !group.isEmpty, seen.insert(group.lowercased()).inserted else { return nil }
            return group
        }
    }()
    private(set) lazy var domains: [String] = {
        let metric = diagnostics.begin()
        defer { diagnostics.end(.listOptionsBuild, metric) }
        return Set(tabs.lazy.filter { !$0.isHome }.compactMap { self.domainByID[$0.id] }).sorted()
    }()

    init(tabs: [BrowserTab], layout: Layout, domainByID: [UUID: String], tags: [TabTag] = [], diagnostics: Diagnostics) {
        self.diagnostics = diagnostics
        self.tabs = tabs
        self.layout = layout
        self.domainByID = domainByID
        self.tags = tags
        self.tagNames = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0.name) })
    }

    // One flat projection per immutable snapshot. Selection is painted by
    // the row and never changes ordering. Filter/collapse replace the entry.
    private var lastRows: (filter: TabFilterSection, chip: String, collapsed: Set<UUID>, rows: [RowItem])?

    func rows(filter: TabFilterSection, chip: String, collapsed: Set<UUID>) -> [RowItem] {
        if let lastRows, lastRows.filter == filter, lastRows.chip == chip, lastRows.collapsed == collapsed {
            diagnostics.count(.flatRowsHit)
            return lastRows.rows
        }
        let timing = diagnostics.begin()
        defer { diagnostics.end(.flatRowsBuild, timing) }
        let result = Self.flatRows(in: clusters(filter: filter, chip: chip, activeRootID: nil), collapsed: collapsed)
        lastRows = (filter, chip, collapsed, result)
        return result
    }

    fileprivate func trimProjections() {
        lastRows = nil
        lastFilter = nil
        recentSearches.removeAll()
        searchText = nil
    }

    // Preserve branch order without materializing a second flattened list
    // or allocating a temporary array for each branch.
    func organizerRows(query: String, tag: UUID?, domain: String) -> ([BrowserTab], Set<UUID>) {
        let matches = query.isEmpty ? nil : Set(search(query).map(\.id))
        var result: [BrowserTab] = []
        var ids: Set<UUID> = []
        if tag == nil && domain.isEmpty {
            result.reserveCapacity(matches?.count ?? count)
            ids.reserveCapacity(matches?.count ?? count)
        }
        func include(_ tab: BrowserTab) {
            guard matches?.contains(tab.id) ?? true,
                  tag.map({ tab.tagIDs?.contains($0) == true }) ?? true,
                  domain.isEmpty || self.domain(for: tab) == domain else { return }
            result.append(tab)
            ids.insert(tab.id)
        }
        for cluster in clusters {
            include(cluster.root)
            for child in cluster.children { include(child) }
        }
        return (result, ids)
    }

    func childCount(for id: UUID) -> Int { layout.childrenByRoot[id]?.count ?? 0 }
    func domain(for tab: BrowserTab) -> String { domainByID[tab.id] ?? tab.domain }
    func rootID(for id: UUID) -> UUID? { layout.rootsByID[id] }

    func exportGroupURLs(rootID: UUID) -> String {
        tabs.filter { !$0.isHome && ($0.id == rootID || $0.groupRootID == rootID) }
            .map(\.urlString).joined(separator: "\n")
    }

    func clusters(filter: TabFilterSection, chip: String, activeRootID: UUID?) -> [Cluster] {
        if let lastFilter, lastFilter.section == filter, lastFilter.chip == chip, lastFilter.root == activeRootID {
            return lastFilter.clusters
        }
        let timing = diagnostics.begin()
        defer { diagnostics.end(.tabsFilter, timing) }
        var result = clusters
        if !chip.isEmpty && filter != .all {
            let tagID = filter == .group ? UUID(uuidString: chip) : nil
            let matches: (BrowserTab) -> Bool = { tab in
                if let tagID { return tab.tagIDs?.contains(tagID) == true }
                if filter == .group { return tab.groupTag?.caseInsensitiveCompare(chip) == .orderedSame }
                return self.domain(for: tab) == chip
            }
            if tagID != nil {
                result = clusters.flatMap { branch -> [Cluster] in
                    let children = branch.children.filter(matches)
                    if matches(branch.root) {
                        return [Cluster(root: branch.root, children: children, latestAt: branch.latestAt)]
                    }
                    return children.map { Cluster(root: $0, children: [], latestAt: $0.createdAt) }
                }
            } else {
                result = clusters.filter { matches($0.root) || $0.children.contains(where: matches) }
            }
        }
        if let index = result.firstIndex(where: { $0.id == activeRootID }), index > 0 {
            let active = result.remove(at: index)
            result.insert(active, at: 0)
        }
        lastFilter = (filter, chip, activeRootID, result)
        return result
    }

    func search(_ query: String) -> [BrowserTab] {
        let query = BrowserStore.Shelf.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !query.isEmpty else { return [] }
        let lookup = diagnostics.beginSampledLookup()
        let cached = recentSearches.first(where: { $0.query == query })
        diagnostics.end(.searchLookup, lookup)
        if let cached {
            diagnostics.count(.searchHit)
            return cached.tabs
        }
        diagnostics.count(.searchMiss)
        let timing = diagnostics.begin()
        defer { diagnostics.end(.searchBuild, timing) }
        if searchText == nil { searchText = TabSearchIndex(tabs: tabs, names: tagNames) }
        let matches = searchText?.results(query, tabs: tabs, order: layout.byRecency) ?? []
        recentSearches.append((query, matches))
        if recentSearches.count > 4 { recentSearches.removeFirst() }
        return matches
    }
}

// Storage is newest-first. Distance from the tail stays constant across
// prepends. Rebuild for any arbitrary reorder, removal or interior insertion.
fileprivate struct TabPositions {
    private var distance: [UUID: Int]
    private var length: Int
    var count: Int { distance.count }

    init(count: Int = 0) {
        length = count
        distance = Dictionary(minimumCapacity: count)
    }

    subscript(id: UUID) -> Int? {
        distance[id].map { length - 1 - $0 }
    }

    mutating func record(_ id: UUID, at index: Int) {
        distance[id] = length - 1 - index
    }

    mutating func prepend(_ id: UUID) {
        length += 1
        record(id, at: 0)
    }
}

private struct TabURLIndex {
    struct Entry {
        let url: String
        let exact: ExactResourceURL
        let key: NavigationKey?
        let eligible: Bool
        let domain: String

        init(_ tab: BrowserTab) {
            url = tab.urlString
            exact = tab.exactResourceURL
            key = tab.isHome ? nil : tab.navigationKey
            eligible = key != nil && !URLNormalizer.isDedupExempt(url)
            domain = tab.domain
        }
    }

    var entries: [UUID: Entry] = [:]
    var byExact: [ExactResourceURL: Set<TabID>] = [:]
    var byKey: [NavigationKey: Set<TabID>] = [:]
    var eligibleByKey: [NavigationKey: Set<TabID>] = [:]
    var duplicateCount = 0

    mutating func insert(_ entry: Entry, id: UUID) {
        entries[id] = entry
        byExact[entry.exact, default: []].insert(id)
        guard let key = entry.key else { return }
        byKey[key, default: []].insert(id)
        if entry.eligible {
            if eligibleByKey[key, default: []].count > 0 { duplicateCount += 1 }
            eligibleByKey[key, default: []].insert(id)
        }
    }

    mutating func remove(_ id: UUID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        byExact[entry.exact]?.remove(id)
        if byExact[entry.exact]?.isEmpty == true { byExact[entry.exact] = nil }
        guard let key = entry.key else { return }
        byKey[key]?.remove(id)
        if byKey[key]?.isEmpty == true { byKey[key] = nil }
        if entry.eligible {
            if (eligibleByKey[key]?.count ?? 0) > 1 { duplicateCount -= 1 }
            eligibleByKey[key]?.remove(id)
            if eligibleByKey[key]?.isEmpty == true { eligibleByKey[key] = nil }
        }
    }
}

/// A revision signal only. BrowserStore remains the source of truth for every sheet read.
final class TabListChanges: ObservableObject {
    @Published private(set) var revision: UInt64 = 0

    fileprivate func publish() { revision &+= 1 }
}

final class BrowserStore: ObservableObject {
    private let diagnostics: Diagnostics
    private(set) var readingRevision = UUID()
    @Published private(set) var readingRun: ReadingRun? {
        didSet {
            readingRevision = UUID()
            markStateDirty(urgent: true)
            didChangeTabList()
        }
    }
    private var newChildIDs: Set<UUID> = []

    func consumeNewChild(_ id: UUID) -> Bool { newChildIDs.remove(id) != nil }
    func isNewChild(_ id: UUID) -> Bool { newChildIDs.contains(id) }

    func smartBackParent(for tab: BrowserTab) -> UUID? {
        guard let parent = tab.groupRootID,
              !pendingDeletedIDs.contains(parent),
              let root = self.tab(withID: parent), root.groupRootID == nil else { return nil }
        return parent
    }

    private(set) var pendingDeletedIDs: Set<UUID> = []
    let tabListChanges = TabListChanges()
    private var listMutationDepth = 0
    private var listChanged = false
    private var pendingTabCloses: [PendingTabClose] = [] { didSet { markStateDirty(urgent: true) } }

    // Keep SwiftUI's pre-change notification, but avoid the property wrapper's
    // get/copy/set cycle on every element edit. Snapshots and Undo retain
    // value semantics: Swift copies on the first write to shared storage.
    private var tabStorage: [BrowserTab] = []
    var tabs: [BrowserTab] { tabStorage }

    // Disjoint owners. The tab array is a read projection, and a pending
    // promotion does not become a catalog owner until the writer acknowledges it.
    private var resourceMetadata: [ExactResourceURL: SessionResourceMetadata] = [:]
    private var savedResources: [ExactResourceURL: SavedResource] = [:] {
        didSet { sortedCatalog = nil; shelfCache = nil }
    }
    private var sortedCatalog: [SavedResource]?
    private var shelfCache: [Shelf]?
    private var mediaPositions: [UUID: Int]?
    private var media: [VaultMedia] = [] {
        didSet { shelfCache = nil; mediaPositions = nil }
    }
    private var usesMediaSchema = false
    private var files: [VaultFile] { vaultSnapshotCache.map(VaultFile.grid) + media.map(VaultFile.media) }
    private var edit: CatalogEdit? {
        if case .edit(let value) = pendingVault?.mutation { return value }
        return nil
    }
    private var usesCatalogSchema = false
    private static let vaultSchemaVersion = 5
    private var usesVaultSchema = false
    private var vaultReservations: [UUID: VaultReservation] = [:]
    private var vaultAssets: [UUID: VaultAsset] = [:]
    private var vaultSnapshotCache: [VaultAsset] = [] { didSet { shelfCache = nil } }
    private var pendingVault: PendingVault?
    private(set) var missingVaultFiles = Set<UUID>()
    private var vaultBusy = false
    private var producing = Set<ResourceID>()

    func isProducing(_ owner: ResourceID) -> Bool { producing.contains(owner) || captureOwner == owner }

    private(set) var cutDrafts = [UUID: CutDraft]()
    func rememberCut(_ draft: CutDraft?, for item: VaultMedia) {
        guard !recoveryRequired, !dataRestartRequired, containsMedia(item),
              draft == nil || draft?.restore(for: item) != nil,
              cutDrafts[item.id] != draft else { return }
        cutDrafts[item.id] = draft
        markStateDirty(urgent: true)
    }

    private func drafts(for items: [VaultMedia]) -> [CutDraft]? {
        guard !cutDrafts.isEmpty else { return nil }
        let live = items.compactMap { cutDrafts[$0.id] }
        return live.isEmpty ? nil : live
    }
    private var captureOwner: ResourceID?
    private var captureEpoch = [ExactResourceURL: UUID]()

    func beginProduction(_ owner: ResourceID) -> Bool {
        guard !vaultBusy, !dataRestartRequired, dataOperation == nil else { return false }
        return producing.insert(owner).inserted
    }

    func finishProduction(_ owner: ResourceID) { producing.remove(owner) }
    private let vaultQueue = DispatchQueue(label: "local.minibrowser.cc.vault", qos: .utility)
    private var vaultStorage: VaultStorage { VaultStorage(documents: documents) }

    private func promotionPending(at url: ExactResourceURL) -> Bool {
        edit?.resources[url] != nil || pendingResourceSaves[url] != nil || pendingVault?.mutation.promotion?.url == url
    }
    private var pendingResourceSaves: [ExactResourceURL: PendingResourceSave] = [:]
    private var metadataEpochs: [TabID: UUID] = [:]
    private var metadataLeases: [ExactResourceURL: Int] = [:]

    func resourceReference(for url: ExactResourceURL) -> ResourceReference? {
        savedResources[url]?.reference
    }

    func metadata(for url: ExactResourceURL) -> ResourceMetadata? {
        savedResources[url]?.metadata ?? resourceMetadata[url]?.value
    }

    private func projectMetadata(_ tab: BrowserTab, for url: ExactResourceURL) -> BrowserTab {
        var projected = tab
        let value = metadata(for: url)
        projected.tagIDs = value?.tagIDs
        projected.note = value?.note
        return projected
    }

    private static func legacyResourceMetadata(_ tabs: [BrowserTab]) -> [ExactResourceURL: SessionResourceMetadata] {
        var records: [ExactResourceURL: SessionResourceMetadata] = [:]
        for tab in tabs where tab.hasTags || tab.note != nil {
            let url = tab.exactResourceURL
            var record = records[url] ?? SessionResourceMetadata(url: url, value: ResourceMetadata())
            if let tags = tab.tagIDs, !tags.isEmpty {
                var seen = Set(record.value.tagIDs ?? [])
                record.value.tagIDs = (record.value.tagIDs ?? []) + tags.filter { seen.insert($0).inserted }
            }
            if let note = tab.note {
                if let primary = record.value.note {
                    let bytes = note.utf8
                    if !bytes.elementsEqual(primary.utf8),
                       !record.value.alternateNotes.contains(where: { bytes.elementsEqual($0.utf8) }) {
                        record.value.alternateNotes.append(note)
                    }
                } else {
                    record.value.note = note
                }
            }
            records[url] = record
        }
        return records
    }

    func beginMetadataDraft(for url: ExactResourceURL) { retainTemporaryMetadata(at: url) }
    func endMetadataDraft(for url: ExactResourceURL) { releaseTemporaryMetadata(at: url) }

    private func retainTemporaryMetadata(at url: ExactResourceURL) {
        metadataLeases[url, default: 0] += 1
    }

    private func releaseTemporaryMetadata(at url: ExactResourceURL) {
        guard let count = metadataLeases[url] else { return }
        metadataLeases[url] = count > 1 ? count - 1 : nil
        if metadataLeases[url] == nil { captureEpoch[url] = nil }
        pruneSessionMetadata(at: url)
    }

    private func pruneSessionMetadata(at url: ExactResourceURL) {
        guard let record = resourceMetadata[url], record.retainedBy.isEmpty,
              urlIndex.byExact[url] == nil, metadataLeases[url] == nil, !promotionPending(at: url), !vaultRetainsMetadata(at: url),
              transientSession?.tab.exactResourceURL != url else { return }
        resourceMetadata[url] = nil
    }

    private func releaseClosedMetadata(_ ids: Set<TabID>) {
        guard !ids.isEmpty, !resourceMetadata.isEmpty else { return }
        for url in Array(resourceMetadata.keys) {
            resourceMetadata[url]?.retainedBy.subtract(ids)
            pruneSessionMetadata(at: url)
        }
    }

    enum ResourceSaveError: Error, Equatable {
        case staleIntent, unavailable, writeFailed
    }

    // Capture from the source page on the model's main queue. A submitted
    // intent holds its URL's temporary metadata for a possible explicit retry.
    final class ResourceSaveIntent {
        let source: TabID
        let url: ExactResourceURL
        fileprivate weak var owner: BrowserStore?
        fileprivate let epoch: UUID?
        fileprivate let expected: ResourceMetadata
        fileprivate var submitted = false

        fileprivate init(source: TabID, url: ExactResourceURL, owner: BrowserStore,
                         epoch: UUID?, expected: ResourceMetadata) {
            self.source = source
            self.url = url
            self.owner = owner
            self.epoch = epoch
            self.expected = expected
        }

        deinit {
            guard submitted else { return }
            let url = self.url
            DispatchQueue.main.async { [weak owner] in owner?.releaseTemporaryMetadata(at: url) }
        }
    }

    private struct PendingResourceSave {
        let candidate: SavedResource
        let revision: UInt64
        var completions: [(Result<ResourceReference, ResourceSaveError>) -> Void]
    }

    func resourceSaveIntent(for source: TabID) -> ResourceSaveIntent? {
        precondition(Thread.isMainThread)
        guard !isLoadingState, !recoveryRequired, !pendingDeletedIDs.contains(source),
              let tab = tab(withID: source), !tab.isHome, !tab.liveURL.isEmpty else { return nil }
        let url = tab.exactResourceURL
        return ResourceSaveIntent(source: source, url: url, owner: self, epoch: metadataEpochs[source],
                                  expected: metadata(for: url) ?? ResourceMetadata())
    }

    // Exact URLs are the idempotency boundary. Only the relevant metadata is
    // held stable until commit; navigation, close and unrelated edits proceed.
    func saveResource(_ intent: ResourceSaveIntent,
                      completion: @escaping (Result<ResourceReference, ResourceSaveError>) -> Void) {
        precondition(Thread.isMainThread)
        func complete(_ result: Result<ResourceReference, ResourceSaveError>) {
            DispatchQueue.main.async { completion(result) }
        }
        guard intent.owner === self else { complete(.failure(.staleIntent)); return }
        guard !dataRestartRequired, !isLoadingState, !recoveryRequired, !savesSuspended else {
            complete(.failure(.unavailable))
            return
        }
        let url = intent.url
        guard edit == nil, pendingVault?.mutation.promotion?.url != url else { complete(.failure(.unavailable)); return }
        guard intent.submitted || (metadataEpochs[intent.source] == intent.epoch &&
                !pendingDeletedIDs.contains(intent.source) && tab(withID: intent.source)?.exactResourceURL == url) else {
            complete(.failure(.staleIntent))
            return
        }
        if let resource = savedResources[url] {
            complete(.success(resource.reference))
            return
        }
        let current = metadata(for: url) ?? ResourceMetadata()
        guard current == intent.expected else { complete(.failure(.staleIntent)); return }
        if !intent.submitted {
            retainTemporaryMetadata(at: url)
            intent.submitted = true
        }
        if pendingResourceSaves[url] != nil {
            pendingResourceSaves[url]?.completions.append(completion)
            return
        }
        let candidate = SavedResource(savedAt: Date(), id: ResourceID(), url: url, metadata: current)
        markStateDirty(urgent: true)
        pendingResourceSaves[url] = PendingResourceSave(candidate: candidate, revision: dirtyRevision,
                                                       completions: [completion])
        enqueueSave()
    }

    private func settleResourceSaves(through durable: UInt64, attempted: UInt64) {
        guard !pendingResourceSaves.isEmpty else { return }
        for url in Array(pendingResourceSaves.keys) {
            guard let request = pendingResourceSaves[url], request.revision <= max(durable, attempted) else { continue }
            pendingResourceSaves[url] = nil
            let result: Result<ResourceReference, ResourceSaveError>
            if request.revision <= durable {
                usesCatalogSchema = true
                savedResources[url] = request.candidate
                resourceMetadata[url] = nil
                objectWillChange.send()
                invalidateTabList()
                result = .success(request.candidate.reference)
            } else {
                pruneSessionMetadata(at: url)
                result = .failure(.writeFailed)
            }
            DispatchQueue.main.async { request.completions.forEach { $0(result) } }
        }
    }

    private func mutateTabs(_ change: (inout [BrowserTab]) -> Void) {
        objectWillChange.send()
        change(&tabStorage)
        markStateDirty()
    }

    private var positions = TabPositions()
    private var childrenByRoot: [UUID: [UUID]] = [:]
    private var urlIndex = TabURLIndex()
    private var cachedTabList: TabListSnapshot?
    private var cachedTabListLayout: TabListSnapshot.Layout?
    private var cachedTabRecency: [Int]?
    private var cachedTabDomains: [UUID: String]?
    private var cachedClosePlan: TabClosePlan?
    private var isReplacingSelection = false

    @Published private(set) var activeTabID: UUID? {
        didSet {
            guard oldValue != activeTabID else { return }
            if vaultOpening?.0 != activeTabID { vaultOpening = nil }
            defer { didChangeTabList() }
            guard !isLoadingState, !isReplacingSelection else { return }
            if let id = activeTabID, let index = positions[id] {
                mutateTabs { $0[index].lastAccessedAt = Date() }
            } else {
                markStateDirty()
            }
        }
    }

    @discardableResult
    func selectTab(_ id: UUID?) -> Bool {
        guard let id, positions[id] != nil, !pendingDeletedIDs.contains(id) else { return false }
        let metric = diagnostics.begin()
        defer { diagnostics.end(.tabSelect, metric) }
        leaveTransient()
        if activeTabID != id { activeTabID = id }
        return true
    }

    func selectOpenedToast(_ toast: OpenedTabToast) {
        guard activeOpenedToast?.id == toast.id else { return }
        selectTab(toast.tabID)
        dismissOpenedToast()
    }

    func tab(withID id: UUID) -> BrowserTab? {
        positions[id].map { tabs[$0] }
    }

    // Read the existing exact-URL revision without creating a metadata intent or lease.
    func exactLocationRevision(for id: TabID) -> UUID? {
        if let session = transientSession, session.tab.id == id {
            return session.exactLocationRevision
        }
        return metadataEpochs[id]
    }

    // Only close and its inverse can prove all surviving URLs unchanged.
    private struct URLDelta {
        let removed: Set<UUID>
        let added: [BrowserTab]
    }

    // Full replacement for fixtures and cold initialization. Production graph,
    // import and close transactions use the private replacement path.
    func replaceTabs(_ updated: [BrowserTab]) {
        resourceMetadata = Self.legacyResourceMetadata(updated).filter { savedResources[$0.key] == nil }
        metadataEpochs = metadataEpochs.filter { positions[$0.key] != nil }
        for tab in updated where self.tab(withID: tab.id)?.exactResourceURL != tab.exactResourceURL {
            metadataEpochs[tab.id] = UUID()
        }
        replaceTabs(projectedMetadata(in: updated), urlDelta: nil)
    }

    private func projectedMetadata(in tabs: [BrowserTab]) -> [BrowserTab] {
        resourceMetadata.isEmpty && savedResources.isEmpty ? tabs : tabs.map { projectMetadata($0, for: $0.exactResourceURL) }
    }

    private func replaceTabs(_ updated: [BrowserTab], urlDelta: URLDelta?) {
        listMutationDepth += 1
        defer { finishTabListUpdate() }
        let timing = diagnostics.begin()
        defer { diagnostics.end(.indexBuild, timing) }
        var positions = TabPositions(count: updated.count)
        var children: [UUID: [UUID]] = [:]
        var urls = TabURLIndex()
        for (index, tab) in updated.enumerated() {
            positions.record(tab.id, at: index)
            if let root = tab.groupRootID { children[root, default: []].append(tab.id) }
            if urlDelta == nil {
                let cached = urlIndex.entries[tab.id]
                urls.insert(cached.flatMap { $0.exact == tab.exactResourceURL ? $0 : nil } ?? TabURLIndex.Entry(tab), id: tab.id)
            }
        }
        mutateTabs { $0 = updated }
        self.positions = positions
        childrenByRoot = children
        if let urlDelta {
            diagnostics.count(.indexURLDelta)
            for id in urlDelta.removed { urlIndex.remove(id) }
            for tab in urlDelta.added { urlIndex.insert(TabURLIndex.Entry(tab), id: tab.id) }
        } else {
            urlIndex = urls
        }
        cachedTabRecency = nil
        cachedTabDomains = nil
        refreshPendingCloseProjection()
        if !isReplacingSelection, !isLoadingState, activeTabID.flatMap(tab(withID:)) == nil {
            activeTabID = updated.first?.id
        }
    }

    private func prependTab(_ tab: BrowserTab, activate: Bool, entry: TabURLIndex.Entry? = nil) {
        listMutationDepth += 1
        defer { finishTabListUpdate() }
        diagnostics.count(.indexPrepend)
        var inserted = projectMetadata(tab, for: tab.exactResourceURL)
        if activate { inserted.lastAccessedAt = Date() }
        // Drop our immutable projection before array mutation to avoid
        // copying the whole buffer when no sheet still holds it.
        if cachedTabList != nil { diagnostics.quantity(.listInvalidated, 1) }
        cachedTabList = nil
        mutateTabs { $0.insert(inserted, at: 0) }
        positions.prepend(tab.id)
        if let root = tab.groupRootID { childrenByRoot[root, default: []].insert(tab.id, at: 0) }
        urlIndex.insert(entry ?? TabURLIndex.Entry(tab), id: tab.id)
        cachedTabRecency = nil
        cachedTabDomains = nil
        refreshPendingCloseProjection()
        if activate {
            leaveTransient()
            isReplacingSelection = true
            activeTabID = tab.id
            isReplacingSelection = false
        }
    }

    private func replaceTabs(_ updated: [BrowserTab], selecting selected: UUID?,
                             touchSelection: Bool = true, urlDelta: URLDelta? = nil) {
        listMutationDepth += 1
        defer { finishTabListUpdate() }
        var updated = updated
        if touchSelection, selected != activeTabID, let index = updated.firstIndex(where: { $0.id == selected }) {
            updated[index].lastAccessedAt = Date()
        }
        isReplacingSelection = true
        replaceTabs(updated, urlDelta: urlDelta)
        if selected != activeTabID {
            if touchSelection { leaveTransient() }
            activeTabID = selected
        }
        isReplacingSelection = false
    }

    private func replaceTab(_ proposed: BrowserTab, at index: Int) {
        let previous = tabs[index]
        let urlChanged = !previous.urlString.utf8.elementsEqual(proposed.urlString.utf8)
        var tab = proposed
        if urlChanged {
            tab = projectMetadata(proposed, for: proposed.exactResourceURL)
        } else {
            tab.tagIDs = previous.tagIDs
            tab.note = previous.note
        }
        guard urlChanged || previous != tab else { return }
        if urlChanged {
            if vaultOpening?.0 == tab.id { vaultOpening = nil }
            if restoredPage?.tabID == tab.id { restoredPage = nil }
            metadataEpochs[tab.id] = UUID()
            resourceMetadata[previous.exactResourceURL]?.retainedBy.insert(tab.id)
            if resourceMetadata[tab.exactResourceURL]?.retainedBy.contains(tab.id) == true {
                resourceMetadata[tab.exactResourceURL]?.retainedBy.remove(tab.id)
            }
        }
        mutateTabs { $0[index] = tab }
        if previous.groupRootID != tab.groupRootID {
            // Adoption/detach preserves storage order. Keep the affected
            // siblings in that order, including when the child predates them.
            if let old = previous.groupRootID {
                childrenByRoot[old]?.removeAll { $0 == tab.id }
                if childrenByRoot[old]?.isEmpty == true { childrenByRoot[old] = nil }
            }
            if let root = tab.groupRootID {
                let siblings = childrenByRoot[root, default: []]
                let offset = siblings.firstIndex { (positions[$0] ?? tabs.count) > index } ?? siblings.count
                childrenByRoot[root, default: []].insert(tab.id, at: offset)
            }
            diagnostics.count(.indexRelationship)
        }
        let oldDuplicateCount = duplicateTabCount
        if urlChanged {
            let entry = TabURLIndex.Entry(tab)
            if entry.domain != urlIndex.entries[tab.id]?.domain { cachedTabDomains = nil }
            urlIndex.remove(tab.id)
            urlIndex.insert(entry, id: tab.id)
        }
        let reordered = previous.createdAt != tab.createdAt
        if reordered { cachedTabRecency = nil }
        if previous.groupRootID != tab.groupRootID {
            refreshPendingCloseProjection()
        } else if reordered || !pendingDeletedIDs.contains(tab.id) {
            invalidateTabList(closePlan: reordered)
        } else if oldDuplicateCount != duplicateTabCount {
            didChangeTabList()
        }
    }

    @discardableResult
    func updateMetadata(tabID: UUID, url: String, title: String) -> Bool {
        if var session = transientSession, session.tab.id == tabID {
            let exact = ExactResourceURL(url)
            if session.tab.exactResourceURL != exact {
                resourceMetadata[session.tab.exactResourceURL]?.retainedBy.insert(tabID)
                if resourceMetadata[exact]?.retainedBy.contains(tabID) == true {
                    resourceMetadata[exact]?.retainedBy.remove(tabID)
                }
                session.tab.urlString = url
                session.tab.title = title
                session.exactLocationRevision = UUID()
                transientSession = session
            } else if session.tab.title != title {
                session.tab.title = title
                transientSession = session
            }
            return true
        }
        guard let index = positions[tabID], !tabs[index].isHome else { return false }
        var tab = tabs[index]
        tab.urlString = url
        tab.title = title
        replaceTab(tab, at: index)
        return true
    }

    private func invalidateTabList(closePlan: Bool = false) {
        if cachedTabList != nil { diagnostics.quantity(.listInvalidated, closePlan ? 1 : 0) }
        cachedTabList = nil
        if closePlan {
            cachedClosePlan = nil
            cachedTabListLayout = nil
        }
        didChangeTabList()
    }

    private func didChangeTabList() {
        listChanged = true
        publishTabListIfNeeded()
    }

    private func finishTabListUpdate() {
        listMutationDepth -= 1
        publishTabListIfNeeded()
    }

    private func publishTabListIfNeeded() {
        guard listMutationDepth == 0, listChanged else { return }
        listChanged = false
        diagnostics.count(.listPublication)
        tabListChanges.publish()
    }

    static let diagnosticsModeDefaultsKey = "minicc_diagnostics_mode"

    static func resolveDiagnosticsMode(storedRawValue: String?) -> DiagnosticsMode {
        guard let raw = storedRawValue,
              let parsed = DiagnosticsMode(rawValue: raw) else {
            return .trace
        }
        return parsed
    }

    @Published private(set) var diagnosticsMode = BrowserStore.resolveDiagnosticsMode(
        storedRawValue: UserDefaults.standard.string(forKey: BrowserStore.diagnosticsModeDefaultsKey)
    )
    func setDiagnosticsMode(_ mode: DiagnosticsMode) {
        diagnosticsMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: BrowserStore.diagnosticsModeDefaultsKey)
    }

    func captureDiagnosticsConfig() {
        guard diagnostics.isEnabled else { return }
        diagnostics.configure([
            .tabs: UInt64(tabs.count), .groups: UInt64(childrenByRoot.count),
            .children: UInt64(childrenByRoot.values.reduce(0) { $0 + $1.count }),
            .pendingDelete: UInt64(pendingDeletedIDs.count), .undoDepth: UInt64(pendingTabCloses.count),
            .adBlock: adBlockMode.diagnosticsLevel,
            .customRules: UInt64(blockedAdDomains.count + blockedMediaPatterns.count),
            .checked: UInt64(checkedEntries.count), .tracksClosedHistory: trackClosedHistory ? 1 : 0,
            .autoPiP: autoPiPOnFullscreen ? 1 : 0, .pipSpeed2x: pipSpeed2x ? 1 : 0
        ])
    }

    private var checkedIndex: [String: Int]?
    @Published var checkedEntries: [CheckedEntry] = [] {
        didSet {
            checkedIndex = nil
            if oldValue != checkedEntries { markStateDirty() }
        }
    }

    // A historical file can contain several IDs for the same navigation key.
    // Preserve first-match semantics, including after reordering and Undo.
    private func checkedPosition(_ key: String) -> Int? {
        if checkedEntries.isEmpty { return nil }
        if checkedIndex == nil {
            var positions = [String: Int](minimumCapacity: checkedEntries.count)
            for i in checkedEntries.indices where positions[checkedEntries[i].normalizedURL] == nil {
                positions[checkedEntries[i].normalizedURL] = i
            }
            checkedIndex = positions
        }
        return checkedIndex?[key]
    }
    private var bookmarkKeys: Set<String>?
    private var bookmarkText: [String]?
    private var folderText: [String]?
    private var cachedBookmarkIndex: BookmarkTreeIndex?
    private func invalidateBookmarkIndex() {
        cachedBookmarkIndex = nil
        bookmarkKeys = nil
        bookmarkText = nil
        folderText = nil
    }
    private func bookmarkIndex() -> BookmarkTreeIndex {
        if let cached = cachedBookmarkIndex { return cached }
        let built = BookmarkTreeIndex.build(folders: bookmarkFolders, bookmarks: bookmarks)
        cachedBookmarkIndex = built
        return built
    }

    @Published var bookmarkFolders: [BookmarkFolder] = [] {
        didSet {
            if oldValue != bookmarkFolders {
                invalidateBookmarkIndex()
                markStateDirty()
            }
        }
    }
    @Published var bookmarks: [BookmarkItem] = [] {
        didSet {
            if oldValue != bookmarks {
                invalidateBookmarkIndex()
                markStateDirty()
            }
        }
    }
    @Published private(set) var tagCatalog: [TabTag] = []
    @Published var showTabMetadataIndicators = true {
        didSet {
            guard oldValue != showTabMetadataIndicators else { return }
            markStateDirty()
            didChangeTabList()
        }
    }
    @Published var adBlockMode: AdBlockMode = .light {
        didSet { if oldValue != adBlockMode { markStateDirty() } }
    }
    @Published var searchEngine: SearchEngine = .google {
        didSet { if oldValue != searchEngine { markStateDirty() } }
    }
    /// Mặc định TẮT ở v0.2.1; giữ code scanMedia() để bật lại khi ccclb ghi được vào Basecore ở v0.3.
    @Published var showMediaFloatingButton: Bool = false {
        didSet { if oldValue != showMediaFloatingButton { markStateDirty() } }
    }
    /// v0.2.7: Mặc định TẮT khi còn đang xếp lại URL từ Cốc Cốc/Safari. Khi TẮT sẽ ngừng ghi luôn vào kho phụ `seen_closed_hashes.json`.
    @Published var trackClosedHistory: Bool = false {
        didSet {
            if oldValue != trackClosedHistory { markStateDirty() }
            if !trackClosedHistory, activeSeenToast?.isChecked == false { dismissSeenToast() }
        }
    }
    /// v0.2.8: Công tắc 2 pha khi đóng tab đang mở (mặc định: tab vừa xem gần đây).
    @Published var closeTabJumpMode: CloseTabJumpMode = .recent {
        didSet { if oldValue != closeTabJumpMode { markStateDirty() } }
    }
    /// v0.2.8: Công tắc 2 pha tự chuyển sang PiP khi vào trình phát mặc định iOS (mặc định: tắt).
    @Published var autoPiPOnFullscreen: Bool = false {
        didSet { if oldValue != autoPiPOnFullscreen { markStateDirty() } }
    }
    /// v0.2.14: Công tắc 2 pha tốc độ PiP (false = 1x, true = 2x).
    @Published var pipSpeed2x: Bool = false {
        didSet { if oldValue != pipSpeed2x { markStateDirty() } }
    }
    /// v0.2.15: Công tắc 3 pha cho pill lưu lượng mạng (mặc định tắt).
    @Published var networkOverlayMode: NetworkOverlayMode = .off {
        didSet { if oldValue != networkOverlayMode { markStateDirty() } }
    }
    /// v0.2.16: Công tắc bật/tắt nút "Chặn tên miền này" trong menu nhấn giữ link (mặc định TẮT để tránh bấm nhầm).
    @Published var showBlockDomainMenu: Bool = false {
        didSet { if oldValue != showBlockDomainMenu { markStateDirty() } }
    }
    /// v0.2.16: Danh sách tên miền banner bị ẩn cục bộ trên máy (CSS `a[href*="..."]`).
    @Published var blockedAdDomains: [String] = [] {
        didSet { if oldValue != blockedAdDomains { markStateDirty() } }
    }
    /// v0.2.16: Danh sách mẫu đường dẫn media rác cục bộ trên máy (lọc `scanMedia()` & ẩn/dừng `<video>`).
    @Published var blockedMediaPatterns: [String] = [] {
        didSet { if oldValue != blockedMediaPatterns { markStateDirty() } }
    }
    let contentFeedback = ContentFeedback()
    private struct UndoAction {
        let id = UUID()
        let title: String
        let animatesSingleRowInsertion: Bool
        let isValid: (BrowserStore) -> Bool
        let undo: (BrowserStore) -> Bool
        let closedMetadataOwners: Set<TabID>
        var expiresAt: TimeInterval?
    }
    private var undoActions: [UndoAction] = []
    private var undoExpiry: DispatchWorkItem?
    private var undoExpiryID: UUID?
    private var vaultOpening: (TabID, ExactResourceURL)?
    func consumeVaultOpening(_ tabID: TabID, url: String) -> Bool {
        guard let (id, source) = vaultOpening, id == tabID else { return false }
        vaultOpening = nil
        return source == ExactResourceURL(url) && savedResources[source] != nil && tab(withID: id)?.exactResourceURL == source
    }
    private var restoredPage: RestoredPageIntent?
    @Published private(set) var closedHistoryCount = 0
    @Published private(set) var closedHistoryReadFailed = false
    @Published var blockCheckedContent = false {
        didSet { if oldValue != blockCheckedContent { markStateDirty() } }
    }
    @Published var pendingMediaURLs: [String] = []
    @Published var activeCheckedToast: CheckedToast?
    @Published var activeOpenedToast: OpenedTabToast?
    @Published var activeDuplicateToast: DuplicateTabToast?
    @Published var activeSeenToast: SeenLinkToast?
    @Published var extensionBadgeText: String = ""
    @Published var extensionBadgeVisible: Bool = false
    @Published var basecoreBookmarkName: String?

    /// Thông báo đóng tab để WebViewPool giải phóng WKWebView khỏi RAM ngay.
    var onTabClosed: ((UUID) -> Void)?

    private var toastDismissWorkItem: DispatchWorkItem?
    private var openToastDismissWorkItem: DispatchWorkItem?
    private var dupToastDismissWorkItem: DispatchWorkItem?
    private var seenToastDismissWorkItem: DispatchWorkItem?
    private var closedHistory: [String: Date] = [:] {
        didSet {
            if closedHistoryCount != closedHistory.count { closedHistoryCount = closedHistory.count }
            if oldValue != closedHistory { markStateDirty() }
        }
    }
    private var loadedEmbeddedHistory = false
    private let maxClosedHistoryCount = 2000
    private let closedHistoryTTL: TimeInterval = 90 * 24 * 3600
    private let saveQueue = DispatchQueue(label: "local.minibrowser.cc.save", qos: .utility)
    // Scheduling and model mutations are main-thread owned. Only the writer queue
    // advances the durable revision or updates the last known good bytes.
    private var pendingSaveWork: DispatchWorkItem?
    private var saveDeadline: DispatchTime?
    private var urgentSaveDeadline: DispatchTime?
    private var saveTicket: UInt64 = 0
    private var dirtyRevision: UInt64 = 0
    private var acknowledgedRevision: UInt64 = 0
    private var submittedRevision: UInt64 = 0
    private var saveInFlight = false
    private var savesSuspended = false
    private var retryAvailable = true
    private var backgroundSaveCompletions: [() -> Void] = []
    private var persistedRevision: UInt64 = 0
    private let beforeSnapshotEncoding: (() -> Void)?
    private let beforeVaultEncoding: (() throws -> Void)?
    private var isLoadingState = true
    @Published private(set) var recoveryRequired = false
    @Published private(set) var unsupportedStateFormat = false
    @Published private(set) var backupTabCount: Int?
    @Published private(set) var saveFailed = false
    private let documents: URL
    private let dataGenerations: DataGenerations
    private var selectedGeneration: DataGenerations.Selection?
    private let beforeGenerationActivation: (() -> Void)?
    @Published private(set) var dataActivating = false
    var pendingDataActivation: Bool { selectedGeneration?.pendingDigest != nil }
    @Published private(set) var dataRestartRequired = false
    private var dataOperation: DataOperationCancellation?
    private var preparedRestore: DataBackup.Prepared?
    private var validatingRestoreCommit = false
    private var ccclbDataLease = false
    private var videoEncoding = false

    func beginVideoEncoding() -> Bool {
        guard !ccclbDataLease, !videoEncoding else { return false }
        videoEncoding = true
        return true
    }

    func endVideoEncoding() { videoEncoding = false }
    // Only accessed during startup/recovery and on the serial save queue.
    private var lastValidData: Data?
    private var lastValidMetadataVersion: Int?
    private var recoveryBackup: Data?
    @Published private(set) var clearBackupFailed = false
    @Published private(set) var clearNeedsVaultRecovery = false
    private var backupURL: URL { stateURL.appendingPathExtension("bak") }
    private let basecoreBookmarkKey = "minicc_basecore_folder_bookmark"

    private var stateURL: URL {
        documents.appendingPathComponent("minibrowser_state.json")
    }

    private var closedHistoryURL: URL {
        documents.appendingPathComponent("seen_closed_hashes.json")
    }

    @Published private(set) var transientSession: TransientSession? {
        didSet {
            if oldValue?.id != transientSession?.id || oldValue?.isPresented != transientSession?.isPresented {
                didChangeTabList()
            }
        }
    }
    @Published private(set) var checkedOpenPrompt: CheckedOpenPrompt?
    var presentedTab: BrowserTab? {
        if let session = transientSession, session.isPresented {
            return projectMetadata(session.tab, for: session.tab.exactResourceURL)
        }
        return activeTab
    }
    var presentedTabID: UUID? {
        if let session = transientSession, session.isPresented { return session.tab.id }
        return activeTabID
    }

    func tabForRendering(_ id: UUID) -> BrowserTab? {
        if let session = transientSession, session.tab.id == id {
            return projectMetadata(session.tab, for: session.tab.exactResourceURL)
        }
        return tab(withID: id)
    }

    @discardableResult
    func interceptCheckedOpen(_ url: String, requiresExact: Bool = false) -> Bool {
        guard blockCheckedContent, checkedEntry(for: url) != nil else { return false }
        checkedOpenPrompt = CheckedOpenPrompt(url: url, origin: presentedTabID, requiresExact: requiresExact)
        return true
    }

    func dismissCheckedOpenPrompt(_ id: UUID) {
        if checkedOpenPrompt?.id == id { checkedOpenPrompt = nil }
    }

    @discardableResult
    func openTransient(_ prompt: CheckedOpenPrompt) -> Bool {
        guard checkedOpenPrompt?.id == prompt.id, prompt.origin == presentedTabID,
              checkedEntry(for: prompt.url) != nil,
              let scheme = URL(string: prompt.url)?.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return false }
        let key = URLNormalizer.normalize(prompt.url)
        if let existing = transientSession {
            guard existing.initialKey == key,
                  !prompt.requiresExact || existing.tab.exactResourceURL == ExactResourceURL(prompt.url) else { return false }
            transientSession?.isPresented = true
        } else {
            transientSession = TransientSession(initialKey: key,
                                                tab: BrowserTab(urlString: prompt.url, title: "Đang tải…"))
        }
        checkedOpenPrompt = nil
        return true
    }

    func leaveTransient() {
        if transientSession?.isPresented == true { transientSession?.isPresented = false }
    }

    @discardableResult
    func resumeTransient(_ id: UUID) -> Bool {
        guard transientSession?.id == id else { return false }
        transientSession?.isPresented = true
        return true
    }

    @discardableResult
    func cleanTransient(_ id: UUID, pipTabID: UUID?, authTabID: UUID?) -> Bool {
        guard let session = transientSession, session.id == id, !session.isPresented,
              session.tab.id != pipTabID, session.tab.id != authTabID else { return false }
        transientSession = nil
        releaseClosedMetadata([session.tab.id])
        onTabClosed?(session.tab.id)
        return true
    }

    @discardableResult
    func promoteTransient(_ id: UUID, tabID: UUID, url: String, title: String) -> Bool {
        guard let session = transientSession, session.id == id, session.tab.id == tabID,
              session.isPresented, let scheme = URL(string: url)?.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              URLNormalizer.normalize(url) != session.initialKey,
              !blockCheckedContent || checkedEntry(for: url) == nil,
              positions[tabID] == nil else { return false }
        var tab = session.tab
        if tab.exactResourceURL != ExactResourceURL(url) {
            resourceMetadata[tab.exactResourceURL]?.retainedBy.insert(tabID)
        }
        tab.urlString = url
        tab.title = title
        listMutationDepth += 1
        defer { finishTabListUpdate() }
        resourceMetadata[tab.exactResourceURL]?.retainedBy.remove(tabID)
        prependTab(tab, activate: true)
        transientSession = nil
        return true
    }

    var activeTab: BrowserTab? {
        get { activeTabID.flatMap(tab(withID:)) }
        set {
            guard let tab = newValue, let index = positions[tab.id] else { return }
            replaceTab(tab, at: index)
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
        childrenByRoot[rootID, default: []].compactMap(tab(withID:))
    }

    func hasChildren(_ rootID: UUID) -> Bool { childrenByRoot[rootID]?.isEmpty == false }

    /// Root ID của tab đang mở (chính nó nếu là Tab mẹ).
    func groupRootID(for tab: BrowserTab) -> UUID {
        tab.groupRootID ?? tab.id
    }

    var duplicateTabCount: Int { urlIndex.duplicateCount }

    init(documents: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0],
         diagnostics: Diagnostics = .shared, beforeVaultEncoding: (() throws -> Void)? = nil,
         beforeGenerationActivation: (() -> Void)? = nil, beforeSnapshotEncoding: (() -> Void)? = nil) {
        self.diagnostics = diagnostics
        let generations = DataGenerations(base: documents)
        let selected = try? generations.selection()
        self.documents = selected.map(generations.root(for:)) ?? documents
        self.dataGenerations = generations
        self.selectedGeneration = selected
        self.beforeGenerationActivation = beforeGenerationActivation
        self.beforeSnapshotEncoding = beforeSnapshotEncoding
        self.beforeVaultEncoding = beforeVaultEncoding
        if let selected, selected.pendingDigest != nil {
            activateRestoredData(selected)
        } else {
            loadState()
        }
    }

    private static let defaultBookmarks = [
        BookmarkItem(title: "YouTube", urlString: "https://m.youtube.com"),
        BookmarkItem(title: "GitHub", urlString: "https://github.com"),
        BookmarkItem(title: "Reddit", urlString: "https://www.reddit.com"),
        BookmarkItem(title: "AI Studio", urlString: "https://aistudio.google.com"),
        BookmarkItem(title: "OpenRouter", urlString: "https://openrouter.ai"),
        BookmarkItem(title: "Drive", urlString: "https://drive.google.com")
    ]

    /// Đánh giá mức độ ưu tiên giữ lại khi trùng URL:
    /// 1) Nằm trong hệ thống (là tab con có mẹ hoặc tab mẹ có con)
    /// 2) Có gắn nhóm thẻ tùy chỉnh (`groupTag`)
    /// 3) Có nhiều tab con hơn
    /// 4) Mở sớm hơn (`createdAt` nhỏ hơn)
    private func isHigherPriority(_ a: BrowserTab,
                                  than b: BrowserTab,
                                  liveTabIDs: Set<UUID> = [],
                                  activePiPTabID: UUID? = nil) -> Bool {
        // v0.2.9 (D5): Chỉ tab đang thực sự phát PiP mới đứng trên cùng
        if let pipID = activePiPTabID {
            let aPiP = (a.id == pipID) ? 1 : 0
            let bPiP = (b.id == pipID) ? 1 : 0
            if aPiP != bPiP { return aPiP > bPiP }
        }
        let aChildren = childrenByRoot[a.id]?.count ?? 0
        let bChildren = childrenByRoot[b.id]?.count ?? 0
        let aIsChild = a.groupRootID.map { positions[$0] != nil } ?? false
        let bIsChild = b.groupRootID.map { positions[$0] != nil } ?? false
        let aInSystem = (aIsChild || aChildren > 0) ? 1 : 0
        let bInSystem = (bIsChild || bChildren > 0) ? 1 : 0
        if aInSystem != bInSystem { return aInSystem > bInSystem }

        let aHasGroup = (a.hasTags || a.groupTag?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? 1 : 0
        let bHasGroup = (b.hasTags || b.groupTag?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? 1 : 0
        if aHasGroup != bHasGroup { return aHasGroup > bHasGroup }

        if aChildren != bChildren { return aChildren > bChildren }
        // Hạ liveTabIDs xuống dưới nằm trong nhóm / có nhãn / có con để 3 tab xem gần đây không thắng tab nhóm
        if !liveTabIDs.isEmpty {
            let aLive = liveTabIDs.contains(a.id) ? 1 : 0
            let bLive = liveTabIDs.contains(b.id) ? 1 : 0
            if aLive != bLive { return aLive > bLive }
        }
        if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
        return a.id.uuidString < b.id.uuidString
    }

    func bestExistingTab(matching urlString: String,
                         excluding excludedID: UUID? = nil,
                         liveTabIDs: Set<UUID> = [],
                         activePiPTabID: UUID? = nil) -> BrowserTab? {
        let resolved = URLNormalizer.coerceInputToURL(urlString, engine: searchEngine)
        guard resolved.lowercased() != URLNormalizer.homeURL,
              !URLNormalizer.isDedupExempt(resolved) else { return nil }
        return bestExistingTab(key: NavigationKey(resolved), excluding: excludedID,
                               liveTabIDs: liveTabIDs, activePiPTabID: activePiPTabID)
    }

    private func bestExistingTab(key: NavigationKey, excluding excludedID: UUID? = nil,
                                 liveTabIDs: Set<UUID>, activePiPTabID: UUID?) -> BrowserTab? {
        let candidates = urlIndex.byKey[key, default: []].compactMap(tab(withID:))
        return candidates.lazy.filter { $0.id != excludedID && !self.pendingDeletedIDs.contains($0.id) }.min {
            isHigherPriority($0, than: $1, liveTabIDs: liveTabIDs, activePiPTabID: activePiPTabID)
        }
    }

    func showDuplicateToast(for tab: BrowserTab, customMessage: String? = nil, didNavigate: Bool = true) {
        let inSystem = tab.groupRootID != nil || childrenByRoot[tab.id] != nil
        let wasSelected = didNavigate && presentedTabID == tab.id
        let msg = customMessage ?? (wasSelected
            ? (inSystem ? "Đã chuyển tới nhóm tab có sẵn" : "Đã chuyển tới tab có sẵn")
            : "Tab đã có sẵn")
        let displayTitle = tab.title.isEmpty ? tab.domain : tab.title
        dupToastDismissWorkItem?.cancel()
        let toast = DuplicateTabToast(tabID: tab.id, title: displayTitle, message: msg)
        activeDuplicateToast = toast
        let work = DispatchWorkItem { [weak self] in
            guard self?.activeDuplicateToast?.id == toast.id else { return }
            self?.activeDuplicateToast = nil
        }
        dupToastDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
    }

    func dismissDuplicateToast(id: UUID? = nil) {
        guard let toast = activeDuplicateToast, id == nil || toast.id == id else { return }
        dupToastDismissWorkItem?.cancel()
        activeDuplicateToast = nil
    }

    @discardableResult
    func openNewTab(urlString: String = URLNormalizer.homeURL,
                    title: String = "Trang chủ",
                    activate: Bool = true,
                    groupRootID: UUID? = nil,
                    isHomeFromHold: Bool = false,
                    prevTabID: UUID? = nil,
                    bypassDedup: Bool = false,
                    liveTabIDs: Set<UUID> = [],
                    activePiPTabID: UUID? = nil) -> BrowserTab {
        let metric = diagnostics.begin()
        defer { diagnostics.end(.tabOpen, metric) }
        var root = groupRootID
        if let id = root, pendingDeletedIDs.contains(id) {
            let plan = pendingClosePlan()
            while let current = root, let promoted = plan.promotedByRoot[current] { root = promoted }
            commitPendingTabCloses()
        }
        let targetRootID: UUID? = root.flatMap { id in
            self.tab(withID: id).flatMap { $0.groupRootID == nil ? id : nil }
        }
        let resolved = URLNormalizer.coerceInputToURL(urlString, engine: searchEngine)
        let tabTitle = resolved == URLNormalizer.homeURL ? "Trang chủ" : title
        let tab = BrowserTab(
            urlString: resolved,
            title: tabTitle,
            groupRootID: targetRootID,
            isHomeFromHold: isHomeFromHold ? true : nil,
            prevTabID: prevTabID
        )
        let entry = TabURLIndex.Entry(tab)
        if !bypassDedup, entry.eligible, let key = entry.key,
           let existing = bestExistingTab(key: key, liveTabIDs: liveTabIDs, activePiPTabID: activePiPTabID) {
            // Nếu mở làm tab con trong nhóm `targetRootID` và tab trùng đang đứng lẻ (chưa thuộc hệ thống),
            // kéo thẳng tab đó về làm tab con của nhóm hiện tại (giữ nguyên groupTag, lịch sử, WKWebView).
            if let adopted = adoptStandaloneTab(existing, into: targetRootID) {
                if activate {
                    selectTab(adopted.id)
                    if !showSeenToastIfNeeded(for: resolved) {
                        showDuplicateToast(for: adopted, customMessage: "Đã thêm vào nhóm")
                    }
                } else if !showSeenToastIfNeeded(for: resolved) {
                    showOpenedToast(tabID: adopted.id, label: "Đã thêm vào nhóm (nền)")
                }
                return adopted
            }
            if activate {
                selectTab(existing.id)
            }
            if !showSeenToastIfNeeded(for: resolved) { showDuplicateToast(for: existing, didNavigate: activate) }
            return existing
        }
        if targetRootID != nil { newChildIDs.insert(tab.id) }
        prependTab(tab, activate: activate, entry: entry)
        let hasStatus = showSeenToastIfNeeded(for: resolved)
        if !activate && !hasStatus {
            showOpenedToast(tabID: tab.id, label: targetRootID == nil ? "Đã mở tab ngoài" : "Đã mở tab trong nhóm")
        }
        return self.tab(withID: tab.id) ?? tab
    }

    /// Gom 1 tab đang đứng lẻ (chưa thuộc hệ thống, chưa có con) vào nhánh `targetRootID`.
    /// Giữ nguyên `groupTag`, lịch sử và `WKWebView`. Trả về tab đã cập nhật nếu gom thành công.
    @discardableResult
    func adoptStandaloneTab(_ existing: BrowserTab, into targetRootID: UUID?) -> BrowserTab? {
        guard let targetRootID, !pendingDeletedIDs.contains(targetRootID),
              !pendingDeletedIDs.contains(existing.id), existing.id != targetRootID,
              let index = positions[existing.id], tabs[index].groupRootID == nil,
              childrenByRoot[existing.id] == nil,
              let targetRoot = tab(withID: targetRootID), targetRoot.groupRootID == nil else { return nil }
        var adopted = tabs[index]
        adopted.groupRootID = targetRootID
        adopted.wasAdopted = true
        adopted.isHomeFromHold = nil
        adopted.prevTabID = nil
        let before = tabs[index]
        replaceTab(adopted, at: index)
        registerUndo("Đã thêm vào nhóm", valid: { store in
            guard var live = store.tab(withID: adopted.id) else { return false }
            live.lastAccessedAt = adopted.lastAccessedAt
            return live == adopted
        }) { store in
            guard let index = store.positions[adopted.id] else { return false }
            var restored = before
            restored.lastAccessedAt = store.tabs[index].lastAccessedAt
            store.replaceTab(restored, at: index)
            store.dismissDuplicateToast()
            return true
        }
        return adopted
    }

    @discardableResult
    func openChildTab(urlString: String,
                      from sourceTab: BrowserTab,
                      activate: Bool = true,
                      bypassDedup: Bool = false,
                      liveTabIDs: Set<UUID> = [],
                      activePiPTabID: UUID? = nil) -> BrowserTab {
        // Luôn tra lại bản mới nhất trong `tabs` để tránh `coord.tab` cũ (stale snapshot)
        let validRoot = tab(withID: sourceTab.id).map(groupRootID(for:))
        return openNewTab(urlString: urlString, title: "Đang tải…", activate: activate, groupRootID: validRoot, bypassDedup: bypassDedup, liveTabIDs: liveTabIDs, activePiPTabID: activePiPTabID)
    }

    /// Tách 1 tab con ra thành Tab mẹ độc lập (`groupRootID = nil`), giữ nguyên `groupTag`.
    func detachChildTab(_ tabID: UUID) {
        if let parent = tab(withID: tabID)?.groupRootID, pendingDeletedIDs.contains(parent) {
            commitPendingTabCloses()
        }
        guard !pendingDeletedIDs.contains(tabID), let index = positions[tabID], tabs[index].groupRootID != nil else { return }
        var tab = tabs[index]
        tab.groupRootID = nil
        tab.wasAdopted = nil
        replaceTab(tab, at: index)
    }

    private func nextActiveTabID(afterClosing closing: [BrowserTab], among survivors: [BrowserTab]) -> UUID? {
        if closeTabJumpMode == .parent {
            let reference = closing.first { $0.id == activeTabID } ?? closing.first
            if let parent = reference?.groupRootID, survivors.contains(where: { $0.id == parent }) {
                return parent
            }
        }
        return survivors.max { ($0.lastAccessedAt ?? $0.createdAt) < ($1.lastAccessedAt ?? $1.createdAt) }?.id
    }

    // Placeholder and Smart Back cleanup only has authority to close a leaf.
    func closeTransientTab(_ id: UUID) {
        guard !pendingDeletedIDs.contains(id), visibleChildIDs(of: id).isEmpty else { return }
        commitPendingTabCloses()
        guard positions[id] != nil, childrenByRoot[id] == nil else { return }
        applyClosePlan(TabClosePlan(closing: [id], childrenByRoot: [:]))
    }

    // Smart Back closes only an unannotated, non-adopted live leaf when no unrelated staged close is pending.
    @discardableResult
    func closeSmartBackChild(_ id: UUID) -> Bool {
        guard pendingTabCloses.isEmpty,
              !pendingDeletedIDs.contains(id),
              let index = positions[id],
              childrenByRoot[id] == nil,
              visibleChildIDs(of: id).isEmpty else { return false }
        let tab = tabs[index]
        guard tab.wasAdopted != true,
              (tab.note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true),
              !tab.hasTags, metadata(for: tab.exactResourceURL)?.alternateNotes.isEmpty != false,
              !resourceMetadata.values.contains(where: { $0.retainedBy.contains(tab.id) }),
              (tab.groupTag?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) else { return false }
        applyClosePlan(TabClosePlan(closing: [id], childrenByRoot: [:]))
        return true
    }

    func requestTabClose(_ id: UUID, checkedURL: String? = nil, staged: Bool = false, undoable: Bool = false) -> TabCloseConfirmation? {
        let metric = diagnostics.begin()
        defer { diagnostics.end(.tabClose, metric) }
        guard positions[id] != nil, !pendingDeletedIDs.contains(id) else { return nil }
        if undoable, let checkedURL,
           tab(withID: id)?.normalizedKey != URLNormalizer.normalize(checkedURL) { return nil }
        var children = visibleChildIDs(of: id)
        if !staged && children.isEmpty && !pendingTabCloses.isEmpty {
            commitPendingTabCloses()
            guard positions[id] != nil else { return nil }
            children = visibleChildIDs(of: id)
        }
        if !children.isEmpty {
            let pages = Dictionary(uniqueKeysWithValues: children.union([id]).compactMap { key in
                urlIndex.entries[key].map { (key, $0.exact) }
            })
            return TabCloseConfirmation(tabID: id, childIDs: children, checkedURL: checkedURL,
                                        staged: staged, undoable: undoable, pages: pages)
        }
        let batch = PendingTabClose(ids: [id], confirmedChildren: [], checkedURL: checkedURL)
        if staged {
            stageTabClose(batch)
        } else {
            var plan = TabClosePlan(closing: [id], childrenByRoot: [:])
            if let checkedURL { plan.checkedURLs[id] = checkedURL }
            applyClosePlan(plan, undoable: undoable)
        }
        return nil
    }

    func confirmTabClose(_ request: TabCloseConfirmation, choice: TabBranchClose) -> Bool {
        let id = request.tabID
        guard positions[id] != nil, !pendingDeletedIDs.contains(id),
              visibleChildIDs(of: id) == request.childIDs,
              request.pages[id] == urlIndex.entries[id]?.exact else { return false }
        if choice == .branch && request.childIDs.contains(where: {
            request.pages[$0] != urlIndex.entries[$0]?.exact
        }) { return false }
        if choice == .promote { diagnostics.count(.deletePromotion) }
        let ids = choice == .branch ? [id] + Array(request.childIDs) : [id]
        let batch = PendingTabClose(ids: ids, confirmedChildren: request.childIDs, checkedURL: request.checkedURL)
        if !request.undoable && (choice == .promote || (request.staged && choice == .branch)) {
            stageTabClose(batch)
        } else {
            commitPendingTabCloses()
            guard visibleChildIDs(of: id) == request.childIDs else { return false }
            if let checked = request.checkedURL,
               tab(withID: id)?.normalizedKey != URLNormalizer.normalize(checked) { return false }
            applyClosePlan(makeClosePlan([batch], dissolve: choice == .dissolve), undoable: request.undoable)
        }
        return true
    }

    private func visibleChildIDs(of id: UUID) -> Set<UUID> {
        if pendingTabCloses.isEmpty { return Set(childrenByRoot[id, default: []]) }
        return pendingClosePlan().childrenByRoot[id, default: []]
    }

    private func stageTabClose(_ batch: PendingTabClose) {
        let timing = diagnostics.begin()
        defer { diagnostics.end(.deleteStage, timing) }
        pendingTabCloses.append(batch)
        refreshPendingCloseProjection()
    }

    func undoPendingTabClose() {
        guard pendingTabCloses.popLast() != nil else { return }
        let metric = diagnostics.begin()
        defer { diagnostics.end(.tabUndo, metric) }
        refreshPendingCloseProjection()
    }

    private func refreshPendingCloseProjection() {
        listMutationDepth += 1
        defer { finishTabListUpdate() }
        invalidateTabList(closePlan: true)
        if !pendingTabCloses.isEmpty {
            let plan = pendingClosePlan()
            if plan.acceptedBatches != pendingTabCloses {
                pendingTabCloses = plan.acceptedBatches
            }
        }
        let closing: Set<UUID> = pendingTabCloses.isEmpty ? [] : pendingClosePlan().closing
        if closing != pendingDeletedIDs {
            pendingDeletedIDs = closing
            diagnostics.configure([.pendingDelete: UInt64(closing.count), .undoDepth: UInt64(pendingTabCloses.count)])
        }
        discardUnavailableToasts()
    }

    private func discardUnavailableToasts() {
        if let id = activeOpenedToast?.tabID, positions[id] == nil || pendingDeletedIDs.contains(id) {
            dismissOpenedToast()
        }
        if let id = activeDuplicateToast?.tabID, positions[id] == nil || pendingDeletedIDs.contains(id) {
            dismissDuplicateToast()
        }
    }

    private func pendingClosePlan() -> TabClosePlan {
        if let cachedClosePlan { return cachedClosePlan }
        let timing = diagnostics.begin()
        defer { diagnostics.end(.closePlan, timing) }
        let plan = makeClosePlan(pendingTabCloses)
        cachedClosePlan = plan
        return plan
    }

    private func makeClosePlan(_ batches: [PendingTabClose], dissolve: Bool = false) -> TabClosePlan {
        var plan = TabClosePlan(childrenByRoot: childrenByRoot.mapValues { Set($0) })
        for batch in batches {
            guard let target = batch.ids.first, let tab = tab(withID: target),
                  !plan.closing.contains(target) else { continue }
            let children = plan.childrenByRoot[target, default: []]
            // Skip stale approval when a new child joins a staged branch.
            guard children == batch.confirmedChildren else { continue }
            plan.acceptedBatches.append(batch)
            plan.closing.insert(target)
            if let checkedURL = batch.checkedURL { plan.checkedURLs[target] = checkedURL }
            if let parent = plan.projectedParent(of: tab) {
                plan.childrenByRoot[parent]?.remove(target)
            }
            let closedChildren = batch.ids.dropFirst().filter {
                children.contains($0) && plan.childrenByRoot[$0, default: []].isEmpty
            }
            plan.closing.formUnion(closedChildren)
            let survivors = children.subtracting(closedChildren)
            plan.childrenByRoot[target] = nil
            if dissolve {
                for id in survivors { plan.rootByTab[id] = id }
            } else if let promoted = survivors.min(by: isEarlierChild) {
                plan.promotedByRoot[target] = promoted
                plan.childrenByRoot[promoted] = survivors.subtracting([promoted])
                for id in survivors { plan.rootByTab[id] = promoted }
            }
        }
        return plan
    }

    private func isEarlierChild(_ lhs: UUID, _ rhs: UUID) -> Bool {
        let left = tab(withID: lhs)?.createdAt
        let right = tab(withID: rhs)?.createdAt
        if let left, let right, left != right { return left < right }
        return lhs.uuidString < rhs.uuidString
    }

    func commitPendingTabCloses() {
        guard !pendingTabCloses.isEmpty else { return }
        listMutationDepth += 1
        defer { finishTabListUpdate() }
        let metric = diagnostics.begin()
        defer { diagnostics.end(.tabCommit, metric) }
        let plan = pendingClosePlan()
        pendingTabCloses.removeAll()
        pendingDeletedIDs.removeAll()
        invalidateTabList(closePlan: true)
        applyClosePlan(plan)
    }

    func finishTabClosesAndFlush() {
        commitPendingTabCloses()
        flushSaveState()
    }

    private struct RemovedTab {
        let tab: BrowserTab
        let index: Int
        let nextSurvivor: UUID?
    }

    private func applyClosePlan(_ plan: TabClosePlan, undoable: Bool = false) {
        guard !plan.closing.isEmpty else { return }
        let closing = tabs.filter { plan.closing.contains($0.id) }
        for tab in closing {
            metadataEpochs[tab.id] = nil
            if undoable { resourceMetadata[tab.exactResourceURL]?.retainedBy.insert(tab.id) }
        }
        let beforeActive = activeTabID
        let beforeNewChildren = undoable ? newChildIDs.intersection(plan.closing) : []
        let beforeVisited = undoable && trackClosedHistory ? closedHistory : [:]
        var removed: [RemovedTab] = []
        var graph: [UUID: BrowserTab] = [:]
        if undoable {
            var nextSurvivor: UUID?
            for (index, tab) in tabs.enumerated().reversed() {
                if plan.closing.contains(tab.id) {
                    removed.append(RemovedTab(tab: tab, index: index, nextSurvivor: nextSurvivor))
                } else {
                    nextSurvivor = tab.id
                    if plan.rootByTab[tab.id] != nil { graph[tab.id] = tab }
                }
            }
        }

        var addedChecked: [CheckedEntry] = []
        var checkedPredecessors: [String: Date] = [:]
        var entries: [CheckedEntry] = []
        for var tab in closing {
            if let checkedURL = plan.checkedURLs[tab.id] {
                tab.urlString = checkedURL
                guard !tab.isHome else { continue }
                let existing = checkedEntry(for: checkedURL)
                let hash = contentHash(normalizedURL: tab.normalizedKey)
                checkedPredecessors[hash] = closedHistory[hash]
                let entry = existing ?? upsertCheckedEntry(for: tab, note: nil)
                if existing == nil { addedChecked.append(entry) }
                entries.append(entry)
                closedHistory.removeValue(forKey: hash)
            }
        }
        var survivors = tabs.compactMap(plan.project)
        var selection = activeTabID
        if activeTabID.map(plan.closing.contains) == true || !entries.isEmpty { dismissSeenToast() }
        var placeholder: BrowserTab?
        if survivors.isEmpty {
            let fresh = BrowserTab(urlString: URLNormalizer.homeURL, title: "Trang chủ")
            placeholder = fresh
            survivors = [fresh]
            selection = fresh.id
        } else if let active = selection, plan.closing.contains(active) {
            selection = nextActiveTabID(afterClosing: closing, among: survivors)
        }
        newChildIDs.subtract(plan.closing)
        if let (id, _) = vaultOpening, plan.closing.contains(id) { vaultOpening = nil }
        if let intent = restoredPage, plan.closing.contains(intent.tabID) { restoredPage = nil }
        replaceTabs(survivors, selecting: selection,
                    urlDelta: URLDelta(removed: plan.closing, added: placeholder.map { [$0] } ?? []))
        if !undoable { releaseClosedMetadata(plan.closing) }
        recordClosedTabs(closing)
        for tab in closing { onTabClosed?(tab.id) }

        if undoable {
            let moved = graph.compactMapValues { tab(withID: $0.id) }
            let before = beforeVisited.merging(checkedPredecessors) { _, earlier in earlier }
            let keys = Set(before.keys).union(trackClosedHistory ? Set(closedHistory.keys) : Set(checkedPredecessors.keys))
            let changedKeys = keys.filter { before[$0] != closedHistory[$0] }
            let expectedVisited = closedHistory.filter { changedKeys.contains($0.key) }
            let restoreVisited = before.filter { changedKeys.contains($0.key) }
            let expectedPlaceholder = placeholder.flatMap { tab(withID: $0.id) }
            let restoredKeys = Set(removed.lazy.map(\.tab).filter { !$0.isHome && !URLNormalizer.isDedupExempt($0.urlString) }
                .map(\.navigationKey))
            let expectedDuplicates = Dictionary(uniqueKeysWithValues: restoredKeys.map { ($0, urlIndex.byKey[$0] ?? []) })
            let valid: (BrowserStore) -> Bool = { store in
                removed.allSatisfy({ store.tab(withID: $0.tab.id) == nil }) &&
                expectedDuplicates.allSatisfy({ store.urlIndex.byKey[$0.key, default: []] == $0.value }) &&
                moved.allSatisfy({ id, expected in
                    guard let current = store.tab(withID: id) else { return false }
                    if graph[id]?.groupRootID != nil, current.groupRootID == nil,
                       store.childrenByRoot[id, default: []].contains(where: { graph[$0] == nil }) {
                        return false
                    }
                    return current.groupRootID == expected.groupRootID &&
                        current.wasAdopted == expected.wasAdopted && current.urlString == expected.urlString
                }) &&
                entries.allSatisfy({ store.checkedEntry(for: $0.displayURL) == $0 }) &&
                changedKeys.allSatisfy({ store.closedHistory[$0] == expectedVisited[$0] })
            }
            registerUndo(entries.isEmpty ? "Đã đóng tab" : "Đã đóng & Đã kiểm tra",
                         animatesSingleRowInsertion: removed.count == 1 && graph.isEmpty,
                         closedMetadataOwners: plan.closing, valid: valid) { store in
                let metric = store.diagnostics.begin()
                defer { store.diagnostics.end(.tabUndo, metric) }
                var restored = store.tabs.map { tab in
                    guard let before = graph[tab.id] else { return tab }
                    var restored = tab
                    restored.groupRootID = before.groupRootID
                    restored.wasAdopted = before.wasAdopted
                    return restored
                }
                var droppedPlaceholder = Set<UUID>()
                if let expectedPlaceholder,
                   store.tab(withID: expectedPlaceholder.id) == expectedPlaceholder,
                   !store.hasChildren(expectedPlaceholder.id) {
                    droppedPlaceholder.insert(expectedPlaceholder.id)
                    restored.removeAll { $0.id == expectedPlaceholder.id }
                }
                for item in removed.reversed() {
                    let index = item.nextSurvivor.map { next in
                        restored.firstIndex { $0.id == next } ?? min(item.index, restored.count)
                    } ?? restored.count
                    let tab = store.projectMetadata(item.tab, for: item.tab.exactResourceURL)
                    restored.insert(tab, at: index)
                }
                guard Self.validTabGraph(restored) else { return false }
                let inserted = Set(addedChecked.map(\.id))
                store.checkedEntries.removeAll { inserted.contains($0.id) }
                var history = store.closedHistory
                for key in changedKeys { history[key] = restoreVisited[key] }
                store.closedHistory = history
                store.newChildIDs.formUnion(beforeNewChildren)
                let previousSelection = store.activeTabID == selection ? beforeActive : store.activeTabID
                let validSelection = previousSelection.flatMap { id in restored.contains { $0.id == id } ? id : nil }
                let restoredSelection = validSelection ?? restored.first?.id
                if store.transientSession?.isPresented != true,
                   let restoredActive = removed.first(where: { $0.tab.id == restoredSelection })?.tab,
                   !restoredActive.isHome {
                    store.restoredPage = RestoredPageIntent(tabID: restoredActive.id, url: restoredActive.urlString)
                }
                for item in removed {
                    store.metadataEpochs[item.tab.id] = UUID()
                    store.resourceMetadata[item.tab.exactResourceURL]?.retainedBy.remove(item.tab.id)
                }
                store.replaceTabs(restored, selecting: restoredSelection, touchSelection: false,
                                  urlDelta: URLDelta(removed: droppedPlaceholder, added: removed.map(\.tab)))
                // Undo can reselect the closed page. Keep the visible run aligned,
                // without disturbing a paused run or a different manual selection.
                if let id = restoredSelection, plan.closing.contains(id),
                   var run = store.readingRun, !run.paused,
                   let index = run.ids.firstIndex(of: id), index != run.index {
                    run.index = index
                    store.readingRun = run
                }
                return true
            }
        }
        if let entry = entries.last { showCheckedToast(for: entry) }
    }

    func hasRestoredPage(for tabID: UUID, url: String) -> Bool {
        guard let intent = restoredPage else { return false }
        return intent.matches(tabID: tabID, url: url) && tab(withID: tabID)?.urlString == url
    }

    func takeRestoredPage(for tabID: UUID, url: String) -> RestoredPageIntent? {
        guard let intent = restoredPage, intent.tabID == tabID else { return nil }
        restoredPage = nil
        return intent.matches(tabID: tabID, url: url) && tab(withID: tabID)?.urlString == url ? intent : nil
    }

    func setFeedbackSurface(_ surface: FeedbackSurfaceID) {
        guard contentFeedback.surface != surface else { return }
        clearUndoFeedback()
        dismissCheckedToast()
        dismissOpenedToast()
        dismissDuplicateToast()
        dismissSeenToast()
        contentFeedback.surface = surface
    }

    func endFeedbackSurface(_ surface: FeedbackSurfaceID) {
        guard contentFeedback.surface == surface else { return }
        setFeedbackSurface(.browser)
    }

    private func publishUndoFeedback() {
        contentFeedback.lastAction = undoActions.last?.title ?? ""
        contentFeedback.undoDepth = undoActions.count
        contentFeedback.actionID = undoActions.last?.id
    }

    private func clearUndoFeedback() {
        undoExpiry?.cancel()
        undoExpiry = nil
        undoExpiryID = nil
        let closed = Set(undoActions.flatMap(\.closedMetadataOwners))
        undoActions.removeAll()
        releaseClosedMetadata(closed)
        contentFeedback.undoWasStale = false
        publishUndoFeedback()
    }

    func dismissUndoFeedback(_ id: UUID?, on surface: FeedbackSurfaceID) {
        guard contentFeedback.surface == surface, contentFeedback.actionID == id,
              id != nil || contentFeedback.undoWasStale else { return }
        if let action = undoActions.last, !action.isValid(self) {
            discardInvalidUndo()
            contentFeedback.undoWasStale = false
            return
        }
        clearUndoFeedback()
        dismissCheckedToast()
        dismissDuplicateToast()
        dismissOpenedToast()
        dismissSeenToast()
    }

    private func removeExpiredUndo(at now: TimeInterval) {
        let expired = undoActions.filter { $0.expiresAt.map { $0 <= now } ?? false }
        guard !expired.isEmpty else { return }
        undoActions.removeAll { $0.expiresAt.map { $0 <= now } ?? false }
        releaseClosedMetadata(Set(expired.flatMap(\.closedMetadataOwners)))
        publishUndoFeedback()
    }

    func expireUndoFeedback(_ id: UUID, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard contentFeedback.surface == .browser,
              let deadline = undoActions.first(where: { $0.id == id })?.expiresAt, deadline <= now else { return }
        removeExpiredUndo(at: now)
        scheduleUndoExpiry(at: now)
    }

    func presentUndoFeedback(_ id: UUID, on surface: FeedbackSurfaceID,
                             at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard contentFeedback.surface == surface, undoActions.last?.id == id else { return }
        removeExpiredUndo(at: now)
        discardInvalidUndo()
        guard surface == .browser, let index = undoActions.indices.last else { return }
        guard undoActions[index].id == id else { return }
        if undoActions[index].expiresAt == nil { undoActions[index].expiresAt = now + 3 }
        scheduleUndoExpiry(at: now)
    }

    private func scheduleUndoExpiry(at now: TimeInterval) {
        undoExpiry?.cancel()
        undoExpiry = nil
        undoExpiryID = nil
        guard let first = undoActions.filter({ $0.expiresAt != nil })
            .min(by: { ($0.expiresAt ?? .infinity) < ($1.expiresAt ?? .infinity) }),
              let deadline = first.expiresAt else { return }
        let scheduleID = UUID()
        let actionID = first.id
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.undoExpiryID == scheduleID else { return }
            self.expireUndoFeedback(actionID)
        }
        undoExpiryID = scheduleID
        undoExpiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - now), execute: work)
    }

    private func registerUndo(_ title: String, animatesSingleRowInsertion: Bool = false,
                              closedMetadataOwners: Set<TabID> = [],
                              valid: @escaping (BrowserStore) -> Bool = { _ in true },
                              _ action: @escaping (BrowserStore) -> Bool) {
        undoActions.append(UndoAction(title: title, animatesSingleRowInsertion: animatesSingleRowInsertion,
                                      isValid: valid, undo: action, closedMetadataOwners: closedMetadataOwners))
        contentFeedback.undoWasStale = false
        publishUndoFeedback()
    }

    func animatesUndoRowInsertion(_ id: UUID) -> Bool {
        guard case .tabs = contentFeedback.surface, let latest = undoActions.last, latest.id == id else { return false }
        return latest.animatesSingleRowInsertion
    }

    func canOfferUndo(_ id: UUID, on surface: FeedbackSurfaceID) -> Bool {
        guard contentFeedback.surface == surface, let action = undoActions.last, action.id == id else { return false }
        return action.isValid(self)
    }

    private func discardInvalidUndo() {
        var discarded = false
        while let action = undoActions.last, !action.isValid(self) {
            releaseClosedMetadata(undoActions.removeLast().closedMetadataOwners)
            discarded = true
        }
        if discarded {
            contentFeedback.undoWasStale = undoActions.isEmpty
            publishUndoFeedback()
        }
    }

    @discardableResult
    func undoLastAction(id: UUID? = nil, on surface: FeedbackSurfaceID? = nil,
                        at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard surface == nil || surface == contentFeedback.surface,
              id == nil || id == undoActions.last?.id else { return false }
        removeExpiredUndo(at: now)
        guard let action = undoActions.last, id == nil || action.id == id else { return false }
        undoActions.removeLast()
        let restored = action.isValid(self) && action.undo(self)
        if !restored { releaseClosedMetadata(action.closedMetadataOwners) }
        discardInvalidUndo()
        contentFeedback.undoWasStale = !restored && undoActions.isEmpty
        publishUndoFeedback()
        scheduleUndoExpiry(at: now)
        return restored
    }

    @discardableResult
    func toggleChecked(_ id: TabID, expected: ExactResourceURL, previous: UUID?) -> Bool {
        guard let tab = tab(withID: id), !tab.isHome, !pendingDeletedIDs.contains(id),
              tab.exactResourceURL == expected, checkedEntry(for: expected.rawValue)?.id == previous else { return false }
        if let previous { deleteCheckedEntry(previous) }
        else { showCheckedToast(for: upsertCheckedEntry(for: tab, note: nil)) }
        return true
    }

    func deleteCheckedEntry(_ id: UUID) {
        guard let index = checkedEntries.firstIndex(where: { $0.id == id }) else { return }
        let entry = checkedEntries.remove(at: index)
        let hash = contentHash(normalizedURL: entry.normalizedURL)
        // Legacy records can coexist with an older history marker. Only a NEW close invalidates Undo.
        let prior = closedHistory[hash]
        registerUndo("Đã xóa mục Đã kiểm tra", valid: { store in
            !store.checkedEntries.contains(where: { $0.id == id || $0.normalizedURL == entry.normalizedURL }) &&
                store.closedHistory[hash] == prior
        }) { store in
            store.checkedEntries.insert(entry, at: min(index, store.checkedEntries.count))
            return true
        }
    }

    var tabListActiveRootID: UUID? { tabListActiveRootID(in: tabListSnapshot()) }

    func tabListActiveRootID(in snapshot: TabListSnapshot) -> UUID? {
        guard var id = activeTabID else { return nil }
        if !pendingTabCloses.isEmpty {
            let plan = pendingClosePlan()
            while let promoted = plan.promotedByRoot[id] { id = promoted }
        }
        return snapshot.rootID(for: id)
    }

    func trimTabProjections() {
        cachedTabList?.trimProjections()
        checkedIndex = nil
        invalidateBookmarkIndex()
    }

    func tabListSnapshot() -> TabListSnapshot {
        let lookup = diagnostics.beginSampledLookup()
        let existing = cachedTabList
        diagnostics.end(.listLookup, lookup)
        if let cachedTabList = existing {
            diagnostics.count(.listHit)
            return cachedTabList
        }
        diagnostics.count(.listMiss)
        let timing = diagnostics.begin()
        defer { diagnostics.end(.listBuild, timing) }
        var visible = tabs
        let plan = pendingTabCloses.isEmpty ? nil : pendingClosePlan()
        var positionsInProjection: [Int]?
        if let plan {
            if cachedTabListLayout == nil {
                var indices = Array(repeating: -1, count: tabs.count)
                visible = []
                visible.reserveCapacity(tabs.count - plan.closing.count)
                for index in tabs.indices {
                    guard let tab = plan.project(tabs[index]) else { continue }
                    indices[index] = visible.count
                    visible.append(tab)
                }
                positionsInProjection = indices
            } else {
                visible = tabs.compactMap(plan.project)
            }
        }
        let layout: TabListSnapshot.Layout
        if let cachedTabListLayout {
            layout = cachedTabListLayout
        } else {
            let rawOrder: [Int]
            if let cachedTabRecency { rawOrder = cachedTabRecency }
            else {
                rawOrder = tabs.indices.sorted { tabs[$0].createdAt > tabs[$1].createdAt }
                cachedTabRecency = rawOrder
            }
            let projectedOrder = positionsInProjection.map { indices in
                rawOrder.compactMap { indices[$0] >= 0 ? indices[$0] : nil }
            } ?? rawOrder
            layout = TabListSnapshot.Layout(tabs: visible, byRecency: projectedOrder, diagnostics: diagnostics)
            cachedTabListLayout = layout
        }
        let domains = cachedTabDomains ?? urlIndex.entries.mapValues(\.domain)
        cachedTabDomains = domains
        let snapshot = TabListSnapshot(tabs: visible, layout: layout, domainByID: domains, tags: tagCatalog, diagnostics: diagnostics)
        cachedTabList = snapshot
        return snapshot
    }

    func exportGroupURLs(rootID: UUID) -> String {
        tabs
            .filter { ($0.id == rootID || $0.groupRootID == rootID) && !$0.isHome }
            .map { $0.urlString }
            .joined(separator: "\n")
    }

    @discardableResult
    private func upsertCheckedEntry(for tab: BrowserTab, note: String?) -> CheckedEntry {
        let key = tab.normalizedKey
        closedHistory.removeValue(forKey: contentHash(normalizedURL: key))
        if let idx = checkedPosition(key) {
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
    }

    func showCheckedToast(for entry: CheckedEntry) {
        toastDismissWorkItem?.cancel()
        let toast = CheckedToast(entryID: entry.id, displayURL: entry.displayURL)
        activeCheckedToast = toast
        let work = DispatchWorkItem { [weak self] in
            guard self?.activeCheckedToast?.id == toast.id else { return }
            self?.activeCheckedToast = nil
        }
        toastDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    func dismissCheckedToast(id: UUID? = nil) {
        guard let toast = activeCheckedToast, id == nil || toast.id == id else { return }
        toastDismissWorkItem?.cancel()
        activeCheckedToast = nil
    }

    func showOpenedToast(tabID: UUID, label: String) {
        guard positions[tabID] != nil, !pendingDeletedIDs.contains(tabID) else { return }
        openToastDismissWorkItem?.cancel()
        let toast = OpenedTabToast(tabID: tabID, label: label)
        activeOpenedToast = toast
        let work = DispatchWorkItem { [weak self] in
            guard self?.activeOpenedToast?.id == toast.id else { return }
            self?.activeOpenedToast = nil
        }
        openToastDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: work)
    }

    func dismissOpenedToast(id: UUID? = nil) {
        guard let toast = activeOpenedToast, id == nil || toast.id == id else { return }
        openToastDismissWorkItem?.cancel()
        activeOpenedToast = nil
    }

    func checkedEntry(for urlString: String) -> CheckedEntry? {
        guard !checkedEntries.isEmpty, urlString.lowercased() != URLNormalizer.homeURL else { return nil }
        let key = URLNormalizer.normalize(urlString)
        return checkedPosition(key).map { checkedEntries[$0] }
    }

    // MARK: - v0.2.7 Cảnh báo link trùng tầng 2 (Đã check + Đã đóng tối giản)
    private func isEligibleForSeenHistory(_ urlString: String) -> Bool {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty || trimmed == URLNormalizer.homeURL || trimmed.hasPrefix("data:") || trimmed.hasPrefix("blob:") {
            return false
        }
        return !URLNormalizer.isDedupExempt(urlString)
    }

    private func urlHash(_ urlString: String) -> String {
        contentHash(normalizedURL: URLNormalizer.normalize(urlString))
    }

    private func contentHash(normalizedURL: String) -> String {
        let digest = SHA256.hash(data: Data(normalizedURL.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private func pruneClosedHistoryLocked(_ dict: inout [String: Date], now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-closedHistoryTTL)
        dict = dict.filter { $0.value >= cutoff }
        if dict.count > maxClosedHistoryCount {
            let sorted = dict.sorted { $0.value > $1.value }
            dict = Dictionary(uniqueKeysWithValues: sorted.prefix(maxClosedHistoryCount).map { ($0.key, $0.value) })
        }
    }

    // The V1 hash-only sidecar stays untouched as the migration backup. V2 uses
    // the same hash/date representation inside the atomic snapshot.
    private func migrateClosedHistoryIfNeeded(legacySource: Data?) -> Bool {
        guard !loadedEmbeddedHistory else { return false }
        do {
            if let data = try readIfPresent(closedHistoryURL) {
                var history = try JSONDecoder().decode([String: Date].self, from: data)
                for entry in checkedEntries {
                    history.removeValue(forKey: contentHash(normalizedURL: entry.normalizedURL))
                }
                pruneClosedHistoryLocked(&history)
                closedHistory = history
            }
            if let lastValidData = legacySource ?? lastValidData {
                let backup = stateURL.appendingPathExtension("before-content-status")
                if try readIfPresent(backup) == nil {
                    try lastValidData.write(to: backup, options: .withoutOverwriting)
                    guard try readIfPresent(backup) == lastValidData else { throw StateError.changed }
                }
            }
            loadedEmbeddedHistory = true
            closedHistoryReadFailed = false
            return true
        } catch {
            closedHistory = [:]
            closedHistoryReadFailed = true
            return false
        }
    }

    /// Chỉ ghi khi công tắc `trackClosedHistory` đang BẬT. Khi TẮT sẽ ngừng ghi hẳn để không dính link đang dọn/nhập.
    func recordClosedTabs(_ closedTabs: [BrowserTab]) {
        guard trackClosedHistory, !closedHistoryReadFailed else { return }
        let now = Date()
        var history = closedHistory
        let checkedKeys = Set(checkedEntries.map(\.normalizedURL))
        for tab in closedTabs where isEligibleForSeenHistory(tab.urlString) && !checkedKeys.contains(tab.normalizedKey) {
            history[contentHash(normalizedURL: tab.normalizedKey)] = now
        }
        if closedHistory != history {
            pruneClosedHistoryLocked(&history, now: now)
            closedHistory = history
        }
    }

    func closedDate(for urlString: String, now: Date = Date()) -> Date? {
        guard trackClosedHistory, isEligibleForSeenHistory(urlString) else { return nil }
        guard let date = closedHistory[urlHash(urlString)],
              date >= now.addingTimeInterval(-closedHistoryTTL) else { return nil }
        return date
    }

    func clearClosedHistory() {
        closedHistory.removeAll()
    }

    var recordedVisitedCount: Int {
        let cutoff = Date().addingTimeInterval(-closedHistoryTTL)
        return closedHistory.values.reduce(0) { $0 + ($1 >= cutoff ? 1 : 0) }
    }

    @discardableResult
    func showSeenToastIfNeeded(for urlString: String) -> Bool {
        if let entry = checkedEntry(for: urlString) {
            presentSeenToast(SeenLinkToast(title: "Đã kiểm tra", subtitle: entry.note.isEmpty ? entry.displayURL : entry.note,
                                          isChecked: true))
        } else if let date = closedDate(for: urlString) {
            let host = URL(string: urlString)?.host ?? urlString
            presentSeenToast(SeenLinkToast(title: "Đã mở", subtitle: "\(host) · \(date.formatted(date: .numeric, time: .omitted))",
                                          isChecked: false))
        } else {
            dismissSeenToast()
            return false
        }
        return true
    }

    private func presentSeenToast(_ toast: SeenLinkToast) {
        if let active = activeSeenToast, active.title == toast.title, active.subtitle == toast.subtitle { return }
        seenToastDismissWorkItem?.cancel()
        dismissDuplicateToast()
        dismissOpenedToast()
        activeSeenToast = toast
        let work = DispatchWorkItem { [weak self] in
            guard self?.activeSeenToast?.id == toast.id else { return }
            self?.activeSeenToast = nil
        }
        seenToastDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: work)
    }

    func dismissSeenToast(id: UUID? = nil) {
        guard id == nil || activeSeenToast?.id == id else { return }
        guard activeSeenToast != nil else { return }
        seenToastDismissWorkItem?.cancel()
        activeSeenToast = nil
    }

    /// Deduplicates folder IDs, breaks self/cycle parent references, and lifts orphaned
    /// bookmarks to root so corrupted folder metadata can never drop or nil user bookmarks.
    static func sanitizeBookmarkTree(folders: [BookmarkFolder], bookmarks: [BookmarkItem]) -> ([BookmarkFolder], [BookmarkItem]) {
        var uniqueFolders: [BookmarkFolder] = []
        var seen = Set<UUID>()
        for folder in folders where seen.insert(folder.id).inserted {
            uniqueFolders.append(folder)
        }
        let validIDs = Set(uniqueFolders.map(\.id))
        var parentByID: [UUID: UUID?] = [:]
        for idx in uniqueFolders.indices {
            let id = uniqueFolders[idx].id
            let rawParent = uniqueFolders[idx].parentID
            let cleanParent = (rawParent != nil && rawParent != id && validIDs.contains(rawParent!)) ? rawParent : nil
            uniqueFolders[idx].parentID = cleanParent
            parentByID[id] = cleanParent
        }
        for idx in uniqueFolders.indices {
            var visited = Set<UUID>([uniqueFolders[idx].id])
            var cursor = parentByID[uniqueFolders[idx].id] ?? nil
            while let current = cursor {
                if !visited.insert(current).inserted {
                    uniqueFolders[idx].parentID = nil
                    parentByID[uniqueFolders[idx].id] = nil
                    break
                }
                cursor = parentByID[current] ?? nil
            }
        }
        var cleanBookmarks = bookmarks
        for idx in cleanBookmarks.indices {
            if let fid = cleanBookmarks[idx].folderID, !validIDs.contains(fid) {
                cleanBookmarks[idx].folderID = nil
            }
        }
        return (uniqueFolders, cleanBookmarks)
    }

    /// Assigns bounded sequential ranks (0, 1, 2, ...) to only the specified sibling IDs.
    private static func assignSequentialRanks(_ orderedIDs: [UUID], into items: inout [BookmarkItem]) {
        var rankByID: [UUID: Int] = [:]
        rankByID.reserveCapacity(orderedIDs.count)
        for (rank, id) in orderedIDs.enumerated() {
            rankByID[id] = rank
        }
        for idx in items.indices {
            if let rank = rankByID[items[idx].id] {
                items[idx].sortOrder = rank
            }
        }
    }

    private static func assignSequentialRanks(_ orderedIDs: [UUID], into folders: inout [BookmarkFolder]) {
        var rankByID: [UUID: Int] = [:]
        rankByID.reserveCapacity(orderedIDs.count)
        for (rank, id) in orderedIDs.enumerated() {
            rankByID[id] = rank
        }
        for idx in folders.indices {
            if let rank = rankByID[folders[idx].id] {
                folders[idx].sortOrder = rank
            }
        }
    }

    func bookmarkFolder(withID id: UUID) -> BookmarkFolder? {
        bookmarkIndex().foldersByID[id]
    }

    func bookmarkFolders(in parentID: UUID?) -> [BookmarkFolder] {
        bookmarkIndex().childFoldersByParent[parentID] ?? []
    }

    func bookmarks(in folderID: UUID?) -> [BookmarkItem] {
        bookmarkIndex().bookmarksByParent[folderID] ?? []
    }

    func isBookmarkFolderEmpty(_ folderID: UUID) -> Bool {
        let idx = bookmarkIndex()
        return (idx.childFoldersByParent[folderID]?.isEmpty ?? true)
            && (idx.bookmarksByParent[folderID]?.isEmpty ?? true)
    }

    func bookmarkFolderChildCount(_ folderID: UUID) -> Int {
        let idx = bookmarkIndex()
        return (idx.childFoldersByParent[folderID]?.count ?? 0)
            + (idx.bookmarksByParent[folderID]?.count ?? 0)
    }

    func bookmarkFolderPath(to id: UUID?) -> [BookmarkFolder] {
        guard let startID = id else { return [] }
        let idx = bookmarkIndex()
        var path: [BookmarkFolder] = []
        var visited = Set<UUID>()
        var cursor: UUID? = startID
        while let currentID = cursor, visited.insert(currentID).inserted,
              let folder = idx.foldersByID[currentID] {
            path.append(folder)
            cursor = folder.parentID
        }
        return path.reversed()
    }

    func bookmarkFolderPathLabel(for id: UUID) -> String {
        bookmarkFolderPath(to: id).map(\.name).joined(separator: " / ")
    }

    func isBookmarkFolder(_ candidateID: UUID, descendantOf ancestorID: UUID) -> Bool {
        let idx = bookmarkIndex()
        var visited = Set<UUID>()
        var cursor = idx.foldersByID[candidateID]?.parentID
        while let current = cursor, visited.insert(current).inserted {
            if current == ancestorID { return true }
            cursor = idx.foldersByID[current]?.parentID
        }
        return false
    }

    func movableBookmarkFolderTargets(excluding excludedFolderID: UUID?) -> [BookmarkFolder] {
        bookmarkFolders.filter { folder in
            guard let excludedFolderID else { return true }
            return folder.id != excludedFolderID && !isBookmarkFolder(folder.id, descendantOf: excludedFolderID)
        }
    }

    func searchBookmarks(query: String) -> (folders: [BookmarkFolder], bookmarks: [BookmarkItem]) {
        let needle = Shelf.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return ([], []) }
        if folderText == nil { folderText = bookmarkFolders.map { Shelf.fold($0.name) } }
        if bookmarkText == nil { bookmarkText = bookmarks.map { Shelf.fold($0.title + "\n" + $0.urlString) } }
        let folders = zip(bookmarkFolders, folderText ?? []).compactMap { $1.contains(needle) ? $0 : nil }
        let items = zip(bookmarks, bookmarkText ?? []).compactMap { $1.contains(needle) ? $0 : nil }
        return (folders, items)
    }

    func containsBookmark(urlString: String) -> Bool {
        let key = URLNormalizer.normalize(urlString)
        if bookmarkKeys == nil { bookmarkKeys = Set(bookmarks.map { URLNormalizer.normalize($0.urlString) }) }
        return bookmarkKeys?.contains(key) == true
    }

    @discardableResult
    func addBookmark(title: String, urlString: String, folderID: UUID? = nil) -> Bool {
        let coerced = URLNormalizer.coerceInputToURL(urlString, engine: searchEngine)
        guard coerced != URLNormalizer.homeURL else { return false }
        if let folderID, bookmarkFolder(withID: folderID) == nil { return false }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentSiblings = bookmarkIndex().bookmarksByParent[folderID] ?? []
        let newItem = BookmarkItem(
            title: cleanTitle.isEmpty ? coerced : cleanTitle,
            urlString: coerced,
            folderID: folderID,
            sortOrder: nil
        )
        var updated = bookmarks
        updated.append(newItem)
        // Preserve pure-legacy nil root orders until an explicit rank exists in this sibling group.
        if folderID != nil || currentSiblings.contains(where: { $0.sortOrder != nil }) {
            let orderedIDs = currentSiblings.map(\.id) + [newItem.id]
            Self.assignSequentialRanks(orderedIDs, into: &updated)
        }
        bookmarks = updated
        return true
    }

    @discardableResult
    func updateBookmark(_ item: BookmarkItem, title: String, urlString: String) -> Bool {
        guard let idx = bookmarks.firstIndex(where: { $0.id == item.id }) else { return false }
        let coerced = URLNormalizer.coerceInputToURL(urlString, engine: searchEngine)
        guard coerced.lowercased() != URLNormalizer.homeURL else { return false }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if bookmarks[idx].title == cleanTitle && bookmarks[idx].urlString == coerced { return true }
        var updated = bookmarks
        updated[idx].title = cleanTitle
        updated[idx].urlString = coerced
        bookmarks = updated
        return true
    }

    func removeBookmark(_ id: UUID) {
        guard let target = bookmarks.first(where: { $0.id == id }) else { return }
        let tree = bookmarkIndex()
        let parentID = target.folderID.flatMap { tree.foldersByID[$0] != nil ? $0 : nil }
        let currentSiblings = tree.bookmarksByParent[parentID] ?? []
        let remaining = currentSiblings.filter { $0.id != id }
        let hasMixedOrder = remaining.contains(where: { $0.sortOrder != nil })
            && remaining.contains(where: { $0.sortOrder == nil })
        var updated = bookmarks
        updated.removeAll { $0.id == id }
        if hasMixedOrder {
            Self.assignSequentialRanks(remaining.map(\.id), into: &updated)
        }
        bookmarks = updated
    }

    @discardableResult
    func moveBookmark(_ bookmarkID: UUID, to folderID: UUID?) -> Bool {
        let tree = bookmarkIndex()
        guard let idx = bookmarks.firstIndex(where: { $0.id == bookmarkID }) else { return false }
        if let folderID, tree.foldersByID[folderID] == nil { return false }
        let oldFolderID = bookmarks[idx].folderID
        if oldFolderID == folderID { return true } // No-op: zero write
        // Compute destination visible order BEFORE mutating folderID, then assign bounded sequential ranks.
        let destIDs = (tree.bookmarksByParent[folderID] ?? []).map(\.id).filter { $0 != bookmarkID } + [bookmarkID]
        let sourceIDs = (tree.bookmarksByParent[oldFolderID] ?? []).map(\.id).filter { $0 != bookmarkID }
        var updated = bookmarks
        updated[idx].folderID = folderID
        Self.assignSequentialRanks(destIDs, into: &updated)
        Self.assignSequentialRanks(sourceIDs, into: &updated)
        bookmarks = updated
        return true
    }

    @discardableResult
    func reorderBookmark(_ bookmarkID: UUID, by offset: Int) -> Bool {
        guard offset != 0, let current = bookmarks.first(where: { $0.id == bookmarkID }) else { return false }
        var siblingIDs = (bookmarkIndex().bookmarksByParent[current.folderID] ?? []).map(\.id)
        guard let fromIdx = siblingIDs.firstIndex(of: bookmarkID) else { return false }
        let (toIdx, overflow) = fromIdx.addingReportingOverflow(offset)
        guard !overflow, toIdx >= 0, toIdx < siblingIDs.count else { return false }
        siblingIDs.swapAt(fromIdx, toIdx)
        var updated = bookmarks
        Self.assignSequentialRanks(siblingIDs, into: &updated)
        if updated != bookmarks { bookmarks = updated }
        return true
    }

    @discardableResult
    func addBookmarkFolder(name: String, parentID: UUID? = nil) -> BookmarkFolder? {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return nil }
        let tree = bookmarkIndex()
        if let parentID, tree.foldersByID[parentID] == nil { return nil }
        let currentSiblingIDs = (tree.childFoldersByParent[parentID] ?? []).map(\.id)
        let folder = BookmarkFolder(name: cleanName, parentID: parentID, sortOrder: nil)
        var updated = bookmarkFolders
        updated.append(folder)
        Self.assignSequentialRanks(currentSiblingIDs + [folder.id], into: &updated)
        bookmarkFolders = updated
        return updated.last
    }

    @discardableResult
    func renameBookmarkFolder(_ folderID: UUID, to name: String) -> Bool {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, let idx = bookmarkFolders.firstIndex(where: { $0.id == folderID }) else { return false }
        if bookmarkFolders[idx].name == cleanName { return true } // No-op: zero write
        var updated = bookmarkFolders
        updated[idx].name = cleanName
        bookmarkFolders = updated
        return true
    }

    @discardableResult
    func moveBookmarkFolder(_ folderID: UUID, to newParentID: UUID?) -> Bool {
        let tree = bookmarkIndex()
        guard let idx = bookmarkFolders.firstIndex(where: { $0.id == folderID }) else { return false }
        if let newParentID {
            guard newParentID != folderID,
                  tree.foldersByID[newParentID] != nil,
                  !isBookmarkFolder(newParentID, descendantOf: folderID) else { return false }
        }
        let oldParentID = bookmarkFolders[idx].parentID
        if oldParentID == newParentID { return true } // No-op: zero write
        let destIDs = (tree.childFoldersByParent[newParentID] ?? []).map(\.id).filter { $0 != folderID } + [folderID]
        let sourceIDs = (tree.childFoldersByParent[oldParentID] ?? []).map(\.id).filter { $0 != folderID }
        var updated = bookmarkFolders
        updated[idx].parentID = newParentID
        Self.assignSequentialRanks(destIDs, into: &updated)
        Self.assignSequentialRanks(sourceIDs, into: &updated)
        bookmarkFolders = updated
        return true
    }

    @discardableResult
    func reorderBookmarkFolder(_ folderID: UUID, by offset: Int) -> Bool {
        guard offset != 0, let current = bookmarkFolder(withID: folderID) else { return false }
        var siblingIDs = (bookmarkIndex().childFoldersByParent[current.parentID] ?? []).map(\.id)
        guard let fromIdx = siblingIDs.firstIndex(of: folderID) else { return false }
        let (toIdx, overflow) = fromIdx.addingReportingOverflow(offset)
        guard !overflow, toIdx >= 0, toIdx < siblingIDs.count else { return false }
        siblingIDs.swapAt(fromIdx, toIdx)
        var updated = bookmarkFolders
        Self.assignSequentialRanks(siblingIDs, into: &updated)
        if updated != bookmarkFolders { bookmarkFolders = updated }
        return true
    }

    /// Safe non-cascading delete: empty folders delete immediately; non-empty folders MUST
    /// reparent direct child folders & bookmarks in their ACTUAL VISIBLE ORDER to root (nil)
    /// or a valid non-descendant folder with bounded sequential ranks.
    @discardableResult
    func deleteBookmarkFolder(_ folderID: UUID, moveContentsTo destinationID: UUID?) -> Bool {
        let tree = bookmarkIndex()
        guard tree.foldersByID[folderID] != nil else { return false }
        let movingFolderIDs = (tree.childFoldersByParent[folderID] ?? []).map(\.id)
        let movingBookmarkIDs = (tree.bookmarksByParent[folderID] ?? []).map(\.id)
        let isEmpty = movingFolderIDs.isEmpty && movingBookmarkIDs.isEmpty
        if !isEmpty, let destinationID {
            guard destinationID != folderID,
                  tree.foldersByID[destinationID] != nil,
                  !isBookmarkFolder(destinationID, descendantOf: folderID) else { return false }
        }
        var updatedFolders = bookmarkFolders
        var updatedBookmarks = bookmarks
        if !isEmpty {
            let destFolderIDs = (tree.childFoldersByParent[destinationID] ?? []).map(\.id).filter { $0 != folderID }
                + movingFolderIDs
            let destBookmarkIDs = (tree.bookmarksByParent[destinationID] ?? []).map(\.id)
                + movingBookmarkIDs
            let movingFolderSet = Set(movingFolderIDs)
            for idx in updatedFolders.indices where movingFolderSet.contains(updatedFolders[idx].id) {
                updatedFolders[idx].parentID = destinationID
            }
            Self.assignSequentialRanks(destFolderIDs, into: &updatedFolders)
            let movingBookmarkSet = Set(movingBookmarkIDs)
            for idx in updatedBookmarks.indices where movingBookmarkSet.contains(updatedBookmarks[idx].id) {
                updatedBookmarks[idx].folderID = destinationID
            }
            Self.assignSequentialRanks(destBookmarkIDs, into: &updatedBookmarks)
        }
        let oldParentID = tree.foldersByID[folderID]?.parentID
        let remainingSourceFolders = (tree.childFoldersByParent[oldParentID] ?? []).filter { $0.id != folderID }
        let sourceHasMixedOrder = remainingSourceFolders.contains(where: { $0.sortOrder != nil })
            && remainingSourceFolders.contains(where: { $0.sortOrder == nil })
        updatedFolders.removeAll { $0.id == folderID }
        if sourceHasMixedOrder && (isEmpty || destinationID != oldParentID) {
            Self.assignSequentialRanks(remainingSourceFolders.map(\.id), into: &updatedFolders)
        }
        bookmarkFolders = updatedFolders
        bookmarks = updatedBookmarks
        return true
    }

    struct CleanupPlan {
        let exactOnly: Bool
        let replacements: [UUID: UUID]
        fileprivate let metadata: [UUID: BrowserTab]
        fileprivate let pages: [UUID: ExactResourceURL]
        fileprivate let parents: [UUID: UUID]
        var count: Int { replacements.count }

        func agrees(with other: Self) -> Bool {
            exactOnly == other.exactOnly && replacements == other.replacements &&
                pages == other.pages && parents == other.parents && metadata == other.metadata
        }
    }

    func cleanupPlan(exactOnly: Bool, liveTabIDs: Set<UUID> = [], activePiPTabID: UUID? = nil) -> CleanupPlan {
        var loserToWinner: [UUID: UUID] = [:]
        var winnerMetadata: [UUID: BrowserTab] = [:]

        for ids in urlIndex.eligibleByKey.values where ids.count > 1 {
            let sorted = ids.compactMap(tab(withID:)).sorted {
                isHigherPriority($0, than: $1, liveTabIDs: liveTabIDs, activePiPTabID: activePiPTabID)
            }
            guard let winner = sorted.first else { continue }
            var winnerByExact = [winner.exactResourceURL: winner]
            for loser in sorted.dropFirst() {
                let url = loser.exactResourceURL
                if winnerByExact[url] == nil, exactOnly || metadata(for: url)?.isEmpty == false {
                    // Preserve an annotated exact identity even if its navigation key collides.
                    winnerByExact[url] = loser
                    continue
                }
                let survivor = winnerByExact[url] ?? winner
                loserToWinner[loser.id] = survivor.id
                var kept = winnerMetadata[survivor.id] ?? survivor
                if kept.groupTag?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                    kept.groupTag = loser.groupTag
                    winnerMetadata[survivor.id] = kept
                }
            }
        }

        let involved = Set(loserToWinner.keys).union(loserToWinner.values)
        var pages = [UUID: ExactResourceURL]()
        var parents = [UUID: UUID]()
        for id in involved {
            pages[id] = urlIndex.entries[id]?.exact
            parents[id] = tab(withID: id)?.groupRootID
            for child in childrenByRoot[id] ?? [] { parents[child] = id }
        }
        return CleanupPlan(exactOnly: exactOnly, replacements: loserToWinner, metadata: winnerMetadata,
                           pages: pages, parents: parents)
    }

    @discardableResult
    func removeDuplicateTabs(liveTabIDs: Set<UUID> = [], activePiPTabID: UUID? = nil,
                             approved: CleanupPlan? = nil) -> Int {
        let metric = diagnostics.begin()
        defer { diagnostics.end(.tabDedup, metric) }
        if approved != nil && !pendingTabCloses.isEmpty { return 0 }
        commitPendingTabCloses()
        guard positions.count == tabs.count else { return 0 }
        let plan = cleanupPlan(exactOnly: approved?.exactOnly ?? false,
                               liveTabIDs: liveTabIDs, activePiPTabID: activePiPTabID)
        if let approved, !approved.agrees(with: plan) { return 0 }
        let loserToWinner = plan.replacements
        let winnerMetadata = plan.metadata
        guard !loserToWinner.isEmpty else { return 0 }

        let survivors = tabs.filter { loserToWinner[$0.id] == nil }
        let survivorIDs = Set(survivors.map(\.id))
        guard survivorIDs.count == survivors.count else { return 0 }

        // Map old parent IDs to surviving tabs before resolving any root.
        let parentByID = Dictionary(uniqueKeysWithValues: survivors.compactMap { tab in
            tab.groupRootID.map { (tab.id, loserToWinner[$0] ?? $0) }
        })
        let survivorByID = Dictionary(uniqueKeysWithValues: survivors.map { ($0.id, $0) })
        var rootByID: [UUID: UUID] = [:]

        for tab in survivors where rootByID[tab.id] == nil {
            var path: [UUID] = []
            var position: [UUID: Int] = [:]
            var cursor = tab.id
            let root: UUID
            while true {
                if let resolved = rootByID[cursor] {
                    root = resolved
                    break
                }
                if let cycleStart = position[cursor] {
                    // Give every member of the cycle the same root, using the existing priority.
                    root = path[cycleStart...].compactMap { survivorByID[$0] }.min {
                        isHigherPriority($0, than: $1,
                                         liveTabIDs: liveTabIDs, activePiPTabID: activePiPTabID)
                    }?.id ?? cursor
                    break
                }
                position[cursor] = path.count
                path.append(cursor)
                guard let next = parentByID[cursor], survivorIDs.contains(next) else {
                    root = cursor
                    break
                }
                cursor = next
            }
            for id in path { rootByID[id] = root }
        }

        let kept = survivors.map { tab in
            var tab = winnerMetadata[tab.id] ?? tab
            let root = rootByID[tab.id]
            if root == tab.id {
                if tab.groupRootID != nil { tab.wasAdopted = nil }
                tab.groupRootID = nil
            } else {
                tab.groupRootID = root
            }
            return tab
        }
        guard Self.validTabGraph(kept) else { return 0 }

        let nextActive = activeTabID.map { loserToWinner[$0] ?? $0 }
        let closed = tabs.map(\.id).filter { loserToWinner[$0] != nil }
        newChildIDs.subtract(loserToWinner.keys)
        let selection = nextActive.flatMap { survivorIDs.contains($0) ? $0 : kept.first?.id }
        // Dedup transfers the session lease for a departed page, without
        // copying that page's metadata to the surviving tab's current URL.
        for url in Array(resourceMetadata.keys) {
            guard let owners = resourceMetadata[url]?.retainedBy else { continue }
            for id in owners {
                guard let winner = loserToWinner[id] else { continue }
                resourceMetadata[url]?.retainedBy.remove(id)
                if urlIndex.entries[winner]?.exact != url {
                    resourceMetadata[url]?.retainedBy.insert(winner)
                }
            }
        }
        for id in closed { metadataEpochs[id] = nil }
        replaceTabs(kept, selecting: selection)
        for id in closed { onTabClosed?(id) }
        return closed.count
    }

    static func importCandidateLines(in text: String) -> some Sequence<String> {
        text.components(separatedBy: .newlines).lazy.compactMap { rawLine in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("http://") || line.hasPrefix("https://") else { return nil }
            return line
        }
    }

    func importURLsFromText(_ text: String) -> Int {
        commitPendingTabCloses()
        let checkedKeys = Set(checkedEntries.map { $0.normalizedURL })
        var added: [BrowserTab] = []
        var seenBatch = Set<String>()

        for line in Self.importCandidateLines(in: text) {
            let key = NavigationKey(line)
            // Chế độ dọn khi nhập: luôn giữ nguyên bản cũ nhất đã có (bất kể trong hệ thống hay tab lẻ)
            if !URLNormalizer.isDedupExempt(line) &&
                (urlIndex.byKey[key] != nil || checkedKeys.contains(key.value) || seenBatch.contains(key.value)) { continue }
            seenBatch.insert(key.value)
            let coerced = URLNormalizer.coerceInputToURL(line, engine: searchEngine)
            added.append(BrowserTab(urlString: coerced, title: coerced))
        }
        guard !added.isEmpty else { return 0 }
        let projected = added.map { projectMetadata($0, for: $0.exactResourceURL) }
        replaceTabs(tabs + projected, selecting: activeTabID ?? tabs.first?.id ?? added.first?.id)
        return added.count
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
        guard !dataRestartRequired, !isLoadingState, !recoveryRequired else { return }
        clearNeedsVaultRecovery = vaultBusy || !vaultReservations.isEmpty
        if clearNeedsVaultRecovery {
            diagnostics.count(.dataClearBlocked)
            return
        }
        if !pendingResourceSaves.isEmpty {
            flushSaveState()
            guard !saveFailed else {
                clearBackupFailed = true
                return
            }
        }
        let beforeClear = snapshot()
        do {
            try saveQueue.sync {
                try Self.validate(beforeClear)
                guard try readIfPresent(stateURL) == lastValidData else { throw StateError.changed }
                let data = try JSONEncoder().encode(beforeClear)
                try data.write(to: stateURL.appendingPathExtension("before-clear"), options: .atomic)
            }
            clearBackupFailed = false
        } catch {
            clearBackupFailed = true
            return
        }
        for tab in tabs { onTabClosed?(tab.id) }
        pendingTabCloses.removeAll()
        pendingDeletedIDs.removeAll()
        endReading()
        newChildIDs.removeAll()
        clearUndoFeedback()
        restoredPage = nil
        vaultOpening = nil
        checkedEntries.removeAll()
        clearClosedHistory()
        pendingMediaURLs.removeAll()
        let fresh = BrowserTab(urlString: URLNormalizer.homeURL, title: "Trang chủ")
        resourceMetadata.removeAll()
        metadataEpochs.removeAll()
        replaceTabs([fresh], selecting: fresh.id)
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
        var bookmarkFolders: [BookmarkFolder]?
        var showMediaFloatingButton: Bool?
        var customGroups: [String]?
        var tagCatalog: [TabTag]?
        var tabMetadataVersion: Int?
        var sessionResourceMetadata: [SessionResourceMetadata]? = nil
        var savedResources: [SavedResource]? = nil
        var vaultAssets: [VaultAsset]? = nil
        var media: [VaultMedia]? = nil
        var vaultReservations: [VaultReservation]? = nil
        var showTabMetadataIndicators: Bool?
        var trackClosedHistory: Bool?
        var closeTabJumpMode: CloseTabJumpMode?
        var autoPiPOnFullscreen: Bool?
        var pipSpeed2x: Bool?
        var networkOverlayMode: NetworkOverlayMode?
        var showBlockDomainMenu: Bool?
        var blockedAdDomains: [String]?
        var blockedMediaPatterns: [String]?
        var pendingTabCloses: [PendingTabClose]?
        var visitedHashes: [String: Date]?
        var blockCheckedContent: Bool?
        var readingRun: ReadingRun? = nil
        var cuts: [CutDraft]? = nil
    }

    private static func withoutMetadataProjections(_ tabs: [BrowserTab]) -> [BrowserTab] {
        var stripped = tabs
        for i in tabs.indices where tabs[i].tagIDs != nil || tabs[i].note != nil {
            stripped[i].tagIDs = nil
            stripped[i].note = nil
        }
        return stripped
    }

    private func snapshot() -> Snapshot {
        let vaultSchema = usesVaultSchema || pendingVault != nil
        let catalogSchema = vaultSchema || usesCatalogSchema || !pendingResourceSaves.isEmpty
        let reservations = vaultSchema ? vaultSnapshotReservations() : []
        let retainedURLs = Set(reservations.map(\.source))
        let extendedSession = catalogSchema || resourceMetadata.values.contains { record in
            record.retainedBy.contains { positions[$0] != nil } ||
                (!record.value.alternateNotes.isEmpty && urlIndex.byExact[record.url] != nil)
        }
        let records: [SessionResourceMetadata] = extendedSession
            ? resourceMetadata.values.compactMap { record in
                guard !promotionPending(at: record.url) else { return nil }
                var record = record
                record.retainedBy = record.retainedBy.filter { positions[$0] != nil }
                return !record.retainedBy.isEmpty || urlIndex.byExact[record.url] != nil || retainedURLs.contains(record.url) ? record : nil
            }.sorted { $0.url.rawValue.utf8.lexicographicallyPrecedes($1.url.rawValue.utf8) }
            : []
        var catalog: [SavedResource]?
        if catalogSchema {
            if let edit { catalog = edit.ordered }
            else if pendingResourceSaves.isEmpty, pendingVault?.mutation.promotion == nil, let sortedCatalog {
                catalog = sortedCatalog
            } else {
                var values = Array(savedResources.values) + pendingResourceSaves.values.map(\.candidate)
                if let promotion = pendingVault?.mutation.promotion { values.append(promotion) }
                values.sort { $0.url.rawValue.utf8.lexicographicallyPrecedes($1.url.rawValue.utf8) }
                if values.count == savedResources.count { sortedCatalog = values }
                catalog = values
            }
        }
        let modern = usesMediaSchema || edit != nil
        return Snapshot(
            tabs: extendedSession ? Self.withoutMetadataProjections(tabs) : tabs,
            activeTabID: activeTabID,
            checkedEntries: checkedEntries,
            adBlockMode: adBlockMode,
            searchEngine: searchEngine,
            bookmarks: bookmarks,
            bookmarkFolders: bookmarkFolders.isEmpty ? nil : bookmarkFolders,
            showMediaFloatingButton: showMediaFloatingButton,
            customGroups: nil,
            tagCatalog: tagCatalog,
            tabMetadataVersion: modern ? 6 : vaultSchema ? Self.vaultSchemaVersion : (catalogSchema ? 3 : (extendedSession ? 2 : 1)),
            sessionResourceMetadata: records.isEmpty ? nil : records,
            savedResources: catalog,
            vaultAssets: vaultSchema ? vaultSnapshotAssets() : nil,
            media: modern ? (edit?.media ?? media) : nil,
            vaultReservations: vaultSchema ? reservations : nil,
            showTabMetadataIndicators: showTabMetadataIndicators,
            trackClosedHistory: trackClosedHistory,
            closeTabJumpMode: closeTabJumpMode,
            autoPiPOnFullscreen: autoPiPOnFullscreen,
            pipSpeed2x: pipSpeed2x,
            networkOverlayMode: networkOverlayMode,
            showBlockDomainMenu: showBlockDomainMenu,
            blockedAdDomains: blockedAdDomains,
            blockedMediaPatterns: blockedMediaPatterns,
            pendingTabCloses: pendingTabCloses.isEmpty ? nil : pendingTabCloses,
            visitedHashes: loadedEmbeddedHistory ? closedHistory : nil,
            blockCheckedContent: blockCheckedContent,
            readingRun: readingRun,
            cuts: drafts(for: edit?.media ?? media)
        )
    }

    private enum StateError: Error {
        case invalid, changed, invalidGraph, unsupportedMetadata, invalidCatalog, missingTag, duplicateMembership

        var diagnostic: Diagnostics.Event? {
            switch self {
            case .invalidGraph: return .organizerInvalidGraph
            case .unsupportedMetadata: return .metadataUnsupportedSchema
            case .invalidCatalog: return .metadataInvalidCatalog
            case .missingTag: return .metadataMissingTag
            case .duplicateMembership: return .metadataDuplicateMembership
            case .invalid, .changed: return nil
            }
        }
    }

    private static func validTabGraph(_ tabs: [BrowserTab]) -> Bool {
        let ids = Set(tabs.map(\.id))
        let roots = Set(tabs.lazy.filter { $0.groupRootID == nil }.map(\.id))
        return !ids.isEmpty && ids.count == tabs.count
            && tabs.allSatisfy { $0.groupRootID.map(roots.contains) ?? true }
    }

    private static func validate(_ snap: Snapshot) throws {
        guard validTabGraph(snap.tabs) else { throw StateError.invalidGraph }
        guard snap.activeTabID.map({ id in snap.tabs.contains { $0.id == id } }) ?? true,
              Set(snap.checkedEntries.map(\.id)).count == snap.checkedEntries.count else {
            throw StateError.invalid
        }
        guard (snap.tabMetadataVersion == 6) == (snap.media != nil) else { throw StateError.unsupportedMetadata }
        if let version = snap.tabMetadataVersion {
            guard ((1...3).contains(version) || version == vaultSchemaVersion || version == 6), let catalog = snap.tagCatalog,
                  (version >= 3) == (snap.savedResources != nil),
                  (version >= vaultSchemaVersion) == (snap.vaultAssets != nil),
                  (version >= vaultSchemaVersion) == (snap.vaultReservations != nil),
                  version != 1 || snap.sessionResourceMetadata == nil,
                  version != 2 || snap.sessionResourceMetadata?.isEmpty == false else {
                throw StateError.unsupportedMetadata
            }
            let ids = Set(catalog.map(\.id))
            guard ids.count == catalog.count, snap.customGroups == nil else { throw StateError.invalidCatalog }
            func validateMembership(_ membership: [UUID]?) throws {
                guard let membership else { return }
                guard Set(membership).count == membership.count else { throw StateError.duplicateMembership }
                guard membership.allSatisfy(ids.contains) else { throw StateError.missingTag }
            }
            if version >= 2 {
                guard snap.tabs.allSatisfy({ $0.tagIDs == nil && $0.note == nil }) else {
                    throw StateError.invalid
                }
                var seen: Set<ExactResourceURL> = []
                var resourceIDs: Set<ResourceID> = []
                for resource in snap.savedResources ?? [] {
                    guard !resource.url.rawValue.isEmpty, seen.insert(resource.url).inserted,
                          resourceIDs.insert(resource.id).inserted else { throw StateError.invalid }
                    try validateMembership(resource.metadata.tagIDs)
                }
                var reservedIDs: Set<UUID> = []
                var reservedURLs: Set<ExactResourceURL> = []
                for reservation in snap.vaultReservations ?? [] {
                    guard reservedIDs.insert(reservation.id).inserted,
                          VaultCapture.validSource(reservation.source),
                          reservation.digest.count == VaultContainer.digestSize else { throw StateError.invalid }
                    reservedURLs.insert(reservation.source)
                }
                if let assets = snap.vaultAssets {
                    let urls = Dictionary(uniqueKeysWithValues: (snap.savedResources ?? []).map { ($0.id, $0.url) })
                    var assetIDs: Set<UUID> = []
                    for item in snap.media ?? [] {
                        guard item.valid, resourceIDs.contains(item.resourceID), !reservedIDs.contains(item.id),
                              assetIDs.insert(item.id).inserted else { throw StateError.invalid }
                    }
                    for asset in assets {
                        guard asset.capture.isValid, resourceIDs.contains(asset.resourceID),
                              version == 6 || urls[asset.resourceID] == asset.capture.source,
                              !reservedIDs.contains(asset.id), assetIDs.insert(asset.id).inserted else { throw StateError.invalid }

                    }
                }
                let records = snap.sessionResourceMetadata ?? []
                let tabIDs = records.isEmpty ? [] : Set(snap.tabs.map(\.id))
                let liveURLs = records.isEmpty ? [] : Set(snap.tabs.map(\.exactResourceURL))
                for record in records {
                    guard seen.insert(record.url).inserted, !record.value.isEmpty,
                          record.retainedBy.isSubset(of: tabIDs),
                          !record.retainedBy.isEmpty || liveURLs.contains(record.url) || reservedURLs.contains(record.url) else {
                        throw StateError.invalid
                    }
                    try validateMembership(record.value.tagIDs)
                }
            } else {
                for tab in snap.tabs { try validateMembership(tab.tagIDs) }
            }
        } else if snap.tagCatalog != nil || snap.sessionResourceMetadata != nil || snap.savedResources != nil || snap.vaultAssets != nil || snap.vaultReservations != nil ||
                    snap.tabs.contains(where: { $0.hasTags }) {
            throw StateError.unsupportedMetadata
        }
        if let bookmarks = snap.bookmarks, Set(bookmarks.map(\.id)).count != bookmarks.count {
            throw StateError.invalid
        }
    }

    private static func isValidJSONInt(_ value: Any) -> Bool {
        guard let num = value as? NSNumber,
              CFGetTypeID(num) != CFBooleanGetTypeID() else { return false }
        let objCType = String(cString: num.objCType)
        switch objCType {
        case "c", "i", "s", "l", "q":
            return true
        case "C", "I", "S", "L", "Q":
            return num.uint64Value <= UInt64(Int.max)
        case "f", "d":
            let d = num.doubleValue
            return d.isFinite && d.rounded() == d && d >= Double(Int.min) && d < 9223372036854775808.0
        default:
            return false
        }
    }

    private static func decode(_ data: Data) throws -> Snapshot {
        try decodeWithBookmarkRepair(data).snapshot
    }

    private static func decodeWithBookmarkRepair(_ data: Data) throws -> (snapshot: Snapshot, repairedBookmarkMetadata: Bool) {
        // First try strict decoding of the entire snapshot so clean files pay zero overhead.
        if let strict = try? JSONDecoder().decode(Snapshot.self, from: data) {
            try validate(strict)
            return (strict, false)
        }
        // Only when strict decode fails, attempt scoped salvage of NEW optional bookmark folder metadata
        // while keeping ALL existing fields, tabs, URLs, IDs, and graph validation strictly enforced.
        guard let rootObj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw StateError.invalid
        }
        var sanitized = rootObj
        var touchedNewMetadata = false
        if let rawValue = sanitized["bookmarkFolders"], !(rawValue is NSNull) {
            if let rawFolders = rawValue as? [Any] {
                var salvaged: [[String: Any]] = []
                salvaged.reserveCapacity(rawFolders.count)
                for entry in rawFolders {
                    guard var dict = entry as? [String: Any],
                          let idStr = dict["id"] as? String, UUID(uuidString: idStr) != nil,
                          let name = dict["name"] as? String,
                          !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        touchedNewMetadata = true
                        continue
                    }
                    if let rawPID = dict["parentID"], !(rawPID is NSNull) {
                        if let pidStr = rawPID as? String, UUID(uuidString: pidStr) != nil {
                            // valid UUID
                        } else {
                            dict.removeValue(forKey: "parentID")
                            touchedNewMetadata = true
                        }
                    }
                    if let rawOrd = dict["sortOrder"], !(rawOrd is NSNull) {
                        if !isValidJSONInt(rawOrd) {
                            dict.removeValue(forKey: "sortOrder")
                            touchedNewMetadata = true
                        }
                    }
                    if let json = try? JSONSerialization.data(withJSONObject: dict),
                       (try? JSONDecoder().decode(BookmarkFolder.self, from: json)) != nil {
                        salvaged.append(dict)
                    } else {
                        touchedNewMetadata = true
                    }
                }
                sanitized["bookmarkFolders"] = salvaged
            } else {
                sanitized.removeValue(forKey: "bookmarkFolders")
                touchedNewMetadata = true
            }
        }
        if var rawBookmarks = sanitized["bookmarks"] as? [[String: Any]] {
            var changed = false
            for idx in rawBookmarks.indices {
                if let rawFID = rawBookmarks[idx]["folderID"], !(rawFID is NSNull) {
                    if let str = rawFID as? String, UUID(uuidString: str) != nil {
                        // valid UUID string
                    } else {
                        rawBookmarks[idx].removeValue(forKey: "folderID")
                        changed = true
                    }
                }
                if let rawOrd = rawBookmarks[idx]["sortOrder"], !(rawOrd is NSNull) {
                    if !isValidJSONInt(rawOrd) {
                        rawBookmarks[idx].removeValue(forKey: "sortOrder")
                        changed = true
                    }
                }
            }
            if changed {
                sanitized["bookmarks"] = rawBookmarks
                touchedNewMetadata = true
            }
        }
        guard touchedNewMetadata else {
            throw StateError.invalid
        }
        let repairedData = try JSONSerialization.data(withJSONObject: sanitized)
        let snap = try JSONDecoder().decode(Snapshot.self, from: repairedData)
        try validate(snap)
        return (snap, true)
    }

    private func migrateTabMetadata(_ snapshot: inout Snapshot, original: Data) throws {
        let timing = diagnostics.begin(operation: true)
        diagnostics.point(.metadataMigrationBegin, in: timing)
        diagnostics.quantity(.metadataSchemaVersion, 1, in: timing)
        defer { diagnostics.end(.metadataMigration, timing) }
        do {
            try archiveBeforeTabMetadata(original)
        } catch {
            diagnostics.point(.metadataBackupFailure, in: timing)
            throw error
        }
        diagnostics.point(.metadataBackupSuccess, in: timing)

        // Compare UTF-8 bytes so even canonically equivalent legacy spellings
        // retain distinct identities. Keep whitespace-only legacy strings as-is.
        var catalog: [TabTag] = []
        var byName: [Data: UUID] = [:]
        func tagID(for name: String) -> UUID {
            let key = Data(name.utf8)
            if let id = byName[key] { return id }
            let id = UUID()
            byName[key] = id
            catalog.append(TabTag(id: id, name: name))
            return id
        }
        for name in snapshot.customGroups ?? [] { _ = tagID(for: name) }
        var memberships = 0
        var notes = 0
        for index in snapshot.tabs.indices {
            if snapshot.tabs[index].hasNote { notes += 1 }
            guard let name = snapshot.tabs[index].groupTag else { continue }
            snapshot.tabs[index].tagIDs = [tagID(for: name)]
            snapshot.tabs[index].groupTag = nil
            memberships += 1
        }
        snapshot.customGroups = nil
        snapshot.tabMetadataVersion = 1
        snapshot.tagCatalog = catalog
        try Self.validate(snapshot)
        diagnostics.quantity(.metadataMigrationTabs, UInt64(snapshot.tabs.count), in: timing)
        diagnostics.quantity(.metadataMigrationTags, UInt64(catalog.count), in: timing)
        diagnostics.quantity(.metadataMigrationMemberships, UInt64(memberships), in: timing)
        diagnostics.quantity(.metadataMigrationNotes, UInt64(notes), in: timing)
        diagnostics.point(.metadataMigrationValidated, in: timing)
    }

    private func archiveBeforeTabMetadata(_ original: Data, name: String = "MiniCC-before-tab-metadata") throws {
        let fm = FileManager.default
        let archive = documents.appendingPathComponent(name, isDirectory: true)
        let files = [(stateURL, Optional(original)), (closedHistoryURL, try readIfPresent(closedHistoryURL)),
                     (backupURL, try readIfPresent(backupURL))]
        func matches(_ directory: URL) throws -> Bool {
            try files.allSatisfy { url, data in
                try readIfPresent(directory.appendingPathComponent(url.lastPathComponent)) == data
            }
        }
        if fm.fileExists(atPath: archive.path), try matches(archive) { return }
        let destination = fm.fileExists(atPath: archive.path)
            ? archive.appendingPathExtension(UUID().uuidString) : archive
        let staging = documents.appendingPathComponent(".tab-metadata-backup-" + UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        for (url, data) in files {
            if let data { try data.write(to: staging.appendingPathComponent(url.lastPathComponent), options: .atomic) }
        }
        guard try matches(staging), try readIfPresent(stateURL) == original else { throw StateError.changed }
        try fm.moveItem(at: staging, to: destination)
    }

    private func archiveBeforeBookmarkRepair(_ original: Data) throws {
        let fm = FileManager.default
        let archive = documents.appendingPathComponent("MiniCC-before-bookmark-repair", isDirectory: true)
        let destination = fm.fileExists(atPath: archive.path)
            ? archive.appendingPathExtension(UUID().uuidString) : archive
        let staging = documents.appendingPathComponent(".bookmark-repair-backup-" + UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let stagedFile = staging.appendingPathComponent(stateURL.lastPathComponent)
        try original.write(to: stagedFile, options: .atomic)
        guard try readIfPresent(stagedFile) == original,
              try readIfPresent(stateURL) == original else { throw StateError.changed }
        try fm.moveItem(at: staging, to: destination)
    }

    private func readIfPresent(_ url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    private func markStateDirty(urgent: Bool = false) {
        guard !isLoadingState, !recoveryRequired else { return }
        dirtyRevision += 1
        diagnostics.count(.saveMutation)
        retryAvailable = true
        if urgent, urgentSaveDeadline == nil { urgentSaveDeadline = .now() + 0.15 }
        saveState()
    }

    func saveState() {
        guard !isLoadingState, !recoveryRequired, !savesSuspended, dirtyRevision > submittedRevision else { return }
        let now = DispatchTime.now()
        let limit = saveDeadline ?? now + 1.5
        saveDeadline = limit
        let deadline = min(now + 0.35, limit, urgentSaveDeadline ?? limit)
        cancelScheduledSave()
        let ticket = saveTicket
        let debounce = diagnostics.begin()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.saveTicket == ticket else { return }
            self.diagnostics.end(.saveDebounce, debounce)
            self.pendingSaveWork = nil
            self.enqueueSave()
        }
        pendingSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: deadline, execute: work)
    }

    private func cancelScheduledSave() {
        pendingSaveWork?.cancel()
        pendingSaveWork = nil
        saveTicket += 1
    }

    private func takeSave(_ operation: Diagnostics.Timing?) -> (Snapshot, UInt64, Bool)? {
        cancelScheduledSave()
        saveDeadline = nil
        urgentSaveDeadline = nil
        guard !dataRestartRequired, !isLoadingState, !recoveryRequired, dirtyRevision > acknowledgedRevision else { return nil }
        diagnostics.quantity(.saveBacklog, dirtyRevision - acknowledgedRevision)
        diagnostics.quantity(.saveCoalesced, dirtyRevision > submittedRevision ? dirtyRevision - submittedRevision - 1 : 0)
        submittedRevision = dirtyRevision
        diagnostics.quantity(.saveSubmittedRevision, submittedRevision, in: operation)
        let metric = diagnostics.begin(in: operation)
        defer { diagnostics.end(.saveSnapshot, metric) }
        let vaultAssetCommit: Bool
        switch pendingVault?.mutation {
        case .save, .delete, .edit: vaultAssetCommit = true
        case .reserve, nil: vaultAssetCommit = false
        }
        return (snapshot(), dirtyRevision, vaultAssetCommit)
    }

    private func enqueueSave() {
        guard !saveInFlight else { return }
        let operation = diagnostics.begin(operation: true)
        guard let (snap, revision, vaultAssetCommit) = takeSave(operation) else {
            completeBackgroundSaves()
            return
        }
        saveInFlight = true
        let queueWait = diagnostics.begin(in: operation)
        saveQueue.async { [self] in
            diagnostics.end(.saveQueueWait, queueWait)
            let saved = write(snap, revision: revision, operation: operation, vaultAssetCommit: vaultAssetCommit)
            let durable = persistedRevision
            DispatchQueue.main.async {
                self.saveInFlight = false
                self.finishSave(revision, saved: saved, durable: durable)
                if !self.pendingResourceSaves.isEmpty || self.pendingVault != nil { self.enqueueSave() }
                if !self.backgroundSaveCompletions.isEmpty {
                    if self.dirtyRevision > revision && self.dirtyRevision > self.acknowledgedRevision {
                        self.enqueueSave()
                    } else {
                        self.completeBackgroundSaves()
                    }
                }
                guard !self.savesSuspended, !self.saveInFlight else { return }
                if self.dirtyRevision > self.submittedRevision {
                    self.saveState()
                } else if self.saveFailed {
                    self.scheduleSaveRetry()
                }
            }
        }
    }

    private func scheduleSaveRetry() {
        guard retryAvailable, !savesSuspended, dirtyRevision > acknowledgedRevision else { return }
        retryAvailable = false
        cancelScheduledSave()
        let ticket = saveTicket
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.saveTicket == ticket else { return }
            self.pendingSaveWork = nil
            diagnostics.count(.saveRetry)
            self.enqueueSave()
        }
        pendingSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: work)
    }

    func resumeSaving() {
        guard savesSuspended, !dataRestartRequired else { return }
        savesSuspended = false
        retryAvailable = true
        if !saveInFlight, dirtyRevision > acknowledgedRevision { enqueueSave() }
    }

    func retrySave() {
        enqueueSave()
    }

    func completeBackgroundSaves() {
        let completions = backgroundSaveCompletions
        backgroundSaveCompletions.removeAll()
        completions.forEach { $0() }
    }

    func flushSaveState() {
        let timing = diagnostics.begin(operation: true)
        defer { diagnostics.end(.saveFlush, timing) }
        guard let (snap, revision, vaultAssetCommit) = takeSave(timing) else { return }
        let (saved, durable) = saveQueue.sync {
            let saved = write(snap, revision: revision, operation: timing, vaultAssetCommit: vaultAssetCommit)
            return (saved, persistedRevision)
        }
        finishSave(revision, saved: saved, durable: durable)
    }

    func finishTabClosesAndSave() {
        commitPendingTabCloses()
        enqueueSave()
    }

    func finishTabClosesAndSave(completion: @escaping () -> Void) {
        savesSuspended = true
        cancelScheduledSave()
        commitPendingTabCloses()
        let timing = diagnostics.begin()
        backgroundSaveCompletions.append { [diagnostics] in
            diagnostics.end(.saveBackground, timing)
            completion()
        }
        enqueueSave()
    }

    private static func catalogBackup(from previous: Data, version: Int = 3) throws -> Data {
        var backup = try decode(previous)
        if backup.tabMetadataVersion == 1 {
            let records = legacyResourceMetadata(backup.tabs)
            if !records.isEmpty {
                backup.sessionResourceMetadata = records.values.sorted {
                    $0.url.rawValue.utf8.lexicographicallyPrecedes($1.url.rawValue.utf8)
                }
            }
            backup.tabs = withoutMetadataProjections(backup.tabs)
        }
        backup.tabMetadataVersion = version
        if backup.savedResources == nil { backup.savedResources = [] }
        if version == vaultSchemaVersion {
            backup.vaultAssets = []
            backup.vaultReservations = []
        }
        try validate(backup)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(backup)
    }

    // Isolate the cold JSON fields. Both encoders produce nonempty objects with
    // disjoint keys. The durable file is still one ordinary Snapshot object.
    // Equality here must remain byte-exact for all user text (including URLs).
    private struct ColdFields: Encodable, Equatable {
        let savedResources: [SavedResource]
        let vaultAssets: [VaultAsset]
        let media: [VaultMedia]
    }
    private var encodedColdFields: (ColdFields, Data)? // saveQueue only

    // Writer-owned, bounded to the previous large snapshot. Align
    // blocks from the tail so prepending a child changes only the head.
    private var tabBlocks: [(tabs: [BrowserTab], bytes: Data)] = []

    private func encodeHot(_ snapshot: Snapshot, using encoder: JSONEncoder) throws -> Data {
        let tabs = snapshot.tabs
        guard tabs.count >= 512 else {
            tabBlocks.removeAll()
            return try encoder.encode(snapshot)
        }
        var shell = snapshot
        shell.tabs = []
        let bytes = try encoder.encode(shell)
        // Only splice a unique, unescaped, empty array emitted by our
        // compact encoder. Other formatting / ambiguous keys use Codable.
        let marker = Data("\"tabs\":[]".utf8)
        guard let slot = bytes.range(of: marker),
              bytes.range(of: marker, in: slot.upperBound..<bytes.endIndex) == nil else {
            return try encoder.encode(snapshot)
        }
        var next: [(tabs: [BrowserTab], bytes: Data)] = []
        for end in stride(from: tabs.count, to: 0, by: -128) {
            let part = tabs[max(0, end - 128)..<end]
            if next.count < tabBlocks.count {
                let old = tabBlocks[next.count]
                if part.elementsEqual(old.tabs, by: { a, b in
                    a == b && a.urlString.utf8.elementsEqual(b.urlString.utf8) &&
                    a.title.utf8.elementsEqual(b.title.utf8) &&
                    (a.groupTag ?? "").utf8.elementsEqual((b.groupTag ?? "").utf8) &&
                    (a.note ?? "").utf8.elementsEqual((b.note ?? "").utf8)
                }) {
                    next.append(old)
                    continue
                }
            }
            let block = Array(part)
            let encoded = try encoder.encode(block)
            guard encoded.first == 91, encoded.last == 93 else { throw StateError.invalid }
            next.append((block, encoded))
        }
        tabBlocks = next
        var result = Data()
        result.reserveCapacity(bytes.count + next.reduce(0) { $0 + $1.bytes.count })
        let split = slot.upperBound - 1
        result.append(bytes[..<split])
        for (index, block) in next.reversed().enumerated() {
            if index != 0 { result.append(44) }
            result.append(block.bytes.dropFirst().dropLast())
        }
        result.append(bytes[split...])
        return result
    }

    private func encodeForWrite(_ snapshot: Snapshot, using encoder: JSONEncoder) throws -> Data {
        guard snapshot.tabMetadataVersion == 6, let resources = snapshot.savedResources,
              let grids = snapshot.vaultAssets, let media = snapshot.media else {
            return try encodeHot(snapshot, using: encoder)
        }
        let fields = ColdFields(savedResources: resources, vaultAssets: grids, media: media)
        let cold: Data
        if let (previous, bytes) = encodedColdFields, previous == fields { cold = bytes }
        else {
            cold = try encoder.encode(fields)
            encodedColdFields = (fields, cold)
        }
        var hot = snapshot
        hot.savedResources = nil
        hot.vaultAssets = nil
        hot.media = nil
        var data = try encodeHot(hot, using: encoder)
        guard data.last == 125, cold.first == 123 else { throw StateError.invalid }
        data.removeLast()
        data.append(44)
        data.append(cold.dropFirst())
        return data
    }

    private func write(_ snap: Snapshot, revision: UInt64, operation: Diagnostics.Timing?, rotateBackup: Bool = true, vaultAssetCommit: Bool = false) -> Bool {
        guard revision > persistedRevision else { return true }
        do {
            let validation = diagnostics.begin(in: operation)
            do {
                defer { diagnostics.end(.saveValidation, validation) }
                try Self.validate(snap)
            }
            beforeSnapshotEncoding?()
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let timing = diagnostics.begin(in: operation)
            let data: Data
            do {
                defer { diagnostics.end(.saveEncode, timing) }
                if vaultAssetCommit { try beforeVaultEncoding?() }
                data = try encodeForWrite(snap, using: encoder)
            }
            let writeTiming = diagnostics.begin(in: operation)
            defer { diagnostics.end(.saveWrite, writeTiming) }
            // Refuse to rotate a file changed outside this writer, including after launch.
            guard try readIfPresent(stateURL) == lastValidData else { throw StateError.changed }
            if data != lastValidData {
                if snap.tabMetadataVersion == 2, lastValidMetadataVersion != 2, let previous = lastValidData {
                    try archiveBeforeTabMetadata(previous, name: "MiniCC-before-resource-metadata")
                }
                if snap.tabMetadataVersion == 6, lastValidMetadataVersion != 6 {
                    guard let original = lastValidData else { throw StateError.changed }
                    try archiveBeforeTabMetadata(original, name: "MiniCC-before-media-v6")
                }
                let enteringCatalog = snap.tabMetadataVersion == 3 && lastValidMetadataVersion != 3
                let enteringVault = snap.tabMetadataVersion == Self.vaultSchemaVersion && lastValidMetadataVersion != Self.vaultSchemaVersion
                if enteringVault, lastValidData == nil { throw StateError.changed }
                if rotateBackup {
                    if let previous = lastValidData {
                        if enteringCatalog || enteringVault {
                            let archive = enteringVault ? "MiniCC-before-native-vault" : "MiniCC-before-sparse-resource-catalog"
                            // Seal the ordinary recovery path before replacing the primary.
                            // On retry the sealed preimage and its archive already exist.
                            let protectedBackup = try Self.catalogBackup(from: previous, version: enteringVault ? Self.vaultSchemaVersion : 3)
                            let sealedBackup = enteringVault ? try readIfPresent(backupURL) : nil
                            if sealedBackup != protectedBackup {
                                try archiveBeforeTabMetadata(previous, name: archive)
                                try protectedBackup.write(to: backupURL, options: .atomic)
                            }
                        } else {
                            try previous.write(to: backupURL, options: .atomic)
                        }
                    } else if try readIfPresent(backupURL) != nil {
                        throw StateError.changed
                    }
                }
                try data.write(to: stateURL, options: .atomic)
                lastValidMetadataVersion = snap.tabMetadataVersion
                lastValidData = data
            }
            persistedRevision = revision
            diagnostics.quantity(.savePersistedRevision, revision, in: operation)
            return true
        } catch {
            if let integrity = (error as? StateError)?.diagnostic {
                diagnostics.point(integrity, in: operation)
            }
            diagnostics.point(.saveFailure, in: operation)
            return false
        }
    }

    private func finishSave(_ revision: UInt64, saved: Bool, durable: UInt64) {
        // A synchronous flush can observe an earlier commit before its async
        // callback arrives, even if the flush itself fails.
        acknowledgedRevision = max(acknowledgedRevision, durable)
        settleResourceSaves(through: acknowledgedRevision, attempted: revision)
        settleVault(through: acknowledgedRevision, attempted: revision)
        guard revision == submittedRevision else { return }
        let failed = !saved && acknowledgedRevision < revision
        if saveFailed != failed { saveFailed = failed }
    }

    func retryLoad() {
        guard recoveryRequired, !dataRestartRequired, !dataActivating, let selectedGeneration,
              dataOperation == nil else { return }
        if selectedGeneration.pendingDigest != nil {
            activateRestoredData(selectedGeneration)
        } else {
            loadState()
        }
    }

    private func activateRestoredData(_ pending: DataGenerations.Selection) {
        dataActivating = true
        let generations = dataGenerations
        let beforeActivation = beforeGenerationActivation
        vaultQueue.async {
            let verified = Result {
                let stage = try generations.validateStage(pending, cancellation: DataOperationCancellation(), decode: Self.backupCatalog)
                beforeActivation?()
                try stage.assetChecks.forEach { try $0.verify() }
                return stage
            }
            DispatchQueue.main.async {
                defer { self.dataActivating = false }
                do {
                    let stage = try verified.get()
                    let live = DataGenerations.Selection(id: pending.id, pendingDigest: nil)
                    try generations.switchSelection(to: live, replacing: pending, checks: stage.checks)
                    self.selectedGeneration = live
                    self.loadState(verifiedPrimary: stage.state)
                } catch {
                    self.recoveryRequired = true
                    self.recordDataFailure(error)
                }
            }
        }
    }

    private func loadState(verifiedPrimary: Data? = nil) {
        listMutationDepth += 1
        defer { finishTabListUpdate() }
        let timing = diagnostics.begin(operation: true)
        defer { diagnostics.end(.stateRestore, timing) }
        guard let selectedGeneration, selectedGeneration.pendingDigest == nil else {
            recoveryRequired = true
            return
        }
        do {
            var legacySource: Data?
            if let data = try verifiedPrimary ?? readIfPresent(stateURL) {
                var (loaded, decodedWithRepair) = try Self.decodeWithBookmarkRepair(data)
                lastValidMetadataVersion = loaded.tabMetadataVersion
                let rawFoldersCount = loaded.bookmarkFolders?.count ?? 0
                let (cleanFolders, cleanBookmarks) = Self.sanitizeBookmarkTree(
                    folders: loaded.bookmarkFolders ?? [],
                    bookmarks: loaded.bookmarks ?? Self.defaultBookmarks
                )
                let bookmarkRepaired = decodedWithRepair
                    || cleanFolders.count != rawFoldersCount
                    || (loaded.bookmarkFolders != nil && cleanFolders != loaded.bookmarkFolders!)
                    || (loaded.bookmarks != nil && cleanBookmarks != loaded.bookmarks!)
                if bookmarkRepaired {
                    try archiveBeforeBookmarkRepair(data)
                    lastValidData = data
                    loaded.bookmarkFolders = cleanFolders.isEmpty ? nil : cleanFolders
                    loaded.bookmarks = cleanBookmarks
                    if loaded.tabMetadataVersion != nil {
                        let revision = dirtyRevision + 1
                        let saved = saveQueue.sync {
                            write(loaded, revision: revision, operation: timing, rotateBackup: false)
                        }
                        guard saved else { throw StateError.changed }
                        dirtyRevision = revision
                        submittedRevision = revision
                        acknowledgedRevision = revision
                    }
                } else {
                    lastValidData = data
                }
                if loaded.tabMetadataVersion == nil {
                    legacySource = data
                    try migrateTabMetadata(&loaded, original: data)
                    // Commit before presenting generated IDs. After an interrupted
                    // write the primary is either intact legacy or fully migrated.
                    let revision = dirtyRevision + 1
                    let migrated = saveQueue.sync {
                        write(loaded, revision: revision, operation: timing, rotateBackup: false)
                    }
                    guard migrated else {
                        diagnostics.count(.dataMigrationFailed)
                        throw StateError.changed
                    }
                    diagnostics.count(.dataMigrationCompleted)
                    dirtyRevision = revision
                    submittedRevision = revision
                    acknowledgedRevision = revision
                }
                apply(loaded)
            } else {
                guard documents == dataGenerations.base, try readIfPresent(backupURL) == nil, !recoveryRequired, !vaultRootPresent() else {
                    throw StateError.invalid
                }
                bookmarks = Self.defaultBookmarks
                let first = BrowserTab(urlString: URLNormalizer.homeURL, title: "Trang chủ")
                replaceTabs([first])
                activeTabID = first.id
            }
            let migratedHistory = migrateClosedHistoryIfNeeded(legacySource: legacySource)
            basecoreBookmarkName = resolveBasecoreFolderURL()?.lastPathComponent
            isLoadingState = false
            recoveryRequired = false
            unsupportedStateFormat = false
            backupTabCount = nil
            recoveryBackup = nil
            if lastValidData == nil || migratedHistory ||
                (lastValidMetadataVersion == 1 && resourceMetadata.values.contains { !$0.value.alternateNotes.isEmpty }) {
                markStateDirty()
            }
            if !pendingTabCloses.isEmpty { finishTabClosesAndFlush() }
        } catch {
            if let integrity = (error as? StateError)?.diagnostic {
                diagnostics.point(integrity, in: timing)
            }
            diagnostics.point(.metadataRecoveryRequired, in: timing)
            recoveryRequired = true
            if case StateError.unsupportedMetadata = error { unsupportedStateFormat = true }
            recoveryBackup = unsupportedStateFormat ? nil : try? Data(contentsOf: backupURL)
            backupTabCount = recoveryBackup.flatMap { data in
                guard let backup = try? Self.decode(data), !vaultFallbackBlocked(backup) else { return nil }
                return backup.tabs.count
            }
        }
    }

    @Published private(set) var restoreFailed = false

    func restoreBackup() {
        guard !dataRestartRequired, dataOperation == nil, !unsupportedStateFormat, recoveryRequired, let backup = recoveryBackup else { return }
        do {
            let snapshot = try Self.decode(backup)
            guard !vaultFallbackBlocked(snapshot), try Data(contentsOf: backupURL) == backup else { throw StateError.changed }
            let original = try readIfPresent(stateURL)
            if let current = original {
                if (try? Self.decode(current)) != nil {
                    loadState()
                    return
                }
                let archive = stateURL.appendingPathExtension("damaged-" + UUID().uuidString)
                try current.write(to: archive, options: .withoutOverwriting)
                guard try Data(contentsOf: archive) == current else { throw StateError.changed }
            }
            guard try readIfPresent(stateURL) == original else { throw StateError.changed }
            try backup.write(to: stateURL, options: .atomic)
            loadState()
            restoreFailed = recoveryRequired
            if !recoveryRequired { diagnostics.count(.metadataRecoveryRestored) }
        } catch {
            restoreFailed = true
        }
    }

    private func apply(_ snap: Snapshot) {
        tagCatalog = snap.tagCatalog ?? []
        usesCatalogSchema = (snap.tabMetadataVersion ?? 0) >= 3
        usesMediaSchema = snap.tabMetadataVersion == 6
        missingVaultFiles.removeAll()
        media = snap.media ?? []
        cutDrafts.removeAll()
        if let cuts = snap.cuts {
            let byID = Dictionary(cuts.map { ($0.mediaID, $0) }, uniquingKeysWith: { first, _ in first })
            for item in media {
                if let draft = byID[item.id], draft.restore(for: item) != nil { cutDrafts[item.id] = draft }
            }
        }
        usesVaultSchema = usesMediaSchema || snap.tabMetadataVersion == Self.vaultSchemaVersion
        vaultReservations = Dictionary(uniqueKeysWithValues: (snap.vaultReservations ?? []).map { ($0.id, $0) })
        vaultSnapshotCache = snap.vaultAssets ?? []
        vaultAssets = Dictionary(uniqueKeysWithValues: vaultSnapshotCache.map { ($0.id, $0) })
        savedResources = Dictionary(uniqueKeysWithValues: (snap.savedResources ?? []).map { ($0.url, $0) })
        if (snap.tabMetadataVersion ?? 0) >= 2 {
            resourceMetadata = Dictionary(uniqueKeysWithValues: (snap.sessionResourceMetadata ?? []).map { ($0.url, $0) })
        } else {
            resourceMetadata = Self.legacyResourceMetadata(snap.tabs)
        }
        metadataEpochs.removeAll()
        replaceTabs(projectedMetadata(in: snap.tabs), urlDelta: nil)
        pendingTabCloses = snap.pendingTabCloses ?? []
        refreshPendingCloseProjection()
        activeTabID = snap.activeTabID ?? snap.tabs.first?.id
        checkedEntries = snap.checkedEntries
        closedHistory = snap.visitedHashes ?? [:]
        loadedEmbeddedHistory = snap.visitedHashes != nil
        closedHistoryReadFailed = false
        blockCheckedContent = snap.blockCheckedContent ?? false
        if let run = snap.readingRun {
            readingRun = run.reconciled(with: Set(tabs.lazy.filter { !$0.isHome }.map(\.id)))
        } else { readingRun = nil }
        adBlockMode = snap.adBlockMode
        searchEngine = snap.searchEngine ?? .google
        let (cleanFolders, cleanBookmarks) = Self.sanitizeBookmarkTree(
            folders: snap.bookmarkFolders ?? [],
            bookmarks: snap.bookmarks ?? Self.defaultBookmarks
        )
        bookmarkFolders = cleanFolders
        bookmarks = cleanBookmarks
        showMediaFloatingButton = snap.showMediaFloatingButton ?? false
        showTabMetadataIndicators = snap.showTabMetadataIndicators ?? true
        trackClosedHistory = snap.trackClosedHistory ?? false
        closeTabJumpMode = snap.closeTabJumpMode ?? .recent
        autoPiPOnFullscreen = snap.autoPiPOnFullscreen ?? false
        pipSpeed2x = snap.pipSpeed2x ?? false
        networkOverlayMode = snap.networkOverlayMode ?? .off
        showBlockDomainMenu = snap.showBlockDomainMenu ?? false
        blockedAdDomains = snap.blockedAdDomains ?? []
        blockedMediaPatterns = snap.blockedMediaPatterns ?? []
    }

    // MARK: - v0.2.16 Local Custom Blacklist (Domain & Media Path)

    /// Các dịch vụ rút gọn link phổ biến: nếu có path cụ thể thì chặn theo `host/path` thay vì chặn cả domain.
    static let genericShortenerDomains: Set<String> = [
        "bit.ly", "tinyurl.com", "t.co", "is.gd", "rebrand.ly",
        "cutt.ly", "rb.gy", "shorturl.at", "goo.gl", "ow.ly"
    ]

    static func normalizeAdDomain(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return "" }
        if !text.contains("://") {
            text = "https://" + text
        }
        var host: String
        var pathPart = ""
        if let url = URL(string: text), let h = url.host, !h.isEmpty {
            host = h.lowercased()
            let cleanedPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !cleanedPath.isEmpty {
                pathPart = cleanedPath.lowercased()
            }
        } else {
            host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let range = host.range(of: "://") {
                host = String(host[range.upperBound...])
            }
            host = host.split(separator: "?").first.map(String.init) ?? host
            let slashParts = host.split(separator: "/", maxSplits: 1).map(String.init)
            host = slashParts.first ?? host
            if slashParts.count > 1 {
                pathPart = slashParts[1].trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            }
            host = host.split(separator: ":").first.map(String.init) ?? host
        }
        if host.hasPrefix("www.") {
            host = String(host.dropFirst(4))
        }
        let parts = host.split(separator: ".")
        guard parts.count >= 2 else { return host }
        var base: String
        if parts.count >= 3 {
            let lastTwo = "\(parts[parts.count - 2]).\(parts[parts.count - 1])"
            let multiPartTLDs: Set<String> = ["com.vn", "net.vn", "org.vn", "edu.vn", "gov.vn", "co.uk", "com.au"]
            if multiPartTLDs.contains(lastTwo) {
                base = parts.suffix(3).joined(separator: ".")
            } else {
                base = parts.suffix(2).joined(separator: ".")
            }
        } else {
            base = parts.suffix(2).joined(separator: ".")
        }
        if genericShortenerDomains.contains(base) && !pathPart.isEmpty {
            return "\(base)/\(pathPart)"
        }
        return base
    }

    @discardableResult
    func addBlockedAdDomain(_ raw: String) -> String? {
        let normalized = Self.normalizeAdDomain(raw)
        guard !normalized.isEmpty, normalized.contains(".") else { return nil }
        if blockedAdDomains.contains(normalized) { return nil }
        blockedAdDomains.append(normalized)
        return normalized
    }

    func removeBlockedAdDomain(_ domain: String) {
        blockedAdDomains.removeAll { $0 == domain }
    }

    @discardableResult
    func addBlockedMediaPattern(_ raw: String) -> Bool {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        if blockedMediaPatterns.contains(normalized) { return false }
        blockedMediaPatterns.append(normalized)
        return true
    }

    func removeBlockedMediaPattern(_ pattern: String) {
        blockedMediaPatterns.removeAll { $0 == pattern }
    }

    func isBlockedMediaURL(_ urlString: String) -> Bool {
        guard !blockedMediaPatterns.isEmpty else { return false }
        let lower = urlString.lowercased()
        return blockedMediaPatterns.contains { !($0.isEmpty) && lower.contains($0) }
    }

    private var cosmeticCache: (domains: [String], media: [String], script: String)?

    func customCosmeticScript() -> String {
        if let cached = cosmeticCache, cached.domains == blockedAdDomains, cached.media == blockedMediaPatterns {
            return cached.script
        }
        let script = buildCustomCosmeticScript()
        cosmeticCache = (blockedAdDomains, blockedMediaPatterns, script)
        return script
    }

    /// Sinh JS cục bộ nhẹ để ẩn banner theo danh sách domain người dùng chặn và dừng/ẩn video banner khớp mẫu đường dẫn.
    func buildCustomCosmeticScript() -> String {
        let domData = (try? JSONEncoder().encode(blockedAdDomains)) ?? Data("[]".utf8)
        let domJSON = String(data: domData, encoding: .utf8) ?? "[]"
        let medData = (try? JSONEncoder().encode(blockedMediaPatterns)) ?? Data("[]".utf8)
        let medJSON = String(data: medData, encoding: .utf8) ?? "[]"
        return """
        (function() {
            var domains = \(domJSON);
            var patterns = \(medJSON);
            var styleId = 'minicc-custom-adblock';
            var existing = document.getElementById(styleId);
            if (!domains.length) {
                if (existing) existing.remove();
            } else {
                var css = domains.map(function(d) {
                    var safe = d.replace(/["\\\\]/g, '');
                    return 'a[href*="' + safe + '"] { display: none !important; }';
                }).join('\\n');
                if (!existing) {
                    existing = document.createElement('style');
                    existing.id = styleId;
                    var target = document.head || document.documentElement;
                    if (target) { target.appendChild(existing); }
                    else {
                        document.addEventListener('DOMContentLoaded', function() {
                            if (!document.getElementById(styleId)) {
                                (document.head || document.documentElement).appendChild(existing);
                            }
                        }, { once: true });
                    }
                }
                if (existing.textContent !== css) existing.textContent = css;
            }
            // One observer per document, replaced synchronously on rule edits.
            // Keep page styles intact, including changes made while hidden.
            window.__miniMediaStop?.();
            if (!patterns.length) return;
            const mark = 'data-minicc-blocked-video';
            const rule = document.createElement('style');
            rule.textContent = 'video[' + mark + '] {display:none!important}';
            function install() {
                if (!rule.isConnected && document.documentElement)
                    (document.head || document.documentElement).appendChild(rule);
            }
            const blocked = url => patterns.some(p => p && url.toLowerCase().includes(p.toLowerCase()));
            function check(v) {
                if (!v || v.localName !== 'video') return;
                const src = v.getAttribute('src') ? v.src : v.currentSrc;
                const hide = src ? blocked(src) : Array.from(v.querySelectorAll('source')).some(s => blocked(s.src));
                v.toggleAttribute(mark, hide);
                if (hide && !v.paused) { try { v.pause(); } catch (_) {} }
            }
            function visit(n) {
                if (n.nodeType !== 1) return;
                check(n.localName === 'source' ? n.parentElement : n);
                if (n.childElementCount) n.querySelectorAll('video').forEach(check);
            }
            const events = ['loadstart','loadedmetadata','playing','emptied'];
            const handle = e => check(e.target);
            const observer = new MutationObserver(records => {
                install();
                for (const r of records) {
                    check(r.target.localName === 'source' ? r.target.parentElement : r.target);
                    r.addedNodes.forEach(visit);
                }
            });
            install();
            document.querySelectorAll('video').forEach(check);
            observer.observe(document, {subtree:true, childList:true, attributes:true, attributeFilter:['src']});
            events.forEach(e => document.addEventListener(e, handle, true));
            window.__miniMediaStop = () => {
                observer.disconnect();
                events.forEach(e => document.removeEventListener(e, handle, true));
                rule.remove();
                document.querySelectorAll('video[' + mark + ']').forEach(v => v.removeAttribute(mark));
                delete window.__miniMediaStop;
            };
        })();
        """
    }
}

extension BrowserStore {
    enum OrganizerEdit {
        case createTag(String, assigningTo: UUID? = nil)
        case renameTag(UUID, String)
        case deleteTag(UUID)
        case membership(Set<UUID>, add: Set<UUID>, remove: Set<UUID>)
        case note(UUID, String)
        case reparent(Set<UUID>, to: UUID?)
        case dissolve(UUID)
        case promote(UUID)
    }

    enum OrganizerError: LocalizedError {
        case stale, name, graph, pending, recovery, resourceSavePending

        var errorDescription: String? {
            switch self {
            case .stale: return "Dữ liệu đã thay đổi. Hãy kiểm tra lại lựa chọn."
            case .name: return "Tên nhóm thẻ phải có nội dung và không được trùng."
            case .graph: return "Không thể tạo quan hệ này. Tab chính phải ở tầng ngoài và tab có con không thể chuyển thành tab phụ."
            case .pending: return "Hãy hoàn tất thao tác đóng tab trước khi sửa quan hệ."
            case .recovery: return "Cần khôi phục dữ liệu trước khi chỉnh sửa."
            case .resourceSavePending: return "Trang đang được lưu. Hãy thử chỉnh sửa lại sau khi lưu xong."
            }
        }
    }

    fileprivate struct OrganizerDelta {
        enum Value {
            case relationship(root: UUID?, adopted: Bool?, heldHome: Bool?, previous: UUID?)
        }

        let id: UUID
        let value: Value

        func restore(_ tab: inout BrowserTab) {
            switch value {
            case let .relationship(root, adopted, heldHome, previous):
                tab.groupRootID = root
                tab.wasAdopted = adopted
                tab.isHomeFromHold = heldHome
                tab.prevTabID = previous
            }
        }
    }

    // Copy-on-write read set. Never apply these arrays to the store. Validation
    // compares only fields read or replaced by the proposed operation.
    struct OrganizerRevision: Equatable {
        fileprivate let owner: ObjectIdentifier
        fileprivate let serial: UInt64
        fileprivate let tabs: [BrowserTab]
        fileprivate let positions: TabPositions
        fileprivate let children: [UUID: [UUID]]
        fileprivate let fresh: Set<UUID>
        fileprivate let metadataEpochs: [TabID: UUID]
        fileprivate let resourceMetadata: [ExactResourceURL: SessionResourceMetadata]
        fileprivate let savedResources: [ExactResourceURL: SavedResource]
        let catalog: [TabTag]

        func tab(_ id: UUID) -> BrowserTab? { positions[id].map { tabs[$0] } }

        func sameRelationship(_ id: UUID, as current: Self) -> Bool {
            guard let a = tab(id), let b = current.tab(id) else { return false }
            return a.groupRootID == b.groupRootID && a.wasAdopted == b.wasAdopted &&
                a.isHomeFromHold == b.isHomeFromHold && a.prevTabID == b.prevTabID &&
                fresh.contains(id) == current.fresh.contains(id)
        }

        func alternateNotes(for id: TabID) -> [String] {
            guard let url = tab(id)?.exactResourceURL else { return [] }
            return (savedResources[url]?.metadata ?? resourceMetadata[url]?.value)?.alternateNotes ?? []
        }

        fileprivate func memberships(of tag: UUID) -> [ExactResourceURL: [UUID]] {
            var result: [ExactResourceURL: [UUID]] = [:]
            for (url, record) in resourceMetadata {
                if let tags = record.value.tagIDs, tags.contains(tag) { result[url] = tags }
            }
            for (url, record) in savedResources {
                if let tags = record.metadata.tagIDs, tags.contains(tag) { result[url] = tags }
            }
            return result
        }

        // Save serial is a fast unchanged hint. A different serial is never a conflict by itself.
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.owner == rhs.owner && lhs.serial == rhs.serial
        }
    }

    var organizerRevision: OrganizerRevision {
        OrganizerRevision(owner: ObjectIdentifier(self), serial: dirtyRevision, tabs: tabs,
                          positions: positions, children: childrenByRoot, fresh: newChildIDs,
                          metadataEpochs: metadataEpochs, resourceMetadata: resourceMetadata,
                          savedResources: savedResources, catalog: tagCatalog)
    }

    fileprivate struct ResourceDelta {
        let url: ExactResourceURL
        let before: ResourceMetadata
        let retainedBy: Set<TabID>
        let after: ResourceMetadata
        let editsNote: Bool

        func matches(_ current: ResourceMetadata) -> Bool {
            if editsNote {
                return current.note.map { Data($0.utf8) } == after.note.map { Data($0.utf8) }
            }
            return current.tagIDs == after.tagIDs
        }
    }

    struct OrganizerUndo {
        fileprivate let expected: OrganizerRevision
        fileprivate let check: OrganizerEdit
        fileprivate let before: [OrganizerDelta]
        fileprivate let metadata: [ResourceDelta]
        fileprivate let catalogChange: (id: UUID, old: TabTag?, index: Int)?
        fileprivate let freshChildren: Set<UUID>
        fileprivate let graphChanged: Bool
    }

    fileprivate func matches(_ edit: OrganizerEdit, at old: OrganizerRevision) -> Bool {
        let now = organizerRevision
        guard old.owner == now.owner else { return false }
        // Fresh-child consumption and staged close can change without a write.
        // Avoid a second full selection traversal for synchronous batch actions.
        if old == now && old.fresh == now.fresh && pendingDeletedIDs.isEmpty { return true }
        func sameTab(_ id: UUID, membership: Bool) -> Bool {
            guard !pendingDeletedIDs.contains(id), let a = old.tab(id), let b = now.tab(id),
                  old.metadataEpochs[id] == now.metadataEpochs[id],
                  a.exactResourceURL == b.exactResourceURL else { return false }
            if membership { return a.tagIDs == b.tagIDs }
            return a.note.map { Data($0.utf8) } == b.note.map { Data($0.utf8) }
        }
        func sameTag(_ id: UUID) -> Bool {
            old.catalog.first { $0.id == id } == now.catalog.first { $0.id == id }
        }
        func sameGraph(_ ids: Set<UUID>) -> Bool {
            var endpoints = ids
            for id in ids {
                if let parent = old.tab(id)?.groupRootID { endpoints.insert(parent) }
            }
            return endpoints.allSatisfy { id in
                old.sameRelationship(id, as: now) && old.children[id] == now.children[id]
            }
        }
        switch edit {
        case let .note(id, _): return sameTab(id, membership: false)
        case let .createTag(_, id): return id.map { sameTab($0, membership: true) } ?? true
        case let .renameTag(id, _): return sameTag(id)
        case let .deleteTag(id):
            let memberships = now.memberships(of: id)
            return sameTag(id) && old.memberships(of: id) == memberships &&
                memberships.keys.allSatisfy { url in
                    pendingDeletedIDs.isDisjoint(with: urlIndex.byExact[url] ?? [])
                }
        case let .membership(ids, add, remove):
            return add.union(remove).allSatisfy(sameTag) && ids.allSatisfy { sameTab($0, membership: true) }
        case let .reparent(ids, root):
            return sameGraph(ids.union(root.map { [$0] } ?? []))
        case let .dissolve(root):
            return sameGraph(Set(old.children[root] ?? []).union([root]))
        case let .promote(child):
            guard let root = old.tab(child)?.groupRootID else { return false }
            return sameGraph(Set(old.children[root] ?? []).union([root]))
        }
    }

    func editOrganizer(_ edit: OrganizerEdit, at revision: OrganizerRevision) throws -> OrganizerUndo? {
        guard self.edit == nil else { throw OrganizerError.stale }
        let timing = diagnostics.begin(operation: true)
        var accepted = false
        defer {
            if !accepted { diagnostics.end(.organizerValidation, timing) }
            diagnostics.point(accepted ? .organizerAccepted : .organizerRejected, in: timing)
        }
        guard !recoveryRequired, !isLoadingState else { throw OrganizerError.recovery }
        guard matches(edit, at: revision) else {
            diagnostics.point(.organizerStale, in: timing)
            throw OrganizerError.stale
        }

        var catalog = tagCatalog
        var changed: [BrowserTab] = []
        var resourceChanges: [ResourceDelta] = []
        func changeMetadata(at url: ExactResourceURL, editsNote: Bool = false,
                            _ change: (inout ResourceMetadata) -> Void) {
            let before = metadata(for: url) ?? ResourceMetadata()
            var next = before
            change(&next)
            let delta = ResourceDelta(url: url, before: before, retainedBy: resourceMetadata[url]?.retainedBy ?? [],
                                      after: next, editsNote: editsNote)
            if !delta.matches(before) { resourceChanges.append(delta) }
        }
        var targetCount = 0
        var graphChanged = false
        func live(_ id: UUID) throws -> BrowserTab {
            guard let tab = tab(withID: id), !pendingDeletedIDs.contains(id) else { throw OrganizerError.stale }
            return tab
        }
        func name(_ raw: String, excluding id: UUID? = nil) throws -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !catalog.contains(where: {
                $0.id != id && $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(trimmed) == .orderedSame
            }) else { throw OrganizerError.name }
            return trimmed
        }
        func relationship(_ id: UUID, to root: UUID?) throws -> BrowserTab {
            var tab = try live(id)
            guard tab.groupRootID != root else { return tab }
            tab.groupRootID = root
            // A formerly attached tab must remain conservative even if it
            // later becomes a child through a different manual transaction.
            tab.wasAdopted = root == nil ? nil : true
            tab.isHomeFromHold = nil
            tab.prevTabID = nil
            return tab
        }

        let event: Diagnostics.Event
        switch edit {
        case let .createTag(raw, assigningTo):
            event = .organizerTagCreate
            let tag = TabTag(id: UUID(), name: try name(raw))
            if let id = assigningTo {
                let tab = try live(id)
                changeMetadata(at: tab.exactResourceURL) { $0.tagIDs = ($0.tagIDs ?? []) + [tag.id] }
                targetCount = 1
            }
            catalog.append(tag)
        case let .renameTag(id, raw):
            event = .organizerTagRename
            guard let index = catalog.firstIndex(where: { $0.id == id }) else { throw OrganizerError.stale }
            let newName = try name(raw, excluding: id)
            catalog[index].name = newName
        case let .deleteTag(id):
            event = .organizerTagDelete
            guard catalog.contains(where: { $0.id == id }) else { throw OrganizerError.stale }
            catalog.removeAll { $0.id == id }
            for url in organizerRevision.memberships(of: id).keys {
                changeMetadata(at: url) {
                    $0.tagIDs?.removeAll { $0 == id }
                    if $0.tagIDs?.isEmpty == true { $0.tagIDs = nil }
                }
            }
            targetCount = resourceChanges.count
        case let .membership(ids, add, remove):
            event = ids.count > 1 ? .organizerTagBatch : .organizerTagMembership
            let known = Set(catalog.map(\.id))
            guard add.isDisjoint(with: remove), add.union(remove).isSubset(of: known) else {
                throw OrganizerError.stale
            }
            let additions = catalog.compactMap { add.contains($0.id) ? $0.id : nil }
            targetCount = ids.count
            let urls = try Set(ids.map { try live($0).exactResourceURL })
            for url in urls {
                changeMetadata(at: url) {
                    var membership = ($0.tagIDs ?? []).filter { !remove.contains($0) }
                    let present = Set(membership)
                    membership.append(contentsOf: additions.filter { !present.contains($0) })
                    $0.tagIDs = membership.isEmpty ? nil : membership
                }
            }
        case let .note(id, draft):
            let tab = try live(id)
            let note = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draft
            event = note == nil ? .organizerNoteDelete : (tab.hasNote ? .organizerNoteUpdate : .organizerNoteCreate)
            changeMetadata(at: tab.exactResourceURL, editsNote: true) { $0.note = note }
            targetCount = 1
        case let .reparent(ids, root):
            event = .organizerReparent
            graphChanged = true
            guard pendingTabCloses.isEmpty else { throw OrganizerError.pending }
            if let root {
                guard try live(root).groupRootID == nil, !ids.contains(root),
                      ids.allSatisfy({ !hasChildren($0) }) else {
                    diagnostics.point(.organizerInvalidGraph, in: timing)
                    throw OrganizerError.graph
                }
            }
            targetCount = ids.count
            changed = try ids.map { try relationship($0, to: root) }
        case let .dissolve(root):
            event = .organizerDissolve
            graphChanged = true
            guard pendingTabCloses.isEmpty else { throw OrganizerError.pending }
            guard try live(root).groupRootID == nil else { throw OrganizerError.graph }
            changed = try childrenByRoot[root, default: []].map { try relationship($0, to: nil) }
            targetCount = changed.count
        case let .promote(child):
            event = .organizerPromote
            graphChanged = true
            guard pendingTabCloses.isEmpty else { throw OrganizerError.pending }
            guard let root = try live(child).groupRootID else { throw OrganizerError.graph }
            changed = [try relationship(child, to: nil), try relationship(root, to: child)]
            changed += try childrenByRoot[root, default: []].filter { $0 != child }.map {
                try relationship($0, to: child)
            }
            targetCount = changed.count
        }
        diagnostics.point(event, in: timing)
        var updated = tabs
        var before: [OrganizerDelta] = []
        guard resourceChanges.allSatisfy({ !promotionPending(at: $0.url) }) else {
            throw OrganizerError.resourceSavePending
        }
        let invalidates = catalog != tagCatalog || graphChanged || resourceChanges.contains {
            $0.before.tagIDs != $0.after.tagIDs ||
                ($0.before.note?.isEmpty == false) != ($0.after.note?.isEmpty == false)
        }
        for tab in changed {
            guard let index = positions[tab.id] else { throw OrganizerError.stale }
            let previous = tabs[index]
            guard previous != tab else { continue }
            let value = OrganizerDelta.Value.relationship(root: previous.groupRootID, adopted: previous.wasAdopted,
                heldHome: previous.isHomeFromHold, previous: previous.prevTabID)
            before.append(OrganizerDelta(id: previous.id, value: value))
            updated[index] = tab
        }
        if graphChanged, !Self.validTabGraph(updated) {
            diagnostics.point(.organizerInvalidGraph, in: timing)
            throw OrganizerError.graph
        }
        accepted = true
        diagnostics.end(.organizerValidation, timing)
        diagnostics.quantity(.organizerTargets, UInt64(targetCount), in: timing)
        let changedCount = before.count + resourceChanges.count
        diagnostics.quantity(.organizerChanged, UInt64(changedCount), in: timing)
        diagnostics.quantity(.organizerNoOp, UInt64(targetCount - changedCount), in: timing)
        guard catalog != tagCatalog || changedCount > 0 else { return nil }

        let commit = diagnostics.begin(in: timing)
        // Check the post-image, including both former and new parents. Catalog
        // undo patches one entry so concurrent edits to other tags survive.
        var check = edit
        var catalogChange: (id: UUID, old: TabTag?, index: Int)?
        if graphChanged {
            var endpoints = Set(changed.map(\.id))
            for tab in changed {
                if let root = revision.tab(tab.id)?.groupRootID { endpoints.insert(root) }
                if let root = tab.groupRootID { endpoints.insert(root) }
            }
            check = .reparent(endpoints, to: nil)
        } else if catalog != tagCatalog {
            if let index = tagCatalog.indices.first(where: {
                $0 >= catalog.count || tagCatalog[$0] != catalog[$0]
            }) {
                let tag = tagCatalog[index]
                catalogChange = (tag.id, tag, index)
            } else if let tag = catalog.last {
                catalogChange = (tag.id, nil, catalog.count - 1)
                check = .deleteTag(tag.id)
            }
        }
        let freshChildren = graphChanged ? newChildIDs.intersection(before.map(\.id)) : []
        if graphChanged {
            newChildIDs.subtract(freshChildren)
            diagnostics.quantity(.organizerSmartBackAdjusted, UInt64(before.count), in: timing)
        }
        applyOrganizer(before.isEmpty ? nil : updated, metadata: resourceChanges, undo: false,
                       catalog: catalog, graph: graphChanged, invalidate: invalidates)
        if invalidates { diagnostics.point(.organizerProjectionInvalidated, in: timing) }
        diagnostics.quantity(.organizerDirtyRevision, dirtyRevision, in: timing)
        diagnostics.end(.organizerCommit, commit)
        return OrganizerUndo(expected: organizerRevision, check: check, before: before, metadata: resourceChanges,
                             catalogChange: catalogChange, freshChildren: freshChildren, graphChanged: graphChanged)
    }

    func undoOrganizer(_ undo: OrganizerUndo) throws {
        guard edit == nil else { throw OrganizerError.stale }
        let timing = diagnostics.begin(operation: true)
        defer { diagnostics.end(.organizerUndo, timing) }
        guard !recoveryRequired, !isLoadingState, matches(undo.check, at: undo.expected),
              !undo.graphChanged || pendingTabCloses.isEmpty,
              undo.freshChildren.isDisjoint(with: newChildIDs) else {
            diagnostics.point(.organizerStale, in: timing)
            throw OrganizerError.stale
        }
        var updated = tabs
        var catalog = tagCatalog
        if let change = undo.catalogChange {
            catalog.removeAll { $0.id == change.id }
            if let old = change.old {
                guard !catalog.contains(where: { $0.name.caseInsensitiveCompare(old.name) == .orderedSame })
                else { throw OrganizerError.stale }
                catalog.insert(old, at: min(change.index, catalog.count))
            }
        }
        guard undo.metadata.allSatisfy({ !promotionPending(at: $0.url) }) else {
            throw OrganizerError.resourceSavePending
        }
        guard undo.metadata.allSatisfy({ delta in
            delta.matches(metadata(for: delta.url) ?? ResourceMetadata())
        }) else { throw OrganizerError.stale }
        let invalidates = undo.graphChanged || undo.catalogChange != nil || undo.metadata.contains {
            $0.before.tagIDs != $0.after.tagIDs ||
                ($0.before.note?.isEmpty == false) != ($0.after.note?.isEmpty == false)
        }
        for delta in undo.before {
            guard let index = positions[delta.id] else { throw OrganizerError.stale }
            if case let .relationship(_, _, _, previous?) = delta.value,
               positions[previous] == nil { throw OrganizerError.stale }
            delta.restore(&updated[index])
        }
        if undo.graphChanged, !Self.validTabGraph(updated) { throw OrganizerError.graph }
        newChildIDs.formUnion(undo.freshChildren)
        applyOrganizer(undo.before.isEmpty ? nil : updated, metadata: undo.metadata, undo: true,
                       catalog: catalog, graph: undo.graphChanged, invalidate: invalidates)
        diagnostics.quantity(.organizerDirtyRevision, dirtyRevision, in: timing)
    }

    private func applyOrganizer(_ updated: [BrowserTab]?, metadata: [ResourceDelta], undo: Bool,
                                catalog: [TabTag], graph: Bool, invalidate: Bool) {
        if tagCatalog != catalog { tagCatalog = catalog }
        if graph, let updated {
            // Positions, URLs, recency, selection and WebView identities are unchanged.
            var children: [UUID: [UUID]] = [:]
            for tab in updated {
                if let root = tab.groupRootID { children[root, default: []].append(tab.id) }
            }
            childrenByRoot = children
        }
        if !metadata.isEmpty {
            var projections: [Int: ResourceMetadata] = [:]
            for delta in metadata {
                let url = delta.url
                let references = urlIndex.byExact[url] ?? []
                var value = delta.after
                if undo {
                    value = self.metadata(for: url) ?? ResourceMetadata()
                    if delta.editsNote {
                        value.note = delta.before.note
                    } else {
                        value.tagIDs = delta.before.tagIDs
                    }
                }
                if savedResources[url] != nil {
                    savedResources[url]?.metadata = value
                } else {
                    var record = resourceMetadata[url] ?? SessionResourceMetadata(url: url, value: value)
                    if undo, resourceMetadata[url] == nil {
                        record.retainedBy = delta.retainedBy.filter { id in
                            positions[id] != nil || transientSession?.tab.id == id ||
                                undoActions.contains { $0.closedMetadataOwners.contains(id) }
                        }
                    }
                    record.value = value
                    let hasOwner = !references.isEmpty || !record.retainedBy.isEmpty ||
                        metadataLeases[url] != nil || vaultRetainsMetadata(at: url) || transientSession?.tab.exactResourceURL == url
                    resourceMetadata[url] = value.isEmpty || !hasOwner ? nil : record
                }
                for id in references {
                    if let index = positions[id] { projections[index] = value }
                }
            }
            mutateTabs {
                for (index, value) in projections {
                    $0[index].tagIDs = value.tagIDs
                    $0[index].note = value.note
                }
            }
        } else if let updated {
            mutateTabs { $0 = updated }
        } else {
            markStateDirty()
        }
        if invalidate { invalidateTabList(closePlan: graph) }
    }

    func saveTabNote(_ draft: String, on id: TabID, at revision: OrganizerRevision) throws -> OrganizerUndo? {
        try editOrganizer(.note(id, draft), at: revision)
    }
}

// MARK: - EA-DND Pure Drag-and-Drop Planner (no UIKit, no store mutations)

enum OrganizerDragDestination: Equatable {
    case root(UUID)
    case detach
}

struct OrganizerFilterContext: Equatable {
    let query: String
    let tag: UUID?
    let domain: String
}

struct OrganizerDragSession: Equatable {
    let token: UUID
    let targets: Set<UUID>
    let revision: BrowserStore.OrganizerRevision
    let filterContext: OrganizerFilterContext
    let isSourceEligible: Bool
    /// .some(nil) = all targets are standalone; .some(root) = all share `root`; nil = mixed parents or ineligible.
    let commonParentID: UUID??
    var committed: Bool = false

    static let dropTypeIdentifier = "local.minibrowser.cc.organizer-drag-token"

    var tokenData: Data { Data(token.uuidString.utf8) }

    /// O(1) hover eligibility check using immutable precomputed session facts (zero loops over targets).
    func canAcceptHover(
        destination: OrganizerDragDestination,
        currentRevision: BrowserStore.OrganizerRevision,
        currentFilterContext: OrganizerFilterContext,
        recoveryRequired: Bool,
        hasPendingClose: Bool,
        isRootTab: (UUID) -> Bool
    ) -> Bool {
        guard !committed, isSourceEligible, !recoveryRequired, !hasPendingClose,
              currentRevision.owner == revision.owner,
              currentFilterContext == filterContext else { return false }
        switch destination {
        case .root(let rootID):
            guard revision.sameRelationship(rootID, as: currentRevision), !targets.contains(rootID), isRootTab(rootID) else { return false }
            if case .some(.some(let existingParent)) = commonParentID, existingParent == rootID {
                return false
            }
            return true
        case .detach:
            if case .some(.none) = commonParentID { return false }
            return true
        }
    }
}

enum OrganizerDragDecision: Equatable {
    case valid(targets: Set<UUID>, destination: OrganizerDragDestination)
    case noOp
    case blocked(String)
}

enum OrganizerDragPlanner {
    static func startTargets(
        draggedID: UUID,
        selected: Set<UUID>,
        visibleIDs: Set<UUID>
    ) -> Set<UUID> {
        let visibleSelection = selected.intersection(visibleIDs)
        if visibleSelection.contains(draggedID) {
            return visibleSelection
        }
        return [draggedID]
    }

    /// Exact check requiring an actual existing, non-pending-deleted root tab (never `nil == nil`).
    static func isExistingRoot(_ id: UUID, in store: BrowserStore) -> Bool {
        guard let tab = store.tab(withID: id), !store.pendingDeletedIDs.contains(id) else { return false }
        return tab.groupRootID == nil
    }

    static func makeSession(
        token: UUID = UUID(),
        draggedID: UUID,
        selected: Set<UUID>,
        visibleIDs: Set<UUID>,
        filterContext: OrganizerFilterContext,
        store: BrowserStore
    ) -> OrganizerDragSession {
        let sourceVisible = visibleIDs.contains(draggedID)
        let targets = sourceVisible ? startTargets(draggedID: draggedID, selected: selected, visibleIDs: visibleIDs) : []
        var eligible = sourceVisible && !targets.isEmpty && !store.recoveryRequired && store.pendingDeletedIDs.isEmpty
        var firstParent: UUID?? = nil
        var mixed = false
        if eligible {
            for id in targets {
                guard let tab = store.tab(withID: id), !store.pendingDeletedIDs.contains(id),
                      !store.hasChildren(id) else {
                    eligible = false
                    break
                }
                if firstParent == nil {
                    firstParent = .some(tab.groupRootID)
                } else if case .some(let p) = firstParent, p != tab.groupRootID {
                    mixed = true
                }
            }
        }
        return OrganizerDragSession(
            token: token,
            targets: targets,
            revision: store.organizerRevision,
            filterContext: filterContext,
            isSourceEligible: eligible,
            commonParentID: (eligible && !mixed) ? firstParent : nil
        )
    }

    /// Exact byte-for-byte UTF-8 token binding against both the captured drop session and current live session.
    static func verifyDropToken(
        payloadData: Data?,
        capturedSession: OrganizerDragSession,
        currentSession: OrganizerDragSession?
    ) -> Bool {
        guard let payloadData,
              let current = currentSession,
              !current.committed,
              !capturedSession.committed,
              current.token == capturedSession.token,
              payloadData == capturedSession.tokenData else {
            return false
        }
        return true
    }

    /// Decides whether a UIKit session-end callback should clear `currentSession` without wiping a newer session
    /// or prematurely clearing a session whose async token verification is currently in flight.
    static func shouldClearOnSessionEnd(
        endedToken: UUID,
        isCanceledOrForbidden: Bool,
        currentSession: OrganizerDragSession?,
        inFlightDropToken: UUID?
    ) -> Bool {
        guard let current = currentSession, current.token == endedToken else { return false }
        if !isCanceledOrForbidden && inFlightDropToken == endedToken {
            return false
        }
        return true
    }

    static func evaluate(
        session: OrganizerDragSession,
        destination: OrganizerDragDestination,
        store: BrowserStore,
        currentVisibleIDs: Set<UUID>,
        currentFilterContext: OrganizerFilterContext
    ) -> OrganizerDragDecision {
        guard !session.committed else {
            return .blocked("Thao tác kéo thả này đã được xử lý.")
        }
        guard !store.recoveryRequired else {
            return .blocked("Cần khôi phục dữ liệu trước khi chỉnh sửa.")
        }
        guard store.pendingDeletedIDs.isEmpty else {
            return .blocked("Đang chờ hoàn tất đóng tab. Hãy thử lại sau.")
        }
        let root: UUID?
        switch destination {
        case .root(let id): root = id
        case .detach: root = nil
        }
        guard store.matches(.reparent(session.targets, to: root), at: session.revision) else {
            return .blocked("Danh sách tab đã thay đổi. Vui lòng kéo lại.")
        }
        guard session.filterContext == currentFilterContext else {
            return .blocked("Bộ lọc đã thay đổi. Vui lòng kéo lại.")
        }
        guard !session.targets.isEmpty else {
            return .blocked("Không có tab nào được chọn.")
        }
        guard session.targets.isSubset(of: currentVisibleIDs) else {
            return .blocked("Bộ lọc hoặc danh sách hiển thị đã thay đổi. Vui lòng kéo lại.")
        }

        var targetTabs: [BrowserTab] = []
        targetTabs.reserveCapacity(session.targets.count)
        for id in session.targets {
            guard let tab = store.tab(withID: id), !store.pendingDeletedIDs.contains(id) else {
                return .blocked("Một hoặc nhiều tab đã đóng hoặc không còn khả dụng.")
            }
            if store.hasChildren(id) {
                return .blocked("Hãy tách nhóm của tab chính trước khi di chuyển.")
            }
            targetTabs.append(tab)
        }

        switch destination {
        case .root(let rootID):
            guard currentVisibleIDs.contains(rootID) else {
                return .blocked("Tab chính đích không còn hiển thị trong bộ lọc hiện tại.")
            }
            guard let rootTab = store.tab(withID: rootID), !store.pendingDeletedIDs.contains(rootID) else {
                return .blocked("Tab chính đích không còn khả dụng.")
            }
            guard rootTab.groupRootID == nil else {
                return .blocked("Không thể gắn tab phụ vào một tab phụ khác (không tạo tầng ba).")
            }
            guard !session.targets.contains(rootID) else {
                return .blocked("Không thể gắn tab vào chính nó hoặc vào tập đang kéo.")
            }
            if targetTabs.allSatisfy({ $0.groupRootID == rootID }) {
                return .noOp
            }
            return .valid(targets: session.targets, destination: .root(rootID))

        case .detach:
            if targetTabs.allSatisfy({ $0.groupRootID == nil }) {
                return .noOp
            }
            return .valid(targets: session.targets, destination: .detach)
        }
    }
}

extension BrowserStore {
    /// Produced only at the authorized source boundary. A lease retains the exact
    /// URL's temporary metadata independently of navigation and tab lifetime.
    final class VaultIntent {
        let id: UUID
        let source: ExactResourceURL
        fileprivate weak var owner: BrowserStore?
        fileprivate let epoch: UUID?
        fileprivate var completed = false
        fileprivate var requested = false

        fileprivate init(id: UUID, source: ExactResourceURL, owner: BrowserStore) {
            self.id = id
            self.source = source
            self.epoch = owner.captureEpoch[source]
            self.owner = owner
        }

        deinit {
            let url = source
            DispatchQueue.main.async { [weak owner] in owner?.releaseTemporaryMetadata(at: url) }
        }
    }

    /// A durable retention reference to the session owner, never a copy of its metadata.
    private struct VaultReservation: Codable, Equatable {
        let id: UUID
        let source: ExactResourceURL
        let digest: Data
    }

    private enum VaultMutation {
        case edit(CatalogEdit)
        case reserve(VaultReservation)
        case save(VaultAsset, SavedResource?)
        case delete(UUID)

        var promotion: SavedResource? {
            if case .save(_, let resource) = self { return resource }
            return nil
        }
    }

    private struct PendingVault {
        let mutation: VaultMutation
        let revision: UInt64
        let completion: (Bool) -> Void
    }

    struct VaultRow: Identifiable {
        let asset: VaultAsset
        let metadata: ResourceMetadata
        var id: UUID { asset.id }
    }

    func vaultIntent(job: UUID, tab: TabID, source: ExactResourceURL) -> VaultIntent? {
        precondition(Thread.isMainThread)
        guard !isLoadingState, !recoveryRequired, !pendingDeletedIDs.contains(tab),
              let current = self.tab(withID: tab), !current.isHome, current.exactResourceURL == source else { return nil }
        if ccclbDataLease { captureOwner = savedResources[source]?.id }
        retainTemporaryMetadata(at: source)
        return VaultIntent(id: job, source: source, owner: self)
    }

    func renewVaultIntent(_ old: VaultIntent, job: UUID) -> VaultIntent? {
        guard old.owner === self, old.epoch == captureEpoch[old.source], !dataRestartRequired else { return nil }
        if ccclbDataLease { captureOwner = savedResources[old.source]?.id }
        retainTemporaryMetadata(at: old.source)
        return VaultIntent(id: job, source: old.source, owner: self)
    }

    func vaultRows() -> [VaultRow] {
        let timing = diagnostics.begin(operation: true)
        defer { diagnostics.end(.vaultList, timing) }
        let owners = Dictionary(uniqueKeysWithValues: savedResources.values.map { ($0.id, $0) })
        let rows = vaultSnapshotCache.sorted { $0.capture.created > $1.capture.created }.compactMap { asset -> VaultRow? in
            guard let resource = owners[asset.resourceID] else { return nil }
            return VaultRow(asset: asset, metadata: resource.metadata)
        }
        diagnostics.quantity(.vaultAssetCount, UInt64(rows.count), in: timing)
        diagnostics.quantity(.vaultBytes, rows.reduce(UInt64(0)) { $0 + UInt64($1.asset.capture.bytes) }, in: timing)
        return rows
    }

    /// Keep browser dedup, adoption and group policies scoped to their existing callers.
    @discardableResult
    func openVaultSource(_ source: ExactResourceURL) -> Bool {
        guard !recoveryRequired, !dataRestartRequired, VaultCapture.validSource(source),
              savedResources[source] != nil || !interceptCheckedOpen(source.rawValue, requiresExact: true) else { return false }
        let checked = blockCheckedContent && checkedEntry(for: source.rawValue) != nil
        if let id = urlIndex.byExact[source]?.first(where: { !pendingDeletedIDs.contains($0) }), selectTab(id) {
            vaultOpening = checked ? (id, source) : nil
            return true
        }
        let tab = BrowserTab(urlString: source.rawValue, title: "Đang tải…")
        vaultOpening = checked ? (tab.id, source) : nil
        leaveTransient()
        prependTab(tab, activate: true)
        _ = showSeenToastIfNeeded(for: source.rawValue)
        return true
    }

    func readVaultImage(_ asset: VaultAsset) async throws -> Data {
        let storage = vaultStorage
        return try await withCheckedThrowingContinuation { continuation in
            vaultQueue.async {
                continuation.resume(with: Result { try storage.image(asset) })
            }
        }
    }

    func saveVault(_ intent: VaultIntent, capture: VaultCapture, jpeg: Data,
                   completion: @escaping (Result<Void, VaultError>) -> Void) {
        precondition(Thread.isMainThread)
        diagnostics.count(.vaultSaveRequested)
        guard intent.owner === self, intent.epoch == captureEpoch[intent.source], capture.id == intent.id, capture.source == intent.source,
              capture.isValid else { completion(.failure(.stale)); return }
        if intent.completed { completion(.success(())); return }
        if let existing = vaultAssets[capture.id] {
            guard existing.capture == capture else { completion(.failure(.stale)); return }
            intent.completed = true
            completion(.success(()))
            return
        }
        guard beginVault(completion) else { return }
        if intent.requested { diagnostics.count(.vaultRetry) }
        intent.requested = true
        let storage = vaultStorage
        let timing = diagnostics.begin(operation: true)
        diagnostics.point(.vaultStarted, in: timing)
        let finish = { (result: Result<Void, VaultError>) in
            if case .success = result { intent.completed = true }
            self.diagnostics.end(.vaultAcknowledgment, timing)
            self.finishVault(result, completion: completion)
        }
        vaultQueue.async {
            let stage = self.diagnostics.begin(in: timing)
            let result = Result { try storage.stage(capture, jpeg: jpeg) }
            self.diagnostics.end(.vaultStage, stage)
            DispatchQueue.main.async {
                switch result {
                case .success(let digest):
                    self.reserveVault(VaultReservation(id: capture.id, source: capture.source, digest: digest),
                                      completion: finish)
                case .failure(let error): finish(.failure(error as? VaultError ?? .storage))
                }
            }
        }
    }

    private func reserveVault(_ reservation: VaultReservation, completion: @escaping (Result<Void, VaultError>) -> Void) {
        if let existing = vaultReservations[reservation.id] {
            guard existing == reservation else { completion(.failure(.damaged)); return }
            prepareVault(id: reservation.id, completion: completion)
            return
        }
        commitVault(.reserve(reservation)) { saved in
            guard saved else { completion(.failure(.catalog)); return }
            self.prepareVault(id: reservation.id, completion: completion)
        }
    }

    func deleteVault(_ asset: VaultAsset, completion: @escaping (Result<Void, VaultError>) -> Void) {
        precondition(Thread.isMainThread)
        let existing = vaultAssets[asset.id]
        guard existing == nil || existing == asset else { completion(.failure(.stale)); return }
        guard beginVault(completion) else { return }
        diagnostics.count(.vaultDelete)
        let storage = vaultStorage
        vaultQueue.async {
            let result = Result {
                if existing != nil { try storage.stageDelete(asset.id) }
                else { try storage.verifyDelete(asset.id) }
            }
            DispatchQueue.main.async {
                let finish = { (result: Result<Void, VaultError>) in self.finishVault(result, completion: completion) }
                switch result {
                case .success: self.commitVaultDelete(asset.id, completion: finish)
                case .failure(let error) where existing == nil && error as? VaultError == .missing:
                    finish(.success(()))
                case .failure(let error): finish(.failure(error as? VaultError ?? .storage))
                }
            }
        }
    }

    /// Called on opening Vault, and on explicit retry. Only known accepted
    /// journal entries may resume a commit. Keep ambiguous files on disk.
    func recoverVault(completion: @escaping (Result<Void, VaultError>) -> Void) {
        precondition(Thread.isMainThread)
        guard beginVault(completion) else { return }
        let storage = vaultStorage
        let known = Set(files.map(\.id))
        let reserved = Set(vaultReservations.keys)
        vaultQueue.async {
            let result = Result { try storage.inventory() }
            DispatchQueue.main.async {
                switch result {
                case .failure(let error): self.finishVault(.failure(error as? VaultError ?? .storage), completion: completion)
                case .success(let entries):
                    var journals: [UUID: VaultStorage.Entry] = [:]
                    var conflicts: Set<UUID> = []
                    var warning: VaultError?
                    for (id, entry) in entries {
                        guard let id, let entry else { warning = .damaged; continue }
                        switch entry {
                        case .asset: break
                        case .save, .delete, .txn:
                            if journals.updateValue(entry, forKey: id) != nil { conflicts.insert(id) }
                        }
                    }
                    let present = Set(entries.compactMap { id, entry in entry == .asset ? id : nil })
                    self.missingVaultFiles = known.subtracting(present).subtracting(journals.keys)
                    if !self.missingVaultFiles.isEmpty { warning = .missing }
                    if reserved.contains(where: { journals[$0] != .save }) { warning = .missing }
                    if !conflicts.isEmpty || entries.contains(where: { id, entry in
                        entry == .asset && id.map { !known.contains($0) && journals[$0] == nil } == true
                    }) { warning = .damaged }
                    let pending = journals.filter { !conflicts.contains($0.key) }
                        .sorted { $0.key.uuidString < $1.key.uuidString }
                    self.diagnostics.quantity(.vaultPending, UInt64(journals.count))
                    self.replayVault(pending[...], warning: warning) { result in
                        self.diagnostics.count(.vaultRecovery)
                        self.finishVault(result, completion: completion)
                    }
                }
            }
        }
    }

    private func replayVault(_ pending: ArraySlice<(key: UUID, value: VaultStorage.Entry)>,
                             warning: VaultError?, completion: @escaping (Result<Void, VaultError>) -> Void) {
        guard let (id, entry) = pending.first else {
            completion(warning.map { .failure($0) } ?? .success(()))
            return
        }
        let next = { (result: Result<Void, VaultError>) in
            let error: VaultError?
            if case .failure(let problem) = result { error = problem } else { error = warning }
            self.replayVault(pending.dropFirst(), warning: error, completion: completion)
        }
        switch entry {
        case .save:
            prepareVault(id: id, completion: next)
        case .delete:
            guard vaultReservations[id] == nil, !media.contains(where: { $0.id == id }) else { next(.failure(.damaged)); return }
            let storage = vaultStorage
            vaultQueue.async {
                let result = Result { try storage.verifyDelete(id) }
                DispatchQueue.main.async {
                    switch result {
                    case .success: self.commitVaultDelete(id, completion: next)
                    case .failure(let error): next(.failure(error as? VaultError ?? .storage))
                    }
                }
            }
        case .txn:
            settleLinks([id], completion: next)
        case .asset: next(.failure(.damaged))
        }
    }

    private func beginVault(_ completion: (Result<Void, VaultError>) -> Void) -> Bool {
        guard !dataRestartRequired, !isLoadingState, !recoveryRequired, !savesSuspended else { completion(.failure(.unavailable)); return false }
        guard !vaultBusy, dataOperation == nil else { diagnostics.count(.vaultBusyReject); completion(.failure(.busy)); return false }
        vaultBusy = true
        return true
    }

    private func finishVault(_ result: Result<Void, VaultError>, completion: (Result<Void, VaultError>) -> Void) {
        vaultBusy = false
        clearNeedsVaultRecovery = !vaultReservations.isEmpty && clearNeedsVaultRecovery
        switch result {
        case .success: diagnostics.count(.vaultCompleted)
        case .failure: diagnostics.count(.vaultFailed)
        }
        completion(result)
    }

    private func publishVault(_ id: UUID, reservation: VaultReservation?, existing: VaultAsset?) throws -> VaultCapture {
        let verify = diagnostics.begin()
        defer { diagnostics.end(.vaultIntegrity, verify) }
        return try vaultStorage.publish(id, expectedDigest: reservation?.digest) { capture, jpeg in
            guard reservation.map({ $0.source == capture.source }) ?? (existing?.capture == capture) else {
                throw VaultError.damaged
            }
            #if canImport(ImageIO)
            guard CCCLBImage.validatedJPEG(jpeg, width: capture.width, height: capture.height) else {
                throw VaultError.damaged
            }
            #endif
        }
    }

    private func prepareVault(id: UUID, completion: @escaping (Result<Void, VaultError>) -> Void) {
        let reservation = vaultReservations[id]
        let existing = vaultAssets[id]
        guard reservation != nil || existing != nil else {
            // Staging alone is not durable acceptance. Keep the payload for diagnosis.
            completion(.failure(.stale))
            return
        }
        vaultQueue.async {
            let result = Result { try self.publishVault(id, reservation: reservation, existing: existing) }
            DispatchQueue.main.async {
                switch result {
                case .success(let capture): self.commitVaultSave(capture, completion: completion)
                case .failure(let error): completion(.failure(error as? VaultError ?? .storage))
                }
            }
        }
    }

    private func commitVaultSave(_ capture: VaultCapture, completion: @escaping (Result<Void, VaultError>) -> Void) {
        if let existing = vaultAssets[capture.id] {
            guard existing.capture == capture else { completion(.failure(.damaged)); return }
            cleanupVaultSave(capture.id, reportCleanupFailure: true, completion: completion)
            return
        }
        let url = capture.source
        guard pendingResourceSaves[url] == nil else { completion(.failure(.busy)); return }
        // The durable reservation keeps the session owner live. Read its current value. Existing
        // owners can continue changing while the catalog write is in flight.
        let promotion = savedResources[url] == nil
            ? SavedResource(savedAt: Date(), id: ResourceID(), url: url, metadata: metadata(for: url) ?? ResourceMetadata()) : nil
        guard let resource = savedResources[url] ?? promotion else { completion(.failure(.stale)); return }
        let asset = VaultAsset(resourceID: resource.id, capture: capture)
        commitVault(.save(asset, promotion)) { saved in
            guard saved else { completion(.failure(.catalog)); return }
            self.cleanupVaultSave(asset.id, completion: completion)
        }
    }

    private func cleanupVaultSave(_ id: UUID, reportCleanupFailure: Bool = false,
                                  completion: @escaping (Result<Void, VaultError>) -> Void) {
        let storage = vaultStorage
        vaultQueue.async {
            let result = Result { try storage.finishSave(id) }
            DispatchQueue.main.async {
                if case .failure = result {
                    self.diagnostics.count(.vaultCleanupPending)
                    if reportCleanupFailure { completion(.failure(.storage)); return }
                }
                // The record already committed. A leftover journal is idempotent.
                completion(.success(()))
            }
        }
    }

    private func commitVaultDelete(_ id: UUID, completion: @escaping (Result<Void, VaultError>) -> Void) {
        let cleanup = {
            // Serialized with every catalog write. Keep the file if the normal
            // backup cannot safely release its reference.
            self.saveQueue.async {
                let result = Result {
                    try self.releaseVaultBackupReference(id)
                    try self.vaultStorage.finishDelete(id)
                }
                DispatchQueue.main.async {
                    if case .failure = result {
                        self.diagnostics.count(.vaultCleanupPending)
                        completion(.failure(.storage))
                    } else {
                        completion(.success(()))
                    }
                }
            }
        }
        guard vaultAssets[id] != nil else { cleanup(); return }
        commitVault(.delete(id)) { saved in
            if saved { cleanup() } else { completion(.failure(.catalog)) }
        }
    }

    private func commitVault(_ mutation: VaultMutation, completion: @escaping (Bool) -> Void) {
        // An accepted foreground operation may finish after scene suspension.
        guard !isLoadingState, !recoveryRequired, pendingVault == nil else { completion(false); return }
        let timing = diagnostics.begin()
        markStateDirty(urgent: true)
        pendingVault = PendingVault(mutation: mutation, revision: dirtyRevision) { saved in
            self.diagnostics.end(.vaultCatalogCommit, timing)
            completion(saved)
        }
        enqueueSave()
    }

    private func vaultSnapshotAssets() -> [VaultAsset] {
        switch pendingVault?.mutation {
        case .edit(let change): return change.grids
        case .save(let asset, _): return vaultSnapshotCache + [asset]
        case .delete(let id): return vaultSnapshotCache.filter { $0.id != id }
        case .reserve, nil: return vaultSnapshotCache
        }
    }

    private func vaultRetainsMetadata(at url: ExactResourceURL) -> Bool {
        if case .reserve(let reservation) = pendingVault?.mutation, reservation.source == url { return true }
        return vaultReservations.values.contains { $0.source == url }
    }

    private func vaultSnapshotReservations() -> [VaultReservation] {
        var reservations = vaultReservations
        switch pendingVault?.mutation {
        case .reserve(let reservation): reservations[reservation.id] = reservation
        case .save(let asset, _): reservations[asset.id] = nil
        case .edit, .delete, nil: break
        }
        return reservations.values.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    private func settleVault(through durable: UInt64, attempted: UInt64) {
        guard let pending = pendingVault, pending.revision <= max(durable, attempted) else { return }
        pendingVault = nil
        let saved = pending.revision <= durable
        if saved {
            usesVaultSchema = true
            usesCatalogSchema = true
            switch pending.mutation {
            case .edit(let change):
                usesMediaSchema = true
                for url in change.affectedURLs where metadataLeases[url] != nil {
                    // A rename can also displace an unsaved capture at its destination.
                    // A new save of the draft itself remains a valid promotion.
                    if change.renameDestination == url ||
                        (savedResources[url] != nil && savedResources[url]?.id != change.resources[url]?.id) {
                        captureEpoch[url] = UUID()
                    }
                }
                savedResources = change.resources
                for key in resourceMetadata.keys.filter({ change.resources[$0] != nil }) { resourceMetadata[key] = nil }
                vaultSnapshotCache = change.grids
                vaultAssets = Dictionary(uniqueKeysWithValues: change.grids.map { ($0.id, $0) })
                media = change.media
                if !cutDrafts.isEmpty {
                    let retained = drafts(for: media) ?? []
                    cutDrafts = Dictionary(uniqueKeysWithValues: retained.map { ($0.mediaID, $0) })
                }
                if !missingVaultFiles.isEmpty { missingVaultFiles.formIntersection(files.map(\.id)) }
                objectWillChange.send()
                for url in change.affectedURLs {
                    for id in urlIndex.byExact[url] ?? [] {
                        guard let index = positions[id] else { continue }
                        tabStorage[index] = projectMetadata(tabStorage[index], for: url)
                    }
                }
                invalidateTabList()
            case .reserve(let reservation):
                vaultReservations[reservation.id] = reservation
            case .save(let asset, let promotion):
                vaultReservations[asset.id] = nil
                if let promotion {
                    savedResources[promotion.url] = promotion
                    resourceMetadata[promotion.url] = nil
                }
                vaultAssets[asset.id] = asset
                vaultSnapshotCache.append(asset)
                objectWillChange.send()
                invalidateTabList()
            case .delete(let id):
                vaultAssets[id] = nil
                vaultSnapshotCache.removeAll { $0.id == id }
            }
        } else if case .reserve(let reservation) = pending.mutation {
            pruneSessionMetadata(at: reservation.source)
        }
        DispatchQueue.main.async { pending.completion(saved) }
    }

    private func releaseVaultBackupReference(_ id: UUID) throws {
        guard try readIfPresent(stateURL) == lastValidData else { throw StateError.changed }
        guard let backup = try readIfPresent(backupURL) else { return }
        var snapshot = try Self.decode(backup)
        guard snapshot.vaultAssets?.contains(where: { $0.id == id }) == true else { return }
        snapshot.vaultAssets?.removeAll { $0.id == id }
        try Self.validate(snapshot)
        let replacement = try JSONEncoder().encode(snapshot)
        guard try readIfPresent(backupURL) == backup else { throw StateError.changed }
        try replacement.write(to: backupURL, options: .atomic)
    }

    // The ordinary backup can predate a Vault commit. Block fallback when it
    // cannot prove that it contains all acknowledged assets and deletions.
    private func vaultFallbackBlocked(_ backup: Snapshot) -> Bool {
        FileManager.default.fileExists(atPath: documents.appendingPathComponent("MiniCC-before-media-v6").path) ||
            backup.tabMetadataVersion == 6 || backup.tabMetadataVersion == Self.vaultSchemaVersion || vaultRootPresent()
    }

    private func vaultRootPresent() -> Bool {
        let root = documents.appendingPathComponent(VaultStorage.directoryName)
        do {
            _ = try FileManager.default.attributesOfItem(atPath: root.path)
            return true
        } catch CocoaError.fileReadNoSuchFile {
            return false
        } catch CocoaError.fileNoSuchFile {
            return false
        } catch {
            return true
        }
    }
}


extension BrowserStore {
    struct DataSummary {
        let tabs: Int
        let bookmarks: Int
        let resources: Int
        let assets: Int
        let jpegBytes: Int
        let reservations: Int
    }

    func dataSummary() -> DataSummary {
        DataSummary(tabs: tabs.count, bookmarks: bookmarks.count, resources: savedResources.count,
                    assets: files.count,
                    jpegBytes: files.reduce(0) { $0 + $1.bytes },
                    reservations: vaultReservations.count)
    }

    func acquireCCCLBDataLease() -> Bool {
        guard !ccclbDataLease, !videoEncoding, dataOperation == nil, !dataRestartRequired else { return false }
        ccclbDataLease = true
        return true
    }

    func releaseCCCLBDataLease() { ccclbDataLease = false; captureOwner = nil }

    private static func backupCatalog(_ data: Data) throws -> DataBackup.Catalog {
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        do { try validate(snapshot) }
        catch StateError.unsupportedMetadata { throw DataManagementError.unsupported }
        guard let schema = snapshot.tabMetadataVersion, snapshot.visitedHashes != nil,
              snapshot.pendingTabCloses?.isEmpty != false, snapshot.vaultReservations?.isEmpty != false else {
            throw DataManagementError.invalid
        }
        let folders = snapshot.bookmarkFolders ?? []
        let items = snapshot.bookmarks ?? []
        let clean = sanitizeBookmarkTree(folders: folders, bookmarks: items)
        guard Set(folders.map(\.id)).count == folders.count,
              clean.0 == folders, clean.1 == items else { throw DataManagementError.invalid }
        return DataBackup.Catalog(schema: schema, tabs: snapshot.tabs.count,
                                  bookmarks: items.count, resources: snapshot.savedResources?.count ?? 0,
                                  assets: (snapshot.vaultAssets ?? []).map(VaultFile.grid) + (snapshot.media ?? []).map(VaultFile.media))
    }

    private var localBackupFolder: URL {
        dataGenerations.base.appendingPathComponent("MiniCC-Backups", isDirectory: true)
    }

    func localDataBackups() -> [URL] {
        let files = try? FileManager.default.contentsOfDirectory(at: localBackupFolder,
                                                                includingPropertiesForKeys: nil,
                                                                options: .skipsHiddenFiles)
        return (files ?? []).filter { $0.pathExtension == "miniccbackup" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func beginDataOperation(requireDurable: Bool, restoring: Bool = false, inspecting: Bool = false) throws -> DataOperationCancellation {
        guard !dataRestartRequired else { throw DataManagementError.restart }
        guard let selectedGeneration, selectedGeneration.pendingDigest == nil, !dataActivating else {
            throw DataManagementError.storage
        }
        guard inspecting || !unsupportedStateFormat else { throw DataManagementError.unsupported }
        if !inspecting && (recoveryRequired || closedHistoryReadFailed) {
            // An unreadable Vault catalog could own accepted reservations
            // that are absent from the journal. Keep it in recovery.
            guard restoring, !vaultRootPresent(),
                  !recoveryRequired || backupTabCount != nil else { throw DataManagementError.storage }
        }
        guard dataOperation == nil, !vaultBusy, !ccclbDataLease, !restoring || producing.isEmpty else { throw DataManagementError.busy }
        guard inspecting || vaultReservations.isEmpty else { throw DataManagementError.pending }
        if requireDurable, !recoveryRequired { try requireQuiescentDataset() }
        let token = DataOperationCancellation()
        dataOperation = token
        return token
    }

    private func requireQuiescentDataset() throws {
        guard pendingTabCloses.isEmpty, undoActions.isEmpty, pendingResourceSaves.isEmpty, pendingVault == nil,
              !saveInFlight, !saveFailed, lastValidData != nil,
              dirtyRevision == acknowledgedRevision, submittedRevision == acknowledgedRevision else {
            throw DataManagementError.busy
        }
    }

    private static func checkVaultInventory(_ entries: [(UUID?, VaultStorage.Entry?)], expected: Set<UUID>,
                                            allowMissing: Bool = false) throws {
        var found: Set<UUID> = []
        for (id, type) in entries {
            guard let type, let id else { throw VaultError.damaged }
            guard type == .asset else { throw DataManagementError.pending }
            guard expected.contains(id), found.insert(id).inserted else { throw VaultError.damaged }
        }
        if !allowMissing, expected != found { throw VaultError.missing }
    }

    enum BrowserIntegrity {
        case verified, missing, corrupt, unexpected, unsupported, storage, historyUnreadable, checkAgain

        var message: String {
            switch self {
            case .verified: return "Bản đã ghi khớp với dữ liệu trình duyệt đã xác nhận."
            case .missing: return "Chưa có tệp dữ liệu trình duyệt trên đĩa."
            case .corrupt: return "Tệp dữ liệu trình duyệt bị hỏng."
            case .unexpected: return "Tệp dữ liệu trình duyệt đã thay đổi bên ngoài trình ghi."
            case .unsupported: return "Phiên bản dữ liệu trình duyệt không được hỗ trợ."
            case .storage: return "Không thể đọc tệp dữ liệu trình duyệt."
            case .historyUnreadable: return "Không thể đọc lịch sử Đã mở cũ."
            case .checkAgain: return "Trình duyệt đã ghi thêm dữ liệu trong lúc kiểm tra. Hãy kiểm tra lại."
            }
        }
    }

    enum BrowserSaveState {
        case saved, unsaved, writing, failed, recovery

        var message: String {
            switch self {
            case .saved: return "Trình ghi đã xác nhận các thay đổi trong phiên."
            case .unsaved: return "Còn thay đổi trình duyệt chưa được ghi."
            case .writing: return "Đang ghi thay đổi trình duyệt."
            case .failed: return "Lần ghi dữ liệu trình duyệt gần nhất thất bại."
            case .recovery: return "Trình ghi đang dừng để phục hồi."
            }
        }
    }

    struct DataInspection {
        let browser: BrowserIntegrity
        let writer: BrowserSaveState
        let pending: Int?
        let vaultProblem: Error?
    }

    private var browserSaveState: BrowserSaveState {
        if recoveryRequired { return .recovery }
        if saveFailed { return .failed }
        if saveInFlight || submittedRevision > acknowledgedRevision { return .writing }
        return dirtyRevision > acknowledgedRevision ? .unsaved : .saved
    }

    private static func inspectBrowserPrimary(at url: URL, expected: Data?, historyUnreadable: Bool) -> BrowserIntegrity {
        do {
            guard let bytes = try DataBackup.boundedBytes(at: url, limit: DataBackup.stateLimit) else { return .missing }
            let snap = try JSONDecoder().decode(Snapshot.self, from: bytes)
            try validate(snap)
            let folders = snap.bookmarkFolders ?? []
            let items = snap.bookmarks ?? []
            let clean = sanitizeBookmarkTree(folders: folders, bookmarks: items)
            guard clean.0 == folders, clean.1 == items else { return .corrupt }
            guard bytes == expected else { return .unexpected }
            return historyUnreadable ? .historyUnreadable : .verified
        } catch StateError.unsupportedMetadata {
            return .unsupported
        } catch DataManagementError.storage {
            return .storage
        } catch is CocoaError {
            return .storage
        } catch {
            return .corrupt
        }
    }

    func inspectData(completion: @escaping (Result<DataInspection, Error>) -> Void) throws -> DataOperationCancellation {
        let token = try beginDataOperation(requireDurable: false, inspecting: true)
        let storage = vaultStorage
        let assets = files
        let accepted = Set(vaultReservations.keys)
        let recovery = recoveryRequired
        let historyUnreadable = closedHistoryReadFailed
        let stateURL = self.stateURL
        let timing = diagnostics.begin()
        saveQueue.async {
            let browser = Self.inspectBrowserPrimary(at: stateURL, expected: self.lastValidData, historyUnreadable: historyUnreadable)
            let durable = self.persistedRevision
            self.vaultQueue.async {
                var pending: Int?
                var vaultProblem: Error?
                do {
                    try token.check()
                    guard !recovery else { throw VaultError.unavailable }
                    let entries = try storage.inventory()
                    let journals = entries.compactMap { id, type in type == .save || type == .delete ? id : nil }
                    pending = accepted.union(journals).count
                    guard pending == 0 else { throw DataManagementError.pending }
                    try Self.checkVaultInventory(entries, expected: Set(assets.map(\.id)))
                    for asset in assets {
                        try token.check()
                        switch asset {
                        case .media(let m): try storage.copyMedia(m, cancellation: token)
                        case .grid(let g): try DataBackup.verify(storage.containerBytes(g.id), asset: g)
                        }
                    }
                } catch {
                    vaultProblem = error
                }
                let inspectedPending = pending
                let inspectedVaultProblem = vaultProblem
                DispatchQueue.main.async {
                    self.dataOperation = nil
                    self.diagnostics.end(.dataValidation, timing)
                    if let error = inspectedVaultProblem { self.recordDataFailure(error) }
                    let result = Result {
                        try token.check()
                        let integrity: BrowserIntegrity = browser == .verified && durable != self.acknowledgedRevision
                            ? .checkAgain : browser
                        return DataInspection(browser: integrity, writer: self.browserSaveState,
                                              pending: inspectedPending, vaultProblem: inspectedVaultProblem)
                    }
                    completion(result)
                }
            }
        }
        return token
    }

    private func recordDataFailure(_ error: Error) {
        switch error {
        case is CancellationError: diagnostics.count(.dataCancelled)
        case DataManagementError.pending: diagnostics.count(.dataPendingRecovery)
        case VaultError.missing: diagnostics.count(.dataAssetMissing)
        case VaultError.damaged, DataManagementError.invalid, is DecodingError: diagnostics.count(.dataInvalid)
        case VaultError.unsupported, DataManagementError.unsupported: diagnostics.count(.dataUnsupported)
        default: diagnostics.count(.dataStorageFailure)
        }
    }

    func createDataBackup(version: String, build: String,
                          completion: @escaping (Result<URL, Error>) -> Void) throws -> DataOperationCancellation {
        let token = try beginDataOperation(requireDurable: true)
        let state = lastValidData!
        let storage = vaultStorage
        let folder = localBackupFolder
        let timing = diagnostics.begin()
        diagnostics.count(.dataBackupStarted)
        vaultQueue.async {
            let result = Result {
                let catalog = try Self.backupCatalog(state)
                try Self.checkVaultInventory(storage.inventory(), expected: Set(catalog.assets.map(\.id)))
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let id = UUID().uuidString.lowercased()
                let partial = folder.appendingPathComponent(".partial-" + id)
                let final = folder.appendingPathComponent("MiniCC-" + id + ".miniccbackup")
                defer { try? FileManager.default.removeItem(at: partial) }
                let bytes = try DataBackup.create(at: partial, state: state, catalog: catalog, source: storage,
                                                  version: version, build: build, cancellation: token,
                                                  decode: Self.backupCatalog)
                try FileManager.default.moveItem(at: partial, to: final)
                self.diagnostics.quantity(.dataBackupBytes, bytes)
                return final
            }
            DispatchQueue.main.async {
                self.dataOperation = nil
                self.diagnostics.end(.dataValidation, timing)
                switch result {
                case .success: self.diagnostics.count(.dataBackupCompleted)
                case .failure(let error):
                    self.diagnostics.count(.dataBackupFailed)
                    self.recordDataFailure(error)
                }
                completion(result)
            }
        }
        return token
    }

    private struct CapturedPreimage {
        let receipt: DataGenerations.Preimage
        let checks: [DataGenerations.PathCheck]
        let assetChecks: [DataGenerations.PathCheck]
    }

    private static func capturePreimage(in root: URL, assets: [VaultFile], expectedPrimary: Data?,
                                        browserVerified: Bool, matching expected: DataGenerations.Preimage? = nil,
                                        cancellation: DataOperationCancellation) throws -> CapturedPreimage {
        let primary = root.appendingPathComponent(DataBackup.stateName)
        let fallback = primary.appendingPathExtension("bak")
        let history = root.appendingPathComponent("seen_closed_hashes.json")
        let vault = root.appendingPathComponent(VaultStorage.directoryName)
        let storage = VaultStorage(documents: root)
        let checks = try [DataGenerations.PathCheck(primary), DataGenerations.PathCheck(fallback),
                          DataGenerations.PathCheck(history), DataGenerations.PathCheck(vault, directory: true)]
        let state = try DataBackup.boundedBytes(at: primary, limit: DataBackup.stateLimit)
        guard expectedPrimary.map({ $0 == state }) ?? true else { throw DataManagementError.staleRestore }
        let backupHash = try DataBackup.boundedBytes(at: fallback, limit: DataBackup.stateLimit).map(DataBackup.digest)
        let historyHash = try DataBackup.boundedBytes(at: history, limit: DataBackup.stateLimit).map(DataBackup.digest)
        try checkVaultInventory(storage.inventory(), expected: Set(assets.map(\.id)), allowMissing: true)
        var vaultVerified = expected?.vaultVerified ?? true
        var members: [DataBackup.Member] = []
        var assetChecks: [DataGenerations.PathCheck] = []
        for asset in assets.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            try cancellation.check()
            let assetURL = vault.appendingPathComponent(asset.id.uuidString.lowercased() + ".asset")
            assetChecks.append(try DataGenerations.PathCheck(assetURL))
            do {
                if case .media(let m) = asset {
                    try storage.copyMedia(m, cancellation: cancellation)
                    members.append(DataBackup.Member(asset: m.id, bytes: m.bytes, sha256: m.checksum))
                    continue
                }
                guard case .grid(let asset) = asset else { throw VaultError.invalid }
                let bytes = try storage.containerBytes(asset.id)
                members.append(DataBackup.Member(asset: asset.id, bytes: bytes.count, sha256: DataBackup.digest(bytes)))
                if expected == nil { try DataBackup.verify(bytes, asset: asset) }
            } catch VaultError.missing {
                vaultVerified = false
            } catch VaultError.damaged {
                // Only bounded readable files can be fingerprinted as damaged evidence.
                guard members.last?.asset == asset.id else { throw VaultError.damaged }
                vaultVerified = false
            } catch VaultError.unsupported {
                vaultVerified = false
            }
        }
        let receipt = DataGenerations.Preimage(browserSHA256: state.map(DataBackup.digest), backupSHA256: backupHash,
                                              historySHA256: historyHash, assets: members,
                                              browserVerified: browserVerified, vaultVerified: vaultVerified)
        try checks.forEach { try $0.verify() }
        if let expected, expected != receipt { throw DataManagementError.staleRestore }
        return CapturedPreimage(receipt: receipt, checks: checks, assetChecks: assetChecks)
    }

    func prepareDataRestore(from url: URL,
                            completion: @escaping (Result<DataBackup.Prepared, Error>) -> Void) throws -> DataOperationCancellation {
        let token = try beginDataOperation(requireDurable: true, restoring: true)
        let generations = dataGenerations
        let previousRoot = documents
        let previousState = lastValidData
        let previousAssets = files
        let previousSelection = selectedGeneration!
        let browserVerified = !recoveryRequired && !closedHistoryReadFailed
        let revision = acknowledgedRevision
        let timing = diagnostics.begin()
        let accessing = url.startAccessingSecurityScopedResource()
        vaultQueue.async {
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let result = Result {
                try token.check()
                guard try generations.selection() == previousSelection else { throw DataManagementError.staleRestore }
                let preimage = try Self.capturePreimage(in: previousRoot, assets: previousAssets,
                                                       expectedPrimary: previousState, browserVerified: browserVerified,
                                                       cancellation: token)
                try preimage.assetChecks.forEach { try $0.verify() }
                let id = UUID()
                let folder = try generations.createStaging(id)
                let identity = try generations.identity(of: id)
                do {
                    let (manifest, catalog) = try DataBackup.coordinatedRead(url) { source in
                        try DataBackup.inspect(source, staging: folder, cancellation: token, decode: Self.backupCatalog)
                    }
                    guard try generations.identity(of: id) == identity else { throw DataManagementError.staleRestore }
                    let receipt = DataGenerations.RestoreReceipt(backupID: manifest.snapshotID,
                                                                 previousGeneration: previousSelection.id,
                                                                 preimage: preimage.receipt)
                    let selection = try generations.writeSeal(id: id, manifest: manifest, receipt: receipt)
                    try token.check()
                    return DataBackup.Prepared(id: id, root: folder, manifest: manifest, catalog: catalog, revision: revision,
                                               selection: selection, identity: identity, preimage: preimage.receipt)
                } catch {
                    generations.discard(folder, id: id, identity: identity)
                    throw error
                }
            }
            DispatchQueue.main.async {
                self.diagnostics.end(.dataValidation, timing)
                switch result {
                case .success(let prepared):
                    if (try? token.check()) == nil {
                        self.removeStaging(prepared)
                        self.dataOperation = nil
                        completion(.failure(CancellationError()))
                        return
                    }
                    self.preparedRestore = prepared
                    self.diagnostics.count(.dataRestoreValidated)
                case .failure(let error):
                    self.dataOperation = nil
                    self.diagnostics.count(.dataRestoreFailed)
                    self.recordDataFailure(error)
                }
                completion(result)
            }
        }
        return token
    }

    private func removeStaging(_ prepared: DataBackup.Prepared) {
        let generations = dataGenerations
        vaultQueue.async { generations.discard(prepared.root, id: prepared.id, identity: prepared.identity) }
    }

    func discardDataRestore() {
        guard let preparedRestore else { return }
        dataOperation?.cancel()
        if validatingRestoreCommit { return }
        self.preparedRestore = nil
        dataOperation = nil
        removeStaging(preparedRestore)
    }

    @discardableResult
    func commitDataRestore(_ id: UUID, duringRevalidation: (() -> Void)? = nil,
                           afterSelectorStaged: (() -> Void)? = nil,
                           completion: @escaping (Result<Void, Error>) -> Void) throws -> DataOperationCancellation {
        guard let prepared = preparedRestore, prepared.id == id, let token = dataOperation,
              let previousSelection = selectedGeneration, !validatingRestoreCommit else {
            throw DataManagementError.invalid
        }
        try token.check()
        let generations = dataGenerations
        let previousRoot = documents
        let previousAssets = files
        validatingRestoreCommit = true
        vaultQueue.async {
            let verification = Result {
                try token.check()
                guard try generations.selection() == previousSelection,
                      try generations.identity(of: id) == prepared.identity else {
                    throw DataManagementError.staleRestore
                }
                let preimage = try Self.capturePreimage(in: previousRoot, assets: previousAssets, expectedPrimary: nil,
                                                       browserVerified: prepared.preimage.browserVerified,
                                                       matching: prepared.preimage, cancellation: token)
                let stage = try generations.validateStage(prepared.selection, cancellation: token, decode: Self.backupCatalog)
                duringRevalidation?()
                try token.check()
                try preimage.assetChecks.forEach { try $0.verify() }
                try stage.assetChecks.forEach { try $0.verify() }
                return stage.checks + preimage.checks
            }
            DispatchQueue.main.async {
                let result = Result {
                    let checks = try verification.get()
                    guard self.dataOperation === token, self.preparedRestore?.id == id,
                          self.selectedGeneration == previousSelection, prepared.revision == self.acknowledgedRevision else {
                        throw DataManagementError.staleRestore
                    }
                    try token.check()
                    if !self.recoveryRequired { try self.requireQuiescentDataset() }
                    guard try generations.identity(of: id) == prepared.identity else {
                        throw DataManagementError.staleRestore
                    }
                    // All writers are drained and main remains the sole scheduler
                    // through the small selector rename. Startup verifies again.
                    try generations.switchSelection(to: prepared.selection, replacing: previousSelection, checks: checks,
                                                    cancellation: token, afterSelectorStaged: afterSelectorStaged)
                    self.savesSuspended = true
                    self.cancelScheduledSave()
                    self.dataRestartRequired = true
                    self.diagnostics.count(.dataRestoreCommitted)
                }
                self.validatingRestoreCommit = false
                self.preparedRestore = nil
                self.dataOperation = nil
                if case .failure(let error) = result {
                    self.removeStaging(prepared)
                    self.diagnostics.count(.dataRestoreFailed)
                    self.recordDataFailure(error)
                }
                completion(result)
            }
        }
        return token
    }
}

extension BrowserStore {
    struct Shelf: Identifiable, Equatable {
        let id: ResourceID
        let url: ExactResourceURL
        let metadata: ResourceMetadata
        let saved: Date
        let grids: [VaultAsset]
        let media: [VaultMedia]
        fileprivate var draft = false
        var isDraft: Bool { draft }
        var ids: Set<UUID> { Set(grids.map(\.id) + media.map(\.id)) }
    }

    func newShelf(for tab: TabID, url: ExactResourceURL) -> Shelf? {
        guard VaultCapture.validSource(url), self.tab(withID: tab)?.exactResourceURL == url,
              !pendingDeletedIDs.contains(tab), savedResources[url] == nil else { return nil }
        return Shelf(id: ResourceID(), url: url, metadata: metadata(for: url) ?? ResourceMetadata(),
                     saved: Date(), grids: [], media: [], draft: true)
    }

    func containsMedia(_ item: VaultMedia) -> Bool {
        if mediaPositions == nil {
            mediaPositions = Dictionary(uniqueKeysWithValues: media.indices.map { (media[$0].id, $0) })
        }
        guard let index = mediaPositions?[item.id] else { return false }
        return media[index] == item
    }

    func shelves() -> [Shelf] {
        if let shelfCache { return shelfCache }
        let timing = diagnostics.begin()
        defer { diagnostics.end(.shelfBuild, timing) }
        let grids = Dictionary(grouping: vaultSnapshotCache, by: \.resourceID)
        let items = Dictionary(grouping: media, by: \.resourceID)
        let rows = savedResources.values.map { r in
            let g = grids[r.id] ?? []
            let m = items[r.id] ?? []
            let date = max(r.savedAt ?? .distantPast, g.map(\.capture.created).max() ?? .distantPast,
                           m.map(\.created).max() ?? .distantPast)
            return Shelf(id: r.id, url: r.url, metadata: r.metadata, saved: date, grids: g, media: m)
        }.sorted { $0.saved == $1.saved ? $0.url.rawValue.utf8.lexicographicallyPrecedes($1.url.rawValue.utf8) : $0.saved > $1.saved }
        shelfCache = rows
        return rows
    }

    enum ShelfAction {
        case rename(ExactResourceURL), merge(Shelf), move(Set<UUID>, Shelf)
        case remove(Set<UUID>), erase, annotate(ResourceMetadata)
        case add([(VaultMedia, URL)], replacing: UUID?)
    }

    private struct CatalogEdit {
        var resources: [ExactResourceURL: SavedResource]
        var grids: [VaultAsset]
        var media: [VaultMedia]
        var affectedURLs = Set<ExactResourceURL>()
        var renameDestination: ExactResourceURL?
        var ordered: [SavedResource] {
            resources.values.sorted { $0.url.rawValue.utf8.lexicographicallyPrecedes($1.url.rawValue.utf8) }
        }
    }

    private func proposal(_ captured: Shelf, _ action: ShelfAction) throws -> CatalogEdit {
        // Only additive jobs can rebase. Destructive UI confirmations keep
        // their original compare-and-swap semantics.
        var row = captured
        if case .add = action {
            if captured.draft {
                row = Shelf(id: captured.id, url: captured.url,
                            metadata: metadata(for: captured.url) ?? ResourceMetadata(),
                            saved: captured.saved, grids: [], media: [], draft: true)
            } else {
                guard let current = shelves().first(where: { $0.id == captured.id }) else { throw VaultError.stale }
                row = current
            }
        } else {
            guard shelves().first(where: { $0.id == row.id })?.ids == row.ids else { throw VaultError.stale }
        }
        var resources = savedResources
        if row.draft {
            guard case .add(_, nil) = action, resources[row.url] == nil,
                  row.metadata == (metadata(for: row.url) ?? ResourceMetadata()) else { throw VaultError.stale }
            resources[row.url] = SavedResource(savedAt: Date(), id: row.id, url: row.url, metadata: row.metadata)
        }
        guard !dataRestartRequired, !savesSuspended else { throw VaultError.unavailable }
        guard pendingResourceSaves.isEmpty, vaultReservations.isEmpty else {
            diagnostics.count(.vaultBusyReject)
            throw VaultError.busy
        }
        guard let record = resources[row.url], record.id == row.id, record.metadata == row.metadata else {
            throw VaultError.stale
        }
        if producing.contains(row.id) || captureOwner == row.id {
            switch action {
            case .erase, .merge: throw VaultError.busy
            default: break
            }
        }
        var next = CatalogEdit(resources: resources, grids: vaultSnapshotCache, media: media)
        next.affectedURLs.insert(row.url)
        var removed = Set<UUID>()
        switch action {
        case .annotate(let value):
            guard value.alternateNotes == row.metadata.alternateNotes else { throw VaultError.invalid }
            next.resources[row.url]?.metadata = value
        case .rename(let url):
            guard VaultCapture.validSource(url), savedResources[url] == nil, resourceMetadata[url] == nil else {
                throw VaultError.invalid
            }
            next.resources[row.url] = nil
            next.renameDestination = url
            next.affectedURLs.insert(url)
            next.resources[url] = SavedResource(savedAt: record.savedAt, id: record.id, url: url, metadata: record.metadata)
        case .merge(let target), .move(_, let target):
            guard target.id != row.id, var owner = savedResources[target.url], owner.id == target.id,
                  owner.metadata == target.metadata else { throw VaultError.stale }
            next.affectedURLs.insert(target.url)
            var selected = row.ids
            if case .move(let ids, _) = action {
                guard ids.isSubset(of: selected) else { throw VaultError.invalid }
                selected = ids
            } else {
                var tags = owner.metadata.tagIDs ?? []
                for tag in record.metadata.tagIDs ?? [] where !tags.contains(tag) { tags.append(tag) }
                owner.metadata.tagIDs = tags.isEmpty ? nil : tags
                if let note = record.metadata.note {
                    if owner.metadata.note == nil { owner.metadata.note = note }
                    else { owner.metadata.alternateNotes.append(note) }
                }
                owner.metadata.alternateNotes += record.metadata.alternateNotes
                next.resources[target.url] = owner
                next.resources[row.url] = nil
            }
            next.grids = next.grids.map { selected.contains($0.id) ? VaultAsset(resourceID: target.id, capture: $0.capture) : $0 }
            for i in next.media.indices where selected.contains(next.media[i].id) { next.media[i].resourceID = target.id }
        case .remove(let ids): removed = ids
        case .erase:
            next.resources[row.url] = nil
            removed = row.ids
        case .add(let outputs, let replaced):
            guard !outputs.isEmpty else { throw VaultError.invalid }
            if let replaced { removed.insert(replaced) }
            for (item, _) in outputs {
                guard item.valid, item.resourceID == row.id else { throw VaultError.invalid }
                if let parent = item.parent {
                    guard let original = row.media.first(where: { $0.id == parent }),
                          captured.media.contains(original),
                          original.source == item.source, original.locator == item.locator,
                          replaced == nil || replaced == parent else { throw VaultError.stale }
                } else if item.source != captured.url || replaced != nil { throw VaultError.invalid }
                next.media.append(item)
            }
        }
        guard removed.isSubset(of: row.ids) else { throw VaultError.invalid }
        next.media.removeAll { removed.contains($0.id) }
        next.grids.removeAll { removed.contains($0.id) }
        return next
    }

    func changeShelf(_ row: Shelf, _ action: ShelfAction, cancellation: DataOperationCancellation? = nil,
                     completion: @escaping (Result<Void, VaultError>) -> Void) {
        precondition(Thread.isMainThread)
        guard beginVault(completion) else { return }
        let timing = diagnostics.begin(operation: true)
        let done: (Result<Void, VaultError>) -> Void = {
            self.diagnostics.end(.shelfTransaction, timing)
            self.finishVault($0, completion: completion)
        }
        let proposed: CatalogEdit
        do { proposed = try proposal(row, action) }
        catch { done(.failure(error as? VaultError ?? .invalid)); return }
        // A sibling may have moved while the producer was running.
        let retired = Set(files.map(\.id)).subtracting(proposed.grids.map(\.id) + proposed.media.map(\.id))
        let explicitDeletion: Bool
        switch action {
        case .remove, .erase: explicitDeletion = true
        default: explicitDeletion = false
        }
        let storage = vaultStorage
        vaultQueue.async {
            var links = [UUID]()
            let staged = Result {
                if case .add(let outputs, _) = action {
                    for (item, url) in outputs {
                        try cancellation?.check()
                        try storage.install(item, from: url, cancellation: cancellation)
                        links.append(item.id)
                    }
                }
                for id in retired {
                    try storage.retire(id, allowMissing: explicitDeletion)
                    links.append(id)
                }
            }
            let intents = links
            DispatchQueue.main.async {
                do {
                    try staged.get()
                    try cancellation?.check()
                    let next = try self.proposal(row, action)
                    let gate = self.diagnostics.begin(in: timing)
                    self.commitVault(.edit(next)) { saved in
                        self.diagnostics.end(.shelfAck, gate)
                        self.settleLinks(intents) { result in done(saved ? result : .failure(.catalog)) }
                    }
                } catch {
                    self.settleLinks(intents) { _ in done(.failure(error as? VaultError ?? .storage)) }
                }
            }
        }
    }

    private func settleLinks(_ ids: [UUID], completion: @escaping (Result<Void, VaultError>) -> Void) {
        guard !ids.isEmpty else { completion(.success(())); return }
        let known = Set(files.map(\.id))
        let storage = vaultStorage
        saveQueue.async {
            let result = Result {
                guard let primary = self.lastValidData, try self.readIfPresent(self.stateURL) == primary else { throw VaultError.catalog }
                let removed = Set(ids).subtracting(known)
                if !removed.isEmpty, let backup = try self.readIfPresent(self.backupURL) {
                    let old = try Self.decode(backup)
                    let references = (old.media ?? []).map(\.id) + (old.vaultAssets ?? []).map(\.id)
                    if !removed.isDisjoint(with: references) {
                        guard try self.readIfPresent(self.backupURL) == backup else { throw VaultError.catalog }
                        try primary.write(to: self.backupURL, options: .atomic)
                    }
                }
                for id in ids { try storage.settleLink(id, keep: known.contains(id)) }
            }
            DispatchQueue.main.async { completion(result.mapError { $0 as? VaultError ?? .storage }) }
        }
    }

    @MainActor func localCopy(_ item: VaultMedia, to destination: URL) async throws {
        guard containsMedia(item) else { throw VaultError.stale }
        let storage = vaultStorage
        let copy = Task.detached(priority: .utility) {
            let output = try DataBackup.exclusiveFile(destination)
            defer { try? output.close() }
            try storage.copyMedia(item, to: output)
        }
        try await withTaskCancellationHandler(operation: { try await copy.value }, onCancel: { copy.cancel() })
    }
}

extension BrowserStore {
    @MainActor func previewStorage(_ item: VaultMedia) throws -> VaultStorage {
        guard containsMedia(item) else { throw VaultError.stale }
        return vaultStorage
    }
}

// A producer receipt is separate from the catalog. No paths from a decoded
// receipt are trusted and no receipt is replayed automatically at launch.
struct PendingMedia: Codable {
    let owner: ResourceID
    let source: ExactResourceURL
    let draft: Bool
    let parent: VaultMedia?
    let replacing: UUID?
    let items: [VaultMedia]
    let names: [String]
    let skipped: [Int]

    init(row: BrowserStore.Shelf, outputs: [(VaultMedia, URL)], replacing: UUID?, skipped: [Int]) {
        owner = row.id
        source = row.url
        draft = row.isDraft
        parent = row.media.first { $0.id == outputs.first?.0.parent }
        self.replacing = replacing
        items = outputs.map { $0.0 }
        names = outputs.map { $0.1.lastPathComponent }
        self.skipped = skipped
    }

    func outputs(in folder: URL) throws -> [(VaultMedia, URL)] {
        guard !items.isEmpty, items.count == names.count, Set(names).count == names.count,
              Set(items.map(\.id)).count == items.count, VaultCapture.validSource(source),
              !draft || parent == nil, replacing == nil || replacing == parent?.id else { throw VaultError.invalid }
        return try zip(items, names).map { item, name in
            let parts = name.components(separatedBy: ".")
            guard parts.count == 2, UUID(uuidString: parts[0])?.uuidString == parts[0],
                  ["jpg","png","heic","mp4","mov","m4v"].contains(parts[1]),
                  item.valid, item.resourceID == owner, item.parent == parent?.id,
                  item.source == (parent?.source ?? source) else { throw VaultError.invalid }
            return (item, folder.appendingPathComponent(name))
        }
    }

    // Detect accidental damage to intent as well as corruption of the
    // produced files. The digest is not an authentication mechanism.
    private struct Envelope: Codable {
        let payload: Data
        let digest: Data
    }
    private static let limit = 16 * 1024 * 1024

    func persist(in folder: URL) throws {
        _ = try outputs(in: folder)
        let payload = try JSONEncoder().encode(self)
        let bytes = try JSONEncoder().encode(Envelope(payload: payload, digest: DataBackup.digest(payload)))
        guard bytes.count <= Self.limit else { throw VaultError.invalid }
        try bytes.write(to: folder.appendingPathComponent("ready.json"), options: .atomic)
    }

    static func read(in folder: URL) throws -> Self {
        let file = try DataBackup.regularFile(folder.appendingPathComponent("ready.json"))
        defer { try? file.close() }
        guard let bytes = try file.read(upToCount: limit + 1), bytes.count <= limit else { throw VaultError.invalid }
        let envelope = try JSONDecoder().decode(Envelope.self, from: bytes)
        guard envelope.digest == DataBackup.digest(envelope.payload) else { throw VaultError.damaged }
        let receipt = try JSONDecoder().decode(Self.self, from: envelope.payload)
        _ = try receipt.outputs(in: folder)
        return receipt
    }
}

extension BrowserStore {
    // Only acknowledge an exact durable catalog match AND independently
    // verified installed bytes. Never infer ownership from URL or filename.
    func acknowledgeInstalled(_ receipt: PendingMedia, completion: @escaping (Bool) -> Void) {
        @Sendable func matches() -> Bool {
            !receipt.items.isEmpty && receipt.items.allSatisfy { self.containsMedia($0) } &&
            (receipt.replacing.map { id in !self.media.contains { $0.id == id } } ?? true)
        }
        guard !vaultBusy, !savesSuspended, !dataRestartRequired, matches() else { completion(false); return }
        let storage = vaultStorage
        vaultQueue.async {
            let result = Result { for item in receipt.items { try storage.copyMedia(item) } }
            DispatchQueue.main.async {
                if case .success = result, !self.vaultBusy, matches() { completion(true) }
                else { completion(false) }
            }
        }
    }

    func bindDraft(_ receipt: PendingMedia, to id: ResourceID, in folder: URL) throws -> PendingMedia {
        guard receipt.draft, let row = shelves().first(where: { $0.id == id && $0.url == receipt.source })
        else { throw VaultError.stale }
        let outputs = try receipt.outputs(in: folder).map { item, file -> (VaultMedia, URL) in
            var assigned = item
            assigned.resourceID = id
            return (assigned, file)
        }
        // Persist confirmed ownership *before* installing any links. A crash
        // after the catalog write must reconcile against the confirmed ID.
        let bound = PendingMedia(row: row, outputs: outputs, replacing: nil, skipped: receipt.skipped)
        try bound.persist(in: folder)
        return bound
    }

    func commitPending(_ receipt: PendingMedia, folder: URL, confirmedDraftOwner: ResourceID? = nil,
                       cancellation: DataOperationCancellation?, completion: @escaping (Result<Void, VaultError>) -> Void) {
        do {
            var outputs = try receipt.outputs(in: folder)
            guard Set(files.map(\.id)).isDisjoint(with: receipt.items.map(\.id)) else { throw VaultError.stale }
            let row: Shelf
            if receipt.draft, let confirmedDraftOwner {
                guard let current = shelves().first(where: { $0.id == confirmedDraftOwner && $0.url == receipt.source })
                else { throw VaultError.stale }
                row = current
                for index in outputs.indices { outputs[index].0.resourceID = current.id }
            } else {
                row = Shelf(id: receipt.owner, url: receipt.source, metadata: ResourceMetadata(),
                            saved: Date(), grids: [], media: receipt.parent.map { [$0] } ?? [], draft: receipt.draft)
            }
            changeShelf(row, .add(outputs, replacing: receipt.replacing), cancellation: cancellation, completion: completion)
        } catch { completion(.failure(error as? VaultError ?? .invalid)) }
    }
}

extension BrowserStore.Shelf {
    static func fold(_ text: String) -> String { LocalSearch.fold(text) }

    func searchText(tags: [UUID: String]) -> String {
        let names = (metadata.tagIDs ?? []).compactMap { tags[$0] }
        let terms = [url.rawValue, metadata.note ?? ""] + metadata.alternateNotes + names
        return Self.fold(terms.joined(separator: "\n"))
    }
}

// One already-resolved graph in, a normal sealed-restore input out. This
// receiver has no access to live state and never chooses a duplicate winner.
extension BrowserStore {
    struct CleanGraph: Codable {
        struct Page: Codable {
            var id: UUID
            var url: String
            var title: String
            var parent: UUID?
            var group: String?
        }
        var pages: [Page]
        var folders: [BookmarkFolder]
        var links: [BookmarkItem]
    }

    static func makeCleanBackup(_ graph: CleanGraph, at destination: URL) throws {
        guard !graph.pages.isEmpty, graph.pages.count <= 100_000,
              graph.folders.count + graph.links.count <= 100_000 else { throw DataManagementError.invalid }
        let ids = graph.pages.map(\.id) + graph.folders.map(\.id) + graph.links.map(\.id)
        guard Set(ids).count == ids.count else { throw DataManagementError.invalid }
        let map = Dictionary(uniqueKeysWithValues: ids.map { ($0, UUID()) })
        func valid(_ raw: String) -> Bool {
            guard let url = URLComponents(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host?.isEmpty == false, url.user == nil, url.password == nil, url.url != nil else { return false }
            return true
        }
        let roots = Set(graph.pages.filter { $0.parent == nil }.map(\.id))
        var seen = Set<ExactResourceURL>()
        let tabs = try graph.pages.map { page -> BrowserTab in
            guard valid(page.url), seen.insert(ExactResourceURL(page.url)).inserted,
                  page.parent.map(roots.contains) ?? true else { throw DataManagementError.invalid }
            return BrowserTab(id: map[page.id]!, urlString: page.url, title: page.title,
                              groupRootID: page.parent.flatMap { map[$0] }, groupTag: page.group)
        }
        let parents = Dictionary(uniqueKeysWithValues: graph.folders.map { ($0.id, $0.parentID) })
        // Validate before remapping so a missing parent never becomes a root.
        func checkParent(_ id: UUID?) throws {
            var cursor = id
            var path = Set<UUID>()
            while let next = cursor {
                guard let parent = parents[next], path.insert(next).inserted, path.count <= 128 else {
                    throw DataManagementError.invalid
                }
                cursor = parent
            }
        }
        let folders = try graph.folders.map { value -> BookmarkFolder in
            try checkParent(value.id)
            return BookmarkFolder(id: map[value.id]!, name: value.name,
                                  parentID: value.parentID.flatMap { map[$0] }, sortOrder: value.sortOrder)
        }
        var linksByFolder = [UUID?: Set<ExactResourceURL>]()
        let items = try graph.links.map { value -> BookmarkItem in
            try checkParent(value.folderID)
            guard valid(value.urlString), linksByFolder[value.folderID, default: []].insert(ExactResourceURL(value.urlString)).inserted else { throw DataManagementError.invalid }
            return BookmarkItem(id: map[value.id]!, title: value.title, urlString: value.urlString,
                                folderID: value.folderID.flatMap { map[$0] }, sortOrder: value.sortOrder)
        }
        let snapshot = Snapshot(tabs: tabs, activeTabID: tabs.first?.id, checkedEntries: [], adBlockMode: .medium,
                                bookmarks: items, bookmarkFolders: folders, tagCatalog: [], tabMetadataVersion: 1,
                                visitedHashes: [:])
        let state = try JSONEncoder().encode(snapshot)
        let catalog = try backupCatalog(state)
        let directory = destination.deletingLastPathComponent()
        let partial = directory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: partial) }
        _ = try DataBackup.create(at: partial, state: state, catalog: catalog, source: VaultStorage(documents: directory),
                                  version: "7.7.7", build: "7070700", cancellation: DataOperationCancellation(),
                                  decode: backupCatalog)
        try FileManager.default.moveItem(at: partial, to: destination)
    }
}

// MARK: - Reading runs
// A run follows open tabs, never URLs. Closing a tab cannot reopen it through this list.
// Only IDs + position persist. No second history, media owner or background loader.
struct ReadingRun: Codable, Equatable {
    let ids: [TabID]
    var index: Int
    var paused: Bool
    var current: TabID? { ids.indices.contains(index) ? ids[index] : nil }

    func reconciled(with live: Set<TabID>) -> Self? {
        guard current != nil else { return nil }
        var seen = Set<TabID>()
        var before = 0
        var next = [TabID]()
        for (i, id) in ids.enumerated() where live.contains(id) && seen.insert(id).inserted {
            if i < index { before += 1 }
            next.append(id)
        }
        guard !next.isEmpty else { return nil }
        return Self(ids: next, index: min(before, next.count - 1), paused: paused || !live.contains(ids[index]))
    }
}

extension BrowserStore {
    enum ReadingScope: String, CaseIterable {
        case all = "Tất cả", unchecked = "Chưa kiểm tra", unsaved = "Chưa lưu Kho"
    }

    func readingCandidates(_ ids: [TabID], scope: ReadingScope) -> [TabID] {
        var seen = Set<TabID>()
        return ids.filter { id in
            guard !pendingDeletedIDs.contains(id), let entry = urlIndex.entries[id],
                  let key = entry.key, seen.insert(id).inserted else { return false }
            switch scope {
            case .all: return true
            case .unchecked: return checkedPosition(key.value) == nil
            case .unsaved: return savedResources[entry.exact] == nil
            }
        }
    }

    private func moveReading(to run: ReadingRun) -> Bool {
        guard let id = run.current, !recoveryRequired, !dataRestartRequired,
              let tab = tab(withID: id), !tab.isHome, selectTab(id) else { return false }
        readingRun = run
        return true
    }

    @discardableResult
    func beginReading(_ ids: [TabID], scope: ReadingScope) -> Bool {
        let ready = readingCandidates(ids, scope: scope)
        return moveReading(to: ReadingRun(ids: ready, index: 0, paused: false))
    }

    func readingTarget(from index: Int, step: Int) -> Int? {
        guard let run = readingRun, run.ids.indices.contains(index), step == 1 || step == -1 else { return nil }
        var i = index
        while run.ids.indices.contains(i) {
            let id = run.ids[i]
            if !pendingDeletedIDs.contains(id), tab(withID: id)?.isHome == false { return i }
            i += step
        }
        return nil
    }

    @discardableResult
    func resumeReading() -> Bool {
        guard var run = readingRun,
              let i = readingTarget(from: run.index, step: 1) ?? readingTarget(from: run.index, step: -1) else { return false }
        run.index = i
        run.paused = false
        return moveReading(to: run)
    }

    func pauseReading() { if readingRun != nil { readingRun?.paused = true } }
    func endReading() { readingRun = nil }

    @discardableResult
    func stepReading(_ step: Int, revision: UUID) -> Bool {
        guard readingRevision == revision, var run = readingRun, !run.paused,
              presentedTabID == run.current, step == 1 || step == -1 else { return false }
        guard let i = readingTarget(from: run.index + step, step: step) else {
            if step == 1 { endReading(); return true }
            return false
        }
        run.index = i
        return moveReading(to: run)
    }

    enum ReadingSave { case advanced, saved, rejected }

    func saveReadingPage(revision: UUID, page: ExactResourceURL,
                         stillReading: @escaping () -> Bool, completion: @escaping (ReadingSave) -> Void) {
        guard readingRevision == revision, let run = readingRun, !run.paused, let id = run.current,
              presentedTabID == id, tab(withID: id)?.exactResourceURL == page,
              let intent = resourceSaveIntent(for: id), stillReading() else { completion(.rejected); return }
        let epoch = exactLocationRevision(for: id)
        saveResource(intent) { [weak self] result in
            guard case .success(let owner) = result else { completion(.rejected); return }
            guard let self, self.resourceReference(for: page) == owner,
                  self.exactLocationRevision(for: id) == epoch, self.tab(withID: id)?.exactResourceURL == page,
                  stillReading(), self.stepReading(1, revision: revision) else { completion(.saved); return }
            completion(.advanced)
        }
    }

    // Clipboard intake deliberately never adopts or navigates existing tabs.
    // Preserve spelling. A navigation collision can be kept explicitly.
    struct Intake: Equatable {
        let root: TabID
        let page: ExactResourceURL
        let epoch: UUID?
        let keepVariants: Bool
        var urls = [ExactResourceURL]()
        var repeated = 0
        var similar = 0
        var checked = 0
        var invalid = 0
    }

    func previewIntake(_ text: String, root: TabID, keepVariants: Bool) -> Intake? {
        guard let parent = tab(withID: root), parent.groupRootID == nil, !parent.isHome,
              pendingTabCloses.isEmpty, !recoveryRequired, !dataRestartRequired else { return nil }
        var plan = Intake(root: root, page: parent.exactResourceURL, epoch: exactLocationRevision(for: root),
                          keepVariants: keepVariants)
        var exact = Set<ExactResourceURL>(), keys = Set<NavigationKey>()
        for raw in text.split(whereSeparator: { $0.isNewline }) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            guard line.utf8.count <= 8192, !line.contains(where: { $0.isWhitespace }),
                  let parts = URLComponents(string: line), let scheme = parts.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", parts.host?.isEmpty == false,
                  parts.user == nil, parts.password == nil, parts.url != nil else { plan.invalid += 1; continue }
            let url = ExactResourceURL(line), key = NavigationKey(line)
            if checkedPosition(key.value) != nil { plan.checked += 1; continue }
            if urlIndex.byExact[url] != nil || !exact.insert(url).inserted { plan.repeated += 1; continue }
            if !keepVariants && !URLNormalizer.isDedupExempt(line) &&
                (urlIndex.byKey[key] != nil || keys.contains(key)) { plan.similar += 1; continue }
            keys.insert(key)
            plan.urls.append(url)
        }
        return plan
    }

    func acceptIntake(_ plan: Intake, text: String) -> [TabID]? {
        guard !plan.urls.isEmpty, let fresh = previewIntake(text, root: plan.root, keepVariants: plan.keepVariants),
              plan == fresh else { return nil }
        let start = Date()
        let added = plan.urls.enumerated().map { i, address -> BrowserTab in
            let tab = BrowserTab(urlString: address.rawValue, title: address.rawValue,
                                 createdAt: start.addingTimeInterval(-Double(i) / 1_000_000),
                                 groupRootID: plan.root)
            return projectMetadata(tab, for: address)
        }
        let ids = added.map(\.id)
        newChildIDs.formUnion(ids)
        replaceTabs(added + tabs, urlDelta: URLDelta(removed: [], added: added))
        return ids
    }
}

import Foundation
enum LocalSearch {
    // Direct lookup for ASCII and Vietnamese letters. Other scripts + decomposed input
    // still get Foundation's locale and diacritic handling.
    private static let viet: [UInt8] = {
        var bytes = [UInt8](repeating: 0, count: 0x1efa)
        for i in 1..<128 { bytes[i] = UInt8((65...90).contains(i) ? i + 32 : i) }
        for group in ["aàáảãạăằắẳẵặâầấẩẫậ", "eèéẻẽẹêềếểễệ", "iìíỉĩị", "oòóỏõọôồốổỗộơờớởỡợ",
                      "uùúủũụưừứửữự", "yỳýỷỹỵ", "dđ"] {
            for scalar in (group + group.uppercased()).unicodeScalars { bytes[Int(scalar.value)] = group.utf8.first! }
        }
        return bytes
    }()
    static func fold(_ text: String) -> String {
        let table = viet
        var bytes = [UInt8]()
        bytes.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            let i = Int(scalar.value)
            if i >= table.count || table[i] == 0 {
                return text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "vi_VN"))
                    .replacingOccurrences(of: "đ", with: "d")
            }
            bytes.append(table[i])
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

// One flat buffer and one end offset per tab. Use the prefix table of the query
// to bound work even on repeated URL fragments. Never match across two tabs.
struct TabSearchIndex {
    private var text = [UInt8]()
    private var ends = [Int]()

    init(tabs: [BrowserTab], names: [UUID: String]) {
        ends.reserveCapacity(tabs.count)
        text.reserveCapacity(tabs.count * 64)
        for tab in tabs {
            var row = tab.title + "\n" + tab.urlString
            if let note = tab.note { row += "\n" + note }
            if let group = tab.groupTag { row += "\n" + group }
            for id in tab.tagIDs ?? [] {
                if let name = names[id] { row += "\n" + name }
            }
            text.append(contentsOf: LocalSearch.fold(row).utf8)
            ends.append(text.count)
        }
    }

    func results(_ query: String, tabs: [BrowserTab], order: [Int]) -> [BrowserTab] {
        let term = Array(query.utf8)
        guard !term.isEmpty else { return [] }
        var prefix = [Int](repeating: 0, count: term.count)
        var matched = 0
        for i in term.indices.dropFirst() {
            while matched > 0 && term[i] != term[matched] { matched = prefix[matched - 1] }
            if term[i] == term[matched] { matched += 1 }
            prefix[i] = matched
        }
        var result = [BrowserTab]()
        for row in order {
            let start = row == 0 ? 0 : ends[row - 1]
            matched = 0
            for i in start..<ends[row] {
                while matched > 0 && text[i] != term[matched] { matched = prefix[matched - 1] }
                if text[i] == term[matched] { matched += 1 }
                if matched == term.count { result.append(tabs[row]); break }
            }
        }
        return result
    }
}
