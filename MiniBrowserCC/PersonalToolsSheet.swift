import SwiftUI
import WebKit

// Only this host observes presentation changes. The browser remains mounted underneath.
struct PersonalToolsSheetHost: View {
    @ObservedObject var presentation: PersonalToolsPresentation
    let currentSource: () -> PersonalToolsWorkspace.Source?
    let mountedView: (TabID) -> WKWebView?
    let mediaFrame: (TabID, WKWebView) -> WKFrameInfo?
    let vaultDiscovery: WebController
    let store: BrowserStore
    let openVaultSource: (ExactResourceURL) -> Void
    @State private var pendingVaultSource: ExactResourceURL? = nil

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .sheet(item: $presentation.workspace, onDismiss: {
                guard let source = pendingVaultSource else { return }
                pendingVaultSource = nil
                openVaultSource(source)
            }) { workspace in
                PersonalToolsSheet(workspace: workspace, presentation: presentation, currentSource: currentSource,
                                   mountedView: mountedView, mediaFrame: mediaFrame, vaultDiscovery: vaultDiscovery, store: store,
                                   queueVaultSource: { pendingVaultSource = $0 })
            }
    }
}

private struct PersonalToolsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let workspace: PersonalToolsWorkspace
    let presentation: PersonalToolsPresentation
    let currentSource: () -> PersonalToolsWorkspace.Source?
    let mountedView: (TabID) -> WKWebView?
    let mediaFrame: (TabID, WKWebView) -> WKFrameInfo?
    let vaultDiscovery: WebController
    let store: BrowserStore
    let queueVaultSource: (ExactResourceURL) -> Void

    var body: some View {
        NavigationStack {
            List {
                NavigationLink("Ảnh riêng") { AlbumView(parent: nil) }
                Section {
                    NavigationLink {
                        CCCLBWorkspaceView(workspace: workspace, presentation: presentation, currentSource: currentSource,
                                           mountedView: mountedView, mediaFrame: mediaFrame, store: store, done: { dismiss() })
                    } label: {
                        Label("CCCLB", systemImage: "film")
                    }
                    .disabled(workspace.source == nil)
                } footer: {
                    if workspace.source == nil {
                        Text("Mở Công cụ cá nhân từ trang chứa video.")
                    } else if workspace.source?.document == nil {
                        Text("Trang nguồn đang tải hoặc chưa được WebKit xác nhận.")
                    }
                }
                NavigationLink {
                    VaultView(store: store, page: {
                        guard let source = presentation.validatedSource(for: workspace.id, against: currentSource()),
                              source.directMediaType == nil, let parts = MediaDiscovery.httpURL(source.pageURL.rawValue),
                              !["mp4","m3u8","m4v","mov"].contains(parts.url?.pathExtension.lowercased() ?? "") else { return nil }
                        return source
                    }, vaultDiscovery: vaultDiscovery, openSource: { source in
                        queueVaultSource(source)
                        dismiss()
                    })
                } label: {
                    Label("Kho", systemImage: "archivebox")
                }
            }
            .navigationTitle("Công cụ cá nhân")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { dismiss() }
                }
            }
        }
    }
}
