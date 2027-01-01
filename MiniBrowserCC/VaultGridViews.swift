import SwiftUI
import UIKit

enum VaultThumbRatio: String, CaseIterable, Identifiable {
    case threeToTwo = "3:2"
    case fourToThree = "4:3"

    var id: String { rawValue }
    var aspect: CGFloat {
        switch self {
        case .threeToTwo: return 3.0 / 2.0
        case .fourToThree: return 4.0 / 3.0
        }
    }
}

struct VaultExtendedStats {
    struct ScopeStats {
        var summary = VaultQuery.Summary()
        var urlOnlyResources = 0
        var totalAssets: Int { summary.videos + summary.photos + summary.grids }
        var knownOriginalBytes = 0
        var knownAfterBytes = 0
        var compressedAssets = 0
        var keptOriginalAssets = 0
        var editedAssets = 0
        var unknownCompressionAssets = 0
        var missingFileResources = 0

        var compressionSavedPercent: Double? {
            guard knownOriginalBytes > 0, summary.known > 0 else { return nil }
            return Double(summary.savedBytes) * 100.0 / Double(knownOriginalBytes)
        }
    }

    var total = ScopeStats()
    var filtered = ScopeStats()
    var tagCounts = [UUID: Int]()
    var domains = [String]()
    var rowBytes = [ResourceID: Int]()
    var rowRepresentativeDuration = [ResourceID: Double]()

    static func compute(
        allRows: [BrowserStore.Shelf],
        filteredRows: [BrowserStore.Shelf],
        representatives: [ResourceID: UUID],
        missingFiles: Set<UUID>
    ) -> VaultExtendedStats {
        var output = VaultExtendedStats()
        var domainCounts = [String: Int]()

        func accumulate(_ row: BrowserStore.Shelf, into target: inout ScopeStats) {
            target.summary.add(row)
            if row.ids.isEmpty { target.urlOnlyResources += 1 }
            if !missingFiles.isEmpty && !missingFiles.isDisjoint(with: row.ids) {
                target.missingFileResources += 1
            }
            for item in row.media {
                if item.parent != nil {
                    target.editedAssets += 1
                } else if let status = item.compression {
                    target.knownOriginalBytes += item.originalBytes
                    target.knownAfterBytes += item.bytes
                    if status == .compressed { target.compressedAssets += 1 }
                    else { target.keptOriginalAssets += 1 }
                } else {
                    target.unknownCompressionAssets += 1
                }
            }
        }

        for row in allRows {
            if Task.isCancelled { break }
            accumulate(row, into: &output.total)
            for tagID in row.metadata.tagIDs ?? [] {
                output.tagCounts[tagID, default: 0] += 1
            }
            if let host = URL(string: row.url.rawValue)?.host?.lowercased(), !host.isEmpty {
                let compact = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
                domainCounts[compact, default: 0] += 1
            }
            var totalBytes = 0
            for grid in row.grids { totalBytes += grid.capture.bytes }
            for item in row.media { totalBytes += item.bytes }
            output.rowBytes[row.id] = totalBytes
        }

        for row in filteredRows {
            if Task.isCancelled { break }
            accumulate(row, into: &output.filtered)
            let picked = representatives[row.id]
            if let grid = row.grids.first(where: { $0.id == picked }), let dur = grid.capture.duration {
                output.rowRepresentativeDuration[row.id] = dur
            } else if let item = row.media.first(where: { $0.id == picked }), let dur = item.duration {
                output.rowRepresentativeDuration[row.id] = dur
            }
        }

        output.domains = domainCounts.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key < rhs.key
        }.map(\.key)
        return output
    }
}

enum VaultDisplayFormat {
    static func bytes(_ value: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, value)), countStyle: .file)
    }

    static func shortHost(_ raw: String) -> String {
        VaultFormat.compactHost(raw)
    }
}

/// Renders up to 2 lines of tags and shows the exact remaining "+N" count
/// without creating a dynamic view mutation loop inside Layout.
struct VaultTagBadgeRow: View {
    let tags: [TabTag]
    let availableWidth: CGFloat

    private struct LayoutPlan {
        let lines: [[TabTag]]
        let overflow: Int
    }

