import AppKit
import CoreGraphics
import Foundation
import DieuthynoCore

/// `EventTapHub`-backed handler that blocks keyboard and system media key events (`keyDown`, `keyUp`,
/// `flagsChanged`, and `NX_SYSDEFINED` aux control keys) while leaving mouse, trackpad, and pointer
/// events completely untouched (it never registers on the pointer channel).
///
/// The handler is only registered during an active lock session and is unconditionally unregistered
/// on unlock or shutdown, ensuring zero idle overhead. It is registered right after `HyperKeyEventTap`
/// (priority `10`) so F18 → Hyper modifier injection happens before the unlock shortcut is evaluated,
/// and ahead of every other keyboard utility so a locked keyboard cannot reach them.
@MainActor
public final class KeyboardLockEventTap {
    /// macOS `NX_SYSDEFINED` raw event type value (`14`).
    public nonisolated static let nxSysDefinedRawValue: UInt32 = 14
    /// `NSEvent.EventSubtype` raw value for `NX_SUBTYPE_AUX_CONTROL_BUTTONS` (volume/brightness/media keys).
    private nonisolated static let auxControlButtonsSubtype: Int16 = 8

    /// Stable `EventTapHub` registration identifier (unique per instance).
    private nonisolated let hubID = "keyboardLock.\(UUID().uuidString)"

    private var isLocked: Bool = false
    private var scope: KeyboardLockScope = .allKeyboards
    private var hardwareSnapshot = KeyboardHardwareSnapshot(
        hasBuiltInKeyboard: true,
        hasExternalKeyboard: false
    )
    private var toggleHotkey: GlobalHotkey?
    private var releaseTracker = KeyboardLockInputReleaseTracker()
    private var onBlockedKeystroke: (@MainActor @Sendable () -> Void)?
    private var onToggleHotkeyPressed: (@MainActor @Sendable () -> Void)?
    private var onTapRunningChanged: (@MainActor @Sendable (Bool) -> Void)?

    public private(set) var isRunning: Bool = false {
        didSet {
            guard oldValue != isRunning, let callback = onTapRunningChanged else { return }
            let running = isRunning
            // Deliver asynchronously so callers never re-enter while `start()` / `stop()` are mid-flight.
            Task { @MainActor in
                callback(running)
            }
        }
    }

    public init() {}

    deinit {
        // `EventTapHub` is main-actor isolated; hop with a Sendable copy of the id only.
        let id = hubID
        Task { @MainActor in
            EventTapHub.shared.unregister(channel: .keyboard, id: id)
        }
    }

    public func setCallbacks(
        onBlockedKeystroke: (@MainActor @Sendable () -> Void)?,
        onToggleHotkeyPressed: (@MainActor @Sendable () -> Void)?,
        onTapRunningChanged: (@MainActor @Sendable (Bool) -> Void)?
    ) {
        self.onBlockedKeystroke = onBlockedKeystroke
        self.onToggleHotkeyPressed = onToggleHotkeyPressed
        self.onTapRunningChanged = onTapRunningChanged
    }

    public func configure(
        isLocked: Bool,
        scope: KeyboardLockScope,
        hardwareSnapshot: KeyboardHardwareSnapshot,
        toggleHotkey: GlobalHotkey?,
        lockedViaHotkey: Bool = false
    ) {
        let initialModifiers: KeyboardLockModifierFlags
        var initialHeldKeyCodes: Set<UInt32> = []
        if isLocked {
            let liveFlags = CGEventSource.flagsState(.combinedSessionState)
            initialModifiers = Self.lockModifierFlags(from: liveFlags)
            if let toggleHotkey {
                let hotkeyKeyCode = CGKeyCode(truncatingIfNeeded: toggleHotkey.keyCode)
                if lockedViaHotkey || CGEventSource.keyState(.combinedSessionState, key: hotkeyKeyCode) {
                    initialHeldKeyCodes.insert(toggleHotkey.keyCode)
                }
            }
        } else {
            initialModifiers = []
        }

        self.isLocked = isLocked
        self.scope = scope
        self.hardwareSnapshot = hardwareSnapshot
        self.toggleHotkey = toggleHotkey
        releaseTracker.reset(
            initialModifiers: initialModifiers,
            initialHeldKeyCodes: initialHeldKeyCodes
        )
    }

