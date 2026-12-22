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
        if mounted?.superview !== uiView || controller.webView !== mounted || controller.activeTabID != tab.id {
            mountWebView(into: uiView)
        } else {
            pool.updateCallbacksIfMounted(
                tab: tab,
                onPageChange: onPageChange,
                onOpenInGroup: onOpenInGroup,
                onOpenOutside: onOpenOutside,
                onOpenDuplicate: onOpenDuplicate,
                onShareFile: onShareFile,
                onBlockPopup: onBlockPopup
            )
            if controller.currentMode != adBlockMode {
                pool.setAppliedMode(tabID: tab.id, mode: adBlockMode)
                controller.applyAdBlock(mode: adBlockMode)
            }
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