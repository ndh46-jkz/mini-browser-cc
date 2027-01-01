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

struct VaultView: View {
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
    @State private var reviewing: BrowserStore.Shelf?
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
        .navigationDestination(for: ResourceID.self) { id in
            if let row = rows.first(where: { $0.id == id }) ?? store.shelves().first(where: { $0.id == id }) {
                ShelfDetail(
                    store: store,
                    row: row,
                    discovery: source?.pageURL == row.url ? vaultDiscovery : nil,
                    canScan: { source?.pageURL == row.url && source?.matches(page()) == true },
                    openSource: openSource,
                    changed: reload
                )
                .onAppear { recordAnchor(for: id) }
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
        .alert("Xóa toàn bộ trang khỏi Kho?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { row in
            Button("Vào Kho xem lại") { reviewing = row }
            Button("Xóa toàn bộ", role: .destructive) {
                store.changeShelf(row, .erase) { result in
                    if case .failure(let failure) = result { error = failure }
                    reload()
                }
            }
            Button("Hủy", role: .cancel) {}
        } message: { row in
            Text(verbatim: "\(row.url.rawValue)\nXóa cả ghi chú, liên kết thẻ và \(row.ids.count) media. Giữ tab. Không thể hoàn tác.")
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
        .sheet(item: $reviewing) { row in
            NavigationStack {
                ShelfDetail(store: store, row: row, discovery: vaultDiscovery,
                            canScan: { source?.pageURL == row.url && source?.matches(page()) == true },
                            openSource: openSource, changed: reload)
                    .toolbar { Button("Xong") { reviewing = nil } }
            }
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
                .navigationTitle("Lưu media vào Kho")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Xong") {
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
                        NavigationLink(value: row.id) {
                            cell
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
            reload()
        }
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
        rows = store.shelves()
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
    @State private var note = ""
    @State private var tagName = ""
    @State private var tags = Set<UUID>()
    @State private var selected = Set<UUID>()
    @State private var isSelecting = false
    @State private var mediaFilter = "Tất cả"
    @State private var action: BrowserStore.ShelfAction?
    @State private var confirm = false
    @State private var message = ""
    @State private var busy = false
    @State private var problem: VaultError?
    @State private var targets = [BrowserStore.Shelf]()
    @State private var showFullURL = false
    @State private var inspecting: VaultMedia?
    @State private var inspectingGrid: VaultAsset?
    @Environment(\.mediaRoutes) private var routes
    @State private var showImportSheet = false
    @State private var showCapture = false
    @State private var pickerMode: TargetPickerMode?

    private enum TargetPickerMode: Identifiable {
        case move, merge
        var id: Int { self == .move ? 1 : 2 }
    }

    var body: some View {
        let info = VaultFormat.hostAndTail(for: row.url.rawValue)
        let filteredMedia = row.media.reversed().filter {
            switch mediaFilter {
            case "Video": return $0.video
            case "Ảnh": return !$0.video
            case "Lưới": return false
            default: return true
            }
        }
        let filteredGrids = row.grids.reversed().filter { _ in
            mediaFilter == "Tất cả" || mediaFilter == "Lưới"
        }

        List {
            VaultJobStatus(store: store)

            if let problem {
                Section {
                    Label(problem.message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }

            if routes != nil {
                Button("CCCLB") { showCapture = true }
            }
            // Header / Source Card
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text(info.host)
                        .font(.headline)
                        .foregroundStyle(.blue)
                        .lineLimit(2)

                    if info.tail != info.host {
                        Text(info.tail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    HStack(spacing: 10) {
                        Button {
                            openSource(row.url)
                        } label: {
                            Label("Mở trang nguồn", systemImage: "safari")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            showImportSheet = true
                        } label: {
                            Label("Thêm media", systemImage: "plus")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.bordered)
                    }

                    DisclosureGroup("Xem URL đầy đủ", isExpanded: $showFullURL) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: row.url.rawValue)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                            Button {
                                UIPasteboard.general.string = row.url.rawValue
                            } label: {
                                Label("Sao chép URL", systemImage: "doc.on.doc")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.top, 4)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            // Media section
            Section {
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
                        Text("Trang này chưa có ảnh, video hoặc lưới CCCLB.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Thêm ảnh / tải video") { showImportSheet = true }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                } else {
                    ForEach(filteredMedia) { item in
                        HStack(spacing: 10) {
                            if isSelecting { selectButton(item.id) }
                            NavigationLink {
                                LocalMediaDetail(store: store, row: row, item: item, openSource: openSource)
                            } label: {
                                HStack(spacing: 12) {
                                    MediaThumb(store: store, item: item, size: CGSize(width: 68, height: 50))
                                    VStack(alignment: .leading, spacing: 3) {
                                        if store.missingVaultFiles.contains(item.id) {
                                            Text("Thiếu tệp").foregroundStyle(.red)
                                        }
                                        Text(item.video ? "Video" : "Ảnh")
                                            .font(.subheadline.weight(.semibold))
                                        HStack(spacing: 6) {
                                            if let duration = item.duration {
                                                Text(VaultFormat.clock(duration))
                                            }
                                            Text(ByteCountFormatter.string(fromByteCount: Int64(item.bytes), countStyle: .file))
                                        }
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .contextMenu {
                            Button("Xem và xuất") { inspecting = item }
                            Button("Chuyển đến trang khác…") {
                                selected = [item.id]
                                pickerMode = .move
                            }.disabled(jobs.activeOwner == row.id || targets.isEmpty)
                            Button("Xóa riêng mục này", role: .destructive) {
                                ask(.remove([item.id]), "Xóa vĩnh viễn mục này? Giữ trang, ghi chú và các mục khác.")
                            }.disabled(jobs.activeOwner == row.id)
                        }
                    }

                    ForEach(filteredGrids) { grid in
                        HStack(spacing: 10) {
                            if isSelecting { selectButton(grid.id) }
                            NavigationLink {
                                CCCLBGridDetail(store: store, grid: grid, openSource: openSource)
                            } label: {
                                HStack(spacing: 12) {
                                    VaultImage(store: store, asset: grid, maxDimension: 192)
                                        .frame(width: 68, height: 50)
                                        .background(Color(UIColor.tertiarySystemFill))
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    VStack(alignment: .leading, spacing: 3) {
                                        if store.missingVaultFiles.contains(grid.id) {
                                            Text("Thiếu tệp").foregroundStyle(.red)
                                        }
                                        Text("Lưới CCCLB")
                                            .font(.subheadline.weight(.semibold))
                                        Text("\(grid.capture.validFrames)/\(grid.capture.preset) khung xác minh")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .contextMenu {
                            Button("Xem và xuất") { inspectingGrid = grid }
                            Button("Chuyển đến trang khác…") {
                                selected = [grid.id]
                                pickerMode = .move
                            }.disabled(jobs.activeOwner == row.id || targets.isEmpty)
                            Button("Xóa riêng mục này", role: .destructive) {
                                ask(.remove([grid.id]), "Xóa vĩnh viễn mục này? Giữ trang, ghi chú và các mục khác.")
                            }.disabled(jobs.activeOwner == row.id)
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Media · \(row.ids.count)")
                    Spacer()
                    if !row.ids.isEmpty {
                        Button(isSelecting ? "Xong" : "Chọn") {
                            isSelecting.toggle()
                            if !isSelecting { selected.removeAll() }
                        }
                        .font(.caption.weight(.semibold))
                    }
                }
            }

            if isSelecting && !selected.isEmpty {
                Section("Đã chọn \(selected.count) mục") {
                    Button {
                        pickerMode = .move
                    } label: {
                        Label("Chuyển đến trang khác…", systemImage: "folder")
                    }
                    .disabled(targets.isEmpty)

                    Button(role: .destructive) {
                        ask(.remove(selected), "Xóa vĩnh viễn \(selected.count) mục media? Nếu tệp bị thiếu, chỉ xóa bản ghi đã chọn. Giữ trang và ghi chú. Không thể hoàn tác.")
                    } label: {
                        Label("Xóa \(selected.count) mục đã chọn", systemImage: "trash")
                    }
                }
                .disabled(jobs.activeOwner == row.id)
            }

            // Notes & Tags
            Section("Ghi chú và thẻ") {
                TextField("Ghi chú cho trang này…", text: $note, axis: .vertical)
                    .lineLimit(2...6)

                if !row.metadata.alternateNotes.isEmpty {
                    DisclosureGroup("Ghi chú khác (\(row.metadata.alternateNotes.count))") {
                        ForEach(Array(row.metadata.alternateNotes.enumerated()), id: \.offset) { entry in
                            Text(verbatim: entry.element)
                                .font(.caption)
                                .textSelection(.enabled)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                HStack {
                    TextField("Thẻ mới", text: $tagName)
                    Button("Tạo và chọn") {
                        do { tags.insert(try store.ensureTag(tagName)); tagName = "" }
                        catch { problem = .invalid }
                    }.buttonStyle(.borderless)
                }
                if !store.tagCatalog.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(store.tagCatalog) { tag in
                            let active = tags.contains(tag.id)
                            Button {
                                if active { tags.remove(tag.id) } else { tags.insert(tag.id) }
                            } label: {
                                Text(tag.name)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .frame(maxWidth: .infinity)
                                    .background(active ? Color.accentColor : Color(UIColor.tertiarySystemFill),
                                                in: Capsule())
                                    .foregroundStyle(active ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Button("Lưu ghi chú và thẻ") {
                    let ids = store.tagCatalog.map(\.id).filter(tags.contains)
                    apply(.annotate(ResourceMetadata(
                        tagIDs: ids.isEmpty ? nil : ids,
                        note: note.isEmpty ? nil : note,
                        alternateNotes: row.metadata.alternateNotes
                    )))
                }
                .font(.subheadline.weight(.semibold))
            }

            // URL & Resource Management
            Section("Quản lý trang") {
                TextField("Đổi URL trang", text: $address)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.caption)

                if let target = targets.first(where: { $0.url == ExactResourceURL(address) }) {
                    Button("URL đã tồn tại · Gộp vào mục này…") { merge(target) }
                } else if !address.utf8.elementsEqual(row.url.rawValue.utf8) {
                    if store.metadata(for: ExactResourceURL(address)) != nil {
                        Text("URL đích có ghi chú hoặc thẻ tạm. Lưu URL đích rồi gộp để giữ cả hai.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Lưu URL mới") { apply(.rename(ExactResourceURL(address))) }
                    }
                }

                Button {
                    pickerMode = .merge
                } label: {
                    Label("Gộp trang vào mục khác…", systemImage: "arrow.triangle.merge")
                }
                .disabled(targets.isEmpty)

                Button(role: .destructive) {
                    ask(.erase, "Xóa vĩnh viễn URL, \(row.ids.count) media, ghi chú và liên kết thẻ của trang? Bao gồm cả bản ghi thiếu tệp. Giữ tab và danh sách thẻ chung. Không thể hoàn tác.")
                } label: {
                    Label("Xóa trang khỏi Kho", systemImage: "trash")
                }
            }
            .disabled(jobs.activeOwner == row.id)
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Trang đã lưu")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(busy)
        .task { if address.isEmpty { reset() } }
        .onChange(of: jobs.revision) { _ in
            let current = store.shelves()
            guard let fresh = current.first(where: { $0.id == row.id }) else { dismiss(); return }
            targets = current.filter { $0.id != row.id }
            if fresh.metadata == row.metadata && fresh.url == row.url {
                row = fresh
                selected.formIntersection(fresh.ids)
            } else {
                problem = .stale
            }
            changed()
        }
        .sheet(item: $inspecting) { item in
            NavigationStack {
                LocalMediaDetail(store: store, row: row, item: item, openSource: openSource)
                    .toolbar { Button("Xong") { inspecting = nil } }
            }
        }
        .sheet(item: $inspectingGrid) { grid in
            NavigationStack {
                CCCLBGridDetail(store: store, grid: grid, openSource: openSource)
                    .toolbar { Button("Xong") { inspectingGrid = nil } }
            }
        }
        .sheet(isPresented: $showCapture) {
            NavigationStack { MediaDestination(store: store, row: row, capture: true) }
        }
        .sheet(isPresented: $showImportSheet) {
            NavigationStack {
                if routes != nil {
                    MediaDestination(store: store, row: row, capture: false)
                        .toolbar { Button("Xong") { showImportSheet = false; reload() } }
                } else { List {
                    VaultJobStatus(store: store)
                    VaultImportView(store: store, row: row, discovery: discovery, canScan: canScan)
                }
                .listStyle(.insetGrouped)
                .navigationTitle("Thêm media")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Xong") {
                            showImportSheet = false
                            reload()
                        }
                    }
                } }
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
        .confirmationDialog(message, isPresented: $confirm, titleVisibility: .visible) {
            Button("Xác nhận", role: .destructive) { if let action { apply(action) } }
            Button("Hủy", role: .cancel) {}
        }
    }

    private func selectButton(_ id: UUID) -> some View {
        Button {
            if !selected.insert(id).inserted { selected.remove(id) }
        } label: {
            Image(systemName: selected.contains(id) ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(selected.contains(id) ? Color.accentColor : Color.secondary)
                .font(.title3)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Chọn media")
    }

    private func ask(_ next: BrowserStore.ShelfAction, _ text: String) {
        action = next
        message = text
        confirm = true
    }

    private func merge(_ target: BrowserStore.Shelf) {
        do {
            let plan = try store.mergePreview(row, into: target)
            let names = store.tagCatalog.filter { plan.metadata.tagIDs?.contains($0.id) == true }.map(\.name)
            let notes = [plan.metadata.note ?? ""] + plan.metadata.alternateNotes
            ask(.merge(target), "Gộp vào \(target.url.rawValue) · \(plan.count) media · \(plan.bytes) B\nThẻ \(names.joined(separator: ", "))\n\(notes.joined(separator: "\n"))\nXóa mục nguồn, giữ xuất xứ từng media. Không thể hoàn tác.")
        } catch { problem = (error as? VaultError) ?? .invalid }
    }

    private func reset() {
        targets = store.shelves().filter { $0.id != row.id }
        address = row.url.rawValue
        note = row.metadata.note ?? ""
        tags = Set(row.metadata.tagIDs ?? [])
        selected.removeAll()
    }

    private func reload() {
        changed()
        guard let fresh = store.shelves().first(where: { $0.id == row.id }) else { dismiss(); return }
        row = fresh
        reset()
    }

    private func apply(_ change: BrowserStore.ShelfAction) {
        busy = true
        problem = nil
        store.changeShelf(row, change) { result in
            busy = false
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
                Image(uiImage: image).resizable().scaledToFit()
                    .accessibilityLabel("Ảnh lưới khung hình video")
                    .onTapGesture { if maxDimension >= 4096 { zoom = true } }
                    .fullScreenCover(isPresented: $zoom) { ZoomPhoto(image: image) }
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
    func body(content: Content) -> some View {
        content
            .alert("Xóa toàn bộ trang khỏi Kho?", isPresented: Binding(
                get: { action.deleting != nil }, set: { if !$0 { action.deleting = nil } }
            ), presenting: action.deleting) { row in
                Button("Vào Kho xem lại") { action.reviewing = row }
                Button("Xóa toàn bộ", role: .destructive) {
                    store.changeShelf(row, .erase) { result in
                        if case .failure(let error) = result { action.error = error.message }
                    }
                }
                Button("Hủy", role: .cancel) {}
            } message: { row in
                Text(verbatim: "\(row.url.rawValue)\nXóa vĩnh viễn URL, \(row.ids.count) media, ghi chú và liên kết thẻ. Giữ tab.")
            }
            .alert("Kho", isPresented: Binding(get: { action.error != nil }, set: { if !$0 { action.error = nil } })) {
                Button("Đóng") {}
            } message: { Text(action.error ?? "") }
            .sheet(item: $action.reviewing) { row in
                NavigationStack {
                    ShelfDetail(store: store, row: row, discovery: nil, canScan: { false },
                                openSource: { url in
                                    if store.openVaultSource(url) { action.reviewing = nil }
                                }, changed: {})
                        .toolbar { Button("Xong") { action.reviewing = nil } }
                }
            }
    }
}
