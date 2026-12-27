import Foundation
import XCTest
@testable import DieuthynoCore

final class AirDropTests: XCTestCase {
    // MARK: - Discoverable Mode Parsing & Cycling

    func testDiscoverableModeParsingAndResolution() {
        XCTAssertEqual(AirDropDiscoverableMode.parse(defaultsValue: "Off"), .off)
        XCTAssertEqual(AirDropDiscoverableMode.parse(defaultsValue: "  no one "), .off)
        XCTAssertEqual(AirDropDiscoverableMode.parse(defaultsValue: "Contacts Only"), .contactsOnly)
        XCTAssertEqual(AirDropDiscoverableMode.parse(defaultsValue: "contacts"), .contactsOnly)
        XCTAssertEqual(AirDropDiscoverableMode.parse(defaultsValue: "Everyone"), .everyone)
        XCTAssertEqual(AirDropDiscoverableMode.parse(defaultsValue: "ALL"), .everyone)
        XCTAssertNil(AirDropDiscoverableMode.parse(defaultsValue: nil))
        XCTAssertNil(AirDropDiscoverableMode.parse(defaultsValue: "   "))
        XCTAssertNil(AirDropDiscoverableMode.parse(defaultsValue: "unknown-value"))

        // macOS defaults to Contacts Only when the preference key is absent.
        XCTAssertEqual(AirDropDiscoverableMode.resolve(defaultsValue: nil), .contactsOnly)
        XCTAssertEqual(AirDropDiscoverableMode.resolve(defaultsValue: "Off"), .off)
    }

    func testDiscoverableModeCycleOrder() {
        XCTAssertEqual(AirDropDiscoverableMode.off.nextMode, .contactsOnly)
        XCTAssertEqual(AirDropDiscoverableMode.contactsOnly.nextMode, .everyone)
        XCTAssertEqual(AirDropDiscoverableMode.everyone.nextMode, .off)
    }

    // MARK: - Configuration

    func testConfigurationCodableRoundTripAndClamping() throws {
        let defaults = AirDropConfiguration()
        XCTAssertTrue(defaults.isEnabled)
        XCTAssertTrue(defaults.autoRevertEveryoneEnabled)
        XCTAssertEqual(defaults.autoRevertMinutes, AirDropConfiguration.defaultAutoRevertMinutes)
        XCTAssertEqual(defaults.autoRevertTargetMode, .contactsOnly)
        XCTAssertTrue(defaults.revertEveryoneOnSleep)
        XCTAssertEqual(defaults.menuBarStyle, .countdownOnly)
        XCTAssertNil(defaults.cycleModeShortcut)
        XCTAssertNil(defaults.sendFilesShortcut)

        var custom = AirDropConfiguration(
            isEnabled: false,
            autoRevertEveryoneEnabled: true,
            autoRevertMinutes: 0,
            autoRevertTargetMode: .everyone, // Should normalize away from .everyone
            revertEveryoneOnSleep: false,
            menuBarStyle: .modeLabel,
            cycleModeShortcut: GlobalHotkey(keyCode: 0, modifiers: [.option, .command]),
            sendFilesShortcut: GlobalHotkey(keyCode: 1, modifiers: [.control, .option])
        )
        XCTAssertEqual(custom.autoRevertMinutes, AirDropConfiguration.minAutoRevertMinutes)
        XCTAssertEqual(custom.autoRevertTargetMode, .contactsOnly)

        custom.autoRevertMinutes = 999
        XCTAssertEqual(custom.autoRevertMinutes, AirDropConfiguration.maxAutoRevertMinutes)

        custom.autoRevertTargetMode = .off
        XCTAssertEqual(custom.autoRevertTargetMode, .off)

        let data = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(AirDropConfiguration.self, from: data)
        XCTAssertEqual(decoded, custom)
    }

    func testEmptyAndMalformedConfigurationFallbacks() throws {
        let empty = try JSONDecoder().decode(AirDropConfiguration.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, AirDropConfiguration())

        let bogus = """
        {
            "autoRevertMinutes": -25,
            "autoRevertTargetMode": "Everyone",
            "menuBarStyle": "invalid-style"
        }
        """
        let decoded = try JSONDecoder().decode(AirDropConfiguration.self, from: Data(bogus.utf8))
        XCTAssertEqual(decoded.autoRevertMinutes, AirDropConfiguration.minAutoRevertMinutes)
        XCTAssertEqual(decoded.autoRevertTargetMode, .contactsOnly)
        XCTAssertEqual(decoded.menuBarStyle, .countdownOnly)
    }

