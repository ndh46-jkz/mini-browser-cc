import SwiftUI
import WebKit

final class WebController: ObservableObject {
    weak var webView: WKWebView?
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var detectedMediaURLs: [String] = []
    @Published var currentMode: AdBlockMode = .light

    func load(urlString: String) {
        guard let url = URL(string: URLNormalizer.coerceInputToURL(urlString)) else { return }
        webView?.load(URLRequest(url: url))
    }

    func goBack() { webView?.goBack() }
    func reload() { webView?.reload() }

    func applyAdBlock(mode: AdBlockMode) {
        guard let wv = webView else { return }
        currentMode = mode
        AdBlockManager.shared.apply(mode: mode, to: wv.configuration.userContentController) { [weak wv] in
            wv?.reload()
        }
    }

    func scanMedia() {
        let js = """
        (() => {
            const urls = new Set();
            document.querySelectorAll('video, audio, source').forEach(el => {
                const s = el.currentSrc || el.src;
                if (s && s.startsWith('http')) urls.add(s);
            });
            return Array.from(urls);
        })();
        """
        webView?.evaluateJavaScript(js) { [weak self] result, _ in
            if let list = result as? [String] {
                DispatchQueue.main.async {
                    self?.detectedMediaURLs = list
                }
            }
        }
    }
}

struct WebViewContainer: UIViewRepresentable {
    let urlString: String
    let adBlockMode: AdBlockMode
    @ObservedObject var controller: WebController
    var onPageChange: (String, String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        controller.webView = webView
        controller.currentMode = adBlockMode

        AdBlockManager.shared.apply(mode: adBlockMode, to: config.userContentController) {
            if let url = URL(string: URLNormalizer.coerceInputToURL(urlString)) {
                webView.load(URLRequest(url: url))
            }
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if controller.currentMode != adBlockMode {
            controller.applyAdBlock(mode: adBlockMode)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: WebViewContainer
        init(_ parent: WebViewContainer) { self.parent = parent }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let finalURL = webView.url?.absoluteString ?? parent.urlString
            let title = (webView.title?.isEmpty == false) ? (webView.title ?? finalURL) : finalURL
            parent.controller.canGoBack = webView.canGoBack
            parent.controller.canGoForward = webView.canGoForward
            parent.onPageChange(finalURL, title)
            parent.controller.scanMedia()
        }
    }
}
