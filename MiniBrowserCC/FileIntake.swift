import SwiftUI
import UniformTypeIdentifiers

// Ask Files to materialize a copy. Providers sometimes advertise only public.data.
// Validation belongs to the image/video decoder or backup inspector, never the suffix.
struct FileIntake: UIViewControllerRepresentable {
    var multiple = false
    var export: URL? = nil
    let finished: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finished) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker: UIDocumentPickerViewController
        if let export {
            picker = UIDocumentPickerViewController(forExporting: [export], asCopy: true)
        } else {
            picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
            picker.allowsMultipleSelection = multiple
            Diagnostics.shared.count(.filesPresented)
        }
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private var completion: (([URL]) -> Void)?
        init(_ completion: @escaping ([URL]) -> Void) { self.completion = completion }

        private func finish(_ urls: [URL]) {
            guard let completion else { return }
            self.completion = nil
            Diagnostics.shared.quantity(urls.isEmpty ? .filesCancelled : .filesPicked, UInt64(urls.count))
            completion(urls)
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(urls)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish([]) }
    }

    nonisolated static func copy(_ url: URL, to destination: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try DataBackup.coordinatedRead(url) { source in
                let attrs = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard attrs.isRegularFile == true, attrs.isSymbolicLink != true else { throw CocoaError(.fileReadUnsupportedScheme) }
                try FileManager.default.copyItem(at: source, to: destination)
            }
        } catch {
            Diagnostics.shared.count(.filesReadFailure)
            throw error
        }
    }
}

// Files placed here are user input. Never remove or automatically restore them.
struct ImportInbox: View {
    let select: (URL) -> Void
    @State private var items: [URL] = []
    @State private var failed = false

    var body: some View {
        Menu("Documents/MiniCC-Import") {
            ForEach(items, id: \.self) { url in
                Button(url.lastPathComponent) { select(url) }
            }
            if items.isEmpty { Text(failed ? "Không đọc được thư mục" : "Chưa có tệp") }
            Button("Đọc lại") { Task { await reload() } }
        }.task { await reload() }
    }

    private func reload() async {
        do {
            items = try await Task.detached(priority: .utility) {
                let fm = FileManager.default
                let folder = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("MiniCC-Import")
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                    throw CocoaError(.fileReadNoPermission)
                }
                let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
                return try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
                    .filter {
                        let info = try $0.resourceValues(forKeys: Set(keys))
                        return info.isRegularFile == true && info.isSymbolicLink != true
                    }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            }.value
            failed = false
        } catch { items = []; failed = true }
    }
}
