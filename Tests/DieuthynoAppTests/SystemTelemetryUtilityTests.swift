import AppKit
import DieuthynoCore
import XCTest
@testable import DieuthynoApp

@MainActor
final class SystemTelemetryUtilityTests: XCTestCase {
    private func withIsolatedDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "com.orvoss.dieuthyno.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    private func makeSnapshot(
        hasBattery: Bool = true,
        chargePercent: Int? = 82,
        isCharging: Bool = false,
        isPluggedIn: Bool = false,
        wattage: Double? = -11.4
    ) -> SystemTelemetrySnapshot {
        SystemTelemetrySnapshot(
            timestamp: Date(timeIntervalSince1970: 1_000),
            battery: BatteryTelemetry(
                hasBattery: hasBattery,
                chargePercent: chargePercent,
                isPluggedIn: isPluggedIn,
                isCharging: isCharging,
                wattage: wattage
            ),
            cpu: CPUTelemetry(userPercent: 12, systemPercent: 4, idlePercent: 84, totalPercent: 16),
            memory: .zero,
            network: .zero
        )
    }

    func testMenuBarImageIsNilWithoutSnapshotOrWithoutBatteryOrWhenDisabled() throws {
        try withIsolatedDefaults { defaults in
            let utility = SystemTelemetryUtility(defaults: defaults)
            XCTAssertNil(utility.menuBarImageKey)
            XCTAssertNil(utility.menuBarImage)

            // Desktop Mac without an internal battery falls back to SF Symbol.
            utility.applySampleResult(
                .init(
                    snapshot: makeSnapshot(hasBattery: false, chargePercent: nil, isPluggedIn: true, wattage: nil),
                    hasValidCPUDelta: true,
                    hasValidNetworkDelta: true
                ),
                allowWarmup: false
            )
            XCTAssertNil(utility.menuBarImageKey)
            XCTAssertNil(utility.menuBarImage)

            // Battery snapshot renders the template battery glyph.
            utility.applySampleResult(
                .init(snapshot: makeSnapshot(chargePercent: 76), hasValidCPUDelta: true, hasValidNetworkDelta: true),
                allowWarmup: false
            )
            XCTAssertEqual(utility.menuBarImageKey, "systemtelemetry.battery.76.false.false")
            let image = utility.menuBarImage
            XCTAssertNotNil(image)
            XCTAssertTrue(image?.isTemplate == true)

            // Disabling clears the custom glyph so the status bar reverts to the dimmed SF Symbol.
            utility.isEnabled = false
            XCTAssertNil(utility.menuBarImageKey)
            XCTAssertNil(utility.menuBarImage)
        }
    }

    func testMenuBarImageCachesPerStateAndNotifiesOnBatteryTransitions() throws {
        try withIsolatedDefaults { defaults in
            let utility = SystemTelemetryUtility(defaults: defaults)
            utility.configuration.menuBarMetric = .iconOnly

            var notifications = 0
            utility.onStateChange = { notifications += 1 }

            // Initial discharging sample.
            utility.applySampleResult(
                .init(
                    snapshot: makeSnapshot(chargePercent: 64, isCharging: false, isPluggedIn: false, wattage: -9.0),
                    hasValidCPUDelta: true,
                    hasValidNetworkDelta: true
                ),
                allowWarmup: false
            )
            XCTAssertEqual(notifications, 1)
            XCTAssertEqual(utility.menuBarImageKey, "systemtelemetry.battery.64.false.false")
            let firstImage = utility.menuBarImage
            XCTAssertNotNil(firstImage)

            // Repeating the same battery state returns the cached NSImage instance.
            let cachedImage = utility.menuBarImage
            XCTAssertTrue(firstImage === cachedImage)

            // Percentage change with unchanged wattage/statusLine still triggers onStateChange via menuBarImageKey.
            utility.applySampleResult(
                .init(
                    snapshot: makeSnapshot(chargePercent: 63, isCharging: false, isPluggedIn: false, wattage: -9.0),
                    hasValidCPUDelta: true,
                    hasValidNetworkDelta: true
                ),
                allowWarmup: false
            )
            XCTAssertEqual(notifications, 2)
            XCTAssertEqual(utility.menuBarImageKey, "systemtelemetry.battery.63.false.false")
            let updatedImage = utility.menuBarImage
            XCTAssertNotNil(updatedImage)
            XCTAssertFalse(firstImage === updatedImage)

            // Plugging in / charging updates key and triggers notification.
            utility.applySampleResult(
                .init(
                    snapshot: makeSnapshot(chargePercent: 63, isCharging: true, isPluggedIn: true, wattage: 38.0),
                    hasValidCPUDelta: true,
                    hasValidNetworkDelta: true
                ),
                allowWarmup: false
            )
            XCTAssertEqual(notifications, 3)
            XCTAssertEqual(utility.menuBarImageKey, "systemtelemetry.battery.63.true.true")
        }
    }

    func testBatteryMenuBarIconRendererProducesTemplateImagesAcrossStates() {
        for percent in [0, 50, 100] {
            for (isCharging, isPluggedIn) in [(false, false), (false, true), (true, true)] {
                let image = BatteryMenuBarIconRenderer.menuBarTemplateImage(
                    percent: percent,
                    isCharging: isCharging,
                    isPluggedIn: isPluggedIn
                )
                XCTAssertTrue(image.isTemplate)
                XCTAssertGreaterThan(image.size.width, 20)
                XCTAssertEqual(image.size.height, 16)
            }
        }
    }
}
