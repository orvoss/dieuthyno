import Foundation

/// Extra mouse buttons intercepted by Mouse Fix (`CGEventField.mouseEventButtonNumber` values).
///
/// Standard macOS button numbers:
/// - `0` = Left (primary — never intercepted by Mouse Fix button bindings)
/// - `1` = Right (secondary — never intercepted by Mouse Fix button bindings)
/// - `2` = Middle / Wheel Click (Button 3)
/// - `3` = Side Back (Button 4)
/// - `4` = Side Forward (Button 5)
/// - `5` = Extra Button 6
/// - `6` = Extra Button 7
public enum MouseButton: Int, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case middle = 2
    case button4 = 3
    case button5 = 4
    case button6 = 5
    case button7 = 6

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .middle:
            return "Middle Button (Button 3)"
        case .button4:
            return "Side Back (Button 4)"
        case .button5:
            return "Side Forward (Button 5)"
        case .button6:
            return "Extra Button 6"
        case .button7:
            return "Extra Button 7"
        }
    }

    public var shortTitle: String {
        switch self {
        case .middle:
            return "Middle"
        case .button4:
            return "Button 4"
        case .button5:
            return "Button 5"
        case .button6:
            return "Button 6"
        case .button7:
            return "Button 7"
        }
    }
}

/// Cardinal drag direction for Click & Drag gestures.
public enum MouseDragDirection: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case up
    case down
    case left
    case right

    public var id: String { rawValue }

    public var trigger: MouseButtonTrigger {
        switch self {
        case .up: return .dragUp
        case .down: return .dragDown
        case .left: return .dragLeft
        case .right: return .dragRight
        }
    }
}

/// Gesture or click trigger associated with a `MouseButton`.
public enum MouseButtonTrigger: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case click
    case doubleClick
    case hold
    case dragUp
    case dragDown
    case dragLeft
    case dragRight

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .click:
            return "Click"
        case .doubleClick:
            return "Double Click"
        case .hold:
            return "Click & Hold"
        case .dragUp:
            return "Click & Drag Up"
        case .dragDown:
            return "Click & Drag Down"
        case .dragLeft:
            return "Click & Drag Left"
        case .dragRight:
            return "Click & Drag Right"
        }
    }

    public var isDragTrigger: Bool {
        switch self {
        case .dragUp, .dragDown, .dragLeft, .dragRight:
            return true
        case .click, .doubleClick, .hold:
            return false
        }
    }
}

/// High-level macOS action executed when a mouse trigger fires.
public enum MouseAction: Equatable, Hashable, Codable, Sendable {
    case none
    case middleClick
    case primaryClick
    case secondaryClick
    case navigateBack
    case navigateForward
    case missionControl
    case appExpose
    case showDesktop
    case launchpad
    case spaceLeft
    case spaceRight
    case smartZoom
    case lookUp
    case keyboardShortcut(GlobalHotkey)

    /// Built-in preset actions (excluding `.keyboardShortcut`, which carries custom payload).
    public static let builtInPresets: [MouseAction] = [
        .missionControl,
        .appExpose,
        .showDesktop,
        .launchpad,
        .spaceLeft,
        .spaceRight,
        .navigateBack,
        .navigateForward,
        .smartZoom,
        .lookUp,
        .middleClick,
        .primaryClick,
        .secondaryClick,
        .none
    ]

    public var title: String {
        switch self {
        case .none:
            return "Do Nothing"
        case .middleClick:
            return "Middle Click"
        case .primaryClick:
            return "Left Click"
        case .secondaryClick:
            return "Right Click"
        case .navigateBack:
            return "Navigate Back"
        case .navigateForward:
            return "Navigate Forward"
        case .missionControl:
            return "Mission Control"
        case .appExpose:
            return "App Exposé"
        case .showDesktop:
            return "Show Desktop"
        case .launchpad:
            return "Launchpad"
        case .spaceLeft:
            return "Move Left a Space"
        case .spaceRight:
            return "Move Right a Space"
        case .smartZoom:
            return "Smart Zoom"
        case .lookUp:
            return "Look Up"
        case .keyboardShortcut(let shortcut):
            return "Shortcut (\(shortcut.displayString))"
        }
    }

