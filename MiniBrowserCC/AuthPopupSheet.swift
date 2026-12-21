// AuthPopupSheet.swift — MiniCC v0.3.0 (extracted from ContentView.swift)
import SwiftUI
import WebKit

/// v0.2.17: Sheet WKWebView tạm cho popup OAuth (Google / Facebook) giữ nguyên window.opener.
struct AuthPopupSheet: View {
    let webView: WKWebView
    let onClose: () -> Void

    var body: some View {
        NavigationView {
            AuthPopupRepresentable(webView: webView)
                .navigationTitle("Đăng nhập")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Đóng") { onClose() }
                    }
                }
        }
    }
}

private struct AuthPopupRepresentable: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}