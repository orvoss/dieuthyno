import XCTest
@testable import DieuthynoCore

final class KeepAwakeTests: XCTestCase {
    // MARK: - Configuration & Presets

    func testConfigurationClampingAndCodableRoundTrip() throws {
        var config = KeepAwakeConfiguration(
            sleepMode: .preventSystemSleep,
            defaultDuration: .minutes(30),
            customDurationMinutes: 9_999,
            disableOnLowBattery: true,
            lowBatteryThresholdPercent: 2,
            autoActivateForApps: true,
            triggerAppBundleIdentifiers: [" com.apple.FinalCut ", "COM.APPLE.FINALCUT", ""],
            autoActivateOnPowerAdapter: true,
            startSessionAtLaunch: true,
            keepAwakeWithLidClosed: true,
            lidClosedOnlyOnPowerAdapter: true,
            lidClosedPauseWhenHot: false,
            showStatusInMenuBarWhenPinned: false,
            toggleShortcut: GlobalHotkey(keyCode: 0, modifiers: [.control, .option])
        )

        XCTAssertEqual(config.customDurationMinutes, KeepAwakeConfiguration.maxCustomMinutes)
        XCTAssertEqual(config.lowBatteryThresholdPercent, KeepAwakeConfiguration.minBatteryThreshold)
        XCTAssertEqual(config.triggerAppBundleIdentifiers, ["com.apple.finalcut"])

        config.addTriggerApp("com.obsproject.obs-studio")
        XCTAssertEqual(config.triggerAppBundleIdentifiers.count, 2)
        config.removeTriggerApp("COM.APPLE.FINALCUT")
        XCTAssertEqual(config.triggerAppBundleIdentifiers, ["com.obsproject.obs-studio"])

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(KeepAwakeConfiguration.self, from: data)
        XCTAssertEqual(decoded, config)
    }

    func testPresetLabelsAndDurations() {
        XCTAssertNil(KeepAwakeDurationPreset.indefinite.durationSeconds)
        XCTAssertEqual(KeepAwakeDurationPreset.indefinite.shortLabel, "∞")
        XCTAssertEqual(KeepAwakeDurationPreset.minutes(15).durationSeconds, 900)
        XCTAssertEqual(KeepAwakeDurationPreset.minutes(15).shortLabel, "15m")
        XCTAssertEqual(KeepAwakeDurationPreset.minutes(60).shortLabel, "1h")
        XCTAssertEqual(KeepAwakeDurationPreset.minutes(60).displayLabel, "1 Hour")
        XCTAssertEqual(KeepAwakeDurationPreset.minutes(180).shortLabel, "3h")
        XCTAssertEqual(KeepAwakeDurationPreset.minutes(90).shortLabel, "1h 30m")
    }

    // MARK: - State Machine: Manual & Timed Sessions

    func testTimedSessionCountsDownAndExpires() {
        var sm = KeepAwakeStateMachine()
        let config = KeepAwakeConfiguration()
        let start = Date(timeIntervalSince1970: 1_000)
        let pluggedIn = BatterySnapshot(hasBattery: true, levelPercent: 80, isPluggedIn: true, isCharging: false)

        sm.startManual(preset: .minutes(30), now: start)

        let mid = sm.evaluate(now: start.addingTimeInterval(600), battery: pluggedIn, runningAppBundleIDs: [], config: config)
        XCTAssertEqual(mid, .activeTimed(expiresAt: start.addingTimeInterval(1800), remainingSeconds: 1200))
        XCTAssertTrue(mid.shouldHoldAssertion)

        let expired = sm.evaluate(now: start.addingTimeInterval(1800), battery: pluggedIn, runningAppBundleIDs: [], config: config)
        XCTAssertEqual(expired, .inactive)
        XCTAssertFalse(expired.shouldHoldAssertion)
    }

    func testExtendSessionAddsTime() {
        var sm = KeepAwakeStateMachine()
        let config = KeepAwakeConfiguration()
        let start = Date(timeIntervalSince1970: 2_000)
        let battery = BatterySnapshot.noBattery

        sm.startManual(preset: .minutes(15), now: start)
        sm.extendSession(byMinutes: 30, now: start.addingTimeInterval(300))

        let status = sm.evaluate(now: start.addingTimeInterval(300), battery: battery, runningAppBundleIDs: [], config: config)
        XCTAssertEqual(status, .activeTimed(expiresAt: start.addingTimeInterval(2700), remainingSeconds: 2400))
    }

