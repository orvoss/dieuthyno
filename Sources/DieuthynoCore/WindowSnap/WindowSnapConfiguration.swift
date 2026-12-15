import Foundation

/// Persisted user configuration for Window Snap & Modifier Drag/Resize.
public struct WindowSnapConfiguration: Equatable, Codable, Sendable {
    public static let minGap: Double = 0
    public static let maxGap: Double = 32
    public static let minEdgeThreshold: Double = 6
    public static let maxEdgeThreshold: Double = 40

    public var isEnabled: Bool
    public var shortcuts: [WindowSnapAction: GlobalHotkey]
    public var windowGap: Double {
        didSet {
            let clamped = Self.clampGap(windowGap)
            if windowGap != clamped {
                windowGap = clamped
            }
        }
    }
    public var screenEdgeGap: Double {
        didSet {
            let clamped = Self.clampGap(screenEdgeGap)
            if screenEdgeGap != clamped {
                screenEdgeGap = clamped
            }
        }
    }
    public var dragToEdgeEnabled: Bool
    public var edgeSnapThreshold: Double {
        didSet {
            let clamped = Self.clampEdgeThreshold(edgeSnapThreshold)
            if edgeSnapThreshold != clamped {
                edgeSnapThreshold = clamped
            }
        }
    }
    public var showSnapPreviewOverlay: Bool
    public var modifierMoveEnabled: Bool
    public var modifierResizeEnabled: Bool
    public var dragModifierPreset: WindowDragModifierPreset
    public var resizeTrigger: WindowResizeTrigger
    public var excludedBundleIdentifiers: [String]

    public static func defaultShortcuts() -> [WindowSnapAction: GlobalHotkey] {
        var map: [WindowSnapAction: GlobalHotkey] = [:]
        for action in WindowSnapAction.allCases {
            if let shortcut = action.defaultShortcut {
                map[action] = shortcut
            }
        }
        return map
    }

    public init(
        isEnabled: Bool = false,
        shortcuts: [WindowSnapAction: GlobalHotkey] = WindowSnapConfiguration.defaultShortcuts(),
        windowGap: Double = 0,
        screenEdgeGap: Double = 0,
        dragToEdgeEnabled: Bool = true,
        edgeSnapThreshold: Double = 14,
        showSnapPreviewOverlay: Bool = true,
        modifierMoveEnabled: Bool = true,
        modifierResizeEnabled: Bool = true,
        dragModifierPreset: WindowDragModifierPreset = .controlOption,
        resizeTrigger: WindowResizeTrigger = .both,
        excludedBundleIdentifiers: [String] = []
    ) {
        self.isEnabled = isEnabled
        self.shortcuts = shortcuts
        self.windowGap = Self.clampGap(windowGap)
        self.screenEdgeGap = Self.clampGap(screenEdgeGap)
        self.dragToEdgeEnabled = dragToEdgeEnabled
        self.edgeSnapThreshold = Self.clampEdgeThreshold(edgeSnapThreshold)
        self.showSnapPreviewOverlay = showSnapPreviewOverlay
        self.modifierMoveEnabled = modifierMoveEnabled
        self.modifierResizeEnabled = modifierResizeEnabled
        self.dragModifierPreset = dragModifierPreset
        self.resizeTrigger = resizeTrigger
        self.excludedBundleIdentifiers = Self.normalizeBundleIDs(excludedBundleIdentifiers)
    }

    public var needsEventTap: Bool {
        dragToEdgeEnabled || modifierMoveEnabled || modifierResizeEnabled
    }

