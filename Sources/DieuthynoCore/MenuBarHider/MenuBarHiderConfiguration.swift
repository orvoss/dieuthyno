import Foundation

/// Visual icon style for the Menu Bar Hider toggle status item.
public enum MenuBarSeparatorStyle: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case chevron
    case dot
    case verticalBar
    case slash

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .chevron:
            return "Chevron"
        case .dot:
            return "Dot"
        case .verticalBar:
            return "Vertical Bar"
        case .slash:
            return "Slash"
        }
    }

    /// SF Symbol name displayed when hidden menu bar icons are collapsed.
    public var collapsedSymbolName: String {
        switch self {
        case .chevron:
            return "chevron.left"
        case .dot:
            return "circle.fill"
        case .verticalBar:
            return "poweron"
        case .slash:
            return "line.diagonal"
        }
    }

    /// SF Symbol name displayed when hidden menu bar icons are expanded.
    public var expandedSymbolName: String {
        switch self {
        case .chevron:
            return "chevron.right"
        case .dot:
            return "circle"
        case .verticalBar:
            return "arrow.right.to.line"
        case .slash:
            return "line.diagonal.arrow"
        }
    }

    /// Fallback glyph used if an SF Symbol image cannot be resolved.
    public var collapsedFallbackGlyph: String {
        switch self {
        case .chevron:
            return "‹"
        case .dot:
            return "•"
        case .verticalBar:
            return "|"
        case .slash:
            return "/"
        }
    }

    /// Fallback glyph used if an SF Symbol image cannot be resolved while expanded.
    public var expandedFallbackGlyph: String {
        switch self {
        case .chevron:
            return "›"
        case .dot:
            return "◦"
        case .verticalBar:
            return "›"
        case .slash:
            return "\\"
        }
    }

    /// Preferred SF Symbol point size for crisp menu bar presentation.
    public var menuBarPointSize: Double {
        switch self {
        case .chevron:
            return 12.0
        case .dot:
            return 7.5
        case .verticalBar:
            return 12.0
        case .slash:
            return 11.5
        }
    }

    public func symbolName(isExpanded: Bool) -> String {
        isExpanded ? expandedSymbolName : collapsedSymbolName
    }
}

/// Persisted user preferences for the Menu Bar Hider utility.
public struct MenuBarHiderConfiguration: Codable, Equatable, Sendable {
    public static let minAutoRehideDelaySeconds: Double = 2.0
    public static let maxAutoRehideDelaySeconds: Double = 60.0
    public static let defaultAutoRehideDelaySeconds: Double = 8.0

    public var isEnabled: Bool
    public var useAlwaysHiddenSection: Bool
    public var expandOnHover: Bool
    public var autoRehideEnabled: Bool
    public var autoRehideDelaySeconds: Double {
        didSet {
            let clamped = Self.clampAutoRehideDelay(autoRehideDelaySeconds)
            if autoRehideDelaySeconds != clamped {
                autoRehideDelaySeconds = clamped
            }
        }
    }
    public var rehideOnClickOutside: Bool
    public var separatorStyle: MenuBarSeparatorStyle
    public var useFloatingBarForNotch: Bool
    public var toggleShortcut: GlobalHotkey?

    public init(
        isEnabled: Bool = false,
        useAlwaysHiddenSection: Bool = false,
        expandOnHover: Bool = false,
        autoRehideEnabled: Bool = true,
        autoRehideDelaySeconds: Double = defaultAutoRehideDelaySeconds,
        rehideOnClickOutside: Bool = true,
        separatorStyle: MenuBarSeparatorStyle = .chevron,
        useFloatingBarForNotch: Bool = false,
        toggleShortcut: GlobalHotkey? = nil
    ) {
        self.isEnabled = isEnabled
        self.useAlwaysHiddenSection = useAlwaysHiddenSection
        self.expandOnHover = expandOnHover
        self.autoRehideEnabled = autoRehideEnabled
        self.autoRehideDelaySeconds = Self.clampAutoRehideDelay(autoRehideDelaySeconds)
        self.rehideOnClickOutside = rehideOnClickOutside
        self.separatorStyle = separatorStyle
        self.useFloatingBarForNotch = useFloatingBarForNotch
        self.toggleShortcut = toggleShortcut
    }

    public static func clampAutoRehideDelay(_ seconds: Double) -> Double {
        guard seconds.isFinite else {
            return defaultAutoRehideDelaySeconds
        }
        return min(max(seconds, minAutoRehideDelaySeconds), maxAutoRehideDelaySeconds)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        self.useAlwaysHiddenSection = try container.decodeIfPresent(Bool.self, forKey: .useAlwaysHiddenSection) ?? false
        self.expandOnHover = try container.decodeIfPresent(Bool.self, forKey: .expandOnHover) ?? false
        self.autoRehideEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoRehideEnabled) ?? true
        let rawDelay = try container.decodeIfPresent(Double.self, forKey: .autoRehideDelaySeconds)
            ?? Self.defaultAutoRehideDelaySeconds
        self.autoRehideDelaySeconds = Self.clampAutoRehideDelay(rawDelay)
        self.rehideOnClickOutside = try container.decodeIfPresent(Bool.self, forKey: .rehideOnClickOutside) ?? true
        self.separatorStyle = try container.decodeIfPresent(MenuBarSeparatorStyle.self, forKey: .separatorStyle)
            ?? .chevron
        self.useFloatingBarForNotch = try container.decodeIfPresent(Bool.self, forKey: .useFloatingBarForNotch) ?? false
        self.toggleShortcut = try container.decodeIfPresent(GlobalHotkey.self, forKey: .toggleShortcut)
    }
}
