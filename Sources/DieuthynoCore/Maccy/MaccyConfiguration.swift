import Foundation

/// Where the shortcut dieuthyno synthesizes to open Maccy's history popup came from.
public enum MaccyShortcutSource: Equatable, Sendable {
    /// The user recorded a manual override in dieuthyno settings.
    case custom
    /// Read from Maccy's own preferences (`KeyboardShortcuts_popup`).
    case detected
    /// Maccy's factory default (`⇧⌘C`), used when nothing else is known.
    case maccyDefault
}

public struct MaccyResolvedShortcut: Equatable, Sendable {
    public let shortcut: GlobalHotkey
    public let source: MaccyShortcutSource

    public init(shortcut: GlobalHotkey, source: MaccyShortcutSource) {
        self.shortcut = shortcut
        self.source = source
    }
}

public struct MaccyConfiguration: Codable, Equatable, Sendable {
    public var isEnabled: Bool

    /// When `true`, clicking the Clipboard tile or its pinned menu bar icon opens Maccy's popup
    /// immediately. Option-click / right-click still opens the dieuthyno controls.
    public var openMaccyOnTileClick: Bool

    /// Launches Maccy in the background first when it is not running.
    public var autoLaunchMaccyIfNotRunning: Bool

    /// Manual override for the shortcut dieuthyno presses to open Maccy, for when Maccy's own
    /// shortcut cannot be read from its (possibly sandboxed) preferences.
    public var customPopupShortcut: GlobalHotkey?

    /// Optional extra global hotkey managed by dieuthyno that opens Maccy's history.
    public var dieuthynoTriggerShortcut: GlobalHotkey?

    public init(
        isEnabled: Bool = true,
        openMaccyOnTileClick: Bool = false,
        autoLaunchMaccyIfNotRunning: Bool = true,
        customPopupShortcut: GlobalHotkey? = nil,
        dieuthynoTriggerShortcut: GlobalHotkey? = nil
    ) {
        self.isEnabled = isEnabled
        self.openMaccyOnTileClick = openMaccyOnTileClick
        self.autoLaunchMaccyIfNotRunning = autoLaunchMaccyIfNotRunning
        self.customPopupShortcut = customPopupShortcut
        self.dieuthynoTriggerShortcut = dieuthynoTriggerShortcut
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case openMaccyOnTileClick
        case autoLaunchMaccyIfNotRunning
        case customPopupShortcut
        case dieuthynoTriggerShortcut
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case orviosTriggerShortcut
    }

    /// Tolerant decoding: any missing key falls back to its default so older or partial
    /// stored configurations never reset the whole utility.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.openMaccyOnTileClick = try container.decodeIfPresent(Bool.self, forKey: .openMaccyOnTileClick) ?? false
        self.autoLaunchMaccyIfNotRunning = try container.decodeIfPresent(Bool.self, forKey: .autoLaunchMaccyIfNotRunning) ?? true
        self.customPopupShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .customPopupShortcut)
        if let trigger = try container.decodeIfPresent(GlobalHotkey.self, forKey: .dieuthynoTriggerShortcut) {
            self.dieuthynoTriggerShortcut = trigger
        } else {
            let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
            self.dieuthynoTriggerShortcut = try legacyContainer.decodeIfPresent(GlobalHotkey.self, forKey: .orviosTriggerShortcut)
        }
    }

    /// Resolves which shortcut dieuthyno should synthesize: custom override, then the shortcut
    /// detected from Maccy's preferences, then Maccy's factory default.
    public func resolvePopupShortcut(detected: GlobalHotkey?) -> MaccyResolvedShortcut {
        if let customPopupShortcut {
            return MaccyResolvedShortcut(shortcut: customPopupShortcut, source: .custom)
        }
        if let detected {
            return MaccyResolvedShortcut(shortcut: detected, source: .detected)
        }
        return MaccyResolvedShortcut(shortcut: MaccyDefaultsParser.defaultPopupShortcut, source: .maccyDefault)
    }

    public func effectivePopupShortcut(detected: GlobalHotkey?) -> GlobalHotkey {
        resolvePopupShortcut(detected: detected).shortcut
    }

    /// `true` when `dieuthynoTriggerShortcut` matches the popup shortcut dieuthyno would synthesize
    /// for Maccy, which would otherwise cause an infinite self-triggering loop.
    public func hasTriggerShortcutConflict(detected: GlobalHotkey?) -> Bool {
        guard let dieuthynoTriggerShortcut else { return false }
        return dieuthynoTriggerShortcut == effectivePopupShortcut(detected: detected)
    }
}
