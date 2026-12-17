import XCTest
@testable import DieuthynoCore

final class QuickSystemTogglesTests: XCTestCase {
    // MARK: - Configuration

    func testConfigurationDefaults() {
        let config = QuickSystemTogglesConfiguration()
        XCTAssertTrue(config.isEnabled)
        XCTAssertFalse(config.holdCmdQEnabled)
        XCTAssertEqual(config.holdCmdQDurationSeconds, 0.8, accuracy: 0.0001)
        XCTAssertEqual(config.holdCmdQFilterMode, .excludeApps)
        XCTAssertTrue(config.holdCmdQAppBundleIdentifiers.isEmpty)
        XCTAssertEqual(config.visibleItems, QuickSystemToggleItem.allCases)
    }

    func testDurationClampingAndNormalization() {
        var low = QuickSystemTogglesConfiguration(holdCmdQDurationSeconds: 0.05)
        XCTAssertEqual(low.holdCmdQDurationSeconds, QuickSystemTogglesConfiguration.minHoldCmdQDuration, accuracy: 0.0001)

        low.holdCmdQDurationSeconds = 9.0
        XCTAssertEqual(low.holdCmdQDurationSeconds, QuickSystemTogglesConfiguration.maxHoldCmdQDuration, accuracy: 0.0001)

        low.holdCmdQDurationSeconds = .nan
        XCTAssertEqual(low.holdCmdQDurationSeconds, QuickSystemTogglesConfiguration.defaultHoldCmdQDuration, accuracy: 0.0001)

        low.holdCmdQDurationSeconds = .infinity
        XCTAssertEqual(low.holdCmdQDurationSeconds, QuickSystemTogglesConfiguration.defaultHoldCmdQDuration, accuracy: 0.0001)
    }

    func testBundleIdentifiersNormalizationAndHelpers() {
        var config = QuickSystemTogglesConfiguration(
            holdCmdQAppBundleIdentifiers: [" com.apple.Safari ", "COM.APPLE.SAFARI", "", "   ", "com.google.Chrome"]
        )
        XCTAssertEqual(config.holdCmdQAppBundleIdentifiers, ["com.apple.safari", "com.google.chrome"])

        config.addHoldCmdQApp("  org.mozilla.Firefox ")
        XCTAssertEqual(config.holdCmdQAppBundleIdentifiers, ["com.apple.safari", "com.google.chrome", "org.mozilla.firefox"])

        // Duplicate addition is ignored case-insensitively.
        config.addHoldCmdQApp("ORG.MOZILLA.FIREFOX")
        XCTAssertEqual(config.holdCmdQAppBundleIdentifiers.count, 3)

        config.removeHoldCmdQApp("COM.GOOGLE.CHROME")
        XCTAssertEqual(config.holdCmdQAppBundleIdentifiers, ["com.apple.safari", "org.mozilla.firefox"])
    }

    func testVisibleItemsNormalizationAndVisibilityToggles() {
        let deduplicated = QuickSystemTogglesConfiguration(
            visibleItems: [.darkMode, .lockScreen, .darkMode, .holdCmdQ]
        )
        XCTAssertEqual(deduplicated.visibleItems, [.darkMode, .lockScreen, .holdCmdQ])

        // Empty list falls back to all items so the popover is never blank.
        let emptyFallback = QuickSystemTogglesConfiguration(visibleItems: [])
        XCTAssertEqual(emptyFallback.visibleItems, QuickSystemToggleItem.allCases)

        var config = QuickSystemTogglesConfiguration(visibleItems: [.darkMode, .lockScreen])
        XCTAssertTrue(config.isItemVisible(.darkMode))
        XCTAssertFalse(config.isItemVisible(.sleepDisplay))

        // Turning off one item leaves the last item visible.
        config.setItemVisible(.darkMode, visible: false)
        XCTAssertEqual(config.visibleItems, [.lockScreen])

        // Cannot remove the last remaining visible item.
        config.setItemVisible(.lockScreen, visible: false)
        XCTAssertEqual(config.visibleItems, [.lockScreen])

        // Re-adding inserts in canonical QuickSystemToggleItem.allCases order.
        config.setItemVisible(.holdCmdQ, visible: true)
        XCTAssertEqual(config.visibleItems, [.holdCmdQ, .lockScreen])

        config.resetVisibleItems()
        XCTAssertEqual(config.visibleItems, QuickSystemToggleItem.allCases)
    }

