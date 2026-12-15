import CoreGraphics
import Foundation
import DieuthynoCore

/// `EventTapHub`-backed handler implementing the dual-role Hyper Key (`⌃⌥⇧⌘`) / Tap-for-Escape layer.
///
/// Caps Lock is remapped at the hardware HID layer to `F18` (`0x70000006D`, virtual keyCode `79`)
/// so macOS never toggles the Caps Lock LED. This handler intercepts `F18`, injects Hyper modifiers
/// onto chorded keystrokes, and emits a tagged synthetic Escape on quick tap when enabled.
///
/// Registered at the earliest keyboard priority so Hyper modifiers are already applied to the shared
/// `CGEvent` before Keyboard Lock evaluates its unlock shortcut and before Window Switcher /
/// Hold-⌘Q inspect the event. Synthetic events (the tagged Escape) are never routed back in.
@MainActor
public final class HyperKeyEventTap {
    private static let hyperModifierFlags: CGEventFlags = [
        .maskControl,
        .maskAlternate,
        .maskShift,
        .maskCommand
    ]

    private static let escapePreservedModifierMask: CGEventFlags = [
        .maskControl,
        .maskAlternate,
        .maskShift,
        .maskCommand,
        .maskSecondaryFn
    ]

    public var onTapRunningChanged: ((Bool) -> Void)?

    public private(set) var isRunning: Bool = false {
        didSet {
            if oldValue != isRunning {
                onTapRunningChanged?(isRunning)
            }
        }
    }

    /// Stable `EventTapHub` registration identifier (unique per instance).
    private nonisolated let hubID = "hyperKey.\(UUID().uuidString)"

    private var isActive: Bool = false
    private var tapForEscapeEnabled: Bool
    private var tapThresholdMs: Int
    private var stateMachine = HyperKeyStateMachine(
        triggerKeyCode: HIDKeyMappingCompiler.hyperTriggerCGKeyCode
    )

    public init(
        tapForEscapeEnabled: Bool = true,
        tapThresholdMs: Int = KeyRemapsConfiguration.defaultHyperTapThresholdMs
    ) {
        self.tapForEscapeEnabled = tapForEscapeEnabled
        self.tapThresholdMs = tapThresholdMs
    }

    deinit {
        // `EventTapHub` is main-actor isolated; hop with a Sendable copy of the id only.
        let id = hubID
        Task { @MainActor in
            EventTapHub.shared.unregister(channel: .keyboard, id: id)
        }
    }

    public func updateSettings(
        isActive: Bool,
        tapForEscapeEnabled: Bool,
        tapThresholdMs: Int
    ) {
        self.isActive = isActive
        self.tapForEscapeEnabled = tapForEscapeEnabled
        self.tapThresholdMs = tapThresholdMs
        if !isActive {
            stateMachine.reset()
        }
    }

    /// Resets any in-flight Hyper Key hold state cleanly (e.g. when Keyboard Clean Lock engages or disengages).
    public func resetState() {
        stateMachine.reset()
    }

    /// Verifies the shared keyboard tap is still delivering events; asks `EventTapHub` to rebuild it
    /// once if it is not, and stops cleanly if that fails.
    @discardableResult
    public func verifyTapHealth() -> Bool {
        guard isRunning else {
            return false
        }

        if EventTapHub.shared.isChannelRunning(.keyboard) {
            return true
        }

        stateMachine.reset()
        if register() {
            return true
        }

        stop()
        return false
    }

    @discardableResult
    public func start() -> Bool {
        if isRunning {
            if verifyTapHealth() {
                return true
            }
        }

        stateMachine.reset()
        guard register() else {
            EventTapHub.shared.unregister(channel: .keyboard, id: hubID)
            isRunning = false
            return false
        }

        isRunning = true
        return true
    }

    public func stop() {
        isActive = false
        stateMachine.reset()
        EventTapHub.shared.unregister(channel: .keyboard, id: hubID)
        isRunning = false
    }

    // MARK: - Hub Registration

    /// (Re-)registers on the shared keyboard channel. Returns `true` if the underlying tap is live.
    private func register() -> Bool {
        let mask: CGEventMask =
            (CGEventMask(1) << UInt64(CGEventType.keyDown.rawValue)) |
            (CGEventMask(1) << UInt64(CGEventType.keyUp.rawValue))

        return EventTapHub.shared.register(
            channel: .keyboard,
            id: hubID,
            priority: 10,
            eventMask: mask,
            passesSyntheticEvents: false,
            onTapRunningChanged: { [weak self] running in
                self?.hubTapRunningChanged(running)
            },
            onTapDisabled: { [weak self] in
                self?.resetState()
            },
            handler: { [weak self] type, event in
                self?.handleEvent(type: type, event: event) ?? .passThrough
            }
        )
    }

    /// Called by `EventTapHub` when the shared keyboard tap is created, lost, or recovered.
    private func hubTapRunningChanged(_ running: Bool) {
        if running {
            isRunning = true
            return
        }
        guard isRunning else { return }
        stateMachine.reset()
        isRunning = false
    }

    // MARK: - Event Handling

    private func handleEvent(type: CGEventType, event: CGEvent) -> EventTapHub.Disposition {
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let timestamp = ProcessInfo.processInfo.systemUptime

        switch type {
        case .keyDown:
            guard isActive else {
                stateMachine.reset()
                return .passThrough
            }
            let action = stateMachine.handleKeyDown(
                keyCode: keyCode,
                isRepeat: isRepeat,
                timestamp: timestamp
            )

            switch action {
            case .passThrough:
                return .passThrough
            case .suppressTrigger:
                return .consume
            case .injectHyperModifiers:
                // Mutate in place so later keyboard handlers observe the Hyper modifiers.
                event.flags = event.flags.union(Self.hyperModifierFlags)
                return .passThrough
            }

        case .keyUp:
            guard isActive else {
                stateMachine.reset()
                return .passThrough
            }
            let action = stateMachine.handleKeyUp(
                keyCode: keyCode,
                timestamp: timestamp,
                tapForEscapeEnabled: tapForEscapeEnabled,
                tapThresholdMs: tapThresholdMs
            )

            switch action {
            case .passThrough:
                return .passThrough
            case .injectHyperModifiers:
                event.flags = event.flags.union(Self.hyperModifierFlags)
                return .passThrough
            case .suppressTrigger:
                return .consume
            case .suppressTriggerAndEmitEscape:
                let preservedFlags = event.flags.intersection(Self.escapePreservedModifierMask)
                Self.postSyntheticEscape(flags: preservedFlags)
                return .consume
            }

        default:
            return .passThrough
        }
    }

    private static func postSyntheticEscape(flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        let escapeKey = CGKeyCode(HIDKeyMappingCompiler.escapeCGKeyCode)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: escapeKey, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: escapeKey, keyDown: false)
        else {
            return
        }

        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)
        keyUp.setIntegerValueField(.eventSourceUserData, value: DieuthynoSyntheticEvent.tag)

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}
