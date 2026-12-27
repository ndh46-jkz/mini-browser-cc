import SwiftUI

// Only this host observes presentation changes. The browser remains mounted underneath.
struct PersonalToolsSheetHost: View {
    @ObservedObject var presentation: PersonalToolsPresentation

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .sheet(item: $presentation.workspace) { workspace in
                PersonalToolsSheet(hasSourcePage: workspace.source != nil)
            }
    }
}

private struct PersonalToolsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let hasSourcePage: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("CCCLB", systemImage: "film")
                            .font(.body.weight(.semibold))
                        Text("Chưa khả dụng")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                } footer: {
                    if !hasSourcePage {
                        Text("Không có trang web nguồn.")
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
