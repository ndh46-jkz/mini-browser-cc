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
            let result = try await view.callAsyncJavaScript(Self.probe, arguments: ["variant": name],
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

    private static let probe = #"""
    const events = [];
    const started = performance.now();
    const record = (event) => {
        if (events.length < 40) events.push({event, ms: Math.round(performance.now() - started)});
    };
    let media, objectURL, video;
    const listeners = [];
    const on = (target, name) => {
        const callback = () => record(name);
        target.addEventListener(name, callback);
        listeners.push(() => target.removeEventListener(name, callback));
    };
    const result = {variant, mse: typeof MediaSource === 'function',
        mms: typeof ManagedMediaSource === 'function', events};
    try {
        if (!result.mms) { result.unsupported = true; return result; }
        const original = document.getElementById('v');
        video = variant === 'freshElement' ? document.createElement('video') : original.cloneNode(false);
        video.removeAttribute('src');
        original.pause(); original.removeAttribute('src'); original.load();
        original.replaceWith(video);
        video.muted = true;
        video.playsInline = true;
        video.disableRemotePlayback = variant !== 'remoteEnabled';
        video.removeAttribute('crossorigin');
        for (const name of ['loadstart', 'emptied', 'error', 'abort', 'loadedmetadata', 'canplay']) on(video, name);
        media = new ManagedMediaSource();
        record('constructed');
        for (const name of ['sourceopen', 'sourceclose', 'sourceended', 'startstreaming', 'endstreaming']) on(media, name);
        objectURL = URL.createObjectURL(media);
        record('objectURLCreated');
        if (variant === 'loadBeforeSource') { video.load(); record('loadBeforeSource'); }
        if (variant === 'srcProperty') video.src = objectURL;
        else {
            const source = document.createElement('source');
            source.src = objectURL;
            source.type = 'video/mp4';
            video.appendChild(source);
        }
        record('sourceAssigned');
        if (variant !== 'noLoad') { video.load(); record('loadCalled'); }
        if (variant !== 'noPlay') {
            video.play().then(() => record('playResolved'), error => {
                result.playError = error.name; record('playRejected');
            });
        }
        // Fixed observation window for attachment only. No metadata is expected without media bytes.
        await new Promise(resolve => setTimeout(resolve, 3000));
        Object.assign(result, {readyState: video.readyState, networkState: video.networkState,
            mediaError: video.error?.code ?? 0, mediaState: media.readyState,
            connected: video.isConnected, remoteDisabled: video.disableRemotePlayback,
            sourceChildren: video.querySelectorAll('source').length, hasCurrentSource: !!video.currentSrc,
            opened: events.some(e => e.event === 'sourceopen')});
    } catch (error) {
        result.exception = error.name;
    } finally {
        if (video) {
            video.pause(); video.removeAttribute('src');
            video.querySelectorAll('source').forEach(source => source.remove());
            video.load();
            await new Promise(resolve => setTimeout(resolve, 50));
            result.closedAfterDetach = media?.readyState === 'closed';
        }
        listeners.forEach(remove => remove());
        if (objectURL) URL.revokeObjectURL(objectURL);
        record('cleaned');
    }
    return result;
    """#
}
