import Foundation

/// Persisted user configuration for the Window Switcher utility.
public struct WindowSwitcherConfiguration: Equatable, Codable, Sendable {
    /// Default activation shortcut: Command+Tab (`⌘⇥`), replacing the macOS app switcher while enabled.
    public static let defaultTriggerShortcut = GlobalHotkey(keyCode: 48, modifiers: .command)

    /// Default before `⌘⇥`. Saved configurations always include the shortcut, so an untouched old
    /// default is moved to the new one when decoding data without a `triggerDefaultVersion`.
    private static let legacyDefaultTriggerShortcut = GlobalHotkey(keyCode: 48, modifiers: .option)
    private static let currentTriggerDefaultVersion = 1

    public var isEnabled: Bool
    public var triggerShortcut: GlobalHotkey
    public var filterScope: WindowFilterScope
    public var includeMinimizedWindows: Bool
    public var includeHiddenApps: Bool
    public var showWindowThumbnails: Bool
    public var excludedBundleIdentifiers: [String]

    public init(
        isEnabled: Bool = false,
        triggerShortcut: GlobalHotkey = WindowSwitcherConfiguration.defaultTriggerShortcut,
        filterScope: WindowFilterScope = .allSpaces,
        includeMinimizedWindows: Bool = true,
        includeHiddenApps: Bool = true,
        showWindowThumbnails: Bool = false,
        excludedBundleIdentifiers: [String] = []
    ) {
        self.isEnabled = isEnabled
        self.triggerShortcut = triggerShortcut
        self.filterScope = filterScope
        self.includeMinimizedWindows = includeMinimizedWindows
        self.includeHiddenApps = includeHiddenApps
        self.showWindowThumbnails = showWindowThumbnails
        self.excludedBundleIdentifiers = Self.normalizeBundleIDs(excludedBundleIdentifiers)
    }

    /// Primary hold modifier(s) (Command, Option, Control) from `triggerShortcut`,
    /// falling back to `.shift` when the shortcut only uses Shift.
    public var holdModifiers: GlobalHotkey.Modifiers {
        let primary = triggerShortcut.modifiers.intersection([.command, .option, .control])
        if !primary.isEmpty {
            return primary
        }
        return triggerShortcut.modifiers.intersection([.shift])
    }

    public static func normalizeBundleIDs(_ raw: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for entry in raw {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
            seen.insert(trimmed)
            result.append(trimmed)
        }
        return result
    }

    public func isExcluded(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return false }
        let lowered = bundleIdentifier.lowercased()
        return excludedBundleIdentifiers.contains { $0.lowercased() == lowered }
    }

    public mutating func addExcludedApp(_ bundleIdentifier: String) {
        let normalized = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return }
        if !excludedBundleIdentifiers.contains(where: { $0.lowercased() == normalized }) {
            excludedBundleIdentifiers.append(normalized)
        }
    }

    public mutating func removeExcludedApp(_ bundleIdentifier: String) {
        let normalized = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        excludedBundleIdentifiers.removeAll { $0.lowercased() == normalized }
    }

    public mutating func resetTriggerShortcut() {
        triggerShortcut = Self.defaultTriggerShortcut
    }

    // MARK: - Resilient Codable

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case triggerShortcut
        case triggerDefaultVersion
        case filterScope
        case includeMinimizedWindows
        case includeHiddenApps
        case showWindowThumbnails
        case excludedBundleIdentifiers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        let savedTrigger = try container.decodeIfPresent(GlobalHotkey.self, forKey: .triggerShortcut)
            ?? Self.defaultTriggerShortcut
        let triggerDefaultVersion = try container.decodeIfPresent(Int.self, forKey: .triggerDefaultVersion) ?? 0
        let usesLegacyDefault = triggerDefaultVersion < Self.currentTriggerDefaultVersion
            && savedTrigger == Self.legacyDefaultTriggerShortcut
        self.triggerShortcut = usesLegacyDefault ? Self.defaultTriggerShortcut : savedTrigger
        self.filterScope = try container.decodeIfPresent(WindowFilterScope.self, forKey: .filterScope) ?? .allSpaces
        self.includeMinimizedWindows = try container.decodeIfPresent(Bool.self, forKey: .includeMinimizedWindows) ?? true
        self.includeHiddenApps = try container.decodeIfPresent(Bool.self, forKey: .includeHiddenApps) ?? true
        self.showWindowThumbnails = try container.decodeIfPresent(Bool.self, forKey: .showWindowThumbnails) ?? false
        let rawExcluded = try container.decodeIfPresent([String].self, forKey: .excludedBundleIdentifiers) ?? []
        self.excludedBundleIdentifiers = Self.normalizeBundleIDs(rawExcluded)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(triggerShortcut, forKey: .triggerShortcut)
        try container.encode(Self.currentTriggerDefaultVersion, forKey: .triggerDefaultVersion)
        try container.encode(filterScope, forKey: .filterScope)
        try container.encode(includeMinimizedWindows, forKey: .includeMinimizedWindows)
        try container.encode(includeHiddenApps, forKey: .includeHiddenApps)
        try container.encode(showWindowThumbnails, forKey: .showWindowThumbnails)
        try container.encode(excludedBundleIdentifiers, forKey: .excludedBundleIdentifiers)
    }
}