    public static func clampGap(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value.rounded(), minGap), maxGap)
    }

    public static func clampEdgeThreshold(_ value: Double) -> Double {
        guard value.isFinite else { return 14 }
        return min(max(value.rounded(), minEdgeThreshold), maxEdgeThreshold)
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

    public mutating func setShortcut(_ shortcut: GlobalHotkey?, for action: WindowSnapAction) {
        if let shortcut {
            // Prevent duplicate bindings across actions.
            for (existingAction, existingShortcut) in shortcuts where existingAction != action && existingShortcut == shortcut {
                shortcuts.removeValue(forKey: existingAction)
            }
            shortcuts[action] = shortcut
        } else {
            shortcuts.removeValue(forKey: action)
        }
    }

    public mutating func resetShortcutsToDefaults() {
        shortcuts = Self.defaultShortcuts()
    }

    // MARK: - Custom Codable (String-keyed shortcuts dictionary)

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case shortcuts
        case windowGap
        case screenEdgeGap
        case dragToEdgeEnabled
        case edgeSnapThreshold
        case showSnapPreviewOverlay
        case modifierMoveEnabled
        case modifierResizeEnabled
        case dragModifierPreset
        case resizeTrigger
        case excludedBundleIdentifiers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false

        if let rawMap = try container.decodeIfPresent([String: GlobalHotkey].self, forKey: .shortcuts) {
            var decoded: [WindowSnapAction: GlobalHotkey] = [:]
            for (key, value) in rawMap {
                if let action = WindowSnapAction(rawValue: key) {
                    decoded[action] = value
                }
            }
            self.shortcuts = decoded
        } else {
            self.shortcuts = Self.defaultShortcuts()
        }

        let rawWindowGap = try container.decodeIfPresent(Double.self, forKey: .windowGap) ?? 0
        self.windowGap = Self.clampGap(rawWindowGap)
        let rawEdgeGap = try container.decodeIfPresent(Double.self, forKey: .screenEdgeGap) ?? 0
        self.screenEdgeGap = Self.clampGap(rawEdgeGap)
        self.dragToEdgeEnabled = try container.decodeIfPresent(Bool.self, forKey: .dragToEdgeEnabled) ?? true
        let rawThreshold = try container.decodeIfPresent(Double.self, forKey: .edgeSnapThreshold) ?? 14
        self.edgeSnapThreshold = Self.clampEdgeThreshold(rawThreshold)
        self.showSnapPreviewOverlay = try container.decodeIfPresent(Bool.self, forKey: .showSnapPreviewOverlay) ?? true
        self.modifierMoveEnabled = try container.decodeIfPresent(Bool.self, forKey: .modifierMoveEnabled) ?? true
        self.modifierResizeEnabled = try container.decodeIfPresent(Bool.self, forKey: .modifierResizeEnabled) ?? true
        self.dragModifierPreset = try container.decodeIfPresent(WindowDragModifierPreset.self, forKey: .dragModifierPreset) ?? .controlOption
        self.resizeTrigger = try container.decodeIfPresent(WindowResizeTrigger.self, forKey: .resizeTrigger) ?? .both
        let rawExcluded = try container.decodeIfPresent([String].self, forKey: .excludedBundleIdentifiers) ?? []
        self.excludedBundleIdentifiers = Self.normalizeBundleIDs(rawExcluded)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isEnabled, forKey: .isEnabled)
        var rawMap: [String: GlobalHotkey] = [:]
        for (action, shortcut) in shortcuts {
            rawMap[action.rawValue] = shortcut
        }
        try container.encode(rawMap, forKey: .shortcuts)
        try container.encode(windowGap, forKey: .windowGap)
        try container.encode(screenEdgeGap, forKey: .screenEdgeGap)
        try container.encode(dragToEdgeEnabled, forKey: .dragToEdgeEnabled)
        try container.encode(edgeSnapThreshold, forKey: .edgeSnapThreshold)
        try container.encode(showSnapPreviewOverlay, forKey: .showSnapPreviewOverlay)
        try container.encode(modifierMoveEnabled, forKey: .modifierMoveEnabled)
        try container.encode(modifierResizeEnabled, forKey: .modifierResizeEnabled)
        try container.encode(dragModifierPreset, forKey: .dragModifierPreset)
        try container.encode(resizeTrigger, forKey: .resizeTrigger)
        try container.encode(excludedBundleIdentifiers, forKey: .excludedBundleIdentifiers)
    }
}
