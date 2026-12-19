import Foundation

/// Controls how `holdCmdQAppBundleIdentifiers` filters which apps require holding ⌘Q to quit.
public enum HoldCmdQFilterMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case excludeApps
    case onlySelectedApps

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .excludeApps:
            return "All Apps Except Excluded"
        case .onlySelectedApps:
            return "Only Selected Apps"
        }
    }

    public var description: String {
        switch self {
        case .excludeApps:
            return "Protects every app except those listed below."
        case .onlySelectedApps:
            return "Only requires holding ⌘Q in the apps listed below."
        }
    }
}

/// Individual switches and instant actions shown in the Quick System Toggles popover.
public enum QuickSystemToggleItem: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case holdCmdQ
    case hideDesktopIcons
    case showHiddenFiles
    case darkMode
    case hideProtectionOverrideIndicator
    case sleepDisplay
    case lockScreen

    public var id: String { rawValue }

    /// Items added after `visibleItems` was first saved. A saved configuration without
    /// `knownItems` predates them, so they're treated as new and shown.
    public static let addedAfterVisibilityTracking: Set<QuickSystemToggleItem> = [.hideProtectionOverrideIndicator]

    public var displayName: String {
        switch self {
        case .holdCmdQ:
            return "Hold ⌘Q to Quit"
        case .hideDesktopIcons:
            return "Hide Desktop Icons"
        case .showHiddenFiles:
            return "Show Hidden Files"
        case .darkMode:
            return "Dark Mode"
        case .hideProtectionOverrideIndicator:
            return "Hide Protection Indicator"
        case .sleepDisplay:
            return "Sleep Display"
        case .lockScreen:
            return "Lock Screen"
        }
    }

    public var symbolName: String {
        switch self {
        case .holdCmdQ:
            return "command.square"
        case .hideDesktopIcons:
            return "eye.slash"
        case .showHiddenFiles:
            return "doc.viewfinder"
        case .darkMode:
            return "moon.fill"
        case .hideProtectionOverrideIndicator:
            return "square.stack.3d.up.slash"
        case .sleepDisplay:
            return "moon.zzz"
        case .lockScreen:
            return "lock.fill"
        }
    }

    public var subtitle: String {
        switch self {
        case .holdCmdQ:
            return "Require holding ⌘Q before quitting apps"
        case .hideDesktopIcons:
            return "Toggle desktop file visibility in Finder"
        case .showHiddenFiles:
            return "Reveal hidden files and folders in Finder"
        case .darkMode:
            return "Switch between Dark and Light appearance"
        case .hideProtectionOverrideIndicator:
            return "Hide the macOS System & App Protection Override menu bar icon"
        case .sleepDisplay:
            return "Turn off displays immediately"
        case .lockScreen:
            return "Lock your macOS session immediately"
        }
    }

    /// `true` for one-shot actions rather than stateful switches.
    public var isAction: Bool {
        switch self {
        case .sleepDisplay, .lockScreen:
            return true
        case .holdCmdQ, .hideDesktopIcons, .showHiddenFiles, .darkMode, .hideProtectionOverrideIndicator:
            return false
        }
    }
}

/// Persisted user preferences for the Quick System Toggles utility.
public struct QuickSystemTogglesConfiguration: Equatable, Codable, Sendable {
    public static let minHoldCmdQDuration: Double = 0.3
    public static let maxHoldCmdQDuration: Double = 2.5
    public static let defaultHoldCmdQDuration: Double = 0.8

    public var isEnabled: Bool
    public var holdCmdQEnabled: Bool
    public var holdCmdQDurationSeconds: Double {
        didSet {
            let clamped = Self.clampHoldDuration(holdCmdQDurationSeconds)
            if holdCmdQDurationSeconds != clamped {
                holdCmdQDurationSeconds = clamped
            }
        }
    }
    public var holdCmdQFilterMode: HoldCmdQFilterMode
    public var holdCmdQAppBundleIdentifiers: [String] {
        didSet {
            let normalized = Self.normalizeBundleIdentifiers(holdCmdQAppBundleIdentifiers)
            if holdCmdQAppBundleIdentifiers != normalized {
                holdCmdQAppBundleIdentifiers = normalized
            }
        }
    }
    public var visibleItems: [QuickSystemToggleItem] {
        didSet {
            let normalized = Self.normalizeVisibleItems(visibleItems)
            if visibleItems != normalized {
                visibleItems = normalized
            }
        }
    }
    /// Every item this version knows about, saved so a later version can tell which items are new
    /// and show them instead of leaving them out of a saved `visibleItems` list.
    public private(set) var knownItems: [QuickSystemToggleItem] = QuickSystemToggleItem.allCases

