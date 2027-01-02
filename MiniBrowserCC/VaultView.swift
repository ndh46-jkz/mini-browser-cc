import SwiftUI
import UIKit

@MainActor
final class VaultBackgroundActivity {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init() {
        id = UIApplication.shared.beginBackgroundTask(withName: "MiniCC Vault") { [weak self] in
            DispatchQueue.main.async { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

// The route belongs to the vault, independent of lazy cell and query lifetimes.
final class VaultRoute: ObservableObject {
    enum Viewer: Identifiable {
        case media(VaultMedia)
        case grid(VaultAsset)

        var id: UUID {
            switch self {
            case .media(let item): return item.id
            case .grid(let grid): return grid.id
            }
        }
    }

    @Published var detailID: ResourceID?
    @Published var viewer: Viewer?

    func close() {
        viewer = nil
        detailID = nil
    }
}

struct VaultView: View {
    @StateObject private var route: VaultRoute

    init(store: BrowserStore, page: @escaping () -> PersonalToolsWorkspace.Source?,
         vaultDiscovery: WebController, openSource: @escaping (ExactResourceURL) -> Void,
         route: VaultRoute = VaultRoute()) {
        self.store = store
        self.page = page
        self.vaultDiscovery = vaultDiscovery
        self.openSource = openSource
        _route = StateObject(wrappedValue: route)
    }

    let store: BrowserStore
    let page: () -> PersonalToolsWorkspace.Source?
    let vaultDiscovery: WebController
    let openSource: (ExactResourceURL) -> Void

    @AppStorage("minicc.vault.thumbRatio") private var thumbRatioRaw = VaultThumbRatio.threeToTwo.rawValue
    @State private var rows = [BrowserStore.Shelf]()
    @State private var visibleRows = [BrowserStore.Shelf]()
    @State private var query = ""
    @State private var showSearch = false
    @FocusState private var searchFocused: Bool
    @State private var filterState = VaultFilterState()
    @State private var result = VaultQuery.Result()
    @State private var stats = VaultExtendedStats()
    @State private var order = VaultQuery.Order.latest
    private var seed: UUID { jobs.librarySeed }
    @State private var isSelecting = false
    @State private var chosen = Set<ResourceID>()
    @State private var batchDeletion = [BrowserStore.Shelf]()
    @State private var queryTask: Task<Void, Never>?
    @State private var error: VaultError?
    @State private var draft: BrowserStore.Shelf?
    @State private var source: PersonalToolsWorkspace.Source?
    @State private var loading = true
    @State private var scrollAnchorID: ResourceID?
    @State private var fallbackAnchorID: ResourceID?

    private struct DraftImport: Identifiable {
        let id = UUID()
        let row: BrowserStore.Shelf
        let source: PersonalToolsWorkspace.Source
    }
    private struct QuickEditTarget: Identifiable {
        let id = UUID()
        let row: BrowserStore.Shelf
        let focus: VaultQuickMetadataSheet.InitialFocus
    }

    @State private var importing: DraftImport?
    @State private var quickEditing: QuickEditTarget?
    @State private var pendingReview: ResourceID?
    @State private var deleting: BrowserStore.Shelf?
    @State private var showFilterSheet = false
    @State private var showTagManager = false
    @State private var showStatsSheet = false
    @ObservedObject private var jobs = VaultJobs.shared

    private let quickFilters = ["Tất cả", "Video", "Ảnh", "Lưới", "URL"]
    private let horizontalPadding: CGFloat = 12
    private let gridSpacing: CGFloat = 10

    private var thumbRatio: VaultThumbRatio {
        VaultThumbRatio(rawValue: thumbRatioRaw) ?? .threeToTwo
    }

    private var isFiltering: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            filterState.kind != "Tất cả" ||
            filterState.hasAdvancedActive
    }

    var body: some View {
        let tagMap = Dictionary(uniqueKeysWithValues: store.tagCatalog.map { ($0.id, $0) })

        GeometryReader { geo in
            let usableWidth = max(240, geo.size.width - horizontalPadding * 2 - gridSpacing)
            let cellWidth = (usableWidth / 2).rounded(.down)
            let columns = [
                GridItem(.fixed(cellWidth), spacing: gridSpacing, alignment: .top),
                GridItem(.fixed(cellWidth), spacing: gridSpacing, alignment: .top)
            ]

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if showSearch {
                            VaultInlineSearchBar(
                                text: $query,
                                scope: $filterState.scope,
                                focused: $searchFocused
                            ) {
                                searchFocused = false
                                showSearch = false
                            }
                        }

                        if !jobs.activity.status.isEmpty {
                            VaultJobStatus(store: store)
                                .padding(12)
                                .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(Color(UIColor.separator).opacity(0.24), lineWidth: 0.5)
                                )
                        }

                        if let error {
                            HStack(spacing: 8) {
                                Label(error.message, systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                Spacer()
                                Button("Thử lại", action: refresh)
                                    .font(.caption.weight(.semibold))
                            }
                            .padding(10)
                            .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }

                        if loading {
                            HStack {
                                Spacer()
                                ProgressView("Đang tải Kho…")
                                    .padding(.vertical, 20)
                                Spacer()
                            }
                        } else if let draft, let source {
                            VaultCurrentPageCard(
                                draft: draft,
                                source: source,
                                isLoadingDocument: source.document == nil,
                                onSaveURL: saveCurrentURL,
                                onAddMedia: { importing = DraftImport(row: draft, source: source) },
                                onRetryDocument: reload
                            )
                            .onReceive(vaultDiscovery.objectWillChange) { _ in
                                if source.document == nil {
                                    DispatchQueue.main.async {
                                        if page()?.document != nil { reload() }
                                    }
                                }
                            }
                        }

                        if !rows.isEmpty || !loading {
                            quickFilterStrip
                            summaryAndSortRow
                        }

                        if !loading && rows.isEmpty {
                            emptyVaultCard
                        } else if !loading && visibleRows.isEmpty {
                            emptyFilteredCard
                        } else if !visibleRows.isEmpty {
                            resourceGrid(columns: columns, cellWidth: cellWidth, tagMap: tagMap)
                        }
                    }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.top, 8)
                }
                .background(Color(UIColor.systemGroupedBackground))
                .onChange(of: visibleRows.map(\.id)) { ids in
                    guard let anchor = scrollAnchorID, !ids.contains(anchor),
                          let fallback = fallbackAnchorID, ids.contains(fallback) else { return }
                    DispatchQueue.main.async {
                        proxy.scrollTo(fallback, anchor: .top)
                        scrollAnchorID = fallback
                        fallbackAnchorID = nil
                    }
                }
            }
        }
        .navigationTitle("Kho")
        .navigationBarTitleDisplayMode(.inline)
        // The hub already pushes a view destination. A value push here can
        // unwind that destination and take its registration with it.
        .navigationDestination(isPresented: Binding(
            get: { route.detailID != nil },
            set: { if !$0 { route.close() } }
        )) {
            if let id = route.detailID, let row = rows.first(where: { $0.id == id }) {
                ShelfDetail(
                    store: store,
                    row: row,
                    discovery: source?.pageURL == row.url ? vaultDiscovery : nil,
                    canScan: { source?.pageURL == row.url && source?.matches(page()) == true },
                    openSource: openSource,
                    changed: reload,
                    viewer: $route.viewer
                )
                .id(id)
            } else {
                Text("Mục này không còn trong Kho.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
        .toolbar { toolbarContent }
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                batchActionBar
            }
        }
        .onChange(of: order) { _ in applyFilter() }
        .onChange(of: query) { _ in applyFilter() }
        .onChange(of: filterState) { _ in applyFilter() }
        .onChange(of: jobs.revision) { _ in reload() }
        .onDisappear { queryTask?.cancel() }
        .onAppear { if loading { refresh() } else { reload() } }
        .fullScreenCover(item: $deleting, onDismiss: {
            if let id = pendingReview {
                pendingReview = nil
                openDetail(id)
            }
        }) { row in
            ResourceEraseConfirmSheet(
                row: row,
                isLocked: jobs.activeOwner == row.id,
                alreadyInDetail: false,
                onReview: {
                    deleting = nil
                    pendingReview = row.id
                },
                onConfirm: {
                    deleting = nil
                    store.changeShelf(row, .erase) { result in
                        if case .failure(let failure) = result { error = failure }
                        else { jobs.revision += 1 }
                        reload()
                    }
                }
            )
        }
        .confirmationDialog(
            "Xóa vĩnh viễn \(batchDeletion.count) URL cùng toàn bộ media, thẻ và ghi chú? Giữ tab. Không thể hoàn tác.",
            isPresented: Binding(get: { !batchDeletion.isEmpty }, set: { if !$0 { batchDeletion = [] } }),
            titleVisibility: .visible,
            presenting: batchDeletion
        ) { targetRows in
            Button("Xóa toàn bộ \(targetRows.count) trang", role: .destructive) {
                applyBatch(targetRows, .erase)
            }
            Button("Hủy", role: .cancel) {}
        }
        .sheet(item: $quickEditing) { target in
            VaultQuickMetadataSheet(
                store: store,
                row: target.row,
                initialFocus: target.focus
            ) {
                reload()
            }
        }
        .sheet(isPresented: $showFilterSheet) {
            VaultFilterSheet(
                store: store,
                state: $filterState,
                order: $order,
                availableDomains: stats.domains,
                tagCounts: stats.tagCounts
            ) {
                reshuffleRandom()
            }
        }
        .sheet(isPresented: $showTagManager) {
            VaultTagManagerSheet(
                store: store,
                tagCounts: stats.tagCounts
            ) { deletedTagID in
                if let deletedTagID {
                    filterState.tags.remove(deletedTagID)
                }
                reload()
            }
        }
        .sheet(isPresented: $showStatsSheet) {
            VaultStatsSheet(stats: stats, isFiltering: isFiltering)
        }
        .sheet(item: $importing) { item in
            let draft = item.row
            let source = item.source
            NavigationStack {
                List {
                    VaultJobStatus(store: store)
                    VaultImportView(
                        store: store,
                        row: draft,
                        authorized: { source.matches(page()) },
                        discovery: vaultDiscovery,
                        canScan: { source.matches(page()) }, directType: source.directMediaType
                    )
                }
                .listStyle(.insetGrouped)
                .navigationTitle("Tải media")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(VaultJobs.shared.running ? "Thu nhỏ" : "Xong") {
                            importing = nil
                            reload()
                        }
                    }
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            Button {
                showSearch.toggle()
                if showSearch {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { searchFocused = true }
                } else {
                    searchFocused = false
                }
            } label: {
                Image(systemName: showSearch || !query.isEmpty ? "magnifyingglass.circle.fill" : "magnifyingglass")
            }
            .accessibilityLabel("Tìm kiếm trong Kho")

            Button {
                showFilterSheet = true
            } label: {
                Image(systemName: isFiltering || order != .latest ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }
            .accessibilityLabel("Bộ lọc và sắp xếp")

            Menu {
                Button {
                    showStatsSheet = true
                } label: {
                    Label("Thống kê Kho", systemImage: "chart.bar")
                }
                Button {
                    showTagManager = true
                } label: {
                    Label("Quản lý tag", systemImage: "tag")
                }
                Button {
                    isSelecting.toggle()
                    if !isSelecting { chosen.removeAll() }
                } label: {
                    Label(isSelecting ? "Thoát chọn nhiều" : "Chọn nhiều", systemImage: "checkmark.circle")
                }
                if isFiltering || order != .latest {
                    Divider()
                    Button(role: .destructive) {
                        query = ""
                        filterState.resetFilters()
                        order = .latest
                    } label: {
                        Label("Đặt lại bộ lọc", systemImage: "arrow.counterclockwise")
                    }
                }
                Divider()
                Picker("Tỷ lệ ô ảnh", selection: $thumbRatioRaw) {
                    ForEach(VaultThumbRatio.allCases) { ratio in
                        Text("Tỷ lệ \(ratio.rawValue)").tag(ratio.rawValue)
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("Tùy chọn Kho")
        }
    }

    private func resourceGrid(columns: [GridItem], cellWidth: CGFloat, tagMap: [UUID: TabTag]) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
            ForEach(visibleRows) { row in
                let resolvedTags = (row.metadata.tagIDs ?? []).compactMap { tagMap[$0] }
                let cell = VaultResourceCell(
                    store: store,
                    row: row,
                    representativeID: result.representatives[row.id],
                    totalBytes: stats.rowBytes[row.id] ?? 0,
                    representativeDuration: stats.rowRepresentativeDuration[row.id],
                    resolvedTags: resolvedTags,
                    cellWidth: cellWidth,
                    ratio: thumbRatio,
                    hasMissingFiles: !store.missingVaultFiles.isEmpty && !store.missingVaultFiles.isDisjoint(with: row.ids),
                    isLockedByJob: jobs.activeOwner == row.id,
                    isSelecting: isSelecting,
                    isSelected: chosen.contains(row.id)
                )

                Group {
                    if isSelecting {
                        Button {
                            toggleSelection(row.id)
                        } label: {
                            cell
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button { openDetail(row.id) } label: {
                            cell.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .id(row.id)
                .contextMenu { cellContextMenu(for: row) }
            }
        }
        .padding(.top, 2)
        .padding(.bottom, isSelecting ? 72 : 16)
    }

    @ViewBuilder
    private func cellContextMenu(for row: BrowserStore.Shelf) -> some View {
        Button {
            recordAnchor(for: row.id)
            quickEditing = QuickEditTarget(row: row, focus: .tags)
        } label: {
            Label("Chỉnh tag", systemImage: "tag")
        }
        Button {
            recordAnchor(for: row.id)
            quickEditing = QuickEditTarget(row: row, focus: .note)
        } label: {
            Label("Sửa ghi chú", systemImage: "square.and.pencil")
        }
        Divider()
        Button {
            if !isSelecting { isSelecting = true }
            toggleSelection(row.id)
        } label: {
            Label(chosen.contains(row.id) ? "Bỏ chọn" : "Chọn",
                  systemImage: chosen.contains(row.id) ? "checkmark.circle" : "circle")
        }
        Button {
            openSource(row.url)
        } label: {
            Label("Mở trang gốc", systemImage: "safari")
        }
        Button {
            UIPasteboard.general.string = row.url.rawValue
        } label: {
            Label("Sao chép URL", systemImage: "doc.on.doc")
        }
        Divider()
        Button(role: .destructive) {
            deleting = row
        } label: {
            Label("Xóa khỏi Kho", systemImage: "trash")
        }
        .disabled(jobs.activeOwner == row.id)
    }

    private var quickFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(quickFilters, id: \.self) { item in
                    let selected = filterState.kind == item
                    Button {
                        filterState.kind = item
                    } label: {
                        Text(item)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 7)
                            .background(selected ? Color.accentColor : Color(UIColor.secondarySystemGroupedBackground), in: Capsule())
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .overlay(
                                Capsule()
                                    .strokeBorder(selected ? Color.clear : Color(UIColor.separator).opacity(0.28), lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                }

                if filterState.hasAdvancedActive {
                    Button {
                        filterState.resetFilters()
                        query = ""
                    } label: {
                        Label("Xóa lọc", systemImage: "xmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 1)
        }
    }

    private var summaryAndSortRow: some View {
        HStack(spacing: 8) {
            let count = visibleRows.count
            let bytesText = VaultDisplayFormat.bytes(stats.filtered.summary.bytes)
            HStack(spacing: 4) {
                Text("\(count) trang · \(bytesText)")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if isFiltering {
                    Text("(lọc)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }

            Spacer(minLength: 6)

            if order == .random {
                Button(action: reshuffleRandom) {
                    Label("Xáo lại", systemImage: "shuffle")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
            }

            Menu {
                ForEach(VaultQuery.Order.allCases, id: \.self) { item in
                    Button {
                        order = item
                    } label: {
                        if order == item {
                            Label(item.rawValue, systemImage: "checkmark")
                        } else {
                            Text(item.rawValue)
                        }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(order.rawValue)
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(UIColor.secondarySystemGroupedBackground), in: Capsule())
            }
        }
        .padding(.horizontal, 2)
    }

    private var emptyVaultCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "archivebox")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("Kho cá nhân đang trống")
                .font(.headline)
            Text("Lưu trang web để không mất URL khi đóng tab. Bạn cũng có thể gắn ảnh, video offline và lưới CCCLB cho từng trang.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let draft, let source {
                Button {
                    importing = DraftImport(row: draft, source: source)
                } label: {
                    Label("Bắt đầu với trang hiện tại", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 28)
        .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var emptyFilteredCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text("Không có mục nào khớp bộ lọc hiện tại.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Đặt lại bộ lọc") {
                query = ""
                filterState.resetFilters()
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var batchActionBar: some View {
        let selection = visibleRows.filter { chosen.contains($0.id) }
        let lockedSelected = selection.contains { jobs.activeOwner == $0.id }
        return HStack(spacing: 12) {
            Text("Đã chọn \(selection.count)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
            Spacer()
            Menu {
                if store.tagCatalog.isEmpty {
                    Button("Quản lý / tạo tag…") { showTagManager = true }
                } else {
                    ForEach(store.tagCatalog) { tag in
                        Button {
                            applyBatch(selection, .addTag(tag.id))
                        } label: {
                            Label("Gắn \(tag.name)", systemImage: "tag.fill")
                        }
                    }
                    Divider()
                    ForEach(store.tagCatalog) { tag in
                        Button {
                            applyBatch(selection, .removeTag(tag.id))
                        } label: {
                            Label("Bỏ \(tag.name)", systemImage: "tag.slash")
                        }
                    }
                }
            } label: {
                Label("Tag", systemImage: "tag")
                    .font(.subheadline.weight(.semibold))
            }
            .disabled(selection.isEmpty)

            Button(role: .destructive) {
                batchDeletion = selection
            } label: {
                Label("Xóa", systemImage: "trash")
                    .font(.subheadline.weight(.semibold))
            }
            .disabled(selection.isEmpty || lockedSelected)

            Button("Xong") {
                isSelecting = false
                chosen.removeAll()
            }
            .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func saveCurrentURL() {
        guard let source, source.matches(page()), let intent = store.resourceSaveIntent(for: source.tabID) else {
            error = .stale
            return
        }
        store.saveResource(intent) { result in
            if case .failure = result { error = .catalog }
            else { jobs.revision += 1 }
            reload()
        }
    }

    private func openDetail(_ id: ResourceID) {
        guard route.detailID == nil, store.shelves().contains(where: { $0.id == id }) else { return }
        recordAnchor(for: id)
        route.detailID = id
    }

    private func toggleSelection(_ id: ResourceID) {
        if !chosen.insert(id).inserted { chosen.remove(id) }
    }

    private func recordAnchor(for id: ResourceID) {
        scrollAnchorID = id
        if let idx = visibleRows.firstIndex(where: { $0.id == id }) {
            if idx + 1 < visibleRows.count {
                fallbackAnchorID = visibleRows[idx + 1].id
            } else if idx > 0 {
                fallbackAnchorID = visibleRows[idx - 1].id
            } else {
                fallbackAnchorID = nil
            }
        }
    }

    private func reshuffleRandom() {
        jobs.librarySeed = UUID()
        applyFilter()
    }

    private func applyBatch(_ selection: [BrowserStore.Shelf], _ command: BrowserStore.ShelfBatch) {
        guard let first = selection.first else { return }
        store.changeShelf(first, .batch(selection, command)) { response in
            if case .failure(let issue) = response { error = issue }
            else {
                chosen.removeAll()
                isSelecting = false
                jobs.revision += 1
            }
            reload()
        }
    }

    private func applyFilter() {
        queryTask?.cancel()
        let request = VaultQuery(
            text: query,
            scope: filterState.scope,
            kind: filterState.kind,
            domain: filterState.domain,
            tags: filterState.tags,
            tagMatch: filterState.tagMatch,
            hasNote: filterState.hasNote,
            hasTags: filterState.hasTags,
            duration: filterState.durationRange,
            bytes: filterState.bytesRange,
            saved: filterState.savedRange,
            compressed: filterState.compressed,
            order: order,
            seed: seed
        )
        let names = Dictionary(uniqueKeysWithValues: store.tagCatalog.map { ($0.id, $0.name) })
        let snapshot = rows
        let missing = store.missingVaultFiles
        queryTask = Task { @MainActor in
            if !request.text.isEmpty { try? await Task.sleep(nanoseconds: 100_000_000) }
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .userInitiated) { () -> (VaultQuery.Result, VaultExtendedStats) in
                let evaluated = request.evaluate(snapshot, names: names)
                let computed = VaultExtendedStats.compute(
                    allRows: snapshot,
                    filteredRows: evaluated.rows,
                    representatives: evaluated.representatives,
                    missingFiles: missing
                )
                return (evaluated, computed)
            }
            let (next, nextStats) = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
            guard !Task.isCancelled else { return }
            result = next
            stats = nextStats
            visibleRows = next.rows
            chosen.formIntersection(next.rows.map(\.id))
        }
    }

    private func reload() {
        let current = store.shelves()
        if rows != current {
            rows = current
            // Remove retired IDs immediately, even under a debounced search.
            let live = Set(current.map(\.id))
            visibleRows.removeAll { !live.contains($0.id) }
            chosen.formIntersection(live)
            if chosen.isEmpty && current.isEmpty { isSelecting = false }
            if let id = route.detailID, !live.contains(id) { route.close() }
        }
        source = page()
        draft = source.flatMap { page in
            rows.first { $0.url == page.pageURL } ?? store.newShelf(for: page.tabID, url: page.pageURL)
        }
        applyFilter()
    }

    private func refresh() {
        error = nil
        store.recoverVault { result in
            if case .failure(let failure) = result { error = failure }
            else { jobs.reconcile(store: store) }
            reload()
            loading = false
        }
    }
}

private enum VaultDetailFormat {
    static func bytes(_ value: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, value)), countStyle: .file)
    }

    static func totalBytes(for row: BrowserStore.Shelf) -> Int {
        row.media.reduce(0) { $0 + $1.bytes } + row.grids.reduce(0) { $0 + $1.capture.bytes }
    }
}

private struct ShelfDetailActionTile: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundColor(Color.white.opacity(0.82))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 82, alignment: .leading)
            .padding(12)
            .background(tint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct ShelfDetailMediaTile: View {
    let store: BrowserStore
    let item: VaultMedia
    let cellWidth: CGFloat
    let missing: Bool
    let isSelecting: Bool
    let isSelected: Bool

    private var thumbHeight: CGFloat {
        (cellWidth * 10 / 16).rounded(.down)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                MediaThumb(
                    store: store,
                    item: item,
                    size: CGSize(width: cellWidth, height: thumbHeight),
                    fit: true,
                    cornerRadius: 0,
                    showPlayOverlay: true,
                    maxPixelSize: 384
                )
                .frame(width: cellWidth, height: thumbHeight)
                .background(Color(UIColor.tertiarySystemFill))

                if isSelecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.white)
                        .background(Color.black.opacity(0.35), in: Circle())
                        .padding(6)
                        .accessibilityLabel(isSelected ? "Đã chọn media" : "Chưa chọn media")
                } else if missing {
                    Text("Thiếu tệp")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.red.opacity(0.9), in: Capsule())
                        .padding(6)
                }
            }

            HStack(spacing: 4) {
                Text(metaLabel)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(VaultDetailFormat.bytes(item.bytes))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
        }
        .background(Color(UIColor.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : Color(UIColor.separator).opacity(0.22), lineWidth: isSelected ? 2 : 0.5)
        )
    }

    private var metaLabel: String {
        if let duration = item.duration {
            return "Video · \(VaultFormat.clock(duration))"
        }
        return "Ảnh"
    }
}

private struct ShelfDetailGridTile: View {
    let store: BrowserStore
    let grid: VaultAsset
    let cellWidth: CGFloat
    let missing: Bool
    let isSelecting: Bool
    let isSelected: Bool

    private var thumbHeight: CGFloat {
        (cellWidth * 10 / 16).rounded(.down)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                VaultImage(store: store, asset: grid, maxDimension: 384, cacheThumbnail: true)
                    .frame(width: cellWidth, height: thumbHeight)
                    .background(Color(UIColor.tertiarySystemFill))
                    .clipped()

                if isSelecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.white)
                        .background(Color.black.opacity(0.35), in: Circle())
                        .padding(6)
                        .accessibilityLabel(isSelected ? "Đã chọn media" : "Chưa chọn media")
                } else if missing {
                    Text("Thiếu tệp")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.red.opacity(0.9), in: Capsule())
                        .padding(6)
                }
            }

            HStack(spacing: 4) {
                Text("Lưới · \(grid.capture.validFrames)/\(grid.capture.preset)")
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(VaultDetailFormat.bytes(grid.capture.bytes))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
        }
        .background(Color(UIColor.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : Color(UIColor.separator).opacity(0.22), lineWidth: isSelected ? 2 : 0.5)
        )
    }
}

private struct ShelfDetailURLLinkRow: View {
    let label: String
    let urlString: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 8) {
                Text(verbatim: urlString)
                    .font(.caption2)
                    .foregroundStyle(.blue)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(copied ? "Đã chép" : "Sao chép") {
                    UIPasteboard.general.string = urlString
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
    }
}

private struct ShelfDetailMediaSourceRow: View {
    let store: BrowserStore
    let item: VaultMedia
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                if let locator = item.locator {
                    ShelfDetailURLLinkRow(label: "URL stream / media", urlString: locator.rawValue)
                }
                ShelfDetailURLLinkRow(label: "URL web nguồn", urlString: item.source.rawValue)
            }
            .padding(.top, 6)
        } label: {
            HStack(spacing: 10) {
                MediaThumb(
                    store: store,
                    item: item,
                    size: CGSize(width: 68, height: 44),
                    fit: true,
                    cornerRadius: 7,
                    showPlayOverlay: false,
                    maxPixelSize: 192
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.video ? "Video" : "Ảnh")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    HStack(spacing: 4) {
                        if let duration = item.duration {
                            Text(VaultFormat.clock(duration))
                            Text("·")
                        }
                        Text(VaultDetailFormat.bytes(item.bytes))
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    Text(item.format.rawValue.uppercased())
                        .font(.caption2)
                        .foregroundStyle(.blue)
                }
            }
        }
        .padding(10)
        .background(Color(UIColor.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct ShelfDetailGridSourceRow: View {
    let store: BrowserStore
    let grid: VaultAsset
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                if let locator = grid.capture.locator {
                    ShelfDetailURLLinkRow(label: "Nguồn lấy khung", urlString: locator.rawValue)
                }
                ShelfDetailURLLinkRow(label: "URL web nguồn", urlString: grid.capture.source.rawValue)
            }
            .padding(.top, 6)
        } label: {
            HStack(spacing: 10) {
                VaultImage(store: store, asset: grid, maxDimension: 192, cacheThumbnail: true)
                    .frame(width: 68, height: 44)
                    .background(Color(UIColor.tertiarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ảnh CCCLB")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text("\(grid.capture.validFrames)/\(grid.capture.preset) khung · \(VaultDetailFormat.bytes(grid.capture.bytes))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("Nguồn lấy khung")
                        .font(.caption2)
                        .foregroundStyle(.blue)
                }
            }
        }
        .padding(10)
        .background(Color(UIColor.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct MergeProposal: Identifiable {
    let source: BrowserStore.Shelf
    let target: BrowserStore.Shelf
    let plan: BrowserStore.MergePreview
    var id: ResourceID { target.id }
}

private struct MergePreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let source: BrowserStore.Shelf
    let proposal: MergeProposal
    let tagCatalog: [TabTag]
    let onConfirm: () -> Void

    private var tagMap: [UUID: String] {
        Dictionary(uniqueKeysWithValues: tagCatalog.map { ($0.id, $0.name) })
    }

    private func tagNames(for metadata: ResourceMetadata) -> [String] {
        (metadata.tagIDs ?? []).compactMap { tagMap[$0] }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    resourceCard(
                        badge: "Trang chuyển đi",
                        badgeColor: .secondary,
                        row: source
                    )

                    HStack {
                        Spacer()
                        Image(systemName: "arrow.down")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.blue)
                        Spacer()
                    }

                    resourceCard(
                        badge: "URL được giữ lại",
                        badgeColor: .blue,
                        row: proposal.target
                    )

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Sau khi gộp")
                            .font(.subheadline.weight(.semibold))

                        Divider()

                        let mergedTags = tagNames(for: proposal.plan.metadata)
                        HStack {
                            statBlock(label: "Media", value: "\(proposal.plan.count)")
                            Spacer()
                            statBlock(label: "Dung lượng", value: VaultDetailFormat.bytes(proposal.plan.bytes))
                            Spacer()
                            statBlock(label: "Thẻ", value: "\(mergedTags.count)")
                        }

                        if !mergedTags.isEmpty {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], alignment: .leading, spacing: 6) {
                                ForEach(mergedTags, id: \.self) { name in
                                    Text(name)
                                        .font(.caption2.weight(.medium))
                                        .lineLimit(1)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(Color(UIColor.tertiarySystemFill), in: Capsule())
                                }
                            }
                        }

                        Divider()

                        if let primaryNote = proposal.plan.metadata.note, !primaryNote.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Ghi chú chính")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(verbatim: primaryNote)
                                    .font(.subheadline)
                            }
                        }

                        if !proposal.plan.metadata.alternateNotes.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Ghi chú bổ sung (\(proposal.plan.metadata.alternateNotes.count))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                ForEach(Array(proposal.plan.metadata.alternateNotes.enumerated()), id: \.offset) { entry in
                                    Text(verbatim: entry.element)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .padding(14)
                    .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    Button(role: .destructive) {
                        onConfirm()
                    } label: {
                        Text("Xác nhận gộp")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 46)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)

                    Text("Mục cũ không còn đứng riêng trong Kho. Media, xuất xứ từng media và ghi chú được giữ lại. Không thể hoàn tác.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
            }
            .background(Color(UIColor.systemGroupedBackground))
            .navigationTitle("Gộp trang")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { dismiss() }
                }
            }
        }
    }

    private func resourceCard(badge: String, badgeColor: Color, row: BrowserStore.Shelf) -> some View {
        let info = VaultFormat.hostAndTail(for: row.url.rawValue)
        let tags = tagNames(for: row.metadata)
        return VStack(alignment: .leading, spacing: 6) {
            Text(badge)
                .font(.caption.weight(.semibold))
                .foregroundStyle(badgeColor)
            Text(info.tail != info.host ? "\(info.host)/\(info.tail)" : info.host)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            Text(verbatim: row.url.rawValue)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Text("\(row.ids.count) media · \(VaultDetailFormat.bytes(VaultDetailFormat.totalBytes(for: row)))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            if !tags.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(tags, id: \.self) { name in
                        Text(name)
                            .font(.caption2)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(UIColor.tertiarySystemFill), in: Capsule())
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func statBlock(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
        }
    }
}

struct ResourceEraseConfirmSheet: View {
    @Environment(\.dismiss) private var dismiss
    let row: BrowserStore.Shelf
    let isLocked: Bool
    let alreadyInDetail: Bool
    let onReview: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Spacer(minLength: 12)

                Image(systemName: "trash.circle.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.red)

                VStack(spacing: 8) {
                    Text("Xóa toàn bộ trang khỏi Kho?")
                        .font(.title3.weight(.bold))
                        .multilineTextAlignment(.center)
                    Text("Hành động này xóa vĩnh viễn URL, liên kết thẻ, ghi chú và toàn bộ \(row.ids.count) media (bao gồm bản ghi thiếu tệp). Tab trình duyệt và danh sách thẻ chung vẫn được giữ nguyên. Không thể hoàn tác.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("URL đích")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(verbatim: row.url.rawValue)
                        .font(.caption)
                        .foregroundStyle(.blue)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                    Text("\(row.ids.count) media · \(VaultDetailFormat.bytes(VaultDetailFormat.totalBytes(for: row)))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                }
                .padding(14)
                .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                if isLocked {
                    Label("Trang này đang có tác vụ Kho khóa. Chờ tác vụ hoàn tất trước khi xóa.", systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                }

                Spacer(minLength: 12)

                VStack(spacing: 10) {
                    Button {
                        if alreadyInDetail {
                            dismiss()
                        } else {
                            onReview()
                        }
                    } label: {
                        Text("Vào Kho xem lại")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 46)
                    }
                    .buttonStyle(.bordered)

                    Button(role: .destructive) {
                        onConfirm()
                    } label: {
                        Text("Xóa toàn bộ")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 46)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(isLocked)

                    Button("Hủy", role: .cancel) {
                        dismiss()
                    }
                    .font(.body)
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .padding(20)
            .background(Color(UIColor.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct ShelfDetail: View {
    @Environment(\.dismiss) private var dismiss
    let store: BrowserStore
    @State var row: BrowserStore.Shelf
    let discovery: WebController?
    let canScan: () -> Bool
    let openSource: (ExactResourceURL) -> Void
    let changed: () -> Void

    @ObservedObject private var jobs = VaultJobs.shared
    @State private var address = ""
    @State private var selected = Set<UUID>()
    @State private var isSelecting = false
    @State private var mediaFilter = "Tất cả"
    @State private var action: BrowserStore.ShelfAction?
    @State private var confirm = false
    @State private var message = ""
    @State private var busy = false
    @State private var problem: VaultError?
    @State private var targets = [BrowserStore.Shelf]()
    @State private var showSourceInfo = false
    @State private var showManagePage = false
    @State private var showMetadataEditor = false
    @Binding var viewer: VaultRoute.Viewer?
    var presentedByShortcut = false
    @State private var confirmedErase: BrowserStore.Shelf?
    @Environment(\.mediaRoutes) private var routes
    @State private var showImportSheet = false
    @State private var showCapture = false
    @State private var pickerMode: TargetPickerMode?
    @State private var mergePlan: MergeProposal?
    @State private var erasingRow: BrowserStore.Shelf?

    private enum TargetPickerMode: Identifiable {
        case move, merge
        var id: Int { self == .move ? 1 : 2 }
    }

    private let downloaderTint = Color(red: 70 / 255, green: 86 / 255, blue: 160 / 255)
    private let ccclbTint = Color(red: 148 / 255, green: 119 / 255, blue: 82 / 255)

    private var filteredMedia: [VaultMedia] {
        row.media.reversed().filter {
            switch mediaFilter {
            case "Video": return $0.video
            case "Ảnh": return !$0.video
            case "Lưới": return false
            default: return true
            }
        }
    }

    private var filteredGrids: [VaultAsset] {
        row.grids.reversed().filter { _ in
            mediaFilter == "Tất cả" || mediaFilter == "Lưới"
        }
    }

    private var attachedTags: [TabTag] {
        let ids = Set(row.metadata.tagIDs ?? [])
        return store.tagCatalog.filter { ids.contains($0.id) }
    }

    var body: some View {
        let info = VaultFormat.hostAndTail(for: row.url.rawValue)

        GeometryReader { geo in
            let horizontalPadding: CGFloat = 14
            let gridSpacing: CGFloat = 9
            let usableWidth = max(240, geo.size.width - horizontalPadding * 2 - gridSpacing)
            let cellWidth = (usableWidth / 2).rounded(.down)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if !jobs.activity.status.isEmpty {
                        VaultJobStatus(store: store)
                            .padding(12)
                            .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    if let problem {
                        Label(problem.message, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    headerSection(host: info.host)

                    toolTilesSection

                    mediaSection(cellWidth: cellWidth, gridSpacing: gridSpacing)

                    notesAndTagsCard

                    sourceInfoCard

                    managePageCard
                }
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, 12)
            }
            .background(Color(UIColor.systemGroupedBackground))
        }
        .navigationTitle("Chi tiết")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        openSource(row.url)
                    } label: {
                        Label("Mở trang nguồn", systemImage: "safari")
                    }
                    Button {
                        showMetadataEditor = true
                    } label: {
                        Label("Sửa ghi chú và thẻ", systemImage: "square.and.pencil")
                    }
                    Button {
                        showImportSheet = true
                    } label: {
                        Label("Thêm media", systemImage: "plus")
                    }
                    Divider()
                    Button(role: .destructive) {
                        erasingRow = row
                    } label: {
                        Label("Xóa trang khỏi Kho", systemImage: "trash")
                    }
                    .disabled(jobs.activeOwner == row.id)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Tùy chọn trang")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting && !selected.isEmpty {
                selectionBar
            }
        }
        .disabled(busy)
        .task { if address.isEmpty { reset() } }
        .onChange(of: jobs.revision) { _ in
            let current = store.shelves()
            guard let fresh = current.first(where: { $0.id == row.id }) else {
                if presentedByShortcut { dismiss() } else { changed() }
                return
            }
            targets = current.filter { $0.id != row.id }
            if let viewer, !fresh.ids.contains(viewer.id) { self.viewer = nil }
            guard fresh != row else { return }
            if fresh.metadata == row.metadata && fresh.url == row.url {
                row = fresh
                selected.formIntersection(fresh.ids)
            } else {
                problem = .stale
            }
        }
        .sheet(isPresented: $showMetadataEditor) {
            VaultQuickMetadataSheet(
                store: store,
                row: row,
                initialFocus: .note
            ) {
                reload()
            }
        }
        .sheet(item: $viewer) { selection in
            NavigationStack {
                Group {
                    switch selection {
                    case .media(let item):
                        LocalMediaDetail(store: store, row: row, item: item, openSource: openSource)
                    case .grid(let grid):
                        CCCLBGridDetail(store: store, grid: grid, openSource: openSource)
                    }
                }
                .toolbar { Button("Xong") { viewer = nil } }
            }
        }
        .sheet(isPresented: $showCapture) {
            NavigationStack { MediaDestination(store: store, row: row, capture: true) }
        }
        .sheet(isPresented: $showImportSheet, onDismiss: reload) {
            NavigationStack {
                if routes != nil {
                    MediaDestination(store: store, row: row, capture: false)
                } else {
                    List {
                        VaultJobStatus(store: store)
                        VaultImportView(store: store, row: row, discovery: discovery, canScan: canScan)
                    }
                    .listStyle(.insetGrouped)
                    .navigationTitle("Tải media")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(VaultJobs.shared.running ? "Thu nhỏ" : "Xong") {
                                showImportSheet = false
                                reload()
                            }
                        }
                    }
                }
            }
        }
        .sheet(item: $pickerMode) { mode in
            TargetResourcePickerSheet(
                title: mode == .move ? "Chuyển \(selected.count) mục đến…" : "Gộp trang vào…",
                targets: targets
            ) { target in
                pickerMode = nil
                if mode == .move {
                    apply(.move(selected, target))
                    isSelecting = false
                    selected.removeAll()
                } else {
                    merge(target)
                }
            }
        }
        .sheet(item: $mergePlan) { proposal in
            MergePreviewSheet(
                source: proposal.source,
                proposal: proposal,
                tagCatalog: store.tagCatalog
            ) {
                mergePlan = nil
                apply(.merge(proposal.target), on: proposal.source)
            }
        }
        .fullScreenCover(item: $erasingRow, onDismiss: {
            if let targetRow = confirmedErase {
                confirmedErase = nil
                apply(.erase, on: targetRow)
            }
        }) { targetRow in
            ResourceEraseConfirmSheet(
                row: targetRow,
                isLocked: jobs.activeOwner == targetRow.id,
                alreadyInDetail: true,
                onReview: { erasingRow = nil },
                onConfirm: {
                    confirmedErase = targetRow
                    erasingRow = nil
                }
            )
        }
        .confirmationDialog(message, isPresented: $confirm, titleVisibility: .visible) {
            Button("Xác nhận", role: .destructive) { if let action { apply(action) } }
            Button("Hủy", role: .cancel) {}
        }
    }

    private func headerSection(host: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(host)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                if let note = row.metadata.note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Text("\(row.ids.count) media · \(VaultDetailFormat.bytes(VaultDetailFormat.totalBytes(for: row)))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 9) {
                Button {
                    openSource(row.url)
                } label: {
                    Label("Mở trang nguồn", systemImage: "safari")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 42)
                }
                .buttonStyle(.bordered)

                Button {
                    showImportSheet = true
                } label: {
                    Label("Thêm media", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 42)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var toolTilesSection: some View {
        HStack(spacing: 9) {
            ShelfDetailActionTile(
                title: "Tải media",
                subtitle: "Nguồn trực tiếp / nhập",
                systemImage: "arrow.down.circle.fill",
                tint: downloaderTint
            ) {
                showImportSheet = true
            }

            if routes != nil {
                ShelfDetailActionTile(
                    title: "CCCLB",
                    subtitle: "Lấy khung từ trang",
                    systemImage: "square.grid.2x2.fill",
                    tint: ccclbTint
                ) {
                    showCapture = true
                }
            }
        }
    }

    private func mediaSection(cellWidth: CGFloat, gridSpacing: CGFloat) -> some View {
        let columns = [
            GridItem(.fixed(cellWidth), spacing: gridSpacing, alignment: .top),
            GridItem(.fixed(cellWidth), spacing: gridSpacing, alignment: .top)
        ]

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Media · \(row.ids.count)")
                    .font(.subheadline.weight(.bold))
                Spacer()
                if !row.ids.isEmpty {
                    Button(isSelecting ? "Xong" : "Chọn") {
                        isSelecting.toggle()
                        if !isSelecting { selected.removeAll() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(.blue)
                }
            }

            if !row.media.isEmpty && !row.grids.isEmpty {
                Picker("Hiển thị", selection: $mediaFilter) {
                    Text("Tất cả").tag("Tất cả")
                    Text("Video").tag("Video")
                    Text("Ảnh").tag("Ảnh")
                    Text("Lưới").tag("Lưới")
                }
                .pickerStyle(.segmented)
            }

            if row.ids.isEmpty {
                VStack(spacing: 8) {
                    Text("Chưa có media")
                        .font(.subheadline.weight(.semibold))
                    Text("Trang URL này vẫn được lưu trong Kho. Dùng Tải media hoặc CCCLB phía trên để thêm media bất cứ lúc nào.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
                .padding(.horizontal, 12)
                .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                LazyVGrid(columns: columns, spacing: gridSpacing) {
                    ForEach(filteredMedia) { item in
                        mediaTileCell(item, cellWidth: cellWidth)
                    }
                    ForEach(filteredGrids) { grid in
                        gridTileCell(grid, cellWidth: cellWidth)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func mediaTileCell(_ item: VaultMedia, cellWidth: CGFloat) -> some View {
        let missing = store.missingVaultFiles.contains(item.id)
        let toggle = {
            if !selected.insert(item.id).inserted { selected.remove(item.id) }
        }
        let tile = ShelfDetailMediaTile(
            store: store,
            item: item,
            cellWidth: cellWidth,
            missing: missing,
            isSelecting: isSelecting,
            isSelected: selected.contains(item.id)
        )
        Group {
            if isSelecting {
                Button(action: toggle) { tile }
                    .buttonStyle(.plain)
            } else {
                Button { viewer = .media(item) } label: { tile.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
            }
        }
        .contextMenu {
            Button("Xem và xuất") { viewer = .media(item) }
            Button("Chuyển đến trang khác…") {
                selected = [item.id]
                pickerMode = .move
            }
            .disabled(jobs.activeOwner == row.id || targets.isEmpty)
            if let link = item.locator {
                Button("Sao chép URL nguồn") {
                    UIPasteboard.general.string = link.rawValue
                }
            } else {
                Button("Sao chép URL web nguồn") {
                    UIPasteboard.general.string = item.source.rawValue
                }
            }
            Button("Xóa riêng mục này", role: .destructive) {
                ask(.remove([item.id]), "Xóa vĩnh viễn mục này? Giữ trang, ghi chú và các mục khác.")
            }
            .disabled(jobs.activeOwner == row.id)
        }
    }

    @ViewBuilder
    private func gridTileCell(_ grid: VaultAsset, cellWidth: CGFloat) -> some View {
        let missing = store.missingVaultFiles.contains(grid.id)
        let toggle = {
            if !selected.insert(grid.id).inserted { selected.remove(grid.id) }
        }
        let tile = ShelfDetailGridTile(
            store: store,
            grid: grid,
            cellWidth: cellWidth,
            missing: missing,
            isSelecting: isSelecting,
            isSelected: selected.contains(grid.id)
        )
        Group {
            if isSelecting {
                Button(action: toggle) { tile }
                    .buttonStyle(.plain)
            } else {
                Button { viewer = .grid(grid) } label: { tile.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
            }
        }
        .contextMenu {
            Button("Xem và xuất") { viewer = .grid(grid) }
            Button("Chuyển đến trang khác…") {
                selected = [grid.id]
                pickerMode = .move
            }
            .disabled(jobs.activeOwner == row.id || targets.isEmpty)
            Button("Sao chép URL nguồn") {
                UIPasteboard.general.string = (grid.capture.locator ?? grid.capture.source).rawValue
            }
            Button("Xóa riêng mục này", role: .destructive) {
                ask(.remove([grid.id]), "Xóa vĩnh viễn mục này? Giữ trang, ghi chú và các mục khác.")
            }
            .disabled(jobs.activeOwner == row.id)
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 10) {
            Text("Đã chọn \(selected.count)")
                .font(.subheadline.weight(.semibold))
            Spacer()
            Button {
                pickerMode = .move
            } label: {
                Label("Chuyển", systemImage: "folder")
            }
            .buttonStyle(.bordered)
            .disabled(targets.isEmpty || jobs.activeOwner == row.id)

            Button(role: .destructive) {
                ask(.remove(selected), "Xóa vĩnh viễn \(selected.count) mục media? Nếu tệp bị thiếu, chỉ xóa bản ghi đã chọn. Giữ trang và ghi chú. Không thể hoàn tác.")
            } label: {
                Label("Xóa", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(jobs.activeOwner == row.id)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(UIColor.secondarySystemGroupedBackground))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color(UIColor.separator).opacity(0.35))
                .frame(height: 0.5)
        }
    }

    private var notesAndTagsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Ghi chú và thẻ")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Button("Sửa") {
                    showMetadataEditor = true
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if let note = row.metadata.note, !note.isEmpty {
                Text(verbatim: note)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } else {
                Text("Chưa có ghi chú.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !row.metadata.alternateNotes.isEmpty {
                DisclosureGroup("Ghi chú bổ sung (\(row.metadata.alternateNotes.count))") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(row.metadata.alternateNotes.enumerated()), id: \.offset) { entry in
                            Text(verbatim: entry.element)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if !attachedTags.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(attachedTags) { tag in
                        Text(tag.name)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(UIColor.tertiarySystemFill), in: Capsule())
                    }
                }
            } else {
                Text("Chưa gắn thẻ.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var sourceInfoCard: some View {
        DisclosureGroup(isExpanded: $showSourceInfo) {
            VStack(alignment: .leading, spacing: 10) {
                Divider()
                ShelfDetailURLLinkRow(label: "URL web chính", urlString: row.url.rawValue)

                if !row.ids.isEmpty {
                    Divider()
                    Text("Nguồn của từng media")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    ForEach(row.media.reversed()) { item in
                        ShelfDetailMediaSourceRow(store: store, item: item)
                    }
                    ForEach(row.grids.reversed()) { grid in
                        ShelfDetailGridSourceRow(store: store, grid: grid)
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            Label("Thông tin nguồn", systemImage: "info.circle")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.primary)
        }
        .padding(14)
        .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var managePageCard: some View {
        DisclosureGroup(isExpanded: $showManagePage) {
            VStack(alignment: .leading, spacing: 12) {
                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Đổi URL trang")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Đổi URL trang", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.caption)
                        .padding(10)
                        .background(Color(UIColor.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    if let target = targets.first(where: { $0.url == ExactResourceURL(address) }) {
                        Button("URL đã tồn tại · Gộp vào mục này…") { merge(target) }
                            .font(.caption.weight(.semibold))
                    } else if !address.utf8.elementsEqual(row.url.rawValue.utf8) {
                        if store.metadata(for: ExactResourceURL(address)) != nil {
                            Text("URL đích có ghi chú hoặc thẻ tạm. Lưu URL đích rồi gộp để giữ cả hai.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Button("Lưu URL mới") { apply(.rename(ExactResourceURL(address))) }
                                .font(.caption.weight(.semibold))
                        }
                    }
                }

                Divider()

                Button {
                    pickerMode = .merge
                } label: {
                    Label("Gộp trang vào mục khác…", systemImage: "arrow.triangle.merge")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(targets.isEmpty)

                Divider()

                Button(role: .destructive) {
                    erasingRow = row
                } label: {
                    Label("Xóa trang khỏi Kho", systemImage: "trash")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 8)
            .disabled(jobs.activeOwner == row.id)
        } label: {
            Text("Quản lý trang")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.primary)
        }
        .padding(14)
        .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func ask(_ next: BrowserStore.ShelfAction, _ text: String) {
        action = next
        message = text
        confirm = true
    }

    private func merge(_ target: BrowserStore.Shelf) {
        do {
            let snapshot = row
            let plan = try store.mergePreview(snapshot, into: target)
            mergePlan = MergeProposal(source: snapshot, target: target, plan: plan)
        } catch { problem = (error as? VaultError) ?? .invalid }
    }

    private func reset() {
        targets = store.shelves().filter { $0.id != row.id }
        address = row.url.rawValue
        selected.removeAll()
    }

    private func reload() {
        changed()
        guard let fresh = store.shelves().first(where: { $0.id == row.id }) else {
            if presentedByShortcut { dismiss() }
            return
        }
        targets = store.shelves().filter { $0.id != row.id }
        if row.url != fresh.url { address = fresh.url.rawValue }
        row = fresh
        selected.formIntersection(fresh.ids)
    }

    private func apply(_ change: BrowserStore.ShelfAction, on targetRow: BrowserStore.Shelf? = nil) {
        let snapshot = targetRow ?? row
        busy = true
        problem = nil
        store.changeShelf(snapshot, change) { result in
            busy = false
            if case .success = result { jobs.revision += 1 }
            if case .failure(let error) = result {
                problem = error
                if error == .invalid { return }
            }
            reload()
        }
    }
}

struct TargetResourcePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let targets: [BrowserStore.Shelf]
    let onSelect: (BrowserStore.Shelf) -> Void
    @State private var search = ""

    private var filtered: [BrowserStore.Shelf] {
        let needle = BrowserStore.Shelf.fold(search.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return targets }
        return targets.filter {
            $0.searchText(tags: [:]).contains(needle)
        }
    }

    var body: some View {
        NavigationStack {
            List(filtered) { target in
                let info = VaultFormat.hostAndTail(for: target.url.rawValue)
                Button {
                    onSelect(target)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(info.host)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.blue)
                        if info.tail != info.host {
                            Text(info.tail)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        if let note = target.metadata.note, !note.isEmpty {
                            Text(note)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "Tìm trang đích")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { dismiss() }
                }
            }
        }
    }
}

private struct CCCLBGridDetail: View {
    let store: BrowserStore
    let grid: VaultAsset
    let openSource: (ExactResourceURL) -> Void
    @State private var showInfo = false

    var body: some View {
        List {
            Section {
                VaultImage(store: store, asset: grid, maxDimension: 4096)
                    .frame(maxWidth: .infinity)
                    .listRowInsets(EdgeInsets())
            }

            Section {
                HStack {
                    Text("Khung xác minh")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(grid.capture.validFrames)/\(grid.capture.preset)")
                        .fontWeight(.semibold)
                }
                Button {
                    openSource(grid.capture.source)
                } label: {
                    Label("Về trang nguồn", systemImage: "safari")
                }
                DisclosureGroup("Thông tin URL nguồn", isExpanded: $showInfo) {
                    Text(verbatim: grid.capture.source.rawValue)
                        .font(.caption2)
                        .textSelection(.enabled)
                    if let locator = grid.capture.locator {
                        Text(verbatim: locator.rawValue)
                            .font(.caption2)
                            .textSelection(.enabled)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Lưới CCCLB")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct VaultImage: View {
    private struct Key: Equatable {
        let assetID: UUID
        let maxDimension: Int
    }

    let asset: VaultAsset
    let maxDimension: Int
    let readImage: (VaultAsset) async throws -> Data
    var cacheThumbnail: Bool = false
    @State private var zoom = false
    @State private var loaded: (Key, UIImage)?
    @State private var failed: (Key, VaultError)?

    init(store: BrowserStore, asset: VaultAsset, maxDimension: Int, cacheThumbnail: Bool = false) {
        self.init(asset: asset, maxDimension: maxDimension, readImage: store.readVaultImage, cacheThumbnail: cacheThumbnail)
    }

    init(asset: VaultAsset, maxDimension: Int, readImage: @escaping (VaultAsset) async throws -> Data, cacheThumbnail: Bool = false) {
        self.asset = asset
        self.maxDimension = maxDimension
        self.readImage = readImage
        self.cacheThumbnail = cacheThumbnail
    }

    var body: some View {
        let key = Key(assetID: asset.id, maxDimension: maxDimension)
        ZStack {
            if let (loadedKey, image) = loaded, loadedKey == key {
                let picture = Image(uiImage: image).resizable().scaledToFit()
                    .accessibilityLabel("Ảnh lưới khung hình video")
                if maxDimension >= 4096 {
                    picture.onTapGesture { zoom = true }
                        .fullScreenCover(isPresented: $zoom) { ZoomPhoto(image: image) }
                } else {
                    picture.allowsHitTesting(false)
                }
            } else if let (failedKey, error) = failed, failedKey == key {
                if maxDimension > 192 {
                    Label(error.message, systemImage: "exclamationmark.triangle")
                } else {
                    Image(systemName: "exclamationmark.triangle")
                }
            } else {
                ProgressView()
            }
        }
        .task(id: key) {
            guard loaded?.0 != key else { return }
            if failed?.0 == key { failed = nil }
            let useCache = cacheThumbnail && maxDimension <= 512
            if useCache, let cached = await VaultImageDecoder.shared.cachedImage(id: asset.id, maxDimension: maxDimension) {
                guard !Task.isCancelled else { return }
                loaded = (key, cached)
                return
            }
            do {
                try Task.checkCancellation()
                let jpeg = try await readImage(asset)
                try Task.checkCancellation()
                let frame = try await VaultImageDecoder.shared.decode(jpeg, maxDimension: maxDimension)
                try Task.checkCancellation()
                let image = UIImage(cgImage: frame)
                if useCache {
                    let cost = frame.bytesPerRow * frame.height
                    await VaultImageDecoder.shared.store(image, id: asset.id, maxDimension: maxDimension, cost: cost)
                }
                loaded = (key, image)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                failed = (key, error as? VaultError ?? .storage)
            }
        }
    }
}

private final class VaultGridThumbCache {
    static let shared = VaultGridThumbCache()
    private let cache = NSCache<NSString, UIImage>()
    private var memoryObserver: NSObjectProtocol?

    private init() {
        cache.countLimit = 60
        cache.totalCostLimit = 10 * 1024 * 1024
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.cache.removeAllObjects()
        }
    }

    deinit {
        if let memoryObserver {
            NotificationCenter.default.removeObserver(memoryObserver)
        }
    }

    private func key(_ id: UUID, maxDimension: Int) -> NSString {
        "\(id.uuidString)_\(maxDimension)" as NSString
    }

    func image(id: UUID, maxDimension: Int) -> UIImage? {
        cache.object(forKey: key(id, maxDimension: maxDimension))
    }

    func store(_ image: UIImage, id: UUID, maxDimension: Int, cost: Int) {
        cache.setObject(image, forKey: key(id, maxDimension: maxDimension), cost: max(1, cost))
    }
}

private actor VaultImageDecoder {
    static let shared = VaultImageDecoder()

    func cachedImage(id: UUID, maxDimension: Int) -> UIImage? {
        VaultGridThumbCache.shared.image(id: id, maxDimension: maxDimension)
    }

    func store(_ image: UIImage, id: UUID, maxDimension: Int, cost: Int) {
        VaultGridThumbCache.shared.store(image, id: id, maxDimension: maxDimension, cost: cost)
    }

    func decode(_ jpeg: Data, maxDimension: Int) throws -> CGImage {
        try Task.checkCancellation()
        let timing = Diagnostics.shared.begin()
        defer { Diagnostics.shared.end(.vaultDecode, timing) }
        guard let frame = CCCLBImage.thumbnail(jpeg, maxDimension: maxDimension) else { throw VaultError.damaged }
        return frame
    }
}

// Shared confirmation for the browser and tab list. Keep the original
// catalog snapshot for compare-and-swap, even if the tab later navigates.
final class ShelfShortcut: ObservableObject {
    @Published var deleting: BrowserStore.Shelf?
    var pendingReview: ResourceID?
    @Published var reviewing: BrowserStore.Shelf?
    @Published var error: String?

    func toggle(_ id: UUID, expected: ExactResourceURL, saved: Bool, store: BrowserStore) {
        guard let intent = store.resourceSaveIntent(for: id), intent.url == expected,
              saved == (store.resourceReference(for: expected) != nil) else {
            error = VaultError.stale.message
            return
        }
        if saved {
            deleting = store.shelves().first { $0.url == expected }
        } else {
            store.saveResource(intent) { [weak self] result in
                if case .failure = result { self?.error = "Không lưu được URL. Kiểm tra trang và dung lượng." }
            }
        }
    }
}

struct ShelfShortcutPresenter: ViewModifier {
    @ObservedObject var action: ShelfShortcut
    let store: BrowserStore
    @ObservedObject private var jobs = VaultJobs.shared

    @State private var viewer: VaultRoute.Viewer?

    init(action: ShelfShortcut, store: BrowserStore) {
        self.action = action
        self.store = store
    }

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $action.deleting, onDismiss: {
                if let id = action.pendingReview {
                    action.pendingReview = nil
                    action.reviewing = store.shelves().first { $0.id == id }
                }
            }) { row in
                ResourceEraseConfirmSheet(
                    row: row,
                    isLocked: jobs.activeOwner == row.id,
                    alreadyInDetail: false,
                    onReview: {
                        action.deleting = nil
                        action.pendingReview = row.id
                    },
                    onConfirm: {
                        action.deleting = nil
                        store.changeShelf(row, .erase) { result in
                            if case .failure(let error) = result { action.error = error.message }
                            jobs.revision += 1
                        }
                    }
                )
            }
            .alert("Kho", isPresented: Binding(get: { action.error != nil }, set: { if !$0 { action.error = nil } })) {
                Button("Đóng") {}
            } message: { Text(action.error ?? "") }
            .sheet(item: $action.reviewing, onDismiss: { viewer = nil }) { row in
                NavigationStack {
                    ShelfDetail(store: store, row: row, discovery: nil, canScan: { false },
                                openSource: { url in
                                    if store.openVaultSource(url) { action.reviewing = nil }
                                }, changed: {}, viewer: $viewer, presentedByShortcut: true)
                        .toolbar { Button("Xong") { action.reviewing = nil } }
                }
            }
    }
}