    func testCodableRoundTripAndPartialJSONFallback() throws {
        let original = QuickSystemTogglesConfiguration(
            isEnabled: true,
            holdCmdQEnabled: true,
            holdCmdQDurationSeconds: 1.4,
            holdCmdQFilterMode: .onlySelectedApps,
            holdCmdQAppBundleIdentifiers: ["com.apple.Safari", "com.microsoft.VSCode"],
            visibleItems: [.holdCmdQ, .darkMode, .lockScreen]
        )

        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(QuickSystemTogglesConfiguration.self, from: encoded)
        XCTAssertEqual(decoded, original)

        // Decoding partial / out-of-range JSON should apply defaults and clamping cleanly.
        let rawJSON = """
        {
            "holdCmdQEnabled": true,
            "holdCmdQDurationSeconds": 10.0,
            "holdCmdQAppBundleIdentifiers": [" COM.APPLE.MAIL ", "com.apple.mail"],
            "visibleItems": []
        }
        """
        let partial = try JSONDecoder().decode(
            QuickSystemTogglesConfiguration.self,
            from: Data(rawJSON.utf8)
        )
        XCTAssertTrue(partial.isEnabled)
        XCTAssertTrue(partial.holdCmdQEnabled)
        XCTAssertEqual(partial.holdCmdQDurationSeconds, QuickSystemTogglesConfiguration.maxHoldCmdQDuration, accuracy: 0.0001)
        XCTAssertEqual(partial.holdCmdQFilterMode, .excludeApps)
        XCTAssertEqual(partial.holdCmdQAppBundleIdentifiers, ["com.apple.mail"])
        XCTAssertEqual(partial.visibleItems, QuickSystemToggleItem.allCases)
    }

    // MARK: - Hold-⌘Q Filtering

    func testNeverGuardsDieuthynoOrFinderEvenWhenExplicitlySelected() {
        let selectedOnly = QuickSystemTogglesConfiguration(
            isEnabled: true,
            holdCmdQEnabled: true,
            holdCmdQFilterMode: .onlySelectedApps,
            holdCmdQAppBundleIdentifiers: ["com.orvoss.dieuthyno", "com.apple.finder", "com.apple.safari"]
        )

        XCTAssertFalse(HoldCmdQStateMachine.shouldGuardApp(bundleIdentifier: "com.orvoss.dieuthyno", configuration: selectedOnly))
        XCTAssertFalse(HoldCmdQStateMachine.shouldGuardApp(bundleIdentifier: "COM.ORVOSS.DIEUTHYNO", configuration: selectedOnly))
        XCTAssertFalse(HoldCmdQStateMachine.shouldGuardApp(bundleIdentifier: "com.apple.finder", configuration: selectedOnly))
        XCTAssertFalse(HoldCmdQStateMachine.shouldGuardApp(bundleIdentifier: "com.apple.Finder", configuration: selectedOnly))
        XCTAssertTrue(HoldCmdQStateMachine.shouldGuardApp(bundleIdentifier: "com.apple.Safari", configuration: selectedOnly))
        XCTAssertFalse(HoldCmdQStateMachine.shouldGuardApp(bundleIdentifier: nil, configuration: selectedOnly))
        XCTAssertFalse(HoldCmdQStateMachine.shouldGuardApp(bundleIdentifier: "   ", configuration: selectedOnly))
    }

    func testExcludeAndOnlySelectedFilterModes() {
        let excludeConfig = QuickSystemTogglesConfiguration(
            isEnabled: true,
            holdCmdQEnabled: true,
            holdCmdQFilterMode: .excludeApps,
            holdCmdQAppBundleIdentifiers: ["com.apple.Terminal"]
        )
        XCTAssertFalse(HoldCmdQStateMachine.shouldGuardApp(bundleIdentifier: "com.apple.terminal", configuration: excludeConfig))
        XCTAssertTrue(HoldCmdQStateMachine.shouldGuardApp(bundleIdentifier: "com.apple.Safari", configuration: excludeConfig))
        XCTAssertFalse(HoldCmdQStateMachine.shouldGuardApp(bundleIdentifier: "com.apple.finder", configuration: excludeConfig))

        let onlySelectedConfig = QuickSystemTogglesConfiguration(
            isEnabled: true,
            holdCmdQEnabled: true,
            holdCmdQFilterMode: .onlySelectedApps,
            holdCmdQAppBundleIdentifiers: ["com.apple.Safari"]
        )
        XCTAssertTrue(HoldCmdQStateMachine.shouldGuardApp(bundleIdentifier: "com.apple.safari", configuration: onlySelectedConfig))
        XCTAssertFalse(HoldCmdQStateMachine.shouldGuardApp(bundleIdentifier: "com.apple.Terminal", configuration: onlySelectedConfig))

        let disabledHold = QuickSystemTogglesConfiguration(isEnabled: true, holdCmdQEnabled: false)
        XCTAssertFalse(HoldCmdQStateMachine.shouldGuardApp(bundleIdentifier: "com.apple.Safari", configuration: disabledHold))

        let disabledUtility = QuickSystemTogglesConfiguration(isEnabled: false, holdCmdQEnabled: true)
        XCTAssertFalse(HoldCmdQStateMachine.shouldGuardApp(bundleIdentifier: "com.apple.Safari", configuration: disabledUtility))
    }

