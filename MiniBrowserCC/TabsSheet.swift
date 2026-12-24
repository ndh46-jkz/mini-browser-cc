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

/// Bảng chọn nhóm thẻ tùy chỉnh (dùng chung cho nhấn giữ thanh URL & nhấn giữ thẻ tab).
struct GroupPickerSheet: View {
    @ObservedObject var store: BrowserStore
    let tab: BrowserTab
    var onDone: ((String) -> Void)? = nil
    @Environment(\.dismiss) var dismiss
    @State private var newGroupName = ""

    private var currentGroup: String? {
        store.tab(withID: tab.id)?.groupTag
    }

    var body: some View {
        let groups = store.availableGroups
        let selectedGroup = currentGroup
        return NavigationView {
            List {
                Section("Tạo nhóm mới") {
                    HStack(spacing: 8) {
                        TextField("Nhập tên nhóm…", text: $newGroupName)
                            .submitLabel(.done)
                            .onSubmit { saveNewGroup() }
                        Button("Thêm") {
                            saveNewGroup()
                        }
                        .disabled(newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if !groups.isEmpty {
                    Section("Nhóm có sẵn") {
                        ForEach(groups, id: \.self) { group in
                            Button {
                                store.assignGroup(group, to: tab.id)
                                onDone?("Đã thêm vào \"\(group)\"")
                                dismiss()
                            } label: {
                                HStack {
                                    Text(group)
                                        .foregroundColor(.primary)
                                    Spacer()
                                    if selectedGroup?.caseInsensitiveCompare(group) == .orderedSame {
                                        Image(systemName: "checkmark")
                                            .foregroundColor(.blue)
                                            .font(.subheadline.bold())
                                    }
                                }
                            }
                        }
                    }
                }

                if let existing = selectedGroup, !existing.isEmpty {
                    Section {
                        Button("Bỏ khỏi nhóm \"\(existing)\"", role: .destructive) {
                            store.assignGroup(nil, to: tab.id)
                            onDone?("Đã bỏ khỏi nhóm")
                            dismiss()
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Thêm vào nhóm thẻ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }

    private func saveNewGroup() {
        let trimmed = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.assignGroup(trimmed, to: tab.id)
        onDone?("Đã thêm vào \"\(trimmed)\"")
        dismiss()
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
    @State private var groupTargetTab: BrowserTab?
    @State private var closeConfirmation: TabCloseConfirmation?
    @State private var dismissAfterClose = false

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
            ? TabListSnapshot.flatRows(in: snapshot.clusters(filter: filterSection, chip: chip, activeRootID: nil),
                                       collapsed: collapsed).map(\.id)
            : snapshot.search(searchText).map(\.id)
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
        if !clusters.contains(where: { $0.id == root }) {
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

    private func requestClose(_ tab: BrowserTab, markChecked: Bool = false, dismissOnClose: Bool = false) {
        guard let live = store.tab(withID: tab.id) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            closeConfirmation = store.requestTabClose(tab.id, checkedURL: markChecked ? live.urlString : nil,
                                                     undoable: true)
        }
        dismissAfterClose = dismissOnClose
        if dismissOnClose && closeConfirmation == nil { finishPresentation() }
    }

    private func chipOptions(for section: TabFilterSection, in snapshot: TabListSnapshot) -> [String] {
        switch section {
        case .all: return []
        case .group: return snapshot.groups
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
            ? TabListSnapshot.flatRows(
                in: snapshot.clusters(filter: filterSection, chip: chip, activeRootID: nil),
                collapsed: collapsed
            )
            : []
        return NavigationView {
            ScrollViewReader { proxy in
                List {
                    if let session = store.transientSession, !session.isPresented {
                        Button("Quay lại tab đang xem tạm") {
                            if store.resumeTransient(session.id) {
                                onResumeTransient()
                                finishPresentation()
                            }
                        }
                    }
                    if dupCount > 0 {
                        Button {
                            store.commitPendingTabCloses()
                            _ = store.removeDuplicateTabs(liveTabIDs: webPool.liveTabIDs, activePiPTabID: webPool.activePiPTabID)
                        } label: {
                            Label("Dọn \(dupCount) tab trùng (ưu tiên giữ PiP & trong hệ thống)", systemImage: "sparkles")
                                .foregroundColor(.orange)
                                .font(.subheadline.weight(.semibold))
                        }
                    }

                    if searchText.isEmpty {
                        filterHeaderSection(snapshot, chip: chip)
                    }

                    if !searchText.isEmpty {
                        Section("Kết quả tìm kiếm (\(matched.count))") {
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
                    guard groupTargetTab == nil else { return }
                    if !viewport.finished {
                        let ids = searchText.isEmpty ? flatRows.map(\.id) : matched.map(\.id)
                        savePosition(snapshot: snapshot, rows: ids, chip: chip)
                    }
                    copyTask?.cancel()
                }
                .searchable(text: $searchText, prompt: "Tìm tab…")
                .onChange(of: searchText) { input in
                    Diagnostics.shared.count(.tabsSearchAction)
                    Diagnostics.shared.configure([.searchActive: input.isEmpty ? 0 : 1])
                }
                .overlay(alignment: .bottom) {
                    UndoFeedback(store: store, state: store.contentFeedback, surface: .tabs(feedbackID),
                                 showCopy: copyNotice)
                }
                .tabCloseDialog($closeConfirmation, store: store) { choice in
                    if dismissAfterClose && choice != .promote { finishPresentation() }
                }
                .navigationTitle("Tab (\(snapshot.count))")
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("Tab mới") {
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
                .sheet(item: $groupTargetTab) { tab in
                    GroupPickerSheet(store: store, tab: tab)
                }
            }
        }
    }

    private func filterHeaderSection(_ snapshot: TabListSnapshot, chip: String) -> some View {
        let chipOptions = chipOptions(for: filterSection, in: snapshot)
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
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(chipOptions, id: \.self) { option in
                                let isSelected = (chip == option)
                                Button {
                                    selectedChip = option
                                } label: {
                                    Text(option)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(isSelected ? Color.blue : Color(.tertiarySystemFill))
                                        .foregroundColor(isSelected ? .white : .primary)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private func tabRow(_ tab: BrowserTab, in snapshot: TabListSnapshot, isChild: Bool,
                        childCount: Int, isExpanded: Bool, canExpand: Bool = true) -> some View {
        TabListRow(
            tab: tab,
            displayTitle: tab.title.isEmpty ? snapshot.domain(for: tab) : tab.title,
            isActive: store.presentedTabID == tab.id,
            isChild: isChild, childCount: childCount, isExpanded: isExpanded, canExpand: canExpand,
            select: {
                store.commitPendingTabCloses()
                if let live = store.tab(withID: tab.id), store.selectTab(tab.id) { onSelect(live) }
                finishPresentation()
            },
            toggle: {
                if collapsed.contains(tab.id) { collapsed.remove(tab.id) }
                else { collapsed.insert(tab.id) }
            },
            close: { checked, dismissOnClose in
                requestClose(tab, markChecked: checked, dismissOnClose: dismissOnClose)
            },
            chooseGroup: {
                if let live = store.tab(withID: tab.id) { groupTargetTab = live }
            },
            detach: {
                store.commitPendingTabCloses()
                store.detachChildTab(tab.id)
            },
            openChild: {
                store.commitPendingTabCloses()
                if store.tab(withID: tab.id) != nil {
                    onOpenHome(.child(tab.id))
                    finishPresentation()
                }
            },
            copyLink: {
                UIPasteboard.general.string = URLNormalizer.cleanURLForCopy(tab.urlString)
                showCopyNotice()
            },
            copyBranch: {
                UIPasteboard.general.string = store.tabListSnapshot().exportGroupURLs(rootID: tab.id)
                showCopyNotice()
            }
        )
        .equatable()
        .onAppear { viewport.appeared(tab.id) }
        .onDisappear { viewport.disappeared(tab.id) }
    }
}

private struct TabListRow: View, Equatable {
    let tab: BrowserTab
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
    let detach: () -> Void
    let openChild: () -> Void
    let copyLink: () -> Void
    let copyBranch: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Actions belong to the same sheet and tab ID. Mutating actions resolve live data.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tab.id == rhs.tab.id && lhs.tab.urlString == rhs.tab.urlString &&
        lhs.tab.groupTag == rhs.tab.groupTag && lhs.displayTitle == rhs.displayTitle &&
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
            if isActive {
                Circle()
                    .fill(Color.blue)
                    .frame(width: 7, height: 7)
            }

            Button(action: select) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayTitle)
                        .font(isActive ? .subheadline.bold() : .subheadline)
                        .foregroundColor(isActive ? .blue : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(tab.urlString)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let group = tab.groupTag, !group.isEmpty {
                Text(group)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.orange)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .lineLimit(1)
                    .frame(maxWidth: 100, alignment: .trailing)
            }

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
            if (isChild || childCount == 0) && !tab.isHome {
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
                chooseGroup()
            }
            if !tab.isHome {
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
                    Button("Copy toàn bộ URL của nhánh", systemImage: "doc.on.doc.fill") {
                        copyBranch()
                    }
                    Button("Đóng", systemImage: "trash", role: .destructive) {
                        close(false, false)
                    }
                }
            }
        }
    }
}


extension View {
    func tabCloseDialog(_ request: Binding<TabCloseConfirmation?>, store: BrowserStore,
                        onClosed: @escaping (TabBranchClose) -> Void = { _ in }) -> some View {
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
                if store.confirmTabClose(confirmation, choice: choice) { onClosed(choice) }
            }
            Button("Cả nhánh (\(confirmation.childIDs.count + 1))", role: .destructive) { complete(.branch) }
            Button("Đôn tab con") { complete(.promote) }
            Button("Tách nhóm") { complete(.dissolve) }
            Button("Hủy", role: .cancel) {}
        } message: { confirmation in
            if confirmation.checkedURL != nil {
                Text("Tab chính có \(confirmation.childIDs.count) tab phụ. Chỉ tab chính được đánh dấu Đã kiểm tra.")
            } else {
                Text("Tab chính có \(confirmation.childIDs.count) tab phụ. Chọn cách đóng để tránh xóa nhầm.")
            }
        }
    }
}