    // MARK: - Auto-Revert State Machine

    func testRevertDeadlineLifecycleAndExtension() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var config = AirDropConfiguration(
            autoRevertEveryoneEnabled: true,
            autoRevertMinutes: 10,
            autoRevertTargetMode: .contactsOnly
        )

        XCTAssertNil(AirDropStateMachine.revertDeadline(for: .off, configuration: config, now: now))
        XCTAssertNil(AirDropStateMachine.revertDeadline(for: .contactsOnly, configuration: config, now: now))

        let deadline = AirDropStateMachine.revertDeadline(for: .everyone, configuration: config, now: now)
        XCTAssertEqual(deadline, now.addingTimeInterval(600))

        // Extending adds minutes up to the maximum cap.
        let extended = AirDropStateMachine.extendedRevertDeadline(
            existingDeadline: deadline,
            extraMinutes: 10,
            now: now
        )
        XCTAssertEqual(extended, now.addingTimeInterval(1200))

        let capped = AirDropStateMachine.extendedRevertDeadline(
            existingDeadline: deadline,
            extraMinutes: 500,
            now: now
        )
        XCTAssertEqual(
            capped,
            now.addingTimeInterval(TimeInterval(AirDropConfiguration.maxAutoRevertMinutes * 60))
        )

        // Disabled auto-revert clears deadline.
        config.autoRevertEveryoneEnabled = false
        XCTAssertNil(AirDropStateMachine.revertDeadline(for: .everyone, configuration: config, now: now))
    }

    func testDueAutoRevertAndSleepRevert() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let deadline = start.addingTimeInterval(600)
        let config = AirDropConfiguration(
            isEnabled: true,
            autoRevertEveryoneEnabled: true,
            autoRevertMinutes: 10,
            autoRevertTargetMode: .off,
            revertEveryoneOnSleep: true
        )

        let snapshot = AirDropStatusSnapshot(
            mode: .everyone,
            everyoneRevertDeadline: deadline
        )

        XCTAssertNil(
            AirDropStateMachine.dueAutoRevertTarget(
                snapshot: snapshot,
                configuration: config,
                now: start.addingTimeInterval(599)
            )
        )
        XCTAssertEqual(
            AirDropStateMachine.dueAutoRevertTarget(
                snapshot: snapshot,
                configuration: config,
                now: deadline
            ),
            .off
        )

        XCTAssertEqual(
            AirDropStateMachine.sleepRevertTarget(currentMode: .everyone, configuration: config),
            .off
        )
        XCTAssertNil(
            AirDropStateMachine.sleepRevertTarget(currentMode: .contactsOnly, configuration: config)
        )

        var noSleepRevert = config
        noSleepRevert.revertEveryoneOnSleep = false
        XCTAssertNil(
            AirDropStateMachine.sleepRevertTarget(currentMode: .everyone, configuration: noSleepRevert)
        )
    }

    // MARK: - Formatting & Warnings

    func testCountdownAndMenuBarFormatting() {
        XCTAssertEqual(AirDropStateMachine.formatCountdown(595), "9:55")
        XCTAssertEqual(AirDropStateMachine.formatCountdown(5), "0:05")
        XCTAssertEqual(AirDropStateMachine.formatCountdown(3660), "1h 1m")
        XCTAssertEqual(AirDropStateMachine.formatCompactCountdown(45), "45s")
        XCTAssertEqual(AirDropStateMachine.formatCompactCountdown(541), "10m")
        XCTAssertEqual(AirDropStateMachine.formatCompactCountdown(3600), "1h")

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = AirDropStatusSnapshot(
            mode: .everyone,
            everyoneRevertDeadline: now.addingTimeInterval(480)
        )

        let iconOnly = AirDropConfiguration(menuBarStyle: .iconOnly)
        XCTAssertNil(AirDropStateMachine.formatMenuBarTitle(snapshot: snapshot, configuration: iconOnly, now: now))

        let countdownOnly = AirDropConfiguration(menuBarStyle: .countdownOnly)
        XCTAssertEqual(
            AirDropStateMachine.formatMenuBarTitle(snapshot: snapshot, configuration: countdownOnly, now: now),
            "8m"
        )

        let modeLabel = AirDropConfiguration(menuBarStyle: .modeLabel)
        XCTAssertEqual(
            AirDropStateMachine.formatMenuBarTitle(snapshot: snapshot, configuration: modeLabel, now: now),
            "Everyone · 8m"
        )

        let contactsSnapshot = AirDropStatusSnapshot(mode: .contactsOnly)
        XCTAssertNil(AirDropStateMachine.formatMenuBarTitle(snapshot: contactsSnapshot, configuration: countdownOnly, now: now))
        XCTAssertEqual(
            AirDropStateMachine.formatMenuBarTitle(snapshot: contactsSnapshot, configuration: modeLabel, now: now),
            "Contacts"
        )
    }

    func testMissingRadioWarnings() {
        let bothOff = AirDropStatusSnapshot(isWiFiPoweredOn: false, isBluetoothPoweredOn: false)
        XCTAssertTrue(bothOff.isMissingRequiredRadio)
        XCTAssertEqual(bothOff.missingRadioWarning, "Wi-Fi and Bluetooth are off — AirDrop requires both.")

        let wifiOff = AirDropStatusSnapshot(isWiFiPoweredOn: false, isBluetoothPoweredOn: true)
        XCTAssertEqual(wifiOff.missingRadioWarning, "Wi-Fi is off — AirDrop requires Wi-Fi.")

        let btOff = AirDropStatusSnapshot(isWiFiPoweredOn: true, isBluetoothPoweredOn: false)
        XCTAssertEqual(btOff.missingRadioWarning, "Bluetooth is off — AirDrop requires Bluetooth.")

        let allGood = AirDropStatusSnapshot(isWiFiPoweredOn: true, isBluetoothPoweredOn: true)
        XCTAssertFalse(allGood.isMissingRequiredRadio)
        XCTAssertNil(allGood.missingRadioWarning)
    }

    // MARK: - Clipboard Classification

    func testClipboardClassificationAndURLParsing() {
        XCTAssertEqual(
            AirDropStateMachine.classifyClipboard(fileNames: ["report.pdf"], hasImage: false, plainText: nil),
            .files(count: 1, firstName: "report.pdf")
        )
        XCTAssertEqual(
            AirDropStateMachine.classifyClipboard(fileNames: ["a.png", "b.png"], hasImage: true, plainText: "ignored"),
            .files(count: 2, firstName: "a.png")
        )
        XCTAssertEqual(
            AirDropStateMachine.classifyClipboard(fileNames: [], hasImage: true, plainText: nil),
            .image
        )
        XCTAssertEqual(
            AirDropStateMachine.classifyClipboard(
                fileNames: [],
                hasImage: false,
                plainText: "  https://github.com/orvoss/dieuthyno  "
            ),
            .webURL(host: "github.com")
        )
        XCTAssertEqual(
            AirDropStateMachine.classifyClipboard(fileNames: [], hasImage: false, plainText: "Hello world"),
            .text(preview: "Hello world")
        )
        XCTAssertEqual(
            AirDropStateMachine.classifyClipboard(fileNames: [], hasImage: false, plainText: "   \n "),
            .empty
        )

        XCTAssertNotNil(AirDropStateMachine.parseShareableWebURL(from: "https://apple.com/airdrop"))
        XCTAssertNil(AirDropStateMachine.parseShareableWebURL(from: "ftp://example.com/file"))
        XCTAssertNil(AirDropStateMachine.parseShareableWebURL(from: "https://example.com with spaces"))
    }

    func testSnapshotEqualityIgnoresReadTime() {
        let first = AirDropStatusSnapshot(mode: .everyone, lastUpdatedAt: Date(timeIntervalSince1970: 1))
        let later = AirDropStatusSnapshot(mode: .everyone, lastUpdatedAt: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(first, later)
        XCTAssertNotEqual(first, AirDropStatusSnapshot(mode: .off, lastUpdatedAt: first.lastUpdatedAt))
    }
}
