import Foundation

/// High-level event category evaluated by `KeyboardLockStateMachine`.
public enum KeyboardLockEventKind: Equatable, Hashable, CaseIterable, Sendable {
    case keyDown
    case keyUp
    case flagsChanged
    case systemDefined
    case mouseOrOther
}

/// Reason the keyboard lock session ended (manual user action or automatic failsafe).
public enum KeyboardUnlockReason: String, Equatable, Hashable, Codable, CaseIterable, Sendable {
    case manual
    case hotkey
    case autoUnlockTimer
    case systemSleep
    case screenSleep
    case screenLocked
    case utilityDisabled
    case permissionRevoked
    case appTermination
    case tapFailed

    public var isFailsafe: Bool {
        switch self {
        case .manual, .hotkey:
            return false
        case .autoUnlockTimer, .systemSleep, .screenSleep, .screenLocked,
             .utilityDisabled, .permissionRevoked, .appTermination, .tapFailed:
            return true
        }
    }

    public var displayMessage: String {
        switch self {
        case .manual:
            return "Unlocked manually"
        case .hotkey:
            return "Unlocked via shortcut"
        case .autoUnlockTimer:
            return "Auto-unlocked after timer"
        case .systemSleep:
            return "Unlocked before system sleep"
        case .screenSleep:
            return "Unlocked when display slept"
        case .screenLocked:
            return "Unlocked when screen locked"
        case .utilityDisabled:
            return "Unlocked because utility was disabled"
        case .permissionRevoked:
            return "Unlocked because Accessibility access was revoked"
        case .appTermination:
            return "Unlocked on quit"
        case .tapFailed:
            return "Unlocked because event tap could not start"
        }
    }
}

/// Immutable snapshot of connected keyboard hardware used for `.builtInOnly` scope filtering.
public struct KeyboardHardwareSnapshot: Equatable, Sendable {
    public let hasBuiltInKeyboard: Bool
    public let hasExternalKeyboard: Bool
    public let builtInKeyboardTypeIDs: Set<Int64>
    public let externalKeyboardTypeIDs: Set<Int64>

    public init(
        hasBuiltInKeyboard: Bool,
        hasExternalKeyboard: Bool,
        builtInKeyboardTypeIDs: Set<Int64> = [],
        externalKeyboardTypeIDs: Set<Int64> = []
    ) {
        self.hasBuiltInKeyboard = hasBuiltInKeyboard
        self.hasExternalKeyboard = hasExternalKeyboard
        self.builtInKeyboardTypeIDs = builtInKeyboardTypeIDs
        self.externalKeyboardTypeIDs = externalKeyboardTypeIDs
    }

    /// Resolves whether a `CGEvent` with the given keyboard type ID originated from a built-in keyboard.
    ///
    /// Returns `nil` when both built-in and external keyboards are present and their keyboard type IDs
    /// cannot be distinguished unambiguously.
    public func classifyIsBuiltIn(keyboardTypeID: Int64, eventKind: KeyboardLockEventKind) -> Bool? {
        guard eventKind != .mouseOrOther else {
            return false
        }

        if !hasBuiltInKeyboard {
            return false
        }

        if !hasExternalKeyboard {
            return true
        }

        // System-defined media/brightness/volume events typically carry keyboardTypeID == 0.
        // When a built-in keyboard is present on a laptop, block them so wiping the function row
        // cannot change volume or brightness.
        if eventKind == .systemDefined && keyboardTypeID <= 0 {
            return true
        }

        guard keyboardTypeID > 0 else {
            return nil
        }

        let matchesBuiltIn = builtInKeyboardTypeIDs.contains(keyboardTypeID)
        let matchesExternal = externalKeyboardTypeIDs.contains(keyboardTypeID)

        if matchesBuiltIn && !matchesExternal {
            return true
        }
        if matchesExternal && !matchesBuiltIn {
            return false
        }
        if matchesBuiltIn && matchesExternal {
            // Both built-in and external keyboards share this KeyboardType ID; macOS CGEvents
            // cannot distinguish which physical keyboard produced the event.
            return nil
        }
        if !builtInKeyboardTypeIDs.isEmpty {
            return false
        }

        return nil
    }