    private func computePlan() -> LayoutPlan {
        let maxW = max(80, availableWidth)
        let hPad: CGFloat = 12
        let spacing: CGFloat = 4
        let approxCharW: CGFloat = 6.3
        let badgeW: CGFloat = 30

        var lines: [[TabTag]] = [[]]
        var lineWidth: CGFloat = 0
        var placed = 0

        for (idx, tag) in tags.enumerated() {
            let estW = min(maxW, CGFloat(tag.name.count) * approxCharW + hPad)
            let isFirst = lines[lines.count - 1].isEmpty
            let candidateW = isFirst ? estW : lineWidth + spacing + estW

            if candidateW > maxW {
                if lines.count >= 2 { break }
                lines.append([])
                lineWidth = 0
            }

            let curFirst = lines[lines.count - 1].isEmpty
            let remaining = tags.count - (idx + 1)
            let reserved = (lines.count == 2 && remaining > 0) ? (spacing + badgeW) : 0
            let nextW = (curFirst ? 0 : lineWidth + spacing) + estW

            if lines.count == 2 && remaining > 0 && nextW + reserved > maxW {
                break
            }
            lines[lines.count - 1].append(tag)
            lineWidth = nextW
            placed += 1
        }
        return LayoutPlan(lines: lines.filter { !$0.isEmpty }, overflow: max(0, tags.count - placed))
    }