    public func updateScope(_ scope: KeyboardLockScope, toggleHotkey: GlobalHotkey?) {
        self.scope = scope
        self.toggleHotkey = toggleHotkey
    }

    public func setLocked(_ locked: Bool) {
        isLocked = locked
        if !locked {
            releaseTracker.reset()
        }
    }

    @discardableResult
    public func start() -> Bool {
        if isRunning && EventTapHub.shared.isChannelRunning(.keyboard) {
            return true
        }

        let mask: CGEventMask =
            (CGEventMask(1) << UInt64(CGEventType.keyDown.rawValue)) |
            (CGEventMask(1) << UInt64(CGEventType.keyUp.rawValue)) |
            (CGEventMask(1) << UInt64(CGEventType.flagsChanged.rawValue)) |
            (CGEventMask(1) << UInt64(Self.nxSysDefinedRawValue))

        let running = EventTapHub.shared.register(
            channel: .keyboard,
            id: hubID,
            priority: 20,
            eventMask: mask,
            passesSyntheticEvents: false,
            onTapRunningChanged: { [weak self] running in
                self?.hubTapRunningChanged(running)
            },
            onTapDisabled: { [weak self] in
                self?.resyncReleaseTracker()
            },
            handler: { [weak self] type, event in
                self?.handleEvent(type: type, event: event) ?? .passThrough
            }
        )

        guard running else {
            EventTapHub.shared.unregister(channel: .keyboard, id: hubID)
            isRunning = false
            return false
        }

        isRunning = true
        return true
    }

    public func stop() {
        isLocked = false
        releaseTracker.reset()
        EventTapHub.shared.unregister(channel: .keyboard, id: hubID)
        isRunning = false
    }

    /// Called by `EventTapHub` when the shared keyboard tap is created, lost, or recovered.
    private func hubTapRunningChanged(_ running: Bool) {
        if running {
            // Modifiers may have changed while the tap was down; resync the release tracker.
            if isLocked {
                resyncReleaseTracker()
            }
            isRunning = true
            return
        }
        guard isRunning else { return }
        isRunning = false
    }

    /// Resyncs the release tracker with the live modifier state after events may have been missed
    /// (tap recovered or disabled by the system).
    private func resyncReleaseTracker() {
        if isLocked {
            let liveModifiers = Self.lockModifierFlags(from: CGEventSource.flagsState(.combinedSessionState))
            releaseTracker.reset(initialModifiers: liveModifiers)
        } else {
            releaseTracker.reset()
        }
    }

    // MARK: - Event Handling

