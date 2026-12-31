// TabsSheet.swift — MiniCC v0.3.5
import SwiftUI

struct BackHistorySheet: View {
    let entries: [HistoryEntry]
    var onSelect: (HistoryEntry) -> Void
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationView {
            List(entries) { entry in
                Button {
                    onSelect(entry)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title).font(.subheadline).lineLimit(1)
                        Text(entry.urlString).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                    }
                }
            }
            .navigationTitle("Lịch sử tab")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}

/// Shared tag editor for TabsSheet and the URL toolbar.
struct GroupPickerSheet: View {
    let store: BrowserStore
    let intent: MetadataIntent
    var onDone: ((String) -> Void)? = nil

    var body: some View {
        TabMembershipSheet(store: store, targets: [intent.id], revision: intent.revision,
                           canCreate: true) { undo in
            if undo != nil { onDone?("Đã cập nhật nhóm thẻ") }
        }
    }
}

// One in-memory position per presentation context, independent of the feedback session.
final class TabsSheetContinuity {
    var search = ""
    var filter: TabFilterSection = .all
    var chip = ""
    var collapsed: Set<UUID>?
    var anchor: TabScrollAnchor?
}

private final class TabSheetViewport {
    private(set) var visible: Set<UUID> = []
    private(set) var lastVisible: Set<UUID> = []
    var filterHeaderVisible = false
    var hasRestored = false
    var finished = false

    func appeared(_ id: UUID) {
        visible.insert(id)
        lastVisible = visible
    }

    func disappeared(_ id: UUID) {
        visible.remove(id)
    }
}

struct TabsSheet: View {
    let store: BrowserStore
    @ObservedObject private var listChanges: TabListChanges
    @State private var collapsed: Set<UUID>
    @StateObject private var shelfAction = ShelfShortcut()
    @State private var viewport = TabSheetViewport()
    @State private var jumpTarget: UUID?
    @State private var copyNotice = false
    @State private var copyTask: Task<Void, Never>?
    private let continuity: TabsSheetContinuity
    let webPool: WebViewPool
    @Environment(\.dismiss) var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searchText: String
    @State private var filterSection: TabFilterSection
    @State private var selectedChip: String
    private enum Editor: Identifiable {
        case group(MetadataIntent), note(MetadataIntent), filter, reading, intake(TabID), cleanup
        var id: Int {
            switch self {
            case .group: return 0
            case .note: return 1
            case .filter: return 2
            case .reading: return 3
            case .intake: return 4
            case .cleanup: return 5
            }
        }
    }
    private struct DissolveTarget: Identifiable {
        let id: UUID
        let title: String
        let childCount: Int
        let revision: BrowserStore.OrganizerRevision
    }

    @State private var editor: Editor?
    @State private var readingStarted = false
    @State private var closeConfirmation: TabCloseConfirmation?
    @State private var dismissAfterClose = false
    @State private var dissolveTarget: DissolveTarget?
    @State private var organizerUndo: BrowserStore.OrganizerUndo?
    @State private var organizerUndoTask: Task<Void, Never>?
    @State private var organizerError: String?

    let feedbackID: UUID
    var onSelect: (BrowserTab) -> Void
    var onResumeTransient: () -> Void
    var onOpenHome: (NativeHomeIntent) -> Void

    init(store: BrowserStore, webPool: WebViewPool, feedbackID: UUID, continuity: TabsSheetContinuity,
         onSelect: @escaping (BrowserTab) -> Void, onResumeTransient: @escaping () -> Void,
         onOpenHome: @escaping (NativeHomeIntent) -> Void) {
        self.store = store
        self.webPool = webPool
        self.feedbackID = feedbackID
        self.continuity = continuity
        self.onSelect = onSelect
        self.onResumeTransient = onResumeTransient
        self.onOpenHome = onOpenHome
        _listChanges = ObservedObject(wrappedValue: store.tabListChanges)
        _searchText = State(initialValue: continuity.search)
        _filterSection = State(initialValue: continuity.filter)
        _selectedChip = State(initialValue: continuity.chip)
        if let previous = continuity.collapsed {
            _collapsed = State(initialValue: previous)
        } else {
            let snapshot = store.tabListSnapshot()
            let activeRoot = store.tabListActiveRootID(in: snapshot)
            _collapsed = State(initialValue: Set(snapshot.clusters.lazy.filter { $0.id != activeRoot }.map(\.id)))
        }
    }