    public init(
        isEnabled: Bool = true,
        holdCmdQEnabled: Bool = false,
        holdCmdQDurationSeconds: Double = QuickSystemTogglesConfiguration.defaultHoldCmdQDuration,
        holdCmdQFilterMode: HoldCmdQFilterMode = .excludeApps,
        holdCmdQAppBundleIdentifiers: [String] = [],
        visibleItems: [QuickSystemToggleItem] = QuickSystemToggleItem.allCases
    ) {
        self.isEnabled = isEnabled
        self.holdCmdQEnabled = holdCmdQEnabled
        self.holdCmdQDurationSeconds = Self.clampHoldDuration(holdCmdQDurationSeconds)
        self.holdCmdQFilterMode = holdCmdQFilterMode
        self.holdCmdQAppBundleIdentifiers = Self.normalizeBundleIdentifiers(holdCmdQAppBundleIdentifiers)
        self.visibleItems = Self.normalizeVisibleItems(visibleItems)
    }

    public static func clampHoldDuration(_ seconds: Double) -> Double {
        guard seconds.isFinite else {
            return defaultHoldCmdQDuration
        }
        return min(max(seconds, minHoldCmdQDuration), maxHoldCmdQDuration)
    }

    public static func normalizeBundleIdentifiers(_ identifiers: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in identifiers {
            let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !normalized.isEmpty, !seen.contains(normalized) else { continue }
            seen.insert(normalized)
            result.append(normalized)
        }
        return result
    }

    public static func normalizeVisibleItems(_ items: [QuickSystemToggleItem]) -> [QuickSystemToggleItem] {
        var seen: Set<QuickSystemToggleItem> = []
        var result: [QuickSystemToggleItem] = []
        for item in items where !seen.contains(item) {
            seen.insert(item)
            result.append(item)
        }
        return result.isEmpty ? QuickSystemToggleItem.allCases : result
    }

    /// Adds items `known` didn't include (introduced by a newer version) to `visible`, in
    /// `allCases` order, so new toggles appear instead of staying hidden.
    public static func mergingNewItems(
        into visible: [QuickSystemToggleItem],
        known: [QuickSystemToggleItem]
    ) -> [QuickSystemToggleItem] {
        let knownSet = Set(known)
        let newItems = QuickSystemToggleItem.allCases.filter { !knownSet.contains($0) }
        guard !newItems.isEmpty else { return visible }
        let shown = Set(visible).union(newItems)
        return QuickSystemToggleItem.allCases.filter { shown.contains($0) }
    }

    public mutating func addHoldCmdQApp(_ bundleIdentifier: String) {
        let normalized = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return }
        if !holdCmdQAppBundleIdentifiers.contains(normalized) {
            holdCmdQAppBundleIdentifiers.append(normalized)
        }
    }

    public mutating func removeHoldCmdQApp(_ bundleIdentifier: String) {
        let normalized = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        holdCmdQAppBundleIdentifiers.removeAll { $0 == normalized }
    }

    public func isItemVisible(_ item: QuickSystemToggleItem) -> Bool {
        visibleItems.contains(item)
    }

    public mutating func setItemVisible(_ item: QuickSystemToggleItem, visible: Bool) {
        if visible {
            guard !visibleItems.contains(item) else { return }
            let enabledSet = Set(visibleItems).union([item])
            visibleItems = QuickSystemToggleItem.allCases.filter { enabledSet.contains($0) }
        } else {
            guard visibleItems.count > 1 else { return }
            visibleItems.removeAll { $0 == item }
        }
    }

    public mutating func resetVisibleItems() {
        visibleItems = QuickSystemToggleItem.allCases
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.holdCmdQEnabled = try container.decodeIfPresent(Bool.self, forKey: .holdCmdQEnabled) ?? false
        let rawDuration = try container.decodeIfPresent(Double.self, forKey: .holdCmdQDurationSeconds)
            ?? Self.defaultHoldCmdQDuration
        self.holdCmdQDurationSeconds = Self.clampHoldDuration(rawDuration)
        self.holdCmdQFilterMode = try container.decodeIfPresent(HoldCmdQFilterMode.self, forKey: .holdCmdQFilterMode)
            ?? .excludeApps
        let rawApps = try container.decodeIfPresent([String].self, forKey: .holdCmdQAppBundleIdentifiers) ?? []
        self.holdCmdQAppBundleIdentifiers = Self.normalizeBundleIdentifiers(rawApps)
        let rawItems = try container.decodeIfPresent([QuickSystemToggleItem].self, forKey: .visibleItems)
            ?? QuickSystemToggleItem.allCases
        let savedKnown = try container.decodeIfPresent([QuickSystemToggleItem].self, forKey: .knownItems)
            ?? QuickSystemToggleItem.allCases.filter { !QuickSystemToggleItem.addedAfterVisibilityTracking.contains($0) }
        self.visibleItems = Self.mergingNewItems(into: Self.normalizeVisibleItems(rawItems), known: savedKnown)
        self.knownItems = QuickSystemToggleItem.allCases
    }
}
