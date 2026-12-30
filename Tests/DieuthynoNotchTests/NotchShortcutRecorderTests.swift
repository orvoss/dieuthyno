import DieuthynoCore
import XCTest
@testable import DieuthynoNotch

final class NotchShortcutRecorderTests: XCTestCase {
    func testRecordedHotkeySurvivesConversionToTheSavedShortcut() {
        let modifiers: [GlobalHotkey.Modifiers] = [
            .command, .option, .control, [.command, .shift], [.command, .option, .control, .shift]
        ]
        for modifier in modifiers {
            // Key code 0 is the A key, so it must not be treated as "no key".
            for keyCode: UInt32 in [0, 34, 49, 122] {
                let hotkey = GlobalHotkey(keyCode: keyCode, modifiers: modifier)
                XCTAssertEqual(GlobalHotkey(notchShortcut: .init(globalHotkey: hotkey)), hotkey)
            }
        }
    }
}
