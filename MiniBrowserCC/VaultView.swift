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
    @State private var rows = [BrowserStore.Shelf]()
    @State private var query = ""
    @State private var filter = "URL"
    @State private var error: VaultError?
    @State private var draft: BrowserStore.Shelf?
    @State private var source: PersonalToolsWorkspace.Source?
    @State private var loading = true
    @ObservedObject private var jobs = VaultJobs.shared

    private var matches: [BrowserStore.Shelf] {
        rows.filter { r in
            switch filter {
            case "Ảnh": if !r.media.contains(where: { !$0.video }) { return false }
            case "Video": if !r.media.contains(where: { $0.video }) { return false }
            case "Lưới": if r.grids.isEmpty { return false }
            case "Thẻ": if r.metadata.tagIDs == nil { return false }
            case "Ghi chú": if r.metadata.note == nil && r.metadata.alternateNotes.isEmpty { return false }
            default: break
            }
            guard !query.isEmpty else { return true }
            let strings = [r.url.rawValue, r.metadata.note ?? ""] + r.metadata.alternateNotes
            return strings.contains { $0.localizedCaseInsensitiveContains(query) } ||
                store.tagCatalog.contains { r.metadata.tagIDs?.contains($0.id) == true && $0.name.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        let visible = matches
        return List {
            VaultJobStatus()
            if let error {
                Text(error.message)
                Button("Kiểm tra lại Kho", action: refresh)
            }
            if loading { ProgressView() }
            if let draft, let source {
                Section("Trang hiện tại") {
                    Text(verbatim: draft.url.rawValue).lineLimit(2)
                    Button("Lưu URL") {
                        guard source.matches(page()), let intent = store.resourceSaveIntent(for: source.tabID) else {
                            error = .stale
                            return
                        }
                        store.saveResource(intent) { result in
                            if case .failure = result { error = .catalog }
                            reload()
                        }
                    }
                    NavigationLink("Thêm media và lưu trang") {
                        List {
                            VaultJobStatus()
                            VaultImportView(store: store, row: draft, authorized: { source.matches(page()) }, discovery: vaultDiscovery, canScan: { source.matches(page()) })
                        }.navigationTitle("Lưu vào Kho")
                    }
                }
            }
            Section {
                Picker("Lọc Kho", selection: $filter) {
                    ForEach(["URL", "Ảnh", "Lưới", "Video", "Thẻ", "Ghi chú"], id: \.self) { Text($0) }
                }
                if visible.isEmpty && !loading { Text("Không có mục phù hợp.").foregroundStyle(.secondary) }
                ForEach(visible) { row in
                    NavigationLink {
                        ShelfDetail(store: store, row: row, discovery: source?.pageURL == row.url ? vaultDiscovery : nil,
                                    canScan: { source?.pageURL == row.url && source?.matches(page()) == true },
                                    openSource: openSource, changed: reload)
                    } label: {
                        HStack {
                            if filter == "Lưới", let grid = row.grids.last {
                                VaultImage(store: store, asset: grid, maxDimension: 192).frame(width: 64, height: 48)
                            } else if let item = row.media.last(where: { filter == "Video" ? $0.video : filter == "Ảnh" ? !$0.video : true }) {
                                MediaThumb(store: store, item: item)
                            } else if let grid = row.grids.last {
                                VaultImage(store: store, asset: grid, maxDimension: 192).frame(width: 64, height: 48)
                            }
                            VStack(alignment: .leading) {
                                Text(verbatim: row.url.rawValue).foregroundColor(.blue).lineLimit(2)
                                HStack {
                                    if !row.grids.isEmpty { Label("\(row.grids.count)", systemImage: "square.grid.3x3") }
                                    if row.media.contains(where: { $0.video }) { Image(systemName: "film") }
                                    if row.media.contains(where: { !$0.video }) { Image(systemName: "photo") }
                                    if row.metadata.tagIDs != nil { Image(systemName: "tag") }
                                    if row.metadata.note != nil || !row.metadata.alternateNotes.isEmpty { Image(systemName: "note.text") }
                                }.font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Kho")
        .searchable(text: $query, prompt: "URL, thẻ hoặc ghi chú")
        .onChange(of: jobs.revision) { _ in reload() }
        .onAppear { if loading { refresh() } else { reload() } }
    }

    private func reload() {
        rows = store.shelves()
        source = page()
        draft = source.flatMap { store.newShelf(for: $0.tabID, url: $0.pageURL) }
    }

    private func refresh() {
        error = nil
        store.recoverVault { result in
            if case .failure(let failure) = result { error = failure }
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
    @State private var tags = Set<UUID>()
    @State private var selected = Set<UUID>()
    @State private var action: BrowserStore.ShelfAction?
    @State private var confirm = false
    @State private var message = ""
    @State private var busy = false
    @State private var problem: VaultError?
    @State private var targets = [BrowserStore.Shelf]()

    var body: some View {
        List {
            VaultJobStatus()
            if let problem { Text(problem.message).foregroundColor(.red) }
            Section {
                Button(row.url.rawValue) { openSource(row.url) }
                TextField("Đổi URL", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                if let target = targets.first(where: { $0.url == ExactResourceURL(address) }) {
                    Button("Trùng URL · Gộp vào mục này…") { merge(target) }
                } else if address.utf8.elementsEqual(row.url.rawValue.utf8) == false {
                    if store.metadata(for: ExactResourceURL(address)) != nil {
                        Text("URL đích có ghi chú hoặc thẻ tạm. Lưu URL đích rồi gộp để giữ cả hai.")
                    } else {
                        Button("Lưu URL mới") { apply(.rename(ExactResourceURL(address))) }
                    }
                }
            }
            Section("Ghi chú và thẻ") {
                TextField("Ghi chú", text: $note, axis: .vertical)
                ForEach(Array(row.metadata.alternateNotes.enumerated()), id: \.offset) { entry in
                    Text(verbatim: entry.element).textSelection(.enabled)
                }
                ForEach(store.tagCatalog) { tag in
                    Toggle(tag.name, isOn: Binding(get: { tags.contains(tag.id) }, set: { active in
                        if active { tags.insert(tag.id) } else { tags.remove(tag.id) }
                    }))
                }
                Button("Lưu ghi chú và thẻ") {
                    let ids = store.tagCatalog.map(\.id).filter(tags.contains)
                    apply(.annotate(ResourceMetadata(tagIDs: ids.isEmpty ? nil : ids, note: note.isEmpty ? nil : note,
                                                       alternateNotes: row.metadata.alternateNotes)))
                }
            }
            VaultImportView(store: store, row: row, discovery: discovery, canScan: canScan)
            Section("Media · \(row.ids.count)") {
                ForEach(row.media.reversed()) { item in
                    HStack {
                        select(item.id)
                        NavigationLink {
                            LocalMediaDetail(store: store, row: row, item: item)
                        } label: {
                            MediaThumb(store: store, item: item)
                            Text(item.video ? "Video" : "Ảnh")
                            Text(ByteCountFormatter.string(fromByteCount: Int64(item.bytes), countStyle: .file)).font(.caption)
                        }
                    }
                }
                ForEach(row.grids.reversed()) { grid in
                    HStack {
                        select(grid.id)
                        NavigationLink {
                            List {
                                VaultImage(store: store, asset: grid, maxDimension: 4096)
                                Text("\(grid.capture.validFrames)/\(grid.capture.preset) khung xác minh")
                                Text(verbatim: grid.capture.source.rawValue).textSelection(.enabled)
                                if let locator = grid.capture.locator { Text(verbatim: locator.rawValue).textSelection(.enabled) }
                            }
                        } label: {
                            VaultImage(store: store, asset: grid, maxDimension: 192).frame(width: 64, height: 48)
                            Text("CCCLB")
                        }
                    }
                }
            }
            operations
        }
        .navigationTitle("Trang đã lưu")
        .disabled(busy)
        .task { if address.isEmpty { reset() } }
        .onChange(of: jobs.revision) { _ in
            // A media completion must not erase a note or URL still being typed.
            let current = store.shelves()
            guard let fresh = current.first(where: { $0.id == row.id }) else { dismiss(); return }
            targets = current.filter { $0.id != row.id }
            if fresh.metadata == row.metadata && fresh.url == row.url {
                row = fresh
                selected.formIntersection(fresh.ids)
            } else { problem = .stale }
            changed()
        }
        .confirmationDialog(message, isPresented: $confirm, titleVisibility: .visible) {
            Button("Xác nhận", role: .destructive) { if let action { apply(action) } }
        }
    }

    private var operations: some View {
        Section {
            if !selected.isEmpty {
                Menu("Chuyển \(selected.count) mục đến…") {
                    ForEach(targets) { target in Button(target.url.rawValue) { apply(.move(selected, target)) } }
                }
                Button("Xóa \(selected.count) mục", role: .destructive) {
                    ask(.remove(selected), "Xóa vĩnh viễn \(selected.count) mục media? Giữ trang và ghi chú. Không thể hoàn tác.")
                }
            }
            Menu("Gộp trang vào…") {
                ForEach(targets) { target in Button(target.url.rawValue) { merge(target) } }
            }
            Button("Xóa trang khỏi Kho", role: .destructive) {
                ask(.erase, "Xóa vĩnh viễn URL, \(row.ids.count) media, ghi chú và liên kết thẻ của trang? Giữ tab và danh sách thẻ chung. Không thể hoàn tác.")
            }
        }.disabled(jobs.running)
    }

    private func select(_ id: UUID) -> some View {
        Button {
            if !selected.insert(id).inserted { selected.remove(id) }
        } label: { Image(systemName: selected.contains(id) ? "checkmark.circle.fill" : "circle") }
            .buttonStyle(.borderless).accessibilityLabel("Chọn media")
    }

    private func ask(_ next: BrowserStore.ShelfAction, _ text: String) {
        action = next
        message = text
        confirm = true
    }

    private func merge(_ target: BrowserStore.Shelf) {
        ask(.merge(target), "Chuyển toàn bộ media, thẻ và ghi chú vào \(target.url.rawValue), rồi xóa mục hiện tại? Không thể hoàn tác.")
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

struct VaultImage: View {
    private struct Key: Equatable {
        let assetID: UUID
        let maxDimension: Int
    }

    let asset: VaultAsset
    let maxDimension: Int
    let readImage: (VaultAsset) async throws -> Data
    @State private var loaded: (Key, UIImage)?
    @State private var failed: (Key, VaultError)?

    init(store: BrowserStore, asset: VaultAsset, maxDimension: Int) {
        self.init(asset: asset, maxDimension: maxDimension, readImage: store.readVaultImage)
    }

    init(asset: VaultAsset, maxDimension: Int, readImage: @escaping (VaultAsset) async throws -> Data) {
        self.asset = asset
        self.maxDimension = maxDimension
        self.readImage = readImage
    }

    var body: some View {
        let key = Key(assetID: asset.id, maxDimension: maxDimension)
        ZStack {
            if let (loadedKey, image) = loaded, loadedKey == key {
                Image(uiImage: image).resizable().scaledToFit()
                    .accessibilityLabel("Ảnh lưới khung hình video")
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
            do {
                try Task.checkCancellation()
                let jpeg = try await readImage(asset)
                try Task.checkCancellation()
                let frame = try await VaultImageDecoder.shared.decode(jpeg, maxDimension: maxDimension)
                try Task.checkCancellation()
                loaded = (key, UIImage(cgImage: frame))
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                failed = (key, error as? VaultError ?? .storage)
            }
        }
    }
}

private actor VaultImageDecoder {
    static let shared = VaultImageDecoder()

    func decode(_ jpeg: Data, maxDimension: Int) throws -> CGImage {
        try Task.checkCancellation()
        let timing = Diagnostics.shared.begin()
        defer { Diagnostics.shared.end(.vaultDecode, timing) }
        guard let frame = CCCLBImage.thumbnail(jpeg, maxDimension: maxDimension) else { throw VaultError.damaged }
        return frame
    }
}