    public var isKeyboardShortcut: Bool {
        if case .keyboardShortcut = self {
            return true
        }
        return false
    }

    public var shortcutPayload: GlobalHotkey? {
        if case .keyboardShortcut(let shortcut) = self {
            return shortcut
        }
        return nil
    }
}

/// Single user-configurable mapping from `(MouseButton, MouseButtonTrigger)` to a `MouseAction`.
public struct MouseButtonBinding: Identifiable, Equatable, Hashable, Codable, Sendable {
    public let id: UUID
    public var button: MouseButton
    public var trigger: MouseButtonTrigger
    public var action: MouseAction
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        button: MouseButton,
        trigger: MouseButtonTrigger,
        action: MouseAction,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.button = button
        self.trigger = trigger
        self.action = action
        self.isEnabled = isEnabled
    }
}

/// Smooth-scrolling response profile for discrete mouse wheels.
public enum ScrollSmoothnessPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case off
    case regular
    case high
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off:
            return "Off"
        case .regular:
            return "Regular"
        case .high:
            return "High"
        case .custom:
            return "Custom"
        }
    }

    public var description: String {
        switch self {
        case .off:
            return "Standard stepped wheel scrolling (reverse direction and modifiers still apply)."
        case .regular:
            return "Crisp, low-latency smooth scrolling with short momentum."
        case .high:
            return "Silky, trackpad-like scrolling with smooth momentum glide."
        case .custom:
            return "Fine-tune smoothness duration and acceleration manually."
        }
    }
}

/// Action performed when scrolling while holding a keyboard modifier key.
public enum ScrollModifierAction: String, CaseIterable, Codable, Sendable, Identifiable {
    case none
    case horizontalScroll
    case precisionScroll
    case fastScroll
    case zoom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .none:
            return "Default"
        case .horizontalScroll:
            return "Horizontal Scroll"
        case .precisionScroll:
            return "Precision Scroll (Slow)"
        case .fastScroll:
            return "Fast Scroll"
        case .zoom:
            return "Zoom In / Out"
        }
    }
}

/// Pointer tracking & acceleration control mode.
public enum PointerAccelerationMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case systemDefault
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .systemDefault:
            return "macOS Default"
        case .custom:
            return "Custom"
        }
    }

    public var description: String {
        switch self {
        case .systemDefault:
            return "Leaves macOS pointer speed and acceleration settings untouched."
        case .custom:
            return "Applies custom mouse sensitivity and optional linear (zero-acceleration) tracking."
        }
    }
}

/// Active modifier keys reported alongside a mouse or scroll event.
public struct MouseModifierFlags: OptionSet, Equatable, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let shift   = MouseModifierFlags(rawValue: 1 << 0)
    public static let control = MouseModifierFlags(rawValue: 1 << 1)
    public static let option  = MouseModifierFlags(rawValue: 1 << 2)
    public static let command = MouseModifierFlags(rawValue: 1 << 3)
}

/// Lightweight description of a connected external pointing device (read from IORegistry).
public struct ConnectedMouseDevice: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let manufacturer: String?
    public let transport: String?
    public let isBuiltIn: Bool

    public init(
        id: String,
        name: String,
        manufacturer: String? = nil,
        transport: String? = nil,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.manufacturer = manufacturer
        self.transport = transport
        self.isBuiltIn = isBuiltIn
    }

    public var subtitle: String {
        var parts: [String] = []
        if let manufacturer, !manufacturer.isEmpty {
            parts.append(manufacturer)
        }
        if let transport, !transport.isEmpty {
            parts.append(transport)
        }
        return parts.isEmpty ? "External Mouse" : parts.joined(separator: " · ")
    }
}
