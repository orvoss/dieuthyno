import XCTest
@testable import DieuthynoCore

final class ForceClickConfigurationTests: XCTestCase {
    func testDragToleranceIsClamped() {
        let low = ForceClickConfiguration(dragTolerancePoints: -10)
        XCTAssertEqual(low.dragTolerancePoints, ForceClickConfiguration.minDragTolerancePoints)

        let high = ForceClickConfiguration(dragTolerancePoints: 999)
        XCTAssertEqual(high.dragTolerancePoints, ForceClickConfiguration.maxDragTolerancePoints)
    }

    func testExcludedBundleIdentifiersAreDeduplicatedAndCaseInsensitive() {
        var config = ForceClickConfiguration(
            excludedBundleIdentifiers: ["  com.figma.Desktop ", "com.figma.desktop", "", "com.apple.Preview"]
        )
        XCTAssertEqual(config.excludedBundleIdentifiers, ["com.apple.Preview", "com.figma.Desktop"])
        XCTAssertTrue(config.isBundleExcluded("COM.FIGMA.DESKTOP"))
        XCTAssertFalse(config.isBundleExcluded("com.apple.Safari"))

        config.addExcludedBundle("com.apple.logic10")
        XCTAssertTrue(config.isBundleExcluded("com.apple.logic10"))

        config.removeExcludedBundle("COM.FIGMA.DESKTOP")
        XCTAssertFalse(config.isBundleExcluded("com.figma.Desktop"))
    }

    func testCodableRoundTrip() throws {
        let shortcut = GlobalHotkey(keyCode: 3, modifiers: [.control, .option])
        let original = ForceClickConfiguration(
            isEnabled: true,
            triggerTiming: .onRelease,
            cancelLeftClick: false,
            preserveModifierKeys: true,
            extraHapticFeedback: true,
            dragTolerancePoints: 12.5,
            disableDuringScreenCapture: false,
            excludedBundleIdentifiers: ["com.apple.Preview"],
            toggleShortcut: shortcut
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ForceClickConfiguration.self, from: data)
        XCTAssertEqual(decoded, original)
    }

    func testLegacyConfigurationDecodesWithoutToggleShortcut() throws {
        let legacyJSON = """
        {
          "isEnabled": true,
          "triggerTiming": "onForceClick",
          "cancelLeftClick": true,
          "preserveModifierKeys": true,
          "extraHapticFeedback": false,
          "dragTolerancePoints": 8.0,
          "excludedBundleIdentifiers": ["com.apple.Preview"]
        }
        """
        let decoded = try JSONDecoder().decode(ForceClickConfiguration.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decoded.toggleShortcut)
        XCTAssertTrue(decoded.disableDuringScreenCapture)
        XCTAssertEqual(decoded.excludedBundleIdentifiers, ["com.apple.Preview"])
    }

    func testGlobalHotkeyValidationAndFormatting() {
        let valid = GlobalHotkey(keyCode: 3, modifiers: [.control, .option])
        XCTAssertTrue(valid.isValidGlobalShortcut)
        XCTAssertEqual(valid.displayString, "⌃⌥F")

        let shiftOnly = GlobalHotkey(keyCode: 3, modifiers: [.shift])
        XCTAssertFalse(shiftOnly.isValidGlobalShortcut)

        let noModifiers = GlobalHotkey(keyCode: 49, modifiers: [])
        XCTAssertFalse(noModifiers.isValidGlobalShortcut)
        XCTAssertEqual(noModifiers.displayString, "Space")
    }
}
