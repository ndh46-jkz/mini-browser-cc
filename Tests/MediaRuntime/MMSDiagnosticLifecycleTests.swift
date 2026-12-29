#if MMS_DEVICE_DIAGNOSTIC
import UIKit
import XCTest
@testable import MiniBrowserCC

final class MMSDiagnosticLifecycleTests: XCTestCase {
    @MainActor
    func testCancellationReleasesDiagnosticResources() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        let host = try XCTUnwrap(window.rootViewController?.view)
        let runner = MMSDiagnostic()
        runner.start(in: host)
        try await Task.sleep(nanoseconds: 150_000_000)
        runner.stop()
        XCTAssertTrue(runner.resourcesReleased)
        XCTAssertTrue(host.subviews.isEmpty)
        runner.stop()
        XCTAssertTrue(runner.resourcesReleased)
    }
}
#endif
