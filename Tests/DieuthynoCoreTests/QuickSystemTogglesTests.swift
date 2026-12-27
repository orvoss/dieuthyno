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

    // MARK: - Popover Visibility Migration

    func testLegacySavedVisibilityListGainsNewItems() throws {
        // Saved before knownItems existed, with a customised list that omits the newer toggle.
        let legacyJSON = """
        { "visibleItems": ["darkMode", "lockScreen"] }
        """
        let decoded = try JSONDecoder().decode(QuickSystemTogglesConfiguration.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.visibleItems, [.darkMode, .hideProtectionOverrideIndicator, .lockScreen])
        XCTAssertEqual(decoded.knownItems, QuickSystemToggleItem.allCases)
    }

    func testHiddenItemStaysHiddenOnceKnown() throws {
        var config = QuickSystemTogglesConfiguration()
        config.setItemVisible(.hideProtectionOverrideIndicator, visible: false)
        let roundTripped = try JSONDecoder().decode(
            QuickSystemTogglesConfiguration.self,
            from: JSONEncoder().encode(config)
        )
        XCTAssertFalse(roundTripped.visibleItems.contains(.hideProtectionOverrideIndicator))
    }

    func testMergingNewItemsKeepsAllCasesOrder() {
        let merged = QuickSystemTogglesConfiguration.mergingNewItems(
            into: [.lockScreen, .holdCmdQ],
            known: [.holdCmdQ, .lockScreen, .darkMode]
        )
        XCTAssertEqual(
            merged,
            [.holdCmdQ, .hideDesktopIcons, .showHiddenFiles, .hideProtectionOverrideIndicator, .sleepDisplay, .lockScreen]
        )
        XCTAssertEqual(
            QuickSystemTogglesConfiguration.mergingNewItems(into: [.darkMode], known: QuickSystemToggleItem.allCases),
            [.darkMode]
        )
    }

    // MARK: - Protection Indicator Preferences

    func testDisplayInUseStateClientIDs() throws {
        let state: [String: Any] = [
            "clients": [
                ["client": ["identityKey": "bundle:com.orvoss.dieuthyno", "displayName": "dieuthyno"]],
                ["client": ["identityKey": "path:/usr/local/bin/tool"]],
                ["client": ["identityKey": "bundle:com.orvoss.dieuthyno"]],
                ["client": ["displayName": "No identity"]],
            ]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
        XCTAssertEqual(
            ProtectionIndicatorPreferences.clientIDs(fromDisplayInUseState: data),
            ["com.orvoss.dieuthyno", "/usr/local/bin/tool"]
        )
        XCTAssertEqual(ProtectionIndicatorPreferences.clientIDs(fromDisplayInUseState: nil), [])
        XCTAssertEqual(ProtectionIndicatorPreferences.clientIDs(fromDisplayInUseState: Data("junk".utf8)), [])
    }

    func testHiddenClientsReadAndUpdate() {
        XCTAssertNil(ProtectionIndicatorPreferences.hiddenClients(in: nil))
        XCTAssertEqual(ProtectionIndicatorPreferences.hiddenClients(in: [:]), [])
        XCTAssertNil(ProtectionIndicatorPreferences.hiddenClients(in: [ProtectionIndicatorPreferences.hiddenClientsKey: 3]))
        XCTAssertEqual(
            ProtectionIndicatorPreferences.hiddenClients(in: [ProtectionIndicatorPreferences.hiddenClientsKey: ["a"]]),
            ["a"]
        )

        XCTAssertEqual(
            ProtectionIndicatorPreferences.updatedHiddenClients(["a", "b", "a"], ids: ["b", "c"], hidden: true),
            ["a", "b", "c"]
        )
        XCTAssertEqual(
            ProtectionIndicatorPreferences.updatedHiddenClients(["a", "b", "c"], ids: ["b"], hidden: false),
            ["a", "c"]
        )
    }

    func testTrackedApplicationsUpdateAndRestore() throws {
        let agent = ProtectionIndicatorPreferences.agentBundleID
        let otherKey: [String: Any] = ["bundle": ["_0": "com.example.other"]]
        let agentKey: [String: Any] = ["bundle": ["_0": agent]]
        let original: [Any] = [
            otherKey, ["isAllowed": true],
            agentKey, ["isAllowed": true, "location": agentKey, "extra": 7],
        ]

        let data = try XCTUnwrap(ProtectionIndicatorPreferences.encodeTrackedApplications(original))
        let decoded = try XCTUnwrap(ProtectionIndicatorPreferences.decodeTrackedApplications(data))
        XCTAssertEqual(decoded.count, 4)
        XCTAssertEqual(ProtectionIndicatorPreferences.trackedEntryIndex(decoded, bundleID: agent), 2)
        XCTAssertEqual(ProtectionIndicatorPreferences.trackedIsAllowed(decoded, bundleID: agent), true)

        // Disallowing keeps unknown fields and leaves other apps alone.
        let disallowed = try XCTUnwrap(
            ProtectionIndicatorPreferences.settingTrackedAllowed(decoded, bundleID: agent, allowed: false)
        )
        XCTAssertEqual(ProtectionIndicatorPreferences.trackedIsAllowed(disallowed, bundleID: agent), false)
        XCTAssertEqual(ProtectionIndicatorPreferences.trackedIsAllowed(disallowed, bundleID: "com.example.other"), true)
        XCTAssertEqual((disallowed[3] as? [String: Any])?["extra"] as? Int, 7)

        // Restoring the backed-up pair puts the original value back.
        let pair = ProtectionIndicatorPreferences.trackedEntryPair(decoded, bundleID: agent)
        let restored = try XCTUnwrap(
            ProtectionIndicatorPreferences.restoringTrackedEntry(disallowed, bundleID: agent, pair: pair)
        )
        XCTAssertEqual(ProtectionIndicatorPreferences.trackedIsAllowed(restored, bundleID: agent), true)
        XCTAssertEqual(restored.count, 4)

        // No entry: one is added at the front, and restoring an empty backup removes it.
        let withoutAgent: [Any] = [otherKey, ["isAllowed": true]]
        let added = try XCTUnwrap(
            ProtectionIndicatorPreferences.settingTrackedAllowed(withoutAgent, bundleID: agent, allowed: false)
        )
        XCTAssertEqual(ProtectionIndicatorPreferences.trackedEntryIndex(added, bundleID: agent), 0)
        XCTAssertEqual(ProtectionIndicatorPreferences.trackedIsAllowed(added, bundleID: agent), false)
        let emptyPair = ProtectionIndicatorPreferences.trackedEntryPair(withoutAgent, bundleID: agent)
        XCTAssertTrue(emptyPair.isEmpty)
        let removed = try XCTUnwrap(
            ProtectionIndicatorPreferences.restoringTrackedEntry(added, bundleID: agent, pair: emptyPair)
        )
        XCTAssertEqual(removed.count, 2)
        XCTAssertNil(ProtectionIndicatorPreferences.trackedEntryIndex(removed, bundleID: agent))

        // Odd-length arrays are rejected as an unknown format.
        let odd = try XCTUnwrap(ProtectionIndicatorPreferences.encodeTrackedApplications([otherKey]))
        XCTAssertNil(ProtectionIndicatorPreferences.decodeTrackedApplications(odd))
    }
}

