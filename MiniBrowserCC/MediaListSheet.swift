// MediaListSheet.swift — MiniCC v0.3.0 (extracted from ContentView.swift)
import SwiftUI

struct MediaListSheet: View {
    let urls: [String]
    let status: GetVideoStatus
    var onRefresh: () -> Void
    var onCopy: (String) -> Void
    var onBlockPattern: (String) -> Void
    var onOpenBasecore: () -> Void
    @Environment(\.dismiss) private var dismiss

    private func hostLabel(for urlString: String) -> String {
        URL(string: urlString)?.host ?? "stream"
    }

    var body: some View {
        NavigationView {
            List {
                if status == .searching {
                    ProgressView("Đang dò video…")
                }
                if let message = status.message {
                    Text(message).font(.footnote).foregroundColor(.secondary)
                }
                if !urls.isEmpty {
                    ForEach(Array(urls.enumerated()), id: \.offset) { _, urlString in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(hostLabel(for: urlString))
                                    .font(.caption.bold())
                                    .foregroundColor(.blue)
                                Text(urlString)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.primary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 4)
                            Button {
                                UIPasteboard.general.string = urlString
                                Diagnostics.shared.usage(.mediaCopy, surface: .mediaSheet)
                                onCopy("Đã copy link stream")
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.subheadline)
                                    .frame(width: 30, height: 30)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            if !MediaDiscovery.isTemporary(urlString) {
                                Button(role: .destructive) {
                                    Diagnostics.shared.usage(.mediaBlockPattern, surface: .mediaSheet)
                                    onBlockPattern(urlString)
                                } label: {
                                    Image(systemName: "hand.raised.slash")
                                        .font(.subheadline)
                                        .frame(width: 30, height: 30)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(urls.isEmpty ? "Get Video" : "Media (\(urls.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarLeading) {
                    if !urls.isEmpty {
                        Button("Copy hết") {
                            UIPasteboard.general.string = urls.joined(separator: "\n")
                            onCopy("Đã copy \(urls.count) link")
                        }
                    }
                    Button("Basecore") {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                            Diagnostics.shared.usage(.mediaSendToBasecore, surface: .mediaSheet)
                            onOpenBasecore()
                        }
                    }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button(action: onRefresh) { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("Dò lại video").disabled(status == .searching)
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}