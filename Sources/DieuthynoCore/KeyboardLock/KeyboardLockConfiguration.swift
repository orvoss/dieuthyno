import Foundation

/// Determines which connected keyboards have their input blocked while Keyboard Clean Lock is active.
public enum KeyboardLockScope: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case allKeyboards
    case builtInOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .allKeyboards:
            return "All Keyboards"
        case .builtInOnly:
            return "Built-In Keyboard Only"
        }
    }

    public var shortName: String {
        switch self {
        case .allKeyboards:
            return "All"
        case .builtInOnly:
            return "Built-In"
        }
    }

    public var description: String {
        switch self {
        case .allKeyboards:
            return "Blocks keystrokes and media keys from every built-in and external keyboard."
        case .builtInOnly:
            return "Blocks the MacBook's built-in keyboard while leaving external USB or Bluetooth keyboards usable."
        }
    }
}

/// Persisted user configuration for the Keyboard Clean Lock utility.
public struct KeyboardLockConfiguration: Equatable, Codable, Sendable {
    public static let minAutoUnlockSeconds: Int = 0
    public static let maxAutoUnlockSeconds: Int = 3_600
    public static let defaultAutoUnlockSeconds: Int = 120

    /// Built-in auto-unlock countdown presets in seconds (`0` disables the timer).
    public static let autoUnlockPresets: [Int] = [0, 30, 60, 120, 300, 600]

    public var isEnabled: Bool
    public var lockScope: KeyboardLockScope
    public var autoUnlockSeconds: Int {
        didSet {
            let clamped = Self.clampAutoUnlockSeconds(autoUnlockSeconds)
            if autoUnlockSeconds != clamped {
                autoUnlockSeconds = clamped
            }
        }
    }
    public var showFloatingHUD: Bool
    public var showHardwareKeyNote: Bool
    public var showBlockedKeyCount: Bool
    public var toggleHotkey: GlobalHotkey?

    public init(
        isEnabled: Bool = true,
        lockScope: KeyboardLockScope = .allKeyboards,
        autoUnlockSeconds: Int = KeyboardLockConfiguration.defaultAutoUnlockSeconds,
        showFloatingHUD: Bool = true,
        showHardwareKeyNote: Bool = true,
        showBlockedKeyCount: Bool = true,
        toggleHotkey: GlobalHotkey? = nil
    ) {
        self.isEnabled = isEnabled
        self.lockScope = lockScope
        self.autoUnlockSeconds = Self.clampAutoUnlockSeconds(autoUnlockSeconds)
        self.showFloatingHUD = showFloatingHUD
        self.showHardwareKeyNote = showHardwareKeyNote
        self.showBlockedKeyCount = showBlockedKeyCount
        self.toggleHotkey = toggleHotkey
    }

    public static func clampAutoUnlockSeconds(_ seconds: Int) -> Int {
        min(max(seconds, minAutoUnlockSeconds), maxAutoUnlockSeconds)
    }

    /// Compact label for segmented buttons and status lines (e.g. `"Off"`, `"30s"`, `"1m"`, `"2m"`).
    public static func formatAutoUnlockPreset(_ seconds: Int) -> String {
        let clamped = clampAutoUnlockSeconds(seconds)
        if clamped == 0 {
            return "Off"
        }
        if clamped % 60 == 0 {
            return "\(clamped / 60)m"
        }
        if clamped > 60 {
            return "\(clamped / 60)m \(clamped % 60)s"
        }
        return "\(clamped)s"
    }

    /// Descriptive label for settings pickers (e.g. `"Off (Manual Unlock)"`, `"30 Seconds"`, `"2 Minutes"`).
    public static func formatAutoUnlockLongLabel(_ seconds: Int) -> String {
        let clamped = clampAutoUnlockSeconds(seconds)
        if clamped == 0 {
            return "Off (Manual Unlock)"
        }
        if clamped == 60 {
            return "1 Minute"
        }
        if clamped % 60 == 0 {
            return "\(clamped / 60) Minutes"
        }
        if clamped > 60 {
            let mins = clamped / 60
            let secs = clamped % 60
            return "\(mins)m \(secs)s"
        }
        return "\(clamped) Seconds"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.lockScope = try container.decodeIfPresent(KeyboardLockScope.self, forKey: .lockScope) ?? .allKeyboards
        let rawSeconds = try container.decodeIfPresent(Int.self, forKey: .autoUnlockSeconds)
            ?? Self.defaultAutoUnlockSeconds
        self.autoUnlockSeconds = Self.clampAutoUnlockSeconds(rawSeconds)
        self.showFloatingHUD = try container.decodeIfPresent(Bool.self, forKey: .showFloatingHUD) ?? true
        self.showHardwareKeyNote = try container.decodeIfPresent(Bool.self, forKey: .showHardwareKeyNote) ?? true
        self.showBlockedKeyCount = try container.decodeIfPresent(Bool.self, forKey: .showBlockedKeyCount) ?? true
        self.toggleHotkey = try container.decodeIfPresent(GlobalHotkey.self, forKey: .toggleHotkey)
    }
}