    /// True when both built-in and external keyboards are connected and share at least one
    /// `KeyboardType` ID (or lack distinguishing type IDs), so `.builtInOnly` cannot reliably
    /// separate built-in keystrokes from external ones.
    public var hasAmbiguousBuiltInClassification: Bool {
        guard hasBuiltInKeyboard && hasExternalKeyboard else {
            return false
        }
        if builtInKeyboardTypeIDs.isEmpty {
            return true
        }
        return !builtInKeyboardTypeIDs.isDisjoint(with: externalKeyboardTypeIDs)
    }
}

/// Platform-independent modifier bitmask tracked across `flagsChanged` events during a lock session.
public struct KeyboardLockModifierFlags: OptionSet, Equatable, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let capsLock = KeyboardLockModifierFlags(rawValue: 1 << 0)
    public static let shift    = KeyboardLockModifierFlags(rawValue: 1 << 1)
    public static let control  = KeyboardLockModifierFlags(rawValue: 1 << 2)
    public static let option   = KeyboardLockModifierFlags(rawValue: 1 << 3)
    public static let command  = KeyboardLockModifierFlags(rawValue: 1 << 4)
    public static let fn       = KeyboardLockModifierFlags(rawValue: 1 << 5)
}

/// Decision produced by `KeyboardLockInputReleaseTracker` for a `flagsChanged` event.
public struct KeyboardLockFlagsEvaluation: Equatable, Sendable {
    /// True when this `flagsChanged` event only releases modifier(s) that were already held when
    /// lock started (e.g. from pressing the Global Toggle Shortcut) and should pass through so
    /// macOS does not end up with stuck modifiers.
    public let shouldPassThroughRelease: Bool
    /// True only on a `0 → 1` press transition of at least one modifier key.
    public let shouldCountAsBlockedPress: Bool

    public init(shouldPassThroughRelease: Bool, shouldCountAsBlockedPress: Bool) {
        self.shouldPassThroughRelease = shouldPassThroughRelease
        self.shouldCountAsBlockedPress = shouldCountAsBlockedPress
    }
}

/// Tracks keys and modifier flags that were already held at the moment Keyboard Clean Lock engaged
/// so their release events pass through cleanly (preventing stuck modifiers) and counts only
/// `0 → 1` modifier transitions as blocked keystrokes.
public struct KeyboardLockInputReleaseTracker: Equatable, Sendable {
    public private(set) var previousModifiers: KeyboardLockModifierFlags
    public private(set) var pendingReleaseModifiers: KeyboardLockModifierFlags
    public private(set) var pendingReleaseKeyCodes: Set<UInt32>

    public init(
        initialModifiers: KeyboardLockModifierFlags = [],
        initialHeldKeyCodes: Set<UInt32> = []
    ) {
        self.previousModifiers = initialModifiers
        self.pendingReleaseModifiers = initialModifiers
        self.pendingReleaseKeyCodes = initialHeldKeyCodes
    }

    /// Returns `true` if `keyCode` was held when lock started and its `keyUp` should pass through.
    public mutating func consumePendingKeyUpIfNeeded(keyCode: UInt32) -> Bool {
        pendingReleaseKeyCodes.remove(keyCode) != nil
    }

    /// Evaluates a `flagsChanged` event, updating modifier transition tracking and determining
    /// whether to pass through a pending lock-hotkey release or count a `0 → 1` press.
    public mutating func evaluateFlagsChanged(
        currentModifiers: KeyboardLockModifierFlags
    ) -> KeyboardLockFlagsEvaluation {
        let newlyPressed = currentModifiers.subtracting(previousModifiers)
        let newlyReleased = previousModifiers.subtracting(currentModifiers)
        previousModifiers = currentModifiers

        let releasedPending = newlyReleased.intersection(pendingReleaseModifiers)
        if !releasedPending.isEmpty {
            pendingReleaseModifiers.subtract(releasedPending)
        }

        if newlyPressed.isEmpty && !releasedPending.isEmpty {
            return KeyboardLockFlagsEvaluation(
                shouldPassThroughRelease: true,
                shouldCountAsBlockedPress: false
            )
        }

        return KeyboardLockFlagsEvaluation(
            shouldPassThroughRelease: false,
            shouldCountAsBlockedPress: !newlyPressed.isEmpty
        )
    }

