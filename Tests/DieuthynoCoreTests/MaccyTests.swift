import Foundation
import XCTest
@testable import DieuthynoCore

final class MaccyTests: XCTestCase {
    // MARK: - Constants

    func testDefaultPopupShortcutIsShiftCommandC() {
        let shortcut = MaccyDefaultsParser.defaultPopupShortcut
        XCTAssertEqual(shortcut.keyCode, 8)
        XCTAssertEqual(shortcut.modifiers, [.shift, .command])
        XCTAssertEqual(shortcut.displayString, "⇧⌘C")
        XCTAssertEqual(MaccyDefaultsParser.bundleIdentifier, "org.p0deje.Maccy")
        XCTAssertEqual(MaccyDefaultsParser.popupShortcutKey, "KeyboardShortcuts_popup")
    }

    func testRemovedPopupShortcutIsReportedAsDisabled() {
        XCTAssertTrue(MaccyDefaultsParser.parse([MaccyDefaultsParser.popupShortcutKey: false]).isPopupShortcutDisabled)
        XCTAssertFalse(MaccyDefaultsParser.parse([:]).isPopupShortcutDisabled)
    }

    // MARK: - KeyboardShortcuts_popup JSON

    func testParsesShiftCommandShortcut() {
        let json = #"{"carbonKeyCode": 8, "carbonModifiers": 768}"#
        XCTAssertEqual(
            MaccyDefaultsParser.parseShortcut(json: json),
            GlobalHotkey(keyCode: 8, modifiers: [.shift, .command])
        )
    }

    func testParsesCompactJSONWithoutSpaces() {
        let json = #"{"carbonKeyCode":9,"carbonModifiers":256}"#
        XCTAssertEqual(
            MaccyDefaultsParser.parseShortcut(json: json),
            GlobalHotkey(keyCode: 9, modifiers: [.command])
        )
    }

    func testParsesOptionCommandShortcut() {
        // optionKey (2048) + cmdKey (256)
        let json = #"{"carbonKeyCode": 9, "carbonModifiers": 2304}"#
        XCTAssertEqual(
            MaccyDefaultsParser.parseShortcut(json: json),
            GlobalHotkey(keyCode: 9, modifiers: [.option, .command])
        )
    }

    func testParsesControlOptionShiftCommandShortcut() {
        // controlKey (4096) + optionKey (2048) + shiftKey (512) + cmdKey (256)
        let json = #"{"carbonKeyCode": 49, "carbonModifiers": 6912}"#
        let parsed = MaccyDefaultsParser.parseShortcut(json: json)
        XCTAssertEqual(parsed?.keyCode, 49)
        XCTAssertEqual(parsed?.modifiers, [.control, .option, .shift, .command])
    }

    func testParsesControlOnlyShortcut() {
        let json = #"{"carbonKeyCode": 3, "carbonModifiers": 4096}"#
        XCTAssertEqual(
            MaccyDefaultsParser.parseShortcut(json: json),
            GlobalHotkey(keyCode: 3, modifiers: [.control])
        )
    }

    func testIgnoresUnrelatedCarbonModifierBits() {
        // 768 (shift + command) plus alphaLock (1024) and fn (8388608).
        let json = #"{"carbonKeyCode": 8, "carbonModifiers": \#(768 + 1024 + 8_388_608)}"#
        XCTAssertEqual(
            MaccyDefaultsParser.parseShortcut(json: json),
            GlobalHotkey(keyCode: 8, modifiers: [.shift, .command])
        )
    }

    func testParsesWhitespaceAndFloatingPointNumbers() {
        let json = "  \n{\"carbonKeyCode\": 8.0, \"carbonModifiers\": 768.0}\n "
        XCTAssertEqual(
            MaccyDefaultsParser.parseShortcut(json: json),
            GlobalHotkey(keyCode: 8, modifiers: [.shift, .command])
        )
    }

