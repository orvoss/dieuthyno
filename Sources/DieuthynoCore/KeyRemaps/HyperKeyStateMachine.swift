import Foundation

/// Phase of the dual-role Caps Lock → Hyper Key (`⌃⌥⇧⌘`) / Tap-for-Escape state machine.
public enum HyperKeyPhase: Equatable, Sendable {
    case idle
    case holding(downTimestamp: TimeInterval, usedAsModifier: Bool)
}

/// Decision produced by `HyperKeyStateMachine` for an incoming `keyDown` event.
public enum HyperKeyKeyDownAction: Equatable, Sendable {
    /// Pass the event through unmodified.
    case passThrough
    /// Swallow the raw trigger key (`F18`) event.
    case suppressTrigger
    /// Inject Hyper modifiers (`⌃⌥⇧⌘`) onto the chorded key event.
    case injectHyperModifiers
}

/// Decision produced by `HyperKeyStateMachine` for an incoming `keyUp` event.
public enum HyperKeyKeyUpAction: Equatable, Sendable {
    /// Pass the event through unmodified.
    case passThrough
    /// Inject Hyper modifiers (`⌃⌥⇧⌘`) onto the released chorded key event.
    case injectHyperModifiers
    /// Swallow the raw trigger key (`F18`) release without emitting Escape.
    case suppressTrigger
    /// Swallow the raw trigger key (`F18`) release and emit a synthetic Escape keystroke.
    case suppressTriggerAndEmitEscape
}

/// Pure, deterministic dual-role state machine for Caps Lock mapped to `F18`:
/// - Holding Caps Lock and pressing another key injects Hyper (`⌃⌥⇧⌘`) modifiers.
/// - Quickly tapping Caps Lock alone (within `tapThresholdMs`) emits Escape when `tapForEscapeEnabled` is on.
/// - Slow holds without a chorded key, or taps with `tapForEscapeEnabled` off, suppress cleanly without emitting Escape.
public struct HyperKeyStateMachine: Equatable, Sendable {
    public let triggerKeyCode: UInt16
    public private(set) var phase: HyperKeyPhase = .idle

    public init(triggerKeyCode: UInt16 = HIDKeyMappingCompiler.hyperTriggerCGKeyCode) {
        self.triggerKeyCode = triggerKeyCode
    }

    public var isHoldingHyper: Bool {
        if case .holding = phase {
            return true
        }
        return false
    }

    public mutating func handleKeyDown(
        keyCode: UInt16,
        isRepeat: Bool,
        timestamp: TimeInterval
    ) -> HyperKeyKeyDownAction {
        if keyCode == triggerKeyCode {
            switch phase {
            case .idle:
                phase = .holding(downTimestamp: timestamp, usedAsModifier: false)
            case .holding(let downTimestamp, let usedAsModifier):
                if isRepeat {
                    phase = .holding(downTimestamp: downTimestamp, usedAsModifier: usedAsModifier)
                } else {
                    // Recover cleanly if a previous trigger keyUp was dropped.
                    phase = .holding(downTimestamp: timestamp, usedAsModifier: false)
                }
            }
            return .suppressTrigger
        }

        switch phase {
        case .idle:
            return .passThrough
        case .holding(let downTimestamp, _):
            phase = .holding(downTimestamp: downTimestamp, usedAsModifier: true)
            return .injectHyperModifiers
        }
    }

    public mutating func handleKeyUp(
        keyCode: UInt16,
        timestamp: TimeInterval,
        tapForEscapeEnabled: Bool,
        tapThresholdMs: Int
    ) -> HyperKeyKeyUpAction {
        if keyCode == triggerKeyCode {
            switch phase {
            case .idle:
                return .suppressTrigger
            case .holding(let downTimestamp, let usedAsModifier):
                phase = .idle
                let elapsedMs = max(0.0, (timestamp - downTimestamp) * 1000.0)
                let thresholdMs = Double(max(0, tapThresholdMs))
                if !usedAsModifier && tapForEscapeEnabled && elapsedMs <= thresholdMs {
                    return .suppressTriggerAndEmitEscape
                }
                return .suppressTrigger
            }
        }

        switch phase {
        case .idle:
            return .passThrough
        case .holding:
            return .injectHyperModifiers
        }
    }

    /// Marks the active hold as having been used as a modifier (e.g. if paired with a non-key chord).
    public mutating func markUsedAsModifier() {
        if case .holding(let downTimestamp, _) = phase {
            phase = .holding(downTimestamp: downTimestamp, usedAsModifier: true)
        }
    }

    /// Resets the state machine back to `.idle` so modifiers can never become stuck.
    public mutating func reset() {
        phase = .idle
    }
}