    // MARK: - State Machine: Low Battery Guard

    func testLowBatteryPausesOnBatteryAndResumesWhenPluggedInOrCharged() {
        var sm = KeepAwakeStateMachine()
        let config = KeepAwakeConfiguration(disableOnLowBattery: true, lowBatteryThresholdPercent: 20)
        let now = Date(timeIntervalSince1970: 5_000)

        sm.startManual(preset: .indefinite, now: now)

        let lowOnBattery = BatterySnapshot(hasBattery: true, levelPercent: 18, isPluggedIn: false, isCharging: false)
        let paused = sm.evaluate(now: now, battery: lowOnBattery, runningAppBundleIDs: [], config: config)
        XCTAssertEqual(paused, .pausedLowBattery(batteryPercent: 18, thresholdPercent: 20, wasAppTriggered: false))
        XCTAssertFalse(paused.shouldHoldAssertion)
        XCTAssertTrue(paused.isSessionActive)

        let lowButPluggedIn = BatterySnapshot(hasBattery: true, levelPercent: 18, isPluggedIn: true, isCharging: true)
        let resumed = sm.evaluate(now: now, battery: lowButPluggedIn, runningAppBundleIDs: [], config: config)
        XCTAssertEqual(resumed, .activeIndefinite(trigger: .manual))
        XCTAssertTrue(resumed.shouldHoldAssertion)

        let healthyOnBattery = BatterySnapshot(hasBattery: true, levelPercent: 25, isPluggedIn: false, isCharging: false)
        let active = sm.evaluate(now: now, battery: healthyOnBattery, runningAppBundleIDs: [], config: config)
        XCTAssertEqual(active, .activeIndefinite(trigger: .manual))
    }

    func testLowBatteryResumeAppliesTwoPercentHysteresisOnBattery() {
        var sm = KeepAwakeStateMachine()
        let config = KeepAwakeConfiguration(disableOnLowBattery: true, lowBatteryThresholdPercent: 20)
        let now = Date(timeIntervalSince1970: 6_000)

        sm.startManual(preset: .indefinite, now: now)

        // Drops to threshold (20%) -> pauses.
        let atThreshold = BatterySnapshot(hasBattery: true, levelPercent: 20, isPluggedIn: false, isCharging: false)
        XCTAssertEqual(
            sm.evaluate(now: now, battery: atThreshold, runningAppBundleIDs: [], config: config),
            .pausedLowBattery(batteryPercent: 20, thresholdPercent: 20, wasAppTriggered: false)
        )

        // Jitters up to 21% while still on battery -> stays paused (< threshold + 2%).
        let jittered21 = BatterySnapshot(hasBattery: true, levelPercent: 21, isPluggedIn: false, isCharging: false)
        XCTAssertEqual(
            sm.evaluate(now: now, battery: jittered21, runningAppBundleIDs: [], config: config),
            .pausedLowBattery(batteryPercent: 21, thresholdPercent: 20, wasAppTriggered: false)
        )

        // Reaches 22% (threshold + 2%) -> resumes cleanly.
        let recovered22 = BatterySnapshot(hasBattery: true, levelPercent: 22, isPluggedIn: false, isCharging: false)
        XCTAssertEqual(
            sm.evaluate(now: now, battery: recovered22, runningAppBundleIDs: [], config: config),
            .activeIndefinite(trigger: .manual)
        )
    }

    func testDesktopMacWithoutBatteryNeverPauses() {
        var sm = KeepAwakeStateMachine()
        let config = KeepAwakeConfiguration(disableOnLowBattery: true, lowBatteryThresholdPercent: 50)
        let now = Date(timeIntervalSince1970: 10_000)

        sm.startManual(preset: .indefinite, now: now)
        let status = sm.evaluate(now: now, battery: .noBattery, runningAppBundleIDs: [], config: config)
        XCTAssertEqual(status, .activeIndefinite(trigger: .manual))
    }

    // MARK: - State Machine: App Triggers

