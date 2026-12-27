import Foundation

public enum MaccyInstallationState: Equatable, Sendable {
    case notInstalled
    case installedStopped
    case running

    public static func resolve(isInstalled: Bool, isRunning: Bool) -> MaccyInstallationState {
        if isRunning { return .running }
        return isInstalled ? .installedStopped : .notInstalled
    }

    public var isInstalled: Bool {
        self != .notInstalled
    }

    public var isRunning: Bool {
        self == .running
    }
}

/// Result of attempting to read Maccy's preferences plist from disk.
public enum MaccyPreferencesAccess: Equatable, Sendable {
    /// Maccy's preferences plist was read and parsed successfully.
    case readable
    /// Maccy's sandbox container plist exists, but macOS denied read access
    /// (`com.apple.macl` / App Data TCC).
    case permissionDenied
    /// No readable Maccy plist was found on disk (fell back to `UserDefaults` / defaults).
    case unavailable
}

/// The subset of Maccy's (`org.p0deje.Maccy`) preferences dieuthyno cares about.
public struct MaccyPreferencesSnapshot: Equatable, Sendable {
    /// Maccy's popup shortcut as stored in its preferences, or `nil` when it was not found
    /// (Maccy then uses its factory default).
    public var popupShortcut: GlobalHotkey?
    /// The popup shortcut was cleared in Maccy, so there is none to press.
    public var isPopupShortcutDisabled: Bool
    public var showInStatusBar: Bool
    public var ignoreEvents: Bool
    public var pasteByDefault: Bool
    public var removeFormattingByDefault: Bool

    public init(
        popupShortcut: GlobalHotkey? = nil,
        showInStatusBar: Bool = true,
        ignoreEvents: Bool = false,
        pasteByDefault: Bool = false,
        removeFormattingByDefault: Bool = false,
        isPopupShortcutDisabled: Bool = false
    ) {
        self.isPopupShortcutDisabled = isPopupShortcutDisabled
        self.popupShortcut = popupShortcut
        self.showInStatusBar = showInStatusBar
        self.ignoreEvents = ignoreEvents
        self.pasteByDefault = pasteByDefault
        self.removeFormattingByDefault = removeFormattingByDefault
    }

    /// Maccy's popup shortcut, falling back to Maccy's factory default.
    public var effectivePopupShortcut: GlobalHotkey {
        popupShortcut ?? MaccyDefaultsParser.defaultPopupShortcut
    }
}

/// Pure parser for Maccy's preference dictionary / plist.
///
/// Maccy persists its global shortcut with Sindre Sorhus' `KeyboardShortcuts` package under
/// `KeyboardShortcuts_popup` as a JSON string such as `{"carbonKeyCode":8,"carbonModifiers":768}`.
public enum MaccyDefaultsParser {
    public static let bundleIdentifier = "org.p0deje.Maccy"

    public static let popupShortcutKey = "KeyboardShortcuts_popup"
    public static let showInStatusBarKey = "showInStatusBar"
    public static let ignoreEventsKey = "ignoreEvents"
    public static let pasteByDefaultKey = "pasteByDefault"
    public static let removeFormattingByDefaultKey = "removeFormattingByDefault"

    /// Maccy's factory default popup shortcut: `⇧⌘C` (virtual key code 8 = C).
    public static let defaultPopupShortcut = GlobalHotkey(keyCode: 8, modifiers: [.shift, .command])

    // Carbon modifier masks (`cmdKey`, `shiftKey`, `optionKey`, `controlKey`).
    private static let carbonCommand = 256
    private static let carbonShift = 512
    private static let carbonOption = 2048
    private static let carbonControl = 4096

    // MARK: - Snapshot parsing

    public static func parse(_ preferences: [String: Any]) -> MaccyPreferencesSnapshot {
        MaccyPreferencesSnapshot(
            popupShortcut: parseShortcut(from: preferences[popupShortcutKey]),
            showInStatusBar: boolValue(preferences[showInStatusBarKey]) ?? true,
            ignoreEvents: boolValue(preferences[ignoreEventsKey]) ?? false,
            pasteByDefault: boolValue(preferences[pasteByDefaultKey]) ?? false,
            removeFormattingByDefault: boolValue(preferences[removeFormattingByDefaultKey]) ?? false,
            // KeyboardShortcuts stores `false` for a shortcut the user removed.
            isPopupShortcutDisabled: (preferences[popupShortcutKey] as? Bool) == false
        )
    }