    // MARK: - Hold-⌘Q State Machine Lifecycle

    func testHoldProgressAndCompletionViaKeyRepeats() {
        var sm = HoldCmdQStateMachine()
        let config = QuickSystemTogglesConfiguration(
            isEnabled: true,
            holdCmdQEnabled: true,
            holdCmdQDurationSeconds: 1.0
        )

        let initial = sm.handleKeyDown(
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            isRepeat: false,
            uptime: 100.0,
            configuration: config
        )
        XCTAssertEqual(initial, .beganHolding(bundleID: "com.apple.safari", appName: "Safari", duration: 1.0))
        XCTAssertEqual(
            sm.phase,
            .holding(bundleID: "com.apple.safari", appName: "Safari", startedAtUptime: 100.0, duration: 1.0)
        )
        XCTAssertEqual(sm.progress(atUptime: 100.0), 0.0, accuracy: 0.0001)
        XCTAssertFalse(sm.shouldCommitQuit(atUptime: 100.5))

        let mid = sm.handleKeyDown(
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            isRepeat: true,
            uptime: 100.5,
            configuration: config
        )
        XCTAssertEqual(mid, .continueHolding(bundleID: "com.apple.safari", appName: "Safari", progress: 0.5))
        XCTAssertEqual(sm.progress(atUptime: 100.5), 0.5, accuracy: 0.0001)

        XCTAssertTrue(sm.shouldCommitQuit(atUptime: 101.0))
        let committed = sm.handleKeyDown(
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            isRepeat: true,
            uptime: 101.0,
            configuration: config
        )
        XCTAssertEqual(committed, .commitQuit(bundleID: "com.apple.safari", appName: "Safari"))
        XCTAssertEqual(sm.phase, .triggered(bundleID: "com.apple.safari"))
        XCTAssertEqual(sm.progress(atUptime: 101.2), 1.0, accuracy: 0.0001)

        // Trailing repeats while user is releasing keys remain swallowed without re-triggering.
        let trailing = sm.handleKeyDown(
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            isRepeat: true,
            uptime: 101.1,
            configuration: config
        )
        XCTAssertEqual(trailing, .alreadyTriggered)

        // Releasing Q resets to idle.
        XCTAssertTrue(sm.handleKeyUp())
        XCTAssertEqual(sm.phase, .idle)
        XCTAssertFalse(sm.handleKeyUp())
    }

    func testHoldCompletionViaTimerTick() {
        var sm = HoldCmdQStateMachine()
        let config = QuickSystemTogglesConfiguration(
            isEnabled: true,
            holdCmdQEnabled: true,
            holdCmdQDurationSeconds: 0.8
        )

        XCTAssertNil(sm.tick(atUptime: 50.0))

        _ = sm.handleKeyDown(
            bundleIdentifier: "com.microsoft.VSCode",
            appName: "Visual Studio Code",
            isRepeat: false,
            uptime: 50.0,
            configuration: config
        )

        let tickMid = sm.tick(atUptime: 50.4)
        if case .continueHolding(let bundleID, let appName, let progress) = tickMid {
            XCTAssertEqual(bundleID, "com.microsoft.vscode")
            XCTAssertEqual(appName, "Visual Studio Code")
            XCTAssertEqual(progress, 0.5, accuracy: 1e-9)
        } else {
            XCTFail("Expected .continueHolding decision, got \(String(describing: tickMid))")
        }

        let tickCommit = sm.tick(atUptime: 50.85)
        XCTAssertEqual(tickCommit, .commitQuit(bundleID: "com.microsoft.vscode", appName: "Visual Studio Code"))
        XCTAssertEqual(sm.phase, .triggered(bundleID: "com.microsoft.vscode"))
        XCTAssertNil(sm.tick(atUptime: 50.9))
    }