    func testAppTriggerActivatesStopsAndRelaunchesCleanly() {
        var sm = KeepAwakeStateMachine()
        let config = KeepAwakeConfiguration(
            autoActivateForApps: true,
            triggerAppBundleIdentifiers: ["com.example.render"]
        )
        let now = Date(timeIntervalSince1970: 1_000)
        let battery = BatterySnapshot.noBattery

        // Inactive when app not running.
        XCTAssertEqual(sm.evaluate(now: now, battery: battery, runningAppBundleIDs: ["com.apple.finder"], config: config), .inactive)

        // Activates automatically when trigger app launches.
        XCTAssertEqual(
            sm.evaluate(now: now, battery: battery, runningAppBundleIDs: ["com.example.render"], config: config),
            .activeIndefinite(trigger: .appRunning(bundleID: "com.example.render"))
        )

        // Manual stop suppresses currently running app until it quits.
        sm.stop(runningAppBundleIDs: ["com.example.render"], config: config)
        XCTAssertEqual(sm.evaluate(now: now, battery: battery, runningAppBundleIDs: ["com.example.render"], config: config), .inactive)

        // App quits -> clears suppression.
        XCTAssertEqual(sm.evaluate(now: now, battery: battery, runningAppBundleIDs: [], config: config), .inactive)

        // App relaunches -> triggers Keep Awake again.
        XCTAssertEqual(
            sm.evaluate(now: now, battery: battery, runningAppBundleIDs: ["com.example.render"], config: config),
            .activeIndefinite(trigger: .appRunning(bundleID: "com.example.render"))
        )
    }

    func testManualTimedSessionPreservesSuppressedTriggerApps() {
        var sm = KeepAwakeStateMachine()
        let config = KeepAwakeConfiguration(
            autoActivateForApps: true,
            triggerAppBundleIdentifiers: ["com.example.render"]
        )
        let start = Date(timeIntervalSince1970: 10_000)
        let battery = BatterySnapshot.noBattery

        // Trigger app activates Keep Awake, then user explicitly stops it.
        _ = sm.evaluate(now: start, battery: battery, runningAppBundleIDs: ["com.example.render"], config: config)
        sm.stop(runningAppBundleIDs: ["com.example.render"], config: config)
        XCTAssertEqual(sm.evaluate(now: start, battery: battery, runningAppBundleIDs: ["com.example.render"], config: config), .inactive)

        // User runs a manual 15m timed session and extends it by 15m while the suppressed app is still running.
        sm.startManual(preset: .minutes(15), now: start)
        sm.extendSession(byMinutes: 15, now: start.addingTimeInterval(60))
        let mid = sm.evaluate(
            now: start.addingTimeInterval(60),
            battery: battery,
            runningAppBundleIDs: ["com.example.render"],
            config: config
        )
        XCTAssertTrue(mid.isTimed)

        // When the manual timed session expires, the previously dismissed app stays suppressed.
        let afterExpiry = sm.evaluate(
            now: start.addingTimeInterval(30 * 60),
            battery: battery,
            runningAppBundleIDs: ["com.example.render"],
            config: config
        )
        XCTAssertEqual(afterExpiry, .inactive)

        // Quitting and relaunching the trigger app re-arms it.
        XCTAssertEqual(sm.evaluate(now: start.addingTimeInterval(31 * 60), battery: battery, runningAppBundleIDs: [], config: config), .inactive)
        XCTAssertEqual(
            sm.evaluate(now: start.addingTimeInterval(32 * 60), battery: battery, runningAppBundleIDs: ["com.example.render"], config: config),
            .activeIndefinite(trigger: .appRunning(bundleID: "com.example.render"))
        )
    }

    // MARK: - State Machine: Power Adapter Trigger

    func testPowerAdapterTriggerStaysStoppedUntilReconnected() {
        var sm = KeepAwakeStateMachine()
        let config = KeepAwakeConfiguration(autoActivateOnPowerAdapter: true)
        let now = Date(timeIntervalSince1970: 1_000)
        let plugged = BatterySnapshot(hasBattery: true, levelPercent: 80, isPluggedIn: true)
        let unplugged = BatterySnapshot(hasBattery: true, levelPercent: 80, isPluggedIn: false)

        func status(_ battery: BatterySnapshot) -> KeepAwakeStatus {
            sm.evaluate(now: now, battery: battery, runningAppBundleIDs: [], config: config)
        }

        XCTAssertEqual(status(unplugged), .inactive)
        XCTAssertEqual(status(plugged), .activeIndefinite(trigger: .powerAdapter))
        sm.stop(runningAppBundleIDs: [], config: config)
        XCTAssertEqual(status(plugged), .inactive)
        XCTAssertEqual(status(unplugged), .inactive)
        XCTAssertEqual(status(plugged), .activeIndefinite(trigger: .powerAdapter))
        XCTAssertEqual(status(.noBattery), .inactive)
    }

