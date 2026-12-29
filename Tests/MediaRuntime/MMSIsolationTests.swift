import UIKit
import WebKit
import XCTest

// Focused diagnostic experiment. No network, media bytes, hls.js or CCCLB engine.
final class MMSIsolationTests: XCTestCase {
    @MainActor
    func testRawManagedMediaSource() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        let host = try XCTUnwrap(window.rootViewController?.view)
        let cases = ["baseline", "pageWorld", "defaultConfiguration", "noCSP", "srcProperty",
                     "noLoad", "remoteEnabled", "freshElement", "noPlay", "loadBeforeSource", "standardControl", "baseline"]
        for name in cases {
            let config = WKWebViewConfiguration()
            if name != "defaultConfiguration" && name != "standardControl" {
                config.websiteDataStore = .nonPersistent()
                config.processPool = WKProcessPool()
                config.allowsInlineMediaPlayback = true
                config.allowsPictureInPictureMediaPlayback = false
                config.allowsAirPlayForMediaPlayback = false
                config.mediaTypesRequiringUserActionForPlayback = []
                config.preferences.javaScriptCanOpenWindowsAutomatically = false
            }
            let world: WKContentWorld = ["pageWorld", "standardControl"].contains(name) ? .page : .world(name: "MiniCC.CCCLB.Capture")
            let view = WKWebView(frame: host.bounds, configuration: config)
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            host.addSubview(view)
            defer { view.stopLoading(); view.removeFromSuperview() }
            let csp = ["noCSP", "standardControl"].contains(name) ? "" : """
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'; media-src https: http: blob:; connect-src https: http:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
                """
            view.loadHTMLString("""
                <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
                <meta name="referrer" content="no-referrer">\(csp)
                <body style="margin:0;background:#000"><video id="v" muted playsinline preload="auto"
                disablepictureinpicture controlslist="noremoteplayback"
                style="display:block;width:100%;height:100vh;object-fit:contain"></video>
                """, baseURL: nil)
            let deadline = ProcessInfo.processInfo.systemUptime + 8
            while view.isLoading, ProcessInfo.processInfo.systemUptime < deadline {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTAssertFalse(view.isLoading, "Probe document loading: \(name)")
            let result = try await view.callAsyncJavaScript(try Self.probe, arguments: ["variant": name],
                                                           in: nil, contentWorld: world)
            let data = try JSONSerialization.data(withJSONObject: try XCTUnwrap(result as? [String: Any]), options: [.sortedKeys])
            let line = try XCTUnwrap(String(data: data, encoding: .utf8))
            print("MMS isolation \(name): \(line)")
            let attachment = XCTAttachment(string: line)
            attachment.name = "MMS isolation \(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    private static var probe: String {
        get throws {
            try String(contentsOf: XCTUnwrap(Bundle.main.url(forResource: "MMSProbe", withExtension: "js")), encoding: .utf8)
        }
    }
}
