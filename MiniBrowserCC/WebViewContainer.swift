import SwiftUI
import WebKit

struct HistoryEntry: Identifiable {
    let id = UUID()
    let title: String
    let urlString: String
    let item: WKBackForwardListItem
}

final class WebController: ObservableObject {
    weak var webView: WKWebView?
    let bridge = BridgeManager()

    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var detectedMediaURLs: [String] = []
    @Published var currentMode: AdBlockMode = .light

    func load(urlString: String, searchEngine: SearchEngine = .google) {
        let resolved = URLNormalizer.coerceInputToURL(urlString, engine: searchEngine)
        guard resolved != URLNormalizer.homeURL, let url = URL(string: resolved) else { return }
        webView?.load(URLRequest(url: url))
    }

    func goBack() { webView?.goBack() }
    func reload() { webView?.reload() }

    func go(to historyItem: WKBackForwardListItem) {
        webView?.go(to: historyItem)
    }

    var backHistoryItems: [HistoryEntry] {
        guard let list = webView?.backForwardList.backList else { return [] }
        return list.reversed().map { item in
            let title = (item.title?.isEmpty == false) ? item.title! : item.url.absoluteString
            return HistoryEntry(title: title, urlString: item.url.absoluteString, item: item)
        }
    }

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
    let searchEngine: SearchEngine
    @ObservedObject var store: BrowserStore
    @ObservedObject var controller: WebController
    var onPageChange: (String, String) -> Void
    var onOpenInGroup: (String) -> Void
    var onOpenOutside: (String) -> Void
    var onShareFile: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        controller.bridge.store = store
        controller.bridge.onOpenExternal = { url, newTab in
            if newTab {
                if let active = store.activeTab {
                    store.openChildTab(urlString: url, from: active, activate: true)
                } else {
                    store.openNewTab(urlString: url, title: "Đang tải…", activate: true)
                }
            } else {
                controller.load(urlString: url, searchEngine: store.searchEngine)
            }
        }
        controller.bridge.onShareFile = { fileURL in
            DispatchQueue.main.async {
                onShareFile(fileURL)
            }
        }
        config.userContentController.removeScriptMessageHandler(forName: BridgeManager.handlerName)
        config.userContentController.add(controller.bridge, name: BridgeManager.handlerName)

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        controller.webView = webView
        controller.bridge.webView = webView
        controller.currentMode = adBlockMode

        AdBlockManager.shared.apply(mode: adBlockMode, to: config.userContentController) {
            let resolved = URLNormalizer.coerceInputToURL(urlString, engine: searchEngine)
            if resolved != URLNormalizer.homeURL, let url = URL(string: resolved) {
                webView.load(URLRequest(url: url))
            }
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        if controller.currentMode != adBlockMode {
            controller.applyAdBlock(mode: adBlockMode)
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: BridgeManager.handlerName)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: WebViewContainer
        init(_ parent: WebViewContainer) { self.parent = parent }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let finalURL = webView.url?.absoluteString ?? parent.urlString
            let title = (webView.title?.isEmpty == false) ? (webView.title ?? finalURL) : finalURL
            parent.controller.canGoBack = webView.canGoBack
            parent.controller.canGoForward = webView.canGoForward
            parent.onPageChange(finalURL, title)
            parent.controller.scanMedia()

            if let url = webView.url {
                parent.controller.bridge.injectExtensionsIfNeeded(into: webView, for: url)
            }
        }

        // Long-press link menu: "Mở trong nhóm này" vs "Mở tab ngoài"
        func webView(_ webView: WKWebView,
                     contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
                     completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) {
            guard let linkURL = elementInfo.linkURL else {
                completionHandler(nil)
                return
            }
            let urlStr = linkURL.absoluteString
            let config = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                let openGroup = UIAction(title: "Mở trong nhóm này", image: UIImage(systemName: "rectangle.stack.badge.plus")) { _ in
                    self?.parent.onOpenInGroup(urlStr)
                }
                let openOutside = UIAction(title: "Mở tab ngoài (nhóm mới)", image: UIImage(systemName: "plus.square.on.square")) { _ in
                    self?.parent.onOpenOutside(urlStr)
                }
                let copyClean = UIAction(title: "Copy link sạch", image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = URLNormalizer.cleanURLForCopy(urlStr)
                }
                return UIMenu(title: linkURL.host ?? urlStr, children: [openGroup, openOutside, copyClean])
            }
            completionHandler(config)
        }
    }
}