    private func handleEvent(type: CGEventType, event: CGEvent) -> EventTapHub.Disposition {
        let eventKind = Self.classifyEvent(type: type, event: event)
        guard eventKind != .mouseOrOther else {
            return .passThrough
        }

        guard isLocked else {
            return .passThrough
        }

        // Allow keys and modifiers that were already held when locking via the Global Toggle Shortcut
        // to finish releasing cleanly so macOS never ends up with stuck keys or modifiers.
        if type == .keyUp {
            let keyCode = UInt32(clamping: event.getIntegerValueField(.keyboardEventKeycode))
            if releaseTracker.consumePendingKeyUpIfNeeded(keyCode: keyCode) {
                return .passThrough
            }
        }

        var flagsEvaluation: KeyboardLockFlagsEvaluation?
        if type == .flagsChanged {
            let currentMods = Self.lockModifierFlags(from: event.flags)
            let evaluation = releaseTracker.evaluateFlagsChanged(currentModifiers: currentMods)
            if evaluation.shouldPassThroughRelease {
                return .passThrough
            }
            flagsEvaluation = evaluation
        }

        // Allow the user's explicitly configured global toggle shortcut to unlock cleanly
        // without ever leaking the keystroke to the frontmost application.
        if type == .keyDown,
           event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
           let configuredHotkey = toggleHotkey {
            let keyCode = UInt32(clamping: event.getIntegerValueField(.keyboardEventKeycode))
            let modifiers = Self.globalModifiers(from: event.flags)
            if KeyboardLockStateMachine.matchesToggleHotkey(
                keyCode: keyCode,
                modifiers: modifiers,
                configuredHotkey: configuredHotkey
            ) {
                if let onToggle = onToggleHotkeyPressed {
                    Task { @MainActor in
                        onToggle()
                    }
                }
                return .consume
            }
        }

        let keyboardTypeID = event.getIntegerValueField(.keyboardEventKeyboardType)
        let isBuiltIn = hardwareSnapshot.classifyIsBuiltIn(
            keyboardTypeID: keyboardTypeID,
            eventKind: eventKind
        )

        let shouldBlock = KeyboardLockStateMachine.shouldBlockEventWhenLocked(
            kind: eventKind,
            scope: scope,
            keyboardIsBuiltIn: isBuiltIn
        )

        guard shouldBlock else {
            return .passThrough
        }

        let shouldCount: Bool
        if let flagsEvaluation {
            shouldCount = flagsEvaluation.shouldCountAsBlockedPress
        } else {
            shouldCount = Self.shouldCountAsBlockedKeystroke(type: type, event: event)
        }

        if shouldCount, let onBlocked = onBlockedKeystroke {
            Task { @MainActor in
                onBlocked()
            }
        }

        return .consume
    }

    private static func classifyEvent(type: CGEventType, event: CGEvent) -> KeyboardLockEventKind {
        switch type {
        case .keyDown:
            return .keyDown
        case .keyUp:
            return .keyUp
        case .flagsChanged:
            return .flagsChanged
        default:
            if type.rawValue == nxSysDefinedRawValue {
                // Only intercept aux control button events (volume, brightness, playback, backlight, eject),
                // leaving mouse aux buttons (subtype 7) and internal WindowServer system events untouched.
                if let nsEvent = NSEvent(cgEvent: event),
                   nsEvent.subtype.rawValue == auxControlButtonsSubtype {
                    return .systemDefined
                }
            }
            return .mouseOrOther
        }
    }

    private static func shouldCountAsBlockedKeystroke(type: CGEventType, event: CGEvent) -> Bool {
        switch type {
        case .keyDown:
            return event.getIntegerValueField(.keyboardEventAutorepeat) == 0
        case .keyUp:
            return false
        case .flagsChanged:
            return false
        default:
            if type.rawValue == nxSysDefinedRawValue,
               let nsEvent = NSEvent(cgEvent: event),
               nsEvent.subtype.rawValue == auxControlButtonsSubtype {
                let data1 = nsEvent.data1
                let keyFlags = data1 & 0x0000FFFF
                let keyState = (keyFlags & 0xFF00) >> 8
                return keyState == 0x0A
            }
            return false
        }
    }

    private static func lockModifierFlags(from flags: CGEventFlags) -> KeyboardLockModifierFlags {
        var result: KeyboardLockModifierFlags = []
        if flags.contains(.maskAlphaShift)  { result.insert(.capsLock) }
        if flags.contains(.maskShift)       { result.insert(.shift) }
        if flags.contains(.maskControl)     { result.insert(.control) }
        if flags.contains(.maskAlternate)   { result.insert(.option) }
        if flags.contains(.maskCommand)     { result.insert(.command) }
        if flags.contains(.maskSecondaryFn) { result.insert(.fn) }
        return result
    }

    private static func globalModifiers(from flags: CGEventFlags) -> GlobalHotkey.Modifiers {
        var result: GlobalHotkey.Modifiers = []
        if flags.contains(.maskCommand)   { result.insert(.command) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskControl)   { result.insert(.control) }
        if flags.contains(.maskShift)     { result.insert(.shift) }
        return result
    }
}
