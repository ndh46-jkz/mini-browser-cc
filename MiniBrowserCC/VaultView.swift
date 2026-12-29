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
    let openSource: (ExactResourceURL) -> Void
    @State private var rows: [BrowserStore.VaultRow] = []
    @State private var loading = true
    @State private var error: VaultError? = nil

    var body: some View {
        List {
            if loading {
                ProgressView("Đang mở Kho…")
            } else if rows.isEmpty {
                Text("Chưa có ảnh đã lưu.").foregroundStyle(.secondary)
            }
            if let error {
                Section {
                    Text(error.message)
                    Button("Kiểm tra lại Kho", action: refresh)
                }
            }
            ForEach(rows) { row in
                NavigationLink {
                    VaultDetail(store: store, row: row, openSource: openSource, didDelete: updateRows)
                } label: {
                    HStack {
                        VaultImage(store: store, asset: row.asset, maxDimension: 192)
                            .frame(width: 72, height: 56)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: row.asset.capture.source.rawValue).lineLimit(2)
                            Text(row.asset.capture.created, format: .dateTime.day().month().year())
                                .foregroundStyle(.secondary)
                                .font(.caption)
                        }
                    }
                }
            }
        }
        .navigationTitle("Kho")
        .task { refresh() }
    }

    private func updateRows() { rows = store.vaultRows() }

    private func refresh() {
        loading = true
        error = nil
        store.recoverVault { result in
            if case .failure(let failure) = result { error = failure }
            updateRows()
            loading = false
        }
    }
}

private struct VaultDetail: View {
    @Environment(\.dismiss) private var dismiss
    let store: BrowserStore
    let row: BrowserStore.VaultRow
    let openSource: (ExactResourceURL) -> Void
    let didDelete: () -> Void
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var error: VaultError? = nil

    var body: some View {
        List {
            Section {
                VaultImage(store: store, asset: row.asset, maxDimension: 4096)
                    .frame(minHeight: 100)
                Text(verbatim: row.asset.capture.source.rawValue).textSelection(.enabled)
                Button("Mở trang nguồn") { openSource(row.asset.capture.source) }
                Text("\(row.asset.capture.validFrames)/\(row.asset.capture.preset) khung xác minh")
                Text(row.asset.capture.created, format: .dateTime.day().month().year().hour().minute())
            }
            Section("Ghi chú và thẻ") {
                if let note = row.metadata.note { Text(verbatim: note).textSelection(.enabled) }
                ForEach(Array(row.metadata.alternateNotes.enumerated()), id: \.offset) { entry in
                    Text(verbatim: entry.element).textSelection(.enabled)
                }
                let tags = store.tagCatalog.filter { row.metadata.tagIDs?.contains($0.id) == true }
                if !tags.isEmpty { Text(verbatim: tags.map(\.name).joined(separator: " · ")) }
                if row.metadata.isEmpty { Text("Chưa có ghi chú hoặc thẻ.").foregroundStyle(.secondary) }
            }
            Section {
                if deleting { ProgressView("Đang xóa ảnh…") }
                if let error { Text(error.message) }
                Button("Xóa ảnh", role: .destructive) { confirmDelete = true }
                    .disabled(deleting)
            }
        }
        .navigationTitle("Ảnh đã lưu")
        .confirmationDialog("Xóa ảnh này khỏi Kho?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Xóa ảnh", role: .destructive, action: delete)
        } message: {
            Text("Trang đã lưu, ghi chú, thẻ và các ảnh khác vẫn được giữ.")
        }
    }

    private func delete() {
        deleting = true
        error = nil
        let background = VaultBackgroundActivity()
        store.deleteVault(row.asset) { result in
            background.end()
            deleting = false
            didDelete()
            switch result {
            case .success: dismiss()
            case .failure(let failure): error = failure
            }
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
