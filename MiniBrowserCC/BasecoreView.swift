// BasecoreView.swift — MiniCC v0.3.0 (extracted from ContentView.swift)
import SwiftUI
import WebKit

struct BasecoreView: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) var dismiss

    private var linkedIndexURL: URL? {
        guard let folder = store.resolveBasecoreFolderURL() else { return nil }
        let candidate = folder.appendingPathComponent("index.html")
        let accessing = folder.startAccessingSecurityScopedResource()
        let exists = FileManager.default.fileExists(atPath: candidate.path)
        if accessing { folder.stopAccessingSecurityScopedResource() }
        return exists ? folder : nil
    }

    private var localIndexURL: URL? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let candidate = docs.appendingPathComponent("Basecore/index.html")
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    var body: some View {
        NavigationView {
            VStack {
                if let folder = linkedIndexURL {
                    ScopedLocalFileWebView(folderURL: folder, fileName: "index.html")
                } else if let url = localIndexURL {
                    LocalFileWebView(fileURL: url)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "folder.badge.plus")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Text("Basecore (Chỉ đọc)")
                            .font(.headline)
                        Text("Vào Cài đặt → Liên kết thư mục Basecore để trỏ thẳng vào vault-secure của Scriptable (không cần chép tay), hoặc chép bản backup vào Documents/Basecore.")
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .foregroundColor(.secondary)
                            .padding(.horizontal)
                    }
                }
            }
            .navigationTitle("Basecore (Chỉ đọc)")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}

struct LocalFileWebView: UIViewRepresentable {
    let fileURL: URL
    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView()
        wv.loadFileURL(fileURL, allowingReadAccessTo: fileURL.deletingLastPathComponent())
        return wv
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct ScopedLocalFileWebView: UIViewRepresentable {
    let folderURL: URL
    let fileName: String

    func makeCoordinator() -> Coordinator { Coordinator(folderURL: folderURL) }

    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView()
        let started = folderURL.startAccessingSecurityScopedResource()
        context.coordinator.didStartAccessing = started
        let indexURL = folderURL.appendingPathComponent(fileName)
        wv.loadFileURL(indexURL, allowingReadAccessTo: folderURL)
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        if coordinator.didStartAccessing {
            coordinator.folderURL.stopAccessingSecurityScopedResource()
            coordinator.didStartAccessing = false
        }
    }

    final class Coordinator {
        let folderURL: URL
        var didStartAccessing = false
        init(folderURL: URL) { self.folderURL = folderURL }
    }
}