    var body: some View {
        let plan = computePlan()
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(plan.lines.enumerated()), id: \.offset) { lineIndex, rowTags in
                HStack(spacing: 4) {
                    ForEach(rowTags) { tag in
                        Text(tag.name)
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(Color(UIColor.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .foregroundStyle(.primary)
                    }
                    if lineIndex == plan.lines.count - 1 && plan.overflow > 0 {
                        Text("+\(plan.overflow)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .foregroundStyle(Color.accentColor)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

struct VaultCurrentPageCard: View {
    let draft: BrowserStore.Shelf
    let source: PersonalToolsWorkspace.Source
    let isLoadingDocument: Bool
    let onSaveURL: () -> Void
    let onAddMedia: () -> Void
    let onRetryDocument: () -> Void

    var body: some View {
        let info = VaultFormat.hostAndTail(for: draft.url.rawValue)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: draft.isDraft ? "globe" : "checkmark.seal.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(draft.isDraft ? Color.secondary : Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(info.host)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if info.tail != info.host {
                        Text(info.tail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                Text(draft.isDraft ? "Chưa lưu" : "Đã lưu")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        draft.isDraft ? Color(UIColor.tertiarySystemFill) : Color.accentColor.opacity(0.18),
                        in: Capsule()
                    )
                    .foregroundStyle(draft.isDraft ? Color.secondary : Color.accentColor)
            }

            if isLoadingDocument {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Đang chuẩn bị trang nguồn…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Kiểm tra lại", action: onRetryDocument)
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderless)
                }
            }

            HStack(spacing: 10) {
                Button(action: onSaveURL) {
                    Label(draft.isDraft ? "Lưu URL" : "Đã lưu URL", systemImage: draft.isDraft ? "bookmark" : "bookmark.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                }
                .buttonStyle(.bordered)
                .disabled(!draft.isDraft || source.document == nil)

                Button(action: onAddMedia) {
                    Label("Tải media", systemImage: "arrow.down.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel("Tải hoặc nhập media từ thiết bị")
            }
        }
        .padding(12)
        .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(UIColor.separator).opacity(0.28), lineWidth: 0.5)
        )
    }
}

struct VaultInlineSearchBar: View {
    @Binding var text: String
    @Binding var scope: VaultQuery.Scope
    @FocusState.Binding var focused: Bool
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .font(.subheadline)
                    TextField("Tìm slug, không dấu, domain, ID, ghi chú, tag…", text: $text)
                        .focused($focused)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .font(.subheadline)
                    if !text.isEmpty {
                        Button {
                            text = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Xóa từ khóa")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(UIColor.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                Button("Đóng", action: onClose)
                    .font(.subheadline)
            }

            Picker("Phạm vi tìm", selection: $scope) {
                Text("Mọi trường").tag(VaultQuery.Scope.all)
                Text("URL").tag(VaultQuery.Scope.url)
                Text("Ghi chú").tag(VaultQuery.Scope.note)
                Text("Tag").tag(VaultQuery.Scope.tag)
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct VaultResourceCell: View {
    let store: BrowserStore
    let row: BrowserStore.Shelf
    let representativeID: UUID?
    let totalBytes: Int
    let representativeDuration: Double?
    let resolvedTags: [TabTag]
    let cellWidth: CGFloat
    let ratio: VaultThumbRatio
    let hasMissingFiles: Bool
    let isLockedByJob: Bool
    let isSelecting: Bool
    let isSelected: Bool

    private enum MediaSlot {
        case media(VaultMedia)
        case grid(VaultAsset)
    }

    private var slots: (primary: MediaSlot?, extras: [MediaSlot], extraCount: Int) {
        var all = [MediaSlot]()
        all.reserveCapacity(row.media.count + row.grids.count)

        if let rep = representativeID {
            if let g = row.grids.first(where: { $0.id == rep }) { all.append(.grid(g)) }
            else if let m = row.media.first(where: { $0.id == rep }) { all.append(.media(m)) }
        }
        let primaryID: UUID?
        switch all.first {
        case .media(let m): primaryID = m.id
        case .grid(let g): primaryID = g.id
        case nil: primaryID = nil
        }
        for item in row.media.reversed() where item.id != primaryID { all.append(.media(item)) }
        for grid in row.grids.reversed() where grid.id != primaryID { all.append(.grid(grid)) }

        guard let first = all.first else { return (nil, [], 0) }
        let rest = Array(all.dropFirst())
        return (first, Array(rest.prefix(2)), rest.count)
    }

    private var thumbHeight: CGFloat {
        (cellWidth / ratio.aspect).rounded()
    }

    private var kindLabel: String {
        switch slots.primary {
        case .media(let item): return item.video ? "Video" : "Ảnh"
        case .grid: return "Lưới"
        case nil: return "URL"
        }
    }

    private var primaryIsGrid: Bool {
        if case .grid = slots.primary { return true }
        return false
    }

    private var primaryIsVideo: Bool {
        if case .media(let m) = slots.primary { return m.video }
        return false
    }

    private var notePreview: String? {
        if let note = row.metadata.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            return note
        }
        if let alt = row.metadata.alternateNotes.first?.trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty {
            return alt
        }
        return nil
    }

    var body: some View {
        let layoutSlots = slots
        VStack(alignment: .leading, spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(UIColor.secondarySystemGroupedBackground))

                if let primary = layoutSlots.primary {
                    switch primary {
                    case .grid(let grid):
                        VaultImage(store: store, asset: grid, maxDimension: 384, cacheThumbnail: true)
                            .frame(width: cellWidth, height: thumbHeight)
                    case .media(let item):
                        MediaThumb(
                            store: store,
                            item: item,
                            size: CGSize(width: cellWidth, height: thumbHeight),
                            fit: true,
                            cornerRadius: 12,
                            showPlayOverlay: true,
                            maxPixelSize: 384
                        )
                    }
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: "link")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                        Text(VaultDisplayFormat.shortHost(row.url.rawValue))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                    }
                }
            }
            .frame(width: cellWidth, height: thumbHeight)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor : Color(UIColor.separator).opacity(0.24),
                        lineWidth: isSelected ? 2 : 0.5
                    )
            )
            .overlay(alignment: .topLeading) {
                HStack(spacing: 4) {
                    if isSelecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.95), isSelected ? Color.accentColor : Color.black.opacity(0.45))
                    } else if isLockedByJob {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.white)
                            .padding(4)
                            .background(Color.black.opacity(0.6), in: Circle())
                    }
                    if hasMissingFiles {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                            .padding(4)
                            .background(Color.black.opacity(0.65), in: Circle())
                            .accessibilityLabel("Thiếu tệp media")
                    }
                }
                .padding(6)
            }
            .overlay(alignment: .topTrailing) {
                if layoutSlots.extraCount > 0 {
                    multiMediaCluster(extras: layoutSlots.extras, count: layoutSlots.extraCount)
                        .padding(6)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                // Keep duration overlay strictly on Video posters; CCCLB grids show
                // duration below the image so bottom-right cell THIẾU/timestamp stays unobstructed.
                if primaryIsVideo, let dur = representativeDuration {
                    Text(VaultFormat.clock(dur))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .padding(6)
                }
            }

            // Compact metadata line: bytes + type (+ duration for CCCLB grids)
            HStack(spacing: 4) {
                if row.ids.isEmpty {
                    Text("Chỉ URL")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                } else {
                    Text(VaultDisplayFormat.bytes(totalBytes))
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if primaryIsGrid, let dur = representativeDuration {
                    Text(VaultFormat.clock(dur))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(kindLabel)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)

            if !resolvedTags.isEmpty {
                VaultTagBadgeRow(tags: resolvedTags, availableWidth: cellWidth - 4)
                    .padding(.horizontal, 2)
            }

            if let note = notePreview {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 2)
            }
        }
        .frame(width: cellWidth, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private func multiMediaCluster(extras: [MediaSlot], count: Int) -> some View {
        HStack(spacing: 3) {
            ZStack(alignment: .trailing) {
                ForEach(Array(extras.enumerated().reversed()), id: \.offset) { index, slot in
                    miniExtraThumb(slot)
                        .frame(width: 20, height: 15)
                        .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.85), lineWidth: 0.75)
                        )
                        .offset(x: CGFloat(-index * 6))
                }
            }
            .frame(width: extras.count > 1 ? 26 : 20, height: 15, alignment: .trailing)

            Text("+\(count)")
                .font(.system(size: 10, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(Color.black.opacity(0.7), in: Capsule())
        .accessibilityLabel("Thêm \(count) media")
    }

    @ViewBuilder
    private func miniExtraThumb(_ slot: MediaSlot) -> some View {
        switch slot {
        case .grid(let grid):
            VaultImage(store: store, asset: grid, maxDimension: 96, cacheThumbnail: true)
                .background(Color(UIColor.tertiarySystemFill))
        case .media(let item):
            MediaThumb(
                store: store,
                item: item,
                size: CGSize(width: 20, height: 15),
                fit: false,
                cornerRadius: 3.5,
                showPlayOverlay: false,
                maxPixelSize: 96
            )
        }
    }

    private var accessibilityText: String {
        var parts = [kindLabel]
        if row.ids.isEmpty {
            parts.append("chưa có media")
        } else {
            parts.append("\(row.ids.count) media")
            parts.append("tổng \(VaultDisplayFormat.bytes(totalBytes))")
        }
        if let dur = representativeDuration { parts.append("thời lượng \(VaultFormat.clock(dur))") }
        if !resolvedTags.isEmpty { parts.append("thẻ \(resolvedTags.map(\.name).joined(separator: ", "))") }
        if let note = notePreview { parts.append("ghi chú \(note)") }
        if hasMissingFiles { parts.append("thiếu tệp") }
        return parts.joined(separator: ", ")
    }
}

struct VaultQuickMetadataSheet: View {
    enum InitialFocus { case tags, note }

    @Environment(\.dismiss) private var dismiss
    let store: BrowserStore
    let row: BrowserStore.Shelf
    let initialFocus: InitialFocus
    let onSaved: () -> Void

    @State private var note = ""
    @State private var selectedTags = Set<UUID>()
    @State private var stagedTagNames: [String] = []
    @State private var tagSearch = ""
    @State private var newTagName = ""
    @State private var saving = false
    @State private var errorMessage: String?
    @FocusState private var noteFocused: Bool

    private var filteredCatalog: [TabTag] {
        let needle = BrowserStore.Shelf.fold(tagSearch.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return store.tagCatalog }
        return store.tagCatalog.filter { BrowserStore.Shelf.fold($0.name).contains(needle) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "link")
                            .foregroundStyle(.secondary)
                        Text(VaultFormat.hostAndTail(for: row.url.rawValue).host)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Spacer()
                        Text("\(row.ids.count) media")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }

                Section("Ghi chú") {
                    TextField("Nhập ghi chú cho URL này…", text: $note, axis: .vertical)
                        .lineLimit(3...8)
                        .focused($noteFocused)
                    if !row.metadata.alternateNotes.isEmpty {
                        DisclosureGroup("Ghi chú bổ sung (\(row.metadata.alternateNotes.count))") {
                            ForEach(Array(row.metadata.alternateNotes.enumerated()), id: \.offset) { entry in
                                Text(verbatim: entry.element)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .font(.caption)
                    }
                }

                Section("Thẻ (\(selectedTags.count + stagedTagNames.count) đang chọn)") {
                    HStack(spacing: 8) {
                        TextField("Tạo thẻ mới…", text: $newTagName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit(createTag)
                        Button("Tạo & chọn", action: createTag)
                            .buttonStyle(.borderless)
                            .disabled(newTagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if !stagedTagNames.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8)], alignment: .leading, spacing: 8) {
                            ForEach(stagedTagNames, id: \.self) { pendingName in
                                Button {
                                    stagedTagNames.removeAll { $0 == pendingName }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(pendingName)
                                            .font(.caption.weight(.semibold))
                                            .lineLimit(1)
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption2)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .frame(maxWidth: .infinity)
                                    .background(Color.accentColor, in: Capsule())
                                    .foregroundStyle(Color.white)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Bỏ thẻ mới \(pendingName)")
                            }
                        }
                        .padding(.vertical, 2)
                        Text("Thẻ mới chỉ được tạo khi bấm Lưu.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    if store.tagCatalog.count > 6 {
                        TextField("Tìm thẻ…", text: $tagSearch)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    if store.tagCatalog.isEmpty && stagedTagNames.isEmpty {
                        Text("Chưa có thẻ nào. Tạo thẻ mới ở trên để gắn ngay.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if !store.tagCatalog.isEmpty && filteredCatalog.isEmpty {
                        Text("Không có thẻ khớp \"\(tagSearch)\".")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if !store.tagCatalog.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8)], alignment: .leading, spacing: 8) {
                            ForEach(filteredCatalog) { tag in
                                let active = selectedTags.contains(tag.id)
                                Button {
                                    if active { selectedTags.remove(tag.id) }
                                    else { selectedTags.insert(tag.id) }
                                } label: {
                                    Text(tag.name)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .frame(maxWidth: .infinity)
                                        .background(active ? Color.accentColor : Color(UIColor.tertiarySystemFill), in: Capsule())
                                        .foregroundStyle(active ? Color.white : Color.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle(initialFocus == .note ? "Sửa ghi chú" : "Chỉnh tag")
            .navigationBarTitleDisplayMode(.inline)
            .disabled(saving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu", action: save)
                        .fontWeight(.semibold)
                }
            }
            .onAppear {
                note = row.metadata.note ?? ""
                selectedTags = Set(row.metadata.tagIDs ?? [])
                if initialFocus == .note {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { noteFocused = true }
                }
            }
        }
    }

    private func createTag() {
        let trimmed = newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let existing = store.tagCatalog.first(where: {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            selectedTags.insert(existing.id)
        } else if !stagedTagNames.contains(where: {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            stagedTagNames.append(trimmed)
        }
        newTagName = ""
        errorMessage = nil
    }

    private func save() {
        saving = true
        errorMessage = nil
        let orderedTagIDs = store.tagCatalog.map(\.id).filter(selectedTags.contains)
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let metadata = ResourceMetadata(
            tagIDs: orderedTagIDs.isEmpty ? nil : orderedTagIDs,
            note: trimmedNote.isEmpty ? nil : note,
            alternateNotes: row.metadata.alternateNotes
        )
        let action: BrowserStore.ShelfAction = stagedTagNames.isEmpty
            ? .annotate(metadata)
            : .annotateWithNewTags(metadata, stagedTagNames)
        store.changeShelf(row, action) { result in
            saving = false
            switch result {
            case .success:
                onSaved()
                dismiss()
            case .failure(let failure):
                errorMessage = failure.message
            }
        }
    }
}

struct VaultFilterState: Equatable {
    var kind = "Tất cả"
    var scope = VaultQuery.Scope.all
    var domain = ""
    var tags = Set<UUID>()
    var tagMatch = VaultQuery.TagMatch.all
    var hasTags: Bool?
    var hasNote: Bool?
    var compressed: Bool?
    var minDurationSeconds: String = ""
    var maxDurationSeconds: String = ""
    var minMB: String = ""
    var maxMB: String = ""
    var useDateFrom = false
    var dateFrom = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
    var useDateTo = false
    var dateTo = Date()

    var hasAdvancedActive: Bool {
        !domain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            !tags.isEmpty ||
            hasTags != nil ||
            hasNote != nil ||
            compressed != nil ||
            !minDurationSeconds.trimmingCharacters(in: .whitespaces).isEmpty ||
            !maxDurationSeconds.trimmingCharacters(in: .whitespaces).isEmpty ||
            !minMB.trimmingCharacters(in: .whitespaces).isEmpty ||
            !maxMB.trimmingCharacters(in: .whitespaces).isEmpty ||
            useDateFrom || useDateTo
    }

    var durationRange: ClosedRange<Double>? {
        let minVal = Double(minDurationSeconds.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
        let maxVal = Double(maxDurationSeconds.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
        guard minVal != nil || maxVal != nil else { return nil }
        let lo = max(0, minVal ?? 0)
        let hi = max(lo, maxVal ?? 864_000)
        return lo...hi
    }

    var bytesRangeResult: VaultQuery.BytesRangeParse {
        VaultQuery.parseBytesRange(minMB: minMB, maxMB: maxMB)
    }

    var bytesRange: ClosedRange<Int>? {
        bytesRangeResult.range
    }

    var bytesRangeError: String? {
        bytesRangeResult.error
    }

    var savedRange: ClosedRange<Date>? {
        guard useDateFrom || useDateTo else { return nil }
        let lo = useDateFrom ? Calendar.current.startOfDay(for: dateFrom) : Date.distantPast
        let hiRaw = useDateTo ? (Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: dateTo)) ?? dateTo) : Date.distantFuture
        let hi = max(lo, hiRaw)
        return lo...hi
    }

    mutating func resetFilters() {
        kind = "Tất cả"
        scope = .all
        domain = ""
        tags.removeAll()
        tagMatch = .all
        hasTags = nil
        hasNote = nil
        compressed = nil
        minDurationSeconds = ""
        maxDurationSeconds = ""
        minMB = ""
        maxMB = ""
        useDateFrom = false
        useDateTo = false
    }
}

struct VaultFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    let store: BrowserStore
    @Binding var state: VaultFilterState
    @Binding var order: VaultQuery.Order
    let availableDomains: [String]
    let tagCounts: [UUID: Int]
    let onReshuffle: () -> Void

    @State private var tagSearch = ""

    private var filteredTags: [TabTag] {
        let needle = BrowserStore.Shelf.fold(tagSearch.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return store.tagCatalog }
        return store.tagCatalog.filter { BrowserStore.Shelf.fold($0.name).contains(needle) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Sắp xếp") {
                    Picker("Thứ tự", selection: $order) {
                        ForEach(VaultQuery.Order.allCases, id: \.self) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    if order == .random {
                        Button {
                            onReshuffle()
                        } label: {
                            Label("Xáo lại thứ tự ngẫu nhiên", systemImage: "shuffle")
                        }
                    }
                }

                Section("Loại nội dung") {
                    Picker("Loại", selection: $state.kind) {
                        Text("Tất cả").tag("Tất cả")
                        Text("Video").tag("Video")
                        Text("Ảnh").tag("Ảnh")
                        Text("Lưới").tag("Lưới")
                        Text("URL (chưa có media)").tag("URL")
                    }
                }

                Section("Domain") {
                    TextField("Ví dụ: example.com", text: $state.domain)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !availableDomains.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(availableDomains.prefix(12), id: \.self) { host in
                                    let selected = state.domain.lowercased() == host
                                    Button {
                                        state.domain = selected ? "" : host
                                    } label: {
                                        Text(host)
                                            .font(.caption2.weight(.medium))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 5)
                                            .background(selected ? Color.accentColor : Color(UIColor.tertiarySystemFill), in: Capsule())
                                            .foregroundStyle(selected ? Color.white : Color.primary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                Section(state.tagMatch == .any ? "Thẻ (Bất kỳ — khớp ít nhất 1 thẻ)" : "Thẻ (Tất cả — khớp đủ thẻ chọn)") {
                    Picker("Trạng thái thẻ", selection: $state.hasTags) {
                        Text("Tất cả").tag(Optional<Bool>.none)
                        Text("Có thẻ").tag(Optional<Bool>.some(true))
                        Text("Chưa có thẻ").tag(Optional<Bool>.some(false))
                    }
                    if !store.tagCatalog.isEmpty {
                        Picker("Khớp nhiều thẻ", selection: $state.tagMatch) {
                            ForEach(VaultQuery.TagMatch.allCases, id: \.self) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        if store.tagCatalog.count > 6 {
                            TextField("Tìm thẻ…", text: $tagSearch)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        ForEach(filteredTags) { tag in
                            let selected = state.tags.contains(tag.id)
                            Button {
                                if selected { state.tags.remove(tag.id) }
                                else { state.tags.insert(tag.id) }
                            } label: {
                                HStack {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                    Text(tag.name)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text("\(tagCounts[tag.id, default: 0])")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                Section("Ghi chú & trạng thái nén") {
                    Picker("Ghi chú", selection: $state.hasNote) {
                        Text("Tất cả").tag(Optional<Bool>.none)
                        Text("Có ghi chú").tag(Optional<Bool>.some(true))
                        Text("Không có ghi chú").tag(Optional<Bool>.some(false))
                    }
                    Picker("Trạng thái nén", selection: $state.compressed) {
                        Text("Tất cả").tag(Optional<Bool>.none)
                        Text("Đã nén").tag(Optional<Bool>.some(true))
                        Text("Giữ gốc").tag(Optional<Bool>.some(false))
                    }
                    Text("Media thiếu metadata nén được coi là chưa biết và không khớp bộ lọc Đã nén/Giữ gốc.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Section("Khoảng dung lượng & thời lượng (cùng một media)") {
                    HStack {
                        TextField("Từ (MB)", text: $state.minMB)
                            .keyboardType(.decimalPad)
                        Text("–").foregroundStyle(.secondary)
                        TextField("Đến (MB)", text: $state.maxMB)
                            .keyboardType(.decimalPad)
                    }
                    if let rangeError = state.bytesRangeError {
                        Text(rangeError)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                    HStack {
                        TextField("Từ (giây)", text: $state.minDurationSeconds)
                            .keyboardType(.decimalPad)
                        Text("–").foregroundStyle(.secondary)
                        TextField("Đến (giây)", text: $state.maxDurationSeconds)
                            .keyboardType(.decimalPad)
                    }
                }

                Section("Ngày lưu") {
                    Toggle("Từ ngày", isOn: $state.useDateFrom)
                    if state.useDateFrom {
                        DatePicker("Bắt đầu", selection: $state.dateFrom, displayedComponents: .date)
                    }
                    Toggle("Đến ngày", isOn: $state.useDateTo)
                    if state.useDateTo {
                        DatePicker("Kết thúc", selection: $state.dateTo, displayedComponents: .date)
                    }
                }

                Section {
                    Button("Đặt lại bộ lọc", role: .destructive) {
                        state.resetFilters()
                        order = .latest
                    }
                }
            }
            .navigationTitle("Bộ lọc & Sắp xếp")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}

struct VaultTagManagerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let store: BrowserStore
    let tagCounts: [UUID: Int]
    let onChanged: (UUID?) -> Void

    @State private var query = ""
    @State private var name = ""
    @State private var renaming: UUID?
    @State private var revision: BrowserStore.OrganizerRevision?
    @State private var deleting: (tag: TabTag, revision: BrowserStore.OrganizerRevision)?
    @State private var errorMessage: String?

    private var filtered: [TabTag] {
        let needle = BrowserStore.Shelf.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return store.tagCatalog }
        return store.tagCatalog.filter { BrowserStore.Shelf.fold($0.name).contains(needle) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section(renaming == nil ? "Tạo tag mới" : "Đổi tên tag") {
                    HStack(spacing: 8) {
                        TextField("Tên tag", text: $name)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit(commitName)
                        Button(renaming == nil ? "Thêm" : "Lưu", action: commitName)
                            .buttonStyle(.borderless)
                            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if renaming != nil {
                        Button("Hủy đổi tên", role: .cancel) { resetInput() }
                            .font(.caption)
                    }
                }

                Section {
                    if store.tagCatalog.isEmpty {
                        Text("Chưa có tag nào trong danh mục.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if filtered.isEmpty {
                        Text("Không có tag khớp \"\(query)\".")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(filtered) { tag in
                            HStack {
                                Text(tag.name.isEmpty ? "Tag cũ (tên trống)" : tag.name)
                                    .lineLimit(1)
                                Spacer()
                                Text("\(tagCounts[tag.id, default: 0]) URL")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Menu {
                                    Button("Đổi tên") {
                                        name = tag.name
                                        renaming = tag.id
                                        revision = store.organizerRevision
                                    }
                                    Button("Xóa tag", role: .destructive) {
                                        deleting = (tag, store.organizerRevision)
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                        .foregroundStyle(.secondary)
                                }
                                .accessibilityLabel("Tùy chọn tag \(tag.name)")
                            }
                        }
                    }
                } header: {
                    Text("Danh mục tag (\(store.tagCatalog.count))")
                } footer: {
                    Text("Xóa tag chỉ gỡ liên kết khỏi các URL/tab; không xóa URL, media hay ghi chú trong Kho.")
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $query, prompt: "Tìm tag")
            .navigationTitle("Quản lý tag")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { dismiss() }
                }
            }
            .confirmationDialog(
                deleting.map { "Xóa tag \"\($0.tag.name)\"?" } ?? "",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible
            ) {
                if let target = deleting {
                    Button("Xóa tag (giữ nguyên URL & media)", role: .destructive) {
                        deleteTag(target.tag.id, revision: target.revision)
                    }
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                if let target = deleting {
                    Text("Gỡ tag khỏi \(tagCounts[target.tag.id, default: 0]) URL trong Kho (và tab đang dùng nếu có). Không xóa Resource hay media.")
                }
            }
            .alert("Không thể cập nhật tag", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
        }
    }

    private func commitName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            if let renaming {
                _ = try store.editOrganizer(.renameTag(renaming, trimmed), at: revision ?? store.organizerRevision)
            } else {
                _ = try store.ensureTag(trimmed)
            }
            resetInput()
            onChanged(nil)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteTag(_ id: UUID, revision: BrowserStore.OrganizerRevision) {
        do {
            _ = try store.editOrganizer(.deleteTag(id), at: revision)
            if renaming == id { resetInput() }
            onChanged(id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func resetInput() {
        name = ""
        renaming = nil
        revision = nil
    }
}

struct VaultStatsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let stats: VaultExtendedStats
    let isFiltering: Bool
    @State private var showFiltered = false

    private var current: VaultExtendedStats.ScopeStats {
        (showFiltered && isFiltering) ? stats.filtered : stats.total
    }

    var body: some View {
        NavigationStack {
            List {
                if isFiltering {
                    Section {
                        Picker("Phạm vi", selection: $showFiltered) {
                            Text("Toàn Kho").tag(false)
                            Text("Kết quả đang lọc").tag(true)
                        }
                        .pickerStyle(.segmented)
                    }
                }

                Section(showFiltered && isFiltering ? "Tổng quan kết quả lọc" : "Tổng quan toàn Kho") {
                    metricRow("Số trang (URL)", "\(current.summary.resources)")
                    metricRow("URL chưa có media", "\(current.urlOnlyResources)")
                    metricRow("Tổng media đã lưu", "\(current.totalAssets)")
                    metricRow("Tổng dung lượng media", VaultDisplayFormat.bytes(current.summary.bytes))
                    if current.missingFileResources > 0 {
                        HStack {
                            Label("Trang thiếu tệp", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Spacer()
                            Text("\(current.missingFileResources)")
                                .fontWeight(.semibold)
                                .monospacedDigit()
                        }
                    }
                }

                Section("Phân rã theo loại") {
                    breakdownRow("Video", icon: "film", count: current.summary.videos, bytes: current.summary.videoBytes, total: current.summary.bytes)
                    breakdownRow("Ảnh", icon: "photo", count: current.summary.photos, bytes: current.summary.photoBytes, total: current.summary.bytes)
                    breakdownRow("Lưới CCCLB", icon: "square.grid.3x3", count: current.summary.grids, bytes: current.summary.gridBytes, total: current.summary.bytes)
                }

                Section {
                    if current.summary.known > 0 {
                        metricRow("Trước nén (mẫu có metadata)", VaultDisplayFormat.bytes(current.knownOriginalBytes))
                        metricRow("Sau lưu", VaultDisplayFormat.bytes(current.knownAfterBytes))
                        HStack {
                            Text("Tiết kiệm thực tế")
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let pct = current.compressionSavedPercent {
                                Text(String(format: "%@ (%.1f%%)", VaultDisplayFormat.bytes(current.summary.savedBytes), pct))
                                    .fontWeight(.semibold)
                                    .foregroundStyle(.green)
                                    .monospacedDigit()
                            } else {
                                Text(VaultDisplayFormat.bytes(current.summary.savedBytes))
                                    .fontWeight(.semibold)
                                    .monospacedDigit()
                            }
                        }
                        metricRow("Độ phủ dữ liệu nén", "\(current.summary.known) media (\(current.compressedAssets) nén · \(current.keptOriginalAssets) giữ gốc)")
                    } else {
                        Text("Chưa có dữ liệu nén thực tế trong phạm vi này.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    if current.unknownCompressionAssets > 0 {
                        metricRow("Chưa rõ metadata nén", "\(current.unknownCompressionAssets) media")
                    }
                    if current.editedAssets > 0 {
                        metricRow("Video cắt/chỉnh (loại khỏi tiết kiệm)", "\(current.editedAssets) media")
                    }
                } header: {
                    Text("Tiết kiệm nén")
                } footer: {
                    Text("Chỉ tính trên media gốc còn lưu có metadata trước/sau; không gồm cache/tệp tạm và video đã cắt/tách.")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Thống kê Kho")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { dismiss() }
                }
            }
            .onAppear {
                showFiltered = isFiltering
            }
        }
    }

    private func metricRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .fontWeight(.semibold)
                .monospacedDigit()
        }
    }

    private func breakdownRow(_ label: String, icon: String, count: Int, bytes: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(label, systemImage: icon)
                Spacer()
                Text("\(count) · \(VaultDisplayFormat.bytes(bytes))")
                    .font(.subheadline.weight(.medium).monospacedDigit())
            }
            if total > 0 {
                let fraction = min(1.0, Double(bytes) / Double(total))
                ProgressView(value: fraction)
            }
        }
        .padding(.vertical, 2)
    }
}
