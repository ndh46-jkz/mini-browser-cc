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

enum TabFilterSection: String, CaseIterable, Identifiable {
    case all = "Tất cả"
    case group = "Nhóm thẻ"
    case domain = "Domain"
    var id: String { rawValue }
}

/// Bảng chọn nhóm thẻ tùy chỉnh (dùng chung cho nhấn giữ thanh URL & nhấn giữ thẻ tab).
struct GroupPickerSheet: View {
    @ObservedObject var store: BrowserStore
    let tab: BrowserTab
    var onDone: ((String) -> Void)? = nil
    @Environment(\.dismiss) var dismiss
    @State private var newGroupName = ""

    private var currentGroup: String? {
        store.tabs.first(where: { $0.id == tab.id })?.groupTag
    }

    var body: some View {
        NavigationView {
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

                if !store.availableGroups.isEmpty {
                    Section("Nhóm có sẵn") {
                        ForEach(store.availableGroups, id: \.self) { group in
                            Button {
                                store.assignGroup(group, to: tab.id)
                                onDone?("Đã thêm vào \"\(group)\"")
                                dismiss()
                            } label: {
                                HStack {
                                    Text(group)
                                        .foregroundColor(.primary)
                                    Spacer()
                                    if currentGroup?.caseInsensitiveCompare(group) == .orderedSame {
                                        Image(systemName: "checkmark")
                                            .foregroundColor(.blue)
                                            .font(.subheadline.bold())
                                    }
                                }
                            }
                        }
                    }
                }

                if let existing = currentGroup, !existing.isEmpty {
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
struct TabsSheet: View {
    @ObservedObject var store: BrowserStore
    var liveTabIDs: Set<UUID> = []
    var activePiPTabID: UUID? = nil
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var scenePhase
    @State private var searchText = ""
    @State private var filterSection: TabFilterSection = .all
    @State private var selectedChip: String = ""
    @State private var collapsedParents: Set<UUID> = []
    @State private var groupTargetTab: BrowserTab?
    @State private var confirmCloseParent: BrowserTab?
    @State private var didInitExpand = false
    /// Hàng đợi ẩn tạm tab (LIFO batch để Hoàn tác cả nhánh hoặc từng thẻ mà không bị khựng WKWebView giữa chừng)
    @State private var pendingDeleteBatches: [[UUID]] = []

    private var pendingDeletedIDs: Set<UUID> {
        Set(pendingDeleteBatches.flatMap { $0 })
    }

    private func stageDelete(_ ids: [UUID]) {
        let filtered = ids.filter { !pendingDeletedIDs.contains($0) }
        guard !filtered.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.easeOut(duration: 0.16)) {
            pendingDeleteBatches.append(filtered)
        }
    }

    private func undoLastDelete() {
        guard !pendingDeleteBatches.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
            _ = pendingDeleteBatches.removeLast()
        }
    }

    private func commitPendingDeletes() {
        let allIDs = pendingDeleteBatches.flatMap { $0 }
        guard !allIDs.isEmpty else { return }
        pendingDeleteBatches.removeAll()
        store.closeTabsBatch(allIDs)
    }

    private func visibleChildren(of parentID: UUID) -> [BrowserTab] {
        let hidden = pendingDeletedIDs
        return store.childTabs(of: parentID)
            .filter { !hidden.contains($0.id) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private struct TabCluster: Identifiable {
        let root: BrowserTab
        let children: [BrowserTab]
        let latestAt: Date
        let hasActive: Bool
        var id: UUID { root.id }
    }

    private var activeRootID: UUID? {
        guard let active = store.activeTab else { return nil }
        return store.groupRootID(for: active)
    }

    private var openDomains: [String] {
        var result: [String] = []
        var seen = Set<String>()
        let hidden = pendingDeletedIDs
        for tab in store.tabs where !tab.isHome && !hidden.contains(tab.id) {
            let d = tab.domain
            if seen.insert(d).inserted {
                result.append(d)
            }
        }
        return result.sorted()
    }

    private var chipOptions: [String] {
        switch filterSection {
        case .all: return []
        case .group: return store.activeTabGroups
        case .domain: return openDomains
        }
    }

    private var sortedClusters: [TabCluster] {
        let hidden = pendingDeletedIDs
        let visibleTabs = hidden.isEmpty ? store.tabs : store.tabs.filter { !hidden.contains($0.id) }
        let tabIDs = Set(visibleTabs.map { $0.id })

        var roots: [BrowserTab] = []
        roots.reserveCapacity(visibleTabs.count)
        var childrenByRoot: [UUID: [BrowserTab]] = [:]

        for tab in visibleTabs {
            if let rootID = tab.groupRootID, tabIDs.contains(rootID) {
                childrenByRoot[rootID, default: []].append(tab)
            } else {
                roots.append(tab)
            }
        }

        let activeID = store.activeTabID
        let currentRootID = activeRootID

        var clusters: [TabCluster] = []
        clusters.reserveCapacity(roots.count)
        for root in roots {
            let children = (childrenByRoot[root.id] ?? []).sorted { $0.createdAt > $1.createdAt }
            let latestAt = children.reduce(root.createdAt) { max($0, $1.createdAt) }
            let hasActive = (root.id == currentRootID) || (root.id == activeID) || children.contains(where: { $0.id == activeID })
            clusters.append(TabCluster(root: root, children: children, latestAt: latestAt, hasActive: hasActive))
        }

        if filterSection == .group, !selectedChip.isEmpty {
            clusters = clusters.filter { cluster in
                let rootMatch = cluster.root.groupTag?.caseInsensitiveCompare(selectedChip) == .orderedSame
                let childMatch = cluster.children.contains { $0.groupTag?.caseInsensitiveCompare(selectedChip) == .orderedSame }
                return rootMatch || childMatch
            }
        } else if filterSection == .domain, !selectedChip.isEmpty {
            clusters = clusters.filter { cluster in
                cluster.root.domain == selectedChip || cluster.children.contains { $0.domain == selectedChip }
            }
        }

        return clusters.sorted { lhs, rhs in
            if lhs.hasActive != rhs.hasActive { return lhs.hasActive }
            return lhs.latestAt > rhs.latestAt
        }
    }

    var body: some View {
        let dupCount = store.duplicateTabCount
        let clusters = searchText.isEmpty ? sortedClusters : []
        return NavigationView {
            List {
                if dupCount > 0 {
                    Button {
                        commitPendingDeletes()
                        _ = store.removeDuplicateTabs(liveTabIDs: liveTabIDs, activePiPTabID: activePiPTabID)
                    } label: {
                        Label("Dọn \(dupCount) tab trùng (ưu tiên giữ PiP & trong hệ thống)", systemImage: "sparkles")
                            .foregroundColor(.orange)
                            .font(.subheadline.weight(.semibold))
                    }
                }

                if searchText.isEmpty {
                    filterHeaderSection
                }

                if !searchText.isEmpty {
                    let hidden = pendingDeletedIDs
                    let matched = store.tabs
                        .filter {
                            !hidden.contains($0.id) && (
                                $0.title.localizedCaseInsensitiveContains(searchText) ||
                                $0.urlString.localizedCaseInsensitiveContains(searchText) ||
                                ($0.groupTag?.localizedCaseInsensitiveContains(searchText) == true)
                            )
                        }
                        .sorted { $0.createdAt > $1.createdAt }
                    Section("Kết quả tìm kiếm (\(matched.count))") {
                        ForEach(matched) { tab in
                            tabRow(tab, isChild: tab.groupRootID != nil, childCount: 0, isExpanded: false)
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
                        let isExpanded = !collapsedParents.contains(cluster.root.id)
                        Section {
                            tabRow(cluster.root, isChild: false, childCount: cluster.children.count, isExpanded: isExpanded)
                            if isExpanded {
                                ForEach(cluster.children) { child in
                                    tabRow(child, isChild: true, childCount: 0, isExpanded: false)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .compactSectionSpacing()
            .searchable(text: $searchText, prompt: "Tìm tab…")
            .onAppear {
                if !didInitExpand {
                    didInitExpand = true
                    // Mặc định thu gọn tất cả cụm, CHỈ bung cụm tab mẹ đang mở (tính 1 vòng O(N) không sắp xếp lại)
                    collapsedParents = Set(clusters.filter { !$0.hasActive }.map { $0.root.id })
                }
            }
            .onDisappear {
                commitPendingDeletes()
            }
            .onChange(of: scenePhase) { phase in
                if phase == .background {
                    commitPendingDeletes()
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !pendingDeleteBatches.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "trash.slash")
                            .foregroundColor(.white.opacity(0.9))
                        Text("Đã ẩn \(pendingDeletedIDs.count) thẻ")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                        Spacer()
                        Button("Hoàn tác") {
                            undoLastDelete()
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
            .confirmationDialog(
                "Đóng tab mẹ này?",
                isPresented: Binding(
                    get: { confirmCloseParent != nil },
                    set: { if !$0 { confirmCloseParent = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let parent = confirmCloseParent {
                    let children = visibleChildren(of: parent.id)
                    let count = children.count
                    Button("Cả nhánh (\(count + 1))", role: .destructive) {
                        stageDelete([parent.id] + children.map { $0.id })
                        confirmCloseParent = nil
                    }
                    Button("Đôn tab con") {
                        stageDelete([parent.id])
                        confirmCloseParent = nil
                    }
                    Button("Rã nhánh") {
                        commitPendingDeletes()
                        store.closeParentAndDissolveBranch(parent.id)
                        confirmCloseParent = nil
                    }
                    Button("Hủy", role: .cancel) {
                        confirmCloseParent = nil
                    }
                }
            } message: {
                if let parent = confirmCloseParent {
                    let count = visibleChildren(of: parent.id).count
                    Text("Tab mẹ đang chứa \(count) tab con. Chọn cách đóng để tránh xóa nhầm.")
                }
            }
            .navigationTitle("Tab (\(max(0, store.tabs.count - pendingDeletedIDs.count)))")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Tab mới") {
                        commitPendingDeletes()
                        store.openNewTab(urlString: URLNormalizer.homeURL, title: "Trang chủ", activate: true, groupRootID: nil)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Xong") {
                        commitPendingDeletes()
                        dismiss()
                    }
                }
            }
            .sheet(item: $groupTargetTab) { tab in
                GroupPickerSheet(store: store, tab: tab)
            }
        }
    }

    private var filterHeaderSection: some View {
        Section {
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
                    selectedChip = chipOptions.first ?? ""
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

    private func tabRow(_ tab: BrowserTab, isChild: Bool, childCount: Int, isExpanded: Bool) -> some View {
        let isActive = store.activeTabID == tab.id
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

            Button {
                commitPendingDeletes()
                store.activeTabID = tab.id
                dismiss()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tab.title.isEmpty ? tab.domain : tab.title)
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

            if isParentWithChildren {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        if collapsedParents.contains(tab.id) {
                            collapsedParents.remove(tab.id)
                        } else {
                            collapsedParents.insert(tab.id)
                        }
                    }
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
            if isChild || childCount == 0 {
                Button(role: .destructive) {
                    stageDelete([tab.id])
                } label: {
                    Label("Đóng", systemImage: "xmark.circle.fill")
                }
            } else {
                Button(role: .destructive) {
                    confirmCloseParent = tab
                } label: {
                    Label("Đóng", systemImage: "trash")
                }
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if (isChild || childCount == 0) && !tab.isHome {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    store.closeAndMarkCheckedImmediate(tab)
                } label: {
                    Label("Đã check", systemImage: "checkmark.circle.fill")
                }
                .tint(.green)
            }
        }
        .contextMenu {
            Button("Thêm vào nhóm thẻ", systemImage: "folder.badge.plus") {
                groupTargetTab = tab
            }
            if !tab.isHome {
                Button("Đóng & Đã check", systemImage: "checkmark.circle") {
                    store.closeAndMarkCheckedImmediate(tab)
                    dismiss()
                }
                Button("Copy link sạch", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = URLNormalizer.cleanURLForCopy(tab.urlString)
                }
            }
            if isChild {
                Button("Tách khỏi tab mẹ", systemImage: "arrow.up.right.square") {
                    store.detachChildTab(tab.id)
                }
            } else {
                let childrenCount = store.childTabs(of: tab.id).count
                Button("Mở tab con mới", systemImage: "plus.rectangle.on.rectangle") {
                    store.openNewTab(urlString: URLNormalizer.homeURL, title: "Trang chủ", activate: true, groupRootID: tab.id)
                    dismiss()
                }
                if childrenCount > 0 {
                    Button("Copy toàn bộ URL của nhánh", systemImage: "doc.on.doc.fill") {
                        UIPasteboard.general.string = store.exportGroupURLs(rootID: tab.id)
                    }
                    Button("Đóng", systemImage: "trash", role: .destructive) {
                        confirmCloseParent = tab
                    }
                }
            }
        }
    }
}
