import XCTest
@testable import DieuthynoCore

final class KeyboardLockTests: XCTestCase {
    // MARK: - Configuration & Codable

    func testConfigurationDefaults() {
        let config = KeyboardLockConfiguration()
        XCTAssertTrue(config.isEnabled)
        XCTAssertEqual(config.lockScope, .allKeyboards)
        XCTAssertEqual(config.autoUnlockSeconds, 120)
        XCTAssertTrue(config.showFloatingHUD)
        XCTAssertTrue(config.showHardwareKeyNote)
        XCTAssertTrue(config.showBlockedKeyCount)
        XCTAssertNil(config.toggleHotkey)
        XCTAssertEqual(KeyboardLockConfiguration.autoUnlockPresets, [0, 30, 60, 120, 300, 600])
    }

    func testConfigurationClampingAndPresetFormatting() {
        var config = KeyboardLockConfiguration(autoUnlockSeconds: -50)
        XCTAssertEqual(config.autoUnlockSeconds, KeyboardLockConfiguration.minAutoUnlockSeconds)

        config.autoUnlockSeconds = 99_999
        XCTAssertEqual(config.autoUnlockSeconds, KeyboardLockConfiguration.maxAutoUnlockSeconds)

        XCTAssertEqual(KeyboardLockConfiguration.formatAutoUnlockPreset(0), "Off")
        XCTAssertEqual(KeyboardLockConfiguration.formatAutoUnlockPreset(30), "30s")
        XCTAssertEqual(KeyboardLockConfiguration.formatAutoUnlockPreset(60), "1m")
        XCTAssertEqual(KeyboardLockConfiguration.formatAutoUnlockPreset(120), "2m")
        XCTAssertEqual(KeyboardLockConfiguration.formatAutoUnlockPreset(300), "5m")
        XCTAssertEqual(KeyboardLockConfiguration.formatAutoUnlockPreset(600), "10m")
        XCTAssertEqual(KeyboardLockConfiguration.formatAutoUnlockPreset(90), "1m 30s")

        XCTAssertEqual(KeyboardLockConfiguration.formatAutoUnlockLongLabel(0), "Off (Manual Unlock)")
        XCTAssertEqual(KeyboardLockConfiguration.formatAutoUnlockLongLabel(30), "30 Seconds")
        XCTAssertEqual(KeyboardLockConfiguration.formatAutoUnlockLongLabel(60), "1 Minute")
        XCTAssertEqual(KeyboardLockConfiguration.formatAutoUnlockLongLabel(120), "2 Minutes")
        XCTAssertEqual(KeyboardLockConfiguration.formatAutoUnlockLongLabel(300), "5 Minutes")
        XCTAssertEqual(KeyboardLockConfiguration.formatAutoUnlockLongLabel(600), "10 Minutes")
    }