final class HoldCmdQCommittedRepeatTests: XCTestCase {
    func testRepeatAfterCommittedQuitDoesNotStartHoldOnNextApp() {
        var machine = HoldCmdQStateMachine()
        let config = QuickSystemTogglesConfiguration(
            isEnabled: true,
            holdCmdQEnabled: true,
            holdCmdQDurationSeconds: 1.0
        )
        func keyDown(_ bundleID: String, isRepeat: Bool, at uptime: Double) -> HoldCmdQDecision {
            machine.handleKeyDown(
                bundleIdentifier: bundleID,
                appName: bundleID,
                isRepeat: isRepeat,
                uptime: uptime,
                configuration: config
            )
        }

        _ = keyDown("com.example.a", isRepeat: false, at: 0)
        _ = machine.tick(atUptime: 5)

        XCTAssertEqual(keyDown("com.example.b", isRepeat: true, at: 5.1), .alreadyTriggered)
        XCTAssertEqual(keyDown("com.apple.finder", isRepeat: true, at: 5.2), .alreadyTriggered)
        XCTAssertNil(machine.tick(atUptime: 20))

        _ = machine.handleKeyUp()
        guard case .beganHolding = keyDown("com.example.b", isRepeat: false, at: 21) else {
            return XCTFail("A fresh press must start a new hold")
        }
    }
}
