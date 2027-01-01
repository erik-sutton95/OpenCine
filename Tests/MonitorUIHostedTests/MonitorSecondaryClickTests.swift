#if os(iOS)
    import UIKit
    import XCTest

    @testable import MonitorUI

    /// UIKit needs the SIMULATED application host's scene to complete modal transitions.
    @MainActor
    final class MonitorSecondaryClickTests: XCTestCase {
        func testTheFrontPresentationFollowsPresentedControllers() async throws {
            let scene = try XCTUnwrap(
                UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first { $0.activationState == .foregroundActive })
            let previous = scene.keyWindow
            let window = UIWindow(windowScene: scene)
            let base = UIViewController()
            let region = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
            base.view.addSubview(region)
            window.rootViewController = base
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                window.rootViewController = nil
                previous?.makeKey()
            }
            XCTAssertTrue(MonitorSecondaryClick.answers(region, in: window))

            // Keep the covered region attached so only the front presentation excludes it.
            let page = UIViewController()
            page.modalPresentationStyle = .overFullScreen
            let cell = UIView(frame: CGRect(x: 20, y: 20, width: 100, height: 80))
            page.view.addSubview(cell)
            await withCheckedContinuation { shown in
                base.present(page, animated: false) { shown.resume() }
            }
            XCTAssertTrue(region.window === window)
            XCTAssertFalse(MonitorSecondaryClick.answers(region, in: window))
            XCTAssertTrue(MonitorSecondaryClick.answers(cell, in: window))

            await withCheckedContinuation { gone in
                base.dismiss(animated: false) { gone.resume() }
            }
            XCTAssertTrue(MonitorSecondaryClick.answers(region, in: window))
        }
    }
#endif