    /// Parses the raw bytes of a `.plist` file (XML or binary). Returns `nil` when the data is
    /// not a property list with a dictionary at its root.
    public static func parse(plistData: Data) -> MaccyPreferencesSnapshot? {
        guard let object = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let dictionary = object as? [String: Any]
        else {
            return nil
        }
        return parse(dictionary)
    }

    /// Returns `true` when `error` (or its underlying error chain) indicates a file-read
    /// permission denial (`CocoaError.fileReadNoPermission` or POSIX `EPERM` / `EACCES`),
    /// such as macOS App Data TCC blocking access to another app's sandbox container.
    public static func isPermissionDeniedError(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        for _ in 0..<8 {
            guard let nsError = current else { return false }
            if nsError.domain == NSCocoaErrorDomain,
               nsError.code == CocoaError.fileReadNoPermission.rawValue {
                return true
            }
            if nsError.domain == NSPOSIXErrorDomain,
               nsError.code == Int(POSIXErrorCode.EPERM.rawValue)
                || nsError.code == Int(POSIXErrorCode.EACCES.rawValue) {
                return true
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    // MARK: - Shortcut parsing

    /// Accepts the JSON string (or its UTF-8 `Data`, or an already-decoded dictionary) Maccy stores.
    public static func parseShortcut(from value: Any?) -> GlobalHotkey? {
        switch value {
        case let string as String:
            return parseShortcut(json: string)
        case let data as Data:
            return parseShortcut(jsonData: data)
        case let dictionary as [String: Any]:
            return hotkey(from: dictionary)
        default:
            return nil
        }
    }

    public static func parseShortcut(json: String) -> GlobalHotkey? {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }
        return parseShortcut(jsonData: data)
    }

    public static func parseShortcut(jsonData: Data) -> GlobalHotkey? {
        guard let object = try? JSONSerialization.jsonObject(with: jsonData, options: []),
              let dictionary = object as? [String: Any]
        else {
            return nil
        }
        return hotkey(from: dictionary)
    }

    /// Converts Carbon key code / modifier mask values into a `GlobalHotkey`.
    /// Modifier bits other than Command, Shift, Option, and Control (Caps Lock, Fn, …) are ignored.
    public static func hotkey(carbonKeyCode: Int, carbonModifiers: Int) -> GlobalHotkey? {
        guard carbonKeyCode >= 0, carbonKeyCode <= Int(UInt16.max), carbonModifiers >= 0 else {
            return nil
        }

        var modifiers: GlobalHotkey.Modifiers = []
        if carbonModifiers & carbonCommand != 0 { modifiers.insert(.command) }
        if carbonModifiers & carbonShift != 0 { modifiers.insert(.shift) }
        if carbonModifiers & carbonOption != 0 { modifiers.insert(.option) }
        if carbonModifiers & carbonControl != 0 { modifiers.insert(.control) }
        let hotkey = GlobalHotkey(keyCode: UInt32(carbonKeyCode), modifiers: modifiers)
        guard hotkey.isValidGlobalShortcut else {
            return nil
        }
        return hotkey
    }

    /// Inverse of the modifier conversion, mainly useful for diagnostics and tests.
    public static func carbonModifierMask(for modifiers: GlobalHotkey.Modifiers) -> Int {
        var mask = 0
        if modifiers.contains(.command) { mask |= carbonCommand }
        if modifiers.contains(.shift) { mask |= carbonShift }
        if modifiers.contains(.option) { mask |= carbonOption }
        if modifiers.contains(.control) { mask |= carbonControl }
        return mask
    }

    // MARK: - Helpers

    private static func hotkey(from dictionary: [String: Any]) -> GlobalHotkey? {
        guard let keyCode = intValue(dictionary["carbonKeyCode"]),
              let modifiers = intValue(dictionary["carbonModifiers"])
        else {
            return nil
        }
        return hotkey(carbonKeyCode: keyCode, carbonModifiers: modifiers)
    }

    private static func intValue(_ value: Any?) -> Int? {
        switch value {
        case let int as Int:
            return int
        case let number as NSNumber:
            return number.intValue
        case let double as Double:
            return Int(exactly: double)
        default:
            return nil
        }
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        switch value {
        case let bool as Bool:
            return bool
        case let int as Int:
            return int != 0
        case let number as NSNumber:
            return number.boolValue
        case let string as String:
            switch string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "1", "true", "yes":
                return true
            case "0", "false", "no":
                return false
            default:
                return nil
            }
        default:
            return nil
        }
    }
}
