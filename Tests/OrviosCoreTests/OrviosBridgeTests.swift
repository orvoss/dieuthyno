import Foundation
import XCTest
@testable import OrviosCore

final class OrviosBridgeTests: XCTestCase {
    func testSnapshotCodableRoundTripAndContentComparison() throws {
        let battery = OrviosBridgeBatteryState(
            hasBattery: true,
            isEnabled: true,
            levelPercent: 80,
            limitPercent: 80,
            resumeThresholdPercent: 75,
            isPluggedIn: true,
            isCharging: false,
            isTopUpActive: false,
            isHelperInstalled: true,
            helperNeedsUpdate: false,
            isBusyWithHelper: false,
            isFirmwareBlocked: false,
            enforcesHardwareTarget: true,
            backendDisplayName: "macOS PowerUI",
            phase: .holdingAtLimit,
            statusLine: "80% · Holding at 80% on AC"
        )

        let speedtest = OrviosBridgeSpeedtestState(
            isEnabled: true,
            isRunning: false,
            progress: nil,
            currentSpeedText: nil,
            lastSpeedText: "412 Mbps",
            lastLatencyMs: 11.4,
            statusLine: "412.0 Mbps · Last test"
        )

        let utilities = [
            OrviosBridgeUtilitySummary(
                id: "force-click-middle-click",
                name: "Force Click",
                shortName: "Force Click",
                symbolName: "hand.tap",
                isEnabled: true,
                health: .active,
                healthLabel: "Active",
                statusText: "Trackpad middle click"
            ),
            OrviosBridgeUtilitySummary(
                id: "battery-charge-limit",
                name: "Charge Limit",
                shortName: "Battery",
                symbolName: "battery.75percent",
                isEnabled: true,
                health: .active,
                healthLabel: "Active",
                statusText: "80% · Holding at 80% on AC",
                badgeText: "80%",
                directActionLabel: "Top Up"
            )
        ]

        let snapshot = OrviosBridgeSnapshot(
            pid: 4242,
            isRunning: true,
            updatedAt: Date(timeIntervalSince1970: 1_770_000_000),
            appVersion: "0.1.0",
            needsAttention: false,
            activeUtilitiesCount: 2,
            hasUpdate: true,
            updateShortSha: "abc1234",
            utilities: utilities,
            batteryLimit: battery,
            speedtest: speedtest
        )

        let data = try OrviosBridgeCodec.encodeToData(snapshot)
        let decoded = try OrviosBridgeCodec.decode(OrviosBridgeSnapshot.self, from: data)
        XCTAssertEqual(decoded, snapshot)

        var laterSnapshot = snapshot
        laterSnapshot.updatedAt = Date(timeIntervalSince1970: 1_770_000_500)
        XCTAssertTrue(snapshot.hasSameContent(as: laterSnapshot))

        laterSnapshot.activeUtilitiesCount = 1
        XCTAssertFalse(snapshot.hasSameContent(as: laterSnapshot))
    }

    func testCommandAndHUDEventRoundTrip() throws {
        let command = OrviosBridgeCommand(
            action: .batterySetLimit,
            utilityID: "battery-charge-limit",
            limitPercent: 85
        )
        let encodedCommand = try OrviosBridgeCodec.encodeToString(command)
        let decodedCommand = try OrviosBridgeCodec.decode(OrviosBridgeCommand.self, from: encodedCommand)
        XCTAssertEqual(decodedCommand, command)

        let event = OrviosBridgePolicy.hudEventForTopUpChange(isTopUpActive: true, limitPercent: 80)
        let encodedEvent = try OrviosBridgeCodec.encodeToString(event)
        let decodedEvent = try OrviosBridgeCodec.decode(OrviosBridgeHUDEvent.self, from: encodedEvent)
        XCTAssertEqual(decodedEvent, event)
        XCTAssertEqual(decodedEvent.subtitle, "Topping up to 100%")
        XCTAssertEqual(decodedEvent.accent, .blue)
    }

    func testMenuBarAutoHidePolicy() {
        XCTAssertFalse(
            OrviosBridgePolicy.shouldHideMenuBarIcon(
                hideWhenBoringNotchRunning: false,
                isBoringNotchRunning: false
            )
        )
        XCTAssertFalse(
            OrviosBridgePolicy.shouldHideMenuBarIcon(
                hideWhenBoringNotchRunning: false,
                isBoringNotchRunning: true
            )
        )
        XCTAssertFalse(
            OrviosBridgePolicy.shouldHideMenuBarIcon(
                hideWhenBoringNotchRunning: true,
                isBoringNotchRunning: false
            )
        )
        XCTAssertTrue(
            OrviosBridgePolicy.shouldHideMenuBarIcon(
                hideWhenBoringNotchRunning: true,
                isBoringNotchRunning: true
            )
        )
    }

    func testSpeedtestHUDEventFormatting() {
        let withLatency = OrviosBridgePolicy.hudEventForSpeedtestComplete(
            speedText: "342 Mbps",
            latencyMs: 14.6
        )
        XCTAssertEqual(withLatency.subtitle, "342 Mbps · 15 ms")
        XCTAssertEqual(withLatency.accent, .green)

        let withoutLatency = OrviosBridgePolicy.hudEventForSpeedtestComplete(
            speedText: "342 Mbps",
            latencyMs: nil
        )
        XCTAssertEqual(withoutLatency.subtitle, "342 Mbps")
    }

    func testBatteryStatePresentationHelpers() {
        let holding = OrviosBridgeBatteryState(
            hasBattery: true,
            isEnabled: true,
            levelPercent: 80,
            limitPercent: 80,
            resumeThresholdPercent: 75,
            isPluggedIn: true,
            isCharging: false,
            isTopUpActive: false,
            isHelperInstalled: true,
            helperNeedsUpdate: false,
            isFirmwareBlocked: false,
            enforcesHardwareTarget: true,
            phase: .holdingAtLimit,
            statusLine: "Holding at 80%"
        )
        XCTAssertTrue(holding.isReadyToControl)
        XCTAssertEqual(holding.shortStatusBadge, "Holding 80%")
        XCTAssertEqual(holding.closedNotchBatteryStatusOverride(isPluggedIn: true, isCharging: false), "Holding at 80%")
        XCTAssertNil(holding.closedNotchBatteryStatusOverride(isPluggedIn: false, isCharging: false))

        var topUp = holding
        topUp.phase = .topUpOverride
        topUp.isTopUpActive = true
        XCTAssertEqual(topUp.shortStatusBadge, "Top up 100%")
        XCTAssertEqual(topUp.closedNotchBatteryStatusOverride(isPluggedIn: true, isCharging: true), "Topping up to 100%")
    }
}