    private func finishPresentation() {
        let snapshot = store.tabListSnapshot()
        let options = chipOptions(for: filterSection, in: snapshot)
        let chip = options.contains(selectedChip) ? selectedChip : options.first ?? ""
        let ids = searchText.isEmpty
            ? snapshot.rows(filter: filterSection, chip: chip, collapsed: collapsed).map(\.id)
            : snapshot.search(searchText).map(\.id)
        clearOrganizerUndo()
        savePosition(snapshot: snapshot, rows: ids, chip: chip)
        store.endFeedbackSurface(.tabs(feedbackID))
        dismiss()
    }

    private func savePosition(snapshot: TabListSnapshot, rows: [UUID], chip: String) {
        guard !viewport.finished else { return }
        viewport.finished = true
        continuity.search = searchText
        continuity.filter = filterSection
        continuity.chip = chip
        continuity.collapsed = collapsed
        let visible = viewport.visible.isEmpty ? viewport.lastVisible : viewport.visible
        if searchText.isEmpty && viewport.filterHeaderVisible {
            continuity.anchor = nil
        } else if let id = rows.first(where: { visible.contains($0) }) {
            continuity.anchor = TabScrollAnchor(tabID: id, rootID: snapshot.rootID(for: id))
        } else if let id = continuity.anchor?.resolve(in: rows) {
            continuity.anchor = TabScrollAnchor(tabID: id, rootID: snapshot.rootID(for: id))
        } else {
            continuity.anchor = nil
        }
    }

    private func jumpToActive(in snapshot: TabListSnapshot, matching searchResults: [BrowserTab],
                              rows: [TabListSnapshot.RowItem], chip: String, proxy: ScrollViewProxy) {
        guard let id = store.presentedTabID, let root = snapshot.rootID(for: id) else { return }
        if searchText.isEmpty ? rows.contains(where: { $0.id == id }) : searchResults.contains(where: { $0.id == id }) {
            proxy.scrollTo(id, anchor: .center)
            return
        }
        if !searchText.isEmpty { searchText = "" }
        let clusters = snapshot.clusters(filter: filterSection, chip: chip, activeRootID: nil)
        if !clusters.contains(where: { $0.id == id || $0.children.contains(where: { $0.id == id }) }) {
            filterSection = .all
            selectedChip = ""
        }
        collapsed.remove(root)
        jumpTarget = id
    }

