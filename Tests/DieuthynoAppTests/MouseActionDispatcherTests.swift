import XCTest
@testable import DieuthynoApp

final class MouseActionDispatcherTests: XCTestCase {
    func testOnlyExplicitlyDisabledSymbolicHotkeysAreReportedDisabled() {
        let hotkeys: [String: Any] = [
            "79": ["enabled": false],
            "81": ["enabled": true]
        ]
        XCTAssertTrue(MouseActionDispatcher.isSymbolicHotkeyDisabled(id: "79", in: hotkeys))
        XCTAssertFalse(MouseActionDispatcher.isSymbolicHotkeyDisabled(id: "81", in: hotkeys))
        XCTAssertFalse(MouseActionDispatcher.isSymbolicHotkeyDisabled(id: "32", in: hotkeys))
        XCTAssertFalse(MouseActionDispatcher.isSymbolicHotkeyDisabled(id: "79", in: nil))
    }
}