    func testEarlyReleaseCancelsViaKeyUpAndFlagsChanged() {
        var sm = HoldCmdQStateMachine()
        let config = QuickSystemTogglesConfiguration(
            isEnabled: true,
            holdCmdQEnabled: true,
            holdCmdQDurationSeconds: 1.0
        )

        // Cancel via keyUp before duration elapses.
        _ = sm.handleKeyDown(
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            isRepeat: false,
            uptime: 10.0,
            configuration: config
        )
        XCTAssertFalse(sm.shouldCommitQuit(atUptime: 10.3))
        XCTAssertTrue(sm.handleKeyUp())
        XCTAssertEqual(sm.phase, .idle)
        XCTAssertEqual(sm.progress(atUptime: 10.5), 0.0, accuracy: 0.0001)

        // Cancel via releasing Command (flagsChanged).
        _ = sm.handleKeyDown(
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            isRepeat: false,
            uptime: 20.0,
            configuration: config
        )
        // Command still held should not cancel.
        XCTAssertFalse(sm.handleFlagsChanged(commandPressed: true))
        XCTAssertNotEqual(sm.phase, .idle)

        // Releasing Command cancels cleanly.
        XCTAssertTrue(sm.handleFlagsChanged(commandPressed: false))
        XCTAssertEqual(sm.phase, .idle)
    }

    func testUnguardedAppPassesThroughAndFrontmostSwitchRestartsHold() {
        var sm = HoldCmdQStateMachine()
        let config = QuickSystemTogglesConfiguration(
            isEnabled: true,
            holdCmdQEnabled: true,
            holdCmdQDurationSeconds: 0.8
        )

        let finderDecision = sm.handleKeyDown(
            bundleIdentifier: "com.apple.finder",
            appName: "Finder",
            isRepeat: false,
            uptime: 1.0,
            configuration: config
        )
        XCTAssertEqual(finderDecision, .passThrough)
        XCTAssertEqual(sm.phase, .idle)

        // Begin holding Safari, then switch to Chrome mid-hold -> restarts cleanly for Chrome.
        _ = sm.handleKeyDown(
            bundleIdentifier: "com.apple.Safari",
            appName: "Safari",
            isRepeat: false,
            uptime: 2.0,
            configuration: config
        )
        let switched = sm.handleKeyDown(
            bundleIdentifier: "com.google.Chrome",
            appName: "Google Chrome",
            isRepeat: true,
            uptime: 2.5,
            configuration: config
        )
        XCTAssertEqual(switched, .beganHolding(bundleID: "com.google.chrome", appName: "Google Chrome", duration: 0.8))
        XCTAssertEqual(
            sm.phase,
            .holding(bundleID: "com.google.chrome", appName: "Google Chrome", startedAtUptime: 2.5, duration: 0.8)
        )
    }

    // MARK: - macOS Protection Indicator Flag

    func testProtectionIndicatorFlagParsingAndCommands() throws {
        // Missing or empty plist defaults to indicator visible (not hidden).
        let emptyData = try PropertyListSerialization.data(fromPropertyList: [:], format: .xml, options: 0)
        XCTAssertFalse(ProtectionIndicatorFlag.isIndicatorHidden(inPlistData: emptyData))

        // Enabled == true -> indicator visible.
        let enabledData = try PropertyListSerialization.data(
            fromPropertyList: [ProtectionIndicatorFlag.flagKey: [ProtectionIndicatorFlag.enabledSubkey: true]],
            format: .xml,
            options: 0
        )
        XCTAssertFalse(ProtectionIndicatorFlag.isIndicatorHidden(inPlistData: enabledData))

        // Enabled == false -> indicator hidden.
        let disabledData = try PropertyListSerialization.data(
            fromPropertyList: [ProtectionIndicatorFlag.flagKey: [ProtectionIndicatorFlag.enabledSubkey: false]],
            format: .xml,
            options: 0
        )
        XCTAssertTrue(ProtectionIndicatorFlag.isIndicatorHidden(inPlistData: disabledData))

        // File-backed check with temporary plist file.
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tcc-flag-test-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        XCTAssertFalse(ProtectionIndicatorFlag.isIndicatorHidden(at: tempURL))
        try disabledData.write(to: tempURL)
        XCTAssertTrue(ProtectionIndicatorFlag.isIndicatorHidden(at: tempURL))

        // Shell commands target TCC feature flag cleanly.
        let hideCmd = ProtectionIndicatorFlag.shellCommand(hideIndicator: true)
        XCTAssertTrue(hideCmd.contains("/Library/Preferences/FeatureFlags/Domain"))
        XCTAssertTrue(hideCmd.contains("AX_TRANSPARENCY_INDICATOR -dict Enabled -bool false"))
        XCTAssertTrue(hideCmd.contains("/bin/chmod 644"))

        let restoreCmd = ProtectionIndicatorFlag.shellCommand(hideIndicator: false)
        XCTAssertTrue(restoreCmd.contains("/usr/bin/defaults delete"))
        XCTAssertTrue(restoreCmd.contains("AX_TRANSPARENCY_INDICATOR"))
    }
}
