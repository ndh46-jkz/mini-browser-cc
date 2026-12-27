import SwiftUI
import WebKit

// Only this host observes presentation changes. The browser remains mounted underneath.
struct PersonalToolsSheetHost: View {
    @ObservedObject var presentation: PersonalToolsPresentation
    let currentSource: () -> PersonalToolsWorkspace.Source?
    let mountedView: (TabID) -> WKWebView?
    let isPiPActive: () -> Bool

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .sheet(item: $presentation.workspace) { workspace in
                PersonalToolsSheet(workspace: workspace, presentation: presentation, currentSource: currentSource,
                                   mountedView: mountedView, isPiPActive: isPiPActive)
            }
    }
}

private struct PersonalToolsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let workspace: PersonalToolsWorkspace
    let presentation: PersonalToolsPresentation
    let currentSource: () -> PersonalToolsWorkspace.Source?
    let mountedView: (TabID) -> WKWebView?
    let isPiPActive: () -> Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        CCCLBWorkspaceView(workspace: workspace, presentation: presentation, currentSource: currentSource,
                                           mountedView: mountedView, isPiPActive: isPiPActive, done: { dismiss() })
                    } label: {
                        Label("CCCLB", systemImage: "film")
                    }
                    .disabled(workspace.source?.document == nil)
                } footer: {
                    if workspace.source == nil {
                        Text("Mở Công cụ cá nhân từ trang chứa video.")
                    } else if workspace.source?.document == nil {
                        Text("Trang nguồn chưa sẵn sàng. Hãy tải lại trang rồi thử lại.")
                    }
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
