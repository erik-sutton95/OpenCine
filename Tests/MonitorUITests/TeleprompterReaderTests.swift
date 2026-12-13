#if os(iOS)
import MonitorUI
import SwiftUI
import UIKit
import XCTest

@MainActor
final class TeleprompterReaderTests: XCTestCase {
    func testResizingBehindTheInspectorKeepsTheScriptInsideTheLivePlate() throws {
        let plate = CGRect(x: 274, y: 108, width: 408, height: 224)
        let script = String(repeating: "Keep reading this script over the live picture.\n", count: 40)
        var position = 0.0
        func reader(_ size: Double, interactive: Bool) -> some View {
            TeleprompterReader(
                text: script, fontSize: size, speed: 36, mirrored: false, backgroundOpacity: 1,
                playing: .constant(false), position: Binding(get: { position }, set: { position = $0 }),
                resetID: 0, interactive: interactive, onSettings: {})
                .frame(width: plate.width, height: plate.height)
                .position(x: plate.midX, y: plate.midY)
                .ignoresSafeArea()
        }
        let host = UIHostingController(rootView: reader(40, interactive: true))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 956, height: 440))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        host.view.frame = window.bounds

        func layout(_ size: Double, interactive: Bool) {
            host.rootView = reader(size, interactive: interactive)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            // The font is applied during native layout. Measure again with its updated intrinsic size.
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
        }
        layout(40, interactive: true)
        let viewport = try XCTUnwrap(scrollView(in: host.view))
        layout(40, interactive: false)
        layout(72, interactive: false)
        XCTAssertTrue(plate.contains(viewport.convert(viewport.bounds, to: window)), "Reading viewport \(viewport.convert(viewport.bounds, to: window)) must fit inside \(plate)")
        layout(72, interactive: true)
        XCTAssertTrue(plate.contains(viewport.convert(viewport.bounds, to: window)), "Reading viewport \(viewport.convert(viewport.bounds, to: window)) must fit inside \(plate)")
        viewport.setContentOffset(CGPoint(x: 0, y: 75), animated: false)
        XCTAssertEqual(position, 75, accuracy: 1)
    }

    private func scrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        return view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }
}
#endif
