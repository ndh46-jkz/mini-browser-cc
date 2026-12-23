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

/// Trình quản lý Tab v0.2.4:
/// - Giữ giao diện `.insetGrouped` gốc của iOS.
/// - Mặc định sắp theo thời gian mới mở (`createdAt`) lên đầu; tab con luôn đi cùng tab mẹ.
/// - Nhóm chứa tab đang mở tự bung ra, kéo lên đầu và đánh dấu bằng chấm xanh (không hiện chữ "Đang mở").
/// - Thanh lọc gom 2 mục lớn: Nhóm thẻ | Domain (kèm Tất cả).
/// - Không có `#id`, không có trái tim Yêu thích, không có nút `⋯` trên thẻ tab (chỉ nhấn giữ).
/// - Tên nhóm nằm ở cuối bên phải (trước mũi tên gập / nút `×`); tiêu đề & URL dài tự cắt `…` cách một khoảng.
private final class TabSheetExpansion: ObservableObject {
    @Published private(set) var collapsed: Set<UUID>

    init(store: BrowserStore) {
        let snapshot = store.tabListSnapshot()
        let activeRoot = store.tabListActiveRootID(in: snapshot)
        collapsed = Set(snapshot.clusters.lazy.filter { $0.id != activeRoot }.map(\.id))
    }

    func toggle(_ id: UUID) {
        if collapsed.contains(id) { collapsed.remove(id) }
        else { collapsed.insert(id) }
    }
}

struct TabsSheet: View {
    let store: BrowserStore
    @ObservedObject private var listChanges: TabListChanges
    @StateObject private var expansion: TabSheetExpansion
    let webPool: WebViewPool
    @Environment(\.dismiss) var dismiss
    @State private var searchText = ""
    @State private var filterSection: TabFilterSection = .all
    @State private var selectedChip: String = ""
    @State private var groupTargetTab: BrowserTab?
    @State private var closeConfirmation: TabCloseConfirmation?
    @State private var dismissAfterClose = false
    private var pendingDeletedIDs: Set<UUID> { store.pendingDeletedIDs }

    init(store: BrowserStore, webPool: WebViewPool) {
        self.store = store
        self.webPool = webPool
        _listChanges = ObservedObject(wrappedValue: store.tabListChanges)
        _expansion = StateObject(wrappedValue: TabSheetExpansion(store: store))
    }

    private func requestClose(_ tab: BrowserTab, markChecked: Bool = false, dismissOnClose: Bool = false) {
        guard let live = store.tab(withID: tab.id) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.easeOut(duration: 0.16)) {
            closeConfirmation = store.requestTabClose(tab.id, checkedURL: markChecked ? live.urlString : nil,
                                                     staged: !markChecked)
        }
        dismissAfterClose = dismissOnClose
        if dismissOnClose && closeConfirmation == nil { dismiss() }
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
        let clusters = searchText.isEmpty
            ? snapshot.clusters(filter: filterSection, chip: selectedChip, activeRootID: store.tabListActiveRootID(in: snapshot))
            : []
        return NavigationView {
            List {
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
                    filterHeaderSection(snapshot)
                }

                if !searchText.isEmpty {
                    let matched = snapshot.search(searchText)
                    Section("Kết quả tìm kiếm (\(matched.count))") {
                        ForEach(matched) { tab in
                            tabRow(tab, in: snapshot, isChild: tab.groupRootID != nil, childCount: snapshot.childCount(for: tab.id), isExpanded: false, canExpand: false)
                        }
                    }
                } else if clusters.isEmpty {
                    Text(filterSection == .group ? "Chưa có thẻ nào trong nhóm này." : "Không có thẻ nào khớp.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 20)
                } else {
                    ForEach(clusters) { cluster in
                        let isExpanded = !expansion.collapsed.contains(cluster.root.id)
                        Section {
                            tabRow(cluster.root, in: snapshot, isChild: false, childCount: cluster.children.count, isExpanded: isExpanded)
                            if isExpanded {
                                ForEach(cluster.children) { child in
                                    tabRow(child, in: snapshot, isChild: true, childCount: 0, isExpanded: false)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .compactSectionSpacing()
            .searchable(text: $searchText, prompt: "Tìm tab…")
            .onChange(of: searchText) { input in
                Diagnostics.shared.count(.tabsSearchAction)
                Diagnostics.shared.configure([.searchActive: input.isEmpty ? 0 : 1])
            }
            .safeAreaInset(edge: .bottom) {
                if !pendingDeletedIDs.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "trash.slash")
                            .foregroundColor(.white.opacity(0.9))
                        Text("Đã ẩn \(pendingDeletedIDs.count) thẻ")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                        Spacer()
                        Button("Hoàn tác") {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                                store.undoPendingTabClose()
                            }
                        }
                        .font(.subheadline.bold())
                        .foregroundColor(.yellow)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Color(white: 0.16).opacity(0.96))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .tabCloseDialog($closeConfirmation, store: store) { choice in
                if dismissAfterClose && choice != .promote { dismiss() }
            }
            .navigationTitle("Tab (\(snapshot.count))")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Tab mới") {
                        store.commitPendingTabCloses()
                        store.openNewTab(urlString: URLNormalizer.homeURL, title: "Trang chủ", activate: true, groupRootID: nil)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Xong") {
                        store.commitPendingTabCloses()
                        dismiss()
                    }
                }
            }
            .sheet(item: $groupTargetTab) { tab in
                GroupPickerSheet(store: store, tab: tab)
            }
        }
    }