    func testConfigurationCodableRoundTripAndPartialJSONFallback() throws {
        let hotkey = GlobalHotkey(keyCode: 37, modifiers: [.control, .option, .command])
        let original = KeyboardLockConfiguration(
            isEnabled: true,
            lockScope: .builtInOnly,
            autoUnlockSeconds: 300,
            showFloatingHUD: false,
            showHardwareKeyNote: false,
            showBlockedKeyCount: true,
            toggleHotkey: hotkey
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(KeyboardLockConfiguration.self, from: data)
        XCTAssertEqual(decoded, original)

        let partialJSON = """
        {
            "lockScope": "builtInOnly",
            "autoUnlockSeconds": 99999
        }
        """
        let partial = try JSONDecoder().decode(
            KeyboardLockConfiguration.self,
            from: Data(partialJSON.utf8)
        )
        XCTAssertTrue(partial.isEnabled)
        XCTAssertEqual(partial.lockScope, .builtInOnly)
        XCTAssertEqual(partial.autoUnlockSeconds, KeyboardLockConfiguration.maxAutoUnlockSeconds)
        XCTAssertTrue(partial.showFloatingHUD)
        XCTAssertTrue(partial.showHardwareKeyNote)
        XCTAssertTrue(partial.showBlockedKeyCount)
        XCTAssertNil(partial.toggleHotkey)
    }

    // MARK: - Lock / Unlock Transitions

    func testLockAndUnlockTransitions() {
        var sm = KeyboardLockStateMachine()
        let start = Date(timeIntervalSince1970: 1_000)

        XCTAssertEqual(sm.state, .unlocked)
        XCTAssertFalse(sm.isLocked)
        XCTAssertEqual(sm.blockedEventCount, 0)
        XCTAssertNil(sm.lastUnlockReason)
        XCTAssertFalse(sm.unlock(reason: .manual))

        let lockedState = sm.lock(now: start, autoUnlockSeconds: 120)
        XCTAssertEqual(
            lockedState,
            .locked(startedAt: start, autoUnlockAt: start.addingTimeInterval(120), blockedEventCount: 0)
        )
        XCTAssertTrue(sm.isLocked)
        XCTAssertNil(sm.lastUnlockReason)
        XCTAssertEqual(sm.remainingSeconds(at: start) ?? -1, 120, accuracy: 0.001)

        XCTAssertTrue(sm.unlock(reason: .manual))
        XCTAssertEqual(sm.state, .unlocked)
        XCTAssertFalse(sm.isLocked)
        XCTAssertEqual(sm.lastUnlockReason, .manual)
        XCTAssertNil(sm.remainingSeconds(at: start))

        // Unlocking again when already unlocked returns false and preserves lastUnlockReason.
        XCTAssertFalse(sm.unlock(reason: .systemSleep))
        XCTAssertEqual(sm.lastUnlockReason, .manual)

        // Re-locking without a timer clears lastUnlockReason and sets autoUnlockAt = nil.
        let manualLockState = sm.lock(now: start.addingTimeInterval(10), autoUnlockSeconds: 0)
        XCTAssertEqual(
            manualLockState,
            .locked(startedAt: start.addingTimeInterval(10), autoUnlockAt: nil, blockedEventCount: 0)
        )
        XCTAssertNil(sm.lastUnlockReason)
        XCTAssertNil(sm.remainingSeconds(at: start.addingTimeInterval(10)))
    }

    // MARK: - Event Blocking Decisions & Scope

    func testShouldBlockEventForAllKindsWhenUnlockedVsLockedAllKeyboards() {
        var sm = KeyboardLockStateMachine()
        let keyboardKinds: [KeyboardLockEventKind] = [.keyDown, .keyUp, .flagsChanged, .systemDefined]

        // Nothing is blocked while unlocked.
        for kind in KeyboardLockEventKind.allCases {
            XCTAssertFalse(sm.shouldBlockEvent(kind: kind, keyboardIsBuiltIn: true, scope: .allKeyboards))
            XCTAssertFalse(sm.shouldBlockEvent(kind: kind, keyboardIsBuiltIn: false, scope: .allKeyboards))
            XCTAssertFalse(sm.shouldBlockEvent(kind: kind, keyboardIsBuiltIn: nil, scope: .allKeyboards))
        }

        sm.lock(now: Date(timeIntervalSince1970: 2_000), autoUnlockSeconds: 120)

        // All keyboard and systemDefined events are blocked under .allKeyboards regardless of origin.
        for kind in keyboardKinds {
            XCTAssertTrue(sm.shouldBlockEvent(kind: kind, keyboardIsBuiltIn: true, scope: .allKeyboards))
            XCTAssertTrue(sm.shouldBlockEvent(kind: kind, keyboardIsBuiltIn: false, scope: .allKeyboards))
            XCTAssertTrue(sm.shouldBlockEvent(kind: kind, keyboardIsBuiltIn: nil, scope: .allKeyboards))
        }

        // Mouse / pointer / trackpad events are NEVER blocked.
        XCTAssertFalse(sm.shouldBlockEvent(kind: .mouseOrOther, keyboardIsBuiltIn: true, scope: .allKeyboards))
        XCTAssertFalse(sm.shouldBlockEvent(kind: .mouseOrOther, keyboardIsBuiltIn: false, scope: .allKeyboards))
        XCTAssertFalse(sm.shouldBlockEvent(kind: .mouseOrOther, keyboardIsBuiltIn: nil, scope: .allKeyboards))
    }

    func testBuiltInOnlyScopeFiltering() {
        var sm = KeyboardLockStateMachine()
        sm.lock(now: Date(timeIntervalSince1970: 3_000), autoUnlockSeconds: 60)

        let keyboardKinds: [KeyboardLockEventKind] = [.keyDown, .keyUp, .flagsChanged, .systemDefined]
        for kind in keyboardKinds {
            XCTAssertTrue(sm.shouldBlockEvent(kind: kind, keyboardIsBuiltIn: true, scope: .builtInOnly))
            XCTAssertFalse(sm.shouldBlockEvent(kind: kind, keyboardIsBuiltIn: false, scope: .builtInOnly))
            XCTAssertFalse(sm.shouldBlockEvent(kind: kind, keyboardIsBuiltIn: nil, scope: .builtInOnly))
        }

        XCTAssertFalse(sm.shouldBlockEvent(kind: .mouseOrOther, keyboardIsBuiltIn: true, scope: .builtInOnly))
        XCTAssertFalse(sm.shouldBlockEvent(kind: .mouseOrOther, keyboardIsBuiltIn: false, scope: .builtInOnly))
    }

    func testHardwareSnapshotBuiltInClassification() {
        // Desktop Mac with only an external keyboard.
        let desktop = KeyboardHardwareSnapshot(
            hasBuiltInKeyboard: false,
            hasExternalKeyboard: true,
            builtInKeyboardTypeIDs: [],
            externalKeyboardTypeIDs: [40]
        )
        XCTAssertEqual(desktop.classifyIsBuiltIn(keyboardTypeID: 40, eventKind: .keyDown), false)
        XCTAssertEqual(desktop.classifyIsBuiltIn(keyboardTypeID: 0, eventKind: .systemDefined), false)

        // MacBook with only built-in keyboard.
        let laptopOnly = KeyboardHardwareSnapshot(
            hasBuiltInKeyboard: true,
            hasExternalKeyboard: false,
            builtInKeyboardTypeIDs: [91],
            externalKeyboardTypeIDs: []
        )
        XCTAssertEqual(laptopOnly.classifyIsBuiltIn(keyboardTypeID: 91, eventKind: .keyDown), true)
        XCTAssertEqual(laptopOnly.classifyIsBuiltIn(keyboardTypeID: 0, eventKind: .systemDefined), true)
        XCTAssertEqual(laptopOnly.classifyIsBuiltIn(keyboardTypeID: 91, eventKind: .mouseOrOther), false)

        // MacBook with both built-in (91) and external (40) keyboards.
        let laptopWithExternal = KeyboardHardwareSnapshot(
            hasBuiltInKeyboard: true,
            hasExternalKeyboard: true,
            builtInKeyboardTypeIDs: [91],
            externalKeyboardTypeIDs: [40]
        )
        XCTAssertEqual(laptopWithExternal.classifyIsBuiltIn(keyboardTypeID: 91, eventKind: .keyDown), true)
        XCTAssertEqual(laptopWithExternal.classifyIsBuiltIn(keyboardTypeID: 40, eventKind: .keyDown), false)
        XCTAssertEqual(laptopWithExternal.classifyIsBuiltIn(keyboardTypeID: 43, eventKind: .keyDown), false)
        XCTAssertEqual(laptopWithExternal.classifyIsBuiltIn(keyboardTypeID: 0, eventKind: .systemDefined), true)
        XCTAssertNil(laptopWithExternal.classifyIsBuiltIn(keyboardTypeID: 0, eventKind: .keyDown))
    }

    // MARK: - Blocked Event Counter

    func testBlockedEventCounterIncrementsOnlyWhenBlocked() {
        var sm = KeyboardLockStateMachine()
        let start = Date(timeIntervalSince1970: 4_000)

        // Ignored while unlocked.
        XCTAssertEqual(sm.recordBlockedEvent(), 0)
        XCTAssertFalse(sm.handleEvent(kind: .keyDown, keyboardIsBuiltIn: true, scope: .allKeyboards))
        XCTAssertEqual(sm.blockedEventCount, 0)

        sm.lock(now: start, autoUnlockSeconds: 120)

        XCTAssertTrue(sm.handleEvent(kind: .keyDown, keyboardIsBuiltIn: true, scope: .builtInOnly))
        XCTAssertEqual(sm.blockedEventCount, 1)

        // External keyboard in .builtInOnly mode passes through and does not increment.
        XCTAssertFalse(sm.handleEvent(kind: .keyDown, keyboardIsBuiltIn: false, scope: .builtInOnly))
        XCTAssertEqual(sm.blockedEventCount, 1)

        // Mouse events never increment.
        XCTAssertFalse(sm.handleEvent(kind: .mouseOrOther, keyboardIsBuiltIn: true, scope: .allKeyboards))
        XCTAssertEqual(sm.blockedEventCount, 1)

        XCTAssertTrue(sm.handleEvent(kind: .systemDefined, keyboardIsBuiltIn: true, scope: .allKeyboards))
        XCTAssertEqual(sm.blockedEventCount, 2)

        XCTAssertEqual(sm.recordBlockedEvent(delta: 3), 5)
        XCTAssertEqual(sm.recordBlockedEvent(delta: 0), 5)
        XCTAssertEqual(sm.recordBlockedEvent(delta: -2), 5)

        // Re-locking resets the blocked counter cleanly.
        sm.lock(now: start.addingTimeInterval(5), autoUnlockSeconds: 60)
        XCTAssertEqual(sm.blockedEventCount, 0)
    }

    // MARK: - Auto-Unlock Countdown & Formatting

    func testAutoUnlockCountdownTickAndExpiry() {
        var sm = KeyboardLockStateMachine()
        let start = Date(timeIntervalSince1970: 5_000)

        XCTAssertEqual(sm.tick(now: start), .unlocked)

        sm.lock(now: start, autoUnlockSeconds: 120)
        sm.recordBlockedEvent(delta: 7)

        let mid = sm.tick(now: start.addingTimeInterval(15))
        XCTAssertEqual(mid, .locked(remainingSeconds: 105, blockedEventCount: 7))
        XCTAssertTrue(sm.isLocked)

        let almostDone = sm.tick(now: start.addingTimeInterval(119.5))
        XCTAssertEqual(almostDone, .locked(remainingSeconds: 0.5, blockedEventCount: 7))
        XCTAssertTrue(sm.isLocked)

        let expired = sm.tick(now: start.addingTimeInterval(120))
        XCTAssertEqual(expired, .autoUnlocked(blockedEventCount: 7))
        XCTAssertFalse(sm.isLocked)
        XCTAssertEqual(sm.state, .unlocked)
        XCTAssertEqual(sm.lastUnlockReason, .autoUnlockTimer)

        // Subsequent ticks stay unlocked.
        XCTAssertEqual(sm.tick(now: start.addingTimeInterval(125)), .unlocked)
    }

    func testManualOnlySessionNeverAutoUnlocks() {
        var sm = KeyboardLockStateMachine()
        let start = Date(timeIntervalSince1970: 6_000)

        sm.lock(now: start, autoUnlockSeconds: 0)
        sm.recordBlockedEvent(delta: 4)

        let later = sm.tick(now: start.addingTimeInterval(86_400))
        XCTAssertEqual(later, .locked(remainingSeconds: nil, blockedEventCount: 4))
        XCTAssertTrue(sm.isLocked)
    }

    func testCountdownAndMenuBarTitleFormatting() {
        XCTAssertEqual(KeyboardLockStateMachine.formatCountdown(seconds: -5), "0:00")
        XCTAssertEqual(KeyboardLockStateMachine.formatCountdown(seconds: 0), "0:00")
        XCTAssertEqual(KeyboardLockStateMachine.formatCountdown(seconds: 0.2), "0:01")
        XCTAssertEqual(KeyboardLockStateMachine.formatCountdown(seconds: 30), "0:30")
        XCTAssertEqual(KeyboardLockStateMachine.formatCountdown(seconds: 105), "1:45")
        XCTAssertEqual(KeyboardLockStateMachine.formatCountdown(seconds: 120), "2:00")
        XCTAssertEqual(KeyboardLockStateMachine.formatCountdown(seconds: 600), "10:00")
        XCTAssertEqual(KeyboardLockStateMachine.formatCountdown(seconds: 3_665), "1:01:05")

        let now = Date(timeIntervalSince1970: 7_000)
        XCTAssertNil(KeyboardLockStateMachine.formatMenuBarTitle(state: .unlocked, now: now))

        let timedState = KeyboardLockState.locked(
            startedAt: now,
            autoUnlockAt: now.addingTimeInterval(105),
            blockedEventCount: 0
        )
        XCTAssertEqual(KeyboardLockStateMachine.formatMenuBarTitle(state: timedState, now: now), "1:45")

        let untimedState = KeyboardLockState.locked(
            startedAt: now,
            autoUnlockAt: nil,
            blockedEventCount: 3
        )
        XCTAssertEqual(KeyboardLockStateMachine.formatMenuBarTitle(state: untimedState, now: now), "LOCKED")
    }

    // MARK: - Failsafe Unlock Reasons & Toggle Hotkey Matching

    func testFailsafeUnlockReasons() {
        var sm = KeyboardLockStateMachine()
        let now = Date(timeIntervalSince1970: 8_000)

        for reason in KeyboardUnlockReason.allCases {
            sm.lock(now: now, autoUnlockSeconds: 120)
            XCTAssertTrue(sm.unlock(reason: reason))
            XCTAssertEqual(sm.lastUnlockReason, reason)
            XCTAssertFalse(sm.isLocked)
            XCTAssertFalse(reason.displayMessage.isEmpty)
        }

        XCTAssertFalse(KeyboardUnlockReason.manual.isFailsafe)
        XCTAssertFalse(KeyboardUnlockReason.hotkey.isFailsafe)
        XCTAssertTrue(KeyboardUnlockReason.autoUnlockTimer.isFailsafe)
        XCTAssertTrue(KeyboardUnlockReason.systemSleep.isFailsafe)
        XCTAssertTrue(KeyboardUnlockReason.screenSleep.isFailsafe)
        XCTAssertTrue(KeyboardUnlockReason.screenLocked.isFailsafe)
        XCTAssertTrue(KeyboardUnlockReason.utilityDisabled.isFailsafe)
        XCTAssertTrue(KeyboardUnlockReason.permissionRevoked.isFailsafe)
        XCTAssertTrue(KeyboardUnlockReason.appTermination.isFailsafe)
        XCTAssertTrue(KeyboardUnlockReason.tapFailed.isFailsafe)
    }

    func testToggleHotkeyMatching() {
        let configured = GlobalHotkey(keyCode: 37, modifiers: [.control, .option, .command])
        XCTAssertTrue(
            KeyboardLockStateMachine.matchesToggleHotkey(
                keyCode: 37,
                modifiers: [.control, .option, .command],
                configuredHotkey: configured
            )
        )
        XCTAssertFalse(
            KeyboardLockStateMachine.matchesToggleHotkey(
                keyCode: 37,
                modifiers: [.command],
                configuredHotkey: configured
            )
        )
        XCTAssertFalse(
            KeyboardLockStateMachine.matchesToggleHotkey(
                keyCode: 38,
                modifiers: [.control, .option, .command],
                configuredHotkey: configured
            )
        )
        XCTAssertFalse(
            KeyboardLockStateMachine.matchesToggleHotkey(
                keyCode: 37,
                modifiers: [.control, .option, .command],
                configuredHotkey: nil
            )
        )

        // Invalid global shortcut (no Command/Option/Control) never matches.
        let invalidShortcut = GlobalHotkey(keyCode: 37, modifiers: [.shift])
        XCTAssertFalse(
            KeyboardLockStateMachine.matchesToggleHotkey(
                keyCode: 37,
                modifiers: [.shift],
                configuredHotkey: invalidShortcut
            )
        )
    }

    func testSharedKeyboardTypeIDIsClassifiedAsAmbiguousAndDoesNotBlockExternalInBuiltInOnlyMode() {
        let sharedANSI = KeyboardHardwareSnapshot(
            hasBuiltInKeyboard: true,
            hasExternalKeyboard: true,
            builtInKeyboardTypeIDs: [40],
            externalKeyboardTypeIDs: [40]
        )

        XCTAssertTrue(sharedANSI.hasAmbiguousBuiltInClassification)
        XCTAssertNil(sharedANSI.classifyIsBuiltIn(keyboardTypeID: 40, eventKind: .keyDown))

        var sm = KeyboardLockStateMachine()
        sm.lock(now: Date(timeIntervalSince1970: 9_000), autoUnlockSeconds: 60)
        // Ambiguous classification (`nil`) must NOT falsely block external keystrokes under `.builtInOnly`.
        XCTAssertFalse(
            sm.shouldBlockEvent(
                kind: .keyDown,
                keyboardIsBuiltIn: sharedANSI.classifyIsBuiltIn(keyboardTypeID: 40, eventKind: .keyDown),
                scope: .builtInOnly
            )
        )

        // Distinct type IDs are NOT ambiguous.
        let distinct = KeyboardHardwareSnapshot(
            hasBuiltInKeyboard: true,
            hasExternalKeyboard: true,
            builtInKeyboardTypeIDs: [91],
            externalKeyboardTypeIDs: [40]
        )
        XCTAssertFalse(distinct.hasAmbiguousBuiltInClassification)
        XCTAssertEqual(distinct.classifyIsBuiltIn(keyboardTypeID: 91, eventKind: .keyDown), true)
        XCTAssertEqual(distinct.classifyIsBuiltIn(keyboardTypeID: 40, eventKind: .keyDown), false)
    }

    func testUpdateAutoUnlockTimerWhileLockedUpdatesDeadlineAndPreservesCount() {
        var sm = KeyboardLockStateMachine()
        let start = Date(timeIntervalSince1970: 10_000)

        // No-op while unlocked.
        XCTAssertEqual(sm.updateAutoUnlock(seconds: 60, now: start), .unlocked)

        sm.lock(now: start, autoUnlockSeconds: 120)
        sm.recordBlockedEvent(delta: 5)

        // Extend timer while locked -> new deadline relative to update time, blocked count preserved.
        let updateTime = start.addingTimeInterval(30)
        let extended = sm.updateAutoUnlock(seconds: 300, now: updateTime)
        XCTAssertEqual(
            extended,
            .locked(startedAt: start, autoUnlockAt: updateTime.addingTimeInterval(300), blockedEventCount: 5)
        )
        XCTAssertEqual(sm.remainingSeconds(at: updateTime) ?? -1, 300, accuracy: 0.001)

        // Switch active session to manual unlock (`0`).
        let manual = sm.updateAutoUnlock(seconds: 0, now: updateTime.addingTimeInterval(5))
        XCTAssertEqual(manual, .locked(startedAt: start, autoUnlockAt: nil, blockedEventCount: 5))
        XCTAssertNil(sm.remainingSeconds(at: updateTime.addingTimeInterval(5)))

        // Switch manual session back to a timed countdown (`45s`).
        let retimedAt = updateTime.addingTimeInterval(10)
        _ = sm.updateAutoUnlock(seconds: 45, now: retimedAt)
        XCTAssertEqual(sm.remainingSeconds(at: retimedAt) ?? -1, 45, accuracy: 0.001)
        XCTAssertEqual(sm.tick(now: retimedAt.addingTimeInterval(45)), .autoUnlocked(blockedEventCount: 5))
    }

    func testInputReleaseTrackerPassesThroughHotkeyReleaseAndCountsOnlyZeroToOneModifierTransitions() {
        // User locked via Global Toggle Shortcut ⌃⌥⌘L while holding ⌃⌥⌘ and L.
        var tracker = KeyboardLockInputReleaseTracker(
            initialModifiers: [.control, .option, .command],
            initialHeldKeyCodes: [37]
        )

        // Releasing L passes through once, then subsequent L keyUps are not pending.
        XCTAssertTrue(tracker.consumePendingKeyUpIfNeeded(keyCode: 37))
        XCTAssertFalse(tracker.consumePendingKeyUpIfNeeded(keyCode: 37))

        // Releasing ⌘, then ⌥, then ⌃ all pass through cleanly with zero blocked presses counted.
        XCTAssertEqual(
            tracker.evaluateFlagsChanged(currentModifiers: [.control, .option]),
            KeyboardLockFlagsEvaluation(shouldPassThroughRelease: true, shouldCountAsBlockedPress: false)
        )
        XCTAssertEqual(
            tracker.evaluateFlagsChanged(currentModifiers: [.control]),
            KeyboardLockFlagsEvaluation(shouldPassThroughRelease: true, shouldCountAsBlockedPress: false)
        )
        XCTAssertEqual(
            tracker.evaluateFlagsChanged(currentModifiers: []),
            KeyboardLockFlagsEvaluation(shouldPassThroughRelease: true, shouldCountAsBlockedPress: false)
        )
        XCTAssertTrue(tracker.pendingReleaseModifiers.isEmpty)

        // Now user wipes Shift down (0 -> 1): blocked and counted.
        XCTAssertEqual(
            tracker.evaluateFlagsChanged(currentModifiers: [.shift]),
            KeyboardLockFlagsEvaluation(shouldPassThroughRelease: false, shouldCountAsBlockedPress: true)
        )

        // While Shift stays held, Control goes down (0 -> 1): blocked and counted.
        XCTAssertEqual(
            tracker.evaluateFlagsChanged(currentModifiers: [.shift, .control]),
            KeyboardLockFlagsEvaluation(shouldPassThroughRelease: false, shouldCountAsBlockedPress: true)
        )

        // Releasing Control while Shift is still held (1 -> 0): blocked, NOT counted.
        XCTAssertEqual(
            tracker.evaluateFlagsChanged(currentModifiers: [.shift]),
            KeyboardLockFlagsEvaluation(shouldPassThroughRelease: false, shouldCountAsBlockedPress: false)
        )

        // Releasing Shift (1 -> 0): blocked, NOT counted.
        XCTAssertEqual(
            tracker.evaluateFlagsChanged(currentModifiers: []),
            KeyboardLockFlagsEvaluation(shouldPassThroughRelease: false, shouldCountAsBlockedPress: false)
        )
    }
}