    private func showCopyNotice() {
        copyTask?.cancel()
        copyNotice = true
        copyTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            copyNotice = false
        }
    }

    private func showOrganizerUndo(_ value: BrowserStore.OrganizerUndo?) {
        clearOrganizerUndo()
        guard let value else { return }
        organizerUndo = value
        organizerUndoTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 6_000_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            organizerUndo = nil
        }
    }

    private func clearOrganizerUndo() {
        organizerUndoTask?.cancel()
        organizerUndoTask = nil
        organizerUndo = nil
    }

    private func performDissolve(_ target: DissolveTarget) {
        // Giữ nguyên guard pending close của BrowserStore.editOrganizer — KHÔNG tự commit tab đang chờ xóa.
        do {
            let undo = try store.editOrganizer(.dissolve(target.id), at: target.revision)
            Diagnostics.shared.usage(.tabsBranchDissolve, surface: .tabsSheet, outcome: undo != nil ? .done : .cancel)
            showOrganizerUndo(undo)
        } catch {
            Diagnostics.shared.usage(.tabsBranchDissolve, surface: .tabsSheet, outcome: .blocked)
            organizerError = error.localizedDescription
        }
    }

    private func requestClose(_ id: UUID, markChecked: Bool = false, dismissOnClose: Bool = false) {
        guard let live = store.tab(withID: id) else { return }
        Diagnostics.shared.usage(.tabsClose, surface: .tabsSheet, outcome: .attempted)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            closeConfirmation = store.requestTabClose(id, checkedURL: markChecked ? live.urlString : nil,
                                                     undoable: true)
        }
        dismissAfterClose = dismissOnClose
        if dismissOnClose && closeConfirmation == nil { finishPresentation() }
    }

    private func chipOptions(for section: TabFilterSection, in snapshot: TabListSnapshot) -> [String] {
        switch section {
        case .all: return []
        case .group: return snapshot.tags.map { $0.id.uuidString }
        case .domain: return snapshot.domains
        }
    }

    var body: some View {
        Diagnostics.shared.count(.tabsBody)
        let dupCount = store.duplicateTabCount
        let snapshot = store.tabListSnapshot()
        // Active selection marks a row without moving its group.
        let options = chipOptions(for: filterSection, in: snapshot)
        let chip = options.contains(selectedChip) ? selectedChip : options.first ?? ""
        let matched = searchText.isEmpty ? [] : snapshot.search(searchText)
        let flatRows = searchText.isEmpty
            ? snapshot.rows(filter: filterSection, chip: chip, collapsed: collapsed)
            : []
        return NavigationView {
            ScrollViewReader { proxy in
                List {
                    if let session = store.transientSession, !session.isPresented {
                        Button("Quay lại tab đang xem tạm") {
                            if store.resumeTransient(session.id) {
                                Diagnostics.shared.usage(.tabsResumeTransient, surface: .tabsSheet)
                                onResumeTransient()
                                finishPresentation()
                            }
                        }
                    }
                    if dupCount > 0 {
                        Button {
                            store.commitPendingTabCloses()
                            editor = .cleanup
                        } label: {
                            Label("Soát tab trùng trước khi gộp", systemImage: "sparkles")
                                .foregroundColor(.orange)
                                .font(.subheadline.weight(.semibold))
                        }
                    }

                    if searchText.isEmpty {
                        filterHeaderSection(snapshot, chip: chip, chipOptions: options)
                    }

                    if !searchText.isEmpty {
                        Section("Tìm trong mọi tab (\(matched.count))") {
                            if matched.isEmpty { Text("Không tìm thấy. Thử tên trang, ghi chú hoặc thẻ.").foregroundStyle(.secondary) }
                            ForEach(matched) { tab in
                                tabRow(tab, in: snapshot, isChild: tab.groupRootID != nil, childCount: snapshot.childCount(for: tab.id), isExpanded: false, canExpand: false)
                            }
                        }
                    } else if flatRows.isEmpty {
                        Text(filterSection == .group ? "Chưa có thẻ nào trong nhóm này." : "Không có thẻ nào khớp.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 20)
                    } else {
                        Section {
                            ForEach(flatRows) { row in
                                tabRow(row.tab, in: snapshot, isChild: row.isChild,
                                       childCount: row.childCount, isExpanded: row.isExpanded)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .compactSectionSpacing()
                .task {
                    guard !viewport.hasRestored else { return }
                    viewport.hasRestored = true
                    Diagnostics.shared.configure([.searchActive: searchText.isEmpty ? 0 : 1])
                    guard let anchor = continuity.anchor else { return }
                    let ids = searchText.isEmpty ? flatRows.map(\.id) : matched.map(\.id)
                    if let id = anchor.resolve(in: ids) { proxy.scrollTo(id, anchor: .top) }
                }
                .onChange(of: jumpTarget) { id in
                    guard let id else { return }
                    proxy.scrollTo(id, anchor: .center)
                    jumpTarget = nil
                }
                .onDisappear {
                    guard editor == nil else { return }
                    if !viewport.finished {
                        let ids = searchText.isEmpty ? flatRows.map(\.id) : matched.map(\.id)
                        savePosition(snapshot: snapshot, rows: ids, chip: chip)
                    }
                    copyTask?.cancel()
                    clearOrganizerUndo()
                }
                .searchable(text: $searchText, prompt: "Tên, URL, ghi chú hoặc thẻ")
                .onSubmit(of: .search) {
                    if !searchText.isEmpty { Diagnostics.shared.usage(.tabsSearch, surface: .tabsSheet) }
                }
                .onChange(of: searchText) { input in
                    Diagnostics.shared.count(.tabsSearchAction)
                    Diagnostics.shared.configure([.searchActive: input.isEmpty ? 0 : 1])
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    readingControls(snapshot)
                }
                .overlay(alignment: .bottom) {
                    if let undo = organizerUndo {
                        FeedbackBanner(
                            message: "Đã rã nhóm",
                            icon: "arrow.uturn.backward",
                            actionTitle: "Hoàn tác",
                            action: {
                                do {
                                    try store.undoOrganizer(undo)
                                    Diagnostics.shared.usage(.organizerUndo, surface: .tabsSheet)
                                } catch {
                                    Diagnostics.shared.usage(.organizerUndo, surface: .tabsSheet, outcome: .stale)
                                    organizerError = error.localizedDescription
                                }
                                clearOrganizerUndo()
                            },
                            close: clearOrganizerUndo
                        )
                    } else {
                        UndoFeedback(store: store, state: store.contentFeedback, surface: .tabs(feedbackID),
                                     showCopy: copyNotice)
                    }
                }
                .tabCloseDialog($closeConfirmation, store: store, onStale: {
                    organizerError = "Nhánh đã thay đổi. Hãy kiểm tra lại trước khi đóng."
                }) { choice in
                    if dismissAfterClose && choice != .promote { finishPresentation() }
                }
                .confirmationDialog(
                    "Rã nhóm",
                    isPresented: Binding(get: { dissolveTarget != nil }, set: { if !$0 { dissolveTarget = nil } }),
                    titleVisibility: .visible,
                    presenting: dissolveTarget
                ) { target in
                    Button("Rã nhóm") {
                        dissolveTarget = nil
                        performDissolve(target)
                    }
                    Button("Hủy", role: .cancel) {
                        dissolveTarget = nil
                    }
                } message: { target in
                    Text("Rã nhóm “\(target.title)” và giữ nguyên tab chính cùng \(target.childCount) tab phụ? Nhãn và ghi chú vẫn được giữ nguyên.")
                }
                .alert("Chưa thể thực hiện", isPresented: Binding(
                    get: { organizerError != nil },
                    set: { if !$0 { organizerError = nil } }
                )) {
                    Button("Đóng", role: .cancel) { organizerError = nil }
                } message: {
                    Text(organizerError ?? "")
                }
                .navigationTitle("Tab (\(snapshot.count))")
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("Tab mới") {
                            Diagnostics.shared.usage(.tabsNewTab, surface: .tabsSheet)
                            store.commitPendingTabCloses()
                            onOpenHome(.newTab)
                            finishPresentation()
                        }
                    }
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        Button {
                            jumpToActive(in: snapshot, matching: matched, rows: flatRows, chip: chip, proxy: proxy)
                        } label: {
                            Image(systemName: "scope")
                        }
                        .accessibilityLabel("Tới tab đang mở")
                        .accessibilityHint("Bỏ tìm kiếm hoặc đổi bộ lọc nếu tab đang bị ẩn.")
                        .disabled(store.presentedTabID.flatMap { snapshot.rootID(for: $0) } == nil)
                        Button("Xong") {
                            store.commitPendingTabCloses()
                            finishPresentation()
                        }
                    }
                }
                .modifier(ShelfShortcutPresenter(action: shelfAction, store: store))
                .sheet(item: $editor, onDismiss: {
                    if readingStarted {
                        readingStarted = false
                        if let tab = store.presentedTab { onSelect(tab) }
                        finishPresentation()
                    }
                }) { editor in
                    switch editor {
                    case let .group(intent):
                        GroupPickerSheet(store: store, intent: intent)
                    case let .note(intent):
                        TabNoteSheet(store: store, intent: intent)
                    case .cleanup:
                        CleanupReview(store: store, pool: webPool)
                    case .reading:
                        readingSetup(snapshot, chip: chip, matched: matched)
                    case .intake(let root):
                        LinkIntakeView(store: store, root: root, started: startReading)
                    case .filter:
                        TabFilterOptionsSheet(title: filterSection == .group ? "Nhóm thẻ" : "Tên miền",
                                              options: options, names: filterNames(in: snapshot), selected: chip) {
                            selectedChip = $0
                        }
                    }
                }
            }
        }
    }

    private func startReading() {
        readingStarted = true
        editor = nil
    }

    private func readingSetup(_ snapshot: TabListSnapshot, chip: String, matched: [BrowserTab]) -> some View {
        let resultIDs = searchText.isEmpty
            ? snapshot.clusters(filter: filterSection, chip: chip, activeRootID: nil).flatMap { [$0.id] + $0.children.map(\.id) }
            : matched.map(\.id)
        let root = store.tabListActiveRootID(in: snapshot)
        let children = snapshot.clusters.first { $0.id == root }?.children.map(\.id) ?? []
        let label = !searchText.isEmpty ? "Kết quả tìm kiếm" : filterSection == .all ? "Tất cả tab" : "Danh sách đã lọc"
        return ReadingSetup(store: store, results: resultIDs, resultLabel: label, branch: children, started: startReading)
    }

    private func readingControls(_ snapshot: TabListSnapshot) -> some View {
        HStack(spacing: 8) {
            Button { editor = .reading } label: {
                Label("Lượt duyệt", systemImage: "rectangle.stack")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            if let run = store.readingRun {
                Button {
                    if store.resumeReading(), let tab = store.presentedTab {
                        onSelect(tab)
                        finishPresentation()
                    } else { organizerError = "Không còn tab trong lượt. Hãy kết thúc hoặc tạo lượt khác." }
                } label: {
                    Label("\(run.index + 1)/\(run.ids.count)", systemImage: "play.fill")
                        .monospacedDigit().frame(minHeight: 44)
                }
                .accessibilityLabel("Tiếp tục lượt duyệt, mục \(run.index + 1) trên \(run.ids.count)")
            }
            if let root = store.tabListActiveRootID(in: snapshot), store.tab(withID: root)?.isHome == false,
               store.transientSession?.isPresented != true {
                Button { editor = .intake(root) } label: {
                    Label("Gom link", systemImage: "link.badge.plus")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
        }
        .font(.subheadline.weight(.semibold))
        .lineLimit(1).minimumScaleFactor(0.75)
        .padding(.horizontal, 8).background(.bar)
    }

    private func filterHeaderSection(_ snapshot: TabListSnapshot, chip: String, chipOptions: [String]) -> some View {
        return Section {
            Picker("Bộ lọc", selection: $filterSection) {
                ForEach(TabFilterSection.allCases) { sec in
                    Text(sec.rawValue).tag(sec)
                }
            }
            .pickerStyle(.segmented)
            .onAppear { viewport.filterHeaderVisible = true }
            .onDisappear { viewport.filterHeaderVisible = false }
            .onChange(of: filterSection) { newSection in
                Diagnostics.shared.usage(.tabsFilter, surface: .tabsSheet)
                if newSection == .all {
                    selectedChip = ""
                } else {
                    selectedChip = self.chipOptions(for: newSection, in: snapshot).first ?? ""
                }
            }

            if filterSection != .all {
                if chipOptions.isEmpty {
                    Text(filterSection == .group ? "Nhấn giữ thẻ tab hoặc thanh URL để tạo nhóm thẻ đầu tiên." : "Chưa có tên miền nào đang mở.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    let names = filterNames(in: snapshot)
                    if chipOptions.count > 8 {
                        Button {
                            editor = .filter
                        } label: {
                            Label(names[chip] ?? chip, systemImage: "line.3.horizontal.decrease.circle")
                                .lineLimit(1)
                        }
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 95), spacing: 6)], spacing: 6) {
                            ForEach(chipOptions, id: \.self) { option in
                                Button { selectedChip = option } label: {
                                    Text(names[option] ?? option)
                                        .lineLimit(1)
                                        .font(.caption.weight(.semibold))
                                        .frame(maxWidth: .infinity, minHeight: 32)
                                }
                                .buttonStyle(.bordered)
                                .tint(chip == option ? .blue : .secondary)
                                .accessibilityAddTraits(chip == option ? .isSelected : [])
                            }
                        }
                    }
                }
            }
        }
    }

    private func filterNames(in snapshot: TabListSnapshot) -> [String: String] {
        guard filterSection == .group else { return [:] }
        return Dictionary(uniqueKeysWithValues: snapshot.tags.map {
            ($0.id.uuidString, $0.name.isEmpty ? "Nhóm thẻ cũ (tên trống)" : $0.name)
        })
    }

    private func tabRow(_ tab: BrowserTab, in snapshot: TabListSnapshot, isChild: Bool,
                        childCount: Int, isExpanded: Bool, canExpand: Bool = true) -> some View {
        let id = tab.id
        let url = tab.urlString
        return TabListRow(
            id: id,
            url: url,
            isHome: tab.isHome,
            hasTags: store.showTabMetadataIndicators && tab.hasTags,
            hasNote: store.showTabMetadataIndicators && tab.hasNote,
            isSaved: store.resourceReference(for: tab.exactResourceURL) != nil,
            displayTitle: tab.title.isEmpty ? snapshot.domain(for: tab) : tab.title,
            isActive: store.presentedTabID == id,
            isChild: isChild || tab.groupRootID != nil, childCount: childCount, isExpanded: isExpanded, canExpand: canExpand,
            select: {
                store.commitPendingTabCloses()
                if let live = store.tab(withID: id), store.selectTab(id) {
                    Diagnostics.shared.usage(.tabsSelect, surface: .tabsSheet)
                    onSelect(live)
                }
                finishPresentation()
            },
            toggle: {
                Diagnostics.shared.usage(.tabsGroupToggle, surface: .tabsSheet)
                if collapsed.contains(id) { collapsed.remove(id) }
                else { collapsed.insert(id) }
            },
            close: { checked, dismissOnClose in
                requestClose(id, markChecked: checked, dismissOnClose: dismissOnClose)
            },
            chooseGroup: { editor = .group(MetadataIntent(id: id, revision: store.organizerRevision)) },
            toggleShelf: { saved in shelfAction.toggle(id, expected: tab.exactResourceURL, saved: saved, store: store) },
            editNote: { editor = .note(MetadataIntent(id: id, revision: store.organizerRevision)) },
            detach: {
                store.commitPendingTabCloses()
                store.detachChildTab(id)
            },
            openChild: {
                store.commitPendingTabCloses()
                if store.tab(withID: id) != nil {
                    Diagnostics.shared.usage(.tabsNewChild, surface: .tabsSheet)
                    onOpenHome(.child(id))
                    finishPresentation()
                }
            },
            copyLink: {
                UIPasteboard.general.string = URLNormalizer.cleanURLForCopy(url)
                showCopyNotice()
            },
            dissolveGroup: {
                guard let live = store.tab(withID: id), live.groupRootID == nil else {
                    organizerError = "Tab không còn khả dụng."
                    return
                }
                let currentSnapshot = store.tabListSnapshot()
                let count = currentSnapshot.childCount(for: id)
                guard count > 0 else {
                    organizerError = "Nhóm này hiện không có tab phụ."
                    return
                }
                dissolveTarget = DissolveTarget(
                    id: id,
                    title: live.title.isEmpty ? currentSnapshot.domain(for: live) : live.title,
                    childCount: count,
                    revision: store.organizerRevision
                )
            }
        )
        .equatable()
        .onAppear { viewport.appeared(id) }
        .onDisappear { viewport.disappeared(id) }
    }
}

private struct TabListRow: View, Equatable {
    let id: UUID
    let url: String
    let isHome: Bool
    let hasTags: Bool
    let hasNote: Bool
    let isSaved: Bool
    let displayTitle: String
    let isActive: Bool
    let isChild: Bool
    let childCount: Int
    let isExpanded: Bool
    let canExpand: Bool
    let select: () -> Void
    let toggle: () -> Void
    let close: (Bool, Bool) -> Void
    let chooseGroup: () -> Void
    let toggleShelf: (Bool) -> Void
    let editNote: () -> Void
    let detach: () -> Void
    let openChild: () -> Void
    let copyLink: () -> Void
    let dissolveGroup: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Actions belong to the same sheet and tab ID. Mutating actions resolve live data.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.url == rhs.url && lhs.isHome == rhs.isHome &&
        lhs.isSaved == rhs.isSaved && lhs.hasNote == rhs.hasNote && lhs.hasTags == rhs.hasTags && lhs.displayTitle == rhs.displayTitle &&
        lhs.isActive == rhs.isActive && lhs.isChild == rhs.isChild &&
        lhs.childCount == rhs.childCount && lhs.isExpanded == rhs.isExpanded &&
        lhs.canExpand == rhs.canExpand
    }

    var body: some View {
        let isParentWithChildren = !isChild && childCount > 0
        return HStack(spacing: 8) {
            if isChild {
                Image(systemName: "arrow.turn.down.right")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.leading, 10)
            }

            Button(action: select) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayTitle)
                        .font(isActive ? .subheadline.bold() : .subheadline)
                        .foregroundColor(isActive ? .green : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(url)
                        .font(.caption2)
                        .foregroundColor(isSaved ? .blue : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isActive ? .isSelected : [])

            if hasNote { indicator("Ghi chú", color: .yellow, action: editNote) }
            if hasTags { indicator("Nhóm thẻ", color: .blue, action: chooseGroup) }

            if isParentWithChildren && !canExpand {
                Text("\(childCount)")
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
            }
            if isParentWithChildren && canExpand {
                Button {
                    let timing = Diagnostics.shared.begin()
                    defer { Diagnostics.shared.end(.tabsGroupToggle, timing) }
                    toggle()
                } label: {
                    HStack(spacing: 3) {
                        Text("\(childCount)")
                            .font(.caption2.bold())
                        Image(systemName: "chevron.right")
                            .font(.caption2.bold())
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isExpanded)
                    }
                    .foregroundColor(isExpanded ? .blue : .primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(isExpanded ? Color.blue.opacity(0.14) : Color(.tertiarySystemFill))
                    .clipShape(Capsule())
                    .frame(minWidth: 38, minHeight: 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
        }
        .listRowInsets(EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 10))
        .listRowBackground(
            Group {
                if isParentWithChildren {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(isActive ? Color.blue.opacity(0.75) : Color.primary.opacity(0.42), lineWidth: 2)
                        )
                        .padding(1)
                } else {
                    Color(.secondarySystemGroupedBackground)
                }
            }
        )
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                close(false, false)
            } label: {
                Label("Đóng", systemImage: isParentWithChildren ? "trash" : "xmark.circle.fill")
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if (isChild || childCount == 0) && !isHome {
                Button {
                    close(true, false)
                } label: {
                    Label("Đã kiểm tra", systemImage: "checkmark.circle.fill")
                }
                .tint(.green)
            }
        }
        .contextMenu {
            Button("Thêm vào nhóm thẻ", systemImage: "folder.badge.plus") {
                Diagnostics.shared.usage(.tabsTagsOpen, surface: .tabsSheet)
                chooseGroup()
            }
            Button("Ghi chú thẻ", systemImage: "note.text") {
                Diagnostics.shared.usage(.tabsNoteOpen, surface: .tabsSheet)
                editNote()
            }
            if !isHome {
                Button(isSaved ? "Xóa khỏi Kho" : "Lưu URL vào Kho") { toggleShelf(isSaved) }
                Button("Đóng & Đã kiểm tra", systemImage: "checkmark.circle") {
                    close(true, true)
                }
                Button("Copy link sạch", systemImage: "doc.on.doc") {
                    copyLink()
                }
            }
            if isChild {
                Button("Tách khỏi tab chính", systemImage: "arrow.up.right.square") {
                    detach()
                }
            } else {
                Button("Mở tab phụ mới", systemImage: "plus.rectangle.on.rectangle") {
                    openChild()
                }
                if childCount > 0 {
                    Button("Rã nhóm", systemImage: "rectangle.split.3x1") {
                        dissolveGroup()
                    }
                    Button("Đóng", systemImage: "trash", role: .destructive) {
                        close(false, false)
                    }
                }
            }
        }
    }

    private func indicator(_ label: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle().fill(color).frame(width: 7, height: 7)
                .frame(width: 44, height: 30)
                .contentShape(MetadataHitArea())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

extension View {
    func tabCloseDialog(_ request: Binding<TabCloseConfirmation?>, store: BrowserStore,
                        onStale: @escaping () -> Void = {}, onClosed: @escaping (TabBranchClose) -> Void = { _ in }) -> some View {
        confirmationDialog(
            "Đóng tab chính này?",
            isPresented: Binding(
                get: { request.wrappedValue != nil },
                set: { if !$0 { request.wrappedValue = nil } }
            ),
            titleVisibility: .visible,
            presenting: request.wrappedValue
        ) { confirmation in
            let complete: (TabBranchClose) -> Void = { choice in
                if store.confirmTabClose(confirmation, choice: choice) { onClosed(choice) } else { onStale() }
            }
            Button("Cả nhánh (\(confirmation.childIDs.count + 1))", role: .destructive) {
                Diagnostics.shared.usage(.tabsBranchClose, surface: .tabsSheet)
                complete(.branch)
            }
            Button("Đôn tab con") {
                Diagnostics.shared.usage(.tabsBranchPromote, surface: .tabsSheet)
                complete(.promote)
            }
            Button("Tách nhóm") {
                Diagnostics.shared.usage(.tabsBranchDissolve, surface: .tabsSheet)
                complete(.dissolve)
            }
            Button("Hủy", role: .cancel) {
                Diagnostics.shared.usage(.tabsClose, surface: .tabsSheet, outcome: .cancel)
            }
        } message: { confirmation in
            if confirmation.checkedURL != nil {
                Text("Tab chính có \(confirmation.childIDs.count) tab phụ. Chỉ tab chính được đánh dấu Đã kiểm tra.")
            } else {
                Text("Tab chính có \(confirmation.childIDs.count) tab phụ. Chọn cách đóng để tránh xóa nhầm.")
            }
        }
    }
}

private struct MetadataHitArea: Shape {
    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: 0, dy: -7))
    }
}
