// AuthPopupSheet.swift — MiniCC v0.3.2
import SwiftUI
import WebKit

/// Sheet WKWebView tạm cho popup OAuth (Google / Facebook / X) giữ nguyên window.opener.
/// v0.3.2: Gắn Coordinator riêng để xử lý nested popup, window.close(), và bỏ qua lỗi điều hướng tạm 102/-999 mà không đụng tab gốc.
struct AuthPopupSheet: View {
    let webView: WKWebView
    let onClose: () -> Void

    var body: some View {
        NavigationView {
            AuthPopupRepresentable(webView: webView, onClose: onClose)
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
    let onClose: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onClose: onClose)
    }

    func makeUIView(context: Context) -> WKWebView {
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let onClose: () -> Void

        init(onClose: @escaping () -> Void) {
            self.onClose = onClose
        }

        func webViewDidClose(_ webView: WKWebView) {
            DispatchQueue.main.async { [weak self] in
                self?.onClose()
            }
        }

        func webView(_ webView: WKWebView,
                     createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            // Cho phép các bước chuyển hướng OAuth mở tiếp ngay trong cùng popup
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
            }
            return nil
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if nsErr.code == NSURLErrorCancelled || nsErr.code == 102 {
                return
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if nsErr.code == NSURLErrorCancelled || nsErr.code == 102 {
                return
            }
        }
    }
}
