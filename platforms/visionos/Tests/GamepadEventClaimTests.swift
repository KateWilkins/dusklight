import GameController
import UIKit
import XCTest
@testable import DusklightVision

/// The UIKit backstop that stops visionOS turning gamepad presses into UI pinches.
@MainActor
final class GamepadEventClaimTests: XCTestCase {
    /// A window on the host app's scene (`UIWindow(frame:)` is deprecated on visionOS 26).
    private func makeWindow() throws -> UIWindow {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "host app has no window scene"
        )
        return UIWindow(windowScene: scene)
    }

    private func gamepadInteractions(on window: UIWindow) -> [GCEventInteraction] {
        window.interactions.compactMap { $0 as? GCEventInteraction }
    }

    func testInstallAttachesOneExclusiveGamepadInteraction() throws {
        let window = try makeWindow()
        XCTAssertTrue(gamepadInteractions(on: window).isEmpty)

        let installed = GamepadEventClaim.install(on: window)

        let claims = gamepadInteractions(on: window)
        XCTAssertEqual(claims.count, 1)
        XCTAssertTrue(claims.first === installed)
        XCTAssertEqual(claims.first?.handledEventTypes, .gamepad)
        XCTAssertEqual(claims.first?.receivesEventsInView, false)
    }

    func testRepeatedInstallDoesNotDuplicate() throws {
        let window = try makeWindow()
        let first = GamepadEventClaim.install(on: window)
        for _ in 0..<5 {
            let again = GamepadEventClaim.install(on: window)
            XCTAssertTrue(again === first)
        }
        XCTAssertEqual(gamepadInteractions(on: window).count, 1)
    }

    func testInstallIsPerWindow() throws {
        let a = try makeWindow()
        let b = try makeWindow()
        GamepadEventClaim.install(on: a)
        GamepadEventClaim.install(on: b)
        GamepadEventClaim.install(on: a)
        XCTAssertEqual(gamepadInteractions(on: a).count, 1)
        XCTAssertEqual(gamepadInteractions(on: b).count, 1)
    }
}