    func testInvalidShortcutJSONReturnsNil() {
        XCTAssertNil(MaccyDefaultsParser.parseShortcut(json: ""))
        XCTAssertNil(MaccyDefaultsParser.parseShortcut(json: "   "))
        XCTAssertNil(MaccyDefaultsParser.parseShortcut(json: "not json"))
        XCTAssertNil(MaccyDefaultsParser.parseShortcut(json: "[8, 768]"))
        XCTAssertNil(MaccyDefaultsParser.parseShortcut(json: #"{"carbonKeyCode": 8}"#))
        XCTAssertNil(MaccyDefaultsParser.parseShortcut(json: #"{"carbonModifiers": 768}"#))
        XCTAssertNil(MaccyDefaultsParser.parseShortcut(json: #"{"carbonKeyCode": "C", "carbonModifiers": 768}"#))
        XCTAssertNil(MaccyDefaultsParser.parseShortcut(json: #"{"carbonKeyCode": -1, "carbonModifiers": 768}"#))
        XCTAssertNil(MaccyDefaultsParser.parseShortcut(json: #"{"carbonKeyCode": 70000, "carbonModifiers": 768}"#))
        XCTAssertNil(MaccyDefaultsParser.parseShortcut(json: #"{"carbonKeyCode": 8, "carbonModifiers": -256}"#))
    }

    func testParseShortcutAcceptsStringDataAndDictionaryValues() {
        let expected = GlobalHotkey(keyCode: 8, modifiers: [.shift, .command])
        let json = #"{"carbonKeyCode": 8, "carbonModifiers": 768}"#

        XCTAssertEqual(MaccyDefaultsParser.parseShortcut(from: json), expected)
        XCTAssertEqual(MaccyDefaultsParser.parseShortcut(from: Data(json.utf8)), expected)

        let dictionary: [String: Any] = ["carbonKeyCode": 8, "carbonModifiers": 768]
        XCTAssertEqual(MaccyDefaultsParser.parseShortcut(from: dictionary), expected)

        XCTAssertNil(MaccyDefaultsParser.parseShortcut(from: nil))
        XCTAssertNil(MaccyDefaultsParser.parseShortcut(from: 42))
        XCTAssertNil(MaccyDefaultsParser.parseShortcut(from: Data()))
    }

    func testCarbonModifierMaskRoundTrip() {
        let combos: [GlobalHotkey.Modifiers] = [
            [.command],
            [.shift, .command],
            [.option, .command],
            [.control, .option],
            [.control, .option, .shift, .command]
        ]
        for modifiers in combos {
            let mask = MaccyDefaultsParser.carbonModifierMask(for: modifiers)
            let hotkey = MaccyDefaultsParser.hotkey(carbonKeyCode: 8, carbonModifiers: mask)
            XCTAssertEqual(hotkey?.modifiers, modifiers)
        }
        XCTAssertEqual(MaccyDefaultsParser.carbonModifierMask(for: [.shift, .command]), 768)
    }

    // MARK: - Preferences dictionary

    func testEmptyPreferencesUseMaccyDefaults() {
        let snapshot = MaccyDefaultsParser.parse([:])
        XCTAssertNil(snapshot.popupShortcut)
        XCTAssertTrue(snapshot.showInStatusBar)
        XCTAssertFalse(snapshot.ignoreEvents)
        XCTAssertFalse(snapshot.pasteByDefault)
        XCTAssertFalse(snapshot.removeFormattingByDefault)
        XCTAssertEqual(snapshot.effectivePopupShortcut, MaccyDefaultsParser.defaultPopupShortcut)
        XCTAssertEqual(snapshot, MaccyPreferencesSnapshot())
    }

    func testPreferencesOverrides() {
        let preferences: [String: Any] = [
            "KeyboardShortcuts_popup": #"{"carbonKeyCode": 9, "carbonModifiers": 2304}"#,
            "showInStatusBar": false,
            "ignoreEvents": true,
            "pasteByDefault": true,
            "removeFormattingByDefault": true
        ]
        let snapshot = MaccyDefaultsParser.parse(preferences)
        XCTAssertEqual(snapshot.popupShortcut, GlobalHotkey(keyCode: 9, modifiers: [.option, .command]))
        XCTAssertFalse(snapshot.showInStatusBar)
        XCTAssertTrue(snapshot.ignoreEvents)
        XCTAssertTrue(snapshot.pasteByDefault)
        XCTAssertTrue(snapshot.removeFormattingByDefault)
        XCTAssertEqual(snapshot.effectivePopupShortcut, GlobalHotkey(keyCode: 9, modifiers: [.option, .command]))
    }

    func testPreferencesAcceptNumericAndStringBooleans() {
        let snapshot = MaccyDefaultsParser.parse([
            "showInStatusBar": 0,
            "ignoreEvents": NSNumber(value: 1),
            "pasteByDefault": "true",
            "removeFormattingByDefault": "0"
        ])
        XCTAssertFalse(snapshot.showInStatusBar)
        XCTAssertTrue(snapshot.ignoreEvents)
        XCTAssertTrue(snapshot.pasteByDefault)
        XCTAssertFalse(snapshot.removeFormattingByDefault)
    }

    func testUnparseableBooleansFallBackToDefaults() {
        let snapshot = MaccyDefaultsParser.parse([
            "showInStatusBar": "maybe",
            "ignoreEvents": [1, 2, 3],
            "pasteByDefault": Date()
        ])
        XCTAssertTrue(snapshot.showInStatusBar)
        XCTAssertFalse(snapshot.ignoreEvents)
        XCTAssertFalse(snapshot.pasteByDefault)
    }

    func testInvalidShortcutValueKeepsOtherPreferences() {
        let snapshot = MaccyDefaultsParser.parse([
            "KeyboardShortcuts_popup": "garbage",
            "showInStatusBar": false
        ])
        XCTAssertNil(snapshot.popupShortcut)
        XCTAssertFalse(snapshot.showInStatusBar)
        XCTAssertEqual(snapshot.effectivePopupShortcut, MaccyDefaultsParser.defaultPopupShortcut)
    }

    // MARK: - Plist data

    func testParsesXMLPlistData() throws {
        let plist: [String: Any] = [
            "KeyboardShortcuts_popup": #"{"carbonKeyCode":8,"carbonModifiers":6912}"#,
            "showInStatusBar": false,
            "ignoreEvents": true,
            "unrelatedKey": "ignored"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let snapshot = try XCTUnwrap(MaccyDefaultsParser.parse(plistData: data))

        XCTAssertEqual(
            snapshot.popupShortcut,
            GlobalHotkey(keyCode: 8, modifiers: [.control, .option, .shift, .command])
        )
        XCTAssertFalse(snapshot.showInStatusBar)
        XCTAssertTrue(snapshot.ignoreEvents)
        XCTAssertFalse(snapshot.pasteByDefault)
        XCTAssertFalse(snapshot.removeFormattingByDefault)
    }

    func testParsesBinaryPlistData() throws {
        let plist: [String: Any] = [
            "KeyboardShortcuts_popup": #"{"carbonKeyCode":8,"carbonModifiers":768}"#,
            "pasteByDefault": true,
            "removeFormattingByDefault": true
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        let snapshot = try XCTUnwrap(MaccyDefaultsParser.parse(plistData: data))

        XCTAssertEqual(snapshot.popupShortcut, MaccyDefaultsParser.defaultPopupShortcut)
        XCTAssertTrue(snapshot.showInStatusBar)
        XCTAssertTrue(snapshot.pasteByDefault)
        XCTAssertTrue(snapshot.removeFormattingByDefault)
    }

    func testShortcutStoredAsUTF8DataInPlist() throws {
        let json = #"{"carbonKeyCode":8,"carbonModifiers":768}"#
        let plist: [String: Any] = ["KeyboardShortcuts_popup": Data(json.utf8)]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let snapshot = try XCTUnwrap(MaccyDefaultsParser.parse(plistData: data))
        XCTAssertEqual(snapshot.popupShortcut, MaccyDefaultsParser.defaultPopupShortcut)
    }

    func testEmptyPlistDictionaryYieldsDefaults() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: [String: Any](), format: .xml, options: 0)
        XCTAssertEqual(MaccyDefaultsParser.parse(plistData: data), MaccyPreferencesSnapshot())
    }

    func testInvalidPlistDataReturnsNil() throws {
        XCTAssertNil(MaccyDefaultsParser.parse(plistData: Data()))
        XCTAssertNil(MaccyDefaultsParser.parse(plistData: Data("not a plist".utf8)))

        let arrayRoot = try PropertyListSerialization.data(fromPropertyList: ["a", "b"], format: .xml, options: 0)
        XCTAssertNil(MaccyDefaultsParser.parse(plistData: arrayRoot))
    }

    // MARK: - Installation state

    func testInstallationStateResolution() {
        XCTAssertEqual(MaccyInstallationState.resolve(isInstalled: false, isRunning: false), .notInstalled)
        XCTAssertEqual(MaccyInstallationState.resolve(isInstalled: true, isRunning: false), .installedStopped)
        XCTAssertEqual(MaccyInstallationState.resolve(isInstalled: true, isRunning: true), .running)
        // A running process always counts as installed, even if its bundle URL could not be found.
        XCTAssertEqual(MaccyInstallationState.resolve(isInstalled: false, isRunning: true), .running)

        XCTAssertFalse(MaccyInstallationState.notInstalled.isInstalled)
        XCTAssertTrue(MaccyInstallationState.installedStopped.isInstalled)
        XCTAssertTrue(MaccyInstallationState.running.isInstalled)
        XCTAssertTrue(MaccyInstallationState.running.isRunning)
        XCTAssertFalse(MaccyInstallationState.installedStopped.isRunning)
    }

    // MARK: - Configuration

    func testConfigurationDefaults() {
        let config = MaccyConfiguration()
        XCTAssertTrue(config.isEnabled)
        XCTAssertFalse(config.openMaccyOnTileClick)
        XCTAssertTrue(config.autoLaunchMaccyIfNotRunning)
        XCTAssertNil(config.customPopupShortcut)
        XCTAssertNil(config.dieuthynoTriggerShortcut)
    }

    func testConfigurationCodableRoundTrip() throws {
        let config = MaccyConfiguration(
            isEnabled: false,
            openMaccyOnTileClick: true,
            autoLaunchMaccyIfNotRunning: false,
            customPopupShortcut: GlobalHotkey(keyCode: 9, modifiers: [.option, .command]),
            dieuthynoTriggerShortcut: GlobalHotkey(keyCode: 8, modifiers: [.control, .option])
        )
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(MaccyConfiguration.self, from: data)
        XCTAssertEqual(decoded, config)
    }

    func testConfigurationDecodesMissingKeysAsDefaults() throws {
        let empty = try JSONDecoder().decode(MaccyConfiguration.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, MaccyConfiguration())

        let partial = try JSONDecoder().decode(
            MaccyConfiguration.self,
            from: Data(#"{"openMaccyOnTileClick": true}"#.utf8)
        )
        XCTAssertTrue(partial.openMaccyOnTileClick)
        XCTAssertTrue(partial.isEnabled)
        XCTAssertTrue(partial.autoLaunchMaccyIfNotRunning)
    }

    func testEffectiveShortcutResolution() {
        let detected = GlobalHotkey(keyCode: 9, modifiers: [.option, .command])
        let custom = GlobalHotkey(keyCode: 11, modifiers: [.control, .command])

        var config = MaccyConfiguration()

        // Nothing known: Maccy's factory default.
        XCTAssertEqual(config.effectivePopupShortcut(detected: nil), MaccyDefaultsParser.defaultPopupShortcut)
        XCTAssertEqual(
            config.resolvePopupShortcut(detected: nil),
            MaccyResolvedShortcut(shortcut: MaccyDefaultsParser.defaultPopupShortcut, source: .maccyDefault)
        )

        // Detected from Maccy's preferences.
        XCTAssertEqual(config.effectivePopupShortcut(detected: detected), detected)
        XCTAssertEqual(config.resolvePopupShortcut(detected: detected).source, .detected)

        // A custom override wins over both.
        config.customPopupShortcut = custom
        XCTAssertEqual(config.effectivePopupShortcut(detected: detected), custom)
        XCTAssertEqual(config.effectivePopupShortcut(detected: nil), custom)
        XCTAssertEqual(config.resolvePopupShortcut(detected: detected).source, .custom)
    }

    func testEffectiveShortcutFromParsedPreferences() {
        let snapshot = MaccyDefaultsParser.parse([
            "KeyboardShortcuts_popup": #"{"carbonKeyCode": 9, "carbonModifiers": 2304}"#
        ])
        let config = MaccyConfiguration()
        XCTAssertEqual(
            config.effectivePopupShortcut(detected: snapshot.popupShortcut),
            GlobalHotkey(keyCode: 9, modifiers: [.option, .command])
        )
    }

    func testConfigurationEquatableReflectsShortcutChanges() {
        var config = MaccyConfiguration()
        let original = config
        config.customPopupShortcut = GlobalHotkey(keyCode: 8, modifiers: [.command])
        XCTAssertNotEqual(config, original)
        config.customPopupShortcut = nil
        XCTAssertEqual(config, original)
    }

    // MARK: - Shift-Command-V & permission-denied errors

    func testParsesShiftCommandVShortcut() {
        let json = #"{"carbonKeyCode":9,"carbonModifiers":768}"#
        let parsed = MaccyDefaultsParser.parseShortcut(json: json)
        XCTAssertEqual(parsed, GlobalHotkey(keyCode: 9, modifiers: [.shift, .command]))
        XCTAssertEqual(parsed?.displayString, "⇧⌘V")
    }

    func testPermissionDeniedErrorDetection() {
        let cocoaDenied = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.fileReadNoPermission.rawValue
        )
        let posixPerm = NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(POSIXErrorCode.EPERM.rawValue)
        )
        let posixAccess = NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(POSIXErrorCode.EACCES.rawValue)
        )
        let wrappedPerm = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.fileReadUnknown.rawValue,
            userInfo: [NSUnderlyingErrorKey: posixPerm]
        )
        let notFound = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.fileReadNoSuchFile.rawValue
        )
        let posixNoEnt = NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(POSIXErrorCode.ENOENT.rawValue)
        )

        XCTAssertTrue(MaccyDefaultsParser.isPermissionDeniedError(cocoaDenied))
        XCTAssertTrue(MaccyDefaultsParser.isPermissionDeniedError(posixPerm))
        XCTAssertTrue(MaccyDefaultsParser.isPermissionDeniedError(posixAccess))
        XCTAssertTrue(MaccyDefaultsParser.isPermissionDeniedError(wrappedPerm))
        XCTAssertFalse(MaccyDefaultsParser.isPermissionDeniedError(notFound))
        XCTAssertFalse(MaccyDefaultsParser.isPermissionDeniedError(posixNoEnt))

        XCTAssertNotEqual(MaccyPreferencesAccess.readable, .permissionDenied)
        XCTAssertNotEqual(MaccyPreferencesAccess.permissionDenied, .unavailable)
    }

    func testRejectsShortcutsWithoutPrimaryModifier() {
        // Bare key (0 modifiers) and Shift-only (512) are not valid global shortcuts.
        XCTAssertNil(MaccyDefaultsParser.hotkey(carbonKeyCode: 8, carbonModifiers: 0))
        XCTAssertNil(MaccyDefaultsParser.hotkey(carbonKeyCode: 8, carbonModifiers: 512))
        XCTAssertNil(MaccyDefaultsParser.parseShortcut(json: #"{"carbonKeyCode": 8, "carbonModifiers": 0}"#))
        XCTAssertNil(MaccyDefaultsParser.parseShortcut(json: #"{"carbonKeyCode": 8, "carbonModifiers": 512}"#))
    }

    func testDetectsTriggerShortcutConflictWithEffectivePopupShortcut() {
        let detected = GlobalHotkey(keyCode: 9, modifiers: [.option, .command])
        var config = MaccyConfiguration()
        XCTAssertFalse(config.hasTriggerShortcutConflict(detected: detected))

        config.dieuthynoTriggerShortcut = detected
        XCTAssertTrue(config.hasTriggerShortcutConflict(detected: detected))
        XCTAssertFalse(config.hasTriggerShortcutConflict(detected: nil))

        // Matches factory default when detected is nil.
        config.dieuthynoTriggerShortcut = MaccyDefaultsParser.defaultPopupShortcut
        XCTAssertTrue(config.hasTriggerShortcutConflict(detected: nil))

        // Matches custom popup shortcut override.
        let custom = GlobalHotkey(keyCode: 11, modifiers: [.control, .command])
        config.customPopupShortcut = custom
        config.dieuthynoTriggerShortcut = custom
        XCTAssertTrue(config.hasTriggerShortcutConflict(detected: detected))
    }

    func testDecodesLegacyOrviosTriggerShortcutAndReencodesAsDieuthyno() throws {
        let trigger = GlobalHotkey(keyCode: 9, modifiers: [.option, .command])
        let triggerJSON = String(data: try JSONEncoder().encode(trigger), encoding: .utf8)!
        let legacyJSON = """
        {
            "isEnabled": true,
            "openMaccyOnTileClick": true,
            "autoLaunchMaccyIfNotRunning": false,
            "orviosTriggerShortcut": \(triggerJSON)
        }
        """

        let decoded = try JSONDecoder().decode(MaccyConfiguration.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.openMaccyOnTileClick)
        XCTAssertFalse(decoded.autoLaunchMaccyIfNotRunning)
        XCTAssertEqual(decoded.dieuthynoTriggerShortcut, trigger)

        let reencoded = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(decoded)) as? [String: Any]
        XCTAssertNotNil(reencoded?["dieuthynoTriggerShortcut"])
        XCTAssertNil(reencoded?["orviosTriggerShortcut"])
    }
}
