import Foundation

public extension Notification.Name {
    /// Posted when global shortcut recording suspension begins or ends. The `userInfo` carries
    /// `DieuthynoShortcutNotificationKey.isSuspended` (`Bool`). Lets modules that cannot depend on
    /// each other (Dieuthyno, DieuthynoNotch) pause their global hotkeys while the user records a shortcut.
    static let dieuthynoShortcutRecordingSuspensionDidChange = Notification.Name(
        "com.orvoss.dieuthyno.shortcutRecordingSuspensionDidChange"
    )
}

public enum DieuthynoShortcutNotificationKey {
    public static let isSuspended = "isSuspended"
}

/// Platform-independent representation of a macOS global keyboard shortcut.
public struct GlobalHotkey: Equatable, Hashable, Codable, Sendable {
    public struct Modifiers: OptionSet, Hashable, Codable, Sendable {
        public let rawValue: UInt32

        public init(rawValue: UInt32) {
            self.rawValue = rawValue
        }

        public static let command = Modifiers(rawValue: 1 << 0)
        public static let option  = Modifiers(rawValue: 1 << 1)
        public static let control = Modifiers(rawValue: 1 << 2)
        public static let shift   = Modifiers(rawValue: 1 << 3)
    }

    /// Virtual key code (Carbon / NSEvent `keyCode`).
    public let keyCode: UInt32
    public let modifiers: Modifiers

    public init(keyCode: UInt32, modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// A valid global shortcut requires at least one primary modifier (Command, Option, or Control).
    public var isValidGlobalShortcut: Bool {
        !modifiers.intersection([.command, .option, .control]).isEmpty
    }

    /// A valid mouse-action keyboard shortcut allows any modifier combination (including Shift)
    /// or standalone function/navigation keys.
    public var isValidActionShortcut: Bool {
        if !modifiers.isEmpty {
            return true
        }
        switch keyCode {
        case 36, 48, 49, 51, 53, 96, 97, 98, 99, 100, 101, 103, 109, 111, 118, 120, 122, 123, 124, 125, 126:
            return true
        default:
            return false
        }
    }

    /// Human-readable macOS shortcut label (e.g. `⌃⌥F`).
    public var displayString: String {
        var parts = ""
        if modifiers.contains(.control) { parts += "⌃" }
        if modifiers.contains(.option)  { parts += "⌥" }
        if modifiers.contains(.shift)   { parts += "⇧" }
        if modifiers.contains(.command) { parts += "⌘" }
        parts += Self.keyLabel(for: keyCode)
        return parts
    }

    public static func keyLabel(for keyCode: UInt32) -> String {
        switch keyCode {
        case 0: return "A"
        case 1: return "S"
        case 2: return "D"
        case 3: return "F"
        case 4: return "H"
        case 5: return "G"
        case 6: return "Z"
        case 7: return "X"
        case 8: return "C"
        case 9: return "V"
        case 11: return "B"
        case 12: return "Q"
        case 13: return "W"
        case 14: return "E"
        case 15: return "R"
        case 16: return "Y"
        case 17: return "T"
        case 18: return "1"
        case 19: return "2"
        case 20: return "3"
        case 21: return "4"
        case 22: return "6"
        case 23: return "5"
        case 24: return "="
        case 25: return "9"
        case 26: return "7"
        case 27: return "-"
        case 28: return "8"
        case 29: return "0"
        case 30: return "]"
        case 31: return "O"
        case 32: return "U"
        case 33: return "["
        case 34: return "I"
        case 35: return "P"
        case 36: return "↩"
        case 37: return "L"
        case 38: return "J"
        case 39: return "'"
        case 40: return "K"
        case 41: return ";"
        case 42: return "\\"
        case 43: return ","
        case 44: return "/"
        case 45: return "N"
        case 46: return "M"
        case 47: return "."
        case 48: return "⇥"
        case 49: return "Space"
        case 50: return "`"
        case 51: return "⌫"
        case 53: return "⎋"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 99: return "F3"
        case 100: return "F8"
        case 101: return "F9"
        case 103: return "F11"
        case 109: return "F10"
        case 111: return "F12"
        case 118: return "F4"
        case 120: return "F2"
        case 122: return "F1"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        default: return "Key(\(keyCode))"
        }
    }
}
