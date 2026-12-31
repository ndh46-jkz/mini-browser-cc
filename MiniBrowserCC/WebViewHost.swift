// MiniCC — WebViewHost.swift (split from WebViewContainer.swift)
import SwiftUI
import WebKit
import UIKit

struct WebViewHost: UIViewRepresentable {
    let tab: BrowserTab
    let adBlockMode: AdBlockMode
    let searchEngine: SearchEngine
    let store: BrowserStore
    let controller: WebController
    let pool: WebViewPool
    var onPageChange: (UUID, String, String) -> Void
    var onOpenInGroup: (BrowserTab, String, Bool) -> Void
    var onOpenOutside: (String, Bool) -> Void
    var onOpenDuplicate: (BrowserTab, String) -> Void
    var onShareFile: (URL) -> Void
    var onBlockPopup: (String) -> Void

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .systemBackground
        mountWebView(into: container)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let mounted = pool.mountedWebView(for: tab.id)
        if let mounted, mounted.superview === uiView, controller.webView === mounted, controller.activeTabID == tab.id {
            pool.updateCallbacksIfMounted(
                tab: tab,
                onPageChange: onPageChange,
                onOpenInGroup: onOpenInGroup,
                onOpenOutside: onOpenOutside,
                onOpenDuplicate: onOpenDuplicate,
                onShareFile: onShareFile,
                onBlockPopup: onBlockPopup
            )
            controller.attachIfNeeded(webView: mounted, tabID: tab.id, mode: adBlockMode)
            pool.updateAdBlock(tabID: tab.id, mode: adBlockMode)
        } else {
            mountWebView(into: uiView)
        }
    }

    private func mountWebView(into container: UIView) {
        controller.poolRef = pool
        let wv = pool.webView(
            for: tab,
            adBlockMode: adBlockMode,
            searchEngine: searchEngine,
            store: store,
            controller: controller,
            onPageChange: onPageChange,
            onOpenInGroup: onOpenInGroup,
            onOpenOutside: onOpenOutside,
                onOpenDuplicate: onOpenDuplicate,
            onShareFile: onShareFile,
            onBlockPopup: onBlockPopup
        )
        if wv.superview !== container {
            container.subviews.forEach { $0.removeFromSuperview() }
            wv.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(wv)
            NSLayoutConstraint.activate([
                wv.topAnchor.constraint(equalTo: container.topAnchor),
                wv.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                wv.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                wv.trailingAnchor.constraint(equalTo: container.trailingAnchor)
            ])
        }
    }
}
struct QuickStage: UIViewRepresentable {
    let pool: WebViewPool
    func makeUIView(context: Context) -> UIView {
        let stage = UIView()
        stage.isUserInteractionEnabled = false
        stage.accessibilityElementsHidden = true
        stage.alpha = 0.02
        pool.quickStage = stage
        return stage
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