    public mutating func reset(
        initialModifiers: KeyboardLockModifierFlags = [],
        initialHeldKeyCodes: Set<UInt32> = []
    ) {
        previousModifiers = initialModifiers
        pendingReleaseModifiers = initialModifiers
        pendingReleaseKeyCodes = initialHeldKeyCodes
    }
}

/// Current state of the Keyboard Clean Lock state machine.
public enum KeyboardLockState: Equatable, Sendable {
    case unlocked
    case locked(startedAt: Date, autoUnlockAt: Date?, blockedEventCount: Int)

    public var isLocked: Bool {
        if case .locked = self { return true }
        return false
    }

    public var startedAt: Date? {
        if case .locked(let startedAt, _, _) = self {
            return startedAt
        }
        return nil
    }

    public var autoUnlockAt: Date? {
        if case .locked(_, let autoUnlockAt, _) = self {
            return autoUnlockAt
        }
        return nil
    }

    public var blockedEventCount: Int {
        if case .locked(_, _, let count) = self {
            return count
        }
        return 0
    }
}

/// Outcome of advancing `KeyboardLockStateMachine.tick(now:)`.
public enum KeyboardLockTickResult: Equatable, Sendable {
    case unlocked
    case locked(remainingSeconds: TimeInterval?, blockedEventCount: Int)
    case autoUnlocked(blockedEventCount: Int)
}

/// Pure, deterministic state machine governing Keyboard Clean Lock sessions, auto-unlock countdowns,
/// scope-aware event blocking decisions, and blocked keystroke counters.
public struct KeyboardLockStateMachine: Equatable, Sendable {
    public private(set) var state: KeyboardLockState = .unlocked
    public private(set) var lastUnlockReason: KeyboardUnlockReason?

    public var isLocked: Bool {
        state.isLocked
    }

    public var blockedEventCount: Int {
        state.blockedEventCount
    }

    public init() {}

    /// Enters the locked state with an optional auto-unlock countdown (`0` disables auto-unlock).
    @discardableResult
    public mutating func lock(now: Date, autoUnlockSeconds: Int = KeyboardLockConfiguration.defaultAutoUnlockSeconds) -> KeyboardLockState {
        let clamped = KeyboardLockConfiguration.clampAutoUnlockSeconds(autoUnlockSeconds)
        let deadline: Date? = clamped > 0 ? now.addingTimeInterval(TimeInterval(clamped)) : nil
        state = .locked(startedAt: now, autoUnlockAt: deadline, blockedEventCount: 0)
        lastUnlockReason = nil
        return state
    }

    /// Leaves the locked state with the given reason. Returns `true` if a lock session was active.
    @discardableResult
    public mutating func unlock(reason: KeyboardUnlockReason) -> Bool {
        guard state.isLocked else {
            return false
        }
        state = .unlocked
        lastUnlockReason = reason
        return true
    }

    /// Updates the auto-unlock deadline for an active lock session relative to `now`
    /// (`0` disables auto-unlock and switches the active session to manual unlock).
    @discardableResult
    public mutating func updateAutoUnlock(seconds: Int, now: Date) -> KeyboardLockState {
        guard case .locked(let startedAt, _, let count) = state else {
            return state
        }
        let clamped = KeyboardLockConfiguration.clampAutoUnlockSeconds(seconds)
        let deadline: Date? = clamped > 0 ? now.addingTimeInterval(TimeInterval(clamped)) : nil
        state = .locked(startedAt: startedAt, autoUnlockAt: deadline, blockedEventCount: count)
        return state
    }

    /// Evaluates the auto-unlock deadline at `now`, transitioning to `.unlocked` when expired.
    @discardableResult
    public mutating func tick(now: Date) -> KeyboardLockTickResult {
        switch state {
        case .unlocked:
            return .unlocked

        case .locked(_, let autoUnlockAt, let count):
            if let autoUnlockAt, now >= autoUnlockAt {
                state = .unlocked
                lastUnlockReason = .autoUnlockTimer
                return .autoUnlocked(blockedEventCount: count)
            }
            let remaining = autoUnlockAt.map { max(0, $0.timeIntervalSince(now)) }
            return .locked(remainingSeconds: remaining, blockedEventCount: count)
        }
    }