    // MARK: - Closed Lid

    func testClosedLidPolicy() {
        let plugged = BatterySnapshot(hasBattery: true, levelPercent: 80, isPluggedIn: true)
        let unplugged = BatterySnapshot(hasBattery: true, levelPercent: 80, isPluggedIn: false)
        let active = KeepAwakeStatus.activeIndefinite(trigger: .manual)
        var config = KeepAwakeConfiguration()

        func state(
            _ status: KeepAwakeStatus,
            _ battery: BatterySnapshot,
            hot: Bool = false
        ) -> KeepAwakeClosedLidState {
            .evaluate(status: status, battery: battery, isThermallyConstrained: hot, config: config)
        }

        XCTAssertEqual(state(active, plugged), .off)

        config.keepAwakeWithLidClosed = true
        XCTAssertEqual(state(active, unplugged), .active)
        XCTAssertEqual(state(.inactive, plugged), .idle)
        XCTAssertEqual(
            state(.pausedLowBattery(batteryPercent: 10, thresholdPercent: 20, wasAppTriggered: false), unplugged),
            .idle
        )
        XCTAssertEqual(state(active, .noBattery), .off)
        XCTAssertEqual(state(active, plugged, hot: true), .pausedHot)

        config.lidClosedPauseWhenHot = false
        XCTAssertEqual(state(active, plugged, hot: true), .active)

        config.lidClosedOnlyOnPowerAdapter = true
        XCTAssertEqual(state(active, unplugged), .waitingForPower)
        XCTAssertEqual(state(active, plugged), .active)
    }

    func testConfigurationSavedBeforeNewOptionsDecodesWithDefaults() throws {
        let old = Data(#"{"sleepMode":"preventSystemSleep","customDurationMinutes":60}"#.utf8)
        let decoded = try JSONDecoder().decode(KeepAwakeConfiguration.self, from: old)
        XCTAssertEqual(
            decoded,
            KeepAwakeConfiguration(sleepMode: .preventSystemSleep, customDurationMinutes: 60)
        )
        XCTAssertFalse(decoded.keepAwakeWithLidClosed)
        XCTAssertTrue(decoded.lidClosedPauseWhenHot)
    }

    // MARK: - Formatting

    func testCountdownAndMenuBarFormatting() {
        XCTAssertEqual(KeepAwakeStateMachine.formatCountdown(seconds: 42), "42s")
        XCTAssertEqual(KeepAwakeStateMachine.formatCountdown(seconds: 892), "14:52")
        XCTAssertEqual(KeepAwakeStateMachine.formatCountdown(seconds: 5_040), "1h 24m")
        XCTAssertEqual(KeepAwakeStateMachine.formatCountdown(seconds: 7_200), "2h")

        XCTAssertNil(KeepAwakeStateMachine.formatMenuBarReadout(status: .inactive))
        XCTAssertEqual(
            KeepAwakeStateMachine.formatMenuBarReadout(status: .activeIndefinite(trigger: .manual)),
            "∞"
        )
        XCTAssertEqual(
            KeepAwakeStateMachine.formatMenuBarReadout(status: .activeTimed(expiresAt: Date(), remainingSeconds: 45)),
            "45s"
        )
        XCTAssertEqual(
            KeepAwakeStateMachine.formatMenuBarReadout(status: .activeTimed(expiresAt: Date(), remainingSeconds: 1_740)),
            "29m"
        )
        XCTAssertEqual(
            KeepAwakeStateMachine.formatMenuBarReadout(status: .activeTimed(expiresAt: Date(), remainingSeconds: 4_800)),
            "1h20m"
        )
    }

    func testCustomDurationDoesNotDragAQuickPresetDefault() {
        var config = KeepAwakeConfiguration(customDurationMinutes: 55)
        config.selectDefaultDuration(.minutes(60))
        config.updateCustomDurationMinutes(60)
        config.updateCustomDurationMinutes(65)
        XCTAssertEqual(config.defaultDuration, .minutes(60))
    }

    func testCustomDefaultKeepsFollowingThroughAQuickPresetValue() {
        var config = KeepAwakeConfiguration(customDurationMinutes: 55)
        config.selectDefaultDuration(.minutes(55))
        config.updateCustomDurationMinutes(60)
        config.updateCustomDurationMinutes(65)
        XCTAssertEqual(config.defaultDuration, .minutes(65))
    }
}