    private func filterHeaderSection(_ snapshot: TabListSnapshot) -> some View {
        let chipOptions = chipOptions(for: filterSection, in: snapshot)
        return Section {
            Picker("Bộ lọc", selection: $filterSection) {
                ForEach(TabFilterSection.allCases) { sec in
                    Text(sec.rawValue).tag(sec)
                }
            }
            .pickerStyle(.segmented)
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
                                let isSelected = (selectedChip == option)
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
            isActive: store.activeTabID == tab.id,
            isChild: isChild, childCount: childCount, isExpanded: isExpanded, canExpand: canExpand,
            select: {
                store.commitPendingTabCloses()
                if store.tab(withID: tab.id) != nil { store.selectTab(tab.id) }
                dismiss()
            },
            toggle: { expansion.toggle(tab.id) },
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
                if let live = store.tab(withID: tab.id) {
                    store.openChildTab(urlString: URLNormalizer.homeURL, from: live)
                    dismiss()
                }
            },
            copyBranch: {
                UIPasteboard.general.string = store.tabListSnapshot().exportGroupURLs(rootID: tab.id)
            }
        )
        .equatable()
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
    let copyBranch: () -> Void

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
                    withAnimation(.easeInOut(duration: 0.18)) { toggle() }
                } label: {
                    HStack(spacing: 3) {
                        Text("\(childCount)")
                            .font(.caption2.bold())
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption2.bold())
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
                    Label("Đã check", systemImage: "checkmark.circle.fill")
                }
                .tint(.green)
            }
        }
        .contextMenu {
            Button("Thêm vào nhóm thẻ", systemImage: "folder.badge.plus") {
                chooseGroup()
            }
            if !tab.isHome {
                Button("Đóng & Đã check", systemImage: "checkmark.circle") {
                    close(true, true)
                }
                Button("Copy link sạch", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = URLNormalizer.cleanURLForCopy(tab.urlString)
                }
            }
            if isChild {
                Button("Tách khỏi tab mẹ", systemImage: "arrow.up.right.square") {
                    detach()
                }
            } else {
                Button("Mở tab con mới", systemImage: "plus.rectangle.on.rectangle") {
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
            "Đóng tab mẹ này?",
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
            Button("Rã nhánh") { complete(.dissolve) }
            Button("Hủy", role: .cancel) {}
        } message: { confirmation in
            if confirmation.checkedURL != nil {
                Text("Tab mẹ có \(confirmation.childIDs.count) tab con. Chỉ tab mẹ được đánh dấu Đã check.")
            } else {
                Text("Tab mẹ có \(confirmation.childIDs.count) tab con. Chọn cách đóng để tránh xóa nhầm.")
            }
        }
    }
}