    /// Returns the remaining auto-unlock duration at `now`, or `nil` if unlocked or running without a timer.
    public func remainingSeconds(at now: Date) -> TimeInterval? {
        guard case .locked(_, let autoUnlockAt, _) = state, let autoUnlockAt else {
            return nil
        }
        return max(0, autoUnlockAt.timeIntervalSince(now))
    }

    /// Increments the blocked event counter while locked. Returns the updated count (`0` when unlocked).
    @discardableResult
    public mutating func recordBlockedEvent(delta: Int = 1) -> Int {
        guard delta > 0, case .locked(let startedAt, let autoUnlockAt, let count) = state else {
            return state.blockedEventCount
        }
        let updated = count + delta
        state = .locked(startedAt: startedAt, autoUnlockAt: autoUnlockAt, blockedEventCount: updated)
        return updated
    }

    /// Pure decision indicating whether an incoming input event should be suppressed in the current state.
    ///
    /// Mouse, trackpad, and pointer events are never blocked so clicking **Unlock Keyboard** always works.
    public func shouldBlockEvent(
        kind: KeyboardLockEventKind,
        keyboardIsBuiltIn: Bool?,
        scope: KeyboardLockScope = .allKeyboards
    ) -> Bool {
        guard state.isLocked else {
            return false
        }
        return Self.shouldBlockEventWhenLocked(
            kind: kind,
            scope: scope,
            keyboardIsBuiltIn: keyboardIsBuiltIn
        )
    }

    /// Evaluates `shouldBlockEvent` and increments `blockedEventCount` when the event is blocked.
    @discardableResult
    public mutating func handleEvent(
        kind: KeyboardLockEventKind,
        keyboardIsBuiltIn: Bool?,
        scope: KeyboardLockScope = .allKeyboards
    ) -> Bool {
        let blocked = shouldBlockEvent(
            kind: kind,
            keyboardIsBuiltIn: keyboardIsBuiltIn,
            scope: scope
        )
        if blocked {
            recordBlockedEvent()
        }
        return blocked
    }

    /// Stateless blocking rule evaluated when a lock session is active.
    public static func shouldBlockEventWhenLocked(
        kind: KeyboardLockEventKind,
        scope: KeyboardLockScope,
        keyboardIsBuiltIn: Bool?
    ) -> Bool {
        switch kind {
        case .mouseOrOther:
            return false
        case .keyDown, .keyUp, .flagsChanged, .systemDefined:
            switch scope {
            case .allKeyboards:
                return true
            case .builtInOnly:
                return keyboardIsBuiltIn == true
            }
        }
    }

    /// Returns `true` when a key-down matches the configured global toggle hotkey (requiring primary modifiers).
    public static func matchesToggleHotkey(
        keyCode: UInt32,
        modifiers: GlobalHotkey.Modifiers,
        configuredHotkey: GlobalHotkey?
    ) -> Bool {
        guard let configuredHotkey, configuredHotkey.isValidGlobalShortcut else {
            return false
        }
        return configuredHotkey.keyCode == keyCode && configuredHotkey.modifiers == modifiers
    }

    // MARK: - Formatting

    /// Formats a remaining countdown in `m:ss` (or `h:mm:ss` for >= 1 hour), e.g. `"1:45"` or `"0:30"`.
    public static func formatCountdown(seconds: TimeInterval) -> String {
        let totalSeconds = max(0, Int(ceil(seconds)))
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let secs = totalSeconds % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// Compact title shown next to the pinned menu bar icon while locked (`"1:45"` or `"LOCKED"`), or `nil` when unlocked.
    public static func formatMenuBarTitle(state: KeyboardLockState, now: Date) -> String? {
        switch state {
        case .unlocked:
            return nil
        case .locked(_, let autoUnlockAt, _):
            if let autoUnlockAt {
                let remaining = max(0, autoUnlockAt.timeIntervalSince(now))
                return formatCountdown(seconds: remaining)
            }
            return "LOCKED"
        }
    }
}